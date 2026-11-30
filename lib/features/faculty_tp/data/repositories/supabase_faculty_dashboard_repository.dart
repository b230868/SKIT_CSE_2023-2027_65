import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/auth/auth_service.dart';
import '../../../approval/domain/entities/approval_review_stage.dart';
import '../../domain/entities/dashboard_statistics.dart';
import 'faculty_dashboard_repository.dart';
import 'faculty_scope_resolver.dart';

class SupabaseFacultyDashboardRepository implements FacultyDashboardRepository {
  final SupabaseClient? _providedClient;

  SupabaseFacultyDashboardRepository({SupabaseClient? client})
    : _providedClient = client;

  SupabaseClient? get _client {
    if (_providedClient != null) return _providedClient;
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<DashboardStatistics> getDashboardStatistics({
    ApprovalReviewStage? stage,
  }) async {
    final client = _client;
    if (client == null) {
      throw StateError('Supabase client is not initialized.');
    }

    await AuthService.requireAuthenticatedClient(client: client);

    try {
      final scope = await FacultyScopeResolver.resolve(client);
      ApprovalReviewStage effectiveStage;
      if (stage != null) {
        effectiveStage = stage;
      } else if (scope.role == AppRole.tpOfficer) {
        effectiveStage = ApprovalReviewStage.tpAdmin;
      } else {
        effectiveStage = ApprovalReviewStage.faculty;
      }

      final response = await client.from('internships').select('''
        id,
        status,
        student_id,
        approval_reviews (
          id,
          status,
          review_stage,
          created_at
        )
      ''');

      final internships = (response as List)
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();

      if (internships.isEmpty) {
        return const DashboardStatistics(
          pendingApprovals: 0,
          approvedInternships: 0,
          rejectedApplications: 0,
          studentsRequiringReview: 0,
          ongoingInternships: 0,
          completedInternships: 0,
          totalInternships: 0,
        );
      }

      // Resolve student department/ids to enforce faculty mentor authorization scope
      final studentIds = internships
          .map((e) => e['student_id']?.toString())
          .whereType<String>()
          .toSet()
          .toList();

      final Map<String, Map<String, dynamic>> studentsByKey = {};
      final Map<String, Map<String, dynamic>> profilesMap = {};

      if (scope.restricted && studentIds.isNotEmpty) {
        try {
          final studs = await client
              .from('students')
              .select('id, user_id, department')
              .or(
                studentIds
                    .expand((id) => ['id.eq.$id', 'user_id.eq.$id'])
                    .join(','),
              );
          for (final s in (studs as List)) {
            final row = Map<String, dynamic>.from(s as Map);
            final sid = row['id']?.toString();
            final uid = row['user_id']?.toString();
            if (sid != null) studentsByKey[sid] = row;
            if (uid != null) studentsByKey[uid] = row;
          }
        } catch (_) {}

        final profileIds = <String>{
          ...studentIds,
          ...studentsByKey.values
              .map((s) => s['user_id']?.toString())
              .whereType<String>(),
        }.toList();

        if (profileIds.isNotEmpty) {
          try {
            final profs = await client
                .from('profiles')
                .select('id, department, branch')
                .inFilter('id', profileIds);
            for (final p in (profs as List)) {
              final row = Map<String, dynamic>.from(p as Map);
              final id = row['id']?.toString();
              if (id != null) profilesMap[id] = row;
            }
          } catch (_) {}
        }
      }

      final scopedInternships = internships.where((map) {
        if (!scope.restricted) return true;
        final studentId = map['student_id']?.toString();
        final studentRow = studentId != null ? studentsByKey[studentId] : null;
        final userId = studentRow?['user_id']?.toString() ?? studentId;
        final profileRow = userId != null
            ? (profilesMap[userId] ?? profilesMap[studentId])
            : null;
        final dept =
            studentRow?['department']?.toString() ??
            profileRow?['branch']?.toString() ??
            profileRow?['department']?.toString();

        return FacultyScopeResolver.isStudentInScope(
          scope: scope,
          studentIdentifiers: [
            studentId,
            studentRow?['id']?.toString(),
            studentRow?['user_id']?.toString(),
          ],
          studentDepartment: dept,
        );
      }).toList();

      // Check pending faculty documents across scoped internships
      final Set<String> internshipsWithPendingDocs = {};
      final scopedIds = scopedInternships
          .map((e) => e['id']?.toString())
          .whereType<String>()
          .toList();
      if (scopedIds.isNotEmpty) {
        try {
          final docRows = await client
              .from('internship_documents')
              .select('internship_id, faculty_status')
              .inFilter('internship_id', scopedIds);
          for (final d in (docRows as List)) {
            final row = Map<String, dynamic>.from(d as Map);
            final iid = row['internship_id']?.toString();
            final fStatus =
                row['faculty_status']?.toString().toLowerCase() ?? 'pending';
            if (iid != null && fStatus == 'pending') {
              internshipsWithPendingDocs.add(iid);
            }
          }
        } catch (_) {}
      }

      int pendingApprovals = 0;
      int approvedInternships = 0;
      int rejectedApplications = 0;
      int ongoingInternships = 0;
      int completedInternships = 0;
      final Set<String> studentsNeedingReview = {};

      for (final map in scopedInternships) {
        final internshipId = map['id']?.toString() ?? '';
        final studentId = map['student_id']?.toString();
        final rawStatus = (map['status']?.toString() ?? 'pending').toLowerCase();

        if (rawStatus == 'active' || rawStatus == 'approved') {
          ongoingInternships++;
        } else if (rawStatus == 'completed') {
          completedInternships++;
        }

        final reviews = (map['approval_reviews'] as List? ?? [])
            .map((r) => Map<String, dynamic>.from(r as Map))
            .toList();

        reviews.sort((a, b) {
          final bDate =
              DateTime.tryParse(b['created_at']?.toString() ?? '') ??
              DateTime(1970);
          final aDate =
              DateTime.tryParse(a['created_at']?.toString() ?? '') ??
              DateTime(1970);
          return bDate.compareTo(aDate);
        });

        final facultyReviews = reviews
            .where((r) => r['review_stage'] == 'faculty')
            .toList();
        final tpReviews = reviews
            .where((r) => r['review_stage'] == 'tp_admin')
            .toList();

        if (effectiveStage == ApprovalReviewStage.faculty) {
          if (facultyReviews.isEmpty) {
            if (rawStatus == 'approved' ||
                rawStatus == 'active' ||
                rawStatus == 'completed') {
              approvedInternships++;
            } else if (rawStatus == 'rejected') {
              rejectedApplications++;
            } else {
              pendingApprovals++;
              if (studentId != null) {
                studentsNeedingReview.add(studentId);
              }
            }
          } else {
            final latestStatus =
                (facultyReviews.first['status'] as String? ?? 'pending')
                    .toLowerCase();
            if (latestStatus == 'approved') {
              approvedInternships++;
            } else if (latestStatus == 'rejected') {
              rejectedApplications++;
            } else {
              pendingApprovals++;
              if (studentId != null) {
                studentsNeedingReview.add(studentId);
              }
            }
          }

          if (studentId != null &&
              internshipsWithPendingDocs.contains(internshipId)) {
            studentsNeedingReview.add(studentId);
          }
        } else {
          final facultyApproved =
              facultyReviews.any(
                (r) => (r['status']?.toString().toLowerCase() ?? '') == 'approved',
              ) ||
              rawStatus == 'approved' ||
              rawStatus == 'active' ||
              rawStatus == 'completed';

          if (!facultyApproved) {
            continue;
          }

          if (tpReviews.isEmpty) {
            pendingApprovals++;
            if (studentId != null) {
              studentsNeedingReview.add(studentId);
            }
          } else {
            final latestStatus =
                (tpReviews.first['status'] as String? ?? 'pending')
                    .toLowerCase();
            if (latestStatus == 'approved') {
              approvedInternships++;
            } else if (latestStatus == 'rejected') {
              rejectedApplications++;
            } else {
              pendingApprovals++;
              if (studentId != null) {
                studentsNeedingReview.add(studentId);
              }
            }
          }
        }
      }

      return DashboardStatistics(
        pendingApprovals: pendingApprovals,
        approvedInternships: approvedInternships,
        rejectedApplications: rejectedApplications,
        studentsRequiringReview: studentsNeedingReview.length,
        ongoingInternships: ongoingInternships,
        completedInternships: completedInternships,
        totalInternships: scopedInternships.length,
      );
    } on PostgrestException catch (e) {
      if (e.code == '42501' ||
          e.message.toLowerCase().contains('permission denied')) {
        throw const UnauthorizedException(
          'Your account does not have permission to access dashboard statistics.',
        );
      }
      rethrow;
    }
  }
}
