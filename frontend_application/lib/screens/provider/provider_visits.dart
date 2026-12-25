import 'package:flutter/material.dart';

import '../../models/provider_visit_model.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../../services/provider_tracking_service.dart';
import 'provider_i_am_here.dart';
import 'provider_visit_details.dart';
import 'provider_visit_card.dart';
import '../common/alternative_service_screen.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/text_input_dialog.dart';

typedef ProviderVisitsApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});
typedef ProviderVisitsApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
});
typedef ProviderLocationGetter = Future<Map<String, double>?> Function();

class ProviderVisits extends StatefulWidget {
  final String serviceType;
  final ProviderVisitsApiGet? apiGet;
  final ProviderVisitsApiPost? apiPost;
  final ProviderLocationGetter? currentLocationGetter;

  const ProviderVisits({
    super.key,
    required this.serviceType,
    this.apiGet,
    this.apiPost,
    this.currentLocationGetter,
  });

  static String resolveWeeklyServiceName(Map<String, dynamic> service) {
    bool isGeneric(String val) {
      final lower = val.toLowerCase();
      return lower.isEmpty ||
          lower == 'service' ||
          lower == 'general service' ||
          lower == 'general';
    }

    final explicitDisplay = (service['display_service'] ?? '').toString().trim();
    final parent = (service['service_name'] ??
            service['parent_service_name'] ??
            service['parent_service'] ??
            '')
        .toString()
        .trim();
    final sub = (service['subservice_name'] ??
            service['sub_service_name'] ??
            service['subservice'] ??
            '')
        .toString()
        .trim();

    if (!isGeneric(explicitDisplay)) {
      return explicitDisplay;
    }
    if (!isGeneric(sub)) {
      if (isGeneric(parent)) return sub;
      final pLower = parent.toLowerCase();
      final sLower = sub.toLowerCase();
      if (pLower == sLower ||
          pLower == 'milkman' ||
          pLower.contains(sLower) ||
          sLower.contains(pLower)) {
        return sub;
      }
      return '$parent – $sub';
    }
    if (!isGeneric(parent)) {
      return parent;
    }
    return 'Service';
  }

  @override
  State<ProviderVisits> createState() => _ProviderVisitsState();
}

class _ProviderVisitsState extends State<ProviderVisits> {
  DateTime selectedDate = AppClockService.instance.now;
  bool isFilteringByDate = true;
  List<ProviderVisitModel> visits = [];
  bool isLoading = true;
  String? serverTodayDate;
  String? serverWeekday;
  int? totalCustomersCount;
  String selectedShiftFilter = "All"; // "All", "Morning", "Afternoon", "Evening"
  String _selectedMainView = 'today'; // 'today' or 'weekly'
  List<Map<String, dynamic>> weeklyCustomers = [];
  bool isLoadingWeekly = false;

  String get _serviceDate =>
      '${selectedDate.year.toString().padLeft(4, '0')}-'
      '${selectedDate.month.toString().padLeft(2, '0')}-'
      '${selectedDate.day.toString().padLeft(2, '0')}';

  @override
  void initState() {
    super.initState();
    loadVisits();
  }

