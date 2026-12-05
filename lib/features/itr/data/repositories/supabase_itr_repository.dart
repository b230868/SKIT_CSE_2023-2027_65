import 'dart:typed_data';

import 'package:prashikshan/features/industry/data/models/evaluation_model.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../services/notification_service.dart';
import '../models/itr_model.dart';
import 'itr_repository.dart';

class SupabaseItrRepository implements ItrRepository {
  SupabaseItrRepository({SupabaseClient? client}) : _customClient = client;

  final SupabaseClient? _customClient;

  SupabaseClient get _client => _customClient ?? Supabase.instance.client;

  static const String _bucketName = 'itr-files';

  @override
  Future<List<ItrModel>> getItrs() async {
    final User? user;
    try {
      user = _client.auth.currentUser;
    } catch (_) {
      return [];
    }

    if (user == null) {
      return [];
    }

    final student = await _client
        .from('students')
        .select('id')
        .eq('user_id', user.id)
        .maybeSingle();

    final studentId = student?['id']?.toString() ?? user.id;

    // Ensure every internship belonging to this student has at least a draft ITR record
    try {
      final internships = await _client
          .from('internships')
          .select('id')
          .or('student_id.eq.$studentId,student_id.eq.${user.id}');

      final existingItrs = await _client
          .from('itrs')
          .select('internship_id')
          .or('student_id.eq.$studentId,student_id.eq.${user.id}');

      final existingInternshipIds = (existingItrs as List)
          .map((e) => e['internship_id']?.toString())
          .whereType<String>()
          .toSet();

      for (final intern in (internships as List)) {
        final internId = intern['id']?.toString();
        if (internId != null && !existingInternshipIds.contains(internId)) {
          await _client
              .from('itrs')
              .upsert(
                {
                  'internship_id': internId,
                  'student_id': studentId,
                  'status': 'draft',
                },
                onConflict: 'internship_id',
                ignoreDuplicates: true,
              );
        }
      }
    } catch (_) {
      // Non-blocking if auto-draft creation encounters a transient issue
    }

    dynamic data;
    try {
      data = await _client
          .from('itrs')
          .select('''
            id,
            internship_id,
            student_id,
            status,
            content,
            work_done,
            technologies_used,
            key_learnings,
            challenges_faced,
            document_path,
            project_zip_path,
            presentation_path,
            submitted_at,
            reviewer_id,
            reviewer_name,
            remarks,
            certificate_status,
            certificate_url,
            evaluation_score,
            evaluation_grade,
            internships (
              internship_title,
              title,
              company_name,
              industries (
                name
              )
            )
          ''')
          .or('student_id.eq.$studentId,student_id.eq.${user.id}')
          .order('created_at', ascending: false);
    } catch (_) {
      try {
        data = await _client
            .from('itrs')
            .select('''
              id,
              internship_id,
              student_id,
              status,
              content,
              work_done,
              technologies_used,
              key_learnings,
              challenges_faced,
              document_path,
              project_zip_path,
              presentation_path,
              submitted_at,
              reviewer_id,
              reviewer_name,
              remarks,
              internships (
                internship_title,
                title,
                company_name
              )
            ''')
            .or('student_id.eq.$studentId,student_id.eq.${user.id}')
            .order('created_at', ascending: false);
      } catch (_) {
        return [];
      }
    }

    if (data is! List) return [];

    final rowList = data
        .map<Map<String, dynamic>>(
          (item) => Map<String, dynamic>.from(item as Map),
        )
        .toList();
    final studentNames = await _resolveStudentNames(
      rowList.map((r) => r['student_id']?.toString()).whereType<String>(),
    );
    return rowList
        .map<ItrModel>((item) => _mapItr(item, studentNames: studentNames))
        .toList();
  }

