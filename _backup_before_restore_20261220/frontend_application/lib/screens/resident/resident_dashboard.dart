import 'package:flutter/material.dart';

import '../../models/resident_service_model.dart';
import '../../services/ad_feature_config.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../../services/provider_tracking_service.dart';
import '../../services/service_schedule_helper.dart';
import '../common/alternative_service_screen.dart';
import '../common/profile_screen.dart';
import '../../widgets/app_clock_chip.dart';
import '../../widgets/delivery_confirmation_card.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/promoted_service_card.dart';
import '../../widgets/rating_dialog.dart';
import '../../widgets/text_input_dialog.dart';
import 'resident_calendar_payment.dart';
import 'resident_location.dart';
import 'resident_notifications.dart';
import 'resident_search_providers.dart';
import 'resident_service_details.dart';
import 'resident_services.dart';
import 'resident_shift_deliveries.dart';
import '../login_screen.dart';

typedef ResidentDashboardApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});

typedef ResidentDashboardApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

class ResidentDashboard extends StatefulWidget {
  final ResidentDashboardApiGet? apiGet;
  final ResidentDashboardApiPost? apiPost;

  const ResidentDashboard({super.key, this.apiGet, this.apiPost});

  @override
  State<ResidentDashboard> createState() => _ResidentDashboardState();
}

class _ResidentDashboardState extends State<ResidentDashboard> {
  bool hasSavedLocation = false;
  Map<String, dynamic>? savedLocationData;

  List<Map<String, dynamic>> allServices = [];
  List<Map<String, dynamic>> todayOccurrences = [];
  bool isLoadingServices = true;
  String residentShiftFilter = "All"; // "All", "Morning", "Afternoon", "Evening"
  String _selectedScheduleView = 'today'; // 'today' or 'weekly'
  int unreadNotificationCount = 0;
  List<Map<String, dynamic>> pendingConfirmations = [];
  final Set<String> _confirmingKeys = <String>{};
  List<Map<String, dynamic>> _promotedAds = [];
  final Set<int> _countedAdIdsThisScreen = <int>{};
  final Set<String> _expandedAddressKeys = <String>{};

  @override
  void initState() {
    super.initState();
    AppClockService.instance.clockVersionNotifier.addListener(_onAppClockChanged);
    loadLocationStatus();
    loadResidentServices();
    loadUnreadNotificationCount();
    loadPendingConfirmations();
    _loadPromotedAds();
  }

  @override
  void dispose() {
    AppClockService.instance.clockVersionNotifier.removeListener(_onAppClockChanged);
    super.dispose();
  }

  void _onAppClockChanged() {
    if (!mounted) return;
    loadResidentServices();
    loadUnreadNotificationCount();
    loadPendingConfirmations();
    _loadPromotedAds();
    setState(() {});
  }

  Future<void> _loadPromotedAds() async {
    if (!isAdsFeatureEnabled) {
      if (mounted) setState(() => _promotedAds = []);
      return;
    }
    final residentId = currentUser?.userId;
    if (residentId == null) return;
    try {
      final getter = widget.apiGet ??
          (e, {queryParameters}) =>
              ApiService.get(e, queryParameters: queryParameters);
      final res = await getter(
        '/api/ads/eligible',
        queryParameters: {'resident_id': '$residentId'},
      );
      if (!mounted) return;
      final list = res is Map && res['ads'] is List
          ? (res['ads'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : <Map<String, dynamic>>[];
      setState(() => _promotedAds = list);
    } catch (_) {
      // Non-blocking: ads should never break the Resident Dashboard.
    }
  }

  Future<void> _recordPromotedAdView(Map<String, dynamic> ad) async {
    final adId = int.tryParse((ad['ad_request_id'] ?? '').toString());
    final residentId = currentUser?.userId;
    if (adId == null || residentId == null || !isAdsFeatureEnabled) return;
    if (_countedAdIdsThisScreen.contains(adId)) return;
    _countedAdIdsThisScreen.add(adId);
    try {
      final poster = widget.apiPost ??
          (e, {body, headers}) =>
              ApiService.post(e, body: body, headers: headers);
      await poster(
        '/api/ads/requests/$adId/view',
        body: {'resident_user_id': residentId},
        headers: {'x-user-id': '$residentId'},
      );
    } catch (_) {
      // Ignore view-count logging failures silently.
    }
  }

  void _openPromotedService(Map<String, dynamic> ad) {
    final subId = int.tryParse((ad['subservice_id'] ?? '').toString()) ?? 0;
    final svcName = (ad['service_name'] ?? 'Service').toString();
    final subName = (ad['subservice_name'] ?? svcName).toString();
    final provName = (ad['provider_name'] ?? 'Provider').toString();
    final price = (ad['unit_price'] ?? '0').toString();
    final serviceModel = ResidentServiceModel(
      serviceName: svcName,
      providerName: provName,
      subserviceId: subId,
      subService: subName,
      serviceType: 'Regular',
      repeatType: 'Weekly',
      schedule: const [],
      days: const [],
      extraServices: const [],
      price: price,
      status: 'Active',
    );
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ResidentSearchProviders(service: serviceModel),
      ),
    );
  }

  final Set<int> _holdingRequestIds = <int>{};

