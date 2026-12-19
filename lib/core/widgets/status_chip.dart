import 'package:material_ui/material_ui.dart';

import '../config/role_config.dart';
import '../theme.dart';

class StatusChip extends StatelessWidget {
  final String status;
  final bool compact;

  const StatusChip({
    super.key,
    required this.status,
    this.compact = false,
  });

  ({Color text, Color bg, Color border}) get _statusColors {
    final s = status.trim().toLowerCase().replaceAll('-', '_');
    switch (s) {
      // Success
      case 'approved':
      case 'verified':
      case 'active':
      case 'synced':
      case 'completed':
      case 'success':
        return (
          text: AppTheme.statusSuccess,
          bg: AppTheme.statusSuccessBg,
          border: const Color(0xFF86EFAC),
        );

      // Warning
      case 'pending':
      case 'under_review':
      case 'in_review':
      case 'under_evaluation':
      case 'warning':
        return (
          text: AppTheme.statusWarning,
          bg: AppTheme.statusWarningBg,
          border: const Color(0xFFFDE68A),
        );

      // Information
      case 'submitted':
      case 'dispatched':
      case 'processing':
      case 'in_progress':
      case 'issued':
        return (
          text: AppTheme.statusInfo,
          bg: AppTheme.statusInfoBg,
          border: const Color(0xFFBFDBFE),
        );

      // Error
      case 'rejected':
      case 'changes_requested':
      case 'failed':
      case 'error':
        return (
          text: AppTheme.statusError,
          bg: AppTheme.statusErrorBg,
          border: const Color(0xFFFECACA),
        );

      // Neutral / Inactive
      case 'draft':
      case 'inactive':
      case 'unassigned':
      default:
        return (
          text: AppTheme.statusNeutral,
          bg: AppTheme.statusNeutralBg,
          border: const Color(0xFFCBD5E1),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = status.trim();
    final label = s.isEmpty
        ? 'Unknown'
        : s.replaceAll('_', ' ').replaceAll('-', ' ').split(' ').map((w) {
            return w.isEmpty
                ? ''
                : w[0].toUpperCase() + w.substring(1).toLowerCase();
          }).join(' ');

    final colors = _statusColors;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 2 : 4,
      ),
      decoration: BoxDecoration(
        color: colors.bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border, width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: colors.text,
          fontSize: compact ? 10 : 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.1,
        ),
      ),
    );
  }
}

class RoleBadge extends StatelessWidget {
  final String role;
  const RoleBadge({super.key, required this.role});

  @override
  Widget build(BuildContext context) {
    final color = RoleConfig.color(role);
    final label = RoleConfig.label(role);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
