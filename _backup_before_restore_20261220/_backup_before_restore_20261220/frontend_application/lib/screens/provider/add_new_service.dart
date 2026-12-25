import 'package:flutter/material.dart';

import 'package:frontend_application/models/service_model.dart';
import 'package:frontend_application/services/ad_feature_config.dart';
import 'package:frontend_application/services/api_service.dart';
import 'package:frontend_application/services/global.dart';

import '../../models/provider_service_settings_model.dart';
import 'advertisement_payment_screen.dart';

typedef ProviderServiceApiGet = Future<dynamic> Function(String endpoint);
typedef ProviderServiceApiWrite = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
});

class AddNewService extends StatefulWidget {
  final String serviceType;

  // null = new record
  // not null = edit existing record
  final ProviderServiceSettingsModel? existingService;
  final Set<int>? existingActiveSubservices;
  final Set<int>? existingInactiveSubservices;
  final List<ProviderServiceSettingsModel>? existingInactiveOfferings;
  final ProviderServiceApiGet? apiGet;
  final ProviderServiceApiWrite? apiPost;
  final ProviderServiceApiWrite? apiPut;

  const AddNewService({
    super.key,
    required this.serviceType,
    this.existingService,
    this.existingActiveSubservices,
    this.existingInactiveSubservices,
    this.existingInactiveOfferings,
    this.apiGet,
    this.apiPost,
    this.apiPut,
  });

  @override
  State<AddNewService> createState() => _AddNewServiceState();
}

class _AddNewServiceState extends State<AddNewService> {
  // ============================================================
  // SERVICES & CATEGORIES
  // ============================================================

  final List<ServiceModel> _allSubServices = [];
  final List<ServiceModel> availableServices = [];
  final List<String> availableCategories = [
    "Milkman",
    "Garbage Collector",
    "Newspaper",
  ];

  String? selectedParentService;
  int? selectedServiceId;
  String selectedServiceName = "";

  // ============================================================
  // PRICE AND RADIUS
  // ============================================================

  final TextEditingController priceController = TextEditingController();

  final TextEditingController radiusController = TextEditingController();

  // ============================================================
  // DAYS
  // ============================================================

  final List<String> days = [
    "Monday",
    "Tuesday",
    "Wednesday",
    "Thursday",
    "Friday",
    "Saturday",
    "Sunday",
  ];

  final Map<String, bool> selectedDays = {};

  // ============================================================
  // SHIFTS
  // ============================================================

  final Map<String, List<int>> selectedShifts = {};

  final Map<int, String> shiftNames = {};

  bool isSaving = false;
  bool isLoading = true;
  String? serviceLoadError;
  String? shiftLoadError;
  Map<String, dynamic>? _latestAdRequest;
  bool _isLoadingAdStatus = false;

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

  String _canonicalDayName(String raw) {
    final key = raw.trim().toLowerCase();
    return _canonicalDayNames[key] ?? raw.trim();
  }

  String _normalizeShiftKey(String raw) {
    final s = raw.trim().toLowerCase();
    if (s == "morning" || s == "morning shift") return "morning";
    if (s == "afternoon" || s == "afternoon shift") return "afternoon";
    if (s == "evening" || s == "evening shift") return "evening";
    return s;
  }

  // ============================================================
  // INIT
  // ============================================================

  @override
  void initState() {
    super.initState();

    for (final day in days) {
      selectedDays[day] = false;
      selectedShifts[day] = [];
    }

    loadData();
    if (widget.existingService?.providerId != null && isAdsFeatureEnabled) {
      _loadAdvertisementStatus(widget.existingService!.providerId!);
    }
  }

  // ============================================================
  // LOAD EVERYTHING
  // ============================================================

  Future<void> loadData() async {
    await loadShiftSettings();
    await loadServiceOptions();

    if (mounted) {
      setState(() {
        isLoading = false;
      });
    }
  }

  // ============================================================
  // LOAD SUBSERVICES
  // ============================================================

  String _normalizeServiceName(String? name) {
    if (name == null) return "";
    final s = name.trim().toLowerCase();
    if (s.contains("milk")) return "Milkman";
    if (s.contains("garbage")) return "Garbage Collector";
    if (s.contains("news")) return "Newspaper";
    return name.trim();
  }

