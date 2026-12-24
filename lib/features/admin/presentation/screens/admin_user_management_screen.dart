import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/config/role_config.dart';
import '../../../../core/theme.dart';
import '../../../../core/utils.dart';
import '../../../../core/widgets/app_search_bar.dart';
import '../../../../core/widgets/empty_state_widget.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../../auth/data/auth_service.dart';

class AdminUserManagementScreen extends StatefulWidget {
  const AdminUserManagementScreen({super.key});

  @override
  State<AdminUserManagementScreen> createState() =>
      _AdminUserManagementScreenState();
}

class _AdminUserManagementScreenState extends State<AdminUserManagementScreen> {
  final _searchController = TextEditingController();
  String _selectedRole = 'all';
  bool _isLoading = true;
  List<Map<String, dynamic>> _users = [];

  @override
  void initState() {
    super.initState();
    _fetchUsers();
    _searchController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _fetchUsers() async {
    setState(() => _isLoading = true);
    try {
      final client = Supabase.instance.client;
      final rows = await client
          .from('profiles')
          .select('*')
          .order('full_name', ascending: true);

      final list = List<Map<String, dynamic>>.from(rows as List);
      if (mounted) {
        setState(() {
          _users = list;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _users = [];
          _isLoading = false;
        });
      }
    }
  }

  List<Map<String, dynamic>> get _filteredUsers {
    final query = _searchController.text.trim().toLowerCase();
    return _users.where((u) {
      final role = (u['role'] ?? '').toString().toLowerCase();
      final name = (u['full_name'] ?? '').toString().toLowerCase();
      final email = (u['email'] ?? '').toString().toLowerCase();
      final branch = (u['branch'] ?? '').toString().toLowerCase();
      final enroll = (u['enrollment_no'] ?? '').toString().toLowerCase();

      final matchesQuery = query.isEmpty ||
          name.contains(query) ||
          email.contains(query) ||
          branch.contains(query) ||
          enroll.contains(query);

      final matchesRole = _selectedRole == 'all' ||
          role == _selectedRole ||
          (_selectedRole == 'faculty' && role.contains('faculty')) ||
          (_selectedRole == 'tp' && (role.contains('tp') || role.contains('tnp'))) ||
          (_selectedRole == 'industry' && role.contains('industry'));

      return matchesQuery && matchesRole;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredUsers;

    return Scaffold(
      backgroundColor: AppTheme.paper,
      appBar: AppBar(
        title: const Text('User Management'),
        actions: [
          IconButton(
            tooltip: 'Add / Invite User',
            icon: const Icon(Icons.person_add_alt_1_outlined),
            onPressed: _showAddUserDialog,
          ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _fetchUsers,
          ),
        ],
      ),
      body: Column(
        children: [
          // Search & Filters Header
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              children: [
                AppSearchBar(
                  controller: _searchController,
                  hintText: 'Search by name, email, branch or roll number...',
                  onChanged: (_) => setState(() {}),
                  onClear: () => setState(() {}),
                ),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _buildRoleFilterChip('all', 'All Users (${_users.length})'),
                      const SizedBox(width: 8),
                      _buildRoleFilterChip('student', 'Students'),
                      const SizedBox(width: 8),
                      _buildRoleFilterChip('faculty', 'Faculty Mentors'),
                      const SizedBox(width: 8),
                      _buildRoleFilterChip('industry', 'Industry Supervisors'),
                      const SizedBox(width: 8),
                      _buildRoleFilterChip('tp', 'T&P Cell'),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),

          // Users List
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : filtered.isEmpty
                    ? const EmptyStateWidget(
                        message: 'No matching users found.',
                        icon: Icons.people_outline,
                      )
                    : RefreshIndicator(
                        onRefresh: _fetchUsers,
                        child: ListView.separated(
                          padding: const EdgeInsets.all(16),
                          itemCount: filtered.length,
                          separatorBuilder: (context, index) =>
                              const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final user = filtered[index];
                            return _buildUserCard(user);
                          },
                        ),
                      ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddUserDialog,
        icon: const Icon(Icons.add),
        label: const Text('Add User'),
      ),
    );
  }

  Widget _buildRoleFilterChip(String key, String label) {
    final isSelected = _selectedRole == key;
    return FilterChip(
      selected: isSelected,
      label: Text(label),
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
        color: isSelected ? Colors.white : AppTheme.ink,
      ),
      selectedColor: AppTheme.ink,
      backgroundColor: Colors.white,
      checkmarkColor: Colors.white,
      side: BorderSide(
        color: isSelected ? AppTheme.ink : AppTheme.slateBorder,
      ),
      onSelected: (_) => setState(() => _selectedRole = key),
    );
  }

  Widget _buildUserCard(Map<String, dynamic> user) {
    final role = user['role'] ?? 'student';
    final name = user['full_name'] ?? 'User';
    final email = user['email'] ?? '';
    final branch = user['branch'] ?? user['department'] ?? 'General';
    final enrollment = user['enrollment_no'];
    final bool isActive = user['is_active'] ?? true;
    final badgeColor = RoleConfig.color(role);

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _showUserDetailsModal(user),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: badgeColor.withValues(alpha: 0.12),
                child: Text(
                  name.isNotEmpty ? name[0].toUpperCase() : 'U',
                  style: TextStyle(
                    color: badgeColor,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            name,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                              color: AppTheme.ink,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        RoleBadge(role: role),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      email,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.slateMuted,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      enrollment != null ? '$enrollment · $branch' : branch,
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: isActive ? Colors.green : Colors.grey,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: AppTheme.slateMuted,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showUserDetailsModal(Map<String, dynamic> user) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          bool isActive = user['is_active'] ?? true;
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'User Profile Details',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.ink,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                const Divider(),
                const SizedBox(height: 12),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    radius: 24,
                    backgroundColor: AppTheme.ink.withValues(alpha: 0.1),
                    child: Text(
                      (user['full_name'] ?? 'U')[0].toUpperCase(),
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: AppTheme.ink,
                      ),
                    ),
                  ),
                  title: Text(
                    user['full_name'] ?? 'Unnamed',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  subtitle: Text(user['email'] ?? 'No email'),
                ),
                const SizedBox(height: 12),
                _buildInfoRow('Role', user['role'] ?? 'student'),
                if (user['enrollment_no'] != null)
                  _buildInfoRow('Enrollment No', user['enrollment_no']),
                if (user['branch'] != null)
                  _buildInfoRow('Department / Branch', user['branch']),
                if (user['designation'] != null)
                  _buildInfoRow('Designation', user['designation']),
                if (user['phone'] != null)
                  _buildInfoRow('Phone', user['phone']),
                const SizedBox(height: 16),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Active Account Status',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    isActive
                        ? 'User can sign in and submit workflows'
                        : 'Access temporarily suspended',
                    style: const TextStyle(fontSize: 12),
                  ),
                  value: isActive,
                  onChanged: (val) async {
                    final previous = isActive;
                    setModalState(() {
                      user['is_active'] = val;
                      isActive = val;
                    });
                    setState(() {});
                    try {
                      await Supabase.instance.client
                          .from('profiles')
                          .update({'is_active': val})
                          .eq('id', user['id']);
                      if (context.mounted) {
                        showSnack(
                          context,
                          'User status updated to ${val ? "Active" : "Suspended"}',
                        );
                      }
                    } catch (e) {
                      setModalState(() {
                        user['is_active'] = previous;
                        isActive = previous;
                      });
                      setState(() {});
                      if (context.mounted) {
                        showSnack(
                          context,
                          'Failed to update user status: $e',
                          error: true,
                        );
                      }
                    }
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue:
                      RoleConfig.key(
                        RoleConfig.normalize(user['role']?.toString()),
                      ),
                  decoration: const InputDecoration(
                    labelText: 'Assigned Role',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(value: 'student', child: Text('Student')),
                    DropdownMenuItem(
                      value: 'faculty_mentor',
                      child: Text('Faculty Mentor'),
                    ),
                    DropdownMenuItem(
                      value: 'tp_officer',
                      child: Text('T&P Officer'),
                    ),
                    DropdownMenuItem(
                      value: 'industry_supervisor',
                      child: Text('Industry Supervisor'),
                    ),
                    DropdownMenuItem(value: 'admin', child: Text('Admin')),
                  ],
                  onChanged: (newRole) async {
                    if (newRole == null) return;
                    final prevRole = user['role'];
                    try {
                      final client = Supabase.instance.client;
                      try {
                        await client.rpc(
                          'admin_assign_user_role',
                          params: {
                            'target_user_id': user['id'],
                            'new_role': newRole,
                          },
                        );
                      } catch (_) {
                        await client
                            .from('profiles')
                            .update({'role': newRole})
                            .eq('id', user['id']);
                      }
                      setModalState(() => user['role'] = newRole);
                      setState(() {});
                      if (context.mounted) {
                        showSnack(context, 'Role updated to $newRole');
                      }
                    } catch (e) {
                      setModalState(() => user['role'] = prevRole);
                      if (context.mounted) {
                        showSnack(
                          context,
                          'Could not update role: $e',
                          error: true,
                        );
                      }
                    }
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: (() {
                    final currentDept =
                        (user['branch'] ?? user['department'] ?? '')
                            .toString()
                            .trim();
                    const standard = [
                      'CSE',
                      'IT',
                      'ECE',
                      'EE',
                      'ME',
                      'CE',
                      'AI & DS',
                      'Other',
                    ];
                    return standard.contains(currentDept) ? currentDept : null;
                  })(),
                  decoration: const InputDecoration(
                    labelText: 'Department / Branch',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: const ['CSE', 'IT', 'ECE', 'EE', 'ME', 'CE', 'AI & DS', 'Other']
                      .map(
                        (d) => DropdownMenuItem(value: d, child: Text(d)),
                      )
                      .toList(),
                  onChanged: (newDept) async {
                    if (newDept == null) return;
                    try {
                      final client = Supabase.instance.client;
                      await client
                          .from('profiles')
                          .update({'branch': newDept, 'department': newDept})
                          .eq('id', user['id']);
                      final normalizedRole = RoleConfig.normalize(
                        user['role']?.toString(),
                      );
                      if (normalizedRole == AppRole.facultyMentor) {
                        try {
                          await client.from('faculty_details').upsert({
                            'user_id': user['id'],
                            'department': newDept,
                          }, onConflict: 'user_id');
                        } catch (_) {}
                      }
                      setModalState(() {
                        user['branch'] = newDept;
                        user['department'] = newDept;
                      });
                      setState(() {});
                      if (context.mounted) {
                        showSnack(context, 'Department updated to $newDept');
                      }
                    } catch (e) {
                      if (context.mounted) {
                        showSnack(
                          context,
                          'Could not update department: $e',
                          error: true,
                        );
                      }
                    }
                  },
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () async {
                    final email = (user['email'] ?? '').toString().trim();
                    if (email.isEmpty) {
                      showSnack(
                        context,
                        'User has no email address on file.',
                        error: true,
                      );
                      return;
                    }
                    try {
                      await AuthService().sendPasswordResetEmail(email: email);
                      if (!ctx.mounted) return;
                      Navigator.pop(ctx);
                      if (mounted) {
                        showSnack(
                          context,
                          'Password reset link dispatched to $email',
                        );
                      }
                    } catch (e) {
                      if (context.mounted) {
                        showSnack(
                          context,
                          AuthService.parseAuthErrorMessage(e),
                          error: true,
                        );
                      }
                    }
                  },
                  icon: const Icon(Icons.lock_reset),
                  label: const Text('Send Password Reset Link'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildInfoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: const TextStyle(color: AppTheme.slateMuted, fontSize: 13),
          ),
          Text(
            value,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
        ],
      ),
    );
  }

  void _showAddUserDialog() {
    final emailCtrl = TextEditingController();
    final branchCtrl = TextEditingController();
    String role = 'faculty_mentor';

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) => AlertDialog(
          title: const Text('Assign Institutional Role'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Enter the registered email of a signed-up account to elevate its role and branch in Supabase:',
                  style: TextStyle(fontSize: 12, color: AppTheme.slateMuted),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Registered User Email *',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: role,
                  decoration: const InputDecoration(
                    labelText: 'Target Role',
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(value: 'student', child: Text('Student')),
                    DropdownMenuItem(
                      value: 'faculty_mentor',
                      child: Text('Faculty Mentor'),
                    ),
                    DropdownMenuItem(
                      value: 'tp_officer',
                      child: Text('T&P Officer'),
                    ),
                    DropdownMenuItem(
                      value: 'industry_supervisor',
                      child: Text('Industry Supervisor'),
                    ),
                    DropdownMenuItem(value: 'admin', child: Text('Admin')),
                  ],
                  onChanged: (v) =>
                      setDialogState(() => role = v ?? 'faculty_mentor'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: branchCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Branch / Department (optional)',
                    hintText: 'e.g. CSE / IT / ECE',
                    isDense: true,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final email = emailCtrl.text.trim().toLowerCase();
                final branch = branchCtrl.text.trim();
                if (email.isEmpty || !email.contains('@')) {
                  showSnack(
                    dialogCtx,
                    'Please enter a valid registered email.',
                    error: true,
                  );
                  return;
                }
                try {
                  final client = Supabase.instance.client;
                  final target = await client
                      .from('profiles')
                      .select('id, full_name, email')
                      .ilike('email', email)
                      .maybeSingle();
                  if (target == null || target['id'] == null) {
                    if (dialogCtx.mounted) {
                      showSnack(
                        dialogCtx,
                        'No registered user found with email $email.',
                        error: true,
                      );
                    }
                    return;
                  }
                  final targetId = target['id'].toString();
                  try {
                    await client.rpc(
                      'admin_assign_user_role',
                      params: {'target_user_id': targetId, 'new_role': role},
                    );
                  } catch (_) {
                    await client
                        .from('profiles')
                        .update({'role': role})
                        .eq('id', targetId);
                  }
                  if (branch.isNotEmpty) {
                    await client
                        .from('profiles')
                        .update({'branch': branch, 'department': branch})
                        .eq('id', targetId);
                    if (role == 'faculty_mentor' || role == 'faculty') {
                      try {
                        await client.from('faculty_details').upsert({
                          'user_id': targetId,
                          'department': branch,
                        }, onConflict: 'user_id');
                      } catch (_) {}
                    }
                  }
                  if (!ctx.mounted) return;
                  Navigator.pop(ctx);
                  await _fetchUsers();
                  if (mounted) {
                    showSnack(
                      context,
                      'Updated ${target['full_name'] ?? email} to $role',
                    );
                  }
                } catch (e) {
                  if (dialogCtx.mounted) {
                    showSnack(
                      dialogCtx,
                      'Could not assign role: $e',
                      error: true,
                    );
                  }
                }
              },
              child: const Text('Save Role'),
            ),
          ],
        ),
      ),
    );
  }
}
