import 'dart:async';

import 'package:flutter/material.dart';

import '../screens/common/app_datetime_settings_screen.dart';
import '../services/app_clock_service.dart';

/// Compact live clock indicator shown on both Resident and Provider dashboards.
/// Tapping opens the shared [AppDateTimeSettingsScreen].
class AppClockChip extends StatefulWidget {
  final VoidCallback? onClockUpdated;
  final bool onLightBackground;

  const AppClockChip({
    super.key,
    this.onClockUpdated,
    this.onLightBackground = false,
  });

  @override
  State<AppClockChip> createState() => _AppClockChipState();
}

class _AppClockChipState extends State<AppClockChip> {
  Timer? _tickTimer;

  @override
  void initState() {
    super.initState();
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    super.dispose();
  }

  String _formatCompact(DateTime dt) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final h24 = dt.hour;
    final h12 = h24 % 12 == 0 ? 12 : h24 % 12;
    final amPm = h24 >= 12 ? 'PM' : 'AM';
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${dt.day} ${months[dt.month - 1]} • $h12:$mm $amPm';
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppClockState>(
      valueListenable: AppClockService.instance.stateNotifier,
      builder: (context, _, __) {
        final now = AppClockService.instance.now;
        final isLight = widget.onLightBackground;
        final fgColor = isLight ? Colors.blue.shade800 : Colors.white;
        final bgColor = isLight
            ? Colors.blue.shade50
            : Colors.white.withOpacity(0.18);
        final borderColor = isLight ? Colors.blue.shade200 : Colors.white38;

        return InkWell(
          onTap: () async {
            final updated = await Navigator.push<bool>(
              context,
              MaterialPageRoute(
                builder: (_) => const AppDateTimeSettingsScreen(),
              ),
            );
            if (updated == true) {
              widget.onClockUpdated?.call();
            }
          },
          borderRadius: BorderRadius.circular(18),
          child: Container(
            margin: isLight
                ? const EdgeInsets.only(bottom: 12)
                : const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: borderColor),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.schedule, color: fgColor, size: 15),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    isLight
                        ? 'App Clock: ${_formatCompact(now)}'
                        : _formatCompact(now),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fgColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (isLight) ...[
                  const SizedBox(width: 6),
                  Icon(Icons.edit_calendar, color: fgColor, size: 14),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