  Future<void> _toggleTodayVisitHold(Map<String, dynamic> sub) async {
    final residentId = currentUser?.userId;
    final reqId = int.tryParse((sub['request_id'] ?? '').toString());
    if (residentId == null || reqId == null) return;

    final isStopped =
        (sub['today_visit_status']?.toString().trim().toLowerCase() == 'stopped');
    final now = AppClockService.instance.now;
    final todayStr =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    String? reason;
    if (!isStopped) {
      reason = await TextInputDialog.show(
        context: context,
        title: "Hold / Stop Today's Delivery",
        description:
            'Let your provider know you are away for a few hours so they can serve other customers meanwhile.',
        hintText: 'e.g., Out for 2 hours, back by 10 AM',
        confirmText: 'Stop Delivery',
        confirmColor: Colors.orange,
        maxLines: 3,
      );
      if (reason == null || reason.trim().isEmpty) return;
    }

    setState(() => _holdingRequestIds.add(reqId));
    try {
      final poster = widget.apiPost ??
          (e, {body, headers}) => ApiService.post(e, body: body, headers: headers);
      final nextStatus = isStopped ? 'Pending' : 'Stopped';
      await poster(
        '/api/visits/requests/$reqId/dates/$todayStr/status',
        body: {
          'resident_user_id': residentId,
          'initiated_by': 'RESIDENT',
          'status': nextStatus,
          if (reason != null) 'reason': reason.trim(),
        },
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isStopped
                ? "Today's delivery resumed. Provider has been notified."
                : "Today's delivery stopped temporarily. Provider has been notified.",
          ),
        ),
      );
      await loadResidentServices();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update delivery hold: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _holdingRequestIds.remove(reqId));
    }
  }

  Future<void> loadPendingConfirmations() async {
    final userId = currentUser?.userId;
    if (userId == null) return;
    try {
      final result = await (widget.apiGet ?? ApiService.get)(
        '/api/attendance/resident/$userId',
      );
      if (!mounted) return;
      final pendingRaw = result['pending_confirmations'];
      if (pendingRaw is List) {
        setState(() {
          pendingConfirmations = pendingRaw
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList();
        });
      }
    } catch (_) {
      // Optional on offline/mocked tests
    }
  }

  Future<void> _respondToDeliveryConfirmation(
    Map<String, dynamic> attendance,
    bool delivered, {
    String? reason,
  }) async {
    final userId = currentUser?.userId;
    final reqId = attendance['request_id'];
    final deliveryDate =
        (attendance['delivery_date'] ?? attendance['service_date'] ?? '')
            .toString();
    final opKey = '${reqId}_$deliveryDate';
    if (userId == null || reqId == null || _confirmingKeys.contains(opKey)) {
      return;
    }

    setState(() => _confirmingKeys.add(opKey));
    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) =>
              ApiService.post(endpoint, body: body, headers: headers);
      final res = await poster(
        '/api/attendance/resident/confirm',
        body: {
          'request_id': reqId,
          'delivery_date': deliveryDate,
          'resident_user_id': userId,
          'delivered': delivered,
          if (reason != null && reason.isNotEmpty) 'reason': reason,
        },
        headers: {'x-user-id': '$userId'},
      );
      if (!mounted) return;
      final msg = (res is Map ? res['message']?.toString() : null) ??
          (delivered ? 'Delivery confirmed.' : 'Dispute reported.');
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(msg),
            backgroundColor: delivered ? Colors.green : Colors.red.shade700,
          ),
        );
      await Future.wait([
        loadPendingConfirmations(),
        loadResidentServices(),
      ]);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            backgroundColor: Colors.red.shade700,
          ),
        );
    } finally {
      if (mounted) {
        setState(() => _confirmingKeys.remove(opKey));
      }
    }
  }

  Future<void> loadUnreadNotificationCount() async {
    final userId = currentUser?.userId;
    if (userId == null) return;

    try {
      final result = await (widget.apiGet ?? ApiService.get)(
        '/api/notifications/$userId/unread-count',
      );
      if (!mounted) return;
      int count = 0;
      if (result['unread_count'] != null) {
        count = int.tryParse(result['unread_count'].toString()) ?? 0;
      }
      setState(() {
        unreadNotificationCount = count;
      });
    } catch (_) {
      // Fallback to /api/notifications/$userId if unread-count is unavailable
      try {
        final result = await (widget.apiGet ?? ApiService.get)(
          '/api/notifications/$userId',
        );
        if (!mounted) return;
        int count = 0;
        if (result['unread_count'] != null) {
          count = int.tryParse(result['unread_count'].toString()) ?? 0;
        } else if (result['notifications'] is List) {
          final list = result['notifications'] as List;
          count = list.where((n) => n is Map && n['is_read'] != true && n['is_read'] != 1).length;
        }
        setState(() {
          unreadNotificationCount = count;
        });
      } catch (_) {}
    }
  }

  Future<void> loadLocationStatus() async {
    final userId = currentUser?.userId;
    if (userId == null) return;

    try {
      final result = await (widget.apiGet ?? ApiService.get)(
        '/api/resident/location/$userId',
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

  Future<void> loadResidentServices() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      setState(() => isLoadingServices = false);
      return;
    }

    try {
      final result = await (widget.apiGet ?? ApiService.get)(
        '/api/resident/services/$userId',
      );
      if (!mounted) return;
      final data = result['services'];
      if (data is List) {
        final parsedServices = data
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();

        final occurrences = ServiceScheduleHelper.getTodayOccurrences(parsedServices);
        final savedAddress = _formatSavedAddress(savedLocationData);
        for (final occ in occurrences) {
          if ((occ['address'] == null || (occ['address'] as String).isEmpty) &&
              savedAddress.isNotEmpty &&
              savedAddress != "No location saved") {
            occ['address'] = savedAddress;
          }
        }

        setState(() {
          allServices = parsedServices;
          todayOccurrences = occurrences;
          isLoadingServices = false;
        });
      } else {
        setState(() => isLoadingServices = false);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => isLoadingServices = false);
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

  Future<void> openLocation() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ResidentLocation(
          apiGet: widget.apiGet != null
              ? (endpoint, {queryParameters}) =>
                  widget.apiGet!(endpoint, queryParameters: queryParameters)
              : null,
        ),
      ),
    );
    await loadLocationStatus();
  }

  void openMyServices() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ResidentServices(
          apiGet: widget.apiGet != null
              ? (endpoint) => widget.apiGet!(endpoint)
              : null,
        ),
      ),
    ).then((_) => loadResidentServices());
  }

  void openCalendar() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => const ResidentCalendarPayment(),
      ),
    );
  }

  void openAlternativeServices() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => const AlternativeServiceScreen(
          role: 'RESIDENT',
        ),
      ),
    ).then((_) => loadResidentServices());
  }

  void _onBottomNavTapped(int index) {
    switch (index) {
      case 0:
        // Already on Dashboard
        break;
      case 1:
        openMyServices();
        break;
      case 2:
        openCalendar();
        break;
      case 3:
        openAlternativeServices();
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
          icon: Icon(Icons.miscellaneous_services_rounded),
          label: 'My Services',
        ),
        BottomNavigationBarItem(
          icon: Icon(Icons.calendar_month_rounded),
          label: 'My Calendar',
        ),
        BottomNavigationBarItem(
          icon: Icon(Icons.swap_horiz_rounded),
          label: 'Alternative',
        ),
        BottomNavigationBarItem(
          icon: Icon(Icons.map_rounded),
          label: 'Map',
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = ServiceScheduleHelper.getNow();
    final todayFormatted =
        '${ServiceScheduleHelper.dayNames[now.weekday - 1]}, ${now.day} ${_monthName(now.month)} ${now.year}';

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: const Text(
          'Resident Dashboard',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'Notifications',
            icon: Stack(
              clipBehavior: Clip.none,
              children: [
                const Icon(
                  Icons.notifications,
                  color: Colors.white,
                  size: 28,
                ),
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
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => const ResidentNotifications(),
                ),
              );
              if (mounted) {
                await loadUnreadNotificationCount();
              }
            },
          ),
          IconButton(
            tooltip: 'Logout',
            icon: const Icon(Icons.logout, color: Colors.white),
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
      body: RefreshIndicator(
        onRefresh: () async {
          await loadLocationStatus();
          await loadResidentServices();
          await loadUnreadNotificationCount();
          await loadPendingConfirmations();
        },
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppClockChip(
                onLightBackground: true,
                onClockUpdated: _onAppClockChanged,
              ),
              // WELCOME & PROFILE AVATAR HEADER
              ValueListenableBuilder<int>(
                valueListenable: profileUpdateNotifier,
                builder: (context, _, __) {
                  final displayName =
                      currentUser?.userName.trim().isNotEmpty == true
                          ? currentUser!.userName.trim()
                          : 'Resident';
                  return InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const ProfileScreen(),
                        ),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          ProfileAvatar(
                            imageUrl: currentUser?.userImage,
                            name: displayName,
                            radius: 28,
                            showEditBadge: true,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Welcome, $displayName!',
                                  style: const TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.bold,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  'Manage your services and profile photo',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    color: Colors.grey,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),

              const SizedBox(height: 18),

              if (pendingConfirmations.isNotEmpty) ...[
                Row(
                  children: [
                    Icon(Icons.fact_check_outlined, color: Colors.orange.shade800, size: 22),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Pending Delivery Confirmations',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ...pendingConfirmations.map((att) {
                  final key = '${att['request_id']}_${att['delivery_date']}';
                  return DeliveryConfirmationCard(
                    attendance: att,
                    isBusy: _confirmingKeys.contains(key),
                    onRespond: (delivered, {reason}) =>
                        _respondToDeliveryConfirmation(
                      att,
                      delivered,
                      reason: reason,
                    ),
                  );
                }),
                const SizedBox(height: 14),
              ],

              // ======================================================
              // TODAY'S SERVICES / SCHEDULE SECTION
              // ======================================================
              _buildTodaysServicesSection(todayFormatted),

              const SizedBox(height: 22),

              // ======================================================
              // LOCATION SECTION & NOTIFICATION CARD (Hidden as requested)
              // ======================================================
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
                              'Add Your Location First',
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
                          'Please set your location so that nearby service providers can find you and deliver to your address.',
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey.shade800,
                          ),
                        ),
                        const SizedBox(height: 12),
                        ElevatedButton.icon(
                          onPressed: openLocation,
                          icon: const Icon(Icons.add_location_alt, size: 18),
                          label: const Text('Select My Location'),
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
                                'Current Saved Location',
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

              // NOTIFICATION CARD
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.blue.shade50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.blue.shade100),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.notifications_active,
                      color: Colors.blue,
                      size: 28,
                    ),
                    SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Important service updates will appear in your notifications.',
                        style: TextStyle(fontSize: 14, color: Colors.black87),
                      ),
                    ),
                  ],
                ),
              ),
              */
            ],
          ),
        ),
      ),
      bottomNavigationBar: hasSavedLocation ? _buildBottomNavBar() : null,
    );
  }

  Widget _buildTodaysServicesSection(String todayFormatted) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.blueGrey.shade100),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Row: Section heading and "View All" action
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: Colors.blue.shade100.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.today_rounded, color: Colors.blue, size: 20),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  "Today's Services",
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A),
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              InkWell(
                onTap: () => _openViewAllForShift(
                  _selectedScheduleView == 'weekly' ? "Weekly Deliveries" : "Today's Deliveries",
                  "All",
                  todayOccurrences,
                  initialView: _selectedScheduleView,
                ),
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'View All',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: Colors.blue.shade700,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(Icons.chevron_right, size: 18, color: Colors.blue.shade700),
                    ],
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 6),

          // Date and Count subheader
          Row(
            children: [
              Expanded(
                child: Text(
                  todayFormatted,
                  style: TextStyle(
                    fontSize: 13,
                    color: Colors.grey.shade600,
                    fontWeight: FontWeight.w500,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              if (!isLoadingServices)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: todayOccurrences.isNotEmpty
                        ? const Color(0xFFDCFCE7)
                        : Colors.grey.shade200,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    todayOccurrences.length == 1
                        ? '1 Delivery'
                        : '${todayOccurrences.length} Deliveries',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: todayOccurrences.isNotEmpty
                          ? const Color(0xFF15803D)
                          : Colors.grey.shade700,
                    ),
                  ),
                ),
            ],
          ),

          const SizedBox(height: 14),

          // View Switcher: Today's Schedule vs Weekly Deliveries
          Container(
            margin: const EdgeInsets.only(bottom: 12),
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
                      if (_selectedScheduleView != 'today') {
                        setState(() => _selectedScheduleView = 'today');
                      }
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      decoration: BoxDecoration(
                        color: _selectedScheduleView == 'today'
                            ? Colors.white
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                        boxShadow: _selectedScheduleView == 'today'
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
                          fontSize: 12.5,
                          fontWeight: _selectedScheduleView == 'today'
                              ? FontWeight.bold
                              : FontWeight.w600,
                          color: _selectedScheduleView == 'today'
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
                      if (_selectedScheduleView != 'weekly') {
                        setState(() => _selectedScheduleView = 'weekly');
                      }
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      decoration: BoxDecoration(
                        color: _selectedScheduleView == 'weekly'
                            ? Colors.white
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                        boxShadow: _selectedScheduleView == 'weekly'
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
                          fontSize: 12.5,
                          fontWeight: _selectedScheduleView == 'weekly'
                              ? FontWeight.bold
                              : FontWeight.w600,
                          color: _selectedScheduleView == 'weekly'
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

          // Content: Loading / Weekly Overview / Empty State / Shift-wise Service Sections
          if (isLoadingServices)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(20.0),
                child: CircularProgressIndicator(),
              ),
            )
          else if (_selectedScheduleView == 'weekly')
            _buildResidentWeeklyOverview()
          else if (todayOccurrences.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Column(
                children: [
                  Icon(
                    Icons.event_busy_rounded,
                    size: 40,
                    color: Colors.blueGrey.shade300,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'No services scheduled for today',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF334155),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Your active daily and weekly deliveries will appear here on their scheduled days.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
                  ),
                ],
              ),
            )
          else
            _buildShiftWiseResidentSections(),
          if (isAdsFeatureEnabled && _promotedAds.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Promoted Services Nearby',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF1E293B),
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final ad in _promotedAds)
                    PromotedServiceCard(
                      key: ValueKey('dash_ad_${ad['ad_request_id']}'),
                      ad: ad,
                      onBecameVisible: () => _recordPromotedAdView(ad),
                      onViewService: () => _openPromotedService(ad),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildResidentWeeklyOverview() {
    final activeSubscriptions = allServices
        .where((s) => ServiceScheduleHelper.isServiceEntryActive(s))
        .toList();

    if (activeSubscriptions.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.grey.shade200),
        ),
        child: Column(
          children: [
            Icon(
              Icons.calendar_month_outlined,
              size: 40,
              color: Colors.blueGrey.shade300,
            ),
            const SizedBox(height: 8),
            const Text(
              'No active subscriptions for this week',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: Color(0xFF334155),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Your weekly delivery plan will appear here once your service subscriptions are accepted.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Header Row for Weekly Plan
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFEFF6FF),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFBFDBFE)),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.date_range_rounded, color: Colors.blue.shade700, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      "Weekly Delivery Plan",
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF1E3A8A),
                      ),
                    ),
                    Text(
                      "Overview of your recurring deliveries",
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.blue.shade800,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFF93C5FD)),
                ),
                child: Text(
                  '${activeSubscriptions.length} Active',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.bold,
                    color: Colors.blue.shade800,
                  ),
                ),
              ),
            ],
          ),
        ),

        // Subscriptions List
        ...activeSubscriptions.map((sub) => _buildResidentWeeklySubscriptionCard(sub)),
      ],
    );
  }

  Widget _buildResidentWeeklySubscriptionCard(Map<String, dynamic> sub) {
    final serviceName = (sub['service_name'] ?? 'Service').toString();
    final subserviceName = (sub['subservice_name'] ?? '').toString();
    final displayName = subserviceName.isNotEmpty ? subserviceName : serviceName;
    String providerName = (sub['provider_name'] ?? 'Provider').toString();
    // Check if there is an active alternative provider assigned in visits
    final visits = sub['visits'];
    if (visits is List) {
      for (final v in visits) {
        if (v is Map) {
          final altName = v['alternative_provider_name'] ?? v['proposed_alternative_provider_name'];
          if (altName != null && altName.toString().trim().isNotEmpty) {
            providerName = '${sub['provider_name']} (Alt: ${altName.toString().trim()})';
            break;
          }
        }
      }
    }
    final themeColor = ServiceScheduleHelper.getServiceColor(serviceName);
    final iconData = ServiceScheduleHelper.getServiceIcon(serviceName);

    final deliveryDays = ServiceScheduleHelper.getDeliveryDays(sub);
    final deliveryDaysStr = deliveryDays.join(', ');
    final shiftStr = ServiceScheduleHelper.getDeliveryShifts(sub);
    final quantityStr = ServiceScheduleHelper.getDeliveryQuantity(sub);
    final extras = ServiceScheduleHelper.getExtraItems(sub, deliveryDays);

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
          ).then((_) => loadResidentServices());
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
                color: Colors.black.withValues(alpha: 0.03),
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
                      color: themeColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(iconData, color: themeColor, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Service Title and Active / Paused Status Badge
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
                            if (sub['active_temporary_pause'] is Map)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.amber.shade50,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(color: Colors.amber.shade300),
                                ),
                                child: Text(
                                  sub['is_temporarily_paused_today'] == true
                                      ? 'Paused'
                                      : 'Pause Scheduled',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.amber.shade900,
                                  ),
                                ),
                              )
                            else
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
                        if (sub['active_temporary_pause'] is Map) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Temporarily Paused: ${(sub['active_temporary_pause']['from_date'] ?? '')} to ${(sub['active_temporary_pause']['to_date'] ?? '')}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.amber.shade900,
                            ),
                          ),
                        ],
                        const SizedBox(height: 3),

                        // Provider Name Row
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

              // Selected Delivery Weekdays Row
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.event_note_rounded,
                    size: 15,
                    color: Colors.blue.shade700,
                  ),
                  const SizedBox(width: 6),
                  const Text(
                    "Days: ",
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF334155),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      deliveryDaysStr,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.blue.shade900,
                      ),
                    ),
                  ),
                ],
              ),

              // Shift and Quantity Badges (if available)
              if (shiftStr.isNotEmpty || quantityStr.isNotEmpty) ...[
                const SizedBox(height: 7),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    if (shiftStr.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.schedule_rounded, size: 12, color: Colors.blueGrey.shade600),
                            const SizedBox(width: 4),
                            Text(
                              "Shift: $shiftStr",
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.blueGrey.shade800,
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (quantityStr.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                        decoration: BoxDecoration(
                          color: Colors.blue.shade50,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: Colors.blue.shade100),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.scale_rounded, size: 12, color: Colors.blue.shade700),
                            const SizedBox(width: 4),
                            Text(
                              "Qty: $quantityStr",
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.bold,
                                color: Colors.blue.shade800,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],

              // Extra Items Section (if any)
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
                        final exName = (ex['extra_details'] ?? ex['item_name'] ?? ex['subservice_name'] ?? ex['service_name'] ?? 'Extra Item').toString();
                        final exQty = (ex['quantity'] ?? '').toString().trim();

                        String extraDaysStr = '';
                        final rawDates = (ex['all_selected_dates'] is List &&
                                (ex['all_selected_dates'] as List).isNotEmpty)
                            ? ex['all_selected_dates']
                            : ex['selected_dates'];
                        if (rawDates is List && rawDates.isNotEmpty) {
                          final daysSet = <String>{};
                          for (final d in rawDates) {
                            try {
                              final dateStr = (d is Map ? d['date'] : d).toString().split('T').first.trim();
                              final dt = DateTime.parse(dateStr);
                              daysSet.add(ServiceScheduleHelper.dayNames[dt.weekday - 1]);
                            } catch (_) {}
                          }
                          if (daysSet.isNotEmpty) {
                            extraDaysStr = daysSet.join(', ');
                          }
                        } else if (ex['delivery_days'] is List) {
                          extraDaysStr = (ex['delivery_days'] as List).join(', ');
                        } else if (ex['day_title'] != null) {
                          extraDaysStr = ex['day_title'].toString();
                        }
                        if (extraDaysStr.isEmpty) {
                          extraDaysStr = deliveryDaysStr;
                        }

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
                                        text: " — Days: $extraDaysStr",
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
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildShiftWiseResidentSections() {
    final morningServices = todayOccurrences.where((s) {
      final norm = ServiceScheduleHelper.normalizeShiftName(s['shift']).toLowerCase();
      return norm == 'morning' || norm.isEmpty || (norm != 'afternoon' && norm != 'evening');
    }).toList();
    final afternoonServices = todayOccurrences.where((s) {
      return ServiceScheduleHelper.normalizeShiftName(s['shift']).toLowerCase() == 'afternoon';
    }).toList();
    final eveningServices = todayOccurrences.where((s) {
      return ServiceScheduleHelper.normalizeShiftName(s['shift']).toLowerCase() == 'evening';
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Morning Deliveries Section
        _buildResidentShiftSection(
          title: "Morning Deliveries",
          shiftKey: "Morning",
          count: morningServices.length,
          icon: Icons.wb_sunny_rounded,
          iconColor: Colors.orange.shade700,
          backgroundColor: Colors.amber.shade50,
          borderColor: Colors.amber.shade300,
          servicesList: morningServices,
        ),

        const SizedBox(height: 14),

        // 2. Afternoon Deliveries Section
        _buildResidentShiftSection(
          title: "Afternoon Deliveries",
          shiftKey: "Afternoon",
          count: afternoonServices.length,
          icon: Icons.wb_cloudy_rounded,
          iconColor: Colors.blue.shade700,
          backgroundColor: Colors.blue.shade50,
          borderColor: Colors.blue.shade200,
          servicesList: afternoonServices,
        ),

        const SizedBox(height: 14),

        // 3. Evening Deliveries Section
        _buildResidentShiftSection(
          title: "Evening Deliveries",
          shiftKey: "Evening",
          count: eveningServices.length,
          icon: Icons.nights_stay_rounded,
          iconColor: Colors.indigo.shade700,
          backgroundColor: Colors.indigo.shade50,
          borderColor: Colors.indigo.shade200,
          servicesList: eveningServices,
        ),
      ],
    );
  }

  Widget _buildResidentShiftSection({
    required String title,
    required String shiftKey,
    required int count,
    required IconData icon,
    required Color iconColor,
    required Color backgroundColor,
    required Color borderColor,
    required List<Map<String, dynamic>> servicesList,
  }) {
    final serviceWord = count == 1 ? "Service" : "Services";

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Shift Section Header with View All action
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: backgroundColor,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(13)),
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: 6,
              spacing: 8,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(5),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(icon, color: iconColor, size: 18),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        "$title — $count $serviceWord",
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                    ),
                  ],
                ),
                InkWell(
                  onTap: () => _openViewAllForShift(title, shiftKey, servicesList),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            "View All $shiftKey",
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Colors.blue.shade800,
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(Icons.chevron_right, size: 16, color: Colors.blue.shade800),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Shift Services Cards
          Padding(
            padding: const EdgeInsets.all(12),
            child: servicesList.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Center(
                      child: Text(
                        "No $shiftKey deliveries scheduled for today",
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.grey.shade600,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ),
                  )
                : Column(
                    children: servicesList.map((item) {
                      return _buildTodayServiceCard(item);
                    }).toList(),
                  ),
          ),
        ],
      ),
    );
  }

  void _openViewAllForShift(
    String title,
    String shiftKey,
    List<Map<String, dynamic>> shiftServices, {
    String initialView = 'today',
  }) {
    final now = ServiceScheduleHelper.getNow();
    final todayFormatted =
        '${ServiceScheduleHelper.dayNames[now.weekday - 1]}, ${ServiceScheduleHelper.formatDisplayDate(now)}';

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ResidentShiftDeliveriesScreen(
          shift: shiftKey,
          title: title,
          dateFormatted: todayFormatted,
          address: _formatSavedAddress(savedLocationData),
          services: shiftServices,
          allTodayServices: todayOccurrences,
          allServices: allServices,
          initialView: initialView,
          onRefresh: loadResidentServices,
          apiGet: widget.apiGet != null
              ? (e, {queryParameters}) =>
                  widget.apiGet!(e, queryParameters: queryParameters)
              : null,
        ),
      ),
    ).then((_) => loadResidentServices());
  }

  Widget _buildTodayServiceCard(Map<String, dynamic> item) {
    final serviceName = item['service_name'] ?? 'Service';
    final subserviceName = item['subservice_name'] ?? '';
    final providerName = item['provider_name'] ?? 'Provider';
    final timeWindow = (item['time_window'] ?? '').toString().trim();
    final quantity = (item['quantity'] ?? '').toString().trim();
    final isExtra = item['is_extra'] == true;
    final serviceData = item['service_data'] as Map<String, dynamic>?;
    final isShared = item['is_shared_service'] == true ||
        serviceData?['is_shared_service'] == true ||
        serviceData?['request_kind']?.toString().toLowerCase() == 'shared';
    final sharedByName = (item['shared_by_name'] ??
            serviceData?['shared_by_name'] ??
            '')
        .toString()
        .trim();
    final todayVisitStatus = (serviceData?['today_visit_status'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final isTodayStopped = !isExtra && !isShared && todayVisitStatus == 'stopped';
    final stopReason = (serviceData?['today_visit_reason'] ?? '')
        .toString()
        .trim();
    final isTodayDelayed = serviceData?['today_is_delayed'] == true;
    final todayDelayMinutes = int.tryParse(
      (serviceData?['today_delay_minutes'] ?? '').toString(),
    );
    final todayAttId = int.tryParse(
      (serviceData?['today_attendance_id'] ?? '').toString(),
    );
    final todayAttStatus =
        (serviceData?['today_attendance_status'] ?? '').toString().trim();
    final todayMyRating = serviceData?['today_my_rating'] is Map
        ? Map<String, dynamic>.from(serviceData!['today_my_rating'] as Map)
        : null;
    final hasManualTodayRating = todayMyRating != null &&
        !(todayMyRating['comment'] ?? '')
            .toString()
            .startsWith('Auto-feedback:');
    final canRateAsRecipient = serviceData?['today_can_rate'] != false;
    final canRateToday = !isExtra &&
        canRateAsRecipient &&
        !hasManualTodayRating &&
        todayAttId != null &&
        (todayAttStatus == 'Confirmed' || todayAttStatus == 'Auto-confirmed');
    final themeColor = ServiceScheduleHelper.getServiceColor(serviceName);
    final iconData = ServiceScheduleHelper.getServiceIcon(serviceName);
    final displayName = subserviceName.isNotEmpty ? subserviceName : serviceName;
    final rawExtraItems = item['extra_items'];
    final extraItems = rawExtraItems is List
        ? rawExtraItems
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
        : <Map<String, dynamic>>[];
    final isGroupedRegularExtra = !isExtra && extraItems.isNotEmpty;

    // Delivery status
    final rawStatus = (item['delivery_status'] ?? item['status'] ?? 'Active').toString().trim();
    final statusText = ServiceScheduleHelper.normalizeStatus(rawStatus);
    Color statusBgColor = const Color(0xFFDCFCE7);
    Color statusTextColor = const Color(0xFF15803D);
    Color statusBorderColor = const Color(0xFF86EFAC);

    final statusLower = statusText.toLowerCase();
    if (statusLower == 'in progress' ||
        statusLower.contains('awaiting acceptance')) {
      statusBgColor = const Color(0xFFFFEDD5);
      statusTextColor = const Color(0xFFC2410C);
      statusBorderColor = const Color(0xFFFDBA74);
    } else if (statusLower.contains('accepted by alternate')) {
      statusBgColor = const Color(0xFFDBEAFE);
      statusTextColor = const Color(0xFF1D4ED8);
      statusBorderColor = const Color(0xFF93C5FD);
    } else if (statusLower == 'arrived' ||
        statusLower.contains('received by alternate')) {
      statusBgColor = const Color(0xFFEDE9FE);
      statusTextColor = const Color(0xFF6D28D9);
      statusBorderColor = const Color(0xFFC4B5FD);
    } else if (statusLower == 'completed') {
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

    final isFinalTodayDelivery = todayVisitStatus == 'completed' ||
        statusLower == 'completed' ||
        todayAttStatus == 'Confirmed' ||
        todayAttStatus == 'Auto-confirmed' ||
        todayAttStatus == 'Awaiting Resident' ||
        todayAttStatus == 'Disputed';
    String shortAddress = (item['address'] ?? '').toString().trim();
    if (shortAddress.isEmpty) {
      final savedAddr = _formatSavedAddress(savedLocationData);
      if (savedAddr != "No location saved") {
        shortAddress = savedAddr;
      }
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          final serviceData = item['service_data'] as Map<String, dynamic>?;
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
          ).then((_) => loadResidentServices());
        },
        borderRadius: BorderRadius.circular(14),
        child: Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isExtra ? Colors.orange.shade300 : const Color(0xFFE2E8F0),
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.03),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: themeColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(iconData, color: themeColor, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Title and wrapping badges (prevents horizontal overflow on narrow screens)
                    Text(
                      displayName,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0F172A),
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (isExtra)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.orange.shade50,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.orange.shade200),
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
                        if (isShared)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.teal.shade50,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.teal.shade200),
                            ),
                            child: Text(
                              sharedByName.isNotEmpty
                                  ? 'Friend: $sharedByName'
                                  : 'Shared',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: Colors.teal.shade800,
                              ),
                            ),
                          ),
                        if (isTodayDelayed)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.red.shade50,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.red.shade200),
                            ),
                            child: Text(
                              (todayDelayMinutes != null && todayDelayMinutes > 0)
                                  ? 'Delayed (+${todayDelayMinutes}m)'
                                  : 'Delayed',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: Colors.red.shade800,
                              ),
                            ),
                          ),
                        if (isTodayStopped)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.orange.shade50,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.orange.shade300),
                            ),
                            child: Text(
                              'Stopped',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: Colors.orange.shade900,
                              ),
                            ),
                          )
                        else
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: statusBgColor,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: statusBorderColor),
                            ),
                            child: Text(
                              statusText,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: statusTextColor,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),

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

                    // Timing & Quantity Wrap (allows multi-line wrap cleanly!)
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
                              Flexible(
                                child: Text(
                                  timeWindow,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.blueGrey.shade700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        if (quantity.isNotEmpty && !isGroupedRegularExtra)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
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
                                  size: 12,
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

                    // Address row (tap to expand/collapse full delivery address)
                    if (shortAddress.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Builder(
                        builder: (context) {
                          final addressKey =
                              '${item['request_id'] ?? ''}_${item['shift'] ?? ''}_${isExtra ? 'extra' : 'reg'}';
                          final isAddressExpanded =
                              _expandedAddressKeys.contains(addressKey);
                          return InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: () {
                              setState(() {
                                if (isAddressExpanded) {
                                  _expandedAddressKeys.remove(addressKey);
                                } else {
                                  _expandedAddressKeys.add(addressKey);
                                }
                              });
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 1),
                                    child: Icon(
                                      Icons.location_on_outlined,
                                      size: 13,
                                      color: Colors.blueGrey.shade400,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: Text(
                                      shortAddress,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: Colors.grey.shade600,
                                      ),
                                      maxLines: isAddressExpanded ? null : 1,
                                      overflow: isAddressExpanded
                                          ? TextOverflow.visible
                                          : TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (shortAddress.length > 20 ||
                                      isAddressExpanded) ...[
                                    const SizedBox(width: 2),
                                    Icon(
                                      isAddressExpanded
                                          ? Icons.keyboard_arrow_up_rounded
                                          : Icons.keyboard_arrow_down_rounded,
                                      size: 16,
                                      color: Colors.blueGrey.shade400,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                    if (isShared) ...[
                      const SizedBox(height: 5),
                      Text(
                        sharedByName.isNotEmpty
                            ? 'Receiving for friend $sharedByName • Delivered by $providerName'
                            : 'Receiving shared delivery • Delivered by $providerName',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.teal.shade800,
                        ),
                      ),
                    ],
                    if (canRateToday) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final saved = await showRatingDialog(
                              context,
                              attendanceId: todayAttId,
                              targetName: providerName,
                              targetRoleLabel: 'Provider',
                              existingRating: todayMyRating,
                            );
                            if (saved != null) {
                              await loadResidentServices();
                            }
                          },
                          icon: Icon(
                            todayMyRating != null
                                ? Icons.star_rounded
                                : Icons.star_outline_rounded,
                            size: 16,
                            color: Colors.amber.shade700,
                          ),
                          label: Text(
                            todayMyRating != null
                                ? 'Update Rating (${todayMyRating['stars']}★)'
                                : 'Rate Provider',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Colors.amber.shade900,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            side: BorderSide(color: Colors.amber.shade300),
                            padding: const EdgeInsets.symmetric(vertical: 7),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (isGroupedRegularExtra) ...[
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.orange.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.orange.shade200),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (quantity.isNotEmpty)
                              Wrap(
                                spacing: 6,
                                runSpacing: 2,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  const Text(
                                    'Regular:',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF334155),
                                    ),
                                  ),
                                  Text(
                                    quantity,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF0F172A),
                                    ),
                                  ),
                                ],
                              ),
                            for (final rawEx in extraItems) ...[
                              if (quantity.isNotEmpty) const SizedBox(height: 4),
                              Builder(
                                builder: (context) {
                                  final exQty = (rawEx['quantity'] ?? '')
                                      .toString()
                                      .trim();
                                  final exStatus = (rawEx['delivery_status'] ??
                                          rawEx['status'] ??
                                          '')
                                      .toString()
                                      .trim();
                                  final exLower = exStatus.toLowerCase();
                                  Color exBg = const Color(0xFFFFEDD5);
                                  Color exFg = Colors.deepOrange.shade800;
                                  Color exBorder = Colors.orange.shade200;
                                  if (exLower == 'completed' ||
                                      exLower == 'active' ||
                                      exLower == 'accepted') {
                                    exBg = const Color(0xFFDCFCE7);
                                    exFg = const Color(0xFF15803D);
                                    exBorder = const Color(0xFF86EFAC);
                                  } else if (exLower == 'arrived') {
                                    exBg = const Color(0xFFEDE9FE);
                                    exFg = const Color(0xFF6D28D9);
                                    exBorder = const Color(0xFFC4B5FD);
                                  } else if (exLower == 'pending') {
                                    exBg = const Color(0xFFFEF3C7);
                                    exFg = const Color(0xFFB45309);
                                    exBorder = const Color(0xFFFDE68A);
                                  } else if (exLower == 'rejected' ||
                                      exLower == 'cancelled' ||
                                      exLower == 'unable' ||
                                      exLower == 'stopped') {
                                    exBg = const Color(0xFFFEE2E2);
                                    exFg = const Color(0xFFB91C1C);
                                    exBorder = const Color(0xFFFCA5A5);
                                  }
                                  final exQtyLabel = (exQty.isEmpty ||
                                          exQty.toLowerCase() == 'extra service')
                                      ? 'Extra'
                                      : exQty;
                                  return Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        exQtyLabel == 'Extra'
                                            ? 'Extra'
                                            : 'Extra:',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.deepOrange.shade800,
                                        ),
                                      ),
                                      if (exQtyLabel != 'Extra')
                                        Text(
                                          exQtyLabel,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.deepOrange.shade900,
                                          ),
                                        ),
                                      if (exStatus.isNotEmpty)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: exBg,
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            border: Border.all(color: exBorder),
                                          ),
                                          child: Text(
                                            exStatus,
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.bold,
                                              color: exFg,
                                            ),
                                          ),
                                        ),
                                    ],
                                  );
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    if (!isExtra &&
                        !isShared &&
                        !isFinalTodayDelivery &&
                        serviceData != null &&
                        serviceData['request_id'] != null) ...[
                      const SizedBox(height: 8),
                      if (isTodayStopped && stopReason.isNotEmpty) ...[
                        Text(
                          'Stopped reason: $stopReason',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.orange.shade800,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 6),
                      ],
                      Builder(
                        builder: (context) {
                          final reqId = int.tryParse(serviceData['request_id'].toString());
                          final isBusy = reqId != null && _holdingRequestIds.contains(reqId);
                          return SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: isBusy ? null : () => _toggleTodayVisitHold(serviceData),
                              icon: isBusy
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : Icon(
                                      isTodayStopped
                                          ? Icons.play_arrow_rounded
                                          : Icons.pause_circle_outline,
                                      size: 16,
                                    ),
                              label: Text(
                                isBusy
                                    ? 'Updating...'
                                    : (isTodayStopped
                                        ? "Resume Today's Delivery"
                                        : "Hold / Stop Today's Delivery"),
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: isTodayStopped
                                    ? Colors.blue.shade700
                                    : Colors.orange.shade800,
                                side: BorderSide(
                                  color: isTodayStopped
                                      ? Colors.blue.shade300
                                      : Colors.orange.shade300,
                                ),
                                padding: const EdgeInsets.symmetric(vertical: 7),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Padding(
                padding: const EdgeInsets.only(top: 10),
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
    );
  }

  String _monthName(int month) {
    const months = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December'
    ];
    return months[month - 1];
  }

  Widget _dashboardButton(
    BuildContext context, {
    required IconData icon,
    required String title,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 65,
      child: ElevatedButton(
        onPressed: onTap,
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.blue,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          elevation: 1,
        ),
        child: Row(
          children: [
            Icon(icon, color: Colors.white, size: 28),
            const SizedBox(width: 15),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const Icon(Icons.arrow_forward_ios, color: Colors.white, size: 18),
          ],
        ),
      ),
    );
  }
}
