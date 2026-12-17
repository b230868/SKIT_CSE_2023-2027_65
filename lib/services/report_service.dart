import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/notification_models.dart';

/// Builds the student's report and analytics data.
/// Preferred path: one database call (student_report_data). If that function
/// has not been created or updated yet, it falls back to reading the tables.
/// The result is kept in memory for 60 seconds so switching between screens
/// does not repeat the queries; pass force: true to always fetch fresh data.
class ReportService {
  ReportService({SupabaseClient? client})
      : _db = client ?? Supabase.instance.client;

  final SupabaseClient _db;
  static ReportSummary? _cached;
  static DateTime? _cachedAt;
  static String? _cachedFor;
  static const _cacheSeconds = 60;

  /// When the report data was last fetched (shown as "Updated hh:mm").
  static DateTime? get lastFetchedAt => _cachedAt;

  /// Forget the cached report, for example after signing out.
  static void clearCache() {
    _cached = null;
    _cachedAt = null;
    _cachedFor = null;
  }

  Future<ReportSummary> studentSummary({
    bool force = false,
    String? internshipId,
  }) async {
    // Fixed: a signed-out or expired session used to crash with a null error.
    final user = _db.auth.currentUser;
    bool isDefaultClient = false;
    try {
      isDefaultClient = identical(_db, Supabase.instance.client);
    } catch (_) {}
    if (user == null && isDefaultClient) {
      throw StateError('Your session has expired. Please sign in again.');
    }
    final uid = user?.id ?? '';
    final cacheKey = '${uid}_${internshipId ?? 'all'}';
    final at = _cachedAt;
    if (!force &&
        _cached != null &&
        uid.isNotEmpty &&
        _cachedFor == cacheKey &&
        at != null &&
        DateTime.now().difference(at).inSeconds < _cacheSeconds) {
      return _cached!;
    }
    ReportSummary result;
    if (internshipId != null && internshipId.isNotEmpty) {
      result = await _fromTables(uid, internshipId: internshipId);
    } else {
      try {
        final raw = await _db.rpc('get_student_analytics');
        result = ReportSummary.fromMap(Map<String, dynamic>.from(raw as Map));
      } catch (_) {
        try {
          final raw = await _db.rpc('student_report_data');
          result = _fromJson(Map<String, dynamic>.from(raw as Map));
        } catch (_) {
          result = await _fromTables(uid);
        }
      }
    }
    if (uid.isNotEmpty) {
      _cached = result;
      _cachedAt = DateTime.now();
      _cachedFor = cacheKey;
    }
    return result;
  }

  // ---------- helpers ----------

  int _int(dynamic v) => (v as num?)?.toInt() ?? 0;

  DateTime? _date(dynamic v) => v == null ? null : DateTime.tryParse(v.toString());

  Map<String, int> _countMap(dynamic raw) {
    final out = <String, int>{};
    if (raw is Map) {
      raw.forEach((k, v) => out[k.toString()] = _int(v));
    }
    return out;
  }

  ProgressPoint _point(Map<String, dynamic> m) => ProgressPoint(
        weekNo: _int(m['week_no']),
        progress: _int(m['progress']),
        recordedAt: _date(m['recorded_at'] ?? m['created_at']),
      );

  ReportSummary _build({
    required int total,
    required int approved,
    required int pending,
    required int rejected,
    int completed = 0,
    required Map<String, int> docs,
    required List<ProgressPoint> history,
    required String? name,
    required int unread,
    required Map<String, int> notifications,
  }) {
    history.sort((a, b) => a.weekNo.compareTo(b.weekNo));
    var latest = 0;
    for (final p in history) {
      if (p.progress > latest) latest = p.progress;
    }
    return ReportSummary(
      totalApplications: total,
      approved: approved,
      pending: pending,
      rejected: rejected,
      completed: completed,
      documentsUploaded: docs.values.fold<int>(0, (a, b) => a + b),
      latestProgress: latest,
      documentsByType: docs,
      progressHistory: history,
      studentName: name,
      unreadNotifications: unread,
      notificationsByType: notifications,
    );
  }

  // ---------- single-call path ----------

