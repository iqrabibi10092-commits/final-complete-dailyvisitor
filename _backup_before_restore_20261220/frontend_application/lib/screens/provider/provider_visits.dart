import 'package:flutter/material.dart';

import '../../models/provider_visit_model.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../../services/provider_tracking_service.dart';
import '../../services/provider_visit_grouper.dart';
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
                            Text(
                              [if (shift.isNotEmpty) 'Shift: $shift', if (qty.isNotEmpty) 'Qty: $qty'].join(' • '),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.grey.shade600,
                              ),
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
    final uniqueCount = ProviderVisitGrouper.countUniqueCustomers(visitsList);
    final groupedVisits = ProviderVisitGrouper.groupCompatibleVisits(visitsList);
    final customerWord = uniqueCount == 1 ? "Customer" : "Customers";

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
                      "$title — $uniqueCount $customerWord",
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
                      children: groupedVisits.map((group) {
                        if (!group.isGrouped) {
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _visitCard(group.primaryVisit),
                          );
                        }
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _buildGroupedVisitCard(group),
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

  bool _isUpdatingGroupAction = false;

  String _normalizeGroupActionState(ProviderVisitModel v) {
    final s = v.status.trim();
    if (s == 'Overdue' || s == 'Scheduled' || s.isEmpty) {
      return 'Pending';
    }
    return s;
  }

  Future<dynamic> _postGroupApi(
    String endpoint,
    Map<String, dynamic> body,
  ) {
    final poster = widget.apiPost ??
        (String e, {Map<String, dynamic>? body}) =>
            ApiService.post(e, body: body);
    return poster(endpoint, body: body);
  }

  Future<void> _updateVisitGroup(
    ProviderVisitGroup group,
    String status, {
    String? reason,
  }) async {
    if (_isUpdatingGroupAction) return;
    final providerId = currentUser?.userId;
    if (providerId == null) {
      _showMessage('Your provider account could not be identified.');
      return;
    }
    final targets = group.unfinishedVisits;
    if (targets.isEmpty) return;

    _isUpdatingGroupAction = true;
    try {
      final res = await _postGroupApi('/api/visits/group/status', {
        'provider_user_id': providerId,
        'status': status,
        'reason': reason,
        'targets': targets
            .map((v) => {'request_id': v.requestId, 'date': v.date})
            .toList(),
      });
      if (!mounted) return;
      if (res is Map && res['success'] == false) {
        _showMessage((res['message'] ?? 'Failed to update grouped visit.').toString());
        return;
      }
      if (status == 'In Progress') {
        final primary = targets.first;
        ProviderTrackingService.instance.startTrackingForProvider(providerId);
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => ProviderIAmHereScreen(
              targetResidentId: ProviderVisitGrouper.actualRecipientId(primary),
              targetRequestId: primary.requestId,
              targetServiceName: targets.map((t) => t.service).toSet().join(' + '),
              targetDate: primary.date,
              autoStartSimulation: true,
            ),
          ),
        );
        if (!mounted) return;
      } else {
        _showMessage(
          status == 'Completed'
              ? 'All ${targets.length} deliveries marked completed — awaiting resident confirmation.'
              : 'Updated ${targets.length} deliveries to $status.',
        );
      }
      await loadVisits();
    } catch (e) {
      if (!mounted) return;
      _showMessage('Failed to update grouped visit: $e');
    } finally {
      _isUpdatingGroupAction = false;
    }
  }

  Future<void> _verifyGroupArrival(ProviderVisitGroup group) async {
    if (_isUpdatingGroupAction) return;
    final providerId = currentUser?.userId;
    if (providerId == null) return;
    final targets = group.unfinishedVisits;
    if (targets.isEmpty) return;

    _isUpdatingGroupAction = true;
    try {
      final res = await _postGroupApi('/api/visits/group/arrive', {
        'provider_user_id': providerId,
        'targets': targets
            .map((v) => {'request_id': v.requestId, 'date': v.date})
            .toList(),
      });
      if (!mounted) return;
      if (res is Map && res['success'] == false) {
        _showMessage((res['message'] ?? 'Failed to mark arrival.').toString());
        return;
      }
      _showMessage('Arrival marked for ${targets.length} deliveries.');
      await loadVisits();
    } catch (e) {
      if (!mounted) return;
      _showMessage('Failed to mark arrival: $e');
    } finally {
      _isUpdatingGroupAction = false;
    }
  }

  Future<void> _includeVisitInGroup(
    ProviderVisitModel remaining,
    ProviderVisitGroup group,
  ) async {
    if (_isUpdatingGroupAction) return;
    final providerId = currentUser?.userId;
    if (providerId == null) return;
    if (!_canStart(remaining)) {
      _showMessage(_cantStartReason(remaining) ?? 'Not eligible to start yet.');
      return;
    }
    final label = remaining.isExtra ? 'Extra' : 'Regular';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Include $label in This Visit?'),
        content: Text(
          'This will start the $label delivery (${remaining.service}'
          '${remaining.quantity.isNotEmpty ? ' • Qty: ${remaining.quantity}' : ''}) '
          'and mark it In Progress along with this visit.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.blue,
              foregroundColor: Colors.white,
            ),
            child: Text('Include $label'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    _isUpdatingGroupAction = true;
    try {
      await _postGroupApi('/api/visits/group/status', {
        'provider_user_id': providerId,
        'status': 'In Progress',
        'targets': [
          {'request_id': remaining.requestId, 'date': remaining.date},
        ],
      });
      if (!mounted) return;
      _showMessage('$label delivery included and marked In Progress.');
      await loadVisits();
    } catch (e) {
      if (!mounted) return;
      _showMessage('Failed to include $label delivery: $e');
    } finally {
      _isUpdatingGroupAction = false;
    }
  }

  Widget _buildGroupedVisitCard(ProviderVisitGroup group) {
    final unfinished = group.unfinishedVisits;
    final primary = unfinished.isNotEmpty ? unfinished.first : group.primaryVisit;
    final distinctTimes = group.visits
        .map((v) => v.deliveryWindowDisplay.trim())
        .where((t) => t.isNotEmpty)
        .toSet();
    final sharedTime = distinctTimes.length == 1 ? distinctTimes.first : null;
    final allStatuses = group.visits.map((v) => v.status).toSet();
    final commonStatus = allStatuses.length == 1 ? allStatuses.first : null;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.blue.shade200, width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ProfileAvatar(
                imageUrl: primary.residentImage,
                name: group.displayName,
                radius: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      group.displayName,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    Text(
                      group.addressLabel,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.blue.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.blue.shade200),
                    ),
                    child: Text(
                      '${group.visits.length} Deliveries',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Colors.blue.shade800,
                      ),
                    ),
                  ),
                  if (commonStatus != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      commonStatus,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        color: commonStatus == 'Completed'
                            ? Colors.green.shade700
                            : Colors.indigo.shade700,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
          const Divider(height: 16),
          if (sharedTime != null) ...[
            Row(
              children: [
                Icon(Icons.schedule, size: 14, color: Colors.blueGrey.shade600),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Delivery time: $sharedTime',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.blueGrey.shade800,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
          ],
          for (final v in group.visits)
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: v.isExtra ? Colors.orange.shade50 : Colors.blue.shade50,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(
                        color: v.isExtra ? Colors.orange.shade200 : Colors.blue.shade200,
                      ),
                    ),
                    child: Text(
                      v.isExtra ? 'Extra' : 'Regular',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        color: v.isExtra
                            ? Colors.deepOrange.shade800
                            : Colors.blue.shade800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      sharedTime != null
                          ? '${v.service}${v.quantity.isNotEmpty ? ' • Qty: ${v.quantity}' : ''}'
                          : '${v.service}${v.quantity.isNotEmpty ? ' • Qty: ${v.quantity}' : ''} • ${v.deliveryWindowDisplay}',
                      style: const TextStyle(fontSize: 12.5, color: Color(0xFF1E293B)),
                    ),
                  ),
                  if (allStatuses.length > 1)
                    Text(
                      v.status,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Colors.blueGrey.shade700,
                      ),
                    ),
                ],
              ),
            ),
          if (!group.allCompleted) ...[
            const SizedBox(height: 8),
            Builder(
              builder: (context) {
                final actionStates =
                    unfinished.map(_normalizeGroupActionState).toSet();
                if (actionStates.length > 1) {
                  final inProgressItems = unfinished
                      .where((v) => _normalizeGroupActionState(v) == 'In Progress')
                      .toList();
                  final eligiblePendingItems = unfinished
                      .where((v) =>
                          _normalizeGroupActionState(v) == 'Pending' &&
                          _canStart(v))
                      .toList();
                  final canInclude = inProgressItems.isNotEmpty &&
                      eligiblePendingItems.isNotEmpty;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (canInclude)
                        for (final pending in eligiblePendingItems)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: ElevatedButton.icon(
                              onPressed: () => _includeVisitInGroup(pending, group),
                              icon: const Icon(Icons.playlist_add_check, size: 17),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.blue,
                                foregroundColor: Colors.white,
                                minimumSize: const Size.fromHeight(36),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              label: Text(
                                'Include ${pending.isExtra ? 'Extra' : 'Regular'} in This Visit',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                      for (final v in unfinished)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                '${v.isExtra ? 'Extra' : 'Regular'} (${v.status}):',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.blueGrey.shade800,
                                ),
                              ),
                              if (v.isInProgress) ...[
                                OutlinedButton(
                                  onPressed: () => _verifyArrival(v),
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  child: const Text('I Am Arrived', style: TextStyle(fontSize: 11)),
                                ),
                                OutlinedButton(
                                  onPressed: () => _stopVisit(v),
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  child: const Text('Stop', style: TextStyle(fontSize: 11)),
                                ),
                              ] else if (v.isArrived)
                                OutlinedButton(
                                  onPressed: () => _updateVisit(v, 'Completed'),
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  child: const Text('Complete', style: TextStyle(fontSize: 11)),
                                )
                              else if (v.isStopped)
                                OutlinedButton(
                                  onPressed: () => _updateVisit(v, 'In Progress'),
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  child: const Text('Resume', style: TextStyle(fontSize: 11)),
                                ),
                              if (!v.isCompleted && v.status != 'Unable')
                                OutlinedButton(
                                  onPressed: () => _unableToVisit(v),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.red.shade700,
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  child: const Text('Unable', style: TextStyle(fontSize: 11)),
                                ),
                            ],
                          ),
                        ),
                    ],
                  );
                }

                final sharedState = actionStates.first;
                Future<void> handleGroupStop() async {
                  final reason = await TextInputDialog.show(
                    context: context,
                    title: 'Stop Delivery Temporarily',
                    labelText: 'Why is the delivery stopped?',
                    hintText: 'Example: Bike puncture / Traffic',
                    confirmText: 'Stop Delivery',
                    confirmColor: Colors.orange,
                    maxLines: 3,
                  );
                  if (reason == null || reason.isEmpty) return;
                  await ProviderTrackingService.instance.stopTracking(keepSession: true);
                  await _updateVisitGroup(group, 'Stopped', reason: reason);
                }

                Future<void> handleGroupUnable() async {
                  final reason = await TextInputDialog.show(
                    context: context,
                    title: 'Unable to Visit',
                    labelText: "Why can't you provide the service?",
                    hintText: 'Example: Bike problem / Emergency',
                    confirmText: 'Confirm',
                    confirmColor: Colors.red,
                    maxLines: 3,
                  );
                  if (reason == null || reason.isEmpty) return;
                  await _updateVisitGroup(group, 'Unable', reason: reason);
                }

                if (sharedState == 'Arrived') {
                  return Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: ElevatedButton.icon(
                          onPressed: () => _updateVisitGroup(group, 'Completed'),
                          icon: const Icon(Icons.check_circle_outline, size: 16),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.green,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(36),
                          ),
                          label: const Text('Complete Delivery', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: ElevatedButton(
                          onPressed: handleGroupUnable,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.red,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(36),
                          ),
                          child: const Text('Unable', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                      ),
                    ],
                  );
                }
                if (sharedState == 'In Progress') {
                  return Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: ElevatedButton.icon(
                          onPressed: () => _verifyGroupArrival(group),
                          icon: const Icon(Icons.near_me, size: 15),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.indigo,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(36),
                          ),
                          label: const Text('I Am Arrived', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        flex: 2,
                        child: ElevatedButton(
                          onPressed: handleGroupStop,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.orange.shade700,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(36),
                          ),
                          child: const Text('Stop', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        flex: 2,
                        child: ElevatedButton(
                          onPressed: handleGroupUnable,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.red,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(36),
                          ),
                          child: const Text('Unable', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                      ),
                    ],
                  );
                }
                if (sharedState == 'Stopped') {
                  return Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: ElevatedButton(
                          onPressed: () => _updateVisitGroup(group, 'In Progress'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.blue.shade700,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(36),
                          ),
                          child: const Text('Resume Delivery', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: ElevatedButton(
                          onPressed: handleGroupUnable,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.red,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(36),
                          ),
                          child: const Text('Unable', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(
                      child: ElevatedButton(
                        onPressed: _canStart(primary)
                            ? () => _updateVisitGroup(group, 'In Progress')
                            : null,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.blue,
                          foregroundColor: Colors.white,
                          minimumSize: const Size.fromHeight(36),
                        ),
                        child: const Text('Start Visit', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: handleGroupUnable,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.red,
                          side: BorderSide(color: Colors.red.shade300),
                          minimumSize: const Size.fromHeight(36),
                        ),
                        child: const Text('Unable', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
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