  @override
  Future<ItrModel?> getItrById(String id) async {
    dynamic itr;
    try {
      itr = await _client
          .from('itrs')
          .select('''
            id,
            internship_id,
            student_id,
            status,
            content,
            work_done,
            technologies_used,
            key_learnings,
            challenges_faced,
            document_path,
            project_zip_path,
            presentation_path,
            submitted_at,
            reviewer_id,
            reviewer_name,
            remarks,
            certificate_status,
            certificate_url,
            evaluation_score,
            evaluation_grade,
            internships (
              internship_title,
              title,
              company_name,
              industries (
                name
              )
            )
          ''')
          .eq('id', id)
          .maybeSingle();
    } catch (_) {
      try {
        itr = await _client
            .from('itrs')
            .select('''
              id,
              internship_id,
              student_id,
              status,
              content,
              work_done,
              technologies_used,
              key_learnings,
              challenges_faced,
              document_path,
              project_zip_path,
              presentation_path,
              submitted_at,
              reviewer_id,
              reviewer_name,
              remarks,
              internships (
                internship_title,
                title,
                company_name
              )
            ''')
            .eq('id', id)
            .maybeSingle();
      } catch (_) {
        return null;
      }
    }

    if (itr == null) {
      return null;
    }

    final map = Map<String, dynamic>.from(itr as Map);
    final studentNames = await _resolveStudentNames([
      if (map['student_id'] != null) map['student_id'].toString(),
    ]);
    return _mapItr(map, studentNames: studentNames);
  }

  Future<Map<String, String>> _resolveStudentNames(
    Iterable<String> rawStudentIds,
  ) async {
    final ids = rawStudentIds.where((id) => id.isNotEmpty).toSet().toList();
    if (ids.isEmpty) return {};

    final Map<String, String> studentToUser = {};
    try {
      final studs = await _client
          .from('students')
          .select('id, user_id')
          .inFilter('id', ids);
      for (final s in (studs as List)) {
        final sid = s['id']?.toString();
        final uid = s['user_id']?.toString();
        if (sid != null && uid != null) studentToUser[sid] = uid;
      }
    } catch (_) {}

    final profileIds = <String>{...ids, ...studentToUser.values}.toList();
    final Map<String, String> profileNames = {};
    if (profileIds.isNotEmpty) {
      try {
        final profs = await _client
            .from('profiles')
            .select('id, full_name')
            .inFilter('id', profileIds);
        for (final p in (profs as List)) {
          final id = p['id']?.toString();
          final name = p['full_name']?.toString();
          if (id != null && name != null && name.trim().isNotEmpty) {
            profileNames[id] = name.trim();
          }
        }
      } catch (_) {}
    }

    final Map<String, String> resolved = {};
    for (final rawId in ids) {
      final name =
          profileNames[rawId] ??
          (studentToUser[rawId] != null
              ? profileNames[studentToUser[rawId]]
              : null);
      if (name != null) resolved[rawId] = name;
    }
    return resolved;
  }

  ItrModel _mapItr(
    Map<String, dynamic> item, {
    Map<String, String> studentNames = const {},
  }) {
    final internshipData = item['internships'];

    String internshipTitle = 'Unknown Internship';
    final rawStudentId = item['student_id']?.toString() ?? '';
    String studentName = studentNames[rawStudentId] ?? 'Student';
    String companyName = 'Unknown Company';

    if (internshipData is Map) {
      internshipTitle =
          internshipData['internship_title']?.toString() ??
          internshipData['title']?.toString() ??
          'Unknown Internship';

      final industryData = internshipData['industries'];

      if (industryData is Map && industryData['name'] != null) {
        companyName = industryData['name'].toString();
      } else if (internshipData['company_name'] != null) {
        companyName = internshipData['company_name'].toString();
      }

      final studentData = internshipData['students'];

      if (studentData is Map) {
        final profileData = studentData['profiles'];

        if (profileData is Map && profileData['full_name'] != null) {
          studentName = profileData['full_name'].toString();
        }
      }
    }

    return ItrModel(
      id: item['id'].toString(),
      internshipId: item['internship_id'].toString(),
      studentId: item['student_id'].toString(),
      studentName: studentName,
      internshipTitle: internshipTitle,
      companyName: companyName,
      status: item['status']?.toString() ?? 'draft',
      content: item['content']?.toString(),
      workDone: item['work_done']?.toString(),
      technologiesUsed: item['technologies_used']?.toString(),
      keyLearnings: item['key_learnings']?.toString(),
      challengesFaced: item['challenges_faced']?.toString(),
      documentPath: item['document_path']?.toString(),
      projectZipPath: item['project_zip_path']?.toString(),
      presentationPath: item['presentation_path']?.toString(),
      submittedAt: item['submitted_at'] != null
          ? DateTime.tryParse(item['submitted_at'].toString())
          : null,
      reviewerName: item['reviewer_name']?.toString(),
      remarks: item['remarks']?.toString(),
      certificateStatus: item['certificate_status']?.toString(),
      certificateUrl: item['certificate_url']?.toString(),
      evaluationScore: (item['evaluation_score'] as num?)?.toDouble(),
      evaluationGrade: item['evaluation_grade']?.toString(),
    );
  }