  Future<void> loadWeeklyOverview() async {
    final providerId = currentUser?.userId;
    if (providerId == null) {
      if (mounted) setState(() => isLoadingWeekly = false);
      return;
    }
    setState(() => isLoadingWeekly = true);
    try {
      final endpoint = '/api/visits/provider/$providerId';
      final result = await (widget.apiGet ?? ApiService.get)(
        endpoint,
        queryParameters: {'view': 'weekly'},
      );

      if (!mounted) return;
      if (result != null && result['customers'] is List) {
        final list = (result['customers'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        setState(() {
          weeklyCustomers = list;
          isLoadingWeekly = false;
        });
      } else {
        // Fallback: derive from visits if customers key is absent
        final Map<String, Map<String, dynamic>> derived = {};
        for (final v in visits) {
          final cName = v.clientName.trim();
          if (cName.isEmpty) continue;
          if (!derived.containsKey(cName)) {
            derived[cName] = {
              'customer_name': cName,
              'house_name': v.houseName,
              'services': <Map<String, dynamic>>[],
              'extra_items': <Map<String, dynamic>>[],
            };
          }
          final servList = derived[cName]!['services'] as List<Map<String, dynamic>>;
          final exists = servList.any(
            (s) => s['request_id'] == v.requestId && s['shift'] == (v.shift ?? 'Morning'),
          );
          if (!exists) {
            servList.add({
              'request_id': v.requestId,
              'service_name': v.service,
              'subservice_name': v.service,
              'delivery_days': [serverWeekday ?? 'Scheduled Days'],
              'shift': v.shift ?? 'Morning',
              'quantity': v.quantity,
            });
          }
        }
        setState(() {
          weeklyCustomers = derived.values.toList();
          isLoadingWeekly = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => isLoadingWeekly = false);
    }
  }

  Future<void> loadVisits() async {
    final providerId = currentUser?.userId;
    if (providerId == null) {
      if (mounted) setState(() => isLoading = false);
      return;
    }
    setState(() => isLoading = true);
    try {
      final endpoint = '/api/visits/provider/$providerId';
      final queryParams = <String, String>{
        'date': _serviceDate,
      };

      final result = await (widget.apiGet ?? ApiService.get)(
        endpoint,
        queryParameters: queryParams,
      );
      final data = result['visits'];
      if (data is! List) {
        throw Exception('Provider visits were not returned by the server.');
      }
      if (!mounted) return;
      setState(() {
        serverTodayDate = result['service_date']?.toString();
        serverWeekday = result['weekday']?.toString();
        totalCustomersCount = (result['total_count'] is int)
            ? result['total_count'] as int
            : data.length;
        visits = data
            .whereType<Map>()
            .map(
              (item) =>
                  ProviderVisitModel.fromJson(Map<String, dynamic>.from(item)),
            )
            .toList();
        isLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => isLoading = false);
      _showMessage('Could not load visits: $error');
    }
  }

  void _goToToday() {
    setState(() {
      selectedDate = AppClockService.instance.now;
    });
    loadVisits();
  }

  Future<void> _chooseDate() async {
    final today = AppClockService.instance.now;
    final selected = await showDatePicker(
      context: context,
      initialDate: selectedDate,
      firstDate: DateTime(today.year - 1),
      lastDate: DateTime(today.year + 2),
    );
    if (selected == null || !mounted) return;
    setState(() {
      selectedDate = selected;
    });
    await loadVisits();
  }

  Future<void> _updateVisit(
    ProviderVisitModel visit,
    String status, {
    String? reason,
  }) async {
    final providerId = currentUser?.userId;
    if (providerId == null) {
      _showMessage('Your provider account could not be identified.');
      return;
    }

    final body = <String, dynamic>{
      'provider_user_id': providerId,
      'status': status,
      'reason': reason,
      if (status == 'Completed' &&
          visit.alternativeProduct?['status'] == 'Approved') ...{
        'deliver_as_alternative': true,
        'alternative_suggestion_id':
            visit.alternativeProduct!['suggestion_id'],
        'delivered_product_name':
            visit.alternativeProduct!['alternative_product_name'],
      },
    };

    setState(() => isLoading = true);
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final result = await poster(
        '/api/visits/requests/${visit.requestId}/dates/${visit.date}/status',
        body: body,
      );
      if (!mounted) return;
      if (status == 'In Progress') {
        ProviderTrackingService.instance.startTrackingForProvider(providerId);
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => ProviderIAmHereScreen(
              targetResidentId: (visit.isSharedDelivery && visit.deliverToUserId != null)
                  ? visit.deliverToUserId
                  : visit.residentId,
              targetRequestId: visit.requestId,
              targetServiceName: visit.service,
              targetDate: visit.date,
              autoStartSimulation: true,
            ),
          ),
        );
        if (!mounted) return;
      }
      _showMessage(result['message']?.toString() ?? 'Visit status updated.');
      setState(() {
        final index = visits.indexWhere(
          (v) => v.requestId == visit.requestId && v.date == visit.date,
        );
        if (index != -1) {
          visits[index] = visits[index].copyWith(
            status: status,
            isInProgress: status == 'In Progress',
            isArrived: status == 'Arrived',
            isCompleted: status == 'Completed',
          );
        }
      });
      await loadVisits();
    } catch (error) {
      if (!mounted) return;
      setState(() => isLoading = false);
      _showMessage('Failed to update visit: $error');
    }
  }

  Future<void> _verifyArrival(ProviderVisitModel visit) async {
    final providerId = currentUser?.userId;
    if (providerId == null) {
      _showMessage('Your provider account could not be identified.');
      return;
    }

    setState(() => isLoading = true);
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final result = await poster(
        '/api/visits/requests/${visit.requestId}/dates/${visit.date}/arrive',
        body: {
          'provider_user_id': providerId,
        },
      );
      if (!mounted) return;
      _showMessage(
        result['message']?.toString() ?? 'Arrival marked successfully.',
      );
      setState(() {
        final index = visits.indexWhere(
          (v) => v.requestId == visit.requestId && v.date == visit.date,
        );
        if (index != -1) {
          visits[index] = visits[index].copyWith(
            status: 'Arrived',
            isInProgress: false,
            isArrived: true,
          );
        }
      });
      
      await loadVisits();
    } catch (error) {
      if (!mounted) return;
      setState(() => isLoading = false);
      _showMessage('Failed to mark arrival: $error');
    }
  }

  Future<void> _unableToVisit(ProviderVisitModel visit) async {
    final reason = await TextInputDialog.show(
      context: context,
      title: 'Unable to Visit',
      description: "Why can't you provide the service?",
      hintText: 'Example: Bike problem / Emergency',
      confirmText: 'Confirm',
      confirmColor: Colors.red,
      maxLines: 4,
    );
    if (reason == null || reason.isEmpty) return;
    await _updateVisit(visit, 'Unable', reason: reason);
  }

  Future<void> _stopVisit(ProviderVisitModel visit) async {
    final reason = await TextInputDialog.show(
      context: context,
      title: 'Stop Delivery Temporarily',
      description: 'Why is the delivery stopped for now?',
      hintText: 'Example: Bike puncture / Traffic / 30 min delay',
      confirmText: 'Stop Delivery',
      confirmColor: Colors.orange,
      maxLines: 3,
    );
    if (reason == null || reason.isEmpty) return;
    await ProviderTrackingService.instance.stopTracking(keepSession: true);
    await _updateVisit(visit, 'Stopped', reason: reason);
  }

  Future<void> _openCoServiceProviderScreen() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => AlternativeServiceScreen(
          role: 'PROVIDER',
          serviceName: widget.serviceType,
        ),
      ),
    );
    if (mounted) {
      await loadVisits();
    }
  }

  String _formatDate(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';
  Future<void> _changeAlternativeAssignment(
    ProviderVisitModel visit, {
    required bool available,
  }) async {
    final providerUserId = currentUser?.userId;
    if (providerUserId == null) {
      _showMessage('Your provider account could not be identified.');
      return;
    }
    String reason = '';
    if (!available) {
      final controller = TextEditingController();
      reason =
          await showDialog<String>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('No provider available'),
              content: TextField(
                controller: controller,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Reason (required)',
                  border: OutlineInputBorder(),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: () {
                    if (controller.text.trim().isNotEmpty) {
                      Navigator.pop(dialogContext, controller.text.trim());
                    }
                  },
                  child: const Text('Notify resident'),
                ),
              ],
            ),
          ) ??
          '';
      controller.dispose();
      if (reason.isEmpty) return;
    }

    try {
      final result = await ApiService.post(
        '/api/visits/requests/${visit.requestId}/dates/${visit.date}/alternative/cancel',
        body: {
          'provider_user_id': providerUserId,
          'available': available,
          'reason': reason,
        },
      );
      if (!mounted) return;
      _showMessage(result['message']?.toString() ?? 'Assignment updated.');
      await loadVisits();
    } catch (error) {
      if (mounted) _showMessage('Could not update this date: $error');
    }
  }

  bool _canStart(ProviderVisitModel visit) {
    final todayStr = serverTodayDate ?? _formatDate(AppClockService.instance.now);
    final isToday = (visit.date == todayStr) ||
        (visit.date == _formatDate(AppClockService.instance.now)) ||
        (isFilteringByDate && visit.date == _serviceDate && _serviceDate == todayStr);
    if (!isToday) {
      return false;
    }
    if (visit.status == 'In Progress' ||
        visit.status == 'Stopped' ||
        visit.status == 'Arrived' ||
        visit.status == 'Completed' ||
        visit.status == 'Unable' ||
        visit.status == 'Cancelled') {
      return false;
    }
    return true;
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
        title: Text(
          'My Visits - ${widget.serviceType}',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: Column(
        children: [
          // View Switcher: Today's Schedule vs This Week
          Container(
            margin: const EdgeInsets.fromLTRB(16, 10, 16, 6),
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: const Color(0xFFE2E8F0),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () {
                      if (_selectedMainView != 'today') {
                        setState(() => _selectedMainView = 'today');
                      }
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      decoration: BoxDecoration(
                        color: _selectedMainView == 'today'
                            ? Colors.white
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                        boxShadow: _selectedMainView == 'today'
                            ? [
                                BoxShadow(
                                  color: Colors.black.withOpacity(0.06),
                                  blurRadius: 4,
                                  offset: const Offset(0, 2),
                                )
                              ]
                            : null,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        "Today's Schedule",
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: _selectedMainView == 'today'
                              ? FontWeight.bold
                              : FontWeight.w600,
                          color: _selectedMainView == 'today'
                              ? Colors.blue.shade800
                              : const Color(0xFF64748B),
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: InkWell(
                    onTap: () {
                      if (_selectedMainView != 'weekly') {
                        setState(() => _selectedMainView = 'weekly');
                        if (weeklyCustomers.isEmpty) {
                          loadWeeklyOverview();
                        }
                      }
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      decoration: BoxDecoration(
                        color: _selectedMainView == 'weekly'
                            ? Colors.white
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                        boxShadow: _selectedMainView == 'weekly'
                            ? [
                                BoxShadow(
                                  color: Colors.black.withOpacity(0.06),
                                  blurRadius: 4,
                                  offset: const Offset(0, 2),
                                )
                              ]
                            : null,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        "This Week",
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: _selectedMainView == 'weekly'
                              ? FontWeight.bold
                              : FontWeight.w600,
                          color: _selectedMainView == 'weekly'
                              ? Colors.blue.shade800
                              : const Color(0xFF64748B),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          if (_selectedMainView == 'weekly')
            Expanded(
              child: _buildWeeklyOverview(),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: SizedBox(
                width: double.infinity,
                height: 44,
                child: ElevatedButton.icon(
                  onPressed: _openCoServiceProviderScreen,
                  icon: const Icon(Icons.people_outline),
                  label: const Text('Co-Service Provider'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.orange,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
            ),
            // Date header / selector row
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          serverWeekday != null && serverWeekday!.isNotEmpty
                              ? '$serverWeekday, ${serverTodayDate ?? _serviceDate}'
                              : 'Date: ${serverTodayDate ?? _serviceDate}',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: Colors.blue.shade900,
                          ),
                        ),
                        Text(
                          '${visits.length} Total Deliveries',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      if (_formatDate(selectedDate) != _formatDate(AppClockService.instance.now)) ...[
                        OutlinedButton(
                          onPressed: _goToToday,
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            foregroundColor: Colors.blue.shade700,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          child: const Text('Today', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                        const SizedBox(width: 8),
                      ],
                      OutlinedButton.icon(
                        onPressed: _chooseDate,
                        icon: const Icon(Icons.calendar_today, size: 14),
                        label: const Text('Change Date', style: TextStyle(fontSize: 12)),
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            // Shift Filters (Morning, Afternoon, Evening)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  _buildFilterChip("All", "All", visits.length),
                  const SizedBox(width: 8),
                  _buildFilterChip("Morning", "Morning", visits.where((v) => (v.shift ?? '').trim().toLowerCase() == 'morning' || (v.shift ?? '').trim().isEmpty).length),
                  const SizedBox(width: 8),
                  _buildFilterChip("Afternoon", "Afternoon", visits.where((v) => (v.shift ?? '').trim().toLowerCase() == 'afternoon').length),
                  const SizedBox(width: 8),
                  _buildFilterChip("Evening", "Evening", visits.where((v) => (v.shift ?? '').trim().toLowerCase() == 'evening').length),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : visits.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.event_busy, size: 60, color: Colors.grey[400]),
                            const SizedBox(height: 12),
                            Text(
                              'No deliveries scheduled for $_serviceDate.',
                              style: const TextStyle(fontSize: 16, color: Colors.grey, fontWeight: FontWeight.w500),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: loadVisits,
                      child: _buildShiftWiseVisitsList(),
                    ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildWeeklyOverview() {
    if (isLoadingWeekly) {
      return const Center(child: CircularProgressIndicator());
    }

    if (weeklyCustomers.isEmpty) {
      return RefreshIndicator(
        onRefresh: loadWeeklyOverview,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(height: MediaQuery.of(context).size.height * 0.2),
            Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.calendar_month_outlined, size: 54, color: Colors.grey.shade400),
                  const SizedBox(height: 12),
                  const Text(
                    "No customer subscriptions for this week.",
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.black87),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: loadWeeklyOverview,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        itemCount: weeklyCustomers.length,
        itemBuilder: (context, index) {
          final customer = weeklyCustomers[index];
          return _buildWeeklyCustomerCard(customer);
        },
      ),
    );
  }

  Widget _buildWeeklyCustomerCard(Map<String, dynamic> customer) {
    final customerName = customer['customer_name']?.toString() ?? 'Customer';
    final houseName = customer['house_name']?.toString() ?? '';
    final area = customer['area']?.toString() ?? '';
    final locationText = [houseName, area].where((s) => s.isNotEmpty).join(', ');

    final rawServices = customer['services'];
    final List<Map<String, dynamic>> services = rawServices is List
        ? rawServices.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : [];

    final rawExtras = customer['extra_items'];
    final List<Map<String, dynamic>> extras = rawExtras is List
        ? rawExtras.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : [];

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0), width: 1.1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.03),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Customer Header Row
            Row(
              children: [
                ProfileAvatar(
                  imageUrl: (customer['resident_image'] ?? customer['user_image'])
                      ?.toString(),
                  name: customerName,
                  radius: 18,
                  backgroundColor: Colors.blue.shade100,
                  foregroundColor: Colors.blue.shade900,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Customer: $customerName',
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                      if (locationText.isNotEmpty)
                        Text(
                          locationText,
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            const Divider(height: 1, color: Color(0xFFE2E8F0)),
            const SizedBox(height: 10),

            // Regular Services
            ...services.map((s) {
              final sName = ProviderVisits.resolveWeeklyServiceName(s);
              final rawDays = s['delivery_days'];
              final daysStr = rawDays is List ? rawDays.join(', ') : (rawDays?.toString() ?? 'Daily');
              final shift = s['shift']?.toString() ?? '';
              final qty = s['quantity']?.toString() ?? '';

              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(Icons.check_circle_outline, size: 16, color: Colors.blue.shade700),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                '$sName:',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13.5,
                                  color: Color(0xFF1E293B),
                                ),
                              ),
                              Text(
                                daysStr,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.blue.shade900,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Service: $sName',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.grey.shade800,
                            ),
                          ),
                          if (shift.isNotEmpty || qty.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Builder(
                              builder: (context) {
                                final rawDayQtys = s['day_quantities'];
                                final dqList = rawDayQtys is List
                                    ? rawDayQtys
                                        .whereType<Map>()
                                        .map((e) => Map<String, dynamic>.from(e))
                                        .toList()
                                    : <Map<String, dynamic>>[];
                                final distinctQtys = dqList
                                    .map((e) =>
                                        (e['quantity'] ?? '').toString().trim())
                                    .where((q) => q.isNotEmpty)
                                    .toSet();
                                if (distinctQtys.length > 1) {
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (shift.isNotEmpty)
                                        Text(
                                          'Shift: $shift',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: Colors.grey.shade600,
                                          ),
                                        ),
                                      const SizedBox(height: 2),
                                      for (final dq in dqList)
                                        Text(
                                          '${dq['day']} → ${dq['quantity']}',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            color: Colors.blueGrey.shade800,
                                          ),
                                        ),
                                    ],
                                  );
                                }
                                return Text(
                                  [
                                    if (shift.isNotEmpty) 'Shift: $shift',
                                    if (qty.isNotEmpty) 'Qty: $qty',
                                  ].join(' • '),
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.grey.shade600,
                                  ),
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }),

            // Extra Items (if any)
            if (extras.isNotEmpty) ...[
              const SizedBox(height: 4),
              ...extras.map((ex) {
                final exName = ex['item_name'] ?? 'Extra Item';
                final rawDays = ex['delivery_days'];
                final daysStr = rawDays is List ? rawDays.join(', ') : (rawDays?.toString() ?? 'Scheduled Days');
                final qty = ex['quantity']?.toString() ?? '';
                final shift = ex['shift']?.toString() ?? '';

                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(Icons.add_circle_outline, size: 16, color: Colors.orange.shade700),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  '$exName:',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13.5,
                                    color: Colors.orange.shade900,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    daysStr,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.orange.shade800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              [
                                'Extra Item',
                                if (shift.isNotEmpty) 'Shift: $shift',
                                if (qty.isNotEmpty) 'Qty: $qty',
                              ].join(' • '),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.orange.shade900,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFilterChip(String key, String label, int count) {
    final isSelected = selectedShiftFilter == key;
    return Expanded(
      child: InkWell(
        onTap: () {
          setState(() {
            selectedShiftFilter = key;
          });
        },
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isSelected ? Colors.blue.shade700 : Colors.white,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isSelected ? Colors.blue.shade700 : Colors.grey.shade300,
              width: 1.2,
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            "$label ($count)",
            style: TextStyle(
              fontSize: 12,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
              color: isSelected ? Colors.white : Colors.black87,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildShiftWiseVisitsList() {
    final morningVisits = visits
        .where((v) => (v.shift ?? '').trim().toLowerCase() == 'morning' || (v.shift ?? '').trim().isEmpty)
        .toList();
    final afternoonVisits = visits
        .where((v) => (v.shift ?? '').trim().toLowerCase() == 'afternoon')
        .toList();
    final eveningVisits = visits
        .where((v) => (v.shift ?? '').trim().toLowerCase() == 'evening')
        .toList();

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      children: [
        // 1. Morning Deliveries Section
        if (selectedShiftFilter == "All" || selectedShiftFilter == "Morning") ...[
          _buildShiftSection(
            title: "Morning Deliveries",
            count: morningVisits.length,
            icon: Icons.wb_sunny_rounded,
            iconColor: Colors.orange.shade700,
            backgroundColor: Colors.amber.shade50,
            borderColor: Colors.amber.shade300,
            visitsList: morningVisits,
            isExpanded: true,
            onToggle: () {},
          ),
          const SizedBox(height: 16),
        ],

        // 2. Afternoon Deliveries Section
        if (selectedShiftFilter == "All" || selectedShiftFilter == "Afternoon") ...[
          _buildShiftSection(
            title: "Afternoon Deliveries",
            count: afternoonVisits.length,
            icon: Icons.wb_cloudy_rounded,
            iconColor: Colors.blue.shade700,
            backgroundColor: Colors.blue.shade50,
            borderColor: Colors.blue.shade200,
            visitsList: afternoonVisits,
            isExpanded: true,
            onToggle: () {},
          ),
          const SizedBox(height: 16),
        ],

        // 3. Evening Deliveries Section
        if (selectedShiftFilter == "All" || selectedShiftFilter == "Evening") ...[
          _buildShiftSection(
            title: "Evening Deliveries",
            count: eveningVisits.length,
            icon: Icons.nights_stay_rounded,
            iconColor: Colors.indigo.shade700,
            backgroundColor: Colors.indigo.shade50,
            borderColor: Colors.indigo.shade200,
            visitsList: eveningVisits,
            isExpanded: true,
            onToggle: () {},
          ),
        ],
      ],
    );
  }

  Widget _buildShiftSection({
    required String title,
    required int count,
    required IconData icon,
    required Color iconColor,
    required Color backgroundColor,
    required Color borderColor,
    required List<ProviderVisitModel> visitsList,
    required bool isExpanded,
    required VoidCallback onToggle,
  }) {
    final customerWord = count == 1 ? "Customer" : "Customers";

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.03),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Section Header with Tap to Expand / Collapse
          InkWell(
            onTap: onToggle,
            borderRadius: BorderRadius.vertical(
              top: const Radius.circular(13),
              bottom: isExpanded ? Radius.zero : const Radius.circular(13),
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: backgroundColor,
                borderRadius: BorderRadius.vertical(
                  top: const Radius.circular(13),
                  bottom: isExpanded ? Radius.zero : const Radius.circular(13),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, color: iconColor, size: 20),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      "$title — $count $customerWord",
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                  ),
                  Icon(
                    isExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                    color: Colors.grey.shade700,
                    size: 22,
                  ),
                ],
              ),
            ),
          ),

          // Section Content
          if (isExpanded)
            Padding(
              padding: const EdgeInsets.all(12),
              child: visitsList.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Center(
                        child: Text(
                          "No customers scheduled for this shift",
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.grey.shade600,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: visitsList.map((visit) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _visitCard(visit),
                        );
                      }).toList(),
                    ),
            ),
        ],
      ),
    );
  }

  String? _cantStartReason(ProviderVisitModel visit) {
    final todayStr = serverTodayDate ?? _formatDate(AppClockService.instance.now);
    final isToday = (visit.date == todayStr) ||
        (visit.date == _formatDate(AppClockService.instance.now)) ||
        (isFilteringByDate && visit.date == _serviceDate && _serviceDate == todayStr);
    if (!isToday) {
      return 'Scheduled for future date (' + visit.date + ')';
    }
    return 'Not eligible to start yet';
  }

  Widget _visitCard(ProviderVisitModel visit) {
    return ProviderVisitCard(
      visit: visit,
      onStartVisit: () => _updateVisit(visit, 'In Progress'),
      onStop: () => _stopVisit(visit),
      onResume: () => _updateVisit(visit, 'In Progress'),
      onUnable: () => _unableToVisit(visit),
      onArrived: () => _verifyArrival(visit),
      onComplete: () => _updateVisit(visit, 'Completed'),
      onTakeBack: () => _changeAlternativeAssignment(visit, available: true),
      onNeither: () => _changeAlternativeAssignment(visit, available: false),
      onArrangeAlternative: () => _arrangeAlternativeForVisit(visit),
      canStart: _canStart(visit),
      cantStartReason: _cantStartReason(visit),
    );
  }

  Future<void> _arrangeAlternativeForVisit(ProviderVisitModel visit) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => AlternativeServiceScreen(
          role: 'PROVIDER',
          serviceRequestId: visit.requestId,
          serviceDate: visit.date,
          serviceName: visit.service,
        ),
      ),
    );
    if (mounted) {
      await loadVisits();
    }
  }
}
