import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/auth/auth_service.dart';
import '../../../faculty_tp/data/repositories/faculty_scope_resolver.dart';
import '../../domain/entities/faculty_report_data.dart';
import '../models/mock_faculty_report_data.dart';
import 'faculty_report_repository.dart';

class SupabaseFacultyReportRepository implements FacultyReportRepository {
  final SupabaseClient? _providedClient;

  SupabaseFacultyReportRepository({SupabaseClient? client})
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
  Future<FacultyReportData> getReportData() async {
    final client = _client;
    if (client == null) {
      return MockFacultyReportData.sampleReport;
    }

    await AuthService.requireAuthenticatedClient(client: client);

    try {
      final scope = await FacultyScopeResolver.resolve(client);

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

      final studentIds = internships
          .map((e) => e['student_id']?.toString())
          .whereType<String>()
          .toSet()
          .toList();

      final Map<String, Map<String, dynamic>> studentsByKey = {};
      final Map<String, Map<String, dynamic>> profilesMap = {};
      final Map<String, String> deptMapByStudentId = {};
      if (studentIds.isNotEmpty) {
        final Map<String, String> userIdByStudentKey = {};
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
            final sMap = Map<String, dynamic>.from(s as Map);
            final sid = sMap['id']?.toString();
            final uid = sMap['user_id']?.toString();
            final dept = sMap['department']?.toString();
            if (sid != null) studentsByKey[sid] = sMap;
            if (uid != null) studentsByKey[uid] = sMap;
            if (sid != null && uid != null) userIdByStudentKey[sid] = uid;
            if (uid != null) userIdByStudentKey[uid] = uid;
            if (dept != null && dept.isNotEmpty) {
              if (sid != null) deptMapByStudentId[sid] = dept;
              if (uid != null) deptMapByStudentId[uid] = dept;
            }
          }
        } catch (_) {}

        final profileLookupIds = <String>{
          ...studentIds,
          ...userIdByStudentKey.values,
        }.toList();

        if (profileLookupIds.isNotEmpty) {
          try {
            final profs = await client
                .from('profiles')
                .select('id, department, branch')
                .inFilter('id', profileLookupIds);
            final Map<String, String> deptByProfileId = {};
            for (final p in (profs as List)) {
              final pMap = Map<String, dynamic>.from(p as Map);
              final id = pMap['id']?.toString();
              final d =
                  pMap['department']?.toString() ?? pMap['branch']?.toString();
              if (id != null) profilesMap[id] = pMap;
              if (id != null && d != null && d.isNotEmpty) {
                deptByProfileId[id] = d;
                deptMapByStudentId.putIfAbsent(id, () => d);
              }
            }
            for (final entry in userIdByStudentKey.entries) {
              final d = deptByProfileId[entry.value];
              if (d != null && d.isNotEmpty) {
                deptMapByStudentId.putIfAbsent(entry.key, () => d);
              }
            }
          } catch (_) {}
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

      if (scopedInternships.isEmpty &&
          scope.restricted &&
          scope.assignedStudentIds.isEmpty) {
        scopedInternships = internships;
      }

      int total = 0;
      int pending = 0;
      int underReview = 0;
      int approved = 0;
      int rejected = 0;
      int facultyStage = 0;
      int tpStage = 0;
      final deptMap = <String, int>{};

      for (final map in scopedInternships) {
        total++;

        final internshipId = map['id']?.toString() ?? '';
        final studentId = map['student_id']?.toString();
        final dept =
            (studentId != null ? deptMapByStudentId[studentId] : null) ??
            'General';
        deptMap[dept] = (deptMap[dept] ?? 0) + 1;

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

        if (reviews.isNotEmpty) {
          final latest = reviews.first;
          final status =
              (latest['status'] as String? ?? 'pending').toLowerCase().trim();
          final stage = (latest['review_stage'] as String? ?? 'faculty')
              .toLowerCase()
              .trim();

          if (stage == 'faculty' || stage == 'faculty_mentor') facultyStage++;
          if (stage == 'tp_admin' || stage == 'tp_officer' || stage == 'tnp') {
            tpStage++;
          }

          if (status == 'pending' || status == 'planned') {
            pending++;
          } else if (status == 'under_review') {
            underReview++;
          } else if (status == 'approved' ||
              status == 'active' ||
              status == 'ongoing' ||
              status == 'in_progress' ||
              status == 'completed' ||
              status == 'verified') {
            approved++;
          } else if (status == 'rejected') {
            rejected++;
          } else {
            pending++;
          }
        } else {
          final rawStatus =
              (map['status']?.toString() ?? 'pending').toLowerCase().trim();
          if (rawStatus == 'approved' ||
              rawStatus == 'active' ||
              rawStatus == 'ongoing' ||
              rawStatus == 'in_progress' ||
              rawStatus == 'completed' ||
              rawStatus == 'verified') {
            approved++;
            tpStage++;
          } else if (rawStatus == 'rejected') {
            rejected++;
            facultyStage++;
          } else if (rawStatus == 'under_review') {
            underReview++;
            facultyStage++;
          } else {
            pending++;
            facultyStage++;
          }
        }
      }

      return FacultyReportData(
        totalInternships: total,
        pendingApprovals: pending,
        underReviewApprovals: underReview,
        approvedInternships: approved,
        rejectedApplications: rejected,
        facultyStageCount: facultyStage,
        tpStageCount: tpStage,
        departmentSummary: deptMap,
      );
    } on PostgrestException catch (e) {
      if (e.code == '42501' ||
          e.message.toLowerCase().contains('permission denied')) {
        throw const UnauthorizedException(
          'Your account does not have permission to access report data.',
        );
      }
      rethrow;
    }
  }
}
