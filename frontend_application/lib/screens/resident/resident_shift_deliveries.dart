import 'package:flutter/material.dart';
import '../../services/api_service.dart';
import '../../services/global.dart';
import '../../services/service_schedule_helper.dart';
import '../../widgets/profile_avatar.dart';
import 'resident_service_details.dart';

typedef ResidentShiftDeliveriesApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});

class ResidentShiftDeliveriesScreen extends StatefulWidget {
  final String shift; // 'Morning', 'Afternoon', 'Evening', or 'All'
  final String title;
  final String? dateFormatted;
  final String? address;
  final List<Map<String, dynamic>> services;
  final List<Map<String, dynamic>>? allTodayServices;
  final List<Map<String, dynamic>>? allServices;
  final String initialView; // 'today' or 'weekly'
  final Future<void> Function()? onRefresh;
  final ResidentShiftDeliveriesApiGet? apiGet;

  const ResidentShiftDeliveriesScreen({
    super.key,
    required this.shift,
    required this.title,
    this.dateFormatted,
    this.address,
    required this.services,
    this.allTodayServices,
    this.allServices,
    this.initialView = 'today',
    this.onRefresh,
    this.apiGet,
  });

  @override
  State<ResidentShiftDeliveriesScreen> createState() =>
      _ResidentShiftDeliveriesScreenState();
}

