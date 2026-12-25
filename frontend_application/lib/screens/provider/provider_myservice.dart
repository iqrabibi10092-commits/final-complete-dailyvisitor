import 'package:flutter/material.dart';

import '../../models/provider_service_settings_model.dart';
import '../../services/api_service.dart';

import 'package:frontend_application/services/global.dart';

import 'add_new_service.dart';
import 'provider_price_revisions_screen.dart';

class ProviderServices extends StatefulWidget {
  final String serviceType;
  final String providerName;
  final Future<dynamic> Function(String endpoint)? apiGet;
  final Future<dynamic> Function(String endpoint, {Map<String, dynamic>? body})?
  apiPatch;

  const ProviderServices({
    super.key,
    required this.serviceType,
    required this.providerName,
    this.apiGet,
    this.apiPatch,
  });

  @override
  State<ProviderServices> createState() => _MyServicesState();
}

class _MyServicesState extends State<ProviderServices> {
  bool isLoading = true;
  String? errorMessage;

  List<ProviderServiceSettingsModel> activeServices = [];
  List<ProviderServiceSettingsModel> inactiveServices = [];

  @override
  void initState() {
    super.initState();
    loadServices();
  }

  // ============================================================
  // LOAD PROVIDER SERVICES
  // ============================================================

  Future<void> loadServices() async {
    try {
      setState(() {
        isLoading = true;
        errorMessage = null;
      });

      final userId = currentUser?.userId;
      if (userId == null) {
        setState(() {
          isLoading = false;
          errorMessage = "Please log in to view your services.";
        });
        return;
      }

      // Fetch all services for the provider (returns active_services and inactive_services)
      final result = widget.apiGet != null
          ? await widget.apiGet!("/api/provider/$userId")
          : await ApiService.get("/api/provider/$userId");

      if (result is Map && result["success"] == true) {
        final List rawActive = result["active_services"] ?? [];
        final List rawInactive = result["inactive_services"] ?? [];

        // If structured lists were not provided, fallback to legacy services list
        if (rawActive.isEmpty &&
            rawInactive.isEmpty &&
            result["services"] is List) {
          final List fallback = result["services"];
          final allBuilt = buildServices(fallback);
          activeServices = allBuilt.where((s) => s.isActive).toList();
          inactiveServices = allBuilt.where((s) => !s.isActive).toList();
        } else {
          activeServices = buildServices(rawActive);
          inactiveServices = buildServices(rawInactive);
        }
      }

      if (!mounted) return;
      setState(() {
        isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        isLoading = false;
        errorMessage = e.toString();
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text("Error loading services: $e")));
    }
  }

  // ============================================================
  // CONVERT API DATA INTO SERVICE LIST
  // ============================================================

  static const Map<String, String> _canonicalDayNames = {
    "monday": "Monday",
    "mon": "Monday",
    "tuesday": "Tuesday",
    "tue": "Tuesday",
    "tues": "Tuesday",
    "wednesday": "Wednesday",
    "wed": "Wednesday",
    "thursday": "Thursday",
    "thu": "Thursday",
    "thur": "Thursday",
    "thurs": "Thursday",
    "friday": "Friday",
    "fri": "Friday",
    "saturday": "Saturday",
    "sat": "Saturday",
    "sunday": "Sunday",
    "sun": "Sunday",
  };

  static const List<String> _weekdayOrder = [
    "Monday",
    "Tuesday",
    "Wednesday",
    "Thursday",
    "Friday",
    "Saturday",
    "Sunday",
  ];

  String _canonicalDayName(String raw) {
    final key = raw.trim().toLowerCase();
    return _canonicalDayNames[key] ?? raw.trim();
  }

