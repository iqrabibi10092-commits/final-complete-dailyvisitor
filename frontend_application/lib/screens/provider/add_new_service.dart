import 'package:flutter/material.dart';

import 'package:frontend_application/models/service_model.dart';
import 'package:frontend_application/services/api_service.dart';
import 'package:frontend_application/services/global.dart';

import '../../models/provider_service_settings_model.dart';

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

        Navigator.pop(context, true);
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
