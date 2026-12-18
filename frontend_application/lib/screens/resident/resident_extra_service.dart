import 'dart:convert';

import 'package:flutter/material.dart';

import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';

typedef ResidentExtraApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});
typedef ResidentExtraApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

class ResidentExtraServiceScreen extends StatefulWidget {
  final Map<String, dynamic> service;
  final String serviceName;
  final ResidentExtraApiPost? apiPost;
  final ResidentExtraApiGet? apiGet;

  const ResidentExtraServiceScreen({
    super.key,
    required this.service,
    required this.serviceName,
    this.apiPost,
    this.apiGet,
  });

  @override
  State<ResidentExtraServiceScreen> createState() =>
      _ResidentExtraServiceScreenState();
}

class _ResidentExtraServiceScreenState
    extends State<ResidentExtraServiceScreen> {
  final TextEditingController notesController = TextEditingController();
  final Set<DateTime> selectedDates = {};
  final Map<DateTime, int> dateQuantities = {};
  late DateTime displayedMonth;
  late Map<String, dynamic> activeService;
  bool isSending = false;

  String get itemName =>
      activeService['subservice_name']?.toString() ??
      activeService['service_name']?.toString() ??
      widget.serviceName;

  int? _extractProviderId() {
    return int.tryParse(
      (activeService['provider_id'] ??
       activeService['service_provider_id'] ??
       activeService['sp_provider_id'])
          ?.toString() ?? '',
    );
  }

  int? _extractProviderUserId() {
    return int.tryParse(
      (activeService['provider_user_id'] ??
       activeService['providerUserId'] ??
       activeService['user_id'] ??
       activeService['provider_id'])
          ?.toString() ?? '',
    );
  }

  int? _extractSubserviceId() {
    return int.tryParse(
      (activeService['subservice_id'] ??
       activeService['sub_service_id'] ??
       activeService['sub_service']?['id'] ??
       activeService['subServiceId'])
          ?.toString() ?? '',
    );
  }

  int? _extractParentRequestId() {
    return int.tryParse(
      (activeService['request_id'] ??
       activeService['parent_request_id'] ??
       activeService['requestId'])
          ?.toString() ?? '',
    );
  }

  List<Map<String, dynamic>> get schedule {
    final rawSchedule = activeService['schedule_json'] ??
        activeService['schedule'] ??
        activeService['selected_days'];
    dynamic decoded = rawSchedule;
    if (rawSchedule is String) {
      try {
        decoded = jsonDecode(rawSchedule);
      } on FormatException {
        return [];
      }
    }
    if (decoded is Map && decoded['days'] is List) {
      decoded = decoded['days'];
    }
    if (decoded is! List) return [];

    return decoded.whereType<Map>().map((rawDay) {
      final day = Map<String, dynamic>.from(rawDay);
      final rawShifts = day['shifts'] ?? (day['shift'] != null ? [day['shift']] : null);
      final shifts = rawShifts is List
          ? rawShifts.map((shift) {
              if (shift is Map) {
                return shift['title']?.toString() ?? '';
              }
              return shift.toString();
            }).where((shift) => shift.isNotEmpty).toList()
          : <String>[];
      return {
        'day_title': day['day_title']?.toString() ?? '',
        'shifts': shifts.isNotEmpty ? shifts : ['General'],
        'quantity': day['quantity']?.toString() ?? '1',
      };
    }).where((day) =>
        (day['day_title'] as String).isNotEmpty &&
        (day['shifts'] as List).isNotEmpty).toList();
  }

  @override
  void initState() {
    super.initState();
    activeService = Map<String, dynamic>.from(widget.service);
    final today = DateUtils.dateOnly(AppClockService.instance.now);
    displayedMonth = DateTime(today.year, today.month);
    _resolveMissingDetails();
  }

  Future<void> _resolveMissingDetails() async {
    final hasProvider = _extractProviderId() != null;
    final hasSubservice = _extractSubserviceId() != null;
    final parentId = _extractParentRequestId();
    final resident = currentUser;

    if ((!hasProvider || !hasSubservice) && resident != null && parentId != null) {
      try {
        final getter = widget.apiGet ?? ApiService.get;
        final res = await getter('/api/resident/services/${resident.userId}');
        if (res['services'] is List) {
          final list = (res['services'] as List).whereType<Map>();
          final match = list.firstWhere(
            (s) => s['request_id']?.toString() == parentId.toString(),
            orElse: () => <String, dynamic>{},
          );
          if (match.isNotEmpty && mounted) {
            setState(() {
              activeService.addAll(Map<String, dynamic>.from(match));
            });
          }
        }
      } catch (_) {
        // Keep activeService as-is if network call fails
      }
    }
  }

  DateTime get _today => DateUtils.dateOnly(AppClockService.instance.now);

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  List<Map<String, dynamic>> _selectedDateDetails() {
    final dates = selectedDates.toList()..sort();
    return dates
        .map((date) => {
              'date': _dateKey(date),
              'quantity': dateQuantities[date] ?? 1,
            })
        .toList();
  }

  void _toggleDate(DateTime date) {
    final selectedDate = DateUtils.dateOnly(date);
    setState(() {
      if (!selectedDates.add(selectedDate)) {
        selectedDates.remove(selectedDate);
        dateQuantities.remove(selectedDate);
      } else {
        final dayName = const [
          'Monday',
          'Tuesday',
          'Wednesday',
          'Thursday',
          'Friday',
          'Saturday',
          'Sunday',
        ][selectedDate.weekday - 1];
        final matchingDays = schedule.where(
          (day) => (day['day_title'] as String).toLowerCase() ==
              dayName.toLowerCase(),
        );
        dateQuantities[selectedDate] = matchingDays.isEmpty
            ? 1
            : matchingDays.fold<int>(
                0,
                (total, day) =>
                    total + (int.tryParse(day['quantity'].toString()) ?? 1),
              );
        if (dateQuantities[selectedDate] == 0) {
          dateQuantities[selectedDate] = 1;
        }
      }
    });
  }

  void _changeQuantity(DateTime date, int offset) {
    final updatedQuantity = (dateQuantities[date] ?? 1) + offset;
    if (updatedQuantity < 1) return;
    setState(() => dateQuantities[date] = updatedQuantity);
  }

  void _changeMonth(int offset) {
    setState(() {
      displayedMonth = DateTime(
        displayedMonth.year,
        displayedMonth.month + offset,
      );
    });
  }

  Future<void> sendRequest() async {
    final resident = currentUser;
    final providerId = _extractProviderId();
    final providerUserId = _extractProviderUserId() ?? providerId;
    final subserviceId = _extractSubserviceId();
    final parentRequestId = _extractParentRequestId();
    final selectedSchedule = schedule;
    final dates = _selectedDateDetails();
    final existingPrice = double.tryParse(
      (activeService['service_price'] ??
       activeService['unit_price'] ??
       activeService['price'] ??
       '0')
          .toString(),
    ) ?? 0.0;

    if (resident == null ||
        providerId == null ||
        subserviceId == null ||
        parentRequestId == null) {
      _showMessage('This subscription is missing provider details.');
      return;
    }
    if (dates.isEmpty) {
      _showMessage('Select at least one date on the calendar.');
      return;
    }
    final effectivePrice = existingPrice > 0 ? existingPrice : 100.0;

    final effectiveSchedule = selectedSchedule.isNotEmpty
        ? selectedSchedule
        : [
            {
              'day_title': 'General',
              'shifts': ['Morning'],
              'quantity': '1',
            }
          ];

    setState(() => isSending = true);
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final result = await poster(
        '/api/resident/requests',
        body: {
          'resident_id': resident.userId,
          'provider_id': providerId,
          'provider_user_id': providerUserId,
          'subservice_id': subserviceId,
          'service_type': 'One-Time',
          'repeat_type': 'Weekly',
          'schedule': effectiveSchedule,
          'price': effectivePrice,
          'request_kind': 'Extra',
          'parent_request_id': parentRequestId,
          'selected_dates': dates,
          'extra_details': notesController.text.trim(),
        },
      );

      if (!mounted) return;
      _showMessage(
        result['message']?.toString() ?? 'Extra service request sent.',
      );
      Navigator.pop(context, true);
    } catch (error) {
      if (mounted) _showMessage('Could not send extra service request: $error');
    } finally {
      if (mounted) setState(() => isSending = false);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final firstDayOfMonth = DateTime(
      displayedMonth.year,
      displayedMonth.month,
      1,
    );
    final daysInMonth = DateTime(
      displayedMonth.year,
      displayedMonth.month + 1,
      0,
    ).day;
    final startingWeekday = firstDayOfMonth.weekday;
    final totalCells = ((startingWeekday - 1 + daysInMonth + 6) ~/ 7) * 7;
    final sortedDates = selectedDates.toList()..sort();

    return Scaffold(
      appBar: AppBar(
        title: Text('Extra Service - $itemName'),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Card(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        IconButton(
                          onPressed: () => _changeMonth(-1),
                          icon: const Icon(Icons.chevron_left),
                        ),
                        Text(
                          '${displayedMonth.year}-${displayedMonth.month.toString().padLeft(2, '0')}',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        IconButton(
                          onPressed: () => _changeMonth(1),
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: const [
                        Text('M'),
                        Text('T'),
                        Text('W'),
                        Text('T'),
                        Text('F'),
                        Text('S'),
                        Text('S'),
                      ],
                    ),
                    const SizedBox(height: 8),
                    GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 7,
                            mainAxisSpacing: 6,
                            crossAxisSpacing: 6,
                          ),
                      itemCount: totalCells,
                      itemBuilder: (context, index) {
                        final dayNumber = index - (startingWeekday - 2);
                        if (dayNumber < 1 || dayNumber > daysInMonth) {
                          return const SizedBox.shrink();
                        }
                        final cellDate = DateTime(
                          displayedMonth.year,
                          displayedMonth.month,
                          dayNumber,
                        );
                        final isPast = cellDate.isBefore(_today);
                        final isSelected = selectedDates.contains(cellDate);

                        return InkWell(
                          onTap: isPast ? null : () => _toggleDate(cellDate),
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? Colors.orange
                                  : (isPast
                                      ? Colors.grey.shade200
                                      : Colors.blue.shade50),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              '$dayNumber',
                              style: TextStyle(
                                color: isSelected
                                    ? Colors.white
                                    : (isPast ? Colors.grey : Colors.black87),
                                fontWeight: isSelected
                                    ? FontWeight.bold
                                    : FontWeight.normal,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Selected Dates & Quantities',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            if (sortedDates.isEmpty)
              const Text('Tap dates on the calendar to select extra visits.')
            else
              ...sortedDates.map((date) {
                final quantity = dateQuantities[date] ?? 1;
                return Card(
                  child: ListTile(
                    title: Text(_dateKey(date)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          onPressed: () => _changeQuantity(date, -1),
                          icon: const Icon(Icons.remove_circle_outline),
                        ),
                        Text('$quantity'),
                        IconButton(
                          onPressed: () => _changeQuantity(date, 1),
                          icon: const Icon(Icons.add_circle_outline),
                        ),
                        IconButton(
                          onPressed: () => _toggleDate(date),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            const SizedBox(height: 16),
            TextField(
              controller: notesController,
              decoration: const InputDecoration(
                labelText: 'Special instructions / extra details',
                border: OutlineInputBorder(),
              ),
              maxLines: 3,
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: ElevatedButton(
                onPressed: isSending ? null : sendRequest,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,
                  foregroundColor: Colors.white,
                ),
                child: isSending
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : const Text(
                        'Send Extra Service Request',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
