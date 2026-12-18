import 'dart:convert';
import 'package:flutter/material.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';

typedef EditServiceApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

typedef EditServiceApiPut = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

class EditServiceScreen extends StatefulWidget {
  final Map<String, dynamic> service;
  final EditServiceApiGet? apiGet;
  final EditServiceApiPut? apiPut;

  const EditServiceScreen({
    super.key,
    required this.service,
    this.apiGet,
    this.apiPut,
  });

  @override
  State<EditServiceScreen> createState() => _EditServiceScreenState();
}

class _EditServiceScreenState extends State<EditServiceScreen> {
  final List<String> weekDays = const [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  final List<String> shiftNames = const ['Morning', 'Afternoon', 'Evening'];

  final Map<String, bool> selectedDays = {};
  final Map<String, Set<String>> selectedShifts = {};
  final Map<String, TextEditingController> quantityControllers = {};
  final TextEditingController notesController = TextEditingController();

  bool isOneTime = false;
  DateTime? oneTimeDate;
  final TextEditingController oneTimeQtyController =
      TextEditingController(text: '1');
  final Set<String> oneTimeShifts = {'Morning'};
  TimeOfDay? availabilityStartTime;

  late Map<String, dynamic> _activeService;
  bool isLoadingDetails = false;
  bool isSaving = false;

  @override
  void initState() {
    super.initState();
    _activeService = Map<String, dynamic>.from(widget.service);
    _initializeData();
    _refreshFromServer();
  }

  TimeOfDay? _parseTimeOfDay(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    if (s.isEmpty || s.toLowerCase() == 'null') return null;
    final m = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(s);
    if (m == null) return null;
    final h = int.tryParse(m.group(1)!);
    final min = int.tryParse(m.group(2)!);
    if (h == null || min == null || h < 0 || h > 23 || min < 0 || min > 59) {
      return null;
    }
    return TimeOfDay(hour: h, minute: min);
  }

  String _formatTimeHhMm(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  TimeOfDay _addOneHour(TimeOfDay t) =>
      TimeOfDay(hour: (t.hour + 1) % 24, minute: t.minute);

  String _formatTime12h(TimeOfDay t) {
    final h12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final amPm = t.hour >= 12 ? 'PM' : 'AM';
    final mm = t.minute.toString().padLeft(2, '0');
    return '$h12:$mm $amPm';
  }

  String _canonicalShift(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower.contains('afternoon')) return 'Afternoon';
    if (lower.contains('evening')) return 'Evening';
    return 'Morning';
  }

  Future<void> _refreshFromServer() async {
    final userId = currentUser?.userId;
    final reqId = _activeService['request_id'];
    if (userId == null || reqId == null) return;

    setState(() => isLoadingDetails = true);
    try {
      final getter = widget.apiGet ?? ApiService.get;
      final res = await getter('/api/resident/services/$userId');
      if (!mounted) return;
      final list = res is Map ? res['services'] : null;
      if (list is List) {
        final match = list.whereType<Map>().firstWhere(
              (s) => s['request_id']?.toString() == reqId.toString(),
              orElse: () => <String, dynamic>{},
            );
        if (match.isNotEmpty) {
          setState(() {
            _activeService = Map<String, dynamic>.from(match);
            _initializeData();
          });
        }
      }
    } catch (_) {
      // Keep initial widget.service data if offline/mocked
    } finally {
      if (mounted) setState(() => isLoadingDetails = false);
    }
  }

  void _initializeData() {
    final serviceType =
        (_activeService['service_type'] ?? '').toString().toLowerCase();
    isOneTime = serviceType == 'one-time' || serviceType == 'onetime';

    for (final day in weekDays) {
      selectedDays[day] = false;
      selectedShifts[day] = {'Morning'};
      if (!quantityControllers.containsKey(day)) {
        quantityControllers[day] = TextEditingController(text: '1');
      } else {
        quantityControllers[day]!.text = '1';
      }
    }

    // Parse existing schedule whether List, Map['days'], or JSON string
    final rawSchedule =
        _activeService['schedule'] ?? _activeService['selected_days'];
    dynamic decoded = rawSchedule;
    if (rawSchedule is String && rawSchedule.trim().isNotEmpty) {
      try {
        decoded = jsonDecode(rawSchedule);
      } catch (_) {}
    }
    List scheduleList = [];
    if (decoded is List) {
      scheduleList = decoded;
    } else if (decoded is Map && decoded['days'] is List) {
      scheduleList = decoded['days'] as List;
    }

    if (isOneTime) {
      final sDateStr = _activeService['start_date']?.toString();
      if (sDateStr != null && sDateStr.isNotEmpty) {
        try {
          oneTimeDate = DateTime.parse(sDateStr);
        } catch (_) {}
      }
      if (scheduleList.isNotEmpty && scheduleList[0] is Map) {
        final item = scheduleList[0] as Map;
        oneTimeQtyController.text = item['quantity']?.toString() ?? '1';
        final shifts = item['shifts'];
        if (shifts is List && shifts.isNotEmpty) {
          oneTimeShifts.clear();
          for (final s in shifts) {
            if (s is Map && s['title'] != null) {
              oneTimeShifts.add(_canonicalShift(s['title'].toString()));
            } else if (s != null) {
              oneTimeShifts.add(_canonicalShift(s.toString()));
            }
          }
          if (oneTimeShifts.isEmpty) oneTimeShifts.add('Morning');
        }
      }
    } else {
      for (final item in scheduleList) {
        if (item is Map) {
          final rawDay = item['day_title']?.toString().trim() ?? '';
          final matchedDay = weekDays.firstWhere(
            (d) => d.toLowerCase() == rawDay.toLowerCase(),
            orElse: () => '',
          );
          if (matchedDay.isNotEmpty) {
            selectedDays[matchedDay] = true;
            quantityControllers[matchedDay]?.text =
                item['quantity']?.toString() ?? '1';

            final shifts = item['shifts'];
            if (shifts is List && shifts.isNotEmpty) {
              selectedShifts[matchedDay]?.clear();
              for (final s in shifts) {
                if (s is Map && s['title'] != null) {
                  selectedShifts[matchedDay]!
                      .add(_canonicalShift(s['title'].toString()));
                } else if (s != null) {
                  selectedShifts[matchedDay]!
                      .add(_canonicalShift(s.toString()));
                }
              }
              if (selectedShifts[matchedDay]!.isEmpty) {
                selectedShifts[matchedDay]!.add('Morning');
              }
            }
          }
        }
      }
    }

    availabilityStartTime =
        _parseTimeOfDay(_activeService['availability_start_time']) ??
            (decoded is Map
                ? _parseTimeOfDay(decoded['availability_start_time'])
                : null);

    final notesVal = _activeService['extra_details'] ??
        (decoded is Map ? decoded['extra_details'] : null);
    if (notesVal != null && notesVal.toString().toLowerCase() != 'null') {
      notesController.text = notesVal.toString();
    }
  }

  Future<void> _pickOneTimeDate() async {
    final now = AppClockService.instance.now;
    final initial = oneTimeDate != null && !oneTimeDate!.isBefore(now)
        ? oneTimeDate!
        : now.add(const Duration(days: 1));
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: now,
      lastDate: now.add(const Duration(days: 90)),
    );
    if (picked != null && mounted) {
      setState(() => oneTimeDate = picked);
    }
  }

