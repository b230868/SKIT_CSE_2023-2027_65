import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prashikshan/core/storage/cache_service.dart';
import 'package:prashikshan/features/internship/data/internship_service.dart';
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
  late Directory hiveDirectory;

  setUp(() async {
    hiveDirectory = await Directory.systemTemp.createTemp('intern-apply-');
    Hive.init(hiveDirectory.path);
    await CacheService.init();
  });

  tearDown(() async {
    await Hive.close();
    await hiveDirectory.delete(recursive: true);
  });

  group('Internship application -> Faculty notification dispatch', () {
    test(
      'InternshipService.create invokes notify_faculty_on_new_internship RPC with created internship id',
      () async {
        Map<String, dynamic>? rpcPayload;

        final mockHttp = MockClient((request) async {
          final path = request.url.path;

          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt('student-u1'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-s1',
              'user': {
                'id': 'student-u1',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'student@example.com',
                'user_metadata': {'full_name': 'Vidhi Sharma'},
              },
            });
          }

          if (path.endsWith('/rest/v1/profiles') && request.method == 'GET') {
            return _jsonResponse(request, [
              {'id': 'student-u1'},
            ]);
          }

          if (path.endsWith('/rest/v1/students') && request.method == 'GET') {
            return _jsonResponse(request, [
              {'id': 'student-row-1'},
            ]);
          }

          if (path.endsWith('/rest/v1/internships') &&
              request.method == 'POST') {
            return _jsonResponse(
              request,
              [
                {'id': 'intern-new-101'},
              ],
              statusCode: 201,
            );
          }

          if (path.endsWith('/rest/v1/rpc/notify_faculty_on_new_internship')) {
            rpcPayload = jsonDecode(request.body) as Map<String, dynamic>;
            return _jsonResponse(request, 2);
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
          email: 'student@example.com',
          password: 'password123',
        );

        final service = InternshipService(client: client);
        await service.create(
          companyName: 'Rolex',
          title: 'Product Design Intern',
          mode: 'onsite',
          startDate: DateTime(2026, 6, 1),
          endDate: DateTime(2026, 8, 1),
        );

        expect(rpcPayload, isNotNull);
        expect(rpcPayload!['p_internship_id'], 'intern-new-101');
        expect(rpcPayload!['p_student_id'], 'student-u1');
        expect(rpcPayload!['p_title'], 'Product Design Intern');
        expect(rpcPayload!['p_company_name'], 'Rolex');
      },
    );

    test(
      'InternshipService.create falls back to assigned faculty notifications when RPC is absent',
      () async {
        final rpcCalls = <Map<String, dynamic>>[];

        final mockHttp = MockClient((request) async {
          final path = request.url.path;

          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt('student-u2'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-s2',
              'user': {
                'id': 'student-u2',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'student2@example.com',
                'user_metadata': {'full_name': 'Vidhi'},
              },
            });
          }

          if (path.endsWith('/rest/v1/profiles') && request.method == 'GET') {
            final idFilter = request.url.queryParameters['id'];
            if (idFilter == 'eq.faculty-mentor-9') {
              return _jsonResponse(request, [
                {'id': 'faculty-mentor-9'},
              ]);
            }
            return _jsonResponse(request, [
              {'id': 'student-u2'},
            ]);
          }

          if (path.endsWith('/rest/v1/students') && request.method == 'GET') {
            return _jsonResponse(request, [
              {'id': 'student-row-2'},
            ]);
          }

          if (path.endsWith('/rest/v1/internships') &&
              request.method == 'POST') {
            return _jsonResponse(
              request,
              [
                {'id': 'intern-new-202'},
              ],
              statusCode: 201,
            );
          }

          if (path.endsWith('/rest/v1/rpc/notify_faculty_on_new_internship')) {
            return _jsonResponse(
              request,
              {'code': 'PGRST202', 'message': 'Function not found'},
              statusCode: 404,
            );
          }

          if (path.endsWith('/rest/v1/faculty_mentor_assignments') &&
              request.method == 'GET') {
            return _jsonResponse(request, [
              {'mentor_id': 'faculty-mentor-9'},
            ]);
          }

          if (path.endsWith('/rest/v1/rpc/create_user_notification')) {
            rpcCalls.add(jsonDecode(request.body) as Map<String, dynamic>);
            return _jsonResponse(request, 'notif-fac-1');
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
          email: 'student2@example.com',
          password: 'password123',
        );

        final service = InternshipService(client: client);
        await service.create(
          companyName: 'Google',
          title: 'SWE Intern',
          mode: 'hybrid',
          startDate: DateTime(2026, 6, 1),
          endDate: DateTime(2026, 8, 30),
        );

        expect(rpcCalls.length, 1);
        expect(rpcCalls.first['p_user_id'], 'faculty-mentor-9');
        expect(rpcCalls.first['p_title'], 'New Internship Application');
        expect(rpcCalls.first['p_body'], contains('Vidhi applied for SWE Intern at Google'));
        expect(rpcCalls.first['p_type'], 'application');
        expect(rpcCalls.first['p_internship_id'], 'intern-new-202');
      },
    );
  });
}
