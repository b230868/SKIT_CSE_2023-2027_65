import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/auth/auth_service.dart';

import '../../../../core/widgets/status_chip.dart';

import '../../../../core/widgets/app_search_bar.dart';

import '../../../internship/models/internship.dart';
import '../../data/models/student_monitoring_item.dart';
import '../../data/repositories/student_monitoring_repository_factory.dart';
import '../../data/services/student_monitoring_service.dart';
import 'student_detail_screen.dart';

class StudentMonitoringScreen extends StatefulWidget {
  final bool initialPendingApprovalsOnly;
  final String? initialStatusFilter;

  const StudentMonitoringScreen({
    super.key,
    this.initialPendingApprovalsOnly = false,
    this.initialStatusFilter,
  });

  @override
  State<StudentMonitoringScreen> createState() =>
      _StudentMonitoringScreenState();
}

class _StudentMonitoringScreenState extends State<StudentMonitoringScreen> {
  late final StudentMonitoringService _service;

  List<StudentMonitoringItem> _students = [];
  bool _isLoading = true;
  String? _error;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  late bool _pendingApprovalsOnly;
  late String _statusFilter;
  String _selectedBranch = 'all';
  String _selectedCompany = 'all';
  final Map<String, String> _documentStatusOverrides = {};
  final Set<String> _verifyingDocIds = {};

  @override
  void initState() {
    super.initState();
    _pendingApprovalsOnly = widget.initialPendingApprovalsOnly;
    _statusFilter = widget.initialStatusFilter ?? 'all';
    _service = StudentMonitoringService(
      repository: StudentMonitoringRepositoryFactory.create(),
    );

    _loadStudents();
  }

  Future<void> _loadStudents() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final students = await _service.loadStudents();

      if (!mounted) return;

