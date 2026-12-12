import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prashikshan/features/itr/data/repositories/supabase_itr_repository.dart';
import 'package:prashikshan/services/notification_service.dart';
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
        jsonEncode({
          'details': 'The result contains 0 rows',
          'message': 'JSON object requested, multiple (or no) rows returned',
        }),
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
  const itrUuid1 = '11111111-1111-4111-8111-111111111123';
  const itrUuid2 = '22222222-2222-4222-8222-222222222456';
  const internUuid1 = '33333333-3333-4333-8333-333333333099';
  const internUuid2 = '44444444-4444-4444-8444-444444444022';
  const facultyUuid = '55555555-5555-4555-8555-555555555001';

  group('ITR review -> student notification dispatch', () {
    test(
      'reviewItr queries safe itrs columns, resolves student user_id, and calls create_user_notification RPC',
      () async {
        final recordedRequests = <({String method, Uri url, Object? body})>[];

        final mockHttp = MockClient((request) async {
          final parsedBody =
              request.body.isNotEmpty ? jsonDecode(request.body) : null;
          recordedRequests.add((
            method: request.method,
            url: request.url,
            body: parsedBody,
          ));

          final path = request.url.path;

          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {

              'access_token': _fakeJwt('reviewer-user-1'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'reviewer-refresh-1',
              'user': {
                'id': 'reviewer-user-1',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'reviewer1@example.com',
              },
            });
          }

          if (path.endsWith('/rest/v1/profiles')) {
            return _jsonResponse(request, [
              {'role': 'faculty', 'is_active': true},

              'access_token': _fakeJwt(facultyUuid),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-f1',
              'user': {
                'id': facultyUuid,
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'faculty@example.com',
              },
            });
          }

          if (path.endsWith('/rest/v1/profiles') && request.method == 'GET') {
            return _jsonResponse(request, [
              {'role': 'faculty_mentor', 'is_active': true},

            ]);
          }

          if (path.endsWith('/rest/v1/itrs') && request.method == 'GET') {
            final select = request.url.queryParameters['select'] ?? '';
            if (select.contains('internship_title')) {
              return _jsonResponse(
                request,
                {
                  'code': 'PGRST204',
                  'message': "Could not find the 'internship_title' column",
                },
                statusCode: 400,
              );
            }
            return _jsonResponse(request, [
              {

                'id': '00000000-0000-4000-8000-000000000123',

                'id': itrUuid1,

                'student_id': 'student-row-1',
                'internship_id': internUuid1,
                'project_title': 'Smart Campus Portal',

                'status': 'approved',

                'status': 'submitted',

              },
            ]);
          }

          if (path.endsWith('/rest/v1/rpc/submit_itr_review_atomic')) {
            return _jsonResponse(
              request,
              {'code': 'PGRST202', 'message': 'Could not find the function'},
              statusCode: 404,
            );
          }

          if (path.endsWith('/rest/v1/itrs') && request.method == 'PATCH') {
            return _jsonResponse(request, [

              {
                'id': '00000000-0000-4000-8000-000000000123',
                'status': 'approved',
              },

              {'id': itrUuid1, 'status': 'approved'},

            ]);
          }

          if (path.endsWith('/rest/v1/students') && request.method == 'GET') {
            return _jsonResponse(request, [
              {'user_id': 'profile-user-1'},
            ]);
          }

          if (path.endsWith('/rest/v1/rpc/create_user_notification')) {
            return _jsonResponse(request, 'notif-1');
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

          email: 'reviewer1@example.com',

          email: 'faculty@example.com',

          password: 'password123',
        );

        final repo = SupabaseItrRepository(client: client);
        await repo.reviewItr(

          itrId: '00000000-0000-4000-8000-000000000123',

          itrId: itrUuid1,

          status: 'approved',
          remarks: 'Well structured report and deliverables verified.',
          reviewerName: 'Faculty Mentor',
        );

        final rpcCall = recordedRequests.firstWhere(
          (r) => r.url.path.endsWith('/rest/v1/rpc/create_user_notification'),
        );
        final params = rpcCall.body as Map<String, dynamic>;
        expect(params['p_user_id'], 'profile-user-1');
        expect(params['p_title'], 'ITR Approved');
        expect(params['p_body'], contains('Smart Campus Portal'));
        expect(params['p_type'], 'document');
        expect(params['p_internship_id'], internUuid1);
      },
    );

    test(
      'reviewItr falls back to recipient_id/message/enum direct insert on rejection when RPC and user_id insert fail',
      () async {
        final notificationInserts = <Map<String, dynamic>>[];

        final mockHttp = MockClient((request) async {
          final path = request.url.path;

          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {

              'access_token': _fakeJwt('reviewer-user-2'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'reviewer-refresh-2',
              'user': {
                'id': 'reviewer-user-2',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'reviewer2@example.com',
              },
            });
          }

          if (path.endsWith('/rest/v1/profiles')) {
            return _jsonResponse(request, [
              {'role': 'faculty', 'is_active': true},

              'access_token': _fakeJwt(facultyUuid),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-f2',
              'user': {
                'id': facultyUuid,
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'faculty@example.com',
              },
            });
          }

          if (path.endsWith('/rest/v1/profiles') && request.method == 'GET') {
            return _jsonResponse(request, [
              {'role': 'faculty_mentor', 'is_active': true},

            ]);
          }

          if (path.endsWith('/rest/v1/itrs') && request.method == 'GET') {
            final select = request.url.queryParameters['select'] ?? '';
            if (select.contains('internship_title')) {
              return _jsonResponse(
                request,
                {
                  'code': 'PGRST204',
                  'message': "Could not find the 'internship_title' column",
                },
                statusCode: 400,
              );
            }
            return _jsonResponse(request, [
              {

                'id': '00000000-0000-4000-8000-000000000456',

                'id': itrUuid2,

                'student_id': 'student-row-2',
                'internship_id': internUuid2,
                'project_title': null,

                'status': 'rejected',

                'status': 'submitted',

              },
            ]);
          }

          if (path.endsWith('/rest/v1/rpc/submit_itr_review_atomic')) {
            return _jsonResponse(
              request,
              {'code': 'PGRST202', 'message': 'Could not find the function'},
              statusCode: 404,
            );
          }

          if (path.endsWith('/rest/v1/internships') &&
              request.method == 'GET') {
            return _jsonResponse(request, [
              {
                'id': internUuid2,
                'student_id': 'student-row-2',
                'title': 'Cloud DevOps Intern',
              },
            ]);
          }

          if (path.endsWith('/rest/v1/itrs') && request.method == 'PATCH') {
            return _jsonResponse(request, [

              {
                'id': '00000000-0000-4000-8000-000000000456',
                'status': 'rejected',
              },

              {'id': itrUuid2, 'status': 'rejected'},

            ]);
          }

          if (path.endsWith('/rest/v1/students') && request.method == 'GET') {
            return _jsonResponse(request, [
              {'user_id': 'profile-user-2'},
            ]);
          }

          if (path.endsWith('/rest/v1/rpc/create_user_notification')) {
            return _jsonResponse(
              request,
              {'message': 'RPC not found'},
              statusCode: 404,
            );
          }

          if (path.endsWith('/rest/v1/notifications') &&
              request.method == 'POST') {
            final payload = jsonDecode(request.body) as Map<String, dynamic>;
            notificationInserts.add(payload);

            // Simulate strict Prisma-style notifications schema (`recipient_id`, `message`, enum `type`).
            if (!payload.containsKey('recipient_id')) {
              return _jsonResponse(
                request,
                {'message': 'column "user_id" does not exist'},
                statusCode: 400,
              );
            }
            return _jsonResponse(request, [payload], statusCode: 201);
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

          email: 'reviewer2@example.com',

          email: 'faculty@example.com',

          password: 'password123',
        );

        final repo = SupabaseItrRepository(client: client);
        await repo.reviewItr(

          itrId: '00000000-0000-4000-8000-000000000456',

          itrId: itrUuid2,

          status: 'rejected',
          remarks: 'Missing faculty signature on the report.',
          reviewerName: 'Faculty Mentor',
        );

        expect(notificationInserts, isNotEmpty);
        final accepted = notificationInserts.last;
        expect(accepted['recipient_id'], 'profile-user-2');
        expect(accepted['title'], 'ITR Rejected');
        expect(accepted['message'], contains('Cloud DevOps Intern'));
        expect(accepted['message'], contains('Missing faculty signature'));
        expect(accepted['type'], 'itr_rejected');
      },
    );
  });

  group('Student notification reading (recipient_id schema)', () {
    test(
      'NotificationService.list reads notifications keyed by recipient_id when or-filter falls back',
      () async {
        final queries = <Uri>[];

        final mockHttp = MockClient((request) async {
          final path = request.url.path;

          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt('profile-user-9'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-9',
              'user': {
                'id': 'profile-user-9',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'student9@example.com',
              },
            });
          }

          if (path.endsWith('/rest/v1/notifications') &&
              request.method == 'GET') {
            queries.add(request.url);
            final params = request.url.queryParameters;
            if (params.containsKey('or') || params.containsKey('user_id')) {
              return _jsonResponse(
                request,
                {'message': 'column "user_id" does not exist'},
                statusCode: 400,
              );
            }
            return _jsonResponse(request, [
              {
                'id': 'notif-itr-9',
                'recipient_id': 'profile-user-9',
                'title': 'ITR Approved',
                'message':
                    'Your Industrial Training Report (ITR) for FinTech App has been approved by your Faculty Mentor.',
                'type': 'itr_approved',
                'reference_type': 'itr',
                'reference_id': 'itr-900',
                'is_read': false,
                'created_at': '2026-12-05T10:00:00.000Z',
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
          email: 'student9@example.com',
          password: 'password123',
        );

        final service = NotificationService(client: client);
        final list = await service.list();

        expect(
          queries.any((u) => u.queryParameters['recipient_id'] != null),
          isTrue,
        );
        final itrNotif = list.firstWhere((n) => n.id == 'notif-itr-9');
        expect(itrNotif.title, 'ITR Approved');
        expect(itrNotif.body, contains('FinTech App'));
        expect(itrNotif.type, 'itr_approved');
        expect(itrNotif.applicationId, 'itr-900');
        expect(itrNotif.isRead, isFalse);
      },
    );
  });
}
