import 'dart:convert';
import 'package:flutter/material.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';

class ShareServiceDialog extends StatefulWidget {
  final Map<String, dynamic> friend;
  final String role; // 'PROVIDER' or 'RESIDENT'
  final int? initialServiceRequestId;
  final String? initialServiceDate;

  const ShareServiceDialog({
    super.key,
    required this.friend,
    required this.role,
    this.initialServiceRequestId,
    this.initialServiceDate,
  });

  @override
  State<ShareServiceDialog> createState() => _ShareServiceDialogState();
}

class _ShareServiceDialogState extends State<ShareServiceDialog> {
  static const List<String> allWeekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  List<Map<String, dynamic>> userServices = [];
  bool isLoading = true;
  String? errorMessage;

  Map<String, dynamic>? selectedService;
  Set<String> customerDeliveryDays = {};
  Set<String> selectedDays = {};

  final TextEditingController locationController = TextEditingController();
  final TextEditingController quantityController = TextEditingController();
  final TextEditingController shiftController = TextEditingController(text: 'Morning Shift');
  final TextEditingController instructionsController = TextEditingController();

  DateTime selectedDate = AppClockService.instance.now.add(const Duration(days: 1));
  bool isSharing = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialServiceDate != null) {
      final parsed = DateTime.tryParse(widget.initialServiceDate!);
      if (parsed != null) {
        selectedDate = parsed;
      }
    }
    loadUserServices();
  }

  @override
  void dispose() {
    locationController.dispose();
    quantityController.dispose();
    shiftController.dispose();
    instructionsController.dispose();
    super.dispose();
  }

  void _onServiceSelected(Map<String, dynamic>? service) {
    if (service == null) return;
    setState(() {
      selectedService = service;

      // 1. Delivery Details auto-population
      locationController.text = (service['address'] ?? service['area'] ?? '').toString();
      quantityController.text = (service['raw_quantity'] ?? service['quantity'] ?? '1').toString();
      if (service['shift'] != null && service['shift'].toString().isNotEmpty) {
        shiftController.text = service['shift'].toString();
      }
      if (service['instructions'] != null && service['instructions'].toString().isNotEmpty) {
        instructionsController.text = service['instructions'].toString();
      }

      // 2. Weekday selection auto-population from the customer's subscription
      customerDeliveryDays.clear();
      selectedDays.clear();

      final sched = service['scheduled_days'] ?? service['customer_weekdays'] ?? service['delivery_days'];
      if (sched is List && sched.isNotEmpty) {
        for (final dayItem in sched) {
          String dayStr = '';
          if (dayItem is Map) {
            dayStr = (dayItem['day_title'] ?? dayItem['day'] ?? dayItem['name'] ?? '').toString().trim();
          } else {
            dayStr = dayItem.toString().trim();
          }
          final matched = allWeekdays.firstWhere(
            (w) => w.toLowerCase() == dayStr.toLowerCase(),
            orElse: () => '',
          );
          if (matched.isNotEmpty) {
            customerDeliveryDays.add(matched);
            selectedDays.add(matched);
          }
        }
      }

      // If scheduled_days was not populated as a list, try parsing selected_days string or map
      if (customerDeliveryDays.isEmpty && service['selected_days'] != null) {
        try {
          final rawSel = service['selected_days'];
          dynamic parsed;
          if (rawSel is String) {
            if (rawSel.startsWith('{') || rawSel.startsWith('[')) {
              parsed = jsonDecode(rawSel);
            } else {
              final parts = rawSel.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty);
              for (final p in parts) {
                final matched = allWeekdays.firstWhere(
                  (w) => w.toLowerCase() == p.toLowerCase(),
                  orElse: () => '',
                );
                if (matched.isNotEmpty) {
                  customerDeliveryDays.add(matched);
                  selectedDays.add(matched);
                }
              }
            }
          } else {
            parsed = rawSel;
          }

          if (parsed is Map) {
            final days = parsed['days'];
            if (days is List) {
              for (final d in days) {
                final dayStr = (d is Map ? (d['day_title'] ?? d['day'] ?? d['name']) : d).toString().trim();
                final matched = allWeekdays.firstWhere(
                  (w) => w.toLowerCase() == dayStr.toLowerCase(),
                  orElse: () => '',
                );
                if (matched.isNotEmpty) {
                  customerDeliveryDays.add(matched);
                  selectedDays.add(matched);
                }
              }
            }
          }
        } catch (_) {}
      }

      // If customer subscription days found, default to those; otherwise default to selectedDate's day
      if (selectedDays.isEmpty) {
        selectedDays.add(allWeekdays[selectedDate.weekday - 1]);
      }

      // Align selectedDate with one of the selected customer delivery days
      _alignDateWithSelectedDays();
    });
  }

  void _alignDateWithSelectedDays() {
    if (selectedDays.isEmpty) return;
    // If selectedDate's weekday is already in selectedDays, keep it
    final currentDayName = allWeekdays[selectedDate.weekday - 1];
    if (selectedDays.contains(currentDayName)) return;

    // Otherwise, pick next upcoming date that matches one of the selectedDays
    for (int i = 0; i <= 7; i++) {
      final candidate = AppClockService.instance.now.add(Duration(days: i));
      final candName = allWeekdays[candidate.weekday - 1];
      if (selectedDays.contains(candName)) {
        selectedDate = candidate;
        break;
      }
    }
  }

  void _toggleDay(String day) {
    setState(() {
      if (selectedDays.contains(day)) {
        selectedDays.remove(day);
      } else {
        selectedDays.add(day);
      }
      _alignDateWithSelectedDays();
    });
  }

  Future<void> loadUserServices() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      if (mounted) setState(() => isLoading = false);
      return;
    }

    try {
      final res = await ApiService.get(
        '/api/friends/user-services',
        headers: {'x-user-id': userId.toString()},
      );

      if (!mounted) return;
      if (res['success'] == true && res['services'] is List) {
        final list = List<Map<String, dynamic>>.from(res['services']);
        setState(() {
          userServices = list;
          isLoading = false;
          if (list.isNotEmpty) {
            Map<String, dynamic> initial;
            if (widget.initialServiceRequestId != null) {
              initial = list.firstWhere(
                (s) => s['request_id'] == widget.initialServiceRequestId,
                orElse: () => list.first,
              );
            } else {
              initial = list.first;
            }
            _onServiceSelected(initial);
          }
        });
      } else {
        setState(() {
          isLoading = false;
          errorMessage = res['message'] ?? 'Could not load your active services.';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        isLoading = false;
        errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: selectedDate,
      firstDate: AppClockService.instance.now,
      lastDate: AppClockService.instance.now.add(const Duration(days: 60)),
    );
    if (picked != null && mounted) {
      setState(() {
        selectedDate = picked;
        final pickedDayName = allWeekdays[picked.weekday - 1];
        if (!selectedDays.contains(pickedDayName)) {
          selectedDays.add(pickedDayName);
        }
      });
    }
  }

  Future<void> _submitShare() async {
    final userId = currentUser?.userId;
    if (userId == null) return;

    if (selectedService == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select a customer & service to share.')),
      );
      return;
    }

    if (selectedDays.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least one delivery day.')),
      );
      return;
    }

    setState(() => isSharing = true);

    final dateStr =
        '${selectedDate.year}-${selectedDate.month.toString().padLeft(2, '0')}-${selectedDate.day.toString().padLeft(2, '0')}';

    try {
      final res = await ApiService.post(
        '/api/friends/share-service',
        headers: {'x-user-id': userId.toString()},
        body: {
          'service_request_id': selectedService!['request_id'],
          'friend_user_id': widget.friend['user_id'],
          'service_date': dateStr,
          'shift_title': shiftController.text.trim(),
          'instructions': instructionsController.text.trim(),
          'selected_days': selectedDays.toList(),
          'quantity': quantityController.text.trim(),
          'delivery_address': locationController.text.trim(),
        },
      );

      if (!mounted) return;
      setState(() => isSharing = false);

      if (res['success'] == true) {
        Navigator.pop(context, true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message'] ?? 'Service sharing request sent successfully.'),
            backgroundColor: Colors.green,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message'] ?? 'Could not share service.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => isSharing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8.0, top: 4.0),
      child: Row(
        children: [
          Icon(icon, size: 16, color: Colors.blue.shade700),
          const SizedBox(width: 6),
          Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 13,
              color: Colors.blue.shade900,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final friendName = widget.friend['user_name'] ?? 'Friend';
    final friendRole = (widget.friend['role'] ?? 'USER').toString().toUpperCase();

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.role == 'PROVIDER' ? 'Share Co-Service Provider' : 'Share Alternative Service',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          const SizedBox(height: 2),
          Text(
            'Sharing with $friendName ($friendRole)',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade600, fontWeight: FontWeight.normal),
          ),
        ],
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: isLoading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator()),
              )
            : errorMessage != null
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Text(errorMessage!, style: const TextStyle(color: Colors.red, fontSize: 13)),
                  )
                : userServices.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Text(
                          'No active accepted services found to share.',
                          style: TextStyle(fontSize: 13, color: Colors.grey),
                        ),
                      )
                    : SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // ============================================================
                            // SECTION A: CUSTOMER & SERVICE
                            // ============================================================
                            _buildSectionHeader('A. Customer & Service', Icons.person_outline),
                            DropdownButtonFormField<Map<String, dynamic>>(
                              isExpanded: true,
                              initialValue: selectedService,
                              items: userServices.map((s) {
                                final residentName = s['resident_name'] ?? 'Resident';
                                final svcName = s['service_name'] ?? 'Service';
                                final reqId = s['request_id'];
                                final label = widget.role == 'PROVIDER'
                                    ? '$residentName — $svcName (#$reqId)'
                                    : '$svcName (#$reqId)';
                                return DropdownMenuItem<Map<String, dynamic>>(
                                  value: s,
                                  child: Text(
                                    label,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                                  ),
                                );
                              }).toList(),
                              onChanged: _onServiceSelected,
                              decoration: InputDecoration(
                                hintText: 'Choose customer & service',
                                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: BorderSide(color: Colors.grey.shade300),
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            const Divider(height: 1),
                            const SizedBox(height: 8),

                            // ============================================================
                            // SECTION B: SELECT DELIVERY DAYS (7 Individual Day Boxes)
                            // ============================================================
                            _buildSectionHeader('B. Select Delivery Days', Icons.calendar_view_week_outlined),

                            // Customer's Scheduled Delivery Days Banner
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              margin: const EdgeInsets.only(bottom: 8),
                              decoration: BoxDecoration(
                                color: customerDeliveryDays.isNotEmpty ? const Color(0xFFEFF6FF) : Colors.grey.shade50,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: customerDeliveryDays.isNotEmpty ? const Color(0xFFBFDBFE) : Colors.grey.shade300,
                                ),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.info_outline,
                                    size: 16,
                                    color: customerDeliveryDays.isNotEmpty ? Colors.blue.shade800 : Colors.grey.shade700,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          customerDeliveryDays.isNotEmpty
                                              ? 'Customer\'s Scheduled Days: ${customerDeliveryDays.join(", ")}'
                                              : 'Customer\'s Delivery Schedule',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                            color: customerDeliveryDays.isNotEmpty ? Colors.blue.shade900 : Colors.black87,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          'Select which of the customer\'s scheduled days to share with $friendName.',
                                          style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),

                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: allWeekdays.map((day) {
                                final isSelected = selectedDays.contains(day);
                                final isCustomerDay = customerDeliveryDays.contains(day);
                                final shortDay = day.substring(0, 3);

                                return InkWell(
                                  onTap: () => _toggleDay(day),
                                  borderRadius: BorderRadius.circular(8),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                                    decoration: BoxDecoration(
                                      color: isSelected
                                          ? Colors.blue.shade700
                                          : (isCustomerDay ? Colors.blue.shade50 : Colors.grey.shade100),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: isSelected
                                            ? Colors.blue.shade700
                                            : (isCustomerDay ? Colors.blue.shade300 : Colors.grey.shade300),
                                        width: isSelected || isCustomerDay ? 1.5 : 1.0,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          isSelected
                                              ? Icons.check_circle
                                              : (isCustomerDay ? Icons.schedule : Icons.circle_outlined),
                                          size: 14,
                                          color: isSelected
                                              ? Colors.white
                                              : (isCustomerDay ? Colors.blue.shade700 : Colors.grey.shade500),
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          shortDay,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                            color: isSelected
                                                ? Colors.white
                                                : (isCustomerDay ? Colors.blue.shade900 : Colors.black87),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              }).toList(),
                            ),
                            if (selectedDays.isEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Text(
                                  'Please select at least one delivery day.',
                                  style: TextStyle(fontSize: 11, color: Colors.red.shade700, fontWeight: FontWeight.w500),
                                ),
                              ),
                            const SizedBox(height: 10),
                            const Divider(height: 1),
                            const SizedBox(height: 8),

                            // ============================================================
                            // SECTION C: DELIVERY DETAILS (Editable Fields)
                            // ============================================================
                            _buildSectionHeader('C. Delivery Details', Icons.local_shipping_outlined),

                            // Delivery Address
                            const Text('Delivery Location / Address', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 11)),
                            const SizedBox(height: 3),
                            TextField(
                              controller: locationController,
                              style: const TextStyle(fontSize: 12),
                              decoration: InputDecoration(
                                prefixIcon: const Icon(Icons.location_on, size: 16, color: Colors.redAccent),
                                hintText: 'Enter customer address',
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                            ),
                            const SizedBox(height: 8),

                            // Quantity & Shift in row
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Text('Quantity', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 11)),
                                      const SizedBox(height: 3),
                                      TextField(
                                        controller: quantityController,
                                        style: const TextStyle(fontSize: 12),
                                        decoration: InputDecoration(
                                          prefixIcon: const Icon(Icons.inventory_2_outlined, size: 16, color: Colors.orange),
                                          hintText: 'e.g. 2 Liters',
                                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Text('Delivery Shift', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 11)),
                                      const SizedBox(height: 3),
                                      TextField(
                                        controller: shiftController,
                                        style: const TextStyle(fontSize: 12),
                                        decoration: InputDecoration(
                                          prefixIcon: const Icon(Icons.access_time_rounded, size: 16, color: Colors.blue),
                                          hintText: 'e.g. Morning Shift',
                                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            const Divider(height: 1),
                            const SizedBox(height: 8),

                            // ============================================================
                            // SECTION D: SHARING DETAILS (Date & Instructions)
                            // ============================================================
                            _buildSectionHeader('D. Sharing Details', Icons.event_available_outlined),
                            const Text('Service Date', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 11)),
                            const SizedBox(height: 3),
                            InkWell(
                              onTap: _pickDate,
                              borderRadius: BorderRadius.circular(8),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                decoration: BoxDecoration(
                                  border: Border.all(color: Colors.grey.shade400),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      '${selectedDate.year}-${selectedDate.month.toString().padLeft(2, '0')}-${selectedDate.day.toString().padLeft(2, '0')} (${allWeekdays[selectedDate.weekday - 1]})',
                                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                                    ),
                                    const Icon(Icons.calendar_month, color: Colors.blue, size: 18),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),

                            const Text('Instructions / Notes (Optional)', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 11)),
                            const SizedBox(height: 3),
                            TextField(
                              controller: instructionsController,
                              maxLines: 2,
                              style: const TextStyle(fontSize: 12),
                              decoration: InputDecoration(
                                hintText: 'e.g. Leave package on porch, call on arrival',
                                hintStyle: TextStyle(fontSize: 11, color: Colors.grey.shade400),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                            ),
                          ],
                        ),
                      ),
      ),
      actions: [
        TextButton(
          onPressed: isSharing ? null : () => Navigator.pop(context, false),
          child: Text('Cancel', style: TextStyle(color: Colors.grey.shade700)),
        ),
        ElevatedButton(
          onPressed: (isSharing || userServices.isEmpty || selectedService == null || selectedDays.isEmpty)
              ? null
              : _submitShare,
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.blue,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          ),
          child: isSharing
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
              : const Text('Share Service', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        ),
      ],
    );
  }
}
