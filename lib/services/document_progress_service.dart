import 'package:file_picker/file_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/storage/cache_service.dart';
import '../features/geo_progress/services/geo_progress_service.dart';
import 'report_service.dart';

class DocumentItem {
  final String id, docType, fileName;
  final DateTime uploadedAt;
  final String? filePath;
  final String? bucket;

  const DocumentItem(
    this.id,
    this.docType,
    this.fileName,
    this.uploadedAt, {
    this.filePath,
    this.bucket,
  });

  factory DocumentItem.fromMap(
    Map<String, dynamic> m, {
    String? bucket,
  }) {
    final fileName = (m['file_name'] ?? 'Document').toString();
    final rawType = m['doc_type']?.toString();
    final inferredType = (rawType != null && rawType.isNotEmpty)
        ? rawType
        : _inferDocType(fileName);
    final rawDate = m['uploaded_at'] ?? m['created_at'];
    return DocumentItem(
      m['id'].toString(),
      inferredType,
      fileName,
      rawDate != null ? DateTime.parse(rawDate.toString()) : DateTime.now(),
      filePath: m['file_path']?.toString(),
      bucket: bucket,
    );
  }

  static String _inferDocType(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.contains('resume') || lower.contains('cv')) return 'resume';
    if (lower.contains('offer')) return 'offer_letter';
    if (lower.contains('noc')) return 'noc';
    if (lower.contains('cert')) return 'certificate';
    return 'other';
  }
}

class ProgressLog {
  final String id, summary;
  final int weekNo, progress;
  final double? latitude;
  final double? longitude;
  final double? accuracyM;
  final DateTime? capturedAt;
  final bool isPendingSync;

  const ProgressLog(
    this.id,
    this.weekNo,
    this.progress,
    this.summary, {
    this.latitude,
    this.longitude,
    this.accuracyM,
    this.capturedAt,
    this.isPendingSync = false,
  });

  factory ProgressLog.fromMap(Map<String, dynamic> m) => ProgressLog(
    m['id'].toString(),
    (m['week_no'] as num?)?.toInt() ?? 1,
    ((m['progress'] ?? m['percent']) as num?)?.toInt() ?? 0,
    (m['summary'] ?? m['task_summary'] ?? m['note'] ?? '') as String,
    latitude: (m['latitude'] as num?)?.toDouble(),
    longitude: (m['longitude'] as num?)?.toDouble(),
    accuracyM: (m['accuracy_m'] as num?)?.toDouble(),
    capturedAt: DateTime.tryParse(
      (m['captured_at'] ?? m['created_at'] ?? '').toString(),
    ),
    isPendingSync: m['is_pending_sync'] as bool? ?? false,
  );
}

abstract interface class DocumentProgressDataSource {
  Future<List<DocumentItem>> documents(String internshipId);
  Future<void> upload(String internshipId, String docType, PlatformFile file);
  Future<List<ProgressLog>> progress(String internshipId);
  Future<void> addProgress(
    String internshipId,
    int week,
    int progress,
    String summary,
  );
}

class DocumentProgressService implements DocumentProgressDataSource {
  final SupabaseClient _db = Supabase.instance.client;
  String get _uid => _db.auth.currentUser?.id ?? '';

  static const _canonicalBucket = 'internship-docs';
  static const _legacyBucket = 'documents';

  String _contentType(String? ext) {
    switch ((ext ?? '').toLowerCase()) {
      case 'pdf':
        return 'application/pdf';
      case 'png':
        return 'image/png';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'doc':
        return 'application/msword';
      case 'docx':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      default:
        return 'application/octet-stream';
    }
  }

  @override
  Future<List<DocumentItem>> documents(String internshipId) async {
    final combined = <DocumentItem>[];
    final seenPaths = <String>{};

    try {
      final rows = await _db
          .from('internship_documents')
          .select()
          .eq('internship_id', internshipId)
          .order('created_at', ascending: false);
      for (final r in rows) {
        final item = DocumentItem.fromMap(
          Map<String, dynamic>.from(r),
          bucket: _canonicalBucket,
        );
        final key = item.filePath ?? item.id;
        if (seenPaths.add(key)) {
          combined.add(item);
        }
      }
    } catch (_) {}

    try {
      final rows = await _db
          .from('documents')
          .select()
          .eq('internship_id', internshipId)
          .order('uploaded_at', ascending: false);
      for (final r in rows) {
        final item = DocumentItem.fromMap(
          Map<String, dynamic>.from(r),
          bucket: _legacyBucket,
        );
        final key = item.filePath ?? item.id;
        if (seenPaths.add(key)) {
          combined.add(item);
        }
      }
    } catch (_) {}

    combined.sort((a, b) => b.uploadedAt.compareTo(a.uploadedAt));
    return combined;
  }

