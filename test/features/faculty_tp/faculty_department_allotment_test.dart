import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prashikshan/core/auth/auth_service.dart' as core_auth;
import 'package:prashikshan/features/approval/data/repositories/supabase_approval_repository.dart';
import 'package:prashikshan/features/approval/domain/entities/approval_review_stage.dart';
import 'package:prashikshan/features/auth/data/auth_service.dart';
import 'package:prashikshan/features/auth/models/app_user.dart';
import 'package:prashikshan/features/auth/presentation/register_screen.dart';
import 'package:prashikshan/features/faculty_tp/data/repositories/faculty_scope_resolver.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

String _fakeJwt(String sub) {
  final header = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
  final payload = base64Url.encode(utf8.encode(jsonEncode({
    'sub': sub,
    'aud': 'authenticated',
    'role': 'authenticated',
    'exp': 4102444800,
  })));
  return '$header.$payload.sig';
}

http.Response _jsonResponse(
  http.Request request,
  Object? body, {
  int statusCode = 200,
}) {
  final accept = request.headers['accept'] ?? request.headers['Accept'] ?? '';
  final wantsSingle = accept.contains('application/vnd.pgrst.object');
  if (wantsSingle && body is List) {
    if (body.isEmpty) {
      return http.Response(
        jsonEncode({'details': '0 rows', 'message': '0 rows'}),
        406,
        request: request,
        headers: {'content-type': 'application/json'},
      );
    }
    return http.Response(
      jsonEncode(body.first),
      statusCode,
      request: request,
      headers: {'content-type': 'application/json'},
    );
  }
  return http.Response(
    jsonEncode(body),
    statusCode,
    request: request,
    headers: {'content-type': 'application/json'},
  );
}

class _NoopAuthService extends AuthService {
  _NoopAuthService() : super();
}

