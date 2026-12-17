import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prashikshan/features/faculty_reports/data/repositories/faculty_report_repository.dart';
import 'package:prashikshan/features/faculty_reports/data/repositories/supabase_faculty_report_repository.dart';
import 'package:prashikshan/features/faculty_reports/data/services/faculty_report_service.dart';
import 'package:prashikshan/features/faculty_reports/domain/entities/faculty_report_data.dart';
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

class FakeFacultyReportRepository implements FacultyReportRepository {
  final FacultyReportData data;

  FakeFacultyReportRepository({required this.data});

  @override
  Future<FacultyReportData> getReportData() async {
    return data;
  }
}

void main() {
  group('Faculty Reports & Analytics Unit Tests', () {
    test('approvalRate returns 0.0 when totalInternships is 0', () {
      const report = FacultyReportData(
        totalInternships: 0,
        pendingApprovals: 0,
        underReviewApprovals: 0,
        approvedInternships: 0,
        rejectedApplications: 0,
        facultyStageCount: 0,
        tpStageCount: 0,
      );

      expect(report.approvalRate, equals(0.0));
    });

    test('approvalRate calculates percentage correctly', () {
      const report = FacultyReportData(
        totalInternships: 50,
        pendingApprovals: 10,
        underReviewApprovals: 5,
        approvedInternships: 35,
        rejectedApplications: 5,
        facultyStageCount: 20,
        tpStageCount: 30,
        departmentSummary: {'Computer Science': 30, 'Mechanical': 20},
      );

      expect(report.approvalRate, equals(70.0));
      expect(report.totalInternships, equals(50));
      expect(report.approvedInternships, equals(35));
      expect(report.departmentSummary['Computer Science'], equals(30));
    });

    test('FacultyReportService loads report data accurately', () async {
      const expectedData = FacultyReportData(
        totalInternships: 100,
        pendingApprovals: 20,
        underReviewApprovals: 10,
        approvedInternships: 65,
        rejectedApplications: 5,
        facultyStageCount: 40,
        tpStageCount: 60,
      );

      final fakeRepo = FakeFacultyReportRepository(data: expectedData);
      final service = FacultyReportService(repository: fakeRepo);

      final result = await service.loadReportData();
      expect(result.totalInternships, equals(100));
      expect(result.approvedInternships, equals(65));
      expect(result.approvalRate, equals(65.0));
    });

    test(
      'SupabaseFacultyReportRepository counts approved and rejected internships when approval_reviews is empty',
      () async {
        final mockHttp = MockClient((request) async {
          final path = request.url.path;

          if (path.endsWith('/auth/v1/token')) {
            return _jsonResponse(request, {
              'access_token': _fakeJwt('faculty-rep-1'),
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-fr1',
              'user': {
                'id': 'faculty-rep-1',
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'facultyrep@example.com',
              },
            });
          }

          if (path.endsWith('/rest/v1/profiles') &&
              request.url.queryParameters['id'] == 'eq.faculty-rep-1') {
            return _jsonResponse(request, [
              {
                'id': 'faculty-rep-1',
                'full_name': 'Prof. Mehta',
                'role': 'faculty_mentor',
                'branch': 'CSE',
              },
            ]);
          }

          if (path.endsWith('/rest/v1/faculty_details')) {
            return _jsonResponse(request, [
              {'department': 'CSE'},
            ]);
          }

          if (path.endsWith('/rest/v1/internships')) {
            return _jsonResponse(request, [
              {
                'id': 'i1',
                'status': 'approved',
                'student_id': 's1',
                'approval_reviews': [],
              },
              {
                'id': 'i2',
                'status': 'completed',
                'student_id': 's2',
                'approval_reviews': [],
              },
              {
                'id': 'i3',
                'status': 'rejected',
                'student_id': 's3',
                'approval_reviews': [],
              },
              {
                'id': 'i4',
                'status': 'pending',
                'student_id': 's4',
                'approval_reviews': [],
              },
            ]);
          }

          if (path.endsWith('/rest/v1/students')) {
            return _jsonResponse(request, [
              {'id': 's1', 'user_id': 'u1', 'department': 'CSE'},
              {'id': 's2', 'user_id': 'u2', 'department': 'CSE'},
              {'id': 's3', 'user_id': 'u3', 'department': 'CSE'},
              {'id': 's4', 'user_id': 'u4', 'department': 'CSE'},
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
          email: 'facultyrep@example.com',
          password: 'password123',
        );

        final repo = SupabaseFacultyReportRepository(client: client);
        final report = await repo.getReportData();

        expect(report.totalInternships, 4);
        expect(report.approvedInternships, 2);
        expect(report.rejectedApplications, 1);
        expect(report.pendingApprovals, 1);
        expect(report.departmentSummary['CSE'], 4);
      },
    );
  });
}

