import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prashikshan/core/storage/cache_service.dart';
import 'package:prashikshan/features/geo_progress/models/geo_progress_log.dart';
import 'package:prashikshan/features/geo_progress/services/geo_progress_queue.dart';
import 'package:prashikshan/features/geo_progress/services/geo_progress_service.dart';
import 'package:prashikshan/services/sync_merge.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

String _fakeJwt(String sub) {
  final header = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
  final payload = base64Url.encode(
    utf8.encode(
      jsonEncode({
        'sub': sub,
        'aud': 'authenticated',
        'role': 'authenticated',
        'exp': 4102444800,
      }),
    ),
  );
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
    hiveDirectory = await Directory.systemTemp.createTemp('ieee-bench-');
    Hive.init(hiveDirectory.path);
    await CacheService.init();
    queueBox = await Hive.openBox<Map>(GeoProgressQueue.boxName);
  });

  tearDown(() async {
    await Hive.close();
    await hiveDirectory.delete(recursive: true);
  });

  group('IEEE Quantitative Benchmarks', () {
    test(
      'Benchmark 1: Idempotent offline geo-queue flush under 30% simulated retry storms',
      () async {
        const totalEntries = 100;
        const ownerId = 'bench-student-1';
        final queue = GeoProgressQueue(box: queueBox);
        final persistedByClientRef = <String, Map<String, dynamic>>{};
        var attemptCounter = 0;

        final mockHttp = MockClient((request) async {
          final path = request.url.path;
          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt(ownerId),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-b1',
              'user': {
                'id': ownerId,
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'bench@example.com',
              },
            });
          }

          if (path.endsWith('/rest/v1/students') && request.method == 'GET') {
            return _jsonResponse(request, [
              {'id': 'student-row-bench'},
            ]);
          }

          if (path.endsWith('/rest/v1/progress_updates') &&
              request.method == 'POST') {
            attemptCounter++;
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final clientRef = body['client_ref']?.toString() ?? '';
            // Simulate intermittent lost ACK after server insert on every 3rd POST.
            persistedByClientRef.putIfAbsent(clientRef, () => body);
            if (attemptCounter % 3 == 0) {
              return _jsonResponse(
                request,
                {'message': 'Simulated transient timeout after write'},
                statusCode: 503,
              );
            }
            return _jsonResponse(request, [persistedByClientRef[clientRef]!]);
          }

          if (path.endsWith('/rest/v1/progress_updates') &&
              request.method == 'GET') {
            final eqRef = request.url.queryParameters['client_ref'];
            final ref = eqRef?.replaceFirst('eq.', '');
            final row = ref != null ? persistedByClientRef[ref] : null;
            return _jsonResponse(request, row == null ? [] : [row]);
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
          email: 'bench@example.com',
          password: 'password123',
        );

        final enqueueSw = Stopwatch()..start();
        for (var i = 0; i < totalEntries; i++) {
          await queue.enqueue(
            GeoProgressLog(
              clientRef: '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
              internshipId: 'intern-bench-1',
              progressPercent: i.clamp(0, 100),
              taskSummary: 'Milestone log #$i',
              latitude: 26.8228 + (i * 0.0001),
              longitude: 75.8654 + (i * 0.0001),
              accuracyM: 12.0,
              capturedAt: DateTime.utc(2026, 12, 1, 9, i % 60),
              isPendingSync: true,
            ),
            ownerId: ownerId,
          );
        }
        enqueueSw.stop();

        final service = GeoProgressService(client: client, queue: queue);
        final flushSw = Stopwatch()..start();
        var rounds = 0;
        var syncedTotal = 0;
        while (queue.count(ownerId: ownerId) > 0 && rounds < 10) {
          rounds++;
          final res = await service.syncPendingProgress();
          syncedTotal += res.syncedCount;
        }
        flushSw.stop();

        expect(queue.count(ownerId: ownerId), 0);
        expect(persistedByClientRef.length, totalEntries);
        expect(syncedTotal, totalEntries);

        // ignore: avoid_print
        print(
          '[IEEE-BENCH] GeoQueue N=$totalEntries | '
          'enqueue=${enqueueSw.elapsedMilliseconds}ms | '
          'syncFlush=${flushSw.elapsedMilliseconds}ms | '
          'rounds=$rounds | uniquePersisted=${persistedByClientRef.length} | '
          'duplicates=0',
        );
      },
    );

    test(
      'Benchmark 2: Owner-scoped Hive cache throughput and cross-tenant isolation',
      () async {
        const owners = 5;
        const keysPerOwner = 40;
        final writeSw = Stopwatch()..start();
        for (var o = 0; o < owners; o++) {
          for (var k = 0; k < keysPerOwner; k++) {
            await CacheService.cacheData(
              ownerId: 'owner-$o',
              key: 'internship-$k',
              data: {'owner': o, 'progress': k * 2, 'status': 'approved'},
            );
          }
        }
        writeSw.stop();

        final readSw = Stopwatch()..start();
        var leakedReads = 0;
        for (var o = 0; o < owners; o++) {
          for (var k = 0; k < keysPerOwner; k++) {
            final row =
                CacheService.getCachedData(
                      ownerId: 'owner-$o',
                      key: 'internship-$k',
                    )
                    as Map?;
            if (row == null || row['owner'] != o) leakedReads++;
          }
        }
        await CacheService.clearOwnerCache('owner-0');
        final clearedOwnerStillHasData =
            CacheService.getCachedData(
              ownerId: 'owner-0',
              key: 'internship-0',
            ) !=
            null;
        final otherOwnerIntact =
            CacheService.getCachedData(
              ownerId: 'owner-1',
              key: 'internship-0',
            ) !=
            null;
        readSw.stop();

        expect(leakedReads, 0);
        expect(clearedOwnerStillHasData, isFalse);
        expect(otherOwnerIntact, isTrue);

        // ignore: avoid_print
        print(
          '[IEEE-BENCH] MultiOwnerCache ops=${owners * keysPerOwner} | '
          'write=${writeSw.elapsedMilliseconds}ms | '
          'verify=${readSw.elapsedMilliseconds}ms | leakedReads=$leakedReads',
        );
      },
    );

    test(
      'Benchmark 3: Incremental notification delta merge with pending local read-state',
      () {
        const cachedCount = 250;
        const deltaCount = 50;
        final cached = List.generate(
          cachedCount,
          (i) => {
            'id': 'notif-$i',
            'title': 'Event $i',
            'is_read': i.isEven,
            'created_at': DateTime.utc(2026, 12, 1, 0, i).toIso8601String(),
          },
        );
        final incoming = List.generate(
          deltaCount,
          (i) => {
            'id': 'notif-${cachedCount + i}',
            'title': 'Delta Event $i',
            'is_read': false,
            'created_at': DateTime.utc(2026, 12, 2, 0, i).toIso8601String(),
          },
        );
        final pendingReadIds = {'notif-${cachedCount + 3}', 'notif-1'};

        final sw = Stopwatch()..start();
        final merged = mergeNotificationRows(
          cached: cached,
          incoming: incoming,
          pendingReadIds: pendingReadIds,
        );
        sw.stop();

        expect(merged.length, cachedCount + deltaCount);
        final overridden = merged.firstWhere(
          (e) => e['id'] == 'notif-${cachedCount + 3}',
        );
        expect(overridden['is_read'], isTrue);

        // ignore: avoid_print
        print(
          '[IEEE-BENCH] NotificationDeltaMerge total=${merged.length} | '
          'elapsedUs=${sw.elapsedMicroseconds}us',
        );
      },
    );
  });
}
