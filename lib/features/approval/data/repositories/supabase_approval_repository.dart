import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/auth/auth_service.dart';
import '../../../../services/notification_service.dart';
import '../../../faculty_tp/data/repositories/faculty_scope_resolver.dart';
import '../../domain/entities/approval_review_stage.dart';
import '../../domain/entities/approval_status.dart';
import '../models/approval_request_model.dart';
import '../models/approval_review_model.dart';
import 'approval_repository.dart';

class SupabaseApprovalRepository implements ApprovalRepository {
  final SupabaseClient? _providedClient;

  SupabaseApprovalRepository({SupabaseClient? client})
      : _providedClient = client;

  Future<T> _withAuthenticatedClient<T>(
    Future<T> Function(SupabaseClient client) action,
  ) async {
    final client = await AuthService.requireAuthenticatedClient(
      client: _providedClient,
    );

    try {
      return await action(client);
    } on PostgrestException catch (error) {
      if (error.code == '42501' ||
          error.message.toLowerCase().contains('permission denied')) {
        throw const UnauthorizedException();
      }
      rethrow;
    }
  }

  @override
  Future<List<ApprovalReviewModel>> getReviews({
    ApprovalStatus? status,
    ApprovalReviewStage? stage,
  }) => _withAuthenticatedClient((client) async {
    var query = client.from('approval_reviews').select();
    if (status != null) query = query.eq('status', status.value);
    if (stage != null) query = query.eq('review_stage', stage.value);
    final rows = await query.order('created_at', ascending: false);
    return rows
        .map<ApprovalReviewModel>(
          (row) => ApprovalReviewModel.fromMap(
            Map<String, dynamic>.from(row),
          ),
        )
        .toList();
  });

  @override
  Future<ApprovalReviewModel> createReview({
    required String internshipId,
    required String reviewerId,
    required ApprovalReviewStage stage,
    required ApprovalStatus status,
    String? remarks,
  }) => _withAuthenticatedClient((client) async {
    final currentUserId = client.auth.currentUser?.id;
    if (currentUserId == null) {
      throw const UnauthenticatedException();
    }
    if (reviewerId != currentUserId) {
      throw const AuthException('You can only submit a review for yourself.');
    }

    final row = await client
        .from('approval_reviews')
        .insert({
          'internship_id': internshipId,
          'reviewer_id': reviewerId,
          'review_stage': stage.value,
          'status': status.value,
          'remarks': remarks,
        })
        .select()
        .single();

    if (status == ApprovalStatus.approved ||
        status == ApprovalStatus.rejected) {
      await client
          .from('internships')
          .update({'status': status.value})
          .eq('id', internshipId);

      await _syncItrAndNotifyStudent(
        client: client,
        internshipId: internshipId,
        status: status,
        remarks: remarks,
        currentUserId: currentUserId,
      );
    }

    return ApprovalReviewModel.fromMap(Map<String, dynamic>.from(row));
  });

  @override
  Future<ApprovalReviewModel> updateReview({
    required String reviewId,
    required ApprovalStatus status,
    String? remarks,
  }) => _withAuthenticatedClient((client) async {
    final currentUserId = client.auth.currentUser?.id;
    if (currentUserId == null) {
      throw const UnauthenticatedException();
    }

    final row = await client
        .from('approval_reviews')
        .update({
          'status': status.value,
          'remarks': remarks,
        })
        .eq('id', reviewId)
        .eq('reviewer_id', currentUserId)
        .select()
        .single();

    final review = ApprovalReviewModel.fromMap(
      Map<String, dynamic>.from(row),
    );
    if (status == ApprovalStatus.approved ||
        status == ApprovalStatus.rejected) {
      await client
          .from('internships')
          .update({'status': status.value})
          .eq('id', review.internshipId);

      await _syncItrAndNotifyStudent(
        client: client,
        internshipId: review.internshipId,
        status: status,
        remarks: remarks,
        currentUserId: currentUserId,
      );
    }

    return review;
  });

