import 'package:flutter/material.dart';
import 'package:frontend_application/screens/provider/provider_shift_settings.dart';

import '../../models/provider_visit_model.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../../services/provider_tracking_service.dart';
import '../../services/service_schedule_helper.dart';
import 'provider_location.dart';
import 'provider_myservice.dart';
import 'provider_notifications.dart';
import 'provider_payment_calendar.dart';
import 'provider_visits.dart';
import 'provider_visit_card.dart';
import 'provider_customers.dart';
import 'provider_i_am_here.dart';
import '../common/alternative_service_screen.dart';
import '../common/profile_screen.dart';
import '../login_screen.dart';
import '../../widgets/app_clock_chip.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/text_input_dialog.dart';

typedef ProviderDashboardApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});

class ProviderDashboard extends StatefulWidget {
  final String providerName;
  final String serviceType;
  final ProviderDashboardApiGet? apiGet;
  final ProviderDashboardApiGet? visitsApiGet;
  final ProviderDashboardApiGet? notificationsApiGet;

  const ProviderDashboard({
    super.key,
    required this.providerName,
    required this.serviceType,
    this.apiGet,
    this.visitsApiGet,
    this.notificationsApiGet,
  });

  @override
  State<ProviderDashboard> createState() => _ProviderDashboardState();
}

class _ProviderDashboardState extends State<ProviderDashboard> {
  bool hasSavedLocation = false;
  List<ProviderVisitModel> todayVisits = [];
  Map<String, dynamic>? todayShiftsData;
  bool isLoadingVisits = true;
  String? visitsError;
  String todayDateText = "";
  String todayWeekdayText = "";
  bool isMorningExpanded = true;
  bool isAfternoonExpanded = true;
  bool isEveningExpanded = true;
  int unreadNotificationCount = 0;

  @override
  void initState() {
    super.initState();
    AppClockService.instance.clockVersionNotifier.addListener(_onAppClockChanged);
    loadLocationStatus();
    loadTodayVisits();
    loadUnreadNotificationCount();
    if (currentUser?.role == "PROVIDER" && currentUser?.userId != null) {
      ProviderTrackingService.instance.startTrackingForProvider(currentUser!.userId!);
    }
  }

  @override
  void dispose() {
    AppClockService.instance.clockVersionNotifier.removeListener(_onAppClockChanged);
    super.dispose();
  }

  void _onAppClockChanged() {
    if (!mounted) return;
    loadTodayVisits();
    loadUnreadNotificationCount();
    setState(() {});
  }

  Future<void> loadUnreadNotificationCount() async {
    final userId = currentUser?.userId;
    if (userId == null) return;

    final getter = widget.notificationsApiGet ?? ApiService.get;

    try {
      final result = await getter('/api/notifications/$userId/unread-count');
      if (!mounted) return;
      int count = 0;
      if (result is Map && result['unread_count'] != null) {
        count = int.tryParse(result['unread_count'].toString()) ?? 0;
      }
      setState(() {
        unreadNotificationCount = count;
      });
    } catch (_) {
      try {
        final result = await getter('/api/notifications/$userId');
        if (!mounted) return;
        int count = 0;
        if (result is Map && result['unread_count'] != null) {
          count = int.tryParse(result['unread_count'].toString()) ?? 0;
        } else if (result is Map && result['notifications'] is List) {
          final list = result['notifications'] as List;
          count = list.where((n) => n is Map && n['is_read'] != true && n['is_read'] != 1).length;
        }
        setState(() {
          unreadNotificationCount = count;
        });
      } catch (_) {}
    }
  }

