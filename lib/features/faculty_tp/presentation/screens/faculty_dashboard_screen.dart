import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/auth/auth_service.dart';
import '../../../approval/domain/entities/approval_review_stage.dart';
import '../../../approval/domain/entities/approval_status.dart';
import '../../../approval/presentation/screens/approval_list_screen.dart';
import '../../../approval/presentation/screens/faculty_approval_dashboard_screen.dart';
import '../../../approval/presentation/screens/tp_approval_dashboard_screen.dart';
import '../../../faculty_reports/presentation/screens/faculty_reports_screen.dart';
import '../../../../screens/student/notification_screen.dart';
import 'student_monitoring_screen.dart';
import 'tp_dashboard_screen.dart';
import '../../data/models/dashboard_stat_item.dart';
import '../../data/repositories/faculty_dashboard_repository_factory.dart';
import '../../data/services/faculty_dashboard_service.dart';
import '../../domain/entities/dashboard_statistics.dart';
import '../widgets/dashboard_stat_card.dart';
import '../widgets/dashboard_action_button.dart';

class FacultyDashboardScreen extends StatefulWidget {
  const FacultyDashboardScreen({super.key});

  @override
  State<FacultyDashboardScreen> createState() => _FacultyDashboardScreenState();
}

class _FacultyDashboardScreenState extends State<FacultyDashboardScreen> {
  late final FacultyDashboardService _service;

  DashboardStatistics? _statistics;
  UserProfile? _currentProfile;
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();

    _service = FacultyDashboardService(
      repository: FacultyDashboardRepositoryFactory.create(),
    );