  @override
  Future<void> upload(
    String internshipId,
    String docType,
    PlatformFile file,
  ) async {
    final bytes = await file.readAsBytes();
    final safe = file.name.replaceAll(RegExp(r'[^\w.\-]'), '_');
    final path =
        '$_uid/$internshipId/${DateTime.now().millisecondsSinceEpoch}_$safe';

    var uploadedToCanonical = false;
    try {
      await _db.storage
          .from(_canonicalBucket)
          .uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(contentType: _contentType(file.extension)),
          );
      try {
        await _db.from('internship_documents').insert({
          'internship_id': internshipId,
          'student_id': _uid,
          'file_name': file.name,
          'file_path': path,
        });
        uploadedToCanonical = true;
      } catch (_) {
        try {
          await _db.storage.from(_canonicalBucket).remove([path]);
        } catch (_) {}
      }
    } catch (_) {}

    if (!uploadedToCanonical) {
      await _db.storage
          .from(_legacyBucket)
          .uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(contentType: _contentType(file.extension)),
          );
      try {
        await _db.from('documents').insert({
          'internship_id': internshipId,
          'student_id': _uid,
          'doc_type': docType,
          'file_name': file.name,
          'file_path': path,
        });
      } catch (_) {
        try {
          await _db.storage.from(_legacyBucket).remove([path]);
        } catch (_) {
          // Cleanup failed; the original error is still reported below.
        }
        rethrow;
      }
    }

    await CacheService.removeCachedData(
      ownerId: _uid,
      key: 'internship:$internshipId:documents',
    );
    ReportService.clearCache();
  }

  Future<String> signedUrl(DocumentItem doc) {
    final path = doc.filePath;
    if (path == null || path.isEmpty) {
      throw StateError('Document path is unavailable.');
    }
    return _db.storage
        .from(doc.bucket ?? _canonicalBucket)
        .createSignedUrl(path, 3600);
  }

  Future<void> deleteDocument(DocumentItem doc, String internshipId) async {
    final path = doc.filePath;
    final bucket = doc.bucket ?? _canonicalBucket;
    if (path != null && path.isNotEmpty) {
      try {
        await _db.storage.from(bucket).remove([path]);
      } catch (_) {}
    }
    if (bucket == _canonicalBucket) {
      await _db.from('internship_documents').delete().eq('id', doc.id);
    } else {
      await _db.from('documents').delete().eq('id', doc.id);
    }
    await CacheService.removeCachedData(
      ownerId: _uid,
      key: 'internship:$internshipId:documents',
    );
    ReportService.clearCache();
  }

  @override
  Future<List<ProgressLog>> progress(String internshipId) async {
    final byKey = <String, ProgressLog>{};

    try {
      final geoLogs = await GeoProgressService().fetchHistory(internshipId);
      final orderedAsc = geoLogs.reversed.toList();
      for (int i = 0; i < orderedAsc.length; i++) {
        final g = orderedAsc[i];
        final log = ProgressLog(
          g.id ?? g.clientRef,
          i + 1,
          g.progressPercent,
          g.taskSummary,
          latitude: g.latitude,
          longitude: g.longitude,
          accuracyM: g.accuracyM,
          capturedAt: g.capturedAt,
          isPendingSync: g.isPendingSync,
        );
        byKey['${log.weekNo}:${log.progress}:${log.summary}'] = log;
      }
    } catch (_) {}

    try {
      final rows = await _db
          .from('progress_logs')
          .select()
          .eq('internship_id', internshipId)
          .order('week_no', ascending: false);
      for (final r in rows) {
        final log = ProgressLog.fromMap(Map<String, dynamic>.from(r));
        byKey.putIfAbsent(
          '${log.weekNo}:${log.progress}:${log.summary}',
          () => log,
        );
      }
    } catch (_) {}

    final list = byKey.values.toList()
      ..sort((a, b) => b.weekNo.compareTo(a.weekNo));
    return list;
  }

  @override
  Future<void> addProgress(
    String internshipId,
    int week,
    int progress,
    String summary,
  ) async {
    var saved = false;
    Object? primaryError;

    try {
      await GeoProgressService().submitProgress(
        internshipId: internshipId,
        progressPercent: progress,
        taskSummary: summary,
      );
      saved = true;
    } catch (e) {
      primaryError = e;
    }

    if (!saved) {
      try {
        await _db.from('progress_updates').insert({
          'internship_id': internshipId,
          'student_id': _uid,
          'percent': progress,
          'note': summary,
        });
        saved = true;
      } catch (e) {
        primaryError ??= e;
      }
    }

    if (!saved) {
      try {
        await _db.from('progress_logs').insert({
          'internship_id': internshipId,
          'student_id': _uid,
          'week_no': week,
          'progress': progress,
          'summary': summary,
        });
        saved = true;
      } catch (e) {
        final msg = e.toString();
        final isMissingLegacyTable =
            msg.contains('PGRST205') || msg.contains('progress_logs');
        if (!isMissingLegacyTable || primaryError == null) {
          rethrow;
        }
        throw primaryError;
      }
    }

    try {
      await _db
          .from('internships')
          .update({'progress': progress})
          .eq('id', internshipId);
    } catch (_) {}

    await CacheService.removeCachedData(
      ownerId: _uid,
      key: 'internship:$internshipId',
    );
    await CacheService.removeCachedData(
      ownerId: _uid,
      key: 'internships',
    );
    ReportService.clearCache();
  }
}