  Future<void> _syncItrAndNotifyStudent({
    required SupabaseClient client,
    required String internshipId,
    required ApprovalStatus status,
    String? remarks,
    String? currentUserId,
  }) async {
    if (status != ApprovalStatus.approved && status != ApprovalStatus.rejected) {
      return;
    }

    final isApproved = status == ApprovalStatus.approved;
    final statusStr = isApproved ? 'approved' : 'rejected';

    // 1. Sync with ITR table if an ITR exists for this internship
    var syncedItr = false;
    try {
      final updates = <String, dynamic>{
        'status': statusStr,
        'reviewed_at': DateTime.now().toIso8601String(),
      };
      if (currentUserId != null) updates['reviewer_id'] = currentUserId;
      if (remarks != null && remarks.isNotEmpty) updates['remarks'] = remarks;

      final updatedItrs = await client
          .from('itrs')
          .update(updates)
          .eq('internship_id', internshipId)
          .select('id');
      syncedItr = (updatedItrs as List).isNotEmpty;
    } catch (_) {
      // Non-blocking if ITR row does not exist for this internship
    }

    // 2. Fetch internship details & student ID to send student notification
    try {
      Map<String, dynamic>? internRow;
      try {
        final res = await client
            .from('internships')
            .select('student_id, title, internship_title, company_name')
            .eq('id', internshipId)
            .maybeSingle();
        if (res != null) internRow = Map<String, dynamic>.from(res);
      } catch (_) {
        final res = await client
            .from('internships')
            .select('student_id, title, company_name')
            .eq('id', internshipId)
            .maybeSingle();
        if (res != null) internRow = Map<String, dynamic>.from(res);
      }

      if (internRow != null && internRow['student_id'] != null) {
        final studentId = internRow['student_id'].toString();
        final rawTitle =
            internRow['title'] ??
            internRow['internship_title'] ??
            internRow['company_name'];
        final title =
            (rawTitle != null && rawTitle.toString().trim().isNotEmpty)
                ? rawTitle.toString().trim()
                : (syncedItr ? 'Industrial Training Report' : 'Internship');

        final notifTitle = syncedItr
            ? (isApproved ? 'ITR Approved' : 'ITR Rejected')
            : (isApproved ? 'Internship Approved' : 'Internship Rejected');
        final notifBody = syncedItr
            ? (isApproved
                ? 'Your Industrial Training Report (ITR) for $title has been approved by your Faculty Mentor.'
                : 'Your Industrial Training Report (ITR) for $title was rejected by your Faculty Mentor.${remarks != null && remarks.isNotEmpty ? ' Remarks: $remarks' : ''}')
            : (isApproved
                ? 'Your internship application for $title has been approved.'
                : 'Your internship application for $title was rejected.${remarks != null && remarks.isNotEmpty ? ' Remarks: $remarks' : ''}');

        await NotificationService.notifyStudent(
          studentId: studentId,
          title: notifTitle,
          body: notifBody,
          type: syncedItr
              ? (isApproved ? 'itr_approved' : 'itr_rejected')
              : 'application',
          internshipId: internshipId,
          client: client,
        );
      }
    } catch (_) {}
  }

