import 'dart:typed_data';

import 'package:prashikshan/features/industry/data/models/evaluation_model.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../services/notification_service.dart';
import '../models/itr_model.dart';
import '../validators/itr_validator.dart';
import 'itr_repository.dart';

class SupabaseItrRepository implements ItrRepository {
  SupabaseItrRepository({SupabaseClient? client}) : _customClient = client;

  final SupabaseClient? _customClient;

  SupabaseClient get _client => _customClient ?? Supabase.instance.client;

  static const String _bucketName = 'itr-files';

  static const Set<String> _reviewerRoles = {
    'industry',
    'industry_supervisor',
    'faculty',
    'faculty_mentor',
    'tp_officer',
    'tnp',
    'admin',
  };

  Future<({User user, Set<String> studentIds})> _requireAuthenticatedStudent() async {
    final User? user;
    try {
      user = _client.auth.currentUser;
    } catch (_) {
      throw const ItrAuthorizationException('User session is unavailable.');
    }
    if (user == null) {
      throw const ItrAuthorizationException('Authentication required to perform this action.');
    }

    final Map<String, dynamic>? profile;
    try {
      profile = await _client
          .from('profiles')
          .select('role, is_active')
          .eq('id', user.id)
          .maybeSingle();
    } catch (e) {
      throw ItrAuthorizationException(
        'Unable to verify student account authorization: $e',
      );
    }

    if (profile == null) {
      throw const ItrAuthorizationException('Student profile record not found.');
    }
    if (profile['is_active'] == false) {
      throw const ItrAuthorizationException('Your account is inactive.');
    }
    final role = (profile['role'] ?? '').toString().trim().toLowerCase();
    if (role != 'student') {
      throw const ItrAuthorizationException(
        'Access denied: only student accounts can submit or edit student ITRs.',
      );
    }

    final studentIds = <String>{};
    try {
      final student = await _client
          .from('students')
          .select('id')
          .eq('user_id', user.id)
          .maybeSingle();
      if (student != null && student['id'] != null) {
        studentIds.add(student['id'].toString());
      }
    } catch (_) {}

    if (studentIds.isEmpty) {
      throw const ItrAuthorizationException(
        'Student enrollment record not found for this account.',
      );
    }

    return (user: user, studentIds: studentIds);
  }

  Future<User> _requireReviewerAuthority() async {
    final User? user;
    try {
      user = _client.auth.currentUser;
    } catch (_) {
      throw const ItrAuthorizationException('User session is unavailable.');
    }
    if (user == null) {
      throw const ItrAuthorizationException('Authentication required to review or evaluate ITRs.');
    }

    final Map<String, dynamic>? profile;
    try {
      profile = await _client
          .from('profiles')
          .select('role, is_active')
          .eq('id', user.id)
          .maybeSingle();
    } catch (e) {
      throw ItrAuthorizationException(
        'Unable to verify reviewer role authorization: $e',
      );
    }

    if (profile == null) {
      throw const ItrAuthorizationException('Reviewer profile record not found.');
    }
    if (profile['is_active'] == false) {
      throw const ItrAuthorizationException('Your account is inactive.');
    }
    final role = (profile['role'] ?? '').toString().trim().toLowerCase();
    if (!_reviewerRoles.contains(role)) {
      throw const ItrAuthorizationException(
        'Access denied: your account role is not authorized to review or evaluate ITRs.',
      );
    }

    return user;
  }

