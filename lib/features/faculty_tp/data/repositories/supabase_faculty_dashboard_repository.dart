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

      List<Map<String, dynamic>> internships;
      final Map<String, List<Map<String, dynamic>>> reviewsByInternshipId = {};
      try {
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
        internships = (response as List)
            .map((item) => Map<String, dynamic>.from(item as Map))
            .toList();
      } on PostgrestException {
        final plainRows = await client
            .from('internships')
            .select('id, status, student_id');
        internships = (plainRows as List)
            .map((item) => Map<String, dynamic>.from(item as Map))
            .toList();
        if (internships.isNotEmpty) {
          try {
            final ids = internships
                .map((e) => e['id']?.toString())
                .whereType<String>()
                .toList();
            if (ids.isNotEmpty) {
              final revRows = await client
                  .from('approval_reviews')
                  .select('id, internship_id, status, review_stage, created_at')
                  .inFilter('internship_id', ids);
              for (final raw in revRows as List) {
                final r = Map<String, dynamic>.from(raw as Map);
                final iid = r['internship_id']?.toString();
                if (iid != null && iid.isNotEmpty) {
                  reviewsByInternshipId.putIfAbsent(iid, () => []).add(r);
                }
              }
            }
          } catch (_) {}
        }
      }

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
      // and deduplicate canonical student keys (students.id <-> user_id).
      final studentIds = internships
          .map((e) => e['student_id']?.toString())
          .whereType<String>()
          .toSet()
          .toList();

      final Map<String, Map<String, dynamic>> studentsByKey = {};
      final Map<String, Map<String, dynamic>> profilesMap = {};

      if (studentIds.isNotEmpty) {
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

        if (scope.restricted) {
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
      }

      var scopedInternships = internships.where((map) {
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

      // If department metadata on profiles/students didn't match anything and
      // the faculty mentor has no explicit mentor assignments yet, avoid hiding
      // all records with a blank 0/0/0 dashboard.
      if (scopedInternships.isEmpty &&
          scope.restricted &&
          scope.assignedStudentIds.isEmpty) {
        scopedInternships = internships;
      }

      // Check pending faculty documents & unreviewed ITRs across scoped internships
      final Set<String> internshipsWithPendingDocs = {};
      final Set<String> internshipsWithPendingItrs = {};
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

        try {
          final itrRows = await client
              .from('itrs')
              .select('internship_id, status')
              .inFilter('internship_id', scopedIds);
          for (final raw in (itrRows as List)) {
            final row = Map<String, dynamic>.from(raw as Map);
            final iid = row['internship_id']?.toString();
            final itrStatus =
                row['status']?.toString().toLowerCase().trim() ?? '';
            if (iid != null &&
                (itrStatus == 'submitted' ||
                    itrStatus == 'under_review' ||
                    itrStatus == 'pending')) {
              internshipsWithPendingItrs.add(iid);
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
        final canonicalStudentKey = studentId == null
            ? null
            : (studentsByKey[studentId]?['user_id']?.toString() ?? studentId);
        final rawStatus =
            (map['status']?.toString() ?? 'pending').toLowerCase().trim();

        final embeddedReviews = map['approval_reviews'] as List?;
        final reviews =
            (embeddedReviews ?? reviewsByInternshipId[internshipId] ?? const [])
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

        final facultyReviews = reviews.where((r) {
          final st = (r['review_stage']?.toString() ?? 'faculty')
              .toLowerCase()
              .trim();
          return st == 'faculty' || st == 'faculty_mentor';
        }).toList();
        final tpReviews = reviews.where((r) {
          final st = (r['review_stage']?.toString() ?? '').toLowerCase().trim();
          return st == 'tp_admin' || st == 'tp_officer' || st == 'tnp';
        }).toList();

        String resolvedFacultyStatus;
        if (facultyReviews.isNotEmpty) {
          resolvedFacultyStatus =
              (facultyReviews.first['status'] as String? ?? 'pending')
                  .toLowerCase()
                  .trim();
        } else if (rawStatus == 'approved' ||
            rawStatus == 'active' ||
            rawStatus == 'ongoing' ||
            rawStatus == 'in_progress' ||
            rawStatus == 'completed') {
          resolvedFacultyStatus = 'approved';
        } else if (rawStatus == 'rejected') {
          resolvedFacultyStatus = 'rejected';
        } else {
          resolvedFacultyStatus = 'pending';
        }

        if (rawStatus == 'completed') {
          completedInternships++;
        } else if (rawStatus == 'active' ||
            rawStatus == 'approved' ||
            rawStatus == 'ongoing' ||
            rawStatus == 'in_progress' ||
            (resolvedFacultyStatus == 'approved' && rawStatus != 'rejected')) {
          ongoingInternships++;
        }

        if (effectiveStage == ApprovalReviewStage.faculty) {
          if (resolvedFacultyStatus == 'approved') {
            approvedInternships++;
          } else if (resolvedFacultyStatus == 'rejected') {
            rejectedApplications++;
          } else {
            pendingApprovals++;
            if (canonicalStudentKey != null) {
              studentsNeedingReview.add(canonicalStudentKey);
            }
          }

          if (canonicalStudentKey != null &&
              (internshipsWithPendingDocs.contains(internshipId) ||
                  internshipsWithPendingItrs.contains(internshipId))) {
            studentsNeedingReview.add(canonicalStudentKey);
          }
        } else {
          final facultyApproved = resolvedFacultyStatus == 'approved';

          if (!facultyApproved) {
            continue;
          }

          if (tpReviews.isEmpty) {
            pendingApprovals++;
            if (canonicalStudentKey != null) {
              studentsNeedingReview.add(canonicalStudentKey);
            }
          } else {
            final latestStatus =
                (tpReviews.first['status'] as String? ?? 'pending')
                    .toLowerCase()
                    .trim();
            if (latestStatus == 'approved') {
              approvedInternships++;
            } else if (latestStatus == 'rejected') {
              rejectedApplications++;
            } else {
              pendingApprovals++;
              if (canonicalStudentKey != null) {
                studentsNeedingReview.add(canonicalStudentKey);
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