  ReportSummary _fromJson(Map<String, dynamic> j) {
    final history = <ProgressPoint>[];
    final rawProgress = j['progress'];
    if (rawProgress is List) {
      for (final p in rawProgress) {
        if (p is Map) history.add(_point(Map<String, dynamic>.from(p)));
      }
    }
    return _build(
      total: _int(j['total_applications']),
      approved: _int(j['approved']),
      pending: _int(j['pending']),
      rejected: _int(j['rejected']),
      completed: _int(j['completed']),
      docs: _countMap(j['documents_by_type']),
      history: history,
      name: j['student_name'] as String?,
      unread: _int(j['unread_notifications']),
      notifications: _countMap(j['notifications_by_type']),
    );
  }

  // ---------- fallback path ----------

  String _docCategoryFromName(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.pdf')) return 'pdf';
    if (lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg')) {
      return 'image';
    }
    if (lower.endsWith('.docx')) return 'docx';
    if (lower.endsWith('.doc')) return 'doc';
    return 'other';
  }

  Future<ReportSummary> _fromTables(String uid, {String? internshipId}) async {
    final studentKeys = <String>[uid];
    if (uid.isNotEmpty) {
      try {
        final sRow = await _db
            .from('students')
            .select('id')
            .eq('user_id', uid)
            .maybeSingle();
        final sid = sRow?['id']?.toString();
        if (sid != null && sid.isNotEmpty && !studentKeys.contains(sid)) {
          studentKeys.add(sid);
        }
      } catch (_) {}
    }

    final hasInternshipFilter = internshipId != null && internshipId.isNotEmpty;

    List<dynamic> apps = const [];
    try {
      var q = _db
          .from('internships')
          .select('id, status, progress')
          .inFilter('student_id', studentKeys);
      if (hasInternshipFilter) q = q.eq('id', internshipId);
      apps = await q;
    } catch (internshipsError) {
      try {
        var q = _db
            .from('applications')
            .select('id, status')
            .inFilter('student_id', studentKeys);
        if (hasInternshipFilter) q = q.eq('id', internshipId);
        apps = await q;
      } catch (_) {
        throw internshipsError;
      }
    }

    // Reconcile status with approval_reviews when internships.status is still pending
    final resolvedApps = apps
        .map((a) => Map<String, dynamic>.from(a as Map))
        .toList();
    final pendingIds = resolvedApps
        .where((a) =>
            (a['status'] ?? '').toString().toLowerCase() == 'pending' &&
            a['id'] != null)
        .map((a) => a['id'].toString())
        .toList();
    if (pendingIds.isNotEmpty) {
      try {
        final reviews = await _db
            .from('approval_reviews')
            .select('internship_id, status, created_at')
            .inFilter('internship_id', pendingIds)
            .order('created_at', ascending: false);
        final latestByInternship = <String, String>{};
        for (final r in reviews as List) {
          final rm = Map<String, dynamic>.from(r as Map);
          final iid = rm['internship_id']?.toString() ?? '';
          final st = rm['status']?.toString().toLowerCase().trim() ?? '';
          if (iid.isNotEmpty && st.isNotEmpty) {
            latestByInternship.putIfAbsent(iid, () => st);
          }
        }
        for (final app in resolvedApps) {
          final resolved = latestByInternship[app['id']?.toString() ?? ''];
          if (resolved == 'approved' || resolved == 'rejected') {
            app['status'] = resolved;
          }
        }
      } catch (_) {}
    }

    final docs = <String, int>{};
    try {
      var q = _db
          .from('internship_documents')
          .select('file_name')
          .inFilter('student_id', studentKeys);
      if (hasInternshipFilter) q = q.eq('internship_id', internshipId);
      final canonicalDocs = await q;
      for (final d in canonicalDocs) {
        final type = _docCategoryFromName((d['file_name'] ?? '').toString());
        docs[type] = (docs[type] ?? 0) + 1;
      }
    } catch (_) {}

    if (docs.isEmpty) {
      try {
        var q = _db
            .from('documents')
            .select('doc_type')
            .inFilter('student_id', studentKeys);
        if (hasInternshipFilter) q = q.eq('internship_id', internshipId);
        final docRows = await q;
        for (final d in docRows) {
          final type = (d['doc_type'] ?? 'other').toString();
          docs[type] = (docs[type] ?? 0) + 1;
        }
      } catch (_) {}
    }

    final history = <ProgressPoint>[];
    try {
      List<dynamic> updateRows;
      try {
        var q = _db
            .from('progress_updates')
            .select('percent, captured_at, created_at')
            .inFilter('student_id', studentKeys);
        if (hasInternshipFilter) q = q.eq('internship_id', internshipId);
        updateRows = await q.order('captured_at', ascending: true);
      } catch (_) {
        var q = _db
            .from('progress_updates')
            .select('percent, created_at')
            .inFilter('student_id', studentKeys);
        if (hasInternshipFilter) q = q.eq('internship_id', internshipId);
        updateRows = await q.order('created_at', ascending: true);
      }
      for (int i = 0; i < updateRows.length; i++) {
        final r = Map<String, dynamic>.from(updateRows[i]);
        history.add(
          ProgressPoint(
            weekNo: i + 1,
            progress: _int(r['percent']),
            recordedAt: _date(r['captured_at'] ?? r['created_at']),
          ),
        );
      }
    } catch (_) {}

    if (history.isEmpty) {
      try {
        var q = _db
            .from('progress_logs')
            .select()
            .inFilter('student_id', studentKeys);
        if (hasInternshipFilter) q = q.eq('internship_id', internshipId);
        final progRows = await q;
        for (final r in progRows) {
          history.add(_point(Map<String, dynamic>.from(r)));
        }
      } catch (_) {}
    }

    String? name;
    var unread = 0;
    final notifications = <String, int>{};
    try {
      final prof = await _db.from('profiles').select('full_name').eq('id', uid).maybeSingle();
      name = prof?['full_name'] as String?;
      final ownerFilter = studentKeys.length > 1
          ? studentKeys
              .expand((k) => ['user_id.eq.$k', 'recipient_id.eq.$k'])
              .join(',')
          : 'user_id.eq.$uid,recipient_id.eq.$uid';
      List<dynamic> notifRows;
      try {
        notifRows = await _db
            .from('notifications')
            .select('type, is_read, internship_id, reference_id')
            .or(ownerFilter);
      } catch (_) {
        try {
          notifRows = await _db
              .from('notifications')
              .select('type, is_read, reference_id')
              .inFilter('recipient_id', studentKeys);
        } catch (_) {
          notifRows = await _db
              .from('notifications')
              .select('type, is_read')
              .eq('user_id', uid);
        }
      }
      for (final raw in notifRows) {
        final n = Map<String, dynamic>.from(raw as Map);
        if (hasInternshipFilter) {
          final linked =
              n['internship_id']?.toString() ?? n['reference_id']?.toString();
          if (linked != internshipId) continue;
        }
        final type = (n['type'] ?? 'general').toString();
        notifications[type] = (notifications[type] ?? 0) + 1;
        if (n['is_read'] != true) unread++;
      }
    } catch (_) {
      // Profile or notification tables unavailable: the rest of the report still works.
    }

    int count(String status) => resolvedApps
        .where((a) => (a['status'] ?? '').toString().toLowerCase() == status)
        .length;

    final maxInternshipProgress = resolvedApps.fold<int>(
      0,
      (prev, app) {
        final p = _int(app['progress']);
        return p > prev ? p : prev;
      },
    );

    final summary = _build(
      total: resolvedApps.length,
      approved: count('approved') + count('active') + count('verified'),
      pending: count('pending'),
      rejected: count('rejected'),
      completed: count('completed'),
      docs: docs,
      history: history,
      name: name,
      unread: unread,
      notifications: notifications,
    );

    if (summary.latestProgress == 0 && maxInternshipProgress > 0) {
      return ReportSummary(
        totalApplications: summary.totalApplications,
        approved: summary.approved,
        pending: summary.pending,
        rejected: summary.rejected,
        completed: summary.completed,
        documentsUploaded: summary.documentsUploaded,
        latestProgress: maxInternshipProgress,
        documentsByType: summary.documentsByType,
        progressHistory: summary.progressHistory,
        studentName: summary.studentName,
        unreadNotifications: summary.unreadNotifications,
        notificationsByType: summary.notificationsByType,
      );
    }

    return summary;
  }
}