  @override
  Future<void> submitItr(ItrModel itr) async {
    final effectiveContent =
        (itr.content != null && itr.content!.trim().isNotEmpty)
        ? itr.content!.trim()
        : itr.workDone?.trim();

    await _client
        .from('itrs')
        .update({
          'status': 'submitted',
          'content': effectiveContent,
          'work_done': itr.workDone,
          'technologies_used': itr.technologiesUsed,
          'key_learnings': itr.keyLearnings,
          'challenges_faced': itr.challengesFaced,
          'document_path': itr.documentPath,
          'project_zip_path': itr.projectZipPath,
          'presentation_path': itr.presentationPath,
          if (itr.certificateUrl != null) 'certificate_url': itr.certificateUrl,
          if (itr.certificateUrl != null && (itr.certificateStatus == null || itr.certificateStatus == 'draft'))
            'certificate_status': 'pending',
          'submitted_at': DateTime.now().toIso8601String(),
        })
        .eq('id', itr.id)
        .select('id')
        .single();
  }

  @override
  Future<void> updateItrStatus(String id, String status) async {
    final itrRow = await _findItrRow(id);
    final targetId = itrRow != null ? itrRow['id'].toString() : id;

    await _client
        .from('itrs')
        .update({'status': status})
        .eq('id', targetId);

    await _notifyItrStatusChange(
      itrOrInternshipId: id,
      status: status,
      remarks: itrRow?['remarks']?.toString(),
      knownItrRow: itrRow,
    );
  }

  Future<Map<String, dynamic>?> _findItrRow(String itrOrInternshipId) async {
    for (final cols in const [
      'id, student_id, internship_id, project_title, remarks',
      'id, student_id, internship_id',
    ]) {
      try {
        final byId = await _client
            .from('itrs')
            .select(cols)
            .eq('id', itrOrInternshipId)
            .maybeSingle();
        if (byId != null) return Map<String, dynamic>.from(byId);

        final byInternship = await _client
            .from('itrs')
            .select(cols)
            .eq('internship_id', itrOrInternshipId)
            .limit(1)
            .maybeSingle();
        if (byInternship != null) {
          return Map<String, dynamic>.from(byInternship);
        }
        return null;
      } catch (_) {
        // Try next column projection if project_title/remarks isn't present
      }
    }
    return null;
  }

