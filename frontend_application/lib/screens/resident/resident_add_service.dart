import 'package:flutter/material.dart';

import '../../models/resident_service_model.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import 'resident_search_providers.dart';

class ResidentAddService extends StatefulWidget {
  const ResidentAddService({super.key});

  @override
  State<ResidentAddService> createState() => _ResidentAddServiceState();
}

class _ResidentAddServiceState extends State<ResidentAddService> {
  final List<Map<String, dynamic>> catalog = [];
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

  // Regular service state
  final Map<String, bool> selectedDays = {};
  final Map<String, Set<String>> selectedShifts = {};
  final Map<String, TextEditingController> quantityControllers = {};

  // One-time service state
  DateTime oneTimeDate = AppClockService.instance.now.add(const Duration(days: 1));
  final Set<String> oneTimeShifts = {'Morning'};
  final TextEditingController oneTimeQuantityController =
      TextEditingController(text: '1');
  TimeOfDay availabilityStartTime = const TimeOfDay(hour: 6, minute: 0);

  final TextEditingController priceController = TextEditingController();

  String? selectedService;
  int? selectedSubserviceId;
  String? selectedSubserviceName;
  String? selectedUnit;
  String serviceType = 'One-Time'; // Default to One-Time, but Regular is also available
  bool isLoading = true;
  bool isSearching = false;

  List<String> get categories =>
      catalog.map((item) => item['service_name'].toString()).toSet().toList();

  List<Map<String, dynamic>> get subservices =>
      catalog.where((item) => item['service_name'] == selectedService).toList();

  @override
  void initState() {
    super.initState();
    for (final day in weekDays) {
      selectedDays[day] = false;
      selectedShifts[day] = {'Morning'};
      quantityControllers[day] = TextEditingController(text: '1');
    }
    loadCatalog();
  }

