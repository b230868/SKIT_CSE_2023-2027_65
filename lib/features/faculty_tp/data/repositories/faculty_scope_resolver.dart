import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/auth/auth_service.dart';

/// Authorization scope resolved for the signed-in faculty / T&P user.
class FacultyScope {
  final bool restricted;
  final Set<String> assignedStudentIds;
  final String? department;
  final AppRole role;

  const FacultyScope({
    required this.restricted,
    required this.assignedStudentIds,
    required this.department,
    required this.role,
  });

  bool get hasAnyScopeCriteria =>
      !restricted ||
      assignedStudentIds.isNotEmpty ||
      (department != null && department!.trim().isNotEmpty);
}

/// Shared helper to resolve faculty mentor scoping and branch normalization across repositories.
class FacultyScopeResolver {
  static String normalizeBranch(String? raw) {
    var clean = (raw ?? '')
        .toLowerCase()
        .trim()
        .replaceAll(RegExp(r'\s+'), ' ');
    clean = clean
        .replaceFirst(RegExp(r'^(b\.?\s*tech|b\.?\s*e\.?|m\.?\s*tech)\s+'), '')
        .trim();
    const aliases = <String, String>{
      'cse': 'cse',
      'cs': 'cse',
      'computer science': 'cse',
      'computer science & engineering': 'cse',
      'computer science and engineering': 'cse',
      'it': 'it',
      'information technology': 'it',
      'iot': 'iot',
      'internet of things': 'iot',
      'ce': 'civil',
      'civil': 'civil',
      'civil engineering': 'civil',
      'me': 'mechanical',
      'mech': 'mechanical',
      'mechanical': 'mechanical',
      'mechanical engineering': 'mechanical',
      'ee': 'electrical',
      'electrical': 'electrical',
      'electrical engineering': 'electrical',
      'ece': 'ece',
      'ec': 'ece',
      'electronics': 'ece',
      'electronics & communication': 'ece',
      'electronics and communication engineering': 'ece',
    'artificial intelligence & data science': 'aids',
      'ai & ds': 'aids',
      'ai and ds': 'aids',
      'aids': 'aids',
      'artificial intelligence': 'ai',
      'ds': 'ds',
      'data science': 'ds',
    };
    return aliases[clean] ?? clean;
  }

  static Future<FacultyScope> resolve(SupabaseClient client) async {
    final authService = AuthService(client: client);
    final profile = await authService.getCurrentUserProfile();
    final role = profile?.role ?? AppRole.student;

    if (profile == null) {
      return FacultyScope(
        restricted: true,
        assignedStudentIds: const {},
        department: null,
        role: role,
      );
    }

    if (role == AppRole.tpOfficer || role == AppRole.admin) {
      return FacultyScope(
        restricted: false,
        assignedStudentIds: const {},
        department: profile.department,
        role: role,
      );
    }

    if (role != AppRole.facultyMentor) {
      throw const UnauthorizedException(
        'Only faculty mentors, T&P officers, and administrators can access faculty monitoring.',
      );
    }

    final assignedIds = <String>{};
    String? department;

    try {
      final assignments = await client
          .from('faculty_mentor_assignments')
          .select('student_id, students(id, user_id)')
          .eq('mentor_id', profile.id);
      for (final row in (assignments as List)) {
        final map = Map<String, dynamic>.from(row as Map);
        final sid = map['student_id']?.toString();
        if (sid != null && sid.isNotEmpty) assignedIds.add(sid);
        final studentRel = map['students'];
        if (studentRel is Map) {
          final relId = studentRel['id']?.toString();
          final relUserId = studentRel['user_id']?.toString();
          if (relId != null && relId.isNotEmpty) assignedIds.add(relId);
          if (relUserId != null && relUserId.isNotEmpty) {
            assignedIds.add(relUserId);
          }
        }
      }
    } catch (_) {
      // Optional relationship / RLS fallback
    }

    try {
      final detail = await client
          .from('faculty_details')
          .select('department')
          .eq('user_id', profile.id)
          .maybeSingle();
      final detailDept = detail?['department']?.toString().trim();
      if (detailDept != null && detailDept.isNotEmpty) {
        department = detailDept;
      }
    } catch (_) {}

    if (department == null || department.isEmpty) {
      try {
        final profileRow = await client
            .from('profiles')
            .select('department, branch')
            .eq('id', profile.id)
            .maybeSingle();
        final pDept = profileRow?['department']?.toString().trim();
        final pBranch = profileRow?['branch']?.toString().trim();
        if (pDept != null && pDept.isNotEmpty) {
          department = pDept;
        } else if (pBranch != null && pBranch.isNotEmpty) {
          department = pBranch;
        }
      } catch (_) {}
    }

    if (department == null || department.isEmpty) {
      final fallbackDept = profile.department?.trim();
      if (fallbackDept != null && fallbackDept.isNotEmpty) {
        department = fallbackDept;
      }
    }

    if (department == null || department.isEmpty) {
      final meta = client.auth.currentUser?.userMetadata;
      final metaDept = (meta?['department'] ?? meta?['branch'])
          ?.toString()
          .trim();
      if (metaDept != null && metaDept.isNotEmpty) {
        department = metaDept;
      }
    }

    final hasExplicitScope =
        assignedIds.isNotEmpty || (department != null && department.isNotEmpty);

    return FacultyScope(
      restricted: hasExplicitScope,
      assignedStudentIds: assignedIds,
      department: department,
      role: role,
    );
  }

  static bool isStudentInScope({
    required FacultyScope scope,
    required List<String?> studentIdentifiers,
    required String? studentDepartment,
  }) {
    if (!scope.restricted || !scope.hasAnyScopeCriteria) return true;

    for (final id in studentIdentifiers) {
      if (id != null &&
          id.isNotEmpty &&
          scope.assignedStudentIds.contains(id)) {
        return true;
      }
    }

    final scopeDept = scope.department;
    if (scopeDept != null && scopeDept.isNotEmpty) {
      if (studentDepartment == null || studentDepartment.trim().isEmpty) {
        return false;
      }
      return normalizeBranch(scopeDept) == normalizeBranch(studentDepartment);
    }

    return false;
  }
}