class _ResidentShiftDeliveriesScreenState
    extends State<ResidentShiftDeliveriesScreen> {
  late String _currentShift;
  late String _selectedMainView; // 'today' or 'weekly'
  late List<Map<String, dynamic>> _allDeliveries;
  List<Map<String, dynamic>> _weeklySubscriptions = [];
  bool _isLoading = false;
  bool _isLoadingWeekly = false;

  @override
  void initState() {
    super.initState();
    _currentShift = widget.shift;
    _selectedMainView = widget.initialView;
    _allDeliveries = widget.allTodayServices != null &&
            widget.allTodayServices!.isNotEmpty
        ? List<Map<String, dynamic>>.from(widget.allTodayServices!)
        : List<Map<String, dynamic>>.from(widget.services);

    if (widget.allServices != null && widget.allServices!.isNotEmpty) {
      _weeklySubscriptions = widget.allServices!
          .where((s) => ServiceScheduleHelper.isServiceEntryActive(s))
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } else {
      loadWeeklyOverview();
    }
  }

  Future<void> loadWeeklyOverview() async {
    final userId = currentUser?.userId;
    if (userId == null) return;

    if (mounted) setState(() => _isLoadingWeekly = true);
    try {
      final getter = widget.apiGet ?? ApiService.get;
      final result = await getter('/api/resident/services/$userId');
      final data = result['services'];
      if (data is List && mounted) {
        final parsed = data
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .where((s) => ServiceScheduleHelper.isServiceEntryActive(s))
            .toList();
        setState(() {
          _weeklySubscriptions = parsed;
          _isLoadingWeekly = false;
        });
      } else {
        if (mounted) setState(() => _isLoadingWeekly = false);
      }
    } catch (_) {
      if (mounted) setState(() => _isLoadingWeekly = false);
    }
  }

  List<Map<String, dynamic>> get _filteredDeliveries {
    if (_currentShift == "All") {
      return _allDeliveries;
    }
    return _allDeliveries.where((item) {
      final itemShift = (item['shift'] ?? '').toString().trim().toLowerCase();
      final target = _currentShift.trim().toLowerCase();
      if (target == 'morning') {
        return itemShift == 'morning' || itemShift.isEmpty;
      }
      return itemShift == target;
    }).toList();
  }

  Future<void> _handleRefresh() async {
    if (widget.onRefresh != null) {
      setState(() => _isLoading = true);
      await widget.onRefresh!();
      if (mounted) {
        setState(() => _isLoading = false);
      }
      return;
    }

    final userId = currentUser?.userId;
    if (userId == null) return;

    setState(() => _isLoading = true);
    try {
      final getter = widget.apiGet ?? ApiService.get;
      final result = await getter('/api/resident/services/$userId');
      final data = result['services'];
      if (data is List && mounted) {
        final parsed = data
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        final occurrences = ServiceScheduleHelper.getTodayOccurrences(parsed);
        setState(() {
          _allDeliveries = occurrences;
          _isLoading = false;
        });
      } else {
        if (mounted) setState(() => _isLoading = false);
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  String _getScreenTitle() {
    if (_currentShift == "All") {
      return "Today's Deliveries";
    }
    return "$_currentShift Deliveries";
  }

  @override
  Widget build(BuildContext context) {
    final deliveries = _filteredDeliveries;
    final title = _selectedMainView == 'weekly'
        ? "Weekly Deliveries"
        : _getScreenTitle();
    final count = _selectedMainView == 'weekly'
        ? _weeklySubscriptions.length
        : deliveries.length;

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: Text(
          "$title ($count)",
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
        elevation: 1,
      ),
      body: Column(
        children: [
          // View Switcher: Today's Schedule vs Weekly Deliveries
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
                        if (_weeklySubscriptions.isEmpty) {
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
                        "Weekly Deliveries",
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
            // Subheader: Date and Shift selector chips
            _buildSubheader(),

            // Deliveries List
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : RefreshIndicator(
                      onRefresh: _handleRefresh,
                      child: deliveries.isEmpty
                          ? _buildEmptyState()
                          : ListView.builder(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                              itemCount: deliveries.length,
                              itemBuilder: (context, index) {
                                return _buildDeliveryCard(deliveries[index]);
                              },
                            ),
                    ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildWeeklyOverview() {
    if (_isLoadingWeekly) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_weeklySubscriptions.isEmpty) {
      return RefreshIndicator(
        onRefresh: loadWeeklyOverview,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(height: MediaQuery.of(context).size.height * 0.15),
            Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: Colors.blue.shade50,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.calendar_month_outlined,
                      size: 54,
                      color: Colors.blue.shade300,
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    "No active subscriptions for this week",
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF1E293B),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Text(
                      "Your weekly delivery plan will appear here once your subscriptions are active.",
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey.shade600,
                      ),
                    ),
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
        itemCount: _weeklySubscriptions.length,
        itemBuilder: (context, index) {
          final sub = _weeklySubscriptions[index];
          return _buildWeeklySubscriptionCard(sub);
        },
      ),
    );
  }

  Widget _buildWeeklySubscriptionCard(Map<String, dynamic> sub) {
    final serviceName = (sub['service_name'] ?? 'Service').toString();
    final subserviceName = (sub['subservice_name'] ?? '').toString();
    final displayName = subserviceName.isNotEmpty ? subserviceName : serviceName;
    final providerName = (sub['provider_name'] ?? 'Provider').toString();
    final themeColor = ServiceScheduleHelper.getServiceColor(serviceName);
    final iconData = ServiceScheduleHelper.getServiceIcon(serviceName);

    final deliveryDays = ServiceScheduleHelper.getDeliveryDays(sub);
    final deliveryDaysStr = deliveryDays.join(', ');
    final shiftStr = ServiceScheduleHelper.getDeliveryShifts(sub);
    final quantityStr = ServiceScheduleHelper.getDeliveryQuantity(sub);
    final extras = ServiceScheduleHelper.getExtraItems(sub, deliveryDays);
    final isShared = sub['is_shared_service'] == true ||
        (sub['request_kind']?.toString().toLowerCase() == 'shared');
    final sharedByName = (sub['shared_by_name'] ?? '').toString().trim();
    final addressStr = (sub['address'] ?? '').toString().trim();

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ResidentServiceDetails(
                serviceName: serviceName,
                serviceData: sub,
                apiGet: widget.apiGet != null
                    ? (e, {headers, queryParameters}) =>
                        widget.apiGet!(e, queryParameters: queryParameters)
                    : null,
              ),
            ),
          ).then((_) {
            _handleRefresh();
            loadWeeklyOverview();
          });
        },
        borderRadius: BorderRadius.circular(14),
        child: Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(13),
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
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: themeColor.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(iconData, color: themeColor, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                displayName,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF0F172A),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFFDCFCE7),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: const Color(0xFF86EFAC)),
                              ),
                              child: const Text(
                                'Active',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF15803D),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            ProfileAvatar(
                              imageUrl: sub['provider_image']?.toString(),
                              name: providerName,
                              radius: 10,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Provider: $providerName',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Colors.grey.shade700,
                                  fontWeight: FontWeight.w500,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        if (isShared) ...[
                          const SizedBox(height: 5),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFFE0F2F1),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: const Color(0xFF80CBC4)),
                            ),
                            child: Text(
                              sharedByName.isNotEmpty ? 'Shared by $sharedByName' : 'Shared Service',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF00695C),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Icon(
                      Icons.chevron_right_rounded,
                      color: Colors.grey.shade400,
                      size: 20,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Divider(height: 1, color: Color(0xFFF1F5F9)),
              const SizedBox(height: 9),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.blue.shade50.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.blue.shade100),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Weekly Schedule (Day & Quantity)',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        color: Colors.blue.shade800,
                      ),
                    ),
                    const SizedBox(height: 5),
                    ...ServiceScheduleHelper.getAllWeekdayQuantities(sub).map((dq) {
                      final isSched = dq['is_scheduled'] == true;
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              dq['day'].toString(),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight:
                                    isSched ? FontWeight.w600 : FontWeight.w400,
                                color: isSched
                                    ? const Color(0xFF0F172A)
                                    : Colors.grey.shade500,
                              ),
                            ),
                            Text(
                              dq['quantity'].toString(),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight:
                                    isSched ? FontWeight.bold : FontWeight.w400,
                                color: isSched
                                    ? Colors.blue.shade800
                                    : Colors.grey.shade500,
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],
                ),
              ),
              if (shiftStr.isNotEmpty ||
                  ServiceScheduleHelper.formatTimeWindow(sub).isNotEmpty) ...[
                const SizedBox(height: 7),
                Builder(builder: (_) {
                  final tw = ServiceScheduleHelper.formatTimeWindow(sub);
                  final label = tw.isNotEmpty
                      ? (shiftStr.isNotEmpty &&
                              !tw.toLowerCase().contains(shiftStr.toLowerCase())
                          ? '$tw ($shiftStr)'
                          : tw)
                      : shiftStr;
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.blue.shade50,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.blue.shade100),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.schedule_rounded, size: 13, color: Colors.blue.shade700),
                        const SizedBox(width: 5),
                        Text(
                          'Delivery Time: $label',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.blue.shade900,
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
              if (extras.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF7ED),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFFFFEDD5)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.add_circle_outline_rounded, size: 14, color: Colors.orange.shade800),
                          const SizedBox(width: 5),
                          Text(
                            "Extra Items / Services",
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Colors.orange.shade900,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      ...extras.map((ex) {
                        final exName = (ex['item_name'] ?? 'Extra Item').toString();
                        final exQty = (ex['quantity'] ?? '').toString().trim();
                        final rawDays = ex['delivery_days'];
                        final exDaysStr = rawDays is List ? rawDays.join(', ') : deliveryDaysStr;

                        return Padding(
                          padding: const EdgeInsets.only(top: 3, bottom: 2),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                "• ",
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.orange.shade800,
                                ),
                              ),
                              Expanded(
                                child: Text.rich(
                                  TextSpan(
                                    text: exName,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF431407),
                                    ),
                                    children: [
                                      TextSpan(
                                        text: " — Days: $exDaysStr",
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w500,
                                          color: Colors.orange.shade900,
                                        ),
                                      ),
                                      if (exQty.isNotEmpty)
                                        TextSpan(
                                          text: " ($exQty)",
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.brown.shade700,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ],
              if (isShared && addressStr.isNotEmpty) ...[
                const SizedBox(height: 7),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.location_on_outlined,
                      size: 14,
                      color: Color(0xFF00796B),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        addressStr,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: Color(0xFF475569),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSubheader() {
    final dateDisplay = (widget.dateFormatted != null &&
            widget.dateFormatted!.isNotEmpty)
        ? widget.dateFormatted!
        : ServiceScheduleHelper.formatDisplayDate(ServiceScheduleHelper.getNow());

    return Container(
      width: double.infinity,
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Date & Delivery count
          Row(
            children: [
              Icon(Icons.calendar_today_rounded,
                  size: 15, color: Colors.blue.shade700),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  dateDisplay,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.blueGrey.shade800,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.blue.shade50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.blue.shade200),
                ),
                child: Text(
                  "${_filteredDeliveries.length} Scheduled",
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.bold,
                    color: Colors.blue.shade800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Shift Filter Chips Row
          Row(
            children: [
              _buildShiftChip("All", "All"),
              const SizedBox(width: 8),
              _buildShiftChip("Morning", "Morning"),
              const SizedBox(width: 8),
              _buildShiftChip("Afternoon", "Afternoon"),
              const SizedBox(width: 8),
              _buildShiftChip("Evening", "Evening"),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildShiftChip(String key, String label) {
    final isSelected = _currentShift == key;
    final int count;
    if (key == "All") {
      count = _allDeliveries.length;
    } else {
      count = _allDeliveries.where((item) {
        final itemShift = (item['shift'] ?? '').toString().trim().toLowerCase();
        final target = key.trim().toLowerCase();
        if (target == 'morning') {
          return itemShift == 'morning' || itemShift.isEmpty;
        }
        return itemShift == target;
      }).length;
    }

    return Expanded(
      child: InkWell(
        onTap: () {
          setState(() {
            _currentShift = key;
          });
        },
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6),
          decoration: BoxDecoration(
            color: isSelected ? Colors.blue.shade700 : const Color(0xFFF1F5F9),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isSelected ? Colors.blue.shade700 : const Color(0xFFE2E8F0),
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            "$label ($count)",
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
              color: isSelected ? Colors.white : const Color(0xFF334155),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        SizedBox(height: MediaQuery.of(context).size.height * 0.15),
        Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.blue.shade50,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.event_busy_rounded,
                  size: 54,
                  color: Colors.blue.shade300,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                "No $_currentShift Deliveries for Today",
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF1E293B),
                ),
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  "Active subscriptions scheduled for $_currentShift will appear here on their delivery day.",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    color: Colors.grey.shade600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDeliveryCard(Map<String, dynamic> item) {
    final serviceName = item['service_name'] ?? 'Service';
    final subserviceName = item['subservice_name'] ?? '';
    final providerName = item['provider_name'] ?? 'Provider';
    final timeWindow = (item['time_window'] ?? '').toString().trim();
    final quantity = (item['quantity'] ?? '').toString().trim();
    final isExtra = item['is_extra'] == true;
    final themeColor = ServiceScheduleHelper.getServiceColor(serviceName);
    final iconData = ServiceScheduleHelper.getServiceIcon(serviceName);
    final displayName =
        subserviceName.isNotEmpty ? subserviceName : serviceName;

    // Determine status text and colors
    final rawStatus = (item['delivery_status'] ?? item['status'] ?? 'Active')
        .toString()
        .trim();
    final statusText = ServiceScheduleHelper.normalizeStatus(rawStatus);

    Color statusBgColor = const Color(0xFFDCFCE7);
    Color statusTextColor = const Color(0xFF15803D);
    Color statusBorderColor = const Color(0xFF86EFAC);

    final statusLower = statusText.toLowerCase();
    if (statusLower == 'in progress') {
      statusBgColor = const Color(0xFFFFEDD5);
      statusTextColor = const Color(0xFFC2410C);
      statusBorderColor = const Color(0xFFFDBA74);
    } else if (statusLower == 'arrived') {
      statusBgColor = const Color(0xFFEDE9FE);
      statusTextColor = const Color(0xFF6D28D9);
      statusBorderColor = const Color(0xFFC4B5FD);
    } else if (statusLower == 'completed') {
      statusBgColor = const Color(0xFFDCFCE7);
      statusTextColor = const Color(0xFF15803D);
      statusBorderColor = const Color(0xFF86EFAC);
    } else if (statusLower == 'pending') {
      statusBgColor = const Color(0xFFFEF3C7);
      statusTextColor = const Color(0xFFB45309);
      statusBorderColor = const Color(0xFFFDE68A);
    }

    // Delivery address / area
    String shortAddress = (item['address'] ?? '').toString().trim();
    if (shortAddress.isEmpty && widget.address != null && widget.address!.isNotEmpty) {
      shortAddress = widget.address!;
    }
    if (shortAddress.isEmpty) {
      shortAddress = "Saved Delivery Location";
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isExtra ? Colors.orange.shade300 : const Color(0xFFE2E8F0),
          width: 1.1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.03),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () {
            final serviceData =
                item['service_data'] as Map<String, dynamic>?;
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => ResidentServiceDetails(
                  serviceName: serviceName,
                  serviceData: serviceData,
                  apiGet: widget.apiGet != null
                      ? (e, {headers, queryParameters}) =>
                          widget.apiGet!(e, queryParameters: queryParameters)
                      : null,
                ),
              ),
            ).then((_) => _handleRefresh());
          },
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Service Icon
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: themeColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(iconData, color: themeColor, size: 24),
                ),
                const SizedBox(width: 12),

                // Card Details
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Service Name and Status Badge Row
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Text(
                              displayName,
                              style: const TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF0F172A),
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          if (isExtra) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.orange.shade50,
                                borderRadius: BorderRadius.circular(6),
                                border:
                                    Border.all(color: Colors.orange.shade200),
                              ),
                              child: const Text(
                                'Extra',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.deepOrange,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: statusBgColor,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: statusBorderColor),
                            ),
                            child: Text(
                              statusText,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: statusTextColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),

                      // Provider Name Row
                      Row(
                        children: [
                          ProfileAvatar(
                            imageUrl: item['provider_image']?.toString(),
                            name: providerName,
                            radius: 10,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Provider: $providerName',
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.grey.shade700,
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),

                      // Timing and Quantity Row
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (timeWindow.isNotEmpty)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.access_time_rounded,
                                  size: 13,
                                  color: Colors.blueGrey.shade500,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  timeWindow,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.blueGrey.shade700,
                                  ),
                                ),
                              ],
                            ),
                          if (quantity.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.blue.shade50,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: Colors.blue.shade100),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.scale_rounded,
                                    size: 11,
                                    color: Colors.blue.shade700,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    quantity,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.blue.shade800,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),

                      // Delivery Address / Area Row
                      Row(
                        children: [
                          Icon(
                            Icons.location_on_outlined,
                            size: 13,
                            color: Colors.blueGrey.shade400,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              shortAddress,
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey.shade600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),

                // Arrow Forward
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Icon(
                    Icons.chevron_right_rounded,
                    color: Colors.grey.shade400,
                    size: 20,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
