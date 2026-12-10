import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prashikshan/core/storage/cache_service.dart';
import 'package:prashikshan/features/geo_progress/services/geo_progress_queue.dart';
import 'package:prashikshan/features/geo_progress/services/geo_progress_service.dart';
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
  late Box<Map> queueBox;

  setUp(() async {
    hiveDirectory = await Directory.systemTemp.createTemp('geo-progress-');
    Hive.init(hiveDirectory.path);
    await CacheService.init();
    queueBox = await Hive.openBox<Map>(GeoProgressQueue.boxName);
  });

  tearDown(() async {
    await Hive.close();
    await hiveDirectory.delete(recursive: true);
  });

  group('GeoProgressService progress_updates schema fallbacks', () {
    test(
      'submitProgress falls back to minimal progress_updates insert when client_ref upsert fails',
      () async {
        final insertPayloads = <Map<String, dynamic>>[];

        final mockHttp = MockClient((request) async {
          final path = request.url.path;

          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt('student-user-1'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-1',
              'user': {
                'id': 'student-user-1',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'student@example.com',
              },
            });
          }

          if (path.endsWith('/rest/v1/students') && request.method == 'GET') {
            return _jsonResponse(request, []);
          }

          if (path.endsWith('/rest/v1/progress_updates') &&
              request.method == 'POST') {
            final payload = jsonDecode(request.body) as Map<String, dynamic>;
            insertPayloads.add(payload);

            if (request.url.queryParameters.containsKey('on_conflict')) {
              return _jsonResponse(
                request,
                {
                  'code': '42P10',
                  'message':
                      'there is no unique or exclusion constraint matching the ON CONFLICT specification',
                },
                statusCode: 400,
              );
            }
            if (payload.containsKey('client_ref')) {
              return _jsonResponse(
                request,
                {
                  'code': 'PGRST204',
                  'message': "Could not find the 'client_ref' column",
                },
                statusCode: 400,
              );
            }
            return _jsonResponse(
              request,
              [
                {
                  'id': 'prog-1',
                  'internship_id': payload['internship_id'],
                  'student_id': payload['student_id'],
                  'percent': payload['percent'],
                  'note': payload['note'],
                  'created_at': '2026-12-05T10:00:00.000Z',
                },
              ],
              statusCode: 201,
            );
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

        final service = GeoProgressService(
          client: client,
          queue: GeoProgressQueue(box: queueBox),
        );

        final saved = await service.submitProgress(
          internshipId: 'intern-1',
          progressPercent: 15,
          taskSummary: 'Completed UI tasks',
        );

        expect(saved.progressPercent, 15);
        expect(saved.taskSummary, 'Completed UI tasks');
        expect(insertPayloads.last, {
          'internship_id': 'intern-1',
          'student_id': 'student-user-1',
          'percent': 15,
          'note': 'Completed UI tasks',
        });
      },
    );

    test(
      'fetchHistory falls back to created_at order when captured_at column is absent',
      () async {
        final mockHttp = MockClient((request) async {
          final path = request.url.path;

          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt('student-user-1'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-1',
              'user': {
                'id': 'student-user-1',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'student@example.com',
              },
            });
          }

          if (path.endsWith('/rest/v1/progress_updates') &&
              request.method == 'GET') {
            final order = request.url.queryParameters['order'] ?? '';
            if (order.startsWith('captured_at')) {
              return _jsonResponse(
                request,
                {
                  'code': '42703',
                  'message': 'column progress_updates.captured_at does not exist',
                },
                statusCode: 400,
              );
            }
            return _jsonResponse(request, [
              {
                'id': 'prog-10',
                'internship_id': 'intern-1',
                'student_id': 'student-user-1',
                'percent': 30,
                'note': 'Week 1 done',
                'created_at': '2026-12-05T09:00:00.000Z',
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
          email: 'student@example.com',
          password: 'password123',
        );

        final service = GeoProgressService(
          client: client,
          queue: GeoProgressQueue(box: queueBox),
        );

        final history = await service.fetchHistory('intern-1');
        expect(history.length, 1);
        expect(history.first.progressPercent, 30);
        expect(history.first.taskSummary, 'Week 1 done');
      },
    );
  });
}
