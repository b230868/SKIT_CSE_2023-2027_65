import 'package:material_ui/material_ui.dart';

import '../../core/auth/auth_service.dart';
import '../../core/widgets/sync_status_banner.dart';
import '../../features/faculty_tp/presentation/screens/student_detail_screen.dart';
import '../../features/internship/presentation/internship_detail_screen.dart';
import '../../features/placement/presentation/screens/placement_notice_detail_screen.dart';
import '../../features/placement/presentation/screens/student_placements_hub_screen.dart';
import '../../features/placement/presentation/screens/tp_queries_faqs_screen.dart';
import '../../features/student/presentation/student_application_detail_screen.dart';
import '../../models/notification_models.dart';
import '../../services/notification_service.dart';
import 'alerts_screen.dart';

IconData _iconFor(String type) => switch (type.toLowerCase()) {
      'application' => Icons.assignment_turned_in_outlined,
      'document' => Icons.description_outlined,
      'itr_approved' => Icons.check_circle_outline,
      'itr_rejected' => Icons.cancel_outlined,
      'itr_changes_requested' => Icons.edit_note_outlined,
      'progress' => Icons.timeline,
      'alert' => Icons.warning_amber_rounded,
      'placement' => Icons.campaign_outlined,
      'query' => Icons.question_answer_outlined,
      'noc' => Icons.verified_outlined,
      _ => Icons.notifications_outlined,
    };

/// Integrated workflow: tapping a notification marks it read and opens the
/// related application, placement notice, query, or NOC request. Swipe left to delete.
class NotificationScreen extends StatefulWidget {
  final NotificationDataSource? service;

  const NotificationScreen({super.key, this.service});

  @override
  State<NotificationScreen> createState() => _NotificationScreenState();
}

class _NotificationScreenState extends State<NotificationScreen> {
  late final NotificationDataSource _svc;
  late Stream<List<AppNotification>> _stream;
  final Set<String> _hidden = {}; // dismissed locally until the stream catches up
  final Set<String> _readLocally = {};
  String _filter = 'all'; // 'all' | 'unread' | 'alert'

  @override
  void initState() {
    super.initState();
    _svc = widget.service ?? NotificationService();
    _stream = _svc.watch();
  }

  bool _isRead(AppNotification n) => n.isRead || _readLocally.contains(n.id);

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _refresh() async {
    setState(() {
      _stream = _svc.watch();
    });
    await _svc.list().catchError((_) => <AppNotification>[]);
  }

  Future<void> _markAllRead() async {
    try {
      await _svc.markAllRead();
      if (mounted) {
        setState(() {});
      }
    } catch (_) {
      _toast('Could not mark notifications as read. Try again.');
    }
  }