  Future<void> loadTodayVisits() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      if (mounted) setState(() => isLoadingVisits = false);
      return;
    }

    setState(() {
      isLoadingVisits = true;
      visitsError = null;
    });

    try {
      final getter = widget.visitsApiGet ?? ApiService.get;
      final result = await getter(
        '/api/provider/visits/today',
        queryParameters: {'provider_id': '$userId'},
      );

      final data = result['visits'];
      if (data is! List) {
        throw Exception('Visits list not returned by server.');
      }

      if (!mounted) return;
      setState(() {
        todayVisits = data
            .whereType<Map>()
            .map((item) =>
                ProviderVisitModel.fromJson(Map<String, dynamic>.from(item)))
            .toList();
        todayShiftsData = result['shifts'] is Map
            ? Map<String, dynamic>.from(result['shifts'])
            : null;
        todayDateText = result['service_date']?.toString() ?? "";
        todayWeekdayText = result['weekday']?.toString() ?? "";
        isLoadingVisits = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        isLoadingVisits = false;
        visitsError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Map<String, dynamic>? savedLocationData;

  Future<void> loadLocationStatus() async {
    final userId = currentUser?.userId;
    if (userId == null) return;

    try {
      final result = await (widget.apiGet ?? ApiService.get)(
        '/api/provider/location/$userId',
      );
      if (!mounted) return;
      final loc = result['location'];
      setState(() {
        hasSavedLocation = loc is Map;
        savedLocationData = loc is Map ? Map<String, dynamic>.from(loc) : null;
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not check saved location: $error')),
      );
    }
  }

  String _formatSavedAddress(Map<String, dynamic>? loc) {
    if (loc == null) return "No location saved";
    final area = loc['area']?.toString();
    final city = loc['city']?.toString();
    final lat = loc['latitude']?.toString();
    final lon = loc['longitude']?.toString();
    final parts = <String>[];
    if (area != null && area.isNotEmpty && area != 'Not available') parts.add(area);
    if (city != null && city.isNotEmpty && city != 'Not available') parts.add(city);
    if (parts.isNotEmpty) return parts.join(', ');
    if (lat != null && lon != null) return 'Lat: $lat, Lon: $lon';
    return 'Saved Location';
  }

  // ============================================================
  // SERVICE NAME
  // ============================================================

  String get serviceName {
    final effectiveType = widget.serviceType.isNotEmpty
        ? widget.serviceType
        : (currentUser?.serviceName ?? "");
    final service = effectiveType.toLowerCase();

    if (service.contains("milk")) {
      return "Milkman";
    }

    if (service.contains("garbage")) {
      return "Garbage Collector";
    }

    if (service.contains("news") || service.contains("newspaper")) {
      return "Newspaper";
    }

    return effectiveType;
  }

  // ============================================================
  // OPEN MY SERVICE
  // ============================================================

  void openMyService() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ProviderServices(
          serviceType: serviceName,
          providerName: widget.providerName,
        ),
      ),
    );
  }

  void openMyShifts() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => ProviderShiftSettings()),
    );
  }

  // ============================================================
  // OPEN LOCATION
  // ============================================================

  Future<void> openLocation() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ProviderLocation(
          apiGet: widget.apiGet != null
              ? (endpoint, {queryParameters}) =>
                  widget.apiGet!(endpoint, queryParameters: queryParameters)
              : null,
        ),
      ),
    );
    await loadLocationStatus();
  }

  // ============================================================
  // OPEN MY VISITS
  // ============================================================

  Future<void> openVisits() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ProviderVisits(
          serviceType: widget.serviceType,
          apiGet: widget.visitsApiGet != null
              ? (endpoint, {queryParameters}) =>
                  widget.visitsApiGet!(endpoint, queryParameters: queryParameters)
              : (widget.apiGet != null
                  ? (endpoint, {queryParameters}) =>
                      widget.apiGet!(endpoint, queryParameters: queryParameters)
                  : null),
        ),
      ),
    );
    await loadTodayVisits();
  }

  // ============================================================
  // OPEN MY CUSTOMERS
  // ============================================================

  Future<void> openMyCustomers() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ProviderCustomersScreen(
          serviceType: widget.serviceType,
        ),
      ),
    );
    if (mounted) {
      await loadTodayVisits();
    }
  }

  // ============================================================
  // OPEN PAYMENT + CALENDAR
  // ============================================================

  Future<void> openPaymentCalendar() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ProviderPayment(serviceType: widget.serviceType),
      ),
    );
    if (mounted) {
      await loadTodayVisits();
    }
  }

  // ============================================================
  // OPEN NOTIFICATIONS
  // ============================================================

  // ============================================================
  // OPEN I AM HERE (MANUAL LOCATION & HISTORY)
  // ============================================================

  void openIAmHere() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ProviderIAmHereScreen(
          apiGet: widget.apiGet != null
              ? (endpoint, {queryParameters, headers}) =>
                  widget.apiGet!(endpoint, queryParameters: queryParameters)
              : null,
        ),
      ),
    );
  }

  Future<void> openNotifications() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const ProviderNotifications()),
    );
    if (mounted) {
      await Future.wait([
        loadUnreadNotificationCount(),
        loadTodayVisits(),
      ]);
    }
  }

  void _onBottomNavTapped(int index) {
    switch (index) {
      case 0:
        // Already on Dashboard
        break;
      case 1:
        openVisits();
        break;
      case 2:
        openMyService();
        break;
      case 3:
        openPaymentCalendar();
        break;
      case 4:
        openLocation();
        break;
    }
  }

  Widget _buildBottomNavBar() {
    return BottomNavigationBar(
      currentIndex: 0,
      onTap: _onBottomNavTapped,
      type: BottomNavigationBarType.fixed,
      backgroundColor: Colors.white,
      selectedItemColor: Colors.blue,
      unselectedItemColor: Colors.grey.shade600,
      selectedFontSize: 12,
      unselectedFontSize: 11,
      elevation: 8,
      items: const [
        BottomNavigationBarItem(
          icon: Icon(Icons.home_rounded),
          label: 'Home',
        ),
        BottomNavigationBarItem(
          icon: Icon(Icons.calendar_today_rounded),
          label: 'Visits',
        ),
        BottomNavigationBarItem(
          icon: Icon(Icons.miscellaneous_services_rounded),
          label: 'My Service',
        ),
        BottomNavigationBarItem(
          icon: Icon(Icons.calendar_month_rounded),
          label: 'Calendar',
        ),
        BottomNavigationBarItem(
          icon: Icon(Icons.location_on_rounded),
          label: 'Location',
        ),
      ],
    );
  }

  // ============================================================
  // BUILD
  // ============================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey.shade100,

      // ========================================================
      // APP BAR
      // ========================================================
      appBar: AppBar(
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,

        title: const Text(
          "Provider Dashboard",
          style: TextStyle(fontWeight: FontWeight.bold),
        ),

        actions: [
          IconButton(
            tooltip: 'Notifications',
            onPressed: openNotifications,
            icon: Stack(
              clipBehavior: Clip.none,
              children: [
                const Icon(Icons.notifications, size: 27),
                if (unreadNotificationCount > 0)
                  Positioned(
                    right: -2,
                    top: -2,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.red,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white, width: 1.5),
                      ),
                      constraints: const BoxConstraints(
                        minWidth: 18,
                        minHeight: 18,
                      ),
                      child: Text(
                        unreadNotificationCount > 99 ? '99+' : '$unreadNotificationCount',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          height: 1.0,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: "Logout",
            icon: const Icon(Icons.logout),
            onPressed: () {
              ProviderTrackingService.instance.stopTracking();
              currentUser = null;
              Navigator.of(context).pushAndRemoveUntil(
                MaterialPageRoute(builder: (context) => const LoginScreen()),
                (route) => false,
              );
            },
          ),
        ],
      ),

      // ========================================================
      // BODY
      // ========================================================
      body: RefreshIndicator(
        onRefresh: () async {
          await Future.wait([
            loadLocationStatus(),
            loadTodayVisits(),
            loadUnreadNotificationCount(),
          ]);
        },
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),

          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,

            children: [
              AppClockChip(
                onLightBackground: true,
                onClockUpdated: _onAppClockChanged,
              ),
              // ====================================================
              // WELCOME, PROFILE AVATAR & I AM HERE HEADER
              // ====================================================
              ValueListenableBuilder<int>(
                valueListenable: profileUpdateNotifier,
                builder: (context, _, __) {
                  final displayName = currentUser?.userName ?? "Provider";
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      ProfileAvatar(
                        imageUrl: currentUser?.userImage,
                        name: displayName,
                        radius: 28,
                        showEditBadge: true,
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const ProfileScreen(),
                            ),
                          );
                        },
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const ProfileScreen(),
                              ),
                            );
                          },
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                "Welcome, $displayName",
                                style: const TextStyle(
                                  fontSize: 21,
                                  fontWeight: FontWeight.bold,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                "Your Service: $serviceName",
                                style: const TextStyle(
                                  fontSize: 14,
                                  color: Colors.grey,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      ElevatedButton.icon(
                        onPressed: openIAmHere,
                        icon: const Icon(Icons.location_on, size: 16),
                        label: const Text(
                          "I Am Here",
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.blue,
                          foregroundColor: Colors.white,
                          elevation: 2,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),

              const SizedBox(height: 18),

              // ====================================================
              // TODAY'S SCHEDULE / VISITS
              // ====================================================
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        "Today's Schedule",
                        style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
                      ),
                      if (todayDateText.isNotEmpty)
                        Text(
                          todayWeekdayText.isNotEmpty ? "$todayWeekdayText, $todayDateText" : todayDateText,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Colors.blue.shade700,
                          ),
                        ),
                    ],
                  ),
                  TextButton.icon(
                    onPressed: openVisits,
                    icon: const Icon(Icons.arrow_forward, size: 16),
                    label: const Text(
                      "View All",
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 12),

              _buildTodayVisitsSection(),

              const SizedBox(height: 28),

              // ====================================================
              // QUICK OPTIONS
              // ====================================================
              const Text(
                "Quick Options",
                style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
              ),

              const SizedBox(height: 12),

              _optionCard(
                icon: Icons.access_time_filled,
                title: "My Shifts",
                onTap: openMyShifts,
              ),

              // ====================================================
              // MY CUSTOMERS
              // ====================================================
              _optionCard(
                icon: Icons.groups,
                title: "My Customers",
                onTap: openMyCustomers,
              ),

              const SizedBox(height: 24),

              // ====================================================
              // LOCATION SECTION (Hidden as requested)
              // ====================================================
              /*
              if (!hasSavedLocation)
                Card(
                  color: Colors.amber.shade50,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: Colors.amber.shade300),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              color: Colors.amber.shade800,
                              size: 26,
                            ),
                            const SizedBox(width: 8),
                            const Text(
                              "Add Your Location First",
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: Colors.black87,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          "Please set your location so that residents searching nearby can discover your services.",
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey.shade800,
                          ),
                        ),
                        const SizedBox(height: 12),
                        ElevatedButton.icon(
                          onPressed: openLocation,
                          icon: const Icon(Icons.add_location_alt, size: 18),
                          label: const Text("Select My Location"),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.blue,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Card(
                  color: Colors.blue.shade50,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: Colors.blue.shade200),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.location_on,
                          color: Colors.blue,
                          size: 28,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                "Current Saved Location",
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.blueGrey,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _formatSavedAddress(savedLocationData),
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.black87,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              const SizedBox(height: 20),
              */
            ],
          ),
        ),
      ),
      bottomNavigationBar: hasSavedLocation ? _buildBottomNavBar() : null,
    );
  }

  // ============================================================
  // TODAY'S SCHEDULE / VISITS SECTION
  // ============================================================

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  bool _canStart(ProviderVisitModel visit) {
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

  String? _cantStartReason(ProviderVisitModel visit) {
    if (visit.status == 'Stopped') return 'Stopped';
    if (visit.status == 'Completed') return 'Completed';
    if (visit.status == 'Unable') return 'Marked unable';
    if (visit.status == 'Cancelled') return 'Cancelled';
    return null;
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

    setState(() => isLoadingVisits = true);
    try {
      final result = await ApiService.post(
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
              autoStartSimulation: true,
            ),
          ),
        );
        if (!mounted) return;
      } else {
        _showMessage(result['message']?.toString() ?? 'Visit status updated.');
      }
      await loadTodayVisits();
    } catch (error) {
      if (!mounted) return;
      setState(() => isLoadingVisits = false);
      _showMessage('Failed to update visit: $error');
    }
  }

  Future<void> _verifyArrival(ProviderVisitModel visit) async {
    final providerId = currentUser?.userId;
    if (providerId == null) {
      _showMessage('Your provider account could not be identified.');
      return;
    }

    setState(() => isLoadingVisits = true);
    try {
      final result = await ApiService.post(
        '/api/visits/requests/${visit.requestId}/dates/${visit.date}/arrive',
        body: {
          'provider_user_id': providerId,
        },
      );
      if (!mounted) return;
      _showMessage(
        result['message']?.toString() ?? 'Arrival marked successfully.',
      );
      await loadTodayVisits();
    } catch (error) {
      if (!mounted) return;
      setState(() => isLoadingVisits = false);
      _showMessage('Failed to mark arrival: $error');
    }
  }

  Future<void> _unableToVisit(ProviderVisitModel visit) async {
    final reason = await TextInputDialog.show(
      context: context,
      title: 'Unable to Visit',
      labelText: "Why can't you provide the service?",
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
      labelText: 'Why is the delivery stopped?',
      hintText: 'Example: Bike puncture / Traffic / 30 min delay',
      confirmText: 'Stop Delivery',
      confirmColor: Colors.orange,
      maxLines: 3,
    );
    if (reason == null || reason.isEmpty) return;
    await ProviderTrackingService.instance.stopTracking(keepSession: true);
    await _updateVisit(visit, 'Stopped', reason: reason);
  }

  Future<void> _openCoServiceProviderScreen(ProviderVisitModel visit) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => AlternativeServiceScreen(
          role: 'PROVIDER',
          serviceRequestId: visit.requestId,
          serviceDate: visit.date,
          serviceName: visit.service.isNotEmpty ? visit.service : widget.serviceType,
        ),
      ),
    );
    if (mounted) {
      await loadTodayVisits();
    }
  }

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
      await loadTodayVisits();
    } catch (error) {
      if (!mounted) _showMessage('Could not update this date: $error');
    }
  }

  Widget _buildTodayVisitsSection() {
    if (isLoadingVisits) {
      return Card(
        elevation: 1,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: const Padding(
          padding: EdgeInsets.all(24),
          child: Center(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 12),
                Text(
                  "Loading today's schedule...",
                  style: TextStyle(color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (visitsError != null) {
      return Card(
        elevation: 1,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Row(
                children: [
                  const Icon(Icons.error_outline, color: Colors.red, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      visitsError!,
                      style: const TextStyle(color: Colors.red, fontSize: 13),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: loadTodayVisits,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Retry'),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final activeTodayVisits = todayVisits.where((v) {
      final st = v.status.trim().toLowerCase();
      return st != 'cancelled';
    }).toList();

    if (activeTodayVisits.isEmpty) {
      return Card(
        elevation: 1,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
          child: Center(
            child: Column(
              children: [
                Icon(
                  Icons.calendar_today_outlined,
                  size: 40,
                  color: Colors.grey.shade400,
                ),
                const SizedBox(height: 8),
                const Text(
                  "No visits scheduled for today",
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    color: Colors.black87,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  "Accepted customer visits will appear here ranked by time and distance.",
                  style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: openVisits,
                  icon: const Icon(Icons.list_alt, size: 16),
                  label: const Text("View All Visits"),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final morningVisits = activeTodayVisits.where((v) {
      final norm = ServiceScheduleHelper.normalizeShiftName(v.shift).toLowerCase();
      return norm == 'morning' || norm.isEmpty || (norm != 'afternoon' && norm != 'evening');
    }).toList();
    final afternoonVisits = activeTodayVisits.where((v) {
      return ServiceScheduleHelper.normalizeShiftName(v.shift).toLowerCase() == 'afternoon';
    }).toList();
    final eveningVisits = activeTodayVisits.where((v) {
      return ServiceScheduleHelper.normalizeShiftName(v.shift).toLowerCase() == 'evening';
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Morning Deliveries Section
        _buildDashboardShiftSection(
          title: "Morning Deliveries",
          count: morningVisits.length,
          icon: Icons.wb_sunny_rounded,
          iconColor: Colors.orange.shade700,
          backgroundColor: Colors.amber.shade50,
          borderColor: Colors.amber.shade300,
          visitsList: morningVisits,
          isExpanded: isMorningExpanded,
          onToggle: () {
            setState(() {
              isMorningExpanded = !isMorningExpanded;
            });
          },
        ),

        const SizedBox(height: 12),

        // 2. Afternoon Deliveries Section
        _buildDashboardShiftSection(
          title: "Afternoon Deliveries",
          count: afternoonVisits.length,
          icon: Icons.wb_cloudy_rounded,
          iconColor: Colors.blue.shade700,
          backgroundColor: Colors.blue.shade50,
          borderColor: Colors.blue.shade200,
          visitsList: afternoonVisits,
          isExpanded: isAfternoonExpanded,
          onToggle: () {
            setState(() {
              isAfternoonExpanded = !isAfternoonExpanded;
            });
          },
        ),

        const SizedBox(height: 12),

        // 3. Evening Deliveries Section
        _buildDashboardShiftSection(
          title: "Evening Deliveries",
          count: eveningVisits.length,
          icon: Icons.nights_stay_rounded,
          iconColor: Colors.indigo.shade700,
          backgroundColor: Colors.indigo.shade50,
          borderColor: Colors.indigo.shade200,
          visitsList: eveningVisits,
          isExpanded: isEveningExpanded,
          onToggle: () {
            setState(() {
              isEveningExpanded = !isEveningExpanded;
            });
          },
        ),
      ],
    );
  }

  Widget _buildDashboardShiftSection({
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
            color: Colors.black.withOpacity(0.02),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onToggle,
            borderRadius: BorderRadius.vertical(
              top: const Radius.circular(13),
              bottom: isExpanded ? Radius.zero : const Radius.circular(13),
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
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
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, color: iconColor, size: 18),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      "$title — $count $customerWord",
                      style: const TextStyle(
                        fontSize: 14.5,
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
          if (isExpanded)
            Padding(
              padding: const EdgeInsets.all(12),
              child: visitsList.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Center(
                        child: Text(
                          "No customers scheduled for this shift",
                          style: TextStyle(
                            fontSize: 12.5,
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
                          child: ProviderVisitCard(
                            visit: visit,
                            canStart: _canStart(visit),
                            cantStartReason: _cantStartReason(visit),
                            onStartVisit: () => _updateVisit(visit, 'In Progress'),
                            onStop: () => _stopVisit(visit),
                            onResume: () => _updateVisit(visit, 'In Progress'),
                            onUnable: () => _unableToVisit(visit),
                            onArrived: () => _verifyArrival(visit),
                            onComplete: () => _updateVisit(visit, 'Completed'),
                            onTakeBack: () => _changeAlternativeAssignment(visit, available: true),
                            onNeither: () => _changeAlternativeAssignment(visit, available: false),
                            onArrangeAlternative: () => _openCoServiceProviderScreen(visit),
                          ),
                        );
                      }).toList(),
                    ),
            ),
        ],
      ),
    );
  }

  // ============================================================
  // QUICK OPTION CARD
  // ============================================================

  Widget _optionCard({
    required IconData icon,
    required String title,
    required VoidCallback onTap,
  }) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 1,

      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),

      child: ListTile(
        onTap: onTap,

        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),

        leading: Container(
          height: 45,
          width: 45,

          decoration: BoxDecoration(
            color: Colors.blue.shade50,
            borderRadius: BorderRadius.circular(10),
          ),

          child: Icon(icon, color: Colors.blue),
        ),

        title: Text(
          title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),

        trailing: const Icon(
          Icons.arrow_forward_ios,
          size: 17,
          color: Colors.grey,
        ),
      ),
    );
  }
}
