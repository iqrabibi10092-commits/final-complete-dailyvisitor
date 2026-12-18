import 'package:flutter/material.dart';

import '../services/app_clock_service.dart';
import 'attendance_status_badge.dart';
import 'profile_avatar.dart';

/// Shared colorful monthly attendance & payment calendar rendered inside both
/// ResidentCalendarPayment and ProviderPayment screens.
class MonthlyAttendanceCalendar extends StatefulWidget {
  final DateTime month;
  final Map<String, List<Map<String, dynamic>>> datesMap;
  final String viewerRole; // 'RESIDENT' or 'PROVIDER'
  final String? initialSelectedDate;

  const MonthlyAttendanceCalendar({
    super.key,
    required this.month,
    required this.datesMap,
    required this.viewerRole,
    this.initialSelectedDate,
  });

  @override
  State<MonthlyAttendanceCalendar> createState() =>
      _MonthlyAttendanceCalendarState();
}

class _MonthlyAttendanceCalendarState extends State<MonthlyAttendanceCalendar> {
  String? _selectedDateStr;

  @override
  void initState() {
    super.initState();
    _syncDefaultSelectedDate();
  }

  @override
  void didUpdateWidget(covariant MonthlyAttendanceCalendar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.month.year != widget.month.year ||
        oldWidget.month.month != widget.month.month ||
        oldWidget.datesMap != widget.datesMap) {
      _syncDefaultSelectedDate();
    }
  }

  void _syncDefaultSelectedDate() {
    final prefix =
        '${widget.month.year.toString().padLeft(4, '0')}-${widget.month.month.toString().padLeft(2, '0')}';
    if (widget.initialSelectedDate != null &&
        widget.initialSelectedDate!.startsWith(prefix)) {
      _selectedDateStr = widget.initialSelectedDate;
      return;
    }
    if (_selectedDateStr != null && _selectedDateStr!.startsWith(prefix)) {
      return;
    }

    final now = AppClockService.instance.now;
    final todayStr =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    if (todayStr.startsWith(prefix)) {
      _selectedDateStr = todayStr;
      return;
    }
    final sortedKeys = widget.datesMap.keys.where((k) => k.startsWith(prefix)).toList()
      ..sort();
    _selectedDateStr = sortedKeys.isNotEmpty ? sortedKeys.first : '$prefix-01';
  }

  static Color statusColor(String? rawStatus) {
    switch ((rawStatus ?? 'Scheduled').trim()) {
      case 'Confirmed':
        return Colors.green;
      case 'Auto-confirmed':
        return Colors.teal;
      case 'Awaiting Resident':
        return Colors.orange;
      case 'Disputed':
        return Colors.red;
      case 'Paused':
        return Colors.amber.shade700;
      case 'Scheduled':
      default:
        return Colors.grey.shade600;
    }
  }

  static int _statusPriority(String? rawStatus) {
    switch ((rawStatus ?? 'Scheduled').trim()) {
      case 'Disputed':
        return 5;
      case 'Awaiting Resident':
        return 4;
      case 'Confirmed':
        return 3;
      case 'Auto-confirmed':
        return 2;
      case 'Paused':
        return 2;
      case 'Scheduled':
      default:
        return 1;
    }
  }

  Color? _primaryColorForDay(List<Map<String, dynamic>> records) {
    if (records.isEmpty) return null;
    String bestStatus = 'Scheduled';
    int bestPriority = 0;
    for (final rec in records) {
      final s = (rec['attendance_status'] ?? 'Scheduled').toString();
      final p = _statusPriority(s);
      if (p > bestPriority) {
        bestPriority = p;
        bestStatus = s;
      }
    }
    return statusColor(bestStatus);
  }

  String _formatDateStr(int day) {
    return '${widget.month.year.toString().padLeft(4, '0')}-'
        '${widget.month.month.toString().padLeft(2, '0')}-'
        '${day.toString().padLeft(2, '0')}';
  }

  double _toDouble(dynamic val) => double.tryParse(val?.toString() ?? '') ?? 0;

  @override
  Widget build(BuildContext context) {
    final daysInMonth =
        DateUtils.getDaysInMonth(widget.month.year, widget.month.month);
    final firstWeekday =
        DateTime(widget.month.year, widget.month.month, 1).weekday; // 1=Mon..7=Sun
    final leadingBlanks = firstWeekday - 1;
    final totalCells = leadingBlanks + daysInMonth;
    final selectedItems = _selectedDateStr != null
        ? (widget.datesMap[_selectedDateStr] ?? const <Map<String, dynamic>>[])
        : const <Map<String, dynamic>>[];

    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Monthly Attendance Calendar',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),

            // Status color legend
            Wrap(
              spacing: 10,
              runSpacing: 6,
              children: [
                _legendItem(Colors.green, 'Confirmed'),
                _legendItem(Colors.teal, 'Auto-confirmed'),
                _legendItem(Colors.orange, 'Awaiting Resident'),
                _legendItem(Colors.red, 'Disputed'),
                _legendItem(Colors.amber.shade700, 'Paused'),
                _legendItem(Colors.grey.shade600, 'Scheduled'),
              ],
            ),
            const SizedBox(height: 12),

            // Weekday header row
            Row(
              children: const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun']
                  .map(
                    (d) => Expanded(
                      child: Center(
                        child: Text(
                          d,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: Colors.blueGrey,
                          ),
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: 6),

            // Month day grid
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: totalCells,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 7,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
                childAspectRatio: 0.92,
              ),
              itemBuilder: (context, index) {
                if (index < leadingBlanks) {
                  return const SizedBox.shrink();
                }
                final day = index - leadingBlanks + 1;
                final dateStr = _formatDateStr(day);
                final records = widget.datesMap[dateStr] ?? const [];
                final primaryColor = _primaryColorForDay(records);
                final isSelected = _selectedDateStr == dateStr;

                return InkWell(
                  key: Key('attendance_calendar_day_$dateStr'),
                  borderRadius: BorderRadius.circular(10),
                  onTap: () {
                    setState(() {
                      _selectedDateStr = dateStr;
                    });
                  },
                  child: Container(
                    decoration: BoxDecoration(
                      color: primaryColor != null
                          ? primaryColor.withValues(alpha: isSelected ? 0.25 : 0.14)
                          : (isSelected
                              ? Colors.blue.shade50
                              : Colors.grey.shade100),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isSelected
                            ? Colors.blue.shade700
                            : (primaryColor?.withValues(alpha: 0.45) ??
                                Colors.grey.shade300),
                        width: isSelected ? 2 : 1,
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          '$day',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: isSelected || records.isNotEmpty
                                ? FontWeight.bold
                                : FontWeight.w500,
                            color: primaryColor ??
                                (isSelected ? Colors.blue.shade900 : Colors.black87),
                          ),
                        ),
                        if (records.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: records.take(4).map((r) {
                              final c = statusColor(
                                r['attendance_status']?.toString(),
                              );
                              return Container(
                                width: 5,
                                height: 5,
                                margin:
                                    const EdgeInsets.symmetric(horizontal: 1),
                                decoration: BoxDecoration(
                                  color: c,
                                  shape: BoxShape.circle,
                                ),
                              );
                            }).toList(),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),

            const Divider(height: 24),

            // Selected date service-by-service details
            Text(
              'Deliveries on ${_selectedDateStr ?? ''}',
              style: const TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.bold,
                color: Color(0xFF0F172A),
              ),
            ),
            const SizedBox(height: 8),

            if (selectedItems.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'No scheduled or recorded deliveries on this date.',
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
                ),
              )
            else
              ...selectedItems.map((item) => _buildDateServiceDetailTile(item)),
          ],
        ),
      ),
    );
  }

  Widget _legendItem(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500),
        ),
      ],
    );
  }

  Widget _buildDateServiceDetailTile(Map<String, dynamic> item) {
    final serviceName = (item['service_name'] ?? 'Service').toString();
    final attStatus = (item['attendance_status'] ?? 'Scheduled').toString();
    final confirmationMode = item['confirmation_mode']?.toString();
    final qty = _toDouble(item['billable_quantity']);
    final unit = (item['price_unit'] ?? 'unit').toString();
    final applicableCharge = _toDouble(item['applicable_charge']);
    final projectedCharge = _toDouble(item['projected_charge']);
    final isBillable = item['is_billable'] == true ||
        attStatus == 'Confirmed' ||
        attStatus == 'Auto-confirmed';
    final paymentStatus = (item['payment_status'] ??
            (isBillable ? 'Pending' : 'Not Billable'))
        .toString();

    final isProviderViewer = widget.viewerRole.toUpperCase() == 'PROVIDER';
    final counterpartyName = isProviderViewer
        ? (item['resident_name'] ?? 'Resident').toString()
        : (item['provider_name'] ?? 'Provider').toString();
    final counterpartyImage = isProviderViewer
        ? item['resident_image']?.toString()
        : item['provider_image']?.toString();

    final Color payColor = paymentStatus == 'Paid'
        ? Colors.green
        : (paymentStatus == 'Pending'
            ? Colors.orange.shade800
            : (paymentStatus == 'Cancelled' ? Colors.red : Colors.grey.shade600));

    return Container(
      key: Key(
          'calendar_date_service_${item['request_id']}_${item['delivery_date']}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ProfileAvatar(
                imageUrl: counterpartyImage,
                name: counterpartyName,
                radius: 16,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      serviceName,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      '${isProviderViewer ? 'Customer' : 'Provider'}: $counterpartyName',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.grey.shade700,
                      ),
                    ),
                    if (item['is_alternative_handled'] == true &&
                        (item['handled_by_name'] ?? '').toString().trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          'Handled / Received by ${item['handled_by_name']}',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF0369A1),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              AttendanceStatusBadge(status: attStatus, compact: true),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Qty: ${qty.toStringAsFixed(qty == qty.truncateToDouble() ? 0 : 2)} $unit',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade800),
              ),
              Text(
                isBillable
                    ? 'Charge: Rs. ${applicableCharge.toStringAsFixed(2)}'
                    : (attStatus == 'Disputed'
                        ? 'Charge: Rs. 0.00 (Disputed)'
                        : 'Est: Rs. ${projectedCharge.toStringAsFixed(2)}'),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: isBillable ? Colors.blue.shade800 : Colors.grey.shade700,
                ),
              ),
              if (confirmationMode != null && confirmationMode.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: confirmationMode == 'Automatic'
                        ? Colors.teal.shade50
                        : Colors.green.shade50,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    confirmationMode == 'Automatic'
                        ? 'Auto-confirmed (24h)'
                        : 'Manual (Resident)',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: confirmationMode == 'Automatic'
                          ? Colors.teal.shade800
                          : Colors.green.shade800,
                    ),
                  ),
                ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: payColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'Payment: $paymentStatus',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.bold,
                    color: payColor,
                  ),
                ),
              ),
            ],
          ),
          if (attStatus == 'Disputed' &&
              (item['dispute_reason'] ?? '').toString().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Dispute: ${item['dispute_reason']}',
              style: TextStyle(fontSize: 11.5, color: Colors.red.shade700),
            ),
          ],
        ],
      ),
    );
  }
}