  Future<void> loadServiceOptions() async {
    try {
      if (currentUser == null) {
        serviceLoadError = "Please sign in again to load your services.";
        return;
      }

      final userId = currentUser!.userId;

      final result = widget.apiGet != null
          ? await widget.apiGet!("/api/provider/services/$userId")
          : await ApiService.get("/api/provider/services/$userId");

      final services = result["services"];

      if (services == null || services is! List) {
        serviceLoadError = "The server did not return your available services.";
        return;
      }

      final List<ServiceModel> serviceList = [];

      for (final item in services) {
        serviceList.add(
          ServiceModel(
            serviceId: item["id"] ?? 0,
            serviceName: item["name"]?.toString() ?? "",
            unit: item["unit"]?.toString() ?? "",
            category: item["service_name"]?.toString() ?? "",
          ),
        );
      }

      final dynamic rawCategories = result["categories"];
      if (rawCategories is List && rawCategories.isNotEmpty) {
        availableCategories.clear();
        for (final c in rawCategories) {
          if (c != null && c.toString().isNotEmpty) {
            availableCategories.add(c.toString());
          }
        }
      }

      // Determine initial parent service
      String? matchedCategory;
      final serverServiceName = _normalizeServiceName(result["service_name"]?.toString());
      final currentServiceName = _normalizeServiceName(currentUser?.serviceName);
      final widgetServiceName = _normalizeServiceName(widget.serviceType);

      final candidate = serverServiceName.isNotEmpty
          ? serverServiceName
          : (widgetServiceName.isNotEmpty
              ? widgetServiceName
              : currentServiceName);

      if (candidate.isNotEmpty && availableCategories.contains(candidate)) {
        matchedCategory = candidate;
      } else if (availableCategories.isNotEmpty) {
        matchedCategory = availableCategories.first;
      }

      if (!mounted) return;

      setState(() {
        _allSubServices.clear();
        _allSubServices.addAll(serviceList);
        selectedParentService = matchedCategory;
        updateFilteredServices();
      });

      // EDIT MODE
      if (widget.existingService != null) {
        final existing = widget.existingService!;

        selectedServiceId = existing.subserviceId;
        selectedServiceName = existing.subserviceName;

        // Try to match parent category of existing service
        for (final s in _allSubServices) {
          if (s.serviceId == selectedServiceId && s.category.isNotEmpty) {
            selectedParentService = s.category;
            updateFilteredServices();
            selectedServiceId = existing.subserviceId;
            selectedServiceName = existing.subserviceName;
            break;
          }
        }

        _applyOfferingValues(existing);
      }
    } catch (e) {
      debugPrint("LOAD SERVICE OPTIONS ERROR: $e");
      serviceLoadError = "Could not load services: $e";
    }
  }

  void _applyOfferingValues(ProviderServiceSettingsModel existing) {
    if (existing.unitPrice > 0) {
      priceController.text = existing.unitPrice.toString();
    }
    if (existing.serviceRadiusKm > 0) {
      radiusController.text = existing.serviceRadiusKm.toString();
    }

    for (final day in days) {
      selectedDays[day] = false;
      selectedShifts[day] = [];
    }

    // Build case-insensitive lookup of existing day -> shift IDs
    final Map<String, List<int>> normalizedExisting = {};
    for (final entry in existing.dayShifts.entries) {
      final canonicalDay = _canonicalDayName(entry.key);
      normalizedExisting.putIfAbsent(canonicalDay, () => []);
      for (final sid in entry.value) {
        if (!normalizedExisting[canonicalDay]!.contains(sid)) {
          normalizedExisting[canonicalDay]!.add(sid);
        }
      }
    }

    for (final day in days) {
      final rawIds = normalizedExisting[day];
      if (rawIds == null || rawIds.isEmpty) continue;

      final resolvedIds = <int>[];
      for (final rawId in rawIds) {
        if (shiftNames.containsKey(rawId)) {
          if (!resolvedIds.contains(rawId)) resolvedIds.add(rawId);
        } else {
          // Match via shift label if provider's shift_id changed across environments
          final rawLabel = existing.shiftLabels[rawId];
          if (rawLabel != null && rawLabel.trim().isNotEmpty) {
            final targetKey = _normalizeShiftKey(rawLabel);
            for (final kv in shiftNames.entries) {
              if (_normalizeShiftKey(kv.value) == targetKey &&
                  !resolvedIds.contains(kv.key)) {
                resolvedIds.add(kv.key);
                break;
              }
            }
          }
        }
      }

      selectedDays[day] = true;
      selectedShifts[day] = resolvedIds.isNotEmpty ? resolvedIds : List<int>.from(rawIds);
    }
  }

  void updateFilteredServices() {
    availableServices.clear();
    if (selectedParentService != null && selectedParentService!.isNotEmpty) {
      final filtered = _allSubServices.where(
        (s) => s.category.isEmpty || s.category.toLowerCase() == selectedParentService!.toLowerCase(),
      ).toList();
      availableServices.addAll(filtered);
    } else {
      availableServices.addAll(_allSubServices);
    }

    if (selectedServiceId != null &&
        !availableServices.any((s) => s.serviceId == selectedServiceId)) {
      selectedServiceId = null;
      selectedServiceName = "";
    }

    serviceLoadError = availableServices.isEmpty
        ? "No subservices found for ${selectedParentService ?? 'selected category'}."
        : null;
  }

