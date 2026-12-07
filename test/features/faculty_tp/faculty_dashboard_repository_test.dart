import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prashikshan/features/approval/domain/entities/approval_review_stage.dart';
import 'package:prashikshan/features/faculty_tp/data/repositories/supabase_faculty_dashboard_repository.dart';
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

void main() {
  group('SupabaseFacultyDashboardRepository statistics', () {
    test(
      'computes non-zero counts when faculty has no department or mentor assignments',
      () async {
        final mockHttp = MockClient((request) async {
          final path = request.url.path;

          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt('faculty-1'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-f1',
              'user': {
                'id': 'faculty-1',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'faculty@example.com',
              },
            });
          }

          if (path.endsWith('/rest/v1/profiles') &&
              request.url.queryParameters['id'] == 'eq.faculty-1') {
            return _jsonResponse(request, [
              {
                'id': 'faculty-1',
                'full_name': 'Prof. Sharma',
                'email': 'faculty@example.com',
                'role': 'faculty_mentor',
                'department': null,
                'branch': null,
                'is_active': true,
              },
            ]);
          }

          if (path.endsWith('/rest/v1/faculty_mentor_assignments') ||
              path.endsWith('/rest/v1/faculty_details')) {
            return _jsonResponse(request, []);
          }

          if (path.endsWith('/rest/v1/internships')) {
            return _jsonResponse(request, [
              {
                'id': 'intern-1',
                'status': 'pending',
                'student_id': 'stud-1',
                'approval_reviews': [],
              },
              {
                'id': 'intern-2',
                'status': 'approved',
                'student_id': 'stud-2',
                'approval_reviews': [],
              },
              {
                'id': 'intern-3',
                'status': 'completed',
                'student_id': 'stud-3',
                'approval_reviews': [],
              },
              {
                'id': 'intern-4',
                'status': 'rejected',
                'student_id': 'stud-4',
                'approval_reviews': [],
              },
            ]);
          }

          if (path.endsWith('/rest/v1/students')) {
            return _jsonResponse(request, [
              {'id': 'stud-1', 'user_id': 'user-1', 'department': 'CSE'},
              {'id': 'stud-2', 'user_id': 'user-2', 'department': 'CSE'},
            ]);
          }

          if (path.endsWith('/rest/v1/internship_documents')) {
            return _jsonResponse(request, [
              {'internship_id': 'intern-2', 'faculty_status': 'pending'},
            ]);
          }

          if (path.endsWith('/rest/v1/itrs')) {
            return _jsonResponse(request, [
              {'internship_id': 'intern-3', 'status': 'submitted'},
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
          email: 'faculty@example.com',
          password: 'password123',
        );

        final repo = SupabaseFacultyDashboardRepository(client: client);
        final stats = await repo.getDashboardStatistics(
          stage: ApprovalReviewStage.faculty,
        );

        expect(stats.totalInternships, 4);
        expect(stats.pendingApprovals, 1);
        expect(stats.approvedInternships, 2); // approved + completed
        expect(stats.rejectedApplications, 1);
        expect(stats.ongoingInternships, 1);
        expect(stats.completedInternships, 1);
        // stud-1 (pending internship) + stud-2 (pending doc) + stud-3 (submitted ITR)
        expect(stats.studentsRequiringReview, 3);
      },
    );

    test(
      'scopes by faculty department, deduplicates students, and reconciles approval_reviews when embedded select fails',
      () async {
        final mockHttp = MockClient((request) async {
          final path = request.url.path;

          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt('faculty-cse'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-f2',
              'user': {
                'id': 'faculty-cse',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'cse@example.com',
              },
            });
          }

          if (path.endsWith('/rest/v1/profiles') &&
              request.url.queryParameters['id'] == 'eq.faculty-cse') {
            return _jsonResponse(request, [
              {
                'id': 'faculty-cse',
                'full_name': 'Prof. Verma',
                'role': 'faculty_mentor',
                'department': null,
                'branch': 'CSE',
                'is_active': true,
              },
            ]);
          }

          if (path.endsWith('/rest/v1/faculty_mentor_assignments') ||
              path.endsWith('/rest/v1/faculty_details')) {
            return _jsonResponse(request, []);
          }

          if (path.endsWith('/rest/v1/internships')) {
            final select = request.url.queryParameters['select'] ?? '';
            if (select.contains('approval_reviews')) {
              return _jsonResponse(
                request,
                {'code': 'PGRST200', 'message': 'Relationship not found'},
                statusCode: 400,
              );
            }
            return _jsonResponse(request, [
              {'id': 'i-cse-1', 'status': 'pending', 'student_id': 'stud-a'},
              {'id': 'i-cse-2', 'status': 'pending', 'student_id': 'user-a'},
              {'id': 'i-ece-1', 'status': 'pending', 'student_id': 'stud-ece'},
            ]);
          }

          if (path.endsWith('/rest/v1/approval_reviews')) {
            return _jsonResponse(request, [
              {
                'id': 'rev-1',
                'internship_id': 'i-cse-1',
                'status': 'approved',
                'review_stage': 'faculty',
                'created_at': '2026-12-06T10:00:00.000Z',
              },
            ]);
          }

          if (path.endsWith('/rest/v1/students')) {
            return _jsonResponse(request, [
              {
                'id': 'stud-a',
                'user_id': 'user-a',
                'department': 'Computer Science and Engineering',
              },
              {
                'id': 'stud-ece',
                'user_id': 'user-ece',
                'department': 'ECE',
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
          email: 'cse@example.com',
          password: 'password123',
        );

        final repo = SupabaseFacultyDashboardRepository(client: client);
        final stats = await repo.getDashboardStatistics(
          stage: ApprovalReviewStage.faculty,
        );

        // ECE record filtered out; both CSE rows (stud-a and user-a) included
        expect(stats.totalInternships, 2);
        // i-cse-1 reconciled via approval_reviews -> approved + ongoing
        expect(stats.approvedInternships, 1);
        expect(stats.ongoingInternships, 1);
        // i-cse-2 is still pending -> 1 pending approval & 1 unique student
        expect(stats.pendingApprovals, 1);
        expect(stats.studentsRequiringReview, 1);
      },
    );
  });
}