  @override
  Future<List<ApprovalRequestModel>> getApprovalRequests({
    ApprovalStatus? status,
    ApprovalReviewStage? stage,
  }) => _withAuthenticatedClient((client) async {
    FacultyScope? scope;
    try {
      scope = await FacultyScopeResolver.resolve(client);
    } on UnauthorizedException {
      return [];
    } catch (_) {
      scope = null;
    }

    final internships = await client
        .from('internships')
        .select('id, student_id, title, internship_title, company_name, status')
        .order('created_at', ascending: false);
    if ((internships as List).isEmpty) return [];

    final internshipRows = internships
        .map<Map<String, dynamic>>(
          (row) => Map<String, dynamic>.from(row as Map),
        )
        .toList();
    final internshipIds =
        internshipRows.map((row) => row['id'] as String).toList();
    final studentIds = internshipRows
        .map((row) => row['student_id'] as String)
        .toSet()
        .toList();

    final Map<String, Map<String, dynamic>> studentByKey = {};
    final Set<String> userIdsFromStudents = {};
    if (studentIds.isNotEmpty) {
      try {
        final studentRows = await client
            .from('students')
            .select('id, user_id, roll_number, department')
            .or(
              studentIds
                  .expand((id) => ['id.eq.$id', 'user_id.eq.$id'])
                  .join(','),
            );
        for (final s in (studentRows as List)) {
          final row = Map<String, dynamic>.from(s as Map);
          final sid = row['id']?.toString();
          final uid = row['user_id']?.toString();
          if (sid != null) studentByKey[sid] = row;
          if (uid != null) {
            studentByKey[uid] = row;
            userIdsFromStudents.add(uid);
          }
        }
      } catch (_) {}
    }

    final profileLookupIds = <String>{
      ...studentIds,
      ...userIdsFromStudents,
    }.toList();

    final Map<String, Map<String, dynamic>> profileById = {};
    if (profileLookupIds.isNotEmpty) {
      final profiles = await client
          .from('profiles')
          .select('id, full_name, enrollment_no, department, branch')
          .inFilter('id', profileLookupIds);
      for (final profile in profiles as List) {
        final row = Map<String, dynamic>.from(profile as Map);
        final id = row['id']?.toString();
        if (id != null) profileById[id] = row;
      }
    }

    final reviewRows = await client
        .from('approval_reviews')
        .select()
        .inFilter('internship_id', internshipIds)
        .order('created_at', ascending: false);
    final reviewsByInternship = <String, List<ApprovalReviewModel>>{};
    for (final row in reviewRows as List) {
      final review = ApprovalReviewModel.fromMap(
        Map<String, dynamic>.from(row as Map),
      );
      reviewsByInternship
          .putIfAbsent(review.internshipId, () => [])
          .add(review);
    }

    final requests = <ApprovalRequestModel>[];
    for (final internship in internshipRows) {
      final id = internship['id'] as String;
      final studentId = internship['student_id'] as String;
      final studentRow = studentByKey[studentId] ?? const <String, dynamic>{};
      final userId = studentRow['user_id']?.toString();
      final profile =
          profileById[studentId] ??
          (userId != null ? profileById[userId] : null) ??
          const <String, dynamic>{};

      if (scope != null && scope.restricted) {
        final studentDept =
            studentRow['department']?.toString() ??
            profile['department']?.toString() ??
            profile['branch']?.toString();
        final inScope = FacultyScopeResolver.isStudentInScope(
          scope: scope,
          studentIdentifiers: [
            studentId,
            studentRow['id']?.toString(),
            userId,
          ],
          studentDepartment: studentDept,
        );
        if (!inScope) continue;
      }

      final reviews = reviewsByInternship[id] ?? const <ApprovalReviewModel>[];
      final facultyReviews = reviews
          .where((review) => review.reviewStage == 'faculty')
          .toList();
      final tpReviews = reviews
          .where((review) => review.reviewStage == 'tp_admin')
          .toList();
      final stageReviews = stage == ApprovalReviewStage.tpAdmin
          ? tpReviews
          : facultyReviews;
      final stageStatus = stageReviews.isNotEmpty
          ? stageReviews.first.status
          : ApprovalStatus.pending;

      if (stage == ApprovalReviewStage.faculty && tpReviews.isNotEmpty) {
        continue;
      }
      if (stage == ApprovalReviewStage.tpAdmin &&
          (facultyReviews.isEmpty ||
              facultyReviews.first.status != ApprovalStatus.approved)) {
        continue;
      }
      if (status != null && stageStatus != status) continue;

      final rawTitle = internship['internship_title'] ?? internship['title'];
      final displayTitle =
          (rawTitle != null && rawTitle.toString().trim().isNotEmpty)
              ? rawTitle.toString().trim()
              : 'Internship';

      requests.add(
        ApprovalRequestModel(
          internshipId: id,
          studentId: studentId,
          studentName: profile['full_name'] as String? ?? 'Unknown Student',
          rollNumber:
              studentRow['roll_number'] as String? ??
              profile['enrollment_no'] as String? ??
              '',
          internshipTitle: displayTitle,
          industryId: '',
          industryName:
              internship['company_name'] as String? ?? 'Unknown Company',
          internshipStatus: internship['status'] as String? ?? 'pending',
          approvalStatus: stageStatus,
        ),
      );
    }
    return requests;
  });

  @override
  Future<ApprovalRequestModel?> getApprovalRequestDetails(
    String internshipId,
  ) async {
    final requests = await getApprovalRequests();
    for (final request in requests) {
      if (request.internshipId == internshipId) return request;
    }
    return null;
  }
}