  bool _isMissingColumnError(Object error) {
    final msg = error.toString().toLowerCase();
    return msg.contains('column') || msg.contains('pgrst204') || msg.contains('42703');
  }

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
      certificateUrl:
          item['certificate_url']?.toString() ??
          ((item['document_path']?.toString().contains('/certificate/') ??
                  false)
              ? item['document_path']?.toString()
              : null),
      evaluationScore: (item['evaluation_score'] as num?)?.toDouble(),
      evaluationGrade: item['evaluation_grade']?.toString(),
    );
  }

  @override
  Future<void> submitItr(ItrModel itr) async {
    ItrValidator.requireUuid(itr.id, 'ITR');
    ItrValidator.requireUuid(itr.internshipId, 'internship');
    ItrValidator.validateSubmission(itr, requireDocuments: false);

    final auth = await _requireAuthenticatedStudent();

    // 1. Verify associated internship exists, belongs to student, and is eligible
    final internshipRow = await _client
        .from('internships')
        .select('id, student_id, status')
        .eq('id', itr.internshipId)
        .maybeSingle();

    if (internshipRow == null) {
      throw const ItrValidationException(
        'Associated internship record does not exist.',
      );
    }

    final internshipOwner = internshipRow['student_id']?.toString() ?? '';
    if (!auth.studentIds.contains(internshipOwner)) {
      throw const ItrAuthorizationException(
        'Access denied: you are not associated with this internship.',
      );
    }

    final internshipStatus =
        (internshipRow['status'] ?? '').toString().trim().toLowerCase();
    if (internshipStatus == 'cancelled' || internshipStatus == 'rejected') {
      throw ItrStateException(
        'Cannot submit ITR because the associated internship is "$internshipStatus".',
      );
    }

    // 2. Verify existing ITR record, ownership, internship linkage, and lifecycle state
    final existingItr = await _client
        .from('itrs')
        .select(
          'id, internship_id, student_id, status, document_path, project_zip_path, presentation_path, project_presentation_path, project_ppt_path',
        )
        .eq('id', itr.id)
        .maybeSingle();

    if (existingItr == null) {
      throw const ItrStateException('ITR record not found.');
    }

    if (existingItr['internship_id']?.toString() != itr.internshipId) {
      throw const ItrValidationException(
        'ITR does not match the specified internship.',
      );
    }

    final itrOwner = existingItr['student_id']?.toString() ?? '';
    if (!auth.studentIds.contains(itrOwner)) {
      throw const ItrAuthorizationException(
        'Access denied: you can only submit your own ITR.',
      );
    }

    final currentStatus = existingItr['status']?.toString() ?? 'draft';
    ItrValidator.validateCanSubmitStatus(currentStatus);

    final effectiveZip =
        (itr.projectZipPath != null && itr.projectZipPath!.trim().isNotEmpty)
        ? itr.projectZipPath!.trim()
        : existingItr['project_zip_path']?.toString().trim();

    final effectivePpt =
        (itr.presentationPath != null &&
            itr.presentationPath!.trim().isNotEmpty)
        ? itr.presentationPath!.trim()
        : (existingItr['presentation_path']?.toString().trim().isNotEmpty ==
                  true
              ? existingItr['presentation_path']?.toString().trim()
              : (existingItr['project_presentation_path']
                            ?.toString()
                            .trim()
                            .isNotEmpty ==
                        true
                    ? existingItr['project_presentation_path']?.toString().trim()
                    : existingItr['project_ppt_path']?.toString().trim()));

    final effectiveDoc =
        (itr.documentPath != null && itr.documentPath!.trim().isNotEmpty)
        ? itr.documentPath!.trim()
        : ((itr.certificateUrl != null &&
                  itr.certificateUrl!.trim().isNotEmpty)
              ? itr.certificateUrl!.trim()
              : existingItr['document_path']?.toString().trim());

    ItrValidator.validateSubmission(
      itr.copyWith(
        documentPath: effectiveDoc,
        projectZipPath: effectiveZip,
        presentationPath: effectivePpt,
      ),
      requireDocuments: true,
    );

    final effectiveContent =
        (itr.content != null && itr.content!.trim().isNotEmpty)
        ? itr.content!.trim()
        : (itr.workDone ?? '').trim();

    final effectiveWorkDone =
        (itr.workDone != null && itr.workDone!.trim().isNotEmpty)
        ? itr.workDone!.trim()
        : effectiveContent;

    final nowIso = DateTime.now().toIso8601String();

    // 3. Atomic status-guarded update prevents duplicate/concurrent submissions.
    //    Protected verification fields (`certificate_url`, `verified_at`, reviewer columns)
    //    are deliberately excluded from student submissions.
    final updatedRow = await _client
        .from('itrs')
        .update({
          'status': 'submitted',
          'content': effectiveContent,
          'work_done': effectiveWorkDone,
          'technologies_used': itr.technologiesUsed?.trim(),
          'key_learnings': itr.keyLearnings?.trim(),
          'challenges_faced': itr.challengesFaced?.trim(),
          'document_path': effectiveDoc,
          'project_zip_path': effectiveZip,
          'presentation_path': effectivePpt,
          'submitted_at': nowIso,
          'updated_at': nowIso,
        })
        .eq('id', itr.id)
        .eq('internship_id', itr.internshipId)
        .inFilter('status', ItrValidator.submittableStatuses.toList())
        .select('id')
        .maybeSingle();

    if (updatedRow == null) {
      throw const ItrStateException(
        'Duplicate or concurrent submission blocked: ITR status changed before update completed.',
      );
    }
  }

  @override
  Future<void> updateItrStatus(String id, String status) async {

    ItrValidator.requireUuid(id, 'ITR');
    final normalizedStatus = ItrValidator.normalizeStatus(status);
    if (!ItrValidator.allStatuses.contains(normalizedStatus)) {
      throw ItrValidationException('Invalid ITR status "$status".');
    }

    final user = await _requireReviewerAuthority();

    final itrRow = await _findItrRow(id);
    final targetId = itrRow != null ? itrRow['id'].toString() : id;


    final itrRow = await _client
        .from('itrs')
        .select(
          'id, student_id, internship_id, project_title, remarks, status, internships(internship_title, title, company_name)',
        )
        .or('id.eq.$id,internship_id.eq.$id')
        .maybeSingle();

    if (itrRow == null) {
      throw const ItrStateException('ITR record not found.');
    }

    final targetId = itrRow['id'].toString();
    final currentStatus = itrRow['status']?.toString() ?? 'draft';

    ItrValidator.validateStatusTransition(
      currentStatus: currentStatus,
      nextStatus: normalizedStatus,
    );

    final nowIso = DateTime.now().toIso8601String();
    final updatedRow = await _client
        .from('itrs')
        .update({
          'status': normalizedStatus,
          'reviewer_id': user.id,
          'reviewed_at': nowIso,
          if (normalizedStatus == 'approved' || normalizedStatus == 'verified')
            'verified_at': nowIso,
          'updated_at': nowIso,
        })
        .eq('id', targetId)
        .eq('status', currentStatus)
        .select('id')
        .maybeSingle();

    if (updatedRow == null) {
      throw const ItrStateException(
        'ITR status changed concurrently; please refresh and try again.',
      );
    }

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

      final prevStatus = itrRow['status']?.toString().trim().toLowerCase();
      final statusChanged = prevStatus != normalizedStatus;
      final isApproved =
          normalizedStatus == 'approved' || normalizedStatus == 'verified';
      final isRejected = normalizedStatus == 'rejected';
      // Live DB trigger `on_itr_status_changed` automatically handles transitions
      // into approved, verified, rejected, or changes_requested.
      final handledByDbTrigger =
          statusChanged &&
          (normalizedStatus == 'approved' ||
              normalizedStatus == 'verified' ||
              normalizedStatus == 'rejected' ||
              normalizedStatus == 'changes_requested');
      if (!handledByDbTrigger && (isApproved || isRejected)) {
        final studentId = itrRow['student_id']?.toString();
        final internshipId = itrRow['internship_id']?.toString();
        final intern = itrRow['internships'] is Map
            ? Map<String, dynamic>.from(itrRow['internships'] as Map)
            : null;
        final title =
            itrRow['project_title']?.toString().trim().isNotEmpty == true
            ? itrRow['project_title'].toString().trim()
            : (intern?['internship_title']?.toString() ??
                  intern?['title']?.toString() ??
                  'Industrial Training Report');
        final rem = itrRow['remarks']?.toString();

        if (studentId != null) {
          final studentUserRow = await _client
              .from('students')
              .select('user_id')
              .eq('id', studentId)
              .maybeSingle();
          final recipientUserId =
              studentUserRow?['user_id']?.toString() ?? studentId;
          final notifTitle = isApproved ? 'ITR Approved' : 'ITR Rejected';
          final notifBody = isApproved
              ? 'Your Industrial Training Report (ITR) for $title has been approved by your Faculty Mentor.'
              : 'Your Industrial Training Report (ITR) for $title was rejected by your Faculty Mentor.${rem != null && rem.trim().isNotEmpty ? ' Remarks: $rem' : ''}';

          await NotificationService.notifyStudent(
            studentId: recipientUserId,
            title: notifTitle,
            body: notifBody,
            type: 'document',
            internshipId: internshipId,
          );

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
    ItrValidator.requireUuid(itrId, 'ITR');
    final normalizedStatus = ItrValidator.normalizeStatus(status);
    ItrValidator.validateReview(targetStatus: normalizedStatus, remarks: remarks);

    final user = await _requireReviewerAuthority();

    final itrRow = await _client
        .from('itrs')
        .select(
          'id, student_id, internship_id, project_title, status, internships(internship_title, title, company_name)',
        )
        .or('id.eq.$itrId,internship_id.eq.$itrId')
        .maybeSingle();

    if (itrRow == null) {
      throw const ItrStateException('ITR record not found for review.');
    }

    final targetId = itrRow['id'].toString();
    final currentStatus = itrRow['status']?.toString() ?? 'draft';

    ItrValidator.validateStatusTransition(
      currentStatus: currentStatus,
      nextStatus: normalizedStatus,
    );

    if (currentStatus == 'verified') {
      throw const ItrStateException(
        'Verified ITR submissions are finalized and cannot be modified.',
      );
    }

    final shouldCallAtomicRpc =
        normalizedStatus == 'approved' ||
        normalizedStatus == 'verified' ||
        normalizedStatus == 'rejected' ||
        normalizedStatus == 'changes_requested' ||
        normalizedStatus == 'under_review';

    var usedAtomicRpc = false;
    if (shouldCallAtomicRpc) {
      try {
        await _client.rpc(
          'submit_itr_review_atomic',
          params: {
            'p_itr_id': targetId,
            'p_status': normalizedStatus,
            'p_remarks': remarks.trim(),
            if (reviewerName != null && reviewerName.trim().isNotEmpty)
              'p_reviewer_name': reviewerName.trim(),
          },
        );
        usedAtomicRpc = true;
      } on PostgrestException catch (e) {
        final msg = e.message.toLowerCase();
        final isMissingRpc =
            e.code == 'PGRST202' ||
            e.code == '42883' ||
            msg.contains('could not find the function') ||
            (msg.contains('function') && msg.contains('does not exist'));
        if (!isMissingRpc) {
          rethrow;
        }
      }
    }


    if (!usedAtomicRpc) {
      final nowIso = DateTime.now().toIso8601String();
      final updates = <String, dynamic>{
        'status': normalizedStatus,
        'remarks': remarks.trim(),
        'reviewer_id': user.id,
        'reviewed_at': nowIso,
        'updated_at': nowIso,
        if (normalizedStatus == 'approved' || normalizedStatus == 'verified')
          'verified_at': nowIso,
      };

      if (reviewerName != null && reviewerName.trim().isNotEmpty) {
        updates['reviewer_name'] = reviewerName.trim();
      }

      final updatedRow = await _client
          .from('itrs')
          .update(updates)
          .eq('id', targetId)
          .eq('status', currentStatus)
          .select('id')
          .maybeSingle();

    final itrRow = await _findItrRow(itrId);
    final targetId = itrRow != null ? itrRow['id'].toString() : itrId;


      if (updatedRow == null) {
        throw const ItrStateException(
          'ITR was modified concurrently before review completed; please refresh and retry.',
        );
      }
    }


    // Notify student about approval/rejection/changes requested on their ITR
    try {
      final prevStatus = itrRow['status']?.toString().trim().toLowerCase();
      final statusChanged = prevStatus != normalizedStatus;
      final isApproved =
          normalizedStatus == 'approved' || normalizedStatus == 'verified';
      final isRejected = normalizedStatus == 'rejected';
      final isChanges = normalizedStatus == 'changes_requested';
      final handledByDbTrigger =
          statusChanged &&
          (normalizedStatus == 'approved' ||
              normalizedStatus == 'verified' ||
              normalizedStatus == 'rejected' ||
              normalizedStatus == 'changes_requested');
      if (!handledByDbTrigger && (isApproved || isRejected || isChanges)) {
        final studentId = itrRow['student_id']?.toString();
        final internshipId = itrRow['internship_id']?.toString();
        final intern = itrRow['internships'] is Map
            ? Map<String, dynamic>.from(itrRow['internships'] as Map)
            : null;
        final title =
            itrRow['project_title']?.toString().trim().isNotEmpty == true
            ? itrRow['project_title'].toString().trim()
            : (intern?['internship_title']?.toString() ??
                  intern?['title']?.toString() ??
                  'Industrial Training Report');

        if (studentId != null) {
          final studentUserRow = await _client
              .from('students')
              .select('user_id')
              .eq('id', studentId)
              .maybeSingle();
          final recipientUserId =
              studentUserRow?['user_id']?.toString() ?? studentId;
          final notifTitle = isApproved
              ? 'ITR Approved'
              : isRejected
                  ? 'ITR Rejected'
                  : 'ITR Changes Requested';
          final notifBody = isApproved
              ? 'Your Industrial Training Report (ITR) for $title has been approved.'
              : isRejected
                  ? 'Your Industrial Training Report (ITR) for $title was rejected.${remarks.trim().isNotEmpty ? ' Remarks: ${remarks.trim()}' : ''}'
                  : 'Changes were requested for your Industrial Training Report (ITR) for $title.${remarks.trim().isNotEmpty ? ' Feedback: ${remarks.trim()}' : ''}';

          await NotificationService.notifyStudent(
            studentId: recipientUserId,
            title: notifTitle,
            body: notifBody,
            type: 'document',
            internshipId: internshipId,
          );
        }
      }
    } catch (_) {}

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
    ItrValidator.validateEvaluation(evaluation);
    ItrValidator.requireUuid(evaluation.itrId, 'ITR');
    ItrValidator.requireUuid(evaluation.internshipId, 'internship');

    final user = await _requireReviewerAuthority();

    final itrRow = await _client
        .from('itrs')
        .select('id, status')
        .eq('id', evaluation.itrId)
        .maybeSingle();

    if (itrRow == null) {
      throw const ItrStateException('ITR record not found for evaluation.');
    }

    final currentItrStatus = (itrRow['status'] ?? 'draft').toString().toLowerCase();
    if (currentItrStatus == 'draft') {
      throw const ItrStateException(
        'Cannot evaluate an ITR while it is still in draft status.',
      );
    }

    final evalData = evaluation.toMap();
    if (evalData['id'] == null || evalData['id'].toString().isEmpty) {
      evalData.remove('id');
    }
    if (evaluation.evaluatorId.isEmpty) {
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

    final shouldMarkApprovedOrVerified =
        currentItrStatus != 'rejected' &&
        currentItrStatus != 'changes_requested' &&
        currentItrStatus != 'verified';
    final nextItrStatus =
        (evaluation.isCertificateVerified && currentItrStatus == 'approved')
        ? 'verified'
        : 'approved';

    final nowIso = DateTime.now().toIso8601String();
    try {
      await _client
          .from('itrs')
          .update({
            'evaluation_score': evaluation.totalScore,
            'evaluation_grade': evaluation.grade,
            'certificate_status': evaluation.certificateStatus,
            'remarks': evaluation.remarks,
            'reviewer_id': user.id,
            'reviewer_name': evaluation.evaluatorName,
            'reviewed_at': nowIso,
            if (shouldMarkApprovedOrVerified) 'status': nextItrStatus,
            if (shouldMarkApprovedOrVerified) 'verified_at': nowIso,
            'updated_at': nowIso,
          })
          .eq('id', evaluation.itrId);
    } catch (e) {
      if (!_isMissingColumnError(e)) rethrow;
      await _client
          .from('itrs')
          .update({
            'remarks': evaluation.remarks,
            'reviewer_id': user.id,
            'reviewer_name': evaluation.evaluatorName,
            'reviewed_at': nowIso,
            if (shouldMarkApprovedOrVerified) 'status': nextItrStatus,
            if (shouldMarkApprovedOrVerified) 'verified_at': nowIso,
            'updated_at': nowIso,
          })
          .eq('id', evaluation.itrId);
    }
  }

  @override
  Future<EvaluationModel?> getEvaluationByItrId(String itrId) async {
    ItrValidator.requireUuid(itrId, 'ITR');
    try {
      final res = await _client
          .from('evaluations')
          .select()
          .eq('itr_id', itrId)
          .maybeSingle();

      if (res != null) {
        return EvaluationModel.fromMap(res);
      }
    } catch (e) {
      if (!_isMissingColumnError(e)) rethrow;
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
    return null;
  }

  @override
  Future<void> updateCertificateStatus({
    required String itrId,
    required String status,
    String? certificateUrl,
  }) async {
    ItrValidator.requireUuid(itrId, 'ITR');
    final normalizedStatus = ItrValidator.normalizeStatus(status);
    ItrValidator.validateCertificateStatus(
      normalizedStatus,
      certificateUrl: certificateUrl,
    );

    await _requireReviewerAuthority();

    final itrRow = await _client
        .from('itrs')
        .select('id, internship_id')
        .eq('id', itrId)
        .maybeSingle();

    if (itrRow == null) {
      throw const ItrStateException('ITR record not found for certificate verification.');
    }

    final internshipId = itrRow['internship_id']?.toString();
    final nowIso = DateTime.now().toIso8601String();
    final coreUpdates = <String, dynamic>{
      'updated_at': nowIso,
    };
    if (certificateUrl != null && certificateUrl.trim().isNotEmpty) {
      coreUpdates['certificate_url'] = certificateUrl.trim();
    }
    if (normalizedStatus == 'verified') {
      coreUpdates['verified_at'] = nowIso;
    }

    await _client.from('itrs').update(coreUpdates).eq('id', itrId);

    try {
      await _client
          .from('itrs')
          .update({'certificate_status': normalizedStatus})
          .eq('id', itrId);
    } catch (e) {
      if (!_isMissingColumnError(e)) rethrow;
    }

    try {
      final evalQuery = _client.from('evaluations').update({
        'certificate_status': normalizedStatus,
        'certificate_verified_at':
            normalizedStatus == 'verified' ? nowIso : null,
      });
      if (internshipId != null) {
        await evalQuery.eq('internship_id', internshipId);
      } else {
        await evalQuery.eq('itr_id', itrId);
      }
    } catch (e) {
      if (!_isMissingColumnError(e)) rethrow;
    }

    if (internshipId != null) {
      try {
        await _client
            .from('certificates')
            .update({
              'status':
                  normalizedStatus == 'verified' || normalizedStatus == 'approved'
                      ? 'generated'
                      : 'pending',
              if (certificateUrl != null && certificateUrl.trim().isNotEmpty)
                'file_path': certificateUrl.trim(),
              'updated_at': nowIso,
            })
            .eq('internship_id', internshipId);
      } catch (e) {
        if (!_isMissingColumnError(e)) rethrow;
      }
    }
  }
}
