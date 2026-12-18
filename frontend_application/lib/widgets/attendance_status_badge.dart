import 'package:flutter/material.dart';

/// Canonical color, icon, and label definitions for the 5 Dual-Confirmation
/// attendance statuses across Provider, Resident, and Calendar screens.
class AttendanceVisualStyle {
  final Color color;
  final IconData icon;
  final String label;

  const AttendanceVisualStyle({
    required this.color,
    required this.icon,
    required this.label,
  });

  static AttendanceVisualStyle of(String? rawStatus) {
    final normalized = (rawStatus ?? 'Scheduled').trim();
    switch (normalized) {
      case 'Confirmed':
        return const AttendanceVisualStyle(
          color: Colors.green,
          icon: Icons.verified_rounded,
          label: 'Confirmed',
        );
      case 'Auto-confirmed':
        return const AttendanceVisualStyle(
          color: Colors.teal,
          icon: Icons.autorenew_rounded,
          label: 'Auto-confirmed',
        );
      case 'Awaiting Resident':
        return const AttendanceVisualStyle(
          color: Colors.orange,
          icon: Icons.hourglass_top_rounded,
          label: 'Awaiting Resident',
        );
      case 'Disputed':
        return const AttendanceVisualStyle(
          color: Colors.red,
          icon: Icons.report_problem_rounded,
          label: 'Disputed',
        );
      case 'Paused':
        return AttendanceVisualStyle(
          color: Colors.amber.shade800,
          icon: Icons.pause_circle_filled_rounded,
          label: 'Paused',
        );
      case 'Scheduled':
      default:
        return AttendanceVisualStyle(
          color: Colors.grey.shade600,
          icon: Icons.schedule_rounded,
          label: normalized.isEmpty ? 'Scheduled' : normalized,
        );
    }
  }
}

class AttendanceStatusBadge extends StatelessWidget {
  final String? status;
  final bool compact;

  const AttendanceStatusBadge({
    super.key,
    required this.status,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final style = AttendanceVisualStyle.of(status);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 7 : 9,
        vertical: compact ? 2.5 : 4,
      ),
      decoration: BoxDecoration(
        color: style.color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: style.color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(style.icon, size: compact ? 12 : 14, color: style.color),
          const SizedBox(width: 4),
          Text(
            style.label,
            style: TextStyle(
              color: style.color,
              fontWeight: FontWeight.bold,
              fontSize: compact ? 10.5 : 11.5,
            ),
          ),
        ],
      ),
    );
  }
}

String formatRemainingWindow(int? secondsRemaining) {
  if (secondsRemaining == null) return '24h window';
  if (secondsRemaining <= 0) return 'Window expired';
  final hours = secondsRemaining ~/ 3600;
  final minutes = (secondsRemaining % 3600) ~/ 60;
  if (hours > 0) {
    return '${hours}h ${minutes}m left to confirm';
  }
  final secs = secondsRemaining % 60;
  return minutes > 0 ? '${minutes}m ${secs}s left to confirm' : '${secs}s left';
}
