import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../features/internship/models/internship.dart';
import '../models/notification_models.dart';
import '../models/student_models.dart';
import 'notification_cache_service.dart';

abstract interface class NotificationDataSource {
  Future<List<AppNotification>> list();
  Stream<List<AppNotification>> watch();
  Future<void> markRead(String id);
  Future<void> markAllRead();
  Future<void> delete(String id);
  Future<Internship?> internshipFor(String internshipId);
  Future<Application?> applicationFor(String applicationId);
}

class NotificationService implements NotificationDataSource {
  NotificationService({SupabaseClient? client})
    : _db = client ?? Supabase.instance.client;

  final SupabaseClient _db;
  String? get _currentUserId => _db.auth.currentUser?.id;

  static final StreamController<void> _updateController =
      StreamController<void>.broadcast();

  static Stream<void> get updates => _updateController.stream;

  static void emitUpdate() {
    if (!_updateController.isClosed) {
      _updateController.add(null);
    }
  }

  @override
  Future<List<AppNotification>> list() async {
    final userId = _currentUserId;
    List<AppNotification> items = [];
    if (userId != null && userId.isNotEmpty) {
      String? studentTableId;
      try {
        final sRow = await _db
            .from('students')
            .select('id')
            .eq('user_id', userId)
            .maybeSingle();
        studentTableId = sRow?['id']?.toString();
      } catch (_) {}

      final ownerFilter = (studentTableId != null &&
              studentTableId.isNotEmpty &&
              studentTableId != userId)
          ? 'user_id.eq.$userId,recipient_id.eq.$userId,user_id.eq.$studentTableId,recipient_id.eq.$studentTableId'
          : 'user_id.eq.$userId,recipient_id.eq.$userId';

      try {
        List<dynamic> rows;
        try {
          rows = await _db
              .from('notifications')
              .select()
              .or(ownerFilter)
              .order('created_at', ascending: false);
        } catch (_) {
          try {
            rows = await _db
                .from('notifications')
                .select()
                .or('user_id.eq.$userId,recipient_id.eq.$userId')
                .order('created_at', ascending: false);
          } catch (_) {
            try {
              rows = await _db
                  .from('notifications')
                  .select()
                  .eq('user_id', userId)
                  .order('created_at', ascending: false);
            } catch (_) {
              rows = await _db
                  .from('notifications')
                  .select()
                  .eq('recipient_id', userId)
                  .order('created_at', ascending: false);
            }
          }
        }
        items = rows
            .map<AppNotification>((r) => AppNotification.fromMap(r))
            .toList();
      } catch (_) {
        try {
          items = await NotificationCacheService(client: _db).getCached();
        } catch (_) {}
      }
    }

    final byId = <String, AppNotification>{};
    for (final n in NotificationCacheService.localNotifications) {
      byId[n.id] = n;
    }
    for (final n in items) {
      byId.putIfAbsent(n.id, () => n);
    }

    final combined = byId.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    return combined.map((n) {
      if (NotificationCacheService.isReadLocally(n.id)) {
        return n.copyWith(isRead: true);
      }
      return n;
    }).toList();
  }

  /// Live list, newest first (bell badge and Notifications screen).
  @override
  Stream<List<AppNotification>> watch() {
    late final StreamController<List<AppNotification>> controller;
    StreamSubscription? dbSub;
    StreamSubscription? recipientSub;
    StreamSubscription? updateSub;

    void pushCurrent() async {
      try {
        final current = await list();
        if (!controller.isClosed) {
          controller.add(current);
        }
      } catch (_) {}
    }

    controller = StreamController<List<AppNotification>>(
      onListen: () {
        pushCurrent();

        updateSub = _updateController.stream.listen((_) {
          pushCurrent();
        });

        final userId = _currentUserId;
        if (userId != null && userId.isNotEmpty) {
          try {
            dbSub = _db
                .from('notifications')
                .stream(primaryKey: ['id'])
                .eq('user_id', userId)
                .order('created_at', ascending: false)
                .listen((_) {
              pushCurrent();
            }, onError: (_) {});
          } catch (_) {}
          try {
            recipientSub = _db
                .from('notifications')
                .stream(primaryKey: ['id'])
                .eq('recipient_id', userId)
                .order('created_at', ascending: false)
                .listen((_) {
              pushCurrent();
            }, onError: (_) {});
          } catch (_) {}
        }
      },
      onCancel: () {
        dbSub?.cancel();
        recipientSub?.cancel();
        updateSub?.cancel();
      },
    );

    return controller.stream;
  }

  static Future<String> _resolveProfileUserId(
    SupabaseClient client,
    String studentOrUserId,
  ) async {
    try {
      final prof = await client
          .from('profiles')
          .select('id')
          .eq('id', studentOrUserId)
          .maybeSingle();
      if (prof != null && prof['id'] != null) {
        return prof['id'].toString();
      }
    } catch (_) {}

    try {
      final stud = await client
          .from('students')
          .select('user_id')
          .eq('id', studentOrUserId)
          .maybeSingle();
      final uid = stud?['user_id']?.toString();
      if (uid != null && uid.isNotEmpty) {
        return uid;
      }
    } catch (_) {}

    return studentOrUserId;
  }

  static String _textSafeType(String type) {
    switch (type.toLowerCase().trim()) {
      case 'itr_approved':
      case 'itr_rejected':
      case 'itr_changes_requested':
        return 'document';
      default:
        return type;
    }
  }