  Future<void> retryLoadServiceOptions() async {
    setState(() {
      isLoading = true;
      serviceLoadError = null;
    });

    await loadServiceOptions();

    if (mounted) {
      setState(() {
        isLoading = false;
      });
    }
  }

  // ============================================================
  // LOAD EXISTING SHIFT DATA
  // ============================================================

  Future<void> loadShiftSettings() async {
    try {
      if (currentUser == null) {
        return;
      }

      final userId = currentUser!.userId;
      final result = widget.apiGet != null
          ? await widget.apiGet!("/api/provider/shifts/$userId")
          : await ApiService.get("/api/provider/shifts/$userId");
      final shifts = result["shifts"];

      if (shifts is! List) {
        throw Exception("Provider shifts were not returned by the server.");
      }

      final loadedShiftNames = <int, String>{};
      for (final shift in shifts) {
        final shiftId = int.tryParse(shift["shift_id"].toString());
        final title =
            shift["label"]?.toString() ?? shift["title"]?.toString() ?? "";

        if (shiftId != null && title.isNotEmpty) {
          loadedShiftNames[shiftId] = title;
        }
      }

      if (!mounted) return;

      setState(() {
        shiftLoadError = loadedShiftNames.isEmpty
            ? "No shifts are configured for this provider."
            : null;
        shiftNames
          ..clear()
          ..addAll(loadedShiftNames);
      });
    } catch (e) {
      debugPrint("LOAD SHIFT ERROR: $e");

      if (mounted) {
        setState(() {
          shiftLoadError = "Could not load provider shifts. Please retry.";
        });
        showMessage("Could not load provider shifts: $e");
      }
    }
  }

  // ============================================================
  // SELECT / UNSELECT DAY
  // ============================================================

  void toggleDay(String day, bool value) {
    setState(() {
      selectedDays[day] = value;

      if (!value) {
        selectedShifts[day] = [];
      }
    });
  }

  // ============================================================
  // SELECT / UNSELECT SHIFT
  // ============================================================

  void toggleShift(String day, int shiftId, bool value) {
    setState(() {
      if (value) {
        if (!selectedShifts[day]!.contains(shiftId)) {
          selectedShifts[day]!.add(shiftId);
        }
      } else {
        selectedShifts[day]!.remove(shiftId);
      }
    });
  }

  // ============================================================
  // SAVE
  // ============================================================

