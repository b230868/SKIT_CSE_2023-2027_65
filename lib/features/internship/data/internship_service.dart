import 'package:file_picker/file_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/network/network_errors.dart';
import '../../../core/storage/cache_service.dart';
import '../../../core/utils.dart';
import '../../../services/notification_service.dart';
import '../models/internship.dart';

class InternshipService {
  InternshipService({SupabaseClient? client}) : _customClient = client;

  static const _bucket = 'internship-docs';
  final SupabaseClient? _customClient;
  SupabaseClient get _c => _customClient ?? Supabase.instance.client;

  String get _uid {
    try {
      return _c.auth.currentUser?.id ?? '';
    } catch (_) {
      return '';
    }
  }

  // Holds in-memory internship submissions created during local sessions
  static final List<Internship> _localInternships = [];

  static List<Internship> get sampleInternships => const <Internship>[];

  Future<List<String>> _resolveStudentKeys(String ownerId) async {
    final keys = <String>[ownerId];
    try {
      final row = await _c
          .from('students')
          .select('id')
          .eq('user_id', ownerId)
          .maybeSingle();
      final sid = row?['id']?.toString();
      if (sid != null && sid.isNotEmpty && !keys.contains(sid)) {
        keys.add(sid);
      }
    } catch (_) {}
    return keys;
  }

  Future<List<Internship>> _reconcileApprovalStatuses(
    List<Internship> items,
  ) async {
    if (items.isEmpty) return items;
    final pendingIds = items
        .where((i) => i.status.toLowerCase() == 'pending' && i.id.isNotEmpty)
        .map((i) => i.id)
        .toList();
    if (pendingIds.isEmpty) return items;

    try {
      final reviewRows = await _c
          .from('approval_reviews')
          .select('internship_id, status, review_stage, created_at')
          .inFilter('internship_id', pendingIds)
          .order('created_at', ascending: false);

      final latestStatusByInternship = <String, String>{};
      for (final raw in reviewRows as List) {
        final row = Map<String, dynamic>.from(raw as Map);
        final iid = row['internship_id']?.toString() ?? '';
        final status = row['status']?.toString().toLowerCase().trim() ?? '';
        if (iid.isEmpty || status.isEmpty) continue;
        latestStatusByInternship.putIfAbsent(iid, () => status);
      }

      if (latestStatusByInternship.isEmpty) return items;

      return items.map((item) {
        final resolved = latestStatusByInternship[item.id];
        if (resolved == 'approved' || resolved == 'rejected') {
          return item.copyWith(status: resolved);
        }
        return item;
      }).toList();
    } catch (_) {
      return items;
    }
  }

