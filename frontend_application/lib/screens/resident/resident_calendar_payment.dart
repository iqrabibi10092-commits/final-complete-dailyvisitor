import 'package:flutter/material.dart';

import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../../widgets/monthly_attendance_calendar.dart';
import '../../widgets/profile_avatar.dart';

typedef PaymentApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});

class ResidentCalendarPayment extends StatefulWidget {
  final PaymentApiGet? apiGet;

  const ResidentCalendarPayment({super.key, this.apiGet});

  @override
  State<ResidentCalendarPayment> createState() =>
      _ResidentCalendarPaymentState();
}

class _ResidentCalendarPaymentState extends State<ResidentCalendarPayment> {
  DateTime month = DateTime(AppClockService.instance.now.year, AppClockService.instance.now.month);
  List<Map<String, dynamic>> payments = [];
  Map<String, List<Map<String, dynamic>>> calendarDates = {};
  bool isLoading = true;
  String? loadError;

  String get monthKey =>
      '${month.year.toString().padLeft(4, '0')}-'
      '${month.month.toString().padLeft(2, '0')}';

  @override
  void initState() {
    super.initState();
    loadPayments();
  }

  Future<void> loadPayments() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      setState(() {
        isLoading = false;
        loadError = 'Please sign in again to view payments.';
      });
      return;
    }

    setState(() {
      isLoading = true;
      loadError = null;
    });
    try {
      final getter = widget.apiGet ?? ApiService.get;
      final result = await getter(
        '/api/payments/resident/$userId',
        queryParameters: {'month': monthKey},
      );
      final rows = result['payments'];
      if (rows is! List) {
        throw Exception('The server did not return payment details.');
      }
      final parsedCalendar = <String, List<Map<String, dynamic>>>{};
      final rawCalendar = result['calendar'];
      if (rawCalendar is Map && rawCalendar['dates'] is Map) {
        final datesRaw = rawCalendar['dates'] as Map;
        datesRaw.forEach((k, v) {
          if (v is List) {
            parsedCalendar[k.toString()] = v
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList();
          }
        });
      }
      if (!mounted) return;
      setState(() {
        payments = rows
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            .toList();
        calendarDates = parsedCalendar;
        isLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        isLoading = false;
        loadError = 'Could not load payments: $error';
      });
    }
  }

  double get total => payments
      .where((payment) => payment['status'] != 'Cancelled')
      .fold(0, (sum, payment) => sum + _number(payment['amount']));

  double get paid => payments
      .where((payment) => payment['status'] != 'Cancelled')
      .fold(0, (sum, payment) => sum + _number(payment['amount_paid']));

  double _number(dynamic value) => double.tryParse(value.toString()) ?? 0;

  String _money(dynamic value) => 'Rs. ${_number(value).toStringAsFixed(2)}';

  void _changeMonth(int offset) {
    setState(() {
      month = DateTime(month.year, month.month + offset);
    });
    loadPayments();
  }

  String _typeLabel(Map<String, dynamic> payment) {
    switch (payment['payment_type']) {
      case 'Monthly':
        return 'Regular monthly service';
      case 'Extra':
        return 'Extra service • ${payment['service_date'] ?? ''}';
      case 'OneTime':
        return 'One-time service';
      default:
        return 'Service charge';
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'Paid':
        return Colors.green;
      case 'Cancelled':
        return Colors.red;
      default:
        return Colors.orange;
    }
  }

  @override
  Widget build(BuildContext context) {
    final outstanding = (total - paid).clamp(0, double.infinity).toDouble();
    final cancelledPayments = payments
        .where((payment) => payment['status'] == 'Cancelled')
        .toList();

    return Scaffold(
      backgroundColor: const Color(0xfff5f7fb),
      appBar: AppBar(
        title: const Text('Payment & Calendar'),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: loadPayments,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: isLoading
          ? const Center(child: CircularProgressIndicator())
          : loadError != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(loadError!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    ElevatedButton(
                      onPressed: loadPayments,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            )
          : RefreshIndicator(
              onRefresh: loadPayments,
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                  Row(
                    children: [
                      IconButton(
                        tooltip: 'Previous month',
                        onPressed: () => _changeMonth(-1),
                        icon: const Icon(Icons.chevron_left),
                      ),
                      Expanded(
                        child: Text(
                          MaterialLocalizations.of(context)
                              .formatMonthYear(month),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Next month',
                        onPressed: () => _changeMonth(1),
                        icon: const Icon(Icons.chevron_right),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      _summaryCard('Total payable', total, Colors.blue),
                      const SizedBox(width: 8),
                      _summaryCard('Paid', paid, Colors.green),
                      const SizedBox(width: 8),
                      _summaryCard('Balance', outstanding, Colors.orange),
                    ],
                  ),
                  const SizedBox(height: 16),
                  MonthlyAttendanceCalendar(
                    month: month,
                    datesMap: calendarDates,
                    viewerRole: 'RESIDENT',
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Payment breakdown',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  if (payments.isEmpty)
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(20),
                        child: Text(
                          'No accepted service charges for this month.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  else
                    ...payments.map(_paymentCard),
                  if (cancelledPayments.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    const Text(
                      'Cancelled dates / charges',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 6),
                    ...cancelledPayments.map(_paymentCard),
                  ],
                  const SizedBox(height: 12),
                  const Text(
                    'Monthly charges use the provider fixed price multiplied by scheduled quantity for each service date in the selected month. Payment status is recorded manually; no payment gateway is connected.',
                    style: TextStyle(color: Colors.black54, fontSize: 12),
                  ),
                ],
                ),
              ),
            ),
    );
  }

  Widget _summaryCard(String title, double amount, Color color) {
    return Expanded(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
          child: Column(
            children: [
              Text(title, textAlign: TextAlign.center),
              const SizedBox(height: 6),
              Text(
                _money(amount),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _paymentCard(Map<String, dynamic> payment) {
    final status = payment['status']?.toString() ?? 'Pending';
    final cancelled = status == 'Cancelled';
    return Card(
      margin: const EdgeInsets.only(bottom: 9),
      child: ListTile(
        leading: (payment['provider_image'] != null &&
                payment['provider_image'].toString().trim().isNotEmpty)
            ? ProfileAvatar(
                imageUrl: payment['provider_image']?.toString(),
                name: payment['provider_name']?.toString(),
                radius: 20,
                backgroundColor:
                    cancelled ? Colors.red.shade50 : Colors.blue.shade50,
                foregroundColor: cancelled ? Colors.red : Colors.blue,
              )
            : CircleAvatar(
                backgroundColor:
                    cancelled ? Colors.red.shade50 : Colors.blue.shade50,
                child: Icon(
                  payment['payment_type'] == 'Extra'
                      ? Icons.event
                      : payment['payment_type'] == 'OneTime'
                      ? Icons.receipt_long
                      : Icons.calendar_month,
                  color: cancelled ? Colors.red : Colors.blue,
                ),
              ),
        title: Text(
          payment['subservice_name']?.toString() ?? 'Service',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: Text(
          '${_typeLabel(payment)}\n'
          'Qty ${payment['quantity']} × ${_money(payment['unit_price'])}'
          '${payment['unit'] == null ? '' : ' / ${payment['unit']}'}'
          '${payment['provider_name'] == null ? '' : '\nProvider: ${payment['provider_name']}'}',
        ),
        isThreeLine: true,
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              _money(payment['amount']),
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            Text(
              status,
              style: TextStyle(
                color: _statusColor(status),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