    _loadDashboard();
  }

  Future<void> _loadDashboard() async {
    if (mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }

    try {
      final profileFuture = AuthService().getCurrentUserProfile();
      final profile = await profileFuture;
      final stage = profile?.role == AppRole.tpOfficer
          ? ApprovalReviewStage.tpAdmin
          : ApprovalReviewStage.faculty;

      final statistics = await _service.loadStatistics(stage: stage);

      if (!mounted) return;

      setState(() {
        _currentProfile = profile;
        _statistics = statistics;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;

      final String message;
      if (e is UnauthenticatedException) {
        message = 'Please sign in to access dashboard data.';
      } else if (e is UnauthorizedException ||
          (e is PostgrestException && e.code == '42501') ||
          e.toString().toLowerCase().contains('permission denied')) {
        message =
            'Your account does not have permission to access dashboard data.';
      } else {
        message = 'Unable to load dashboard. Please pull to refresh or retry.';
      }

      setState(() {
        _error = message;
        _isLoading = false;
      });
    }
  }

  Future<void> _openAndRefresh(Widget screen) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => screen),
    );
    if (mounted) {
      await _loadDashboard();
    }
  }

  @override
  Widget build(BuildContext context) {
    final canSwitchToTp =
        _currentProfile?.role == AppRole.tpOfficer ||
        _currentProfile?.role == AppRole.admin;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Faculty Dashboard'),
        actions: [
          IconButton(
            onPressed: () => AuthService.showAuthDialog(
              context,
              onSessionChanged: _loadDashboard,
            ),
            icon: Icon(
              AuthService.hasActiveSession
                  ? Icons.account_circle
                  : Icons.account_circle_outlined,
            ),
            tooltip: AuthService.hasActiveSession ? 'Account' : 'Sign In',
          ),
          IconButton(
            onPressed: () => _openAndRefresh(const FacultyReportsScreen()),
            icon: const Icon(Icons.bar_chart),
            tooltip: 'Reports & Analytics',
          ),
          if (canSwitchToTp)
            IconButton(
              onPressed: () => _openAndRefresh(const TpDashboardScreen()),
              icon: const Icon(Icons.swap_horiz),
              tooltip: 'Switch to T&P Dashboard',
            ),
          IconButton(
            onPressed: _loadDashboard,
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
          ),
          const NotificationBell(),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('Loading dashboard...'),
          ],
        ),
      );
    }

    final error = _error;

    if (error != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24.0),
              child: Text(
                error,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ElevatedButton(
                  onPressed: _loadDashboard,
                  child: const Text('Retry'),
                ),
                if (error.contains('sign in')) ...[
                  const SizedBox(width: 12),
                  FilledButton(
                    onPressed: () => AuthService.showAuthDialog(
                      context,
                      onSessionChanged: _loadDashboard,
                    ),
                    child: const Text('Sign In'),
                  ),
                ],
              ],
            ),
          ],
        ),
      );
    }

    final statistics = _statistics;

    if (statistics == null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Text('No dashboard data available'),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _loadDashboard,
              child: const Text('Refresh'),
            ),
          ],
        ),
      );
    }

    final effectiveStage = _currentProfile?.role == AppRole.tpOfficer
        ? ApprovalReviewStage.tpAdmin
        : ApprovalReviewStage.faculty;

    final statItems = [
      DashboardStatItem(
        title: 'Pending Approvals',
        value: statistics.pendingApprovals,
        icon: Icons.pending_actions,
        accentColor: Colors.orange.shade700,
        onTap: () => _openAndRefresh(
          ApprovalListScreen(
            title: 'Pending Approvals',
            stage: effectiveStage,
            initialStatus: ApprovalStatus.pending,
          ),
        ),
      ),
      DashboardStatItem(
        title: 'Ongoing Internships',
        value: statistics.ongoingInternships,
        icon: Icons.work_history_outlined,
        accentColor: Colors.blue.shade700,
        onTap: () => _openAndRefresh(
          const StudentMonitoringScreen(initialStatusFilter: 'ongoing'),
        ),
      ),
      DashboardStatItem(
        title: 'Completed Internships',
        value: statistics.completedInternships,
        icon: Icons.task_alt,
        accentColor: Colors.teal.shade700,
        onTap: () => _openAndRefresh(
          const StudentMonitoringScreen(initialStatusFilter: 'completed'),
        ),
      ),
      DashboardStatItem(
        title: 'Approved Internships',
        value: statistics.approvedInternships,
        icon: Icons.check_circle_outline,
        accentColor: Colors.green.shade700,
        onTap: () => _openAndRefresh(
          ApprovalListScreen(
            title: 'Approved Internships',
            stage: effectiveStage,
            initialStatus: ApprovalStatus.approved,
          ),
        ),
      ),
      DashboardStatItem(
        title: 'Rejected Applications',
        value: statistics.rejectedApplications,
        icon: Icons.cancel_outlined,
        accentColor: Colors.red.shade700,
        onTap: () => _openAndRefresh(
          ApprovalListScreen(
            title: 'Rejected Applications',
            stage: effectiveStage,
            initialStatus: ApprovalStatus.rejected,
          ),
        ),
      ),
      DashboardStatItem(
        title: 'Students Requiring Review',
        value: statistics.studentsRequiringReview,
        icon: Icons.person_search,
        accentColor: Colors.indigo.shade700,
        onTap: () => _openAndRefresh(
          const StudentMonitoringScreen(initialPendingApprovalsOnly: true),
        ),
      ),
    ];

    final scopeText = _currentProfile?.role == AppRole.tpOfficer ||
            _currentProfile?.role == AppRole.admin
        ? 'All departments • Full institution view'
        : (_currentProfile?.department != null &&
                  _currentProfile!.department!.trim().isNotEmpty
              ? 'Department: ${_currentProfile!.department} & Assigned Mentees'
              : 'Assigned Mentorship Scope');

    return LayoutBuilder(
      builder: (context, constraints) {
        final crossAxisCount = constraints.maxWidth >= 960
            ? 3
            : constraints.maxWidth >= 600
            ? 2
            : 1;

        return RefreshIndicator(
          onRefresh: _loadDashboard,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Overview',
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          scopeText,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (statistics.totalInternships > 0)
                    Chip(
                      avatar: const Icon(Icons.folder_shared_outlined, size: 16),
                      label: Text('${statistics.totalInternships} Records'),
                    ),
                ],
              ),

              if (statistics.totalInternships == 0) ...[
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Text(
                            'No student internship records are currently available in your scope.',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],

              const SizedBox(height: 16),

              GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.zero,
                crossAxisCount: crossAxisCount,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                childAspectRatio: crossAxisCount == 1 ? 2.4 : 1.75,
                children: statItems
                    .map(
                      (item) => DashboardStatCard(
                        title: item.title,
                        value: item.value,
                        icon: item.icon,
                        accentColor: item.accentColor,
                        onTap: item.onTap,
                      ),
                    )
                    .toList(),
              ),

              const SizedBox(height: 24),

              Text(
                'Quick Actions',
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),

              const SizedBox(height: 12),

              Row(
                children: [
                  Expanded(
                    child: DashboardActionButton(
                      label: 'View Approvals',
                      icon: Icons.assignment_outlined,
                      onPressed: () async {
                        final profile = await AuthService()
                            .getCurrentUserProfile();
                        if (!context.mounted) return;
                        if (profile?.role == AppRole.tpOfficer) {
                          await _openAndRefresh(
                            const TpApprovalDashboardScreen(),
                          );
                        } else {
                          await _openAndRefresh(
                            const FacultyApprovalDashboardScreen(),
                          );
                        }
                      },
                    ),
                  ),

                  const SizedBox(width: 12),

                  Expanded(
                    child: DashboardActionButton(
                      label: 'Student Monitoring',
                      icon: Icons.people_outline,
                      onPressed: () =>
                          _openAndRefresh(const StudentMonitoringScreen()),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 12),

              DashboardActionButton(
                label: 'Reports & Analytics',
                icon: Icons.bar_chart,
                onPressed: () =>
                    _openAndRefresh(const FacultyReportsScreen()),
              ),
            ],
          ),
        );
      },
    );
  }
}
