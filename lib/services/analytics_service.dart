import 'dart:convert';

import 'package:hive_flutter/hive_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/notification_models.dart';
import 'report_service.dart';

/// Report data plus a flag telling the UI whether it came from the offline cache.
class AnalyticsResult {
  final ReportSummary summary;
  final bool fromCache;
  const AnalyticsResult(this.summary, {this.fromCache = false});
}

/// Result of the `get_notification_summary` API.
class NotificationSummary {
  final int total;
  final int unread;
  final Map<String, int> byType;
  final Map<String, int> unreadByType;

  const NotificationSummary({
    required this.total,
    required this.unread,
    this.byType = const {},
    this.unreadByType = const {},
  });

  factory NotificationSummary.fromMap(Map<String, dynamic> j) {
    int toInt(dynamic v) => (v as num?)?.toInt() ?? 0;
    Map<String, int> toMap(dynamic v) {
      final out = <String, int>{};
      if (v is Map) v.forEach((k, val) => out[k.toString()] = toInt(val));
      return out;
    }

    return NotificationSummary(
      total: toInt(j['total']),
      unread: toInt(j['unread']),
      byType: toMap(j['by_type']),
      unreadByType: toMap(j['unread_by_type']),
    );
  }
}

/// Loads student analytics and the notification summary from Supabase and
/// keeps a per-user, per-internship offline copy in Hive.
class AnalyticsService {
  AnalyticsService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  static const _boxName = 'progress_analytics_cache';
  static const _legacyReportKey = 'student_analytics';
  static const _legacySummaryKey = 'notification_summary';

  String? get _uid {
    try {
      return _client.auth.currentUser?.id;
    } catch (_) {
      return null;
    }
  }

  String _scopedReportKey({String? internshipId}) {
    final uid = _uid ?? 'anon';
    final scope = (internshipId != null && internshipId.isNotEmpty)
        ? internshipId
        : 'all';
    return 'student_analytics:$uid:$scope';
  }

  String _scopedSummaryKey() => 'notification_summary:${_uid ?? 'anon'}';

  Future<Box?> _box() async {
    try {
      return Hive.isBoxOpen(_boxName)
          ? Hive.box(_boxName)
          : await Hive.openBox(_boxName);
    } catch (_) {
      return null;
    }
  }

  Future<void> _purgeLegacyUnscopedKeys() async {
    final box = await _box();
    if (box == null) return;
    if (box.containsKey(_legacyReportKey)) {
      await box.delete(_legacyReportKey);
    }
    if (box.containsKey(_legacySummaryKey)) {
      await box.delete(_legacySummaryKey);
    }
  }

  Future<Map<String, dynamic>?> _readCache(String key) async {
    final box = await _box();
    final raw = box?.get(key) as String?;
    if (raw == null) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeCache(String key, Map<String, dynamic> data) async {
    final box = await _box();
    await box?.put(key, jsonEncode(data));
  }

  Future<void> _deleteCacheKey(String key) async {
    final box = await _box();
    await box?.delete(key);
  }

  bool _isEmptySummary(ReportSummary s) =>
      s.totalApplications == 0 &&
      s.progressHistory.isEmpty &&
      s.documentsUploaded == 0 &&
      s.totalNotifications == 0;

  /// Student report (applications, documents, progress history, notification
  /// statistics) scoped to [internshipId] when provided.
  ///
  /// Uses live Supabase data first (RPC or direct table queries). Only falls
  /// back to the scoped Hive offline cache when live queries fail, and never
  /// fabricates fake sample metrics when no data exists.
  Future<AnalyticsResult?> loadReport({String? internshipId}) async {
    await _purgeLegacyUnscopedKeys();
    final cacheKey = _scopedReportKey(internshipId: internshipId);
    final hasScopedInternship =
        internshipId != null && internshipId.isNotEmpty;

    if (!hasScopedInternship) {
      try {
        final res = await _client.rpc('get_student_analytics');
        final map = Map<String, dynamic>.from(res as Map);
        final summary = ReportSummary.fromMap(map);
        if (_isEmptySummary(summary)) {
          await _deleteCacheKey(cacheKey);
        } else {
          await _writeCache(cacheKey, map);
        }
        return AnalyticsResult(summary);
      } catch (_) {}
    }

    try {
      final summary = await ReportService(client: _client).studentSummary(
        force: true,
        internshipId: hasScopedInternship ? internshipId : null,
      );
      if (_isEmptySummary(summary)) {
        await _deleteCacheKey(cacheKey);
      } else {
        await _writeCache(cacheKey, summary.toMap());
      }
      return AnalyticsResult(summary);
    } catch (_) {
      final cached = await _readCache(cacheKey);
      if (cached != null) {
        return AnalyticsResult(ReportSummary.fromMap(cached), fromCache: true);
      }
      return null;
    }
  }

  /// Unread count and per-type counts (bell badge, filters).
  Future<NotificationSummary?> loadNotificationSummary() async {
    await _purgeLegacyUnscopedKeys();
    final key = _scopedSummaryKey();
    try {
      final res = await _client.rpc('get_notification_summary');
      final map = Map<String, dynamic>.from(res as Map);
      await _writeCache(key, map);
      return NotificationSummary.fromMap(map);
    } catch (_) {
      final cached = await _readCache(key);
      return cached == null ? null : NotificationSummary.fromMap(cached);
    }
  }

  /// Deletes offline cached analytics data (all cached entries when
  /// [internshipId] is omitted, or only the selected internship's entry).
  Future<void> clearCache({String? internshipId}) async {
    final box = await _box();
    if (internshipId != null && internshipId.isNotEmpty) {
      await box?.delete(_scopedReportKey(internshipId: internshipId));
      return;
    }
    await box?.clear();
    ReportService.clearCache();
  }
}