  Future<void> _open(AppNotification n) async {
    if (!_isRead(n)) {
      setState(() => _readLocally.add(n.id));
      await _svc.markRead(n.id).catchError((_) {});
    }
    if (!mounted) return;

    final noticeId = n.noticeId;
    if (noticeId != null && noticeId.isNotEmpty) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PlacementNoticeDetailScreen(noticeId: noticeId),
        ),
      );
      return;
    }

    if (n.type == 'query' || n.queryId != null) {
      UserProfile? profile;
      try {
        profile = await AuthService().getCurrentUserProfile();
      } catch (_) {}
      if (!mounted) return;
      final isStaff =
          profile?.role == AppRole.facultyMentor ||
          profile?.role == AppRole.tpOfficer ||
          profile?.role == AppRole.admin;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => isStaff
              ? const TpQueriesFaqsScreen(initialTabIndex: 0)
              : const StudentPlacementsHubScreen(initialTabIndex: 1),
        ),
      );
      return;
    }

    if (n.type == 'noc' || n.nocRequestId != null) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => const StudentPlacementsHubScreen(initialTabIndex: 2),
        ),
      );
      return;
    }

    final appId = n.applicationId;
    if (appId == null) return;
    try {
      final app = await _svc.applicationFor(appId);
      if (!mounted) return;
      if (app == null) return _toast('That application is no longer available.');

      UserProfile? profile;
      try {
        profile = await AuthService().getCurrentUserProfile();
      } catch (_) {}
      if (!mounted) return;

      final isStaff =
          profile?.role == AppRole.facultyMentor ||
          profile?.role == AppRole.tpOfficer ||
          profile?.role == AppRole.admin;

      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => isStaff
              ? StudentDetailScreen(
                  studentId: app.internship.studentId,
                  internshipId: app.internship.id,
                )
              : StudentApplicationDetailScreen(application: app),
        ),
      );
    } catch (_) {
      _toast('Could not open the application. Try again.');
    }
  }

  Future<void> _delete(AppNotification n) async {
    setState(() => _hidden.add(n.id));
    try {
      await _svc.delete(n.id);
    } catch (_) {
      if (mounted) setState(() => _hidden.remove(n.id));
      _toast('Could not delete the notification.');
    }
  }

  Widget _buildFilterChip({
    required String label,
    required String value,
    required int? count,
    required ColorScheme scheme,
    bool highlight = false,
  }) {
    final selected = _filter == value;
    final badgeBg = highlight
        ? (selected
            ? scheme.onSecondaryContainer.withValues(alpha: 0.16)
            : scheme.primaryContainer)
        : (selected
            ? scheme.onSecondaryContainer.withValues(alpha: 0.12)
            : scheme.surfaceContainerHighest);
    final badgeFg = highlight && !selected
        ? scheme.onPrimaryContainer
        : (selected ? scheme.onSecondaryContainer : scheme.onSurfaceVariant);

    return FilterChip(
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label),
          if (count != null) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: badgeBg,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '$count',
                key: ValueKey('notification_filter_count_$value'),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: badgeFg,
                ),
              ),
            ),
          ],
        ],
      ),
      selected: selected,
      onSelected: (_) => setState(() => _filter = value),
    );
  }

  Widget _buildFilterRow(
    List<AppNotification> all,
    bool showCounts,
    ColorScheme scheme,
  ) {
    final unreadCount = all.where((n) => !_isRead(n)).length;
    final alerts = all.where((n) => n.type.toLowerCase() == 'alert').toList();
    final unreadAlertCount = alerts.where((n) => !_isRead(n)).length;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Row(
        children: [
          _buildFilterChip(
            label: 'All',
            value: 'all',
            count: showCounts ? all.length : null,
            scheme: scheme,
          ),
          const SizedBox(width: 8),
          _buildFilterChip(
            label: 'Unread',
            value: 'unread',
            count: showCounts ? unreadCount : null,
            scheme: scheme,
            highlight: unreadCount > 0,
          ),
          const SizedBox(width: 8),
          _buildFilterChip(
            label: 'Alerts',
            value: 'alert',
            count: showCounts ? alerts.length : null,
            scheme: scheme,
            highlight: unreadAlertCount > 0,
          ),
        ],
      ),
    );
  }

  Widget _buildNotificationBody(
    AsyncSnapshot<List<AppNotification>> s,
    List<AppNotification> all,
    ColorScheme scheme,
  ) {
    if (s.connectionState == ConnectionState.waiting && !s.hasData) {
      return const Center(child: CircularProgressIndicator());
    }
    if (s.hasError) {
      return const Center(child: Text('Could not load notifications.'));
    }

    final list = all.where((n) {
      if (_filter == 'unread') return !_isRead(n);
      if (_filter == 'alert') return n.type.toLowerCase() == 'alert';
      return true;
    }).toList();

    if (list.isEmpty) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            const SizedBox(height: 120),
            Center(
              child: Text(
                _filter == 'all'
                    ? 'No notifications yet.'
                    : 'No matching notifications.',
              ),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: list.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, i) {
          final n = list[i];
          final read = _isRead(n);
          final hasLink = n.applicationId != null ||
              n.noticeId != null ||
              n.queryId != null ||
              n.nocRequestId != null;
          return Dismissible(
            key: ValueKey(n.id),
            direction: DismissDirection.endToStart,
            background: Container(
              color: scheme.errorContainer,
              alignment: Alignment.centerRight,
              padding: const EdgeInsets.only(right: 20),
              child: Icon(Icons.delete_outline, color: scheme.onErrorContainer),
            ),
            onDismissed: (_) => _delete(n),
            child: ListTile(
              leading: CircleAvatar(
                backgroundColor: read
                    ? scheme.surfaceContainerHighest
                    : scheme.primaryContainer,
                child: Icon(_iconFor(n.type)),
              ),
              title: Text(
                n.title,
                style: TextStyle(
                  fontWeight: read ? FontWeight.normal : FontWeight.bold,
                ),
              ),
              subtitle: Text(n.body),
              trailing: hasLink
                  ? const Icon(Icons.chevron_right)
                  : (read
                        ? null
                        : const Icon(Icons.circle, size: 10, color: Colors.blue)),
              onTap: () => _open(n),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Notifications'),
        actions: [
          IconButton(
            tooltip: 'Progress & milestone alerts',
            icon: const Icon(Icons.warning_amber_rounded),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => AlertsScreen(
                    onOpenInternship: (id) {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => InternshipDetailScreen(internshipId: id),
                        ),
                      );
                    },
                  ),
                ),
              );
            },
          ),
          TextButton(
            onPressed: _markAllRead,
            child: const Text('Mark all read'),
          ),
        ],
      ),
      body: Column(
        children: [
          const SyncStatusBanner(),
          Expanded(
            child: StreamBuilder<List<AppNotification>>(
              stream: _stream,
              builder: (context, s) {
                final all = (s.data ?? const <AppNotification>[])
                    .where((n) => !_hidden.contains(n.id))
                    .toList();

                return Column(
                  children: [
                    _buildFilterRow(all, s.hasData, scheme),
                    Expanded(child: _buildNotificationBody(s, all, scheme)),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Bell icon with a live unread badge. Place it in an AppBar's actions.
/// Fixed: the live stream is now created once per bell. Before, it was created
/// again on every rebuild, which opened extra realtime connections and made
/// the badge flicker.
class NotificationBell extends StatefulWidget {
  /// Optional stream, used by tests; the app leaves it null.
  final Stream<List<AppNotification>>? stream;

  const NotificationBell({super.key, this.stream});

  @override
  State<NotificationBell> createState() => _NotificationBellState();
}

class _NotificationBellState extends State<NotificationBell> {
  late final Stream<List<AppNotification>> _stream =
      widget.stream ?? NotificationService().watch();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<AppNotification>>(
      stream: _stream,
      builder: (context, s) {
        final unread = (s.data ?? const <AppNotification>[]).where((n) => !n.isRead).length;
        return IconButton(
          tooltip: 'Notifications',
          icon: Badge(
            label: Text('$unread'),
            isLabelVisible: unread > 0,
            child: const Icon(Icons.notifications_outlined),
          ),
          onPressed: () => Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => const NotificationScreen())),
        );
      },
    );
  }
}