  Future<void> _notifyItrStatusChange({
    required String itrOrInternshipId,
    required String status,
    String? remarks,
    Map<String, dynamic>? knownItrRow,
  }) async {
    try {
      final normalized = status.toLowerCase().trim();
      final isApproved = normalized == 'approved' || normalized == 'verified';
      final isRejected = normalized == 'rejected';
      final isChangesRequested = normalized == 'changes_requested';
      if (!isApproved && !isRejected && !isChangesRequested) return;

      final itrRow = knownItrRow ?? await _findItrRow(itrOrInternshipId);
      String? studentId = itrRow?['student_id']?.toString();
      String? internshipId = itrRow?['internship_id']?.toString();
      String? title = itrRow?['project_title']?.toString();

      final lookupInternshipId = internshipId ?? itrOrInternshipId;
      try {
        final internRow = await _client
            .from('internships')
            .select('id, student_id, title, internship_title, company_name')
            .eq('id', lookupInternshipId)
            .maybeSingle();
        if (internRow != null) {
          internshipId ??= internRow['id']?.toString();
          studentId ??= internRow['student_id']?.toString();
          final rawTitle =
              internRow['internship_title'] ??
              internRow['title'] ??
              internRow['company_name'];
          if ((title == null || title.trim().isEmpty) && rawTitle != null) {
            title = rawTitle.toString();
          }
        }
      } catch (_) {}

      if (studentId == null || studentId.isEmpty) return;

      final cleanTitle =
          (title != null && title.trim().isNotEmpty)
              ? title.trim()
              : 'Industrial Training Report';
      final cleanRemarks = remarks?.trim() ?? '';

      final String notifTitle;
      final String notifBody;
      final String notifType;

      if (isApproved) {
        notifTitle = 'ITR Approved';
        notifBody =
            'Your Industrial Training Report (ITR) for $cleanTitle has been approved by your Faculty Mentor.${cleanRemarks.isNotEmpty ? ' Remarks: $cleanRemarks' : ''}';
        notifType = 'itr_approved';
      } else if (isRejected) {
        notifTitle = 'ITR Rejected';
        notifBody =
            'Your Industrial Training Report (ITR) for $cleanTitle was rejected by your Faculty Mentor.${cleanRemarks.isNotEmpty ? ' Remarks: $cleanRemarks' : ''}';
        notifType = 'itr_rejected';
      } else {
        notifTitle = 'ITR Changes Requested';
        notifBody =
            'Changes were requested for your Industrial Training Report (ITR) for $cleanTitle.${cleanRemarks.isNotEmpty ? ' Feedback: $cleanRemarks' : ''}';
        notifType = 'itr_changes_requested';
      }

      await NotificationService.notifyStudent(
        studentId: studentId,
        title: notifTitle,
        body: notifBody,
        type: notifType,
        internshipId: internshipId,
        client: _client,
      );
    } catch (_) {}
  }

  @override
  Future<String> uploadProjectZip({
    required String itrId,
    required String fileName,
    required Uint8List fileBytes,
  }) async {
    final path = '$itrId/project/$fileName';

    await _client.storage
        .from(_bucketName)
        .uploadBinary(
          path,
          fileBytes,
          fileOptions: const FileOptions(upsert: true),
        );

    return path;
  }

  @override
  Future<String> uploadProjectPresentation({
    required String itrId,
    required String fileName,
    required Uint8List fileBytes,
  }) async {
    final path = '$itrId/presentation/$fileName';

    await _client.storage
        .from(_bucketName)
        .uploadBinary(
          path,
          fileBytes,
          fileOptions: const FileOptions(upsert: true),
        );

    return path;
  }

  @override
  Future<String> uploadCertificate({
    required String itrId,
    required String fileName,
    required Uint8List fileBytes,
  }) async {
    final path = '$itrId/certificate/$fileName';

    await _client.storage
        .from(_bucketName)
        .uploadBinary(
          path,
          fileBytes,
          fileOptions: const FileOptions(upsert: true),
        );

    return path;
  }

