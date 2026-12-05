import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prashikshan/services/analytics_service.dart';
import 'package:prashikshan/services/report_service.dart';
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
    ReportService.clearCache();
    hiveDirectory = await Directory.systemTemp.createTemp('analytics-cache-');
    Hive.init(hiveDirectory.path);
  });

  tearDown(() async {
    ReportService.clearCache();
    await Hive.close();
    await hiveDirectory.delete(recursive: true);
  });

  group('AnalyticsService & ReportService per-internship isolation', () {
    test(
      'purges legacy unscoped cache, clears stale cache when DB is empty, and never returns fake sample data',
      () async {
        final box = await Hive.openBox('progress_analytics_cache');
        await box.put(
          'student_analytics',
          jsonEncode({
            'student_name': 'Old Stale User',
            'latest_progress': 85,
            'total_applications': 3,
          }),
        );
        await box.put(
          'student_analytics:student-u1:intern-old',
          jsonEncode({
            'student_name': 'Old Stale User',
            'latest_progress': 85,
            'total_applications': 1,
          }),
        );

        final mockHttp = MockClient((request) async {
          final path = request.url.path;
          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt('student-u1'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-1',
              'user': {
                'id': 'student-u1',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'student@example.com',
              },
            });
          }
          if (path.endsWith('/rest/v1/rpc/get_student_analytics')) {
            return _jsonResponse(
              request,
              {'message': 'RPC not found'},
              statusCode: 404,
            );
          }
          if (path.endsWith('/rest/v1/profiles')) {
            return _jsonResponse(request, [
              {'full_name': 'Vidhi'},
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

        final service = AnalyticsService(client: client);
        final res = await service.loadReport(internshipId: 'intern-old');

        expect(res, isNotNull);
        expect(res!.fromCache, isFalse);
        expect(res.summary.totalApplications, 0);
        expect(res.summary.latestProgress, 0);
        expect(res.summary.progressHistory, isEmpty);

        // Both legacy unscoped key and stale deleted internship key must be gone.
        expect(box.containsKey('student_analytics'), isFalse);
        expect(box.containsKey('student_analytics:student-u1:intern-old'), isFalse);
      },
    );

    test(
      'scopes live and offline saved analytics strictly per selected internshipId',
      () async {
        var simulateOffline = false;

        final mockHttp = MockClient((request) async {
          final path = request.url.path;
          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt('student-u2'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-2',
              'user': {
                'id': 'student-u2',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'student2@example.com',
              },
            });
          }

          if (simulateOffline) {
            return _jsonResponse(
              request,
              {'code': '57P01', 'message': 'offline'},
              statusCode: 400,
            );
          }

          final idFilter = request.url.queryParameters['id'] ?? '';
          final iidFilter = request.url.queryParameters['internship_id'] ?? '';

          if (path.endsWith('/rest/v1/internships')) {
            final all = [
              {'id': 'intern-A', 'status': 'approved', 'progress': 25},
              {'id': 'intern-B', 'status': 'approved', 'progress': 70},
            ];
            if (idFilter == 'eq.intern-A') return _jsonResponse(request, [all[0]]);
            if (idFilter == 'eq.intern-B') return _jsonResponse(request, [all[1]]);
            return _jsonResponse(request, all);
          }

          if (path.endsWith('/rest/v1/progress_updates')) {
            if (iidFilter == 'eq.intern-A') {
              return _jsonResponse(request, [
                {
                  'percent': 25,
                  'created_at': '2026-12-01T10:00:00.000Z',
                },
              ]);
            }
            if (iidFilter == 'eq.intern-B') {
              return _jsonResponse(request, [
                {
                  'percent': 40,
                  'created_at': '2026-12-01T10:00:00.000Z',
                },
                {
                  'percent': 70,
                  'created_at': '2026-12-04T10:00:00.000Z',
                },
              ]);
            }
          }

          if (path.endsWith('/rest/v1/profiles')) {
            return _jsonResponse(request, [
              {'full_name': 'Vidhi'},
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
          email: 'student2@example.com',
          password: 'password123',
        );

        final service = AnalyticsService(client: client);

        // Online: load only intern-A (caches intern-A only, not intern-B)
        final resA = await service.loadReport(internshipId: 'intern-A');
        expect(resA, isNotNull);
        expect(resA!.summary.totalApplications, 1);
        expect(resA.summary.latestProgress, 25);
        expect(resA.summary.progressHistory.length, 1);

        // Now force offline/network errors and verify:
        // - intern-A shows its own saved cache (25%)
        // - intern-B returns null instead of leaking intern-A's data or fake sample 85%
        simulateOffline = true;
        final cachedA = await service.loadReport(internshipId: 'intern-A');
        expect(cachedA, isNotNull);
        expect(cachedA!.fromCache, isTrue);
        expect(cachedA.summary.latestProgress, 25);

        final cachedB = await service.loadReport(internshipId: 'intern-B');
        expect(cachedB, isNull);
      },
    );
  });
}
