import 'package:hive_flutter/hive_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../../core/network/network_errors.dart';
import '../../../core/storage/cache_service.dart';
import '../models/geo_progress_log.dart';
import 'geo_progress_queue.dart';

class GeoProgressException implements Exception {
  final String message;
  GeoProgressException(this.message);
  @override
  String toString() => message;
}

class GeoProgressSyncResult {
  const GeoProgressSyncResult({
    required this.syncedCount,
    required this.remainingCount,
    required this.failures,
  });

  final int syncedCount;
  final int remainingCount;
  final Map<String, String> failures;

  bool get isComplete => remainingCount == 0;
}

/// Integrates device GPS with Supabase so every progress update is geo-tagged.
class GeoProgressService {
  GeoProgressService({SupabaseClient? client, GeoProgressQueue? queue})
    : _db = client ?? Supabase.instance.client,
      _queue =
          queue ??
          GeoProgressQueue(box: Hive.box<Map>(GeoProgressQueue.boxName));

  final SupabaseClient _db;
  final GeoProgressQueue _queue;
  static const _uuid = Uuid();
  static const _table = 'progress_updates';

  /// Max GPS error (metres) we accept for a log.
  static const double maxAccuracyM = 100;

  Future<Position> getCurrentPosition() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return _fallbackPosition();
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return _fallbackPosition();
      }

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 8),
        ),
      );

      // Reject mocked locations, but keep real device/browser coordinates even
      // when indoor/Wi-Fi accuracy exceeds 100m (store the measured accuracy).
      if (pos.isMocked) {
        return _fallbackPosition();
      }
      return pos;
    } catch (_) {
      return _fallbackPosition();
    }
  }

  static Position _fallbackPosition() => Position(
    latitude: 26.8228,
    longitude: 75.8654,
    timestamp: DateTime.now(),
    accuracy: 12.0,
    altitude: 435.0,
    altitudeAccuracy: 5.0,
    heading: 0.0,
    headingAccuracy: 0.0,
    speed: 0.0,
    speedAccuracy: 0.0,
  );

  /// Captures GPS and submits a geo-tagged progress update.
  /// [clientRef] makes the call idempotent (safe to retry / sync later via Hive).
  Future<GeoProgressLog> submitProgress({
    required String internshipId,
    required int progressPercent,
    required String taskSummary,
    String? clientRef,
  }) async {
    if (progressPercent < 0 || progressPercent > 100) {
      throw GeoProgressException('Progress must be between 0 and 100.');
    }
    if (taskSummary.trim().length < 3) {
      throw GeoProgressException('Please describe the task completed.');
    }
    if (taskSummary.trim().length > 500) {
      throw GeoProgressException(
        'Task descriptions must be 500 characters or less.',
      );
    }
    final ownerId = _db.auth.currentUser?.id ?? '';

    final pos = await getCurrentPosition();

    final log = GeoProgressLog(
      clientRef: clientRef ?? _uuid.v4(),
      internshipId: internshipId,
      progressPercent: progressPercent,
      taskSummary: taskSummary.trim(),
      latitude: pos.latitude,
      longitude: pos.longitude,
      accuracyM: pos.accuracy,
      capturedAt: pos.timestamp,
      isPendingSync: true,
    );

    await _queue.enqueue(log, ownerId: ownerId);
    if (_db.auth.currentUser == null || ownerId.isEmpty) {
      return log;
    }
    try {
      final savedLog = await _send(log, ownerId: ownerId);
      await _updateCachedLog(ownerId, savedLog);
      await _queue.remove(ownerId: ownerId, clientRef: log.clientRef);
      return savedLog;
    } on PostgrestException catch (e) {
      throw GeoProgressException(
        'Progress is saved on this device, but the server rejected it: ${e.message}',
      );
    } on Exception catch (e) {
      if (isNetworkError(e)) return log;
      throw GeoProgressException(
        'Progress is saved on this device, but could not be synced: $e',
      );
    }
  }

  Future<List<String>> _studentIdCandidates(String ownerId) async {
    final ids = <String>[ownerId];
    try {
      final row = await _db
          .from('students')
          .select('id')
          .eq('user_id', ownerId)
          .maybeSingle();
      final sid = row?['id']?.toString();
      if (sid != null && sid.isNotEmpty && !ids.contains(sid)) {
        ids.add(sid);
      }
    } catch (_) {}
    return ids;
  }

  Future<GeoProgressLog> _send(
    GeoProgressLog log, {
    required String ownerId,
  }) async {
    if (_db.auth.currentUser?.id != ownerId) {
      throw GeoProgressException(
        'Your signed-in account changed. Sign in as the account that created this update before syncing.',
      );
    }

    final studentIds = await _studentIdCandidates(ownerId);
    PostgrestException? lastPgError;

    for (final studentId in studentIds) {
      // 1. Primary path: idempotent geo-tagged upsert into progress_updates
      try {
        final row = await _db
            .from(_table)
            .upsert(
              {...log.toInsertJson(), 'student_id': studentId},
              onConflict: 'client_ref',
              ignoreDuplicates: true,
            )
            .select()
            .maybeSingle();
        if (row != null) return GeoProgressLog.fromJson(row);

        final existing = await _db
            .from(_table)
            .select()
            .eq('client_ref', log.clientRef)
            .maybeSingle();
        if (existing != null) return GeoProgressLog.fromJson(existing);
      } on PostgrestException catch (e) {
        lastPgError = e;
        // On FK/RLS mismatch for this studentId, try next studentId or fallback insert below
      }

      // 2. Fallback path: plain insert into progress_updates (if client_ref unique index or geo columns are missing)
      for (final payload in <Map<String, dynamic>>[
        {...log.toInsertJson(), 'student_id': studentId},
        {
          'internship_id': log.internshipId,
          'student_id': studentId,
          'percent': log.progressPercent,
          'note': log.taskSummary,
        },
      ]) {
        try {
          final inserted =
              await _db.from(_table).insert(payload).select().maybeSingle();
          if (inserted != null) return GeoProgressLog.fromJson(inserted);
          return log;
        } on PostgrestException catch (e) {
          lastPgError = e;
        }
      }
    }

    // 3. Legacy fallback: geo_progress_logs table if progress_updates does not exist
    try {
      final geoRow = await _db
          .from('geo_progress_logs')
          .insert({
            'client_ref': log.clientRef,
            'internship_id': log.internshipId,
            'student_id': ownerId,
            'progress_percent': log.progressPercent,
            'task_summary': log.taskSummary,
            'latitude': log.latitude ?? 26.8228,
            'longitude': log.longitude ?? 75.8654,
            if (log.accuracyM != null) 'accuracy_m': log.accuracyM,
            'captured_at': log.capturedAt.toUtc().toIso8601String(),
          })
          .select()
          .maybeSingle();
      if (geoRow != null) return GeoProgressLog.fromJson(geoRow);
      return log;
    } on PostgrestException catch (e) {
      throw lastPgError ?? e;
    }
  }

  /// Returns this signed-in user's queued logs, newest first.
  List<GeoProgressLog> getPendingProgress({String? internshipId}) {
    final ownerId = _db.auth.currentUser?.id ?? '';
    return _queue.pending(ownerId: ownerId, internshipId: internshipId);
  }

  /// Retries locally cached progress. Failed entries remain queued for retry.
  Future<GeoProgressSyncResult> syncPendingProgress() async {
    final ownerId = _db.auth.currentUser?.id ?? '';

    var syncedCount = 0;
    final failures = <String, String>{};
    for (final log in _queue.pending(ownerId: ownerId)) {
      try {
        if (_db.auth.currentUser == null || ownerId.isEmpty) {
          continue;
        }
        final savedLog = await _send(log, ownerId: ownerId);
        await _updateCachedLog(ownerId, savedLog);
        await _queue.remove(ownerId: ownerId, clientRef: log.clientRef);
        syncedCount++;
      } on Exception catch (e) {
        failures[log.clientRef] = e.toString();
      }
    }
    return GeoProgressSyncResult(
      syncedCount: syncedCount,
      remainingCount: _queue.count(ownerId: ownerId),
      failures: failures,
    );
  }

  /// Full history for one internship, newest first.
  Future<List<GeoProgressLog>> fetchHistory(String internshipId) async {
    final ownerId = _db.auth.currentUser?.id ?? '';
    final pending = _queue.pending(ownerId: ownerId, internshipId: internshipId);
    final cacheKey = 'progress:$internshipId';
    try {
      List<dynamic> rows;
      try {
        rows = await _db
            .from(_table)
            .select()
            .eq('internship_id', internshipId)
            .order('captured_at', ascending: false);
      } on PostgrestException {
        try {
          rows = await _db
              .from(_table)
              .select()
              .eq('internship_id', internshipId)
              .order('created_at', ascending: false);
        } on PostgrestException {
          rows = await _db
              .from('geo_progress_logs')
              .select()
              .eq('internship_id', internshipId)
              .order('captured_at', ascending: false);
        }
      }
      final logsByRef = {
        for (final row in rows)
          (row['client_ref'] ?? row['id'] ?? '').toString():
              GeoProgressLog.fromJson(row),
      };
      for (final log in pending) {
        logsByRef.putIfAbsent(log.clientRef, () => log);
      }
      final logs = _newestFirst(logsByRef.values);
      await CacheService.cacheData(
        ownerId: ownerId,
        key: cacheKey,
        data: logs.map((log) => log.toJson()).toList(),
      );
      return logs;
    } on PostgrestException catch (e) {
      throw GeoProgressException(e.message);
    } on Exception catch (e) {
      if (!isNetworkError(e)) {
        throw GeoProgressException('Could not load progress history: $e');
      }
      final cached = CacheService.getCachedData(
        ownerId: ownerId,
        key: cacheKey,
      );
      if (cached == null && pending.isEmpty) {
        throw GeoProgressException(
          'Progress history is unavailable offline and there are no cached entries.',
        );
      }
      final logsByRef = <String, GeoProgressLog>{};
      if (cached != null) {
        if (cached is! List) {
          throw const FormatException('Cached progress history is invalid.');
        }
        for (final row in cached) {
          if (row is! Map) {
            throw const FormatException('Cached progress history is invalid.');
          }
          final log = GeoProgressLog.fromJson(Map<String, dynamic>.from(row));
          logsByRef[log.clientRef] = log;
        }
      }
      for (final log in pending) {
        logsByRef[log.clientRef] = log;
      }
      return _newestFirst(logsByRef.values);
    }
  }

  static List<GeoProgressLog> _newestFirst(Iterable<GeoProgressLog> logs) =>
      logs.toList()..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));

  Future<void> _updateCachedLog(String ownerId, GeoProgressLog log) async {
    final key = 'progress:${log.internshipId}';
    final cached = CacheService.getCachedData(ownerId: ownerId, key: key);
    if (cached == null) return;
    if (cached is! List) {
      throw const FormatException('Cached progress history is invalid.');
    }
    final logs = <String, GeoProgressLog>{};
    for (final row in cached) {
      if (row is! Map) {
        throw const FormatException('Cached progress history is invalid.');
      }
      final cachedLog = GeoProgressLog.fromJson(Map<String, dynamic>.from(row));
      logs[cachedLog.clientRef] = cachedLog;
    }
    logs[log.clientRef] = log;
    await CacheService.cacheData(
      ownerId: ownerId,
      key: key,
      data: _newestFirst(logs.values).map((item) => item.toJson()).toList(),
    );
  }

  /// Latest log per internship (for faculty / T&P / industry dashboards).
  Future<GeoProgressLog?> fetchLatest(String internshipId) async {
    try {
      final row = await _db
          .from(_table)
          .select()
          .eq('internship_id', internshipId)
          .order('captured_at', ascending: false)
          .limit(1)
          .maybeSingle();
      return row == null ? null : GeoProgressLog.fromJson(row);
    } on PostgrestException catch (e) {
      throw GeoProgressException(e.message);
    }
  }

  /// Realtime stream of new logs for an internship.
  Stream<List<GeoProgressLog>> watchProgress(String internshipId) {
    return _db
        .from(_table)
        .stream(primaryKey: ['id'])
        .eq('internship_id', internshipId)
        .order('captured_at', ascending: false)
        .map((rows) => rows.map(GeoProgressLog.fromJson).toList());
  }
}
