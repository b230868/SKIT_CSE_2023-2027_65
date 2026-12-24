import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/theme.dart';
import '../../../../core/utils.dart';
import '../../../../core/widgets/empty_state_widget.dart';
import '../../data/repositories/faculty_scope_resolver.dart';

class MentorAllotmentScreen extends StatefulWidget {
  const MentorAllotmentScreen({super.key});

  @override
  State<MentorAllotmentScreen> createState() => _MentorAllotmentScreenState();
}

class _StudentAllotmentRow {
  final String userId;
  final String? studentRowId;
  final String fullName;
  final String email;
  final String? rollNumber;
  final String? department;
  final String? mentorId;
  final String? mentorName;
  final String? mentorDepartment;

  const _StudentAllotmentRow({
    required this.userId,
    required this.studentRowId,
    required this.fullName,
    required this.email,
    required this.rollNumber,
    required this.department,
    required this.mentorId,
    required this.mentorName,
    required this.mentorDepartment,
  });

  bool get isMismatched {
    if (mentorId == null) return false;
    final sNorm = FacultyScopeResolver.normalizeBranch(department);
    final mNorm = FacultyScopeResolver.normalizeBranch(mentorDepartment);
    if (sNorm.isEmpty || mNorm.isEmpty) return mNorm.isEmpty;
    return sNorm != mNorm;
  }
}

class _FacultyMentorOption {
  final String id;
  final String fullName;
  final String email;
  final String? department;
  final int assignedCount;

  const _FacultyMentorOption({
    required this.id,
    required this.fullName,
    required this.email,
    required this.department,
    required this.assignedCount,
  });
}

class _MentorAllotmentScreenState extends State<MentorAllotmentScreen> {
  final _searchCtrl = TextEditingController();
  bool _loading = true;
  bool _autoAllotting = false;
  String? _error;
  String _deptFilter = 'all';
  bool _unassignedOnly = false;