  Future<void> loadCatalog() async {
    try {
      final result = await ApiService.get('/api/resident/catalog');
      final data = result['services'];
      if (data is! List) {
        throw Exception('Service catalog was not returned by the server.');
      }

      final loaded = data
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
      if (!mounted) return;
      setState(() {
        catalog
          ..clear()
          ..addAll(loaded);
        if (categories.isNotEmpty) {
          selectedService = categories.first;
          selectFirstSubservice();
        }
        isLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => isLoading = false);
      _showMessage('Could not load services: $error');
    }
  }

  void selectFirstSubservice() {
    final options = subservices;
    if (options.isEmpty) {
      selectedSubserviceId = null;
      selectedSubserviceName = null;
      selectedUnit = null;
      return;
    }
    selectedSubserviceId = int.tryParse(options.first['id'].toString());
    selectedSubserviceName = options.first['name']?.toString();
    selectedUnit = options.first['unit']?.toString();
  }

  Future<void> _pickOneTimeDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: oneTimeDate,
      firstDate: AppClockService.instance.now,
      lastDate: AppClockService.instance.now.add(const Duration(days: 90)),
    );
    if (picked != null && mounted) {
      setState(() => oneTimeDate = picked);
    }
  }

  String _weekdayName(int weekday) {
    const days = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday'
    ];
    return days[weekday - 1];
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

  Future<void> _pickAvailabilityStartTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: availabilityStartTime,
    );
    if (picked != null && mounted) {
      setState(() => availabilityStartTime = picked);
    }
  }

  List<Map<String, dynamic>> buildOneTimeSchedule() {
    final dayName = _weekdayName(oneTimeDate.weekday);
    return [
      {
        'day_title': dayName,
        'shifts': oneTimeShifts.toList(),
        'quantity': oneTimeQuantityController.text.trim(),
      }
    ];
  }

  List<Map<String, dynamic>> buildRegularSchedule() {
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

  Future<void> searchProviders() async {
    if (currentUser == null) {
      _showMessage('Please sign in again.');
      return;
    }
    if (selectedService == null || selectedSubserviceId == null) {
      _showMessage('Please select a service and service item.');
      return;
    }

    final price = double.tryParse(priceController.text.trim());
    if (price == null || price <= 0) {
      _showMessage('Please enter a valid price.');
      return;
    }

    List<Map<String, dynamic>> schedule;
    String? startFormattedDate;

    if (serviceType == 'One-Time') {
      if (oneTimeShifts.isEmpty) {
        _showMessage('Please select at least one shift.');
        return;
      }
      final qty = double.tryParse(oneTimeQuantityController.text.trim());
      if (qty == null || qty <= 0) {
        _showMessage('Please enter a valid quantity.');
        return;
      }
      schedule = buildOneTimeSchedule();
      startFormattedDate =
          '${oneTimeDate.year}-${oneTimeDate.month.toString().padLeft(2, '0')}-${oneTimeDate.day.toString().padLeft(2, '0')}';
    } else {
      schedule = buildRegularSchedule();
      if (schedule.isEmpty) {
        _showMessage('Please select at least one service day (Monday to Sunday).');
        return;
      }
      for (final day in schedule) {
        if ((day['shifts'] as List).isEmpty) {
          _showMessage('Please select at least one shift for ${day['day_title']}.');
          return;
        }
        final dQty = double.tryParse(day['quantity'].toString());
        if (dQty == null || dQty <= 0) {
          _showMessage('Please enter a valid quantity for ${day['day_title']}.');
          return;
        }
      }
      startFormattedDate = null;
    }

    final availEnd = _addOneHour(availabilityStartTime);
    final service = ResidentServiceModel(
      serviceName: selectedService!,
      providerName: '',
      subserviceId: selectedSubserviceId!,
      subService: selectedSubserviceName!,
      serviceType: serviceType,
      repeatType: serviceType == 'One-Time' ? 'One-Time' : 'Weekly',
      schedule: schedule,
      days: [],
      extraServices: [],
      price: price.toStringAsFixed(2),
      status: 'Pending',
      availabilityStartTime: _formatTimeHhMm(availabilityStartTime),
      availabilityEndTime: _formatTimeHhMm(availEnd),
    );

    setState(() => isSearching = true);
    try {
      final created = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => ResidentSearchProviders(
            service: service,
            serviceDate: startFormattedDate,
          ),
        ),
      );
      if (created == true && mounted) {
        Navigator.pop(context, true);
      }
    } finally {
      if (mounted) setState(() => isSearching = false);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    priceController.dispose();
    oneTimeQuantityController.dispose();
    for (final c in quantityControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final oneTimeFormatted =
        '${_weekdayName(oneTimeDate.weekday)}, ${oneTimeDate.day}/${oneTimeDate.month}/${oneTimeDate.year}';

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: const Text(
          'Add New Service',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
      ),
      body: isLoading
          ? const Center(child: CircularProgressIndicator())
          : catalog.isEmpty
          ? const Center(child: Text('No services are available yet.'))
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                const Text(
                  'Select Service',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  value: selectedService,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                  ),
                  items: categories
                      .map(
                        (name) =>
                            DropdownMenuItem(value: name, child: Text(name)),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value == null) return;
                    setState(() {
                      selectedService = value;
                      selectFirstSubservice();
                    });
                  },
                ),
                const SizedBox(height: 16),
                const Text(
                  'Service Item',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<int>(
                  value: selectedSubserviceId,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                  ),
                  items: subservices
                      .map(
                        (item) => DropdownMenuItem<int>(
                          value: int.tryParse(item['id'].toString()),
                          child: Text(item['name'].toString()),
                        ),
                      )
                      .toList(),
                  onChanged: (id) {
                    final item = subservices.firstWhere(
                      (entry) => int.tryParse(entry['id'].toString()) == id,
                    );
                    setState(() {
                      selectedSubserviceId = id;
                      selectedSubserviceName = item['name'].toString();
                      selectedUnit = item['unit']?.toString();
                    });
                  },
                ),
                const SizedBox(height: 20),

                // SERVICE TYPE SELECTOR (One-Time and Regular, NO weekly/monthly options)
                const Text(
                  'Service Type',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() => serviceType = 'One-Time'),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          decoration: BoxDecoration(
                            color: serviceType == 'One-Time'
                                ? Colors.blue.shade50
                                : Colors.grey.shade100,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: serviceType == 'One-Time'
                                  ? Colors.blue
                                  : Colors.grey.shade300,
                              width: serviceType == 'One-Time' ? 2 : 1,
                            ),
                          ),
                          child: Column(
                            children: [
                              Icon(
                                Icons.flash_on,
                                color: serviceType == 'One-Time'
                                    ? Colors.blue
                                    : Colors.grey.shade600,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'One-Time',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: serviceType == 'One-Time'
                                      ? Colors.blue.shade800
                                      : Colors.black87,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() {
                          serviceType = 'Regular';
                          if (weekDays.every((d) => selectedDays[d] != true)) {
                            for (final d in weekDays) {
                              selectedDays[d] = true;
                              if (selectedShifts[d]!.isEmpty) {
                                selectedShifts[d]!.add('Morning');
                              }
                            }
                          }
                        }),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          decoration: BoxDecoration(
                            color: serviceType == 'Regular'
                                ? Colors.blue.shade50
                                : Colors.grey.shade100,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: serviceType == 'Regular'
                                  ? Colors.blue
                                  : Colors.grey.shade300,
                              width: serviceType == 'Regular' ? 2 : 1,
                            ),
                          ),
                          child: Column(
                            children: [
                              Icon(
                                Icons.repeat,
                                color: serviceType == 'Regular'
                                    ? Colors.blue
                                    : Colors.grey.shade600,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Regular',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: serviceType == 'Regular'
                                      ? Colors.blue.shade800
                                      : Colors.black87,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // ----------------------------------------------------
                // OPTION 1: ONE-TIME SERVICE SECTION
                // ----------------------------------------------------
                if (serviceType == 'One-Time') ...[
                  const Text(
                    'Select Service Date',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  InkWell(
                    onTap: _pickOneTimeDate,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 14),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade400),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            oneTimeFormatted,
                            style: const TextStyle(
                                fontSize: 15, fontWeight: FontWeight.w600),
                          ),
                          const Icon(Icons.calendar_month, color: Colors.blue),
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
                    'Quantity${selectedUnit == null ? '' : ' ($selectedUnit)'}',
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: oneTimeQuantityController,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      suffixText: selectedUnit ?? '',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ]

                // ----------------------------------------------------
                // OPTION 2: REGULAR SERVICE DIRECT WEEKDAY SELECTION
                // ----------------------------------------------------
                else ...[
                  const Text(
                    'Select Service Days (Monday – Sunday)',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Select All Days or uncheck specific days and choose your preferred shift.',
                    style: TextStyle(fontSize: 13, color: Colors.black54),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: weekDays.every((d) => selectedDays[d] == true)
                          ? Colors.blue.shade50
                          : Colors.grey.shade50,
                      border: Border.all(
                        color: weekDays.every((d) => selectedDays[d] == true)
                            ? Colors.blue.shade400
                            : Colors.grey.shade300,
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: CheckboxListTile(
                      title: const Text(
                        'All Days (Monday – Sunday)',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      subtitle: const Text(
                        'Select or unselect all 7 days at once',
                        style: TextStyle(fontSize: 12),
                      ),
                      value: weekDays.every((d) => selectedDays[d] == true),
                      onChanged: (value) => setState(() {
                        final selectAll = value ?? false;
                        for (final d in weekDays) {
                          selectedDays[d] = selectAll;
                          if (!selectAll) {
                            selectedShifts[d]!.clear();
                          } else if (selectedShifts[d]!.isEmpty) {
                            selectedShifts[d]!.add('Morning');
                          }
                        }
                      }),
                    ),
                  ),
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
                          CheckboxListTile(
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
                                  const TextInputType.numberWithOptions(
                                      decimal: true),
                              decoration: InputDecoration(
                                labelText:
                                    'Quantity for $day${selectedUnit == null ? '' : ' ($selectedUnit)'}',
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
                            '${_formatTime12h(availabilityStartTime)} – ${_formatTime12h(_addOneHour(availabilityStartTime))} (1 hr)',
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
                  'Your Expected Price',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: priceController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Price',
                    prefixText: 'Rs. ',
                    border: OutlineInputBorder(),
                  ),
                ),

                const SizedBox(height: 24),
                SizedBox(
                  height: 52,
                  child: ElevatedButton.icon(
                    onPressed: isSearching ? null : searchProviders,
                    icon: const Icon(Icons.search, color: Colors.white),
                    label: Text(
                      isSearching ? 'Searching...' : 'Search Providers',
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blue,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