  @override
  Future<String?> getFileUrl(String filePath) async {
    try {
      return await _client.storage
          .from(_bucketName)
          .createSignedUrl(filePath, 3600);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> deleteFile(String filePath) async {
    await _client.storage.from(_bucketName).remove([filePath]);
  }

  Future<String?> _getIndustryId() async {
    final User? user;
    try {
      user = _client.auth.currentUser;
    } catch (_) {
      return null;
    }
    if (user == null) return null;

    try {
      final row = await _client
          .from('industry_users')
          .select('industry_id')
          .eq('user_id', user.id)
          .maybeSingle();

      if (row != null && row['industry_id'] != null) {
        return row['industry_id'].toString();
      }
    } catch (_) {}

    return null;
  }

  @override
  Future<List<ItrModel>> getIndustryItrs() async {
    final industryId = await _getIndustryId();
    if (industryId == null) {
      return [];
    }

    List<dynamic> internshipRows = [];
    try {
      final res = await _client
          .from('internships')
          .select('id')
          .eq('industry_id', industryId);
      internshipRows = res;
    } catch (_) {}

    final internshipIds = internshipRows
        .map((r) => r['id'].toString())
        .toList();

    if (internshipIds.isEmpty) {
      return [];
    }

    dynamic data;
    try {
      data = await _client
          .from('itrs')
          .select('''
            id,
            internship_id,
            student_id,
            status,
            content,
            work_done,
            technologies_used,
            key_learnings,
            challenges_faced,
            document_path,
            project_zip_path,
            presentation_path,
            submitted_at,
            reviewer_id,
            reviewer_name,
            remarks,
            certificate_status,
            certificate_url,
            evaluation_score,
            evaluation_grade,
            internships (
              internship_title,
              title,
              company_name,
              industries (
                name
              )
            )
          ''')
          .inFilter('internship_id', internshipIds)
          .order('submitted_at', ascending: false);
    } catch (_) {
      try {
        data = await _client
            .from('itrs')
            .select('''
              id,
              internship_id,
              student_id,
              status,
              content,
              work_done,
              technologies_used,
              key_learnings,
              challenges_faced,
              document_path,
              project_zip_path,
              presentation_path,
              submitted_at,
              reviewer_id,
              reviewer_name,
              remarks,
              internships (
                internship_title,
                title,
                company_name,
                industries (
                  name
                )
              )
            ''')
            .inFilter('internship_id', internshipIds)
            .order('submitted_at', ascending: false);
      } catch (_) {
        return [];
      }
    }

    if (data is! List) return [];

    final rowList = data
        .map<Map<String, dynamic>>(
          (item) => Map<String, dynamic>.from(item as Map),
        )
        .toList();
    final studentNames = await _resolveStudentNames(
      rowList.map((r) => r['student_id']?.toString()).whereType<String>(),
    );
    return rowList
        .map<ItrModel>((item) => _mapItr(item, studentNames: studentNames))
        .toList();
  }

  @override
  Future<ItrModel?> getItrByInternshipId(String internshipId) async {
    dynamic data;
    try {
      data = await _client
          .from('itrs')
          .select('''
            id,
            internship_id,
            student_id,
            status,
            content,
            work_done,
            technologies_used,
            key_learnings,
            challenges_faced,
            document_path,
            project_zip_path,
            presentation_path,
            submitted_at,
            reviewer_id,
            reviewer_name,
            remarks,
            internships (
              internship_title,
              title,
              company_name,
              industries (
                name
              )
            )
          ''')
          .eq('internship_id', internshipId)
          .order('created_at', ascending: false)
          .limit(1);
    } catch (_) {
      try {
        data = await _client
            .from('itrs')
            .select('''
              id,
              internship_id,
              student_id,
              status,
              content,
              work_done,
              technologies_used,
              key_learnings,
              challenges_faced,
              document_path,
              project_zip_path,
              presentation_path,
              submitted_at,
              reviewer_id,
              reviewer_name,
              remarks,
              internships (
                internship_title,
                title,
                company_name
              )
            ''')
            .eq('internship_id', internshipId)
            .order('created_at', ascending: false)
            .limit(1);
      } catch (_) {
        return null;
      }
    }

    if (data is! List || data.isEmpty) return null;
    final map = Map<String, dynamic>.from(data.first as Map);
    final studentNames = await _resolveStudentNames([
      if (map['student_id'] != null) map['student_id'].toString(),
    ]);
    return _mapItr(map, studentNames: studentNames);
  }

  @override
  Future<void> reviewItr({
    required String itrId,
    required String status,
    required String remarks,
    String? reviewerName,
  }) async {
    User? user;
    try {
      user = _client.auth.currentUser;
    } catch (_) {
      user = null;
    }
    final updates = <String, dynamic>{
      'status': status,
      'remarks': remarks,
      'updated_at': DateTime.now().toIso8601String(),
    };

    if (user != null) {
      updates['reviewer_id'] = user.id;
    }
    if (reviewerName != null && reviewerName.trim().isNotEmpty) {
      updates['reviewer_name'] = reviewerName.trim();
    }

    final itrRow = await _findItrRow(itrId);
    final targetId = itrRow != null ? itrRow['id'].toString() : itrId;

    await _client
        .from('itrs')
        .update(updates)
        .eq('id', targetId);

    // Notify student about approval/rejection/changes requested of their ITR
    await _notifyItrStatusChange(
      itrOrInternshipId: itrId,
      status: status,
      remarks: remarks,
      knownItrRow: itrRow,
    );
  }

  @override
  Future<void> saveEvaluation(EvaluationModel evaluation) async {
    User? user;
    try {
      user = _client.auth.currentUser;
    } catch (_) {
      user = null;
    }

    final evalData = evaluation.toMap();
    if (evalData['id'] == null || evalData['id'].toString().isEmpty) {
      evalData.remove('id');
    }
    if (user != null && evaluation.evaluatorId.isEmpty) {
      evalData['evaluator_id'] = user.id;
    }

    final existingByInternship = await _client
        .from('evaluations')
        .select('id')
        .eq('internship_id', evaluation.internshipId)
        .order('created_at', ascending: false)
        .limit(1)
        .maybeSingle();

    if (existingByInternship != null && existingByInternship['id'] != null) {
      await _client
          .from('evaluations')
          .update(evalData)
          .eq('id', existingByInternship['id'].toString());
    } else {
      await _client.from('evaluations').insert(evalData);
    }

    try {
      await _client
          .from('itrs')
          .update({
            'evaluation_score': evaluation.totalScore,
            'evaluation_grade': evaluation.grade,
            'certificate_status': evaluation.certificateStatus,
            'remarks': evaluation.remarks,
            'reviewer_name': evaluation.evaluatorName,
            'status': evaluation.isCertificateVerified
                ? 'verified'
                : 'approved',
          })
          .eq('id', evaluation.itrId);
    } catch (_) {
      try {
        await _client
            .from('itrs')
            .update({
              'remarks': evaluation.remarks,
              'reviewer_name': evaluation.evaluatorName,
              'status': evaluation.isCertificateVerified
                  ? 'verified'
                  : 'approved',
            })
            .eq('id', evaluation.itrId);
      } catch (_) {}
    }
  }

  @override
  Future<EvaluationModel?> getEvaluationByItrId(String itrId) async {
    try {
      final res = await _client
          .from('evaluations')
          .select()
          .eq('itr_id', itrId)
          .maybeSingle();

      if (res != null) {
        return EvaluationModel.fromMap(res);
      }

      final itr = await _client
          .from('itrs')
          .select('internship_id')
          .eq('id', itrId)
          .maybeSingle();
      final internshipId = itr?['internship_id']?.toString();
      if (internshipId != null) {
        final byInternship = await _client
            .from('evaluations')
            .select()
            .eq('internship_id', internshipId)
            .order('created_at', ascending: false)
            .limit(1)
            .maybeSingle();
        if (byInternship != null) {
          return EvaluationModel.fromMap(byInternship);
        }
      }
    } catch (_) {}
    return null;
  }

  @override
  Future<void> updateCertificateStatus({
    required String itrId,
    required String status,
    String? certificateUrl,
  }) async {
    final updates = <String, dynamic>{
      'certificate_status': status,
      'updated_at': DateTime.now().toIso8601String(),
    };
    if (certificateUrl != null) {
      updates['certificate_url'] = certificateUrl;
    }

    try {
      await _client.from('itrs').update(updates).eq('id', itrId);
    } catch (_) {}

    String? internshipId;
    try {
      final itrRow = await _client
          .from('itrs')
          .select('internship_id')
          .eq('id', itrId)
          .maybeSingle();
      internshipId = itrRow?['internship_id']?.toString();
    } catch (_) {}

    try {
      final evalQuery = _client.from('evaluations').update({
        'certificate_status': status,
        'certificate_verified_at': status == 'verified'
            ? DateTime.now().toIso8601String()
            : null,
      });
      if (internshipId != null) {
        await evalQuery.eq('internship_id', internshipId);
      } else {
        await evalQuery.eq('itr_id', itrId);
      }
    } catch (_) {}

    if (internshipId != null) {
      try {
        await _client
            .from('certificates')
            .update({
              'status': status == 'verified' || status == 'approved'
                  ? 'generated'
                  : 'pending',
              'file_path': ?certificateUrl,
              'updated_at': DateTime.now().toIso8601String(),
            })
            .eq('internship_id', internshipId);
      } catch (_) {}
    }
  }
}
