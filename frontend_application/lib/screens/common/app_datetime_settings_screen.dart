import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/app_clock_service.dart';

class AppDateTimeSettingsScreen extends StatefulWidget {
  const AppDateTimeSettingsScreen({super.key});

  @override
  State<AppDateTimeSettingsScreen> createState() =>
      _AppDateTimeSettingsScreenState();
}

class _AppDateTimeSettingsScreenState extends State<AppDateTimeSettingsScreen> {
  late DateTime _selectedDate;
  late TimeOfDay _selectedTime;
  bool _isSaving = false;
  Timer? _liveTicker;

  @override
  void initState() {
    super.initState();
    final now = AppClockService.instance.now;
    _selectedDate = DateTime(now.year, now.month, now.day);
    _selectedTime = TimeOfDay(hour: now.hour, minute: now.minute);
    AppClockService.instance.fetchFromServer().then((ok) {
      if (ok && mounted) {
        final refreshed = AppClockService.instance.now;
        setState(() {
          _selectedDate = DateTime(refreshed.year, refreshed.month, refreshed.day);
          _selectedTime = TimeOfDay(hour: refreshed.hour, minute: refreshed.minute);
        });
      }
    });
    _liveTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _liveTicker?.cancel();
    super.dispose();
  }

  String _formatDate(DateTime dt) {
    const weekdays = [
      'Monday', 'Tuesday', 'Wednesday', 'Thursday',
      'Friday', 'Saturday', 'Sunday',
    ];
    const months = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December',
    ];
    return '${weekdays[dt.weekday - 1]}, ${dt.day} ${months[dt.month - 1]} ${dt.year}';
  }

  String _formatTime(DateTime dt) {
    final h24 = dt.hour;
    final h12 = h24 % 12 == 0 ? 12 : h24 % 12;
    final amPm = h24 >= 12 ? 'PM' : 'AM';
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return '$h12:$mm:$ss $amPm';
  }

  String _formatTimeOfDay(TimeOfDay t) {
    final h12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final amPm = t.hour >= 12 ? 'PM' : 'AM';
    final mm = t.minute.toString().padLeft(2, '0');
    return '$h12:$mm $amPm';
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (picked != null) {
      setState(() => _selectedDate = picked);
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _selectedTime,
    );
    if (picked != null) {
      setState(() => _selectedTime = picked);
    }
  }

  Future<void> _saveDateTime() async {
    setState(() => _isSaving = true);
    try {
      final combined = DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day,
        _selectedTime.hour,
        _selectedTime.minute,
      );
      await AppClockService.instance.updateDateTime(combined);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Shared App Date & Time updated for Resident & Provider.'),
          backgroundColor: Colors.green,
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to update App Date & Time: $e'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _resetToRealTime() async {
    setState(() => _isSaving = true);
    try {
      await AppClockService.instance.resetToRealTime();
      if (!mounted) return;
      final refreshed = AppClockService.instance.now;
      setState(() {
        _selectedDate = DateTime(refreshed.year, refreshed.month, refreshed.day);
        _selectedTime = TimeOfDay(hour: refreshed.hour, minute: refreshed.minute);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Shared App Clock reset to live Pakistan time.'),
          backgroundColor: Colors.blue,
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to reset App Clock: $e'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('App Date & Time Settings'),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
      ),
      body: ValueListenableBuilder<AppClockState>(
        valueListenable: AppClockService.instance.stateNotifier,
        builder: (context, clockState, _) {
          final liveNow = AppClockService.instance.now;
          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Card(
                  color: Colors.blue.shade50,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.public, color: Colors.blue),
                            const SizedBox(width: 8),
                            const Text(
                              'Current Shared App Clock',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          _formatDate(liveNow),
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${_formatTime(liveNow)} (${clockState.timezone})',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                            color: Colors.blue.shade800,
                          ),
                        ),
                        if (clockState.updatedByRole != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            'Last updated by: ${clockState.updatedByRole} (v${clockState.version})',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade700,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Card(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.calendar_today, color: Colors.blue),
                        title: const Text('Select App Date'),
                        subtitle: Text(_formatDate(_selectedDate)),
                        trailing: const Icon(Icons.edit),
                        onTap: _isSaving ? null : _pickDate,
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.access_time, color: Colors.blue),
                        title: const Text('Select App Time'),
                        subtitle: Text(_formatTimeOfDay(_selectedTime)),
                        trailing: const Icon(Icons.edit),
                        onTap: _isSaving ? null : _pickTime,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Both Resident and Provider share this single clock. Saving updates all schedules, deadlines, and notifications immediately.',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                ),
                const SizedBox(height: 20),
                ElevatedButton.icon(
                  onPressed: _isSaving ? null : _saveDateTime,
                  icon: _isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.save),
                  label: const Text('Save Shared Date & Time'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.blue,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _isSaving ? null : _resetToRealTime,
                  icon: const Icon(Icons.restore),
                  label: const Text('Reset to Live Pakistan Time'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