      setState(() {
        _students = students;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;

      final String message;
      if (e is UnauthenticatedException) {
        message = 'Please sign in to access student monitoring data.';
      } else if (e is UnauthorizedException ||
          (e is PostgrestException && e.code == '42501') ||
          e.toString().toLowerCase().contains('permission denied')) {
        message = 'Your account does not have permission to access student monitoring data.';
      } else {
        message = 'Unable to load student monitoring data';
      }

      setState(() {
        _error = message;
        _isLoading = false;
      });
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<String> get _availableBranches {
    final branches = <String>{};
    for (final s in _students) {
      final dept = s.department?.trim();
      if (dept != null && dept.isNotEmpty) {
        branches.add(dept);
      }
    }
    final list = branches.toList()..sort();
    return list;
  }

  List<String> get _availableCompanies {
    final companies = <String>{};
    for (final s in _students) {
      final company = s.companyName?.trim();
      if (company != null && company.isNotEmpty) {
        companies.add(company);
      }
    }
    final list = companies.toList()..sort();
    return list;
  }

  bool get _hasActiveFilters =>
      _searchQuery.isNotEmpty ||
      _pendingApprovalsOnly ||
      _statusFilter != 'all' ||
      _selectedBranch != 'all' ||
      _selectedCompany != 'all';

  void _resetFilters() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
      _pendingApprovalsOnly = false;
      _statusFilter = 'all';
      _selectedBranch = 'all';
      _selectedCompany = 'all';
    });
  }

  List<StudentMonitoringItem> get _filteredStudents {
    final query = _searchQuery.toLowerCase();
    return _students.where((student) {
      final matchesQuery =
          query.isEmpty ||
          student.studentName.toLowerCase().contains(query) ||
          (student.studentEmail?.toLowerCase().contains(query) ?? false) ||
          (student.rollNumber?.toLowerCase().contains(query) ?? false) ||
          (student.companyName?.toLowerCase().contains(query) ?? false) ||
          student.internshipTitle.toLowerCase().contains(query);

      if (!matchesQuery) return false;
      if (_pendingApprovalsOnly && !student.hasPendingApprovals) return false;

      if (_selectedBranch != 'all') {
        final dept = student.department?.trim().toLowerCase() ?? '';
        if (dept != _selectedBranch.toLowerCase()) return false;
      }

      if (_selectedCompany != 'all') {
        final company = student.companyName?.trim().toLowerCase() ?? '';
        if (company != _selectedCompany.toLowerCase()) return false;
      }

      if (_statusFilter != 'all') {
        final iStatus = (student.internshipStatus ?? student.applicationStatus)
            .toLowerCase();
        final aStatus = student.applicationStatus.toLowerCase();
        switch (_statusFilter) {
          case 'pending':
            if (iStatus != 'pending' &&
                aStatus != 'pending' &&
                !student.hasPendingApprovals) {
              return false;
            }
            break;
          case 'ongoing':
            if (iStatus != 'active' && iStatus != 'approved') return false;
            break;
          case 'completed':
            if (iStatus != 'completed') return false;
            break;
          case 'rejected':
            if (iStatus != 'rejected' && aStatus != 'rejected') return false;
            break;
        }
      }

      return true;
    }).toList();
  }

  Future<void> _verifyDocument({
    required String documentId,
    required String status,
    String? rejectionReason,
    String? remarks,
  }) async {
    if (_verifyingDocIds.contains(documentId)) return;

    setState(() {
      _verifyingDocIds.add(documentId);
    });

    try {
      await _service.verifyStudentDocument(
        documentId: documentId,
        status: status,
        rejectionReason: rejectionReason,
        remarks: remarks,
      );
      if (!mounted) return;
      final normalizedStatus = (status == 'approved' || status == 'verified')
          ? 'approved'
          : 'rejected';
      final now = DateTime.now();

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            normalizedStatus == 'approved'
                ? 'Document verified by Faculty successfully.'
                : 'Document rejected by Faculty.',
          ),
          backgroundColor: normalizedStatus == 'approved'
              ? Colors.green
              : Colors.red,
        ),
      );
      setState(() {
        _documentStatusOverrides[documentId] = normalizedStatus;
        _students = _students.map((student) {
          final hasTargetDoc = student.documents.any(
            (d) => d is InternshipDocument && d.id == documentId,
          );
          if (!hasTargetDoc) return student;
          final updatedDocs = student.documents.map((d) {
            if (d is InternshipDocument && d.id == documentId) {
              return d.copyWith(
                facultyStatus: normalizedStatus,
                facultyRemarks: remarks,
                facultyRejectionReason: normalizedStatus == 'rejected'
                    ? rejectionReason
                    : null,
                facultyVerifiedAt: now,
              );
            }
            return d;
          }).toList();

          return StudentMonitoringItem(
            studentId: student.studentId,
            studentName: student.studentName,
            internshipId: student.internshipId,
            internshipTitle: student.internshipTitle,
            applicationStatus: student.applicationStatus,
            studentEmail: student.studentEmail,
            rollNumber: student.rollNumber,
            department: student.department,
            batchYear: student.batchYear,
            companyName: student.companyName,
            internshipStatus: student.internshipStatus,
            itrStatus: student.itrStatus,
            hasCertificate: student.hasCertificate,
            certificateStatus: student.certificateStatus,
            progress: student.progress,
            hasPendingApprovals: student.hasPendingApprovals,
            companyEvaluationScore: student.companyEvaluationScore,
            companyEvaluationGrade: student.companyEvaluationGrade,
            attendanceRate: student.attendanceRate,
            companyRemarks: student.companyRemarks,
            companyEvaluatorName: student.companyEvaluatorName,
            documents: updatedDocs,
          );
        }).toList();
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to update document: $e'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _verifyingDocIds.remove(documentId);
        });
      }
    }
  }

  void _showApproveDialog(InternshipDocument doc) {
    final remarksController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Faculty Document Verification'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Approve document: ${doc.fileName}?'),
            const SizedBox(height: 12),
            TextField(
              controller: remarksController,
              decoration: const InputDecoration(
                labelText: 'Faculty Remarks (Optional)',
                border: OutlineInputBorder(),
              ),
              maxLines: 2,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _verifyDocument(
                documentId: doc.id,
                status: 'approved',
                remarks: remarksController.text.trim().isNotEmpty
                    ? remarksController.text.trim()
                    : null,
              );
            },
            child: const Text('Approve'),
          ),
        ],
      ),
    );
  }

  void _showRejectDialog(InternshipDocument doc) {
    final reasonController = TextEditingController();
    final formKey = GlobalKey<FormState>();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Faculty Reject Document'),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Reject document: ${doc.fileName}'),
              const SizedBox(height: 12),
              TextFormField(
                controller: reasonController,
                decoration: const InputDecoration(
                  labelText: 'Rejection Reason *',
                  border: OutlineInputBorder(),
                  hintText: 'Enter mandatory reason for rejection',
                ),
                maxLines: 3,
                validator: (val) {
                  if (val == null || val.trim().isEmpty) {
                    return 'Rejection reason is mandatory';
                  }
                  return null;
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.of(ctx).pop();
                _verifyDocument(
                  documentId: doc.id,
                  status: 'rejected',
                  rejectionReason: reasonController.text.trim(),
                );
              }
            },
            child: const Text('Reject'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Student Monitoring'),
        actions: [
          IconButton(
            onPressed: () => AuthService.showAuthDialog(
              context,
              onSessionChanged: _loadStudents,
            ),
            icon: Icon(
              AuthService.hasActiveSession
                  ? Icons.account_circle
                  : Icons.account_circle_outlined,
            ),
            tooltip: AuthService.hasActiveSession ? 'Account' : 'Sign In',
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(_error!),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _loadStudents,
              child: const Text('Retry'),
            ),
            if (_error!.contains('sign in')) ...[
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => AuthService.showAuthDialog(
                  context,
                  onSessionChanged: _loadStudents,
                ),
                child: const Text('Sign In'),
              ),
            ],
          ],
        ),
      );
    }

    if (_students.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.people_outline, size: 52, color: Colors.grey.shade400),
              const SizedBox(height: 12),
              const Text(
                'No students found in your authorized faculty scope.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: _loadStudents,
                icon: const Icon(Icons.refresh),
                label: const Text('Refresh'),
              ),
            ],
          ),
        ),
      );
    }

    final filteredStudents = _filteredStudents;
    final branches = _availableBranches;
    final companies = _availableCompanies;
    final selectedBranchValue =
        branches.any((b) => b.toLowerCase() == _selectedBranch.toLowerCase())
        ? branches.firstWhere(
            (b) => b.toLowerCase() == _selectedBranch.toLowerCase(),
          )
        : 'all';
    final selectedCompanyValue =
        companies.any((c) => c.toLowerCase() == _selectedCompany.toLowerCase())
        ? companies.firstWhere(
            (c) => c.toLowerCase() == _selectedCompany.toLowerCase(),
          )
        : 'all';

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: AppSearchBar(
            controller: _searchController,
            hintText: 'Search by student name, roll no, email, or company...',
            onChanged: (value) => setState(() => _searchQuery = value.trim()),
            onClear: () => setState(() => _searchQuery = ''),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilterChip(
                label: const Text('Pending Approvals'),
                selected: _pendingApprovalsOnly,
                onSelected: (selected) =>
                    setState(() => _pendingApprovalsOnly = selected),
              ),
              SizedBox(
                width: 155,
                child: DropdownButtonFormField<String>(
                  initialValue: _statusFilter,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Status',
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'all', child: Text('All Statuses')),
                    DropdownMenuItem(value: 'pending', child: Text('Pending')),
                    DropdownMenuItem(value: 'ongoing', child: Text('Ongoing')),
                    DropdownMenuItem(
                      value: 'completed',
                      child: Text('Completed'),
                    ),
                    DropdownMenuItem(
                      value: 'rejected',
                      child: Text('Rejected'),
                    ),
                  ],
                  onChanged: (val) {
                    if (val != null) setState(() => _statusFilter = val);
                  },
                ),
              ),
              if (branches.isNotEmpty)
                SizedBox(
                  width: 155,
                  child: DropdownButtonFormField<String>(
                    initialValue: selectedBranchValue,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Branch',
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem(
                        value: 'all',
                        child: Text('All Branches'),
                      ),
                      ...branches.map(
                        (b) => DropdownMenuItem(
                          value: b,
                          child: Text(b, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) setState(() => _selectedBranch = val);
                    },
                  ),
                ),
              if (companies.isNotEmpty)
                SizedBox(
                  width: 170,
                  child: DropdownButtonFormField<String>(
                    initialValue: selectedCompanyValue,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Company',
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem(
                        value: 'all',
                        child: Text('All Companies'),
                      ),
                      ...companies.map(
                        (c) => DropdownMenuItem(
                          value: c,
                          child: Text(c, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) setState(() => _selectedCompany = val);
                    },
                  ),
                ),
              if (_hasActiveFilters)
                TextButton.icon(
                  onPressed: _resetFilters,
                  icon: const Icon(Icons.filter_alt_off, size: 18),
                  label: const Text('Reset Filters'),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Showing ${filteredStudents.length} of ${_students.length} records',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: filteredStudents.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('No students match your filter criteria.'),
                      const SizedBox(height: 8),
                      TextButton.icon(
                        onPressed: _resetFilters,
                        icon: const Icon(Icons.restart_alt),
                        label: const Text('Reset All Filters'),
                      ),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _loadStudents,
                  child: ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: filteredStudents.length,
                    itemBuilder: (context, index) {
                      final student = filteredStudents[index];

                      return InkWell(
                        onTap: () => Navigator.of(context)
                            .push(
                              MaterialPageRoute(
                                builder: (_) => StudentDetailScreen(
                                  studentId: student.studentId,
                                  internshipId: student.internshipId,
                                  studentName: student.studentName,
                                ),
                              ),
                            )
                            .then((_) => _loadStudents()),
                        child: Card(
                          margin: const EdgeInsets.only(bottom: 12),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const CircleAvatar(
                                      child: Icon(Icons.person_outline),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            student.studentName,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 16,
                                            ),
                                          ),
                                          Text(
                                            student.internshipTitle,
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: Colors.grey.shade700,
                                            ),
                                          ),
                                          if (student.companyName != null)
                                            Text(
                                              student.companyName!,
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: Colors.grey.shade600,
                                              ),
                                            ),
                                          if (student.department != null ||
                                              student.rollNumber != null ||
                                              student.studentEmail != null)
                                            Text(
                                              [
                                                if (student.department !=
                                                        null &&
                                                    student
                                                        .department!
                                                        .isNotEmpty)
                                                  student.department!,
                                                if (student.rollNumber !=
                                                        null &&
                                                    student
                                                        .rollNumber!
                                                        .isNotEmpty)
                                                  student.rollNumber!,
                                                if (student.studentEmail !=
                                                        null &&
                                                    student
                                                        .studentEmail!
                                                        .isNotEmpty)
                                                  student.studentEmail!,
                                              ].join(' • '),
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: Colors.grey.shade600,
                                              ),
                                            ),
                                          const SizedBox(height: 2),
                                          Text(
                                            'Progress: ${student.progress}%',
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                        StatusChip(
                                          status:
                                              student.internshipStatus ??
                                              student.applicationStatus,
                                        ),
                                        if (student.internshipStatus != null &&
                                            student.internshipStatus!
                                                    .toLowerCase() !=
                                                student.applicationStatus
                                                    .toLowerCase()) ...[
                                          const SizedBox(height: 4),
                                          Text(
                                            'Review: ${student.applicationStatus.toUpperCase()}',
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.grey.shade700,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ],
                                ),
                                const Divider(height: 20),
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    Text(
                                      'ITR: ${(student.itrStatus ?? 'missing').toUpperCase()}',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    Text(
                                      student.hasCertificate
                                          ? 'Cert: Uploaded'
                                          : 'Cert: Missing',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ],
                                ),

                                // Company Evaluation & Attendance Visibility for Faculty
                                Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          const Text(
                                            'Company Evaluation',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.bold,
                                              color: Colors.indigo,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            student.companyEvaluationScore !=
                                                    null
                                                ? '${student.companyEvaluationScore!.toStringAsFixed(1)} / 100 (Grade: ${student.companyEvaluationGrade ?? "N/A"})'
                                                : 'Evaluation Pending',
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              color:
                                                  student.companyEvaluationScore !=
                                                      null
                                                  ? Colors.black87
                                                  : Colors.orange.shade800,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                        const Text(
                                          'Attendance Rate',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.teal,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          student.attendanceRate != null
                                              ? '${student.attendanceRate!.toStringAsFixed(0)}%'
                                              : 'No logs',
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),

                                if (student.companyRemarks != null &&
                                    student.companyRemarks!.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  Container(
                                    padding: const EdgeInsets.all(8),
                                    decoration: BoxDecoration(
                                      color: Colors.grey.shade100,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Icon(
                                          Icons.comment_outlined,
                                          size: 14,
                                          color: Colors.blueGrey,
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            'Company Remarks: ${student.companyRemarks!}',
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontStyle: FontStyle.italic,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],

                                if (student.companyEvaluatorName != null) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    'Evaluated by: ${student.companyEvaluatorName}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade600,
                                    ),
                                  ),
                                ],

                                // Student-Uploaded Documents Section
                                const SizedBox(height: 16),
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    const Text(
                                      'Student Documents (Offer Letters & Certificates)',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.black87,
                                      ),
                                    ),
                                    Text(
                                      '${student.documents.length} doc(s)',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.grey.shade600,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                if (student.documents.isEmpty)
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: Colors.grey.shade50,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: Colors.grey.shade200,
                                      ),
                                    ),
                                    child: Text(
                                      'No offer letters or certificates uploaded yet.',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.grey.shade600,
                                        fontStyle: FontStyle.italic,
                                      ),
                                    ),
                                  )
                                else
                                  ...student.documents.map(
                                    (doc) => _buildDocumentTile(
                                      doc,
                                      statusOverride:
                                          _documentStatusOverrides[doc.id],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildDocumentTile(InternshipDocument doc, {String? statusOverride}) {
    Color indColor = Colors.orange;
    if (doc.status == 'approved' || doc.status == 'verified') {
      indColor = Colors.green;
    }
    if (doc.status == 'rejected') indColor = Colors.red;

    final effectiveFacultyStatus = statusOverride ?? doc.facultyStatus;
    Color facColor = Colors.orange;
    if (effectiveFacultyStatus == 'approved' ||
        effectiveFacultyStatus == 'verified') {
      facColor = Colors.green;
    }
    if (effectiveFacultyStatus == 'rejected') facColor = Colors.red;

    final isCertificate =
        doc.docType == 'certificate' || doc.docType == 'completion_certificate';

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isCertificate ? Icons.workspace_premium : Icons.description,
                size: 20,
                color: Colors.indigo,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  doc.fileName,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                icon: const Icon(Icons.open_in_new, size: 18),
                tooltip: 'Open / Download Document',
                onPressed: () async {
                  String? url = doc.fileUrl;
                  if ((url == null || url.isEmpty) && doc.filePath.isNotEmpty) {
                    url = await _service.getFileUrl(
                      bucket: 'internship-docs',
                      path: doc.filePath,
                    );
                  }
                  if (url != null && url.isNotEmpty) {
                    final uri = Uri.tryParse(url);
                    if (uri != null) {
                      await launchUrl(
                        uri,
                        mode: LaunchMode.externalApplication,
                      );
                      return;
                    }
                  }
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Document URL is unavailable.'),
                      ),
                    );
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.grey.shade200,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  isCertificate
                      ? 'CERTIFICATE'
                      : doc.docType == 'offer_letter'
                      ? 'OFFER LETTER'
                      : 'DOCUMENT',
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'Uploaded: ${doc.createdAt.toLocal().toString().split(' ')[0]}',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Dual Verification Status Badges (Industry & Faculty)
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.grey.shade50,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'Industry Verification: ',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade800,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: indColor.withAlpha(26),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        doc.status.toUpperCase(),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: indColor,
                        ),
                      ),
                    ),
                    if (doc.verifiedByName != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        '(${doc.verifiedByName})',
                        style: TextStyle(
                          fontSize: 10,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ],
                ),
                if (doc.rejectionReason != null &&
                    doc.rejectionReason!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      'Industry Rejection Reason: ${doc.rejectionReason}',
                      style: const TextStyle(fontSize: 11, color: Colors.red),
                    ),
                  ),
                if (doc.remarks != null && doc.remarks!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      'Industry Remarks: ${doc.remarks}',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey.shade700,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                const Divider(height: 12),
                Row(
                  children: [
                    Text(
                      'Faculty Verification: ',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade800,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: facColor.withAlpha(26),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        effectiveFacultyStatus.toUpperCase(),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: facColor,
                        ),
                      ),
                    ),
                    if (doc.facultyVerifiedByName != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        '(${doc.facultyVerifiedByName})',
                        style: TextStyle(
                          fontSize: 10,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                    if (doc.facultyVerifiedAt != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        'on ${doc.facultyVerifiedAt!.toLocal().toString().split(' ')[0]}',
                        style: TextStyle(
                          fontSize: 10,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ],
                ),
                if (doc.facultyRejectionReason != null &&
                    doc.facultyRejectionReason!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      'Faculty Rejection Reason: ${doc.facultyRejectionReason}',
                      style: const TextStyle(fontSize: 11, color: Colors.red),
                    ),
                  ),
                if (doc.facultyRemarks != null &&
                    doc.facultyRemarks!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      'Faculty Remarks: ${doc.facultyRemarks}',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey.shade700,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          // Faculty Verification Action Buttons
          Builder(
            builder: (context) {
              final isBusy = _verifyingDocIds.contains(doc.id);
              final isAlreadyApproved =
                  effectiveFacultyStatus.toLowerCase() == 'approved' ||
                  effectiveFacultyStatus.toLowerCase() == 'verified';
              final isAlreadyRejected =
                  effectiveFacultyStatus.toLowerCase() == 'rejected';
              return Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red,
                      side: BorderSide(
                        color: (isBusy || isAlreadyRejected)
                            ? Colors.grey.shade400
                            : Colors.red,
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: (isBusy || isAlreadyRejected)
                        ? null
                        : () => _showRejectDialog(doc),
                    icon: isBusy
                        ? const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.close, size: 14),
                    label: Text(
                      isAlreadyRejected ? 'Rejected' : 'Reject',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.green,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: (isBusy || isAlreadyApproved)
                        ? null
                        : () => _showApproveDialog(doc),
                    icon: isBusy
                        ? const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check, size: 14),
                    label: Text(
                      isAlreadyApproved ? 'Verified' : 'Approve',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