  Future<void> saveService({bool reactivateIfExists = false}) async {
    // ----------------------------------------------------------
    // VALIDATION
    // ----------------------------------------------------------

    if (selectedServiceId == null) {
      showMessage("Please select a service.");
      return;
    }

    final bool isDuplicate = widget.existingService == null &&
        (widget.existingActiveSubservices?.contains(selectedServiceId) ?? false);

    if (isDuplicate) {
      showMessage("You already have an active offering for this service. Please edit your existing offering.");
      return;
    }

    final bool isInactive = widget.existingService == null &&
        (widget.existingInactiveSubservices?.contains(selectedServiceId) ?? false);

    final bool shouldReactivate = reactivateIfExists || isInactive;

    if (priceController.text.trim().isEmpty) {
      showMessage("Please enter unit price.");
      return;
    }

    if (radiusController.text.trim().isEmpty) {
      showMessage("Please enter service radius.");
      return;
    }

    final double? price = double.tryParse(priceController.text.trim());

    if (price == null || price <= 0) {
      showMessage("Please enter a valid unit price greater than zero.");
      return;
    }

    final int? radius = int.tryParse(radiusController.text.trim());

    if (radius == null || radius <= 0) {
      showMessage("Please enter a valid service radius greater than zero.");
      return;
    }

    // ----------------------------------------------------------
    // CHECK DAYS
    // ----------------------------------------------------------

    bool hasDay = false;

    for (final day in days) {
      if (selectedDays[day] == true) {
        hasDay = true;

        if (selectedShifts[day]!.isEmpty) {
          showMessage("Please select at least one shift for $day.");
          return;
        }
      }
    }

    if (!hasDay) {
      showMessage("Please select at least one available day.");
      return;
    }

    // ----------------------------------------------------------
    // PREPARE DAY / SHIFT DATA
    // ----------------------------------------------------------

    if (shiftNames.isEmpty) {
      showMessage("Shifts are still loading or unavailable. Please retry loading shifts.");
      return;
    }

    final List<Map<String, dynamic>> dayShiftData = [];

    for (final day in days) {
      if (selectedDays[day] == true) {
        for (final shiftId in selectedShifts[day]!) {
          dayShiftData.add({
            "day_title": day,
            "shift_id": shiftId,
            if (shiftNames[shiftId] != null) "shift_title": shiftNames[shiftId],
          });
        }
      }
    }

    // ----------------------------------------------------------
    // CURRENT USER
    // ----------------------------------------------------------

    if (currentUser == null) {
      showMessage("User is not logged in.");
      return;
    }

    final userId = currentUser!.userId;

    // ----------------------------------------------------------
    // SEND TO BACKEND
    // ----------------------------------------------------------

    setState(() {
      isSaving = true;
    });

    try {
      final body = {
        "user_id": userId,
        "subservice_id": selectedServiceId,
        "service_radius_km": radius,
        "unit_price": price,
        "day_shifts": dayShiftData,
        "reactivate_if_exists": shouldReactivate,
      };

      Map<String, dynamic> result;

      // ========================================================
      // NEW RECORD (OR REACTIVATION OF INACTIVE ROW)
      // ========================================================

      if (widget.existingService == null) {
        result = widget.apiPost != null
            ? await widget.apiPost!("/api/provider/service", body: body)
            : await ApiService.post("/api/provider/service", body: body);
      }
      // ========================================================
      // EDIT EXISTING RECORD (UPDATES BY RECORD ID)
      // ========================================================
      else {
        result = widget.apiPut != null
            ? await widget.apiPut!(
                "/api/provider/service/${widget.existingService!.providerId}",
                body: body,
              )
            : await ApiService.put(
                "/api/provider/service/${widget.existingService!.providerId}",
                body: body,
              );
      }

      if (!mounted) return;

      setState(() {
        isSaving = false;
      });

      if (result["success"] == true) {
        if (selectedParentService != null &&
            (currentUser?.serviceName == null || currentUser!.serviceName!.isEmpty)) {
          currentUser?.serviceName = selectedParentService;
        }

        showMessage(
          result["message"]?.toString() ?? "Service saved successfully.",
        );

        final savedOfferingId = widget.existingService?.providerId ??
            int.tryParse((result["provider_id"] ??
                        (result["service"] is Map
                            ? result["service"]["provider_id"]
                            : null) ??
                        "")
                    .toString());

        if (widget.existingService == null &&
            isAdsFeatureEnabled &&
            savedOfferingId != null &&
            savedOfferingId > 0) {
          final wantAd = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text("Promote This Service?"),
              content: const Text(
                "Your service is saved. Would you like to request an advertisement for this service? (No money is transferred through this app.)",
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text("Not Now"),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1565C0),
                    foregroundColor: Colors.white,
                  ),
                  child: const Text("Request Advertisement"),
                ),
              ],
            ),
          );
          if (wantAd == true && mounted) {
            await _openRequestAdDialog(savedOfferingId);
          }
        }

        if (mounted) {
          Navigator.pop(context, true);
        }
      } else {
        showMessage(result["message"]?.toString() ?? "Could not save service.");
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        isSaving = false;
      });

      debugPrint("SAVE SERVICE ERROR: $e");

      if (e is ApiException && e.statusCode == 409) {
        final conflictType = e.data is Map ? e.data["conflict_type"]?.toString() : null;
        if (conflictType == "ALREADY_ACTIVE") {
          showDialog(
            context: context,
            builder: (context) => AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: Row(
                children: const [
                  Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 28),
                  SizedBox(width: 8),
                  Text("Service Already Active"),
                ],
              ),
              content: Text(e.message),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text("Close"),
                ),
                ElevatedButton(
                  onPressed: () {
                    Navigator.pop(context);
                    Navigator.pop(context); // Go back to My Services
                  },
                  child: const Text("Go to My Services"),
                ),
              ],
            ),
          );
          return;
        } else if (conflictType == "INACTIVE_EXISTS") {
          showDialog(
            context: context,
            builder: (context) => AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: Row(
                children: const [
                  Icon(Icons.play_circle_outline, color: Colors.green, size: 28),
                  SizedBox(width: 8),
                  Text("Reactivate Offering"),
                ],
              ),
              content: Text(e.message),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text("Cancel"),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white),
                  onPressed: () {
                    Navigator.pop(context);
                    saveService(reactivateIfExists: true);
                  },
                  child: const Text("Reactivate & Save"),
                ),
              ],
            ),
          );
          return;
        }
      }

      showMessage(e.toString().replaceAll("Exception: ", ""));
    }
  }

  // ============================================================
  // LOAD & DISPLAY ADVERTISEMENT STATUS FOR THIS SERVICE
  // ============================================================

  Future<void> _loadAdvertisementStatus(int offeringId) async {
    final userId = currentUser?.userId;
    if (!isAdsFeatureEnabled || userId == null) return;
    if (mounted) setState(() => _isLoadingAdStatus = true);
    try {
      final res = widget.apiGet != null
          ? await widget.apiGet!('/api/ads/requests?user_id=$userId')
          : await ApiService.get(
              '/api/ads/requests',
              queryParameters: {'user_id': '$userId'},
              headers: {'x-user-id': '$userId'},
            );
      Map<String, dynamic>? matched;
      if (res is Map && res['requests'] is List) {
        for (final raw in (res['requests'] as List)) {
          if (raw is! Map) continue;
          final rOfferingId = int.tryParse(
            (raw['provider_offering_id'] ?? raw['provider_id'] ?? '').toString(),
          );
          if (rOfferingId == offeringId) {
            matched = Map<String, dynamic>.from(raw);
            break; // Backend returns newest first (ORDER BY ad_request_id DESC)
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _latestAdRequest = matched;
        _isLoadingAdStatus = false;
      });
    } catch (_) {
      if (mounted) setState(() => _isLoadingAdStatus = false);
    }
  }

  Color _adStatusColor(String status) {
    switch (status) {
      case 'Active':
        return Colors.green.shade700;
      case 'Pending Admin Review':
        return Colors.orange.shade800;
      case 'Waiting for Demo Payment':
        return Colors.blue.shade700;
      case 'Payment Submitted — Waiting for Admin Approval':
        return Colors.purple.shade700;
      case 'Rejected':
      case 'Payment Rejected':
        return Colors.red.shade700;
      default:
        return Colors.grey.shade700;
    }
  }

  String _formatAdDate(String raw) {
    final parsed = DateTime.tryParse(raw.trim());
    if (parsed == null) return raw.length >= 10 ? raw.substring(0, 10) : raw;
    final local = parsed.isUtc ? parsed.toLocal() : parsed;
    final mm = local.month.toString().padLeft(2, '0');
    final dd = local.day.toString().padLeft(2, '0');
    return '${local.year}-$mm-$dd';
  }

  String _fmtAdNum(dynamic raw) {
    final v = double.tryParse((raw ?? '').toString());
    if (v == null) return (raw ?? '0').toString();
    return v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(2);
  }

  Widget _buildAdvertisementStatusSection(int offeringId) {
    if (_isLoadingAdStatus && _latestAdRequest == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: LinearProgressIndicator(minHeight: 2),
      );
    }

    final req = _latestAdRequest;
    final status = (req?['status'] ?? '').toString().trim();
    final canRequestNew = req == null ||
        status == 'Rejected' ||
        status == 'Expired';
    final canPay = status == 'Waiting for Demo Payment' ||
        status == 'Payment Rejected';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (req != null) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _adStatusColor(status).withValues(alpha: 0.35),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Advertisement Status',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF1E293B),
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _adStatusColor(status).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    status,
                    softWrap: true,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: _adStatusColor(status),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Duration: ${req['duration_days'] ?? 0} days',
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade800),
                ),
                Text(
                  'Total amount: Rs. ${_fmtAdNum(req['final_amount'] ?? req['calculated_amount'])}',
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade800),
                ),
                if ((req['activated_at'] ?? '').toString().trim().isNotEmpty)
                  Text(
                    'Start date: ${_formatAdDate(req['activated_at'].toString())}',
                    style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                  ),
                if ((req['expires_at'] ?? '').toString().trim().isNotEmpty)
                  Text(
                    'End date: ${_formatAdDate(req['expires_at'].toString())}',
                    style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                  ),
                if ((req['admin_message'] ?? '').toString().trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    "Admin's note: ${req['admin_message'].toString().trim()}",
                    style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                  ),
                ],
                if (canPay) ...[
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: () async {
                        final adId = int.tryParse(
                          (req['ad_request_id'] ?? '').toString(),
                        );
                        if (adId == null) return;
                        final paid = await Navigator.of(context).push<bool>(
                          MaterialPageRoute(
                            builder: (_) => AdvertisementPaymentScreen(
                              adRequestId: adId,
                              apiGet: widget.apiGet != null
                                  ? (e, {queryParameters, headers}) {
                                      final qp = queryParameters;
                                      final url = (qp != null && qp.isNotEmpty)
                                          ? '$e?${Uri(queryParameters: qp).query}'
                                          : e;
                                      return widget.apiGet!(url);
                                    }
                                  : null,
                              apiPost: widget.apiPost != null
                                  ? (e, {body, headers}) =>
                                      widget.apiPost!(e, body: body)
                                  : null,
                            ),
                          ),
                        );
                        if (paid == true && mounted) {
                          await _loadAdvertisementStatus(offeringId);
                        }
                      },
                      icon: const Icon(Icons.account_balance_wallet_outlined, size: 18),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF1565C0),
                        foregroundColor: Colors.white,
                      ),
                      label: Text(
                        status == 'Payment Rejected'
                            ? 'Resubmit Payment'
                            : 'Pay Rs. ${_fmtAdNum(req['final_amount'] ?? req['calculated_amount'])}',
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
        if (canRequestNew)
          SizedBox(
            width: double.infinity,
            height: 48,
            child: OutlinedButton.icon(
              onPressed: isSaving
                  ? null
                  : () => _openRequestAdDialog(offeringId),
              icon: const Icon(Icons.campaign_outlined),
              label: const Text(
                "Request Advertisement",
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFF1565C0),
                side: const BorderSide(color: Color(0xFF1565C0)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
      ],
    );
  }

  // ============================================================
  // REQUEST ADVERTISEMENT FOR THIS SERVICE (SIMULATED DEMO)
  // ============================================================

  Future<void> _openRequestAdDialog(int offeringId) async {
    if (!isAdsFeatureEnabled) return;
    final userId = currentUser?.userId;
    if (userId == null) {
      showMessage("User is not logged in.");
      return;
    }

    double? ratePerDay;
    try {
      final settingsRes = widget.apiGet != null
          ? await widget.apiGet!('/api/ads/settings')
          : await ApiService.get('/api/ads/settings');
      if (settingsRes is Map && settingsRes['settings'] is Map) {
        final s = settingsRes['settings'] as Map;
        if (s['pricing_available'] == true && s['price_per_day'] != null) {
          ratePerDay = double.tryParse(s['price_per_day'].toString());
        }
      }
    } catch (_) {
      ratePerDay = null;
    }

    if (!mounted) return;
    if (ratePerDay == null || ratePerDay <= 0) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text("Request Advertisement"),
          content: const Text("Advertisement pricing is not available yet."),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text("OK"),
            ),
          ],
        ),
      );
      return;
    }

    final resultMessage = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _RequestAdvertisementDialog(
        serviceName: selectedServiceName.isNotEmpty
            ? selectedServiceName
            : widget.serviceType,
        ratePerDay: ratePerDay!,
        offeringId: offeringId,
        userId: userId,
        apiPost: widget.apiPost,
      ),
    );
    if (!mounted || resultMessage == null || resultMessage.isEmpty) return;
    showMessage(resultMessage);
    await _loadAdvertisementStatus(offeringId);
  }

  // ============================================================
  // MESSAGE
  // ============================================================

  void showMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  // ============================================================
  // SHIFT CHECKBOXES
  // ============================================================

  Widget shiftOptions(String day) {
    if (selectedDays[day] != true) {
      return const SizedBox();
    }

    if (shiftNames.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(left: 55, right: 10, bottom: 12),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  shiftLoadError ?? "No shifts are configured for this provider.",
                  style: const TextStyle(color: Colors.red, fontSize: 13),
                ),
              ),
              TextButton(
                onPressed: loadShiftSettings,
                child: const Text("Retry"),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(left: 55, right: 10, bottom: 12),
      child: Column(
        children: [
          for (final shiftId in shiftNames.keys) shiftCheckbox(day, shiftId),
        ],
      ),
    );
  }

  Widget shiftCheckbox(String day, int shiftId) {
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,

      dense: true,

      title: Text(shiftNames[shiftId]!),

      value: selectedShifts[day]!.contains(shiftId),

      onChanged: (value) {
        toggleShift(day, shiftId, value ?? false);
      },
    );
  }

  // ============================================================
  // BUILD
  // ============================================================

  @override
  Widget build(BuildContext context) {
    final bool editMode = widget.existingService != null;

    return Scaffold(
      appBar: AppBar(
        title: Text(editMode ? "Edit Service" : "Add New Service"),

        backgroundColor: Colors.blue,

        foregroundColor: Colors.white,
      ),

      body: isLoading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),

              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,

                children: [
                  // ==================================================
                  // MAIN SERVICE
                  // ==================================================

                  Text(
                    widget.serviceType,
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                    ),
                  ),

                  const SizedBox(height: 6),

                  Text(
                    editMode
                        ? "Modify your service details."
                        : "Set up the service you provide.",
                    style: const TextStyle(color: Colors.grey),
                  ),

                  const SizedBox(height: 25),

                  // ==================================================
                  // PARENT SERVICE CATEGORY
                  // ==================================================
                  const Text(
                    "Service Category",
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),

                  const SizedBox(height: 8),

                  DropdownButtonFormField<String>(
                    key: ValueKey("category_$selectedParentService"),
                    initialValue: availableCategories.contains(selectedParentService)
                        ? selectedParentService
                        : null,

                    decoration: InputDecoration(
                      hintText: "Select service category",
                      filled: true,
                      fillColor: Colors.white,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),

                    items: availableCategories.map((category) {
                      return DropdownMenuItem<String>(
                        value: category,
                        child: Text(category),
                      );
                    }).toList(),

                    onChanged: (value) {
                      setState(() {
                        selectedParentService = value;
                        selectedServiceId = null;
                        selectedServiceName = "";
                        updateFilteredServices();
                      });
                    },
                  ),

                  const SizedBox(height: 20),

                  // ==================================================
                  // SUBSERVICE
                  // ==================================================
                  const Text(
                    "Sub Service",
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),

                  const SizedBox(height: 8),

                  DropdownButtonFormField<int>(
                    key: ValueKey("subservice_${selectedParentService}_$selectedServiceId"),
                    initialValue:
                        availableServices.any(
                          (service) => service.serviceId == selectedServiceId,
                        )
                        ? selectedServiceId
                        : null,

                    decoration: InputDecoration(
                      hintText: "Select sub service",

                      filled: true,

                      fillColor: Colors.white,

                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),

                    items: availableServices.map((service) {
                      final unitSuffix = service.unit.isNotEmpty ? " (${service.unit})" : "";
                      return DropdownMenuItem<int>(
                        value: service.serviceId,

                        child: Text("${service.serviceName}$unitSuffix"),
                      );
                    }).toList(),

                    onChanged: availableServices.isEmpty
                        ? null
                        : (value) {
                            setState(() {
                              selectedServiceId = value;

                              for (final service in availableServices) {
                                if (service.serviceId == value) {
                                  selectedServiceName = service.serviceName;

                                  break;
                                }
                              }

                              if (widget.existingService == null &&
                                  value != null &&
                                  widget.existingInactiveOfferings != null) {
                                for (final inactive in widget.existingInactiveOfferings!) {
                                  if (inactive.subserviceId == value) {
                                    _applyOfferingValues(inactive);
                                    break;
                                  }
                                }
                              }
                            });
                          },
                  ),

                  if (widget.existingService == null &&
                      (widget.existingActiveSubservices?.contains(selectedServiceId) ?? false)) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.amber.shade50,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.amber.shade400),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.warning_amber_rounded, color: Colors.amber.shade900, size: 20),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  "You already offer this service actively.",
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: Colors.amber.shade900,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            "Duplicate active offerings are not allowed. Please edit your existing service offering instead.",
                            style: TextStyle(color: Colors.grey.shade800, fontSize: 12),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: () => Navigator.pop(context),
                            icon: const Icon(Icons.arrow_back, size: 16),
                            label: const Text("Go to My Services to Edit"),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.amber.shade900,
                              side: BorderSide(color: Colors.amber.shade700),
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ] else if (widget.existingService == null &&
                      (widget.existingInactiveSubservices?.contains(selectedServiceId) ?? false)) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.blue.shade50,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.blue.shade200),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.info_outline, color: Colors.blue.shade800, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              "This service was previously offered and is currently inactive. Saving will reactivate this offering with your updated settings without creating a duplicate record.",
                              style: TextStyle(color: Colors.blue.shade900, fontSize: 13),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  if (serviceLoadError != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      serviceLoadError!,
                      style: const TextStyle(color: Colors.red),
                    ),
                    if (currentUser != null)
                      TextButton(
                        onPressed: retryLoadServiceOptions,
                        child: const Text("Retry"),
                      ),
                  ],

                  const SizedBox(height: 20),

                  // ==================================================
                  // UNIT PRICE
                  // ==================================================
                  const Text(
                    "Unit Price",
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),

                  const SizedBox(height: 8),

                  TextField(
                    controller: priceController,

                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),

                    decoration: InputDecoration(
                      hintText: "Enter unit price",

                      prefixText: "Rs. ",

                      filled: true,

                      fillColor: Colors.white,

                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),

                  const SizedBox(height: 20),

                  // ==================================================
                  // SERVICE RADIUS
                  // ==================================================
                  const Text(
                    "Service Radius",
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),

                  const SizedBox(height: 8),

                  TextField(
                    controller: radiusController,

                    keyboardType: TextInputType.number,

                    decoration: InputDecoration(
                      hintText: "Enter service radius",

                      suffixText: "km",

                      filled: true,

                      fillColor: Colors.white,

                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),

                  const SizedBox(height: 25),

                  // ==================================================
                  // AVAILABLE DAYS
                  // ==================================================
                  const Text(
                    "Available Days & Shifts",
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),

                  const SizedBox(height: 8),

                  Material(
                    color: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: Colors.grey.shade300),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: days.map((day) {
                        final isSelected = selectedDays[day] == true;

                        return Column(
                          children: [
                            CheckboxListTile(
                              title: Text(day),

                              value: isSelected,

                              activeColor: Colors.blue,

                              onChanged: (value) {
                                toggleDay(day, value ?? false);
                              },
                            ),

                            shiftOptions(day),
                          ],
                        );
                      }).toList(),
                    ),
                  ),

                  const SizedBox(height: 30),

                  // ==================================================
                  // SAVE
                  // ==================================================
                  SizedBox(
                    width: double.infinity,

                    height: 52,

                    child: Builder(
                      builder: (context) {
                        final bool isDuplicate = widget.existingService == null &&
                            (widget.existingActiveSubservices?.contains(selectedServiceId) ?? false);
                        final bool isInactive = widget.existingService == null &&
                            (widget.existingInactiveSubservices?.contains(selectedServiceId) ?? false);

                        return ElevatedButton(
                          onPressed: (isSaving || isDuplicate) ? null : () => saveService(),

                          style: ElevatedButton.styleFrom(
                            backgroundColor: isInactive ? Colors.green.shade700 : Colors.blue.shade700,
                            foregroundColor: Colors.white,
                            disabledBackgroundColor: Colors.grey.shade300,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),

                          child: isSaving
                              ? const SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                    strokeWidth: 2,
                                  ),
                                )
                              : Text(
                                  isDuplicate
                                      ? "Already Active (Edit Existing)"
                                      : isInactive
                                          ? "Reactivate & Save Service"
                                          : editMode
                                              ? "Update Service"
                                              : "Save Service",
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                        );
                      },
                    ),
                  ),

                  if (editMode &&
                      isAdsFeatureEnabled &&
                      widget.existingService?.providerId != null) ...[
                    const SizedBox(height: 12),
                    _buildAdvertisementStatusSection(
                      widget.existingService!.providerId!,
                    ),
                  ],

                  const SizedBox(height: 30),
                ],
              ),
            ),
    );
  }

  // ============================================================
  // DISPOSE
  // ============================================================

  @override
  void dispose() {
    priceController.dispose();
    radiusController.dispose();

    super.dispose();
  }
}