  Future<void> _pickAvailabilityStartTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: availabilityStartTime ?? const TimeOfDay(hour: 6, minute: 0),
    );
    if (picked != null && mounted) {
      setState(() => availabilityStartTime = picked);
    }
  }

  @override
  void dispose() {
    oneTimeQtyController.dispose();
    notesController.dispose();
    for (final c in quantityControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<Map<String, dynamic>> _buildSchedule() {
    if (isOneTime) {
      final dayName = oneTimeDate != null
          ? weekDays[oneTimeDate!.weekday - 1]
          : 'Monday';
      return [
        {
          'day_title': dayName,
          'shifts': oneTimeShifts.toList(),
          'quantity': oneTimeQtyController.text.trim(),
        }
      ];
    }

    return weekDays
        .where((day) => selectedDays[day] == true)
        .map(
          (day) => {
            'day_title': day,
            'shifts': selectedShifts[day]!.toList(),
            'quantity': quantityControllers[day]!.text.trim(),
          },
        )
        .toList();
  }

  Future<void> _saveChanges() async {
    final userId = currentUser?.userId;
    final requestId = widget.service['request_id'];
    if (userId == null || requestId == null) return;

    final schedule = _buildSchedule();
    if (!isOneTime && schedule.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please select at least one day (Monday to Sunday).'),
        ),
      );
      return;
    }

    for (final day in schedule) {
      final qty = double.tryParse(day['quantity'].toString());
      if (qty == null || qty <= 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Please enter a valid quantity for ${day['day_title']}.'),
          ),
        );
        return;
      }
      final shifts = day['shifts'] as List;
      if (shifts.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Please select at least one shift for ${day['day_title']}.'),
          ),
        );
        return;
      }
    }

    setState(() => isSaving = true);

    try {
      final putter = widget.apiPut ?? ApiService.put;
      final res = await putter(
        '/api/resident/requests/$requestId',
        headers: {'x-user-id': userId.toString()},
        body: {
          'resident_id': userId,
          'schedule': schedule,
          'notes': notesController.text.trim(),
          if (availabilityStartTime != null)
            'availability_start_time': _formatTimeHhMm(availabilityStartTime!),
          if (isOneTime && oneTimeDate != null)
            'start_date':
                '${oneTimeDate!.year}-${oneTimeDate!.month.toString().padLeft(2, '0')}-${oneTimeDate!.day.toString().padLeft(2, '0')}',
        },
      );

      if (!mounted) return;
      setState(() => isSaving = false);

      if (res['success'] == true) {
        Navigator.pop(context, true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message'] ?? 'Service schedule updated successfully!'),
            backgroundColor: Colors.green,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message'] ?? 'Failed to update service schedule.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => isSaving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final serviceName = _activeService['service_name'] ?? 'Service';
    final subserviceName = _activeService['subservice_name'] ?? '';
    final unit = _activeService['unit'] ?? _activeService['price_unit'] ?? 'unit';
    final providerPrice = _activeService['service_price'] ?? _activeService['price'];

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: const Text(
          'Edit Service Schedule',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          // Service header info (Read-only price & name)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.blue.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.blue.shade200),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$serviceName - $subserviceName',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Icon(Icons.lock_outline, size: 16, color: Colors.blueGrey),
                    const SizedBox(width: 4),
                    Text(
                      'Provider Price: Rs. $providerPrice / $unit (Fixed)',
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.blueGrey.shade800,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  isOneTime
                      ? 'Type: One-Time Service'
                      : 'Type: Regular Recurring Service',
                  style: const TextStyle(fontSize: 12, color: Colors.black54),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // ----------------------------------------------------
          // ONE-TIME SERVICE SCHEDULE EDITING
          // ----------------------------------------------------
          if (isOneTime) ...[
            const Text(
              'Service Date',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            InkWell(
              onTap: _pickOneTimeDate,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey.shade400),
                  borderRadius: BorderRadius.circular(8),
                  color: Colors.grey.shade50,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      oneTimeDate != null
                          ? '${oneTimeDate!.day}/${oneTimeDate!.month}/${oneTimeDate!.year}'
                          : 'Select Date',
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                    ),
                    const Icon(Icons.event_available, color: Colors.blue),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Select Shift',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: shiftNames.map((shift) {
                final isSel = oneTimeShifts.contains(shift);
                return FilterChip(
                  label: Text(shift),
                  selected: isSel,
                  selectedColor: Colors.blue.shade100,
                  checkmarkColor: Colors.blue,
                  onSelected: (selected) {
                    setState(() {
                      if (selected) {
                        oneTimeShifts.add(shift);
                      } else {
                        if (oneTimeShifts.length > 1) {
                          oneTimeShifts.remove(shift);
                        }
                      }
                    });
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
            Text(
              'Quantity ($unit)',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: oneTimeQtyController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                suffixText: unit,
                border: const OutlineInputBorder(),
              ),
            ),
          ]

          // ----------------------------------------------------
          // REGULAR SERVICE: MONDAY - SUNDAY WITH CHECKBOXES & SHIFTS
          // ----------------------------------------------------
          else ...[
            const Text(
              'Active Delivery Days (Monday – Sunday)',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            const Text(
              'Check or uncheck individual days. Configure shifts and quantity for each active day.',
              style: TextStyle(fontSize: 13, color: Colors.black54),
            ),
            const SizedBox(height: 12),
            ...weekDays.map(
              (day) => Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: selectedDays[day] == true
                      ? Colors.blue.shade50.withValues(alpha: 0.5)
                      : Colors.grey.shade50,
                  border: Border.all(
                    color: selectedDays[day] == true
                        ? Colors.blue.shade300
                        : Colors.grey.shade200,
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Material(
                      type: MaterialType.transparency,
                      child: CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          day,
                          style: TextStyle(
                            fontWeight: selectedDays[day] == true
                                ? FontWeight.bold
                                : FontWeight.normal,
                            color: selectedDays[day] == true
                                ? Colors.blue.shade900
                                : Colors.black87,
                          ),
                        ),
                        value: selectedDays[day],
                        onChanged: (value) => setState(() {
                          selectedDays[day] = value ?? false;
                          if (value != true) selectedShifts[day]!.clear();
                          if (value == true && selectedShifts[day]!.isEmpty) {
                            selectedShifts[day]!.add('Morning');
                          }
                        }),
                      ),
                    ),
                    if (selectedDays[day] == true) ...[
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        children: shiftNames.map((shift) {
                          final isSel = selectedShifts[day]!.contains(shift);
                          return FilterChip(
                         //   dense: true,
                            label: Text(shift),
                            selected: isSel,
                            selectedColor: Colors.blue.shade100,
                            checkmarkColor: Colors.blue,
                            onSelected: (val) {
                              setState(() {
                                if (val) {
                                  selectedShifts[day]!.add(shift);
                                } else {
                                  if (selectedShifts[day]!.length > 1) {
                                    selectedShifts[day]!.remove(shift);
                                  }
                                }
                              });
                            },
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: quantityControllers[day],
                        keyboardType:
                            const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: 'Quantity for $day ($unit)',
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8),
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],

          const SizedBox(height: 16),
          const Text(
            'Your 1-Hour Availability Window',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          const Text(
            'Select your start time. End time is automatically set to 1 hour later.',
            style: TextStyle(fontSize: 12.5, color: Colors.black54),
          ),
          const SizedBox(height: 8),
          InkWell(
            onTap: _pickAvailabilityStartTime,
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.blue.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.blue.shade200),
              ),
              child: Row(
                children: [
                  const Icon(Icons.access_time, color: Colors.blue),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      availabilityStartTime != null
                          ? '${_formatTime12h(availabilityStartTime!)} – ${_formatTime12h(_addOneHour(availabilityStartTime!))} (1 hr)'
                          : 'Tap to select 1-hour availability window',
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const Text(
                    'Change',
                    style: TextStyle(
                      color: Colors.blue,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 16),
          const Text(
            'Delivery Instructions / Notes',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: notesController,
            maxLines: 2,
            decoration: const InputDecoration(
              hintText: 'e.g. Leave package by front door',
              border: OutlineInputBorder(),
            ),
          ),

          const SizedBox(height: 24),
          SizedBox(
            height: 52,
            child: ElevatedButton.icon(
              onPressed: isSaving ? null : _saveChanges,
              icon: isSaving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          color: Colors.white, strokeWidth: 2),
                    )
                  : const Icon(Icons.save, color: Colors.white),
              label: Text(
                isSaving ? 'Saving...' : 'Save Schedule Changes',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blue,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

