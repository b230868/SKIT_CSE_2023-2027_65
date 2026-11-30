class DashboardStatistics {
  final int pendingApprovals;
  final int approvedInternships;
  final int rejectedApplications;
  final int studentsRequiringReview;
  final int ongoingInternships;
  final int completedInternships;
  final int totalInternships;

  const DashboardStatistics({
    required this.pendingApprovals,
    required this.approvedInternships,
    required this.rejectedApplications,
    required this.studentsRequiringReview,
    this.ongoingInternships = 0,
    this.completedInternships = 0,
    this.totalInternships = 0,
  });
}