/// Owns the duration [TextEditingController] so it is disposed strictly after
/// the dialog route's exit animation completes and the [TextField] unmounts.
class _RequestAdvertisementDialog extends StatefulWidget {
  final String serviceName;
  final double ratePerDay;
  final int offeringId;
  final int userId;
  final ProviderServiceApiWrite? apiPost;

  const _RequestAdvertisementDialog({
    required this.serviceName,
    required this.ratePerDay,
    required this.offeringId,
    required this.userId,
    this.apiPost,
  });

  @override
  State<_RequestAdvertisementDialog> createState() =>
      _RequestAdvertisementDialogState();
}

class _RequestAdvertisementDialogState
    extends State<_RequestAdvertisementDialog> {
  final TextEditingController _durationCtrl = TextEditingController(text: '7');
  bool _submitting = false;
  String? _inlineError;

  @override
  void dispose() {
    _durationCtrl.dispose();
    super.dispose();
  }

  String _formatAmount(double value) {
    if (value == value.roundToDouble()) return value.round().toString();
    return value.toStringAsFixed(2);
  }

  Future<void> _submit(int days) async {
    if (_submitting || days < 1 || days > 365) return;
    setState(() {
      _submitting = true;
      _inlineError = null;
    });
    try {
      final body = {
        'provider_user_id': widget.userId,
        'provider_offering_id': widget.offeringId,
        'duration_days': days,
      };
      final res = widget.apiPost != null
          ? await widget.apiPost!('/api/ads/requests', body: body)
          : await ApiService.post(
              '/api/ads/requests',
              body: body,
              headers: {'x-user-id': '${widget.userId}'},
            );
      if (!mounted) return;
      final msg =
          res['message']?.toString() ?? 'Advertisement request submitted.';
      Navigator.of(context).pop(msg);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _inlineError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final days = int.tryParse(_durationCtrl.text.trim()) ?? 0;
    final total = days > 0 ? widget.ratePerDay * days : 0.0;
    final rateLabel = _formatAmount(widget.ratePerDay);
    final totalLabel = _formatAmount(total);

    return AlertDialog(
      title: const Text("Request Advertisement"),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Service: ${widget.serviceName}",
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text("Rate: Rs. $rateLabel / day"),
            const SizedBox(height: 12),
            TextField(
              controller: _durationCtrl,
              enabled: !_submitting,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: "Duration (days)",
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {
                _inlineError = null;
              }),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFE3F2FD),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "Estimated Amount: Rs. $totalLabel",
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF1565C0),
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    "No money is transferred through this app.",
                    style: TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
            if (_inlineError != null && _inlineError!.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                _inlineError!,
                style: TextStyle(
                  color: Colors.red.shade700,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text("Cancel"),
        ),
        ElevatedButton(
          onPressed:
              (_submitting || days < 1 || days > 365) ? null : () => _submit(days),
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF1565C0),
            foregroundColor: Colors.white,
          ),
          child: Text(_submitting ? "Sending..." : "Submit Request"),
        ),
      ],
    );
  }
}
