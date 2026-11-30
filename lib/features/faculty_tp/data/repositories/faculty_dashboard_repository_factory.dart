import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/network/api_client.dart';
import '../../../approval/domain/entities/approval_review_stage.dart';
import '../../domain/entities/dashboard_statistics.dart';
import 'faculty_dashboard_repository.dart';
import 'mock_faculty_dashboard_repository.dart';
import 'supabase_faculty_dashboard_repository.dart';

class _BackendFacultyDashboardRepository implements FacultyDashboardRepository {
  final ApiClient _apiClient;

  _BackendFacultyDashboardRepository({ApiClient? apiClient})
    : _apiClient = apiClient ?? ApiClient();

  @override
  Future<DashboardStatistics> getDashboardStatistics({
    ApprovalReviewStage? stage,
  }) async {
    final query = <String, String>{};
    if (stage != null) {
      query['stage'] = stage == ApprovalReviewStage.tpAdmin
          ? 'tp_admin'
          : 'faculty';
    }

    final response = await _apiClient.get(
      '/monitoring/dashboard',
      queryParameters: query.isEmpty ? null : query,
    );
    final data = (response is Map && response['data'] is Map)
        ? Map<String, dynamic>.from(response['data'] as Map)
        : (response is Map
              ? Map<String, dynamic>.from(response)
              : <String, dynamic>{});

    int readInt(List<String> keys) {
      for (final key in keys) {
        final v = data[key];
        if (v is int) return v;
        if (v is num) return v.toInt();
        if (v is String) {
          final parsed = int.tryParse(v);
          if (parsed != null) return parsed;
        }
      }
      return 0;
    }

    return DashboardStatistics(
      pendingApprovals: readInt(['pendingApprovals']),
      approvedInternships: readInt(['approvedInternships']),
      rejectedApplications: readInt(['rejectedApplications']),
      studentsRequiringReview: readInt(['studentsRequiringReview']),
      ongoingInternships: readInt(['ongoingInternships', 'activeInternships']),
      completedInternships: readInt(['completedInternships']),
      totalInternships: readInt(['totalInternships']),
    );
  }
}

class FacultyDashboardRepositoryFactory {
  static FacultyDashboardRepository? _override;
  static bool useBackendApi = false;

  static void setRepository(FacultyDashboardRepository repository) {
    _override = repository;
  }

  static void reset() {
    _override = null;
    useBackendApi = false;
  }

  static FacultyDashboardRepository create() {
    if (_override != null) return _override!;

    final envUseBackend =
        dotenv.isInitialized && dotenv.env['USE_BACKEND_API'] == 'true';

    if (useBackendApi || envUseBackend) {
      return _BackendFacultyDashboardRepository();
    }

    try {
      Supabase.instance.client;
      return SupabaseFacultyDashboardRepository();
    } catch (_) {
      return MockFacultyDashboardRepository();
    }
  }
}
