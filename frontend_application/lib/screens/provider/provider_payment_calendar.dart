import 'package:flutter/material.dart';

import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../../widgets/monthly_attendance_calendar.dart';
import '../../widgets/profile_avatar.dart';

typedef ProviderPaymentApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});

typedef ProviderPaymentApiPut = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
});

class ProviderPayment extends StatefulWidget {
  final String serviceType;
  final ProviderPaymentApiGet? apiGet;
  final ProviderPaymentApiPut? apiPut;

  const ProviderPayment({
    super.key,
    required this.serviceType,
    this.apiGet,
    this.apiPut,
  });

  @override
  State<ProviderPayment> createState() => _ProviderPaymentState();
}

class _ProviderPaymentState extends State<ProviderPayment> {
  DateTime month = DateTime(AppClockService.instance.now.year, AppClockService.instance.now.month);
  List<Map<String, dynamic>> payments = [];
  Map<String, List<Map<String, dynamic>>> calendarDates = {};
  bool isLoading = true;
  String? loadError;
  int? updatingPaymentId;

  String get monthKey =>
      '${month.year.toString().padLeft(4, '0')}-'
      '${month.month.toString().padLeft(2, '0')}';

  List<Map<String, dynamic>> get filteredPayments {
    final service = widget.serviceType.toLowerCase();
    if (service.isEmpty) return payments;
    if (service.isEmpty) return payments;
    return payments.where((payment) {
      final category = payment['service_name']?.toString().toLowerCase() ?? '';
      final subservice =
          payment['subservice_name']?.toString().toLowerCase() ?? '';
      return (category.isNotEmpty &&
              (category.contains(service) || service.contains(category))) ||
          (subservice.isNotEmpty &&
              (subservice.contains(service) || service.contains(subservice)));
    }).toList();
  }

  double _number(dynamic value) => double.tryParse(value.toString()) ?? 0;

  double get total => filteredPayments
      .where((payment) => payment['status'] != 'Cancelled')
      .fold(0, (sum, payment) => sum + _number(payment['amount']));

  double get paid => filteredPayments
      .where((payment) => payment['status'] != 'Cancelled')
      .fold(0, (sum, payment) => sum + _number(payment['amount_paid']));

  double get pending => filteredPayments
      .where((payment) => payment['status'] == 'Pending')
      .fold(0, (sum, payment) => sum + _number(payment['amount']));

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
        '/api/payments/provider/$userId',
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

  Future<void> updatePayment(
    Map<String, dynamic> payment,
    String status,
  ) async {
    final userId = currentUser?.userId;
    final paymentId = int.tryParse(payment['payment_id'].toString());
    if (userId == null || paymentId == null) {
      _showMessage('The payment record is missing its ID.');
      return;
    }

    setState(() => updatingPaymentId = paymentId);
    try {
      final putter = widget.apiPut ?? ApiService.put;
      final result = await putter(
        '/api/payments/$paymentId/status',
        body: {'user_id': userId, 'status': status},
      );
      if (!mounted) return;
      _showMessage(result['message']?.toString() ?? 'Payment updated.');
      await loadPayments();
    } catch (error) {
      if (mounted) _showMessage('Could not update payment: $error');
    } finally {
      if (mounted) setState(() => updatingPaymentId = null);
    }
  }

  void _changeMonth(int offset) {
    setState(() => month = DateTime(month.year, month.month + offset));
    loadPayments();
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _money(dynamic value) => 'Rs. ${_number(value).toStringAsFixed(2)}';

  String _typeLabel(Map<String, dynamic> payment) {
    switch (payment['payment_type']) {
      case 'Monthly':
        return 'Monthly service';
      case 'Extra':
        return 'Extra service • ${payment['service_date'] ?? ''}';
      case 'OneTime':
        return 'One-time service';
      default:
        return 'Service charge';
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = filteredPayments;
    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
        title: Text('Payment - ${widget.serviceType}'),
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
          : Column(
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
                          fontWeight: FontWeight.bold,
                          fontSize: 18,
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
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      _summaryCard('Total', total, Colors.blue),
                      _summaryCard('Paid', paid, Colors.green),
                      _summaryCard('Pending', pending, Colors.orange),
                    ],
                  ),
                ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: loadPayments,
                    child: SingleChildScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          MonthlyAttendanceCalendar(
                            month: month,
                            datesMap: calendarDates,
                            viewerRole: 'PROVIDER',
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            'Payment breakdown',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          if (rows.isEmpty)
                            const Card(
                              child: Padding(
                                padding: EdgeInsets.all(20),
                                child: Center(
                                  child: Text(
                                    'No service charges for this month.',
                                  ),
                                ),
                              ),
                            )
                          else
                            ...rows.map(_paymentCard),
                        ],
                      ),
                    ),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(
                    'Marking a payment as paid records a manual confirmation only. No payment gateway is connected.',
                    style: TextStyle(color: Colors.black54, fontSize: 12),
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ),
    );
  }

  Widget _summaryCard(String label, double amount, Color color) {
    return Expanded(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              Text(label),
              const SizedBox(height: 5),
              Text(
                _money(amount),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: color,
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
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
    final paymentId = int.tryParse(payment['payment_id'].toString());
    final isUpdating = paymentId != null && updatingPaymentId == paymentId;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ProfileAvatar(
                  imageUrl: (payment['resident_image'] ?? payment['user_image'])
                      ?.toString(),
                  name: payment['resident_name']?.toString(),
                  radius: 20,
                  backgroundColor: const Color(0xffe8f1ff),
                  foregroundColor: Colors.blue,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    payment['resident_name']?.toString() ?? 'Resident',
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Text(
                  status,
                  style: TextStyle(
                    color: cancelled
                        ? Colors.red
                        : status == 'Paid'
                        ? Colors.green
                        : Colors.orange,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const Divider(height: 22),
            Text(
              payment['subservice_name']?.toString() ?? 'Service',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(_typeLabel(payment)),
            Text(
              'Quantity ${payment['quantity']} × '
              '${_money(payment['unit_price'])}'
              '${payment['unit'] == null ? '' : ' / ${payment['unit']}'}',
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Charge',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                Text(
                  _money(payment['amount']),
                  style: const TextStyle(
                    color: Colors.blue,
                    fontWeight: FontWeight.bold,
                    fontSize: 17,
                  ),
                ),
              ],
            ),
            if (status == 'Pending') ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: isUpdating
                          ? null
                          : () => updatePayment(payment, 'Cancelled'),
                      child: const Text('Cancel charge'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: isUpdating
                          ? null
                          : () => updatePayment(payment, 'Paid'),
                      child: isUpdating
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Mark paid'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