  List<_StudentAllotmentRow> _students = [];
  List<_FacultyMentorOption> _mentors = [];

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(() => setState(() {}));
    _loadData();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final client = Supabase.instance.client;
      final profileRows = await client
          .from('profiles')
          .select('id, full_name, email, role, branch, department, enrollment_no, is_active');
      final allProfiles = (profileRows as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();

      final studentRowsRaw = await client
          .from('students')
          .select('id, user_id, roll_number, department');
      final studentByUserId = <String, Map<String, dynamic>>{};
      final studentByRowId = <String, Map<String, dynamic>>{};
      for (final raw in studentRowsRaw as List) {
        final m = Map<String, dynamic>.from(raw as Map);
        final sid = m['id']?.toString();
        final uid = m['user_id']?.toString();
        if (sid != null) studentByRowId[sid] = m;
        if (uid != null) studentByUserId[uid] = m;
      }

      final facultyDetailByUserId = <String, String>{};
      try {
        final fdRows = await client
            .from('faculty_details')
            .select('user_id, department');
        for (final raw in fdRows as List) {
          final m = Map<String, dynamic>.from(raw as Map);
          final uid = m['user_id']?.toString();
          final dept = m['department']?.toString().trim();
          if (uid != null && dept != null && dept.isNotEmpty) {
            facultyDetailByUserId[uid] = dept;
          }
        }
      } catch (_) {}

      final assignmentByStudentKey = <String, String>{};
      final countByMentor = <String, int>{};
      try {
        final assignRows = await client
            .from('faculty_mentor_assignments')
            .select('student_id, mentor_id');
        for (final raw in assignRows as List) {
          final m = Map<String, dynamic>.from(raw as Map);
          final sid = m['student_id']?.toString();
          final mid = m['mentor_id']?.toString();
          if (sid != null && mid != null) {
            assignmentByStudentKey.putIfAbsent(sid, () => mid);
            final linkedUid = studentByRowId[sid]?['user_id']?.toString();
            if (linkedUid != null) {
              assignmentByStudentKey.putIfAbsent(linkedUid, () => mid);
            }
            countByMentor[mid] = (countByMentor[mid] ?? 0) + 1;
          }
        }
      } catch (_) {}

      final mentorById = <String, _FacultyMentorOption>{};
      final mentors = <_FacultyMentorOption>[];
      final students = <_StudentAllotmentRow>[];

      for (final p in allProfiles) {
        final id = p['id']?.toString() ?? '';
        final role = (p['role'] ?? 'student').toString().toLowerCase().trim();
        final active = p['is_active'] as bool? ?? true;
        if (!active) continue;

        if (role == 'faculty' || role == 'faculty_mentor') {
          final dept = facultyDetailByUserId[id] ??
              _firstNonEmpty(p['department'], p['branch']);
          final opt = _FacultyMentorOption(
            id: id,
            fullName: (p['full_name'] ?? 'Faculty Mentor').toString(),
            email: (p['email'] ?? '').toString(),
            department: dept,
            assignedCount: countByMentor[id] ?? 0,
          );
          mentors.add(opt);
          mentorById[id] = opt;
        }
      }

      for (final p in allProfiles) {
        final uid = p['id']?.toString() ?? '';
        final role = (p['role'] ?? 'student').toString().toLowerCase().trim();
        if (role != 'student') continue;

        final sRow = studentByUserId[uid];
        final sRowId = sRow?['id']?.toString();
        final dept = _firstNonEmpty(
          sRow?['department'],
          _firstNonEmpty(p['department'], p['branch']),
        );
        final mentorId =
            (sRowId != null ? assignmentByStudentKey[sRowId] : null) ??
                assignmentByStudentKey[uid];
        final mentor = mentorId != null ? mentorById[mentorId] : null;

        students.add(
          _StudentAllotmentRow(
            userId: uid,
            studentRowId: sRowId,
            fullName: (p['full_name'] ?? 'Student').toString(),
            email: (p['email'] ?? '').toString(),
            rollNumber: _firstNonEmpty(sRow?['roll_number'], p['enrollment_no']),
            department: dept,
            mentorId: mentorId,
            mentorName: mentor?.fullName,
            mentorDepartment: mentor?.department,
          ),
        );
      }

      students.sort(
        (a, b) => a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase()),
      );
      mentors.sort(
        (a, b) => a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase()),
      );

      if (!mounted) return;
      setState(() {
        _students = students;
        _mentors = mentors;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Unable to load mentor allotments: $e';
        _loading = false;
      });
    }
  }

  String? _firstNonEmpty(dynamic a, dynamic b) {
    final sa = a?.toString().trim();
    if (sa != null && sa.isNotEmpty) return sa;
    final sb = b?.toString().trim();
    if (sb != null && sb.isNotEmpty) return sb;
    return null;
  }

  Future<void> _autoAllotByDepartment() async {
    setState(() => _autoAllotting = true);
    try {
      final client = Supabase.instance.client;
      int allotted = 0;
      try {
        final res = await client.rpc('auto_allot_unassigned_students');
        if (res is int) allotted = res;
      } catch (_) {
        // Fallback: allot unassigned or mismatched students strictly inside same department
        final counts = <String, int>{
          for (final m in _mentors) m.id: m.assignedCount,
        };
        for (final s in _students) {
          if (s.mentorId != null && !s.isMismatched) continue;
          final sNorm = FacultyScopeResolver.normalizeBranch(s.department);
          if (sNorm.isEmpty) continue;
          final eligible = _mentors
              .where(
                (m) => FacultyScopeResolver.normalizeBranch(m.department) == sNorm,
              )
              .toList()
            ..sort(
              (a, b) => (counts[a.id] ?? 0).compareTo(counts[b.id] ?? 0),
            );
          if (eligible.isEmpty) continue;
          final picked = eligible.first;
          final studentKey = s.studentRowId ?? s.userId;
          await client.from('faculty_mentor_assignments').upsert({
            'student_id': studentKey,
            'mentor_id': picked.id,
          });
          counts[picked.id] = (counts[picked.id] ?? 0) + 1;
          allotted++;
        }
      }

      if (!mounted) return;
      showSnack(
        context,
        allotted > 0
            ? 'Allotted $allotted student(s) to matching-department faculty mentors.'
            : 'All eligible students already have matching-department mentors.',
      );
      await _loadData();
    } catch (e) {
      if (mounted) {
        showSnack(context, 'Auto-allotment failed: $e', error: true);
      }
    } finally {
      if (mounted) setState(() => _autoAllotting = false);
    }
  }

  Future<void> _showAssignDialog(_StudentAllotmentRow student) async {
    final sNorm = FacultyScopeResolver.normalizeBranch(student.department);
    final sameDeptMentors = _mentors.where((m) {
      final mNorm = FacultyScopeResolver.normalizeBranch(m.department);
      return sNorm.isNotEmpty && mNorm == sNorm;
    }).toList();

    String? selectedMentorId = sameDeptMentors.any((m) => m.id == student.mentorId)
        ? student.mentorId
        : (sameDeptMentors.isNotEmpty ? sameDeptMentors.first.id : null);

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Allot Faculty Mentor'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                student.fullName,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
              Text(
                'Department: ${student.department ?? 'Not set'}${student.rollNumber != null ? ' · ${student.rollNumber}' : ''}',
                style: const TextStyle(fontSize: 12, color: AppTheme.slateMuted),
              ),
              const SizedBox(height: 14),
              if (sNorm.isEmpty)
                const Text(
                  'This student has no department set yet. Ask the student or admin to set their branch first.',
                  style: TextStyle(color: Colors.redAccent, fontSize: 13),
                )
              else if (sameDeptMentors.isEmpty)
                Text(
                  'No active faculty mentors found in the ${student.department} department. Cross-department allotment is blocked.',
                  style: const TextStyle(color: Colors.orange, fontSize: 13),
                )
              else
                DropdownButtonFormField<String>(
                  initialValue: selectedMentorId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: '${student.department} Faculty Mentors',
                    border: const OutlineInputBorder(),
                  ),
                  items: sameDeptMentors
                      .map(
                        (m) => DropdownMenuItem(
                          value: m.id,
                          child: Text(
                            '${m.fullName} (${m.department} · ${m.assignedCount} mentees)',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (v) => setDialogState(() => selectedMentorId = v),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: selectedMentorId == null
                  ? null
                  : () => Navigator.pop(ctx, true),
              child: const Text('Allot Mentor'),
            ),
          ],
        ),
      ),
    );

    if (ok == true && selectedMentorId != null) {
      try {
        final client = Supabase.instance.client;
        try {
          await client.rpc(
            'allot_mentor_to_student',
            params: {
              'p_student_or_user_id': student.userId,
              'p_mentor_id': selectedMentorId,
            },
          );
        } catch (_) {
          final key = student.studentRowId ?? student.userId;
          await client
              .from('faculty_mentor_assignments')
              .delete()
              .eq('student_id', key);
          await client.from('faculty_mentor_assignments').insert({
            'student_id': key,
            'mentor_id': selectedMentorId,
          });
        }
        if (mounted) {
          showSnack(context, 'Mentor allotted to ${student.fullName}.');
        }
        await _loadData();
      } catch (e) {
        if (mounted) {
          showSnack(context, 'Could not allot mentor: $e', error: true);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = _searchCtrl.text.trim().toLowerCase();
    final departments = <String>{
      for (final s in _students)
        if (s.department != null && s.department!.trim().isNotEmpty)
          s.department!.trim(),
    }.toList()
      ..sort();

    final filtered = _students.where((s) {
      if (_deptFilter != 'all' &&
          FacultyScopeResolver.normalizeBranch(s.department) !=
              FacultyScopeResolver.normalizeBranch(_deptFilter)) {
        return false;
      }
      if (_unassignedOnly && s.mentorId != null && !s.isMismatched) {
        return false;
      }
      if (query.isNotEmpty) {
        final match = s.fullName.toLowerCase().contains(query) ||
            s.email.toLowerCase().contains(query) ||
            (s.rollNumber?.toLowerCase().contains(query) ?? false) ||
            (s.department?.toLowerCase().contains(query) ?? false) ||
            (s.mentorName?.toLowerCase().contains(query) ?? false);
        if (!match) return false;
      }
      return true;
    }).toList();

    final unassignedCount =
        _students.where((s) => s.mentorId == null || s.isMismatched).length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Department Mentor Allotment'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _loadData,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? EmptyStateWidget(
                  icon: Icons.error_outline,
                  title: 'Unable to load allotments',
                  message: _error!,
                  onRetry: _loadData,
                )
              : Column(
                  children: [
                    Container(
                      color: Colors.white,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _searchCtrl,
                                  decoration: const InputDecoration(
                                    hintText:
                                        'Search student, roll no, branch or mentor...',
                                    prefixIcon: Icon(Icons.search),
                                    isDense: true,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              FilledButton.icon(
                                onPressed:
                                    _autoAllotting ? null : _autoAllotByDepartment,
                                icon: _autoAllotting
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Icon(Icons.auto_fix_high, size: 18),
                                label: Text(
                                  unassignedCount > 0
                                      ? 'Auto-Allot ($unassignedCount)'
                                      : 'Auto-Allot',
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                FilterChip(
                                  selected: _unassignedOnly,
                                  label: Text('Needs Allotment ($unassignedCount)'),
                                  onSelected: (v) =>
                                      setState(() => _unassignedOnly = v),
                                ),
                                const SizedBox(width: 8),
                                ChoiceChip(
                                  selected: _deptFilter == 'all',
                                  label: const Text('All Departments'),
                                  onSelected: (_) =>
                                      setState(() => _deptFilter = 'all'),
                                ),
                                ...departments.map(
                                  (d) => Padding(
                                    padding: const EdgeInsets.only(left: 8),
                                    child: ChoiceChip(
                                      selected: _deptFilter == d,
                                      label: Text(d),
                                      onSelected: (_) =>
                                          setState(() => _deptFilter = d),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: filtered.isEmpty
                          ? const EmptyStateWidget(
                              icon: Icons.supervisor_account_outlined,
                              title: 'No matching students',
                              message:
                                  'Students are allotted strictly to faculty mentors from their own department.',
                            )
                          : RefreshIndicator(
                              onRefresh: _loadData,
                              child: ListView.builder(
                                padding: const EdgeInsets.all(16),
                                itemCount: filtered.length,
                                itemBuilder: (context, idx) {
                                  final s = filtered[idx];
                                  return Card(
                                    margin: const EdgeInsets.only(bottom: 10),
                                    child: ListTile(
                                      leading: CircleAvatar(
                                        backgroundColor: s.isMismatched
                                            ? Colors.red.shade50
                                            : (s.mentorId != null
                                                  ? Colors.green.shade50
                                                  : Colors.orange.shade50),
                                        child: Icon(
                                          s.isMismatched
                                              ? Icons.warning_amber_rounded
                                              : (s.mentorId != null
                                                    ? Icons.verified_user_outlined
                                                    : Icons.person_search_outlined),
                                          color: s.isMismatched
                                              ? Colors.red.shade700
                                              : (s.mentorId != null
                                                    ? Colors.green.shade700
                                                    : Colors.orange.shade700),
                                        ),
                                      ),
                                      title: Text(
                                        s.fullName,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      subtitle: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Dept: ${s.department ?? 'Not set'}${s.rollNumber != null ? ' · ${s.rollNumber}' : ''}',
                                            style: const TextStyle(fontSize: 12),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            s.mentorName != null
                                                ? 'Mentor: ${s.mentorName} (${s.mentorDepartment ?? 'No dept'})${s.isMismatched ? ' · Department mismatch!' : ''}'
                                                : 'Mentor: Not allotted yet',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              color: s.isMismatched
                                                  ? Colors.red.shade700
                                                  : (s.mentorId != null
                                                        ? AppTheme.ink
                                                        : Colors.orange.shade800),
                                            ),
                                          ),
                                        ],
                                      ),
                                      trailing: OutlinedButton(
                                        onPressed: () => _showAssignDialog(s),
                                        child: Text(
                                          s.mentorId == null ? 'Allot' : 'Change',
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                    ),
                  ],
                ),
    );
  }
}