  List<ProviderServiceSettingsModel> buildServices(List data) {
    final Map<int, ProviderServiceSettingsModel> serviceMap = {};

    for (final item in data) {
      if (item is! Map) continue;
      final int? providerId = item["provider_id"];
      if (providerId == null) continue;

      if (!serviceMap.containsKey(providerId)) {
        final bool active =
            item["is_active"] == true ||
            item["is_active"] == 1 ||
            item["is_active"] == "1";

        serviceMap[providerId] = ProviderServiceSettingsModel(
          providerId: providerId,
          subserviceId: item["subservice_id"],
          subserviceName: item["subservice_name"] ?? "",
          unit: item["unit"]?.toString() ?? "",
          unitPrice:
              double.tryParse(item["unit_price"]?.toString() ?? "0") ?? 0,
          serviceRadiusKm:
              int.tryParse(item["service_radius_km"]?.toString() ?? "0") ?? 0,
          isActive: active,
          activeCommitments:
              int.tryParse(item["active_commitments"]?.toString() ?? "0") ?? 0,
          dayShifts: {},
          shiftLabels: {},
        );
      }

      final shiftId = item["shift_id"] != null
          ? int.tryParse(item["shift_id"].toString())
          : null;
      final shiftTitle = item["shift_title"]?.toString();
      if (shiftId != null && shiftTitle != null && shiftTitle.isNotEmpty) {
        serviceMap[providerId]!.shiftLabels[shiftId] = shiftTitle;
      }

      final rawDay = item["day_title"]?.toString();
      if (rawDay != null && rawDay.trim().isNotEmpty && shiftId != null) {
        final day = _canonicalDayName(rawDay);
        serviceMap[providerId]!.dayShifts.putIfAbsent(day, () => []);
        if (!serviceMap[providerId]!.dayShifts[day]!.contains(shiftId)) {
          serviceMap[providerId]!.dayShifts[day]!.add(shiftId);
        }
      }

      // If item contains pre-grouped day_shifts and shift_labels from backend
      if (item["day_shifts"] is Map) {
        final Map rawDays = item["day_shifts"];
        for (final entry in rawDays.entries) {
          final String d = _canonicalDayName(entry.key.toString());
          if (d.isEmpty || entry.value is! List) continue;
          serviceMap[providerId]!.dayShifts.putIfAbsent(d, () => []);
          for (final x in (entry.value as List)) {
            final parsedId = int.tryParse(x.toString());
            if (parsedId != null &&
                !serviceMap[providerId]!.dayShifts[d]!.contains(parsedId)) {
              serviceMap[providerId]!.dayShifts[d]!.add(parsedId);
            }
          }
        }
      }
      if (item["shift_labels"] is Map) {
        final Map rawLabels = item["shift_labels"];
        for (final entry in rawLabels.entries) {
          final int? sid = int.tryParse(entry.key.toString());
          if (sid != null) {
            serviceMap[providerId]!.shiftLabels[sid] = entry.value.toString();
          }
        }
      }
    }

    return serviceMap.values.toList();
  }

  // ============================================================
  // ADD NEW SERVICE
  // ============================================================