void main() {
  group('Faculty department isolation & mentor allotment', () {
    test(
      'FacultyScopeResolver prevents CSE student from being in ME faculty scope',
      () {
        const meScope = FacultyScope(
          restricted: true,
          assignedStudentIds: {},
          department: 'ME',
          role: core_auth.AppRole.facultyMentor,
        );

        expect(
          FacultyScopeResolver.isStudentInScope(
            scope: meScope,
            studentIdentifiers: ['stu-cse-1'],
            studentDepartment: 'CSE',
          ),
          isFalse,
        );

        expect(
          FacultyScopeResolver.isStudentInScope(
            scope: meScope,
            studentIdentifiers: ['stu-unknown-1'],
            studentDepartment: null,
          ),
          isFalse,
        );

        expect(
          FacultyScopeResolver.isStudentInScope(
            scope: meScope,
            studentIdentifiers: ['stu-me-1'],
            studentDepartment: 'Mechanical Engineering',
          ),
          isTrue,
        );
      },
    );

    test(
      'SupabaseApprovalRepository isolates approval requests to faculty department',
      () async {
        final mockHttp = MockClient((request) async {
          final path = request.url.path;

          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt('faculty-me-1'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-me-1',
              'user': {
                'id': 'faculty-me-1',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'me.faculty@skit.ac.in',
              },
            });
          }

          if (path.endsWith('/rest/v1/profiles') &&
              request.url.queryParameters['id'] == 'eq.faculty-me-1') {
            return _jsonResponse(request, [
              {
                'id': 'faculty-me-1',
                'full_name': 'Prof. Mechanical',
                'email': 'me.faculty@skit.ac.in',
                'role': 'faculty_mentor',
                'department': 'ME',
                'branch': 'ME',
                'is_active': true,
              },
            ]);
          }

          if (path.endsWith('/rest/v1/faculty_details')) {
            return _jsonResponse(request, [
              {'user_id': 'faculty-me-1', 'department': 'ME'},
            ]);
          }

          if (path.endsWith('/rest/v1/faculty_mentor_assignments')) {
            return _jsonResponse(request, []);
          }

          if (path.endsWith('/rest/v1/internships')) {
            return _jsonResponse(request, [
              {
                'id': 'intern-cse-1',
                'student_id': 'stud-cse',
                'title': 'Flutter Intern',
                'company_name': 'TechCorp',
                'status': 'pending',
              },
              {
                'id': 'intern-me-1',
                'student_id': 'stud-me',
                'title': 'CAD Intern',
                'company_name': 'MechWorks',
                'status': 'pending',
              },
            ]);
          }

          if (path.endsWith('/rest/v1/students')) {
            return _jsonResponse(request, [
              {
                'id': 'stud-cse',
                'user_id': 'user-cse',
                'roll_number': '23CS001',
                'department': 'Computer Science',
              },
              {
                'id': 'stud-me',
                'user_id': 'user-me',
                'roll_number': '23ME014',
                'department': 'Mechanical Engineering',
              },
            ]);
          }

          if (path.endsWith('/rest/v1/profiles')) {
            return _jsonResponse(request, [
              {
                'id': 'user-cse',
                'full_name': 'CSE Student',
                'enrollment_no': '23CS001',
                'department': 'CSE',
                'branch': 'CSE',
              },
              {
                'id': 'user-me',
                'full_name': 'ME Student',
                'enrollment_no': '23ME014',
                'department': 'ME',
                'branch': 'ME',
              },
            ]);
          }

          return _jsonResponse(request, []);
        });

        final client = SupabaseClient(
          'https://example.supabase.co',
          'anon-key',
          authOptions: const AuthClientOptions(
            authFlowType: AuthFlowType.implicit,
          ),
          httpClient: mockHttp,
        );
        addTearDown(client.dispose);

        await client.auth.signInWithPassword(
          email: 'me.faculty@skit.ac.in',
          password: 'password123',
        );

        final repo = SupabaseApprovalRepository(client: client);
        final list = await repo.getApprovalRequests(
          stage: ApprovalReviewStage.faculty,
        );

        expect(list.length, 1);
        expect(list.first.internshipId, 'intern-me-1');
        expect(list.first.studentName, 'ME Student');
      },
    );

    test(
      'AppUser resolves department fallback & AuthService.register sends department for faculty',
      () async {
        Map<String, dynamic>? capturedSignupData;
        final mockHttp = MockClient((request) async {
          if (request.url.path.endsWith('/auth/v1/signup')) {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            capturedSignupData = Map<String, dynamic>.from(
              body['data'] as Map,
            );
            return _jsonResponse(request, {
              'user': {
                'id': 'new-fac-1',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'cse.fac@skit.ac.in',
                'user_metadata': capturedSignupData,
              },
              'session': null,
            });
          }
          return _jsonResponse(request, {});
        });

        final client = SupabaseClient(
          'https://example.supabase.co',
          'anon-key',
          authOptions: const AuthClientOptions(
            authFlowType: AuthFlowType.implicit,
          ),
          httpClient: mockHttp,
        );
        addTearDown(client.dispose);

        final authService = AuthService(client: client);
        await authService.register(
          email: 'cse.fac@skit.ac.in',
          password: 'StrongPassword@123',
          fullName: 'Dr. Mehta',
          role: 'faculty',
          branch: 'CSE',
          department: 'CSE',
          phone: '9876543210',
          emailRedirectTo: 'https://example.com/auth',
        );

        expect(capturedSignupData?['role'], 'faculty');
        expect(capturedSignupData?['branch'], 'CSE');
        expect(capturedSignupData?['department'], 'CSE');

        final appUser = AppUser.fromMap({
          'id': 'new-fac-1',
          'full_name': 'Dr. Mehta',
          'role': 'faculty_mentor',
          'department': 'CSE',
        }, email: 'cse.fac@skit.ac.in');
        expect(appUser.branch, 'CSE');
        expect(appUser.department, 'CSE');
      },
    );

    testWidgets(
      'RegisterScreen shows Department dropdown when Faculty role is selected',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: RegisterScreen(authService: _NoopAuthService()),
          ),
        );

        // Initially student role shows Branch and Enrollment number
        expect(find.text('Branch'), findsOneWidget);
        expect(find.text('Enrollment number'), findsOneWidget);

        // Switch role to Faculty
        await tester.tap(find.text('Student'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Faculty').last);
        await tester.pumpAndSettle();

        expect(find.text('Department'), findsOneWidget);
        expect(find.text('Enrollment number'), findsNothing);
      },
    );

    test('migration enforces faculty_details sync & department-matched allotment', () {
      final sql = File(
        'supabase/migrations/20270228000000_faculty_department_and_student_allotment.sql',
      ).readAsStringSync();

      expect(sql, contains('enforce_department_mentor_match'));
      expect(sql, contains('allot_student_to_department_faculty'));
      expect(sql, contains('allot_mentor_to_student'));
      expect(sql, contains('auto_allot_unassigned_students'));
      expect(sql, contains('INSERT INTO public.faculty_details'));
      expect(sql, contains('Cannot allot student from % department to faculty mentor from % department'));
      expect(sql, contains('is_current_user_student_record'));

      final hotfixSql = File(
        'supabase/migrations/20270229000000_fix_faculty_mentor_assignments_rls_recursion.sql',
      ).readAsStringSync();
      expect(hotfixSql, contains('is_current_user_student_record'));
      expect(hotfixSql, contains("tablename = 'faculty_mentor_assignments'"));
    });
  });
}
