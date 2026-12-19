import 'package:material_ui/material_ui.dart';

class DashboardStatItem {
  final String title;
  final int value;
  final IconData icon;
  final Color? accentColor;
  final VoidCallback? onTap;

  const DashboardStatItem({
    required this.title,
    required this.value,
    required this.icon,
    this.accentColor,
    this.onTap,
  });
}