  Future<void> openAddService() async {
    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => AddNewService(
          serviceType: widget.serviceType,
          existingService: null,
          existingActiveSubservices: activeServices
              .map((s) => s.subserviceId)
              .whereType<int>()
              .toSet(),
          existingInactiveSubservices: inactiveServices
              .map((s) => s.subserviceId)
              .whereType<int>()
              .toSet(),
          existingInactiveOfferings: inactiveServices,
        ),
      ),
    );

    if (result == true) {
      loadServices();
    }
  }

  // ============================================================
  // EDIT SERVICE
  // ============================================================

  Future<void> openEditService(ProviderServiceSettingsModel service) async {
    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => AddNewService(
          serviceType: widget.serviceType,
          existingService: service,
          existingActiveSubservices: activeServices
              .where((s) => s.providerId != service.providerId)
              .map((s) => s.subserviceId)
              .whereType<int>()
              .toSet(),
          existingInactiveSubservices: inactiveServices
              .where((s) => s.providerId != service.providerId)
              .map((s) => s.subserviceId)
              .whereType<int>()
              .toSet(),
          existingInactiveOfferings: inactiveServices
              .where((s) => s.providerId != service.providerId)
              .toList(),
        ),
      ),
    );

    if (result == true) {
      loadServices();
    }
  }

  // ============================================================
  // END SERVICE FOR ONE RESIDENT / STOP SERVICE FOR ALL
  // ============================================================

  Future<void> confirmEndForOneResident(
    ProviderServiceSettingsModel service,
  ) async {
    final pid = service.providerId;
    if (pid == null) return;
    List<Map<String, dynamic>> residents = [];
    try {
      final res = widget.apiGet != null
          ? await widget.apiGet!('/api/provider/service/$pid/active-residents')
          : await ApiService.get(
              '/api/provider/service/$pid/active-residents',
              headers: {
                if (currentUser?.userId != null)
                  'x-user-id': '${currentUser!.userId}',
              },
            );
      if (res is Map && res['residents'] is List) {
        residents = (res['residents'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load active residents: $e')),
      );
      return;
    }

    if (!mounted) return;
    if (residents.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No active regular residents for this service.'),
        ),
      );
      return;
    }

    final resultMsg = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _EndOneResidentDialog(
        serviceName: service.subserviceName,
        providerId: pid,
        residents: residents,
        apiPost: widget.apiPatch != null
            ? (endpoint, body) => widget.apiPatch!(endpoint, body: body)
            : (endpoint, body) => ApiService.post(
                  endpoint,
                  body: body,
                  headers: {
                    if (currentUser?.userId != null)
                      'x-user-id': '${currentUser!.userId}',
                  },
                ),
      ),
    );
    if (!mounted || resultMsg == null || resultMsg.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(resultMsg)),
    );
    await loadServices();
  }

  Future<void> confirmDeactivateService(
    ProviderServiceSettingsModel service,
  ) async {
    final pid = service.providerId;
    if (pid == null) return;
    int activeRegularCount = service.activeCommitments;
    int acceptedExtraCount = 0;
    try {
      final res = widget.apiGet != null
          ? await widget.apiGet!('/api/provider/service/$pid/active-residents')
          : await ApiService.get(
              '/api/provider/service/$pid/active-residents',
              headers: {
                if (currentUser?.userId != null)
                  'x-user-id': '${currentUser!.userId}',
              },
            );
      if (res is Map) {
        activeRegularCount =
            (res['active_regular_count'] as num?)?.toInt() ?? activeRegularCount;
        acceptedExtraCount =
            (res['accepted_extra_count'] as num?)?.toInt() ?? 0;
      }
    } catch (_) {}

    if (!mounted) return;
    final resultMsg = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _StopServiceForAllDialog(
        serviceName: service.subserviceName,
        providerId: pid,
        activeRegularCount: activeRegularCount,
        acceptedExtraCount: acceptedExtraCount,
        onConfirm: (reason) async {
          final body = {
            'user_id': currentUser?.userId,
            'reason': reason,
          };
          final result = widget.apiPatch != null
              ? await widget.apiPatch!(
                  '/api/provider/service/$pid/deactivate',
                  body: body,
                )
              : await ApiService.patch(
                  '/api/provider/service/$pid/deactivate',
                  body: body,
                  headers: {
                    if (currentUser?.userId != null)
                      'x-user-id': '${currentUser!.userId}',
                  },
                );
          return (result is Map && result['message'] != null)
              ? result['message'].toString()
              : 'Service stopped successfully.';
        },
      ),
    );
    if (!mounted || resultMsg == null || resultMsg.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(resultMsg), backgroundColor: Colors.orange.shade800),
    );
    await loadServices();
  }

  // ============================================================
  // REACTIVATE SERVICE
  // ============================================================

  Future<void> confirmReactivateService(
    ProviderServiceSettingsModel service,
  ) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: Row(
            children: const [
              Icon(Icons.play_circle_outline, color: Colors.green, size: 28),
              SizedBox(width: 10),
              Text("Reactivate Service"),
            ],
          ),
          content: Text(
            "Reactivate \"${service.subserviceName}\"?\n\nIt will be restored to your active services and residents will be able to discover and book it again.",
            style: const TextStyle(fontSize: 15),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text("Cancel"),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.green.shade700,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: () => Navigator.pop(context, true),
              child: const Text("Reactivate"),
            ),
          ],
        );
      },
    );

    if (confirmed != true) return;

    try {
      setState(() => isLoading = true);
      final result = widget.apiPatch != null
          ? await widget.apiPatch!(
              "/api/provider/service/${service.providerId}/reactivate",
              body: {"user_id": currentUser?.userId},
            )
          : await ApiService.patch(
              "/api/provider/service/${service.providerId}/reactivate",
              body: {"user_id": currentUser?.userId},
            );

      if (!mounted) return;
      final msg = result is Map && result["message"] != null
          ? result["message"].toString()
          : "Service reactivated successfully.";

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: Colors.green.shade700),
      );

      await loadServices();
    } catch (e) {
      if (!mounted) return;
      setState(() => isLoading = false);

      if (e is ApiException && e.statusCode == 409) {
        showDialog(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text("Reactivation Conflict"),
            content: Text(e.message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text("OK"),
              ),
            ],
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Could not reactivate service: $e"),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  // ============================================================
  // MAIN UI
  // ============================================================

  @override
  Widget build(BuildContext context) {
    final bool totalEmpty = activeServices.isEmpty && inactiveServices.isEmpty;

    return Scaffold(
      appBar: AppBar(
        title: const Text("My Services"),
        backgroundColor: Colors.blue.shade700,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Price Revisions',
            icon: const Icon(Icons.local_offer_outlined, size: 22),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const ProviderPriceRevisionsScreen(),
                ),
              ).then((_) => loadServices());
            },
          ),
        ],
      ),

      body: isLoading
          ? const Center(child: CircularProgressIndicator())
          : errorMessage != null && totalEmpty
          ? buildErrorScreen()
          : totalEmpty
          ? buildEmptyScreen()
          : RefreshIndicator(
              onRefresh: loadServices,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // Provider info header
                  buildHeader(),

                  const SizedBox(height: 20),

                  // ==========================================
                  // SECTION 1: ACTIVE SERVICES
                  // ==========================================
                  buildSectionHeader(
                    title: "Active Services",
                    count: activeServices.length,
                    icon: Icons.check_circle_outline,
                    iconColor: Colors.green.shade700,
                  ),

                  const SizedBox(height: 10),

                  if (activeServices.isEmpty)
                    buildEmptyActiveCard()
                  else
                    ...activeServices.map(
                      (service) => buildActiveServiceCard(service),
                    ),

                  const SizedBox(height: 25),

                  // ==========================================
                  // SECTION 2: INACTIVE SERVICES
                  // ==========================================
                  buildSectionHeader(
                    title: "Inactive Services",
                    count: inactiveServices.length,
                    icon: Icons.pause_circle_outline,
                    iconColor: Colors.grey.shade700,
                  ),

                  const SizedBox(height: 10),

                  if (inactiveServices.isEmpty)
                    buildEmptyInactiveCard()
                  else
                    ...inactiveServices.map(
                      (service) => buildInactiveServiceCard(service),
                    ),

                  const SizedBox(height: 20),
                ],
              ),
            ),

      floatingActionButton: !totalEmpty
          ? FloatingActionButton.extended(
              onPressed: openAddService,
              icon: const Icon(Icons.add),
              label: const Text("Add New"),
              backgroundColor: Colors.blue.shade700,
              foregroundColor: Colors.white,
            )
          : null,
    );
  }

  // ============================================================
  // HEADER
  // ============================================================

  Widget buildHeader() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.blue.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.blue.shade100),
      ),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: Colors.blue.shade700,
            radius: 24,
            child: const Icon(Icons.storefront, color: Colors.white, size: 26),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.serviceType,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  widget.providerName.isNotEmpty
                      ? widget.providerName
                      : "Manage your offered services and availability.",
                  style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // SECTION HEADER
  // ============================================================

  Widget buildSectionHeader({
    required String title,
    required int count,
    required IconData icon,
    required Color iconColor,
  }) {
    return Row(
      children: [
        Icon(icon, color: iconColor, size: 22),
        const SizedBox(width: 8),
        Text(
          title,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: iconColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            count.toString(),
            style: TextStyle(
              color: iconColor,
              fontWeight: FontWeight.bold,
              fontSize: 12,
            ),
          ),
        ),
      ],
    );
  }

  // ============================================================
  // EMPTY SCREENS & CARDS
  // ============================================================

  Widget buildErrorScreen() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(30),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 60, color: Colors.red),
            const SizedBox(height: 15),
            Text(
              "Could not load services",
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              errorMessage ?? "Unknown error",
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade700),
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: loadServices,
              icon: const Icon(Icons.refresh),
              label: const Text("Retry"),
            ),
          ],
        ),
      ),
    );
  }

  Widget buildEmptyScreen() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(30),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.miscellaneous_services_outlined,
              size: 75,
              color: Colors.blue.shade400,
            ),
            const SizedBox(height: 20),
            const Text(
              "No services offered yet",
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 10),
            Text(
              "Start by adding the services you provide to residents.",
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade700),
            ),
            const SizedBox(height: 25),
            ElevatedButton.icon(
              onPressed: openAddService,
              icon: const Icon(Icons.add),
              label: const Text("Add New Service"),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blue.shade700,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget buildEmptyActiveCard() {
    return Card(
      elevation: 0,
      color: Colors.grey.shade100,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.grey.shade300),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Icon(Icons.info_outline, color: Colors.grey.shade600, size: 30),
            const SizedBox(height: 8),
            const Text(
              "No active services",
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            const SizedBox(height: 4),
            Text(
              "Add a new offering or reactivate an offering below.",
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  Widget buildEmptyInactiveCard() {
    return Card(
      elevation: 0,
      color: Colors.grey.shade50,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Text(
            "No inactive services",
            style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
          ),
        ),
      ),
    );
  }

  // ============================================================
  // ACTIVE SERVICE CARD
  // ============================================================

  Widget buildActiveServiceCard(ProviderServiceSettingsModel service) {
    final unitSuffix = service.unit.isNotEmpty ? " / ${service.unit}" : "";

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.green.shade200, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Row 1: Title and Active Badge
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    service.subserviceName,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.green.shade50,
                    border: Border.all(color: Colors.green.shade300),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: Colors.green.shade600,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        "Active",
                        style: TextStyle(
                          color: Colors.green.shade800,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            const SizedBox(height: 8),

            // Price and Radius Pills
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Chip(
                  // avatar: const Icon(Icons.attach_money, size: 18, color: Colors.blue),
                  label: Text(
                    "Rs. ${service.unitPrice.toStringAsFixed(service.unitPrice.truncateToDouble() == service.unitPrice ? 0 : 2)}$unitSuffix",
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                  backgroundColor: Colors.blue.shade50,
                  visualDensity: VisualDensity.compact,
                ),
                Chip(
                  avatar: const Icon(
                    Icons.location_on_outlined,
                    size: 18,
                    color: Colors.indigo,
                  ),
                  label: Text(
                    "${service.serviceRadiusKm} km radius",
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                  backgroundColor: Colors.indigo.shade50,
                  visualDensity: VisualDensity.compact,
                ),
                if (service.activeCommitments > 0)
                  Chip(
                    avatar: Icon(
                      Icons.assignment,
                      size: 18,
                      color: Colors.teal.shade800,
                    ),
                    label: Text(
                      "${service.activeCommitments} commitments",
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        color: Colors.teal.shade900,
                      ),
                    ),
                    backgroundColor: Colors.teal.shade50,
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),

            const Divider(height: 20),

            // Days & Shifts
            if (service.dayShifts.isNotEmpty) buildDayShiftList(service),

            const SizedBox(height: 14),

            // Actions: Edit, End for One Resident, and Stop for All
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => openEditService(service),
                        icon: const Icon(Icons.edit, size: 18),
                        label: const Text("Edit"),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.blue.shade700,
                          side: BorderSide(color: Colors.blue.shade300),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => confirmEndForOneResident(service),
                        icon: const Icon(Icons.person_off_outlined, size: 16),
                        label: const Text(
                          "End Resident",
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.deepOrange.shade700,
                          side: BorderSide(color: Colors.deepOrange.shade300),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => confirmDeactivateService(service),
                  icon: Icon(
                    Icons.pause_circle_outline,
                    size: 16,
                    color: Colors.red.shade700,
                  ),
                  label: Text(
                    "Stop Service for All",
                    style: TextStyle(color: Colors.orange.shade900),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: Colors.orange.shade300),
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
    );
  }

  // ============================================================
  // INACTIVE SERVICE CARD
  // ============================================================

  Widget buildInactiveServiceCard(ProviderServiceSettingsModel service) {
    final unitSuffix = service.unit.isNotEmpty ? " / ${service.unit}" : "";

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: Colors.grey.shade50,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.grey.shade300, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Row 1: Title and Inactive Badge
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    service.subserviceName,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Colors.grey.shade800,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade200,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: Colors.grey.shade600,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        "Inactive",
                        style: TextStyle(
                          color: Colors.grey.shade700,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            const SizedBox(height: 8),

            // Price and Radius
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Chip(
                  label: Text(
                    "Rs. ${service.unitPrice.toStringAsFixed(service.unitPrice.truncateToDouble() == service.unitPrice ? 0 : 2)}$unitSuffix",
                  ),
                  backgroundColor: Colors.grey.shade200,
                  visualDensity: VisualDensity.compact,
                ),
                Chip(
                  label: Text("${service.serviceRadiusKm} km radius"),
                  backgroundColor: Colors.grey.shade200,
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),

            const Divider(height: 20),

            // Days & Shifts
            if (service.dayShifts.isNotEmpty) buildDayShiftList(service),

            const SizedBox(height: 14),

            // Actions: Edit and Reactivate
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => openEditService(service),
                    icon: const Icon(Icons.edit, size: 18),
                    label: const Text("Edit"),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.grey.shade700,
                      side: BorderSide(color: Colors.grey.shade400),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () => confirmReactivateService(service),
                    icon: const Icon(Icons.play_circle_outline, size: 18),
                    label: const Text("ReSubscribe"),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade700,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // DAY + SHIFT DISPLAY
  // ============================================================

  Widget buildDayShiftList(ProviderServiceSettingsModel service) {
    final sortedEntries = service.dayShifts.entries.toList()
      ..sort((a, b) {
        final idxA = _weekdayOrder.indexOf(_canonicalDayName(a.key));
        final idxB = _weekdayOrder.indexOf(_canonicalDayName(b.key));
        final orderA = idxA == -1 ? 99 : idxA;
        final orderB = idxB == -1 ? 99 : idxB;
        return orderA.compareTo(orderB);
      });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "Available Days:",
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 13,
            color: Colors.grey.shade800,
          ),
        ),
        const SizedBox(height: 6),
        ...sortedEntries.map((entry) {
          final day = entry.key;
          final shifts = entry.value
              .map(
                (shiftId) => service.shiftLabels[shiftId] ?? "Shift $shiftId",
              )
              .join(", ");

          return Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text("• ", style: TextStyle(fontWeight: FontWeight.bold)),
                Text(
                  "$day: ",
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                Expanded(
                  child: Text(
                    shifts,
                    style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }
}

class _EndOneResidentDialog extends StatefulWidget {
  final String serviceName;
  final int providerId;
  final List<Map<String, dynamic>> residents;
  final Future<dynamic> Function(String endpoint, Map<String, dynamic> body)
      apiPost;

  const _EndOneResidentDialog({
    required this.serviceName,
    required this.providerId,
    required this.residents,
    required this.apiPost,
  });

  @override
  State<_EndOneResidentDialog> createState() => _EndOneResidentDialogState();
}

class _EndOneResidentDialogState extends State<_EndOneResidentDialog> {
  final TextEditingController _reasonCtrl = TextEditingController();
  int? _selectedRequestId;
  bool _submitting = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    if (widget.residents.isNotEmpty) {
      _selectedRequestId =
          int.tryParse(widget.residents.first['request_id'].toString());
    }
  }

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    if (_submitting) return;
    final reason = _reasonCtrl.text.trim();
    if (_selectedRequestId == null) {
      setState(() => _errorText = 'Please select a resident.');
      return;
    }
    if (reason.isEmpty) {
      setState(() => _errorText = 'Please enter a reason.');
      return;
    }
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      final res = await widget.apiPost(
        '/api/provider/service/${widget.providerId}/end-resident',
        {'request_id': _selectedRequestId, 'reason': reason},
      );
      if (!mounted) return;
      final msg = res is Map && res['message'] != null
          ? res['message'].toString()
          : 'Service ended for selected resident.';
      Navigator.of(context).pop(msg);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorText = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('End Service for One Resident'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Service: ${widget.serviceName}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<int>(
              initialValue: _selectedRequestId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Select resident',
                border: OutlineInputBorder(),
              ),
              items: widget.residents.map((r) {
                final reqId = int.parse(r['request_id'].toString());
                final name = (r['resident_name'] ?? 'Resident').toString();
                final shift = (r['shift'] ?? '').toString().trim();
                return DropdownMenuItem<int>(
                  value: reqId,
                  child: Text(
                    shift.isNotEmpty ? '$name ($shift)' : name,
                    overflow: TextOverflow.ellipsis,
                  ),
                );
              }).toList(),
              onChanged: _submitting
                  ? null
                  : (v) => setState(() => _selectedRequestId = v),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _reasonCtrl,
              enabled: !_submitting,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Reason',
                border: OutlineInputBorder(),
              ),
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 8),
              Text(
                _errorText!,
                style: TextStyle(color: Colors.red.shade700, fontSize: 12.5),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _submitting ? null : _confirm,
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.deepOrange.shade700,
            foregroundColor: Colors.white,
          ),
          child: Text(_submitting ? 'Ending...' : 'End for Resident'),
        ),
      ],
    );
  }
}

class _StopServiceForAllDialog extends StatefulWidget {
  final String serviceName;
  final int providerId;
  final int activeRegularCount;
  final int acceptedExtraCount;
  final Future<String> Function(String reason) onConfirm;

  const _StopServiceForAllDialog({
    required this.serviceName,
    required this.providerId,
    required this.activeRegularCount,
    required this.acceptedExtraCount,
    required this.onConfirm,
  });

  @override
  State<_StopServiceForAllDialog> createState() =>
      _StopServiceForAllDialogState();
}

class _StopServiceForAllDialogState extends State<_StopServiceForAllDialog> {
  final TextEditingController _reasonCtrl = TextEditingController();
  bool _submitting = false;
  String? _errorText;

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      final msg = await widget.onConfirm(_reasonCtrl.text.trim());
      if (!mounted) return;
      Navigator.of(context).pop(msg);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorText = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Stop Service for All Residents'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Stop "${widget.serviceName}" from accepting new requests?',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              '${widget.activeRegularCount} active regular subscription(s) will be affected and each resident will be notified separately.',
              style: TextStyle(color: Colors.grey.shade800, fontSize: 13),
            ),
            if (widget.acceptedExtraCount > 0) ...[
              const SizedBox(height: 6),
              Text(
                '${widget.acceptedExtraCount} already-accepted one-time/extra delivery(s) will remain preserved.',
                style: TextStyle(color: Colors.blueGrey.shade700, fontSize: 12.5),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _reasonCtrl,
              enabled: !_submitting,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Reason (sent to affected residents)',
                border: OutlineInputBorder(),
              ),
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 8),
              Text(
                _errorText!,
                style: TextStyle(color: Colors.red.shade700, fontSize: 12.5),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _submitting ? null : _confirm,
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.orange.shade800,
            foregroundColor: Colors.white,
          ),
          child: Text(_submitting ? 'Stopping...' : 'Stop Service'),
        ),
      ],
    );
  }
}