  // ---------- internships ----------
  Future<List<Internship>> fetchMine() async {
    final ownerId = _uid;
    User? user;
    try {
      user = _c.auth.currentUser;
    } catch (_) {
      user = null;
    }
    if (user == null || ownerId.isEmpty) {
      return _localInternships;
    }
    try {
      final studentKeys = await _resolveStudentKeys(ownerId);
      List<dynamic> data;
      try {
        data = await _c
            .from('internships')
            .select()
            .inFilter('student_id', studentKeys)
            .order('created_at', ascending: false);
      } catch (_) {
        data = await _c
            .from('internships')
            .select()
            .eq('student_id', ownerId)
            .order('created_at', ascending: false);
      }

      var remoteList = data
          .map<Internship>((e) => Internship.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList();
      remoteList = await _reconcileApprovalStatuses(remoteList);

      final combined = [..._localInternships, ...remoteList];
      if (combined.isNotEmpty) {
        try {
          await CacheService.cacheData(
            ownerId: ownerId,
            key: 'internships',
            data: combined.map(_internshipToMap).toList(),
          );
        } catch (_) {}
      }
      return combined;
    } on Exception catch (error) {
      if (!isNetworkError(error)) return _localInternships;
      try {
        final cached = CacheService.getCachedData(
          ownerId: ownerId,
          key: 'internships',
        );
        if (cached == null) return _localInternships;
        return _asMapList(cached).map(Internship.fromMap).toList();
      } catch (_) {
        return _localInternships;
      }
    }
  }

  Future<Internship> fetchOne(String id) async {
    final localMatch = _localInternships.where((i) => i.id == id);
    if (localMatch.isNotEmpty) return localMatch.first;

    final ownerId = _uid;
    try {
      final data = await _c.from('internships').select().eq('id', id).single();
      final internship = Internship.fromMap(data);
      if (ownerId.isNotEmpty) {
        await CacheService.cacheData(
          ownerId: ownerId,
          key: 'internship:$id',
          data: _internshipToMap(internship),
        );
      }
      return internship;
    } on Exception {
      if (ownerId.isNotEmpty) {
        final cached = CacheService.getCachedData(
          ownerId: ownerId,
          key: 'internship:$id',
        );
        if (cached != null) {
          return Internship.fromMap(Map<String, dynamic>.from(cached as Map));
        }
      }
      rethrow;
    }
  }

  Future<void> _ensureProfileExists() async {
    try {
      final user = _c.auth.currentUser;
      if (user == null) return;
      final existing = await _c
          .from('profiles')
          .select('id')
          .eq('id', user.id)
          .maybeSingle();
      if (existing == null) {
        final meta = user.userMetadata ?? {};
        final fullName = (meta['full_name'] ?? meta['name'] ?? 'Student').toString().trim();
        final role = meta['role']?.toString().trim() ?? 'student';
        final enrollmentNo = meta['enrollment_no']?.toString().trim() ?? meta['roll_number']?.toString().trim();
        final branch = meta['branch']?.toString().trim() ?? 'CSE';

        final payload = <String, dynamic>{
          'id': user.id,
          'full_name': fullName.isNotEmpty ? fullName : 'Student',
          'role': role,
          'branch': branch,
          'department': branch,
        };
        if (enrollmentNo != null && enrollmentNo.isNotEmpty) {
          payload['enrollment_no'] = enrollmentNo;
        }
        if (user.email != null) {
          payload['email'] = user.email;
        }

        await _c.from('profiles').upsert(payload);
      }

      // Also ensure student record exists if students table is in use
      try {
        final existingStudent = await _c
            .from('students')
            .select('id')
            .eq('user_id', user.id)
            .maybeSingle();
        if (existingStudent == null) {
          final meta = user.userMetadata ?? {};
          final roll = meta['enrollment_no']?.toString().trim() ??
              meta['roll_number']?.toString().trim() ??
              'ENR-${user.id.substring(0, 8)}';
          final dept = meta['branch']?.toString().trim() ?? 'CSE';
          await _c.from('students').insert({
            'user_id': user.id,
            'roll_number': roll,
            'department': dept,
          });
        }
      } catch (_) {}
    } catch (_) {
      // Non-blocking fallback: server-side auth trigger remains authoritative
    }
  }

  Future<void> create({
    required String companyName,
    required String title,
    String? description,
    required String mode,
    required DateTime startDate,
    required DateTime endDate,
    String status = 'pending',
  }) async {
    final user = _c.auth.currentUser;
    if (user != null) {
      await _ensureProfileExists();

      // Check whether public.students has a separate id for this user
      String targetStudentId = user.id;
      String? resolvedStudentTableId;
      try {
        final sRow = await _c
            .from('students')
            .select('id')
            .eq('user_id', user.id)
            .maybeSingle();
        if (sRow != null && sRow['id'] != null) {
          resolvedStudentTableId = sRow['id'].toString();
        }
      } catch (_) {}

      final payload = <String, dynamic>{
        'student_id': targetStudentId,
        'company_name': companyName.trim(),
        'title': title.trim(),
        'mode': mode.toLowerCase().trim(),
        'start_date': isoDate(startDate),
        'end_date': isoDate(endDate),
        'status': status.toLowerCase().trim(),
        'progress': 0,
      };
      if (description != null && description.trim().isNotEmpty) {
        payload['description'] = description.trim();
      }

      String? insertedId;
      try {
        final inserted =
            await _c.from('internships').insert(payload).select('id').maybeSingle();
        insertedId = inserted?['id']?.toString();
      } catch (err) {
        // If foreign key constraint requires students(id) rather than profiles(id), retry
        if (resolvedStudentTableId != null && resolvedStudentTableId != targetStudentId) {
          payload['student_id'] = resolvedStudentTableId;
          final inserted =
              await _c.from('internships').insert(payload).select('id').maybeSingle();
          insertedId = inserted?['id']?.toString();
        } else {
          rethrow;
        }
      }

      try {
        final meta = user.userMetadata ?? {};
        final studentName =
            (meta['full_name'] ?? meta['name'])?.toString().trim();
        await NotificationService.notifyFacultyForInternship(
          studentId: user.id,
          companyName: companyName,
          title: title,
          internshipId: insertedId,
          studentName: studentName,
          client: _c,
        );
      } catch (_) {}

      await _invalidateInternshipCache();
      return;
    }

    // Local / offline handling when no Supabase session is active
    final localId = 'local-intern-${DateTime.now().millisecondsSinceEpoch}';
    final localInternship = Internship(
      id: localId,
      studentId: _uid,
      companyName: companyName.trim(),
      title: title.trim(),
      description: description?.trim(),
      mode: mode.toLowerCase().trim(),
      startDate: startDate,
      endDate: endDate,
      status: status.toLowerCase().trim(),
      progress: 0,
      createdAt: DateTime.now(),
    );
    _localInternships.insert(0, localInternship);
    await CacheService.cacheData(
      ownerId: _uid,
      key: 'internships',
      data: _localInternships.map(_internshipToMap).toList(),
    );
    await _invalidateInternshipCache();
  }

  Future<void> update(
    String id, {
    required String companyName,
    required String title,
    String? description,
    required String mode,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    final localIndex = _localInternships.indexWhere((i) => i.id == id);
    if (localIndex != -1) {
      final prev = _localInternships[localIndex];
      _localInternships[localIndex] = Internship(
        id: prev.id,
        studentId: prev.studentId,
        companyName: companyName,
        title: title,
        description: description,
        mode: mode,
        startDate: startDate,
        endDate: endDate,
        status: prev.status,
        progress: prev.progress,
        createdAt: prev.createdAt,
      );
    }
    if (_c.auth.currentUser != null && !id.startsWith('local-')) {
      await _c
          .from('internships')
          .update({
            'company_name': companyName,
            'title': title,
            'description': description,
            'mode': mode.toLowerCase().trim(),
            'start_date': isoDate(startDate),
            'end_date': isoDate(endDate),
          })
          .eq('id', id);
    }
    await _invalidateInternshipCache(id);
  }

  Future<void> delete(String id) async {
    _localInternships.removeWhere((i) => i.id == id);
    if (_c.auth.currentUser != null && !id.startsWith('local-')) {
      await _c.from('internships').delete().eq('id', id);
    }
    await _invalidateInternshipCache(id);
  }

  // ---------- progress ----------
  Future<List<ProgressUpdate>> fetchProgress(String internshipId) async {
    final ownerId = _uid;
    try {
      final data = await _c
          .from('progress_updates')
          .select()
          .eq('internship_id', internshipId)
          .order('created_at', ascending: false);
      final updates = data.map<ProgressUpdate>(ProgressUpdate.fromMap).toList();
      await CacheService.cacheData(
        ownerId: ownerId,
        key: 'internship:$internshipId:progress',
        data: updates.map(_progressToMap).toList(),
      );
      return updates;
    } on Exception catch (error) {
      if (!isNetworkError(error)) rethrow;
      final cached = CacheService.getCachedData(
        ownerId: ownerId,
        key: 'internship:$internshipId:progress',
      );
      if (cached == null) rethrow;
      return _asMapList(cached).map(ProgressUpdate.fromMap).toList();
    }
  }

  Future<void> addProgress(
    String internshipId,
    String note,
    int percent,
  ) async {
    await _c.from('progress_updates').insert({
      'internship_id': internshipId,
      'student_id': _uid,
      'note': note,
      'percent': percent,
    });
    await _invalidateInternshipCache(internshipId);
  }

  // ---------- documents ----------
  Future<List<InternshipDocument>> fetchDocuments(String internshipId) async {
    final ownerId = _uid;
    try {
      final data = await _c
          .from('internship_documents')
          .select()
          .eq('internship_id', internshipId)
          .order('created_at', ascending: false);
      final documents = data
          .map<InternshipDocument>(InternshipDocument.fromMap)
          .toList();
      if (documents.isNotEmpty) {
        await CacheService.cacheData(
          ownerId: ownerId,
          key: 'internship:$internshipId:documents',
          data: documents.map(_documentToMap).toList(),
        );
        return documents;
      }
    } catch (_) {}
    return [];
  }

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

  Future<void> uploadDocument(String internshipId, PlatformFile file) async {
    final bytes = await file.readAsBytes();

    final safeName = file.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final path =
        '$_uid/$internshipId/${DateTime.now().millisecondsSinceEpoch}_$safeName';

    await _c.storage
        .from(_bucket)
        .uploadBinary(
          path,
          bytes,
          fileOptions: FileOptions(contentType: _contentType(file.extension)),
        );

    await _c.from('internship_documents').insert({
      'internship_id': internshipId,
      'student_id': _uid,
      'file_name': file.name,
      'file_path': path,
    });
    await CacheService.removeCachedData(
      ownerId: _uid,
      key: 'internship:$internshipId:documents',
    );
  }

  Future<String> signedUrl(String path) {
    return _c.storage.from(_bucket).createSignedUrl(path, 3600);
  }

  Future<void> deleteDocument(
    InternshipDocument doc, {
    required String internshipId,
  }) async {
    await _c.storage.from(_bucket).remove([doc.filePath]);
    await _c.from('internship_documents').delete().eq('id', doc.id);
    await CacheService.removeCachedData(
      ownerId: _uid,
      key: 'internship:$internshipId:documents',
    );
  }

  Future<void> _invalidateInternshipCache([String? id]) async {
    final ownerId = _uid;
    await CacheService.removeCachedData(ownerId: ownerId, key: 'internships');
    if (id == null) return;
    await CacheService.removeCachedData(
      ownerId: ownerId,
      key: 'internship:$id',
    );
    await CacheService.removeCachedData(
      ownerId: ownerId,
      key: 'internship:$id:progress',
    );
    await CacheService.removeCachedData(
      ownerId: ownerId,
      key: 'internship:$id:documents',
    );
  }

  static List<Map<String, dynamic>> _asMapList(Object data) {
    if (data is! List) {
      throw const FormatException('Cached data has an invalid format.');
    }
    return data.map((item) {
      if (item is! Map) {
        throw const FormatException('Cached data has an invalid format.');
      }
      return Map<String, dynamic>.from(item);
    }).toList();
  }

  static Map<String, dynamic> _internshipToMap(Internship internship) => {
    'id': internship.id,
    'student_id': internship.studentId,
    'company_name': internship.companyName,
    'title': internship.title,
    'description': internship.description,
    'mode': internship.mode,
    'start_date': internship.startDate.toIso8601String(),
    'end_date': internship.endDate.toIso8601String(),
    'status': internship.status,
    'progress': internship.progress,
    'created_at': internship.createdAt.toIso8601String(),
  };

  static Map<String, dynamic> _progressToMap(ProgressUpdate update) => {
    'id': update.id,
    'note': update.note,
    'percent': update.percent,
    'created_at': update.createdAt.toIso8601String(),
  };

  static Map<String, dynamic> _documentToMap(InternshipDocument document) => {
    'id': document.id,
    'file_name': document.fileName,
    'file_path': document.filePath,
    'created_at': document.createdAt.toIso8601String(),
  };
}