  static String _enumSafeType(String type, String title) {
    final lowerType = type.toLowerCase().trim();
    const validEnumValues = {
      'itr_submitted',
      'itr_changes_requested',
      'itr_approved',
      'itr_rejected',
      'evaluation_pending',
      'evaluation_submitted',
      'verification_pending',
      'verification_completed',
      'system',
    };
    if (validEnumValues.contains(lowerType)) return lowerType;
    final lowerTitle = title.toLowerCase();
    if (lowerTitle.contains('itr') && lowerTitle.contains('approv')) {
      return 'itr_approved';
    }
    if (lowerTitle.contains('itr') && lowerTitle.contains('reject')) {
      return 'itr_rejected';
    }
    if (lowerTitle.contains('itr') && lowerTitle.contains('change')) {
      return 'itr_changes_requested';
    }
    return 'system';
  }

  /// Dispatches a notification to a student across cloud database and local cache
  static Future<void> notifyStudent({
    required String studentId,
    required String title,
    required String body,
    String type = 'document',
    String? internshipId,
    SupabaseClient? client,
  }) async {
    SupabaseClient? db = client;
    if (db == null) {
      try {
        db = Supabase.instance.client;
      } catch (_) {
        db = null;
      }
    }

    final targetUserId =
        db != null ? await _resolveProfileUserId(db, studentId) : studentId;

    if (db == null || db.auth.currentUser?.id == targetUserId) {
      final notif = AppNotification(
        id: 'notif-${DateTime.now().millisecondsSinceEpoch}',
        title: title,
        body: body,
        type: type,
        isRead: false,
        createdAt: DateTime.now(),
        applicationId: internshipId,
      );
      NotificationCacheService.addLocalNotification(notif);
      emitUpdate();
    }

    if (db == null) return;

    var persisted = false;
    final textType = _textSafeType(type);
    final enumType = _enumSafeType(type, title);

    try {
      await db.rpc(
        'create_user_notification',
        params: {
          'p_user_id': targetUserId,
          'p_title': title,
          'p_body': body,
          'p_type': textType,
          'p_internship_id': internshipId,
        },
      );
      persisted = true;
    } catch (_) {}

    if (!persisted) {
      final candidates = <Map<String, dynamic>>[
        {
          'user_id': targetUserId,
          'title': title,
          'body': body,
          'type': textType,
          'is_read': false,
          'internship_id': ?internshipId,
        },
        {
          'user_id': targetUserId,
          'recipient_id': targetUserId,
          'title': title,
          'body': body,
          'message': body,
          'type': enumType,
          'is_read': false,
          'internship_id': ?internshipId,
          if (internshipId != null) 'reference_type': 'internship',
          'reference_id': ?internshipId,
        },
        {
          'recipient_id': targetUserId,
          'title': title,
          'message': body,
          'type': enumType,
          'is_read': false,
          if (internshipId != null) 'reference_type': 'internship',
          'reference_id': ?internshipId,
        },
      ];

      for (final payload in candidates) {
        try {
          await db.from('notifications').insert(payload);
          persisted = true;
          break;
        } catch (_) {}
      }
    }

    emitUpdate();
  }

  @override
  Future<void> markRead(String id) async {
    NotificationCacheService.markIdAsReadLocally(id);
    emitUpdate();

    try {
      await NotificationCacheService().markAsRead(id);
    } catch (_) {}

    try {
      await _db
          .from('notifications')
          .update({'is_read': true})
          .eq('id', id);
    } catch (_) {}

    emitUpdate();
  }

  @override
  Future<void> markAllRead() async {
    NotificationCacheService.markAllAsReadLocally();
    emitUpdate();

    try {
      await NotificationCacheService().markAllAsRead();
    } catch (_) {}

    final userId = _currentUserId;
    if (userId != null) {
      try {
        await _db
            .from('notifications')
            .update({'is_read': true})
            .or('user_id.eq.$userId,recipient_id.eq.$userId')
            .eq('is_read', false);
      } catch (_) {
        try {
          await _db
              .from('notifications')
              .update({'is_read': true})
              .eq('user_id', userId)
              .eq('is_read', false);
        } catch (_) {
          try {
            await _db
                .from('notifications')
                .update({'is_read': true})
                .eq('recipient_id', userId)
                .eq('is_read', false);
          } catch (_) {}
        }
      }
    } else {
      try {
        await _db
            .from('notifications')
            .update({'is_read': true})
            .eq('is_read', false);
      } catch (_) {}
    }

    emitUpdate();
  }

  /// Remove a notification (swipe to dismiss).
  @override
  Future<void> delete(String id) async {
    try {
      await NotificationCacheService().delete(id);
    } catch (_) {}

    try {
      await _db
          .from('notifications')
          .delete()
          .eq('id', id);
    } catch (_) {}

    emitUpdate();
  }

  /// Loads only this user's internship linked by the notification.
  @override
  Future<Internship?> internshipFor(String internshipId) async {
    try {
      final row = await _db
          .from('internships')
          .select()
          .eq('id', internshipId)
          .maybeSingle();
      if (row != null) {
        return Internship.fromMap(row);
      }
    } catch (_) {}
    return null;
  }

  /// Loads the student application associated with a notification.
  @override
  Future<Application?> applicationFor(String applicationId) async {
    try {
      final appRow = await _db
          .from('applications')
          .select('*, internships(*)')
          .eq('id', applicationId)
          .maybeSingle();
      if (appRow != null) {
        return Application.fromMap(appRow);
      }
    } catch (_) {}

    final internship = await internshipFor(applicationId);
    if (internship != null) {
      return Application(internship);
    }

    try {
      final itrRow = await _db
          .from('itrs')
          .select('internship_id')
          .eq('id', applicationId)
          .maybeSingle();
      final linkedInternshipId = itrRow?['internship_id']?.toString();
      if (linkedInternshipId != null && linkedInternshipId.isNotEmpty) {
        final linked = await internshipFor(linkedInternshipId);
        if (linked != null) {
          return Application(linked);
        }
      }
    } catch (_) {}

    return null;
  }
}
