import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prashikshan/features/internship/data/internship_service.dart';
import 'package:prashikshan/features/internship/models/internship.dart';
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
  group('Student dashboard internship fetching & parsing', () {
    test('Internship.fromMap safely handles internship_title, nulls, and numeric progress', () {
      final item = Internship.fromMap({
        'id': 'intern-1',
        'student_id': 'student-row-1',
        'internship_title': 'Backend Engineering Intern',
        'company_name': null,
        'progress': 75.0,
        'status': null,
      });

      expect(item.id, 'intern-1');
      expect(item.title, 'Backend Engineering Intern');
      expect(item.companyName, 'Company');
      expect(item.progress, 75);
      expect(item.status, 'pending');
    });

    test(
      'fetchMine queries both auth.uid and students.id and reconciles approved status from approval_reviews',
      () async {
        Uri? internshipQuery;

        final mockHttp = MockClient((request) async {
          final path = request.url.path;

          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt('profile-user-1'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-1',
              'user': {
                'id': 'profile-user-1',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'student1@example.com',
              },
            });
          }

          if (path.endsWith('/rest/v1/students') && request.method == 'GET') {
            return _jsonResponse(request, [
              {'id': 'student-row-1'},
            ]);
          }

          if (path.endsWith('/rest/v1/internships') &&
              request.method == 'GET') {
            internshipQuery = request.url;
            return _jsonResponse(request, [
              {
                'id': 'intern-101',
                'student_id': 'student-row-1',
                'title': 'Flutter Developer Intern',
                'company_name': 'Acme Tech',
                'mode': 'remote',
                'start_date': '2026-06-01',
                'end_date': '2026-08-01',
                'status': 'pending',
                'progress': 40,
                'created_at': '2026-12-01T10:00:00.000Z',
              },
              {
                'id': 'intern-102',
                'student_id': 'profile-user-1',
                'title': 'Cloud Intern',
                'company_name': 'Beta Cloud',
                'mode': 'onsite',
                'start_date': '2026-06-15',
                'end_date': '2026-08-15',
                'status': 'pending',
                'progress': 0,
                'created_at': '2026-12-02T10:00:00.000Z',
              },
            ]);
          }

          if (path.endsWith('/rest/v1/approval_reviews') &&
              request.method == 'GET') {
            return _jsonResponse(request, [
              {
                'internship_id': 'intern-101',
                'status': 'approved',
                'review_stage': 'faculty',
                'created_at': '2026-12-04T12:00:00.000Z',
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
          email: 'student1@example.com',
          password: 'password123',
        );

        final service = InternshipService(client: client);
        final items = await service.fetchMine();

        expect(internshipQuery?.queryParameters['student_id'],
            contains('profile-user-1'));
        expect(internshipQuery?.queryParameters['student_id'],
            contains('student-row-1'));

        expect(items.length, 2);
        final approvedCount = items
            .where((i) => i.status.toLowerCase() == 'approved')
            .length;
        final pendingCount = items
            .where((i) => i.status.toLowerCase() == 'pending')
            .length;
        expect(approvedCount, 1);
        expect(pendingCount, 1);
      },
    );
  });
}
