import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../models/provider_customer_model.dart';
import '../../models/provider_location_history_model.dart';
import '../../services/api_service.dart';
import '../../services/global.dart';
import '../../services/map_search_service.dart';
import '../../widgets/map_search_bar.dart';
import '../../widgets/offline_aware_tile_layers.dart';
import '../../widgets/profile_avatar.dart';
import 'provider_google_map_screen.dart';

typedef ApiGetFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

typedef ApiPostFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

class ProviderIAmHereScreen extends StatefulWidget {
  final ApiGetFn? apiGet;
  final ApiPostFn? apiPost;
  final LatLng? initialLocation;
  final int? targetResidentId;
  final int? targetRequestId;
  final String? targetServiceName;
  final String? targetDate;
  final bool autoStartSimulation;

  const ProviderIAmHereScreen({
    super.key,
    this.apiGet,
    this.apiPost,
    this.initialLocation,
    this.targetResidentId,
    this.targetRequestId,
    this.targetServiceName,
    this.targetDate,
    this.autoStartSimulation = false,
  });

  @override
  State<ProviderIAmHereScreen> createState() => ProviderIAmHereScreenState();
}

class ProviderIAmHereScreenState extends State<ProviderIAmHereScreen> {
  LatLng? selectedLocation;
  LatLng? lastSavedLocation;
  LatLng? serviceAreaCenter;
  bool hasCheckedSavedBaseLocation = false;
  bool isSavingLocation = false;
  late final MapController _mapController;

  List<ProviderCustomerModel> activeCustomers = [];
  List<Map<String, dynamic>> _activeServices = [];
  int? _activeVisitResidentId;
  int? _activeVisitSubServiceId;
  int? _activeVisitProviderId;
  String? _activeVisitServiceName;
  String? _missingDestinationNotice;
  bool isLoadingData = true;
  String? loadError;
  ProviderCustomerModel? selectedCustomer;
  LatLng? _searchedLocation;
  String? _searchedPlaceTitle;
  Timer? _simTimer;
  bool _isSimulating = false;
  ProviderCustomerModel? _simTarget;

  // Default camera center (Rawalpindi City Center) — view only, never saved as selection
  static const LatLng _defaultCenter = LatLng(33.5970, 73.0550);

  @override
  void initState() {
    super.initState();
    _mapController = MapController();
    if (widget.initialLocation != null) {
      selectedLocation = widget.initialLocation;
    }
    loadData();
  }

  @override
  void dispose() {
    _simTimer?.cancel();
    _mapController.dispose();
    super.dispose();
  }

  // ============================================================
  // LOAD PROVIDER'S LATEST SAVED LOCATION & ACTIVE CUSTOMERS
  // ============================================================
  Future<void> loadData() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      if (mounted) {
        setState(() {
          isLoadingData = false;
          loadError = "Provider account could not be identified.";
        });
      }
      return;
    }

    setState(() {
      isLoadingData = true;
      loadError = null;
    });

    try {
      final getter = widget.apiGet ??
          (endpoint, {queryParameters, headers}) => ApiService.get(
                endpoint,
                queryParameters: queryParameters,
                headers: headers,
              );

      // 1. Retrieve latest saved Provider location
      LatLng? savedLoc;
      try {
        final locRes = await getter(
          '/api/provider/location-history',
          queryParameters: {'provider_user_id': '$userId'},
        );
        if (locRes is Map && locRes['history'] is List) {
          final historyList = (locRes['history'] as List)
              .whereType<Map>()
              .map((item) => ProviderLocationHistoryModel.fromJson(
                  Map<String, dynamic>.from(item)))
              .toList();
          if (historyList.isNotEmpty) {
            final latest = historyList.first;
            savedLoc = LatLng(latest.latitude, latest.longitude);
          }
        }
      } catch (_) {
        // Fallback or ignore if history request fails
      }

      // 1b. Retrieve provider's saved base/service location (service-area circle centre)
      LatLng? baseLoc;
      try {
        final baseRes = await getter(
          '/api/provider/location/$userId',
          headers: {'x-user-id': '$userId'},
        );
        if (baseRes is Map && baseRes['location'] is Map) {
          final locMap = Map<String, dynamic>.from(baseRes['location'] as Map);
          final bLat = double.tryParse((locMap['latitude'] ?? '').toString());
          final bLon = double.tryParse((locMap['longitude'] ?? '').toString());
          if (bLat != null && bLon != null) {
            baseLoc = LatLng(bLat, bLon);
          }
        }
      } catch (_) {}

      // 1c. Retrieve provider's active services & configured service radii
      List<Map<String, dynamic>> activeServicesList = [];
      try {
        final svcRes = await getter(
          '/api/provider/$userId',
          headers: {'x-user-id': '$userId'},
        );
        if (svcRes is Map) {
          final rawList = svcRes['active_services'] is List
              ? svcRes['active_services'] as List
              : (svcRes['services'] is List ? svcRes['services'] as List : const []);
          activeServicesList = rawList
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .where((m) => m['is_active'] == null || m['is_active'] == true || m['is_active'] == 1)
              .toList();
        }
      } catch (_) {}

      Map<String, dynamic>? matchedSharedVisit;
      int? visitResidentId;
      int? visitSubServiceId;
      int? visitProviderId;
      String? visitServiceName;
      try {
        final visitsRes = await getter(
          '/api/visits/provider/$userId',
          queryParameters: widget.targetDate != null
              ? {'date': widget.targetDate!}
              : null,
          headers: {'x-user-id': '$userId'},
        );
        if (visitsRes is Map && visitsRes['visits'] is List) {
          final visitsList = (visitsRes['visits'] as List)
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList();
          final activeList = visitsList.where((v) {
            final st = (v['status'] ?? '').toString().trim().toLowerCase();
            return st == 'in progress' || st == 'arrived';
          }).toList();
          Map<String, dynamic>? matchedVisit;
          if (widget.targetRequestId != null) {
            matchedVisit = activeList
                .where((v) => int.tryParse((v['request_id'] ?? '').toString()) == widget.targetRequestId)
                .firstOrNull;
          }
          matchedVisit ??= widget.targetResidentId != null
              ? activeList
                  .where((v) =>
                      int.tryParse((v['deliver_to_user_id'] ?? '').toString()) ==
                          widget.targetResidentId ||
                      int.tryParse((v['resident_id'] ?? '').toString()) ==
                          widget.targetResidentId)
                  .firstOrNull
              : null;
          matchedVisit ??= activeList.firstOrNull;

          // Also resolve shared delivery recipient even when viewing a Pending/Scheduled visit on targetDate
          matchedSharedVisit = visitsList.where((v) {
            if (v['is_shared_delivery'] != true) return false;
            if (widget.targetRequestId != null &&
                int.tryParse((v['request_id'] ?? '').toString()) ==
                    widget.targetRequestId) {
              return true;
            }
            if (widget.targetResidentId != null &&
                int.tryParse((v['deliver_to_user_id'] ?? '').toString()) ==
                    widget.targetResidentId) {
              return true;
            }
            return false;
          }).firstOrNull;
          if (matchedVisit != null) {
            final isSharedDeliv = matchedVisit['is_shared_delivery'] == true;
            if (isSharedDeliv) matchedSharedVisit = matchedVisit;
            visitResidentId = (isSharedDeliv && matchedVisit['deliver_to_user_id'] != null)
                ? int.tryParse(matchedVisit['deliver_to_user_id'].toString())
                : int.tryParse((matchedVisit['resident_id'] ?? '').toString());
            visitSubServiceId = int.tryParse((matchedVisit['sub_service_id'] ?? '').toString());
            visitProviderId = int.tryParse((matchedVisit['provider_id'] ?? '').toString());
            final rawSName = (matchedVisit['sub_service_name'] ??
                    matchedVisit['service'] ??
                    matchedVisit['service_name'] ??
                    '')
                .toString()
                .trim();
            if (rawSName.isNotEmpty) visitServiceName = rawSName;
          }
        }
      } catch (_) {}

      // 2. Retrieve active subscribed customers for this authenticated provider
      List<ProviderCustomerModel> customersList = [];
      try {
        final custRes = await getter(
          '/api/provider/customers/$userId',
          headers: {'x-user-id': '$userId'},
        );
        if (custRes is Map && custRes['customers'] is List) {
          customersList = (custRes['customers'] as List)
              .whereType<Map>()
              .map((item) {
                final map = Map<String, dynamic>.from(item);
                if (map['address'] is Map) {
                  map['address'] =
                      Map<String, dynamic>.from(map['address'] as Map);
                }
                return ProviderCustomerModel.fromJson(map);
              })
              .where((c) => c.hasValidCoordinates)
              .toList();
        }
      } catch (_) {
        // Fallback or ignore if customers request fails
      }

      // 2b. If a shared delivery to R2 is present (who may not be a direct subscriber),
      // include R2 on the map using R2's own saved coordinates; show a clear notice if missing.
      String? missingDestNotice;
      if (matchedSharedVisit != null) {
        final r2Id = visitResidentId ??
            int.tryParse((matchedSharedVisit['deliver_to_user_id'] ?? '').toString());
        final r2Name =
            (matchedSharedVisit['deliver_to_name'] ?? 'Shared Recipient').toString();
        final r2Lat =
            double.tryParse((matchedSharedVisit['resident_lat'] ?? '').toString());
        final r2Lon =
            double.tryParse((matchedSharedVisit['resident_lon'] ?? '').toString());
        if (r2Lat == null || r2Lon == null) {
          missingDestNotice =
              'Delivery location coordinates for $r2Name are unavailable. Cannot show destination on map.';
        } else if (r2Id != null &&
            !customersList.any((c) => c.residentId == r2Id)) {
          final r2Addr = (matchedSharedVisit['destination_address'] ??
                  matchedSharedVisit['resident_address'] ??
                  'Shared delivery location')
              .toString();
          customersList.add(
            ProviderCustomerModel.fromJson({
              'resident_id': r2Id,
              'resident_name': r2Name,
              'resident_address': r2Addr,
              'resident_lat': r2Lat,
              'resident_lon': r2Lon,
              'address': {
                'title': matchedSharedVisit['house_name'] ?? r2Name,
                'area': matchedSharedVisit['area'],
                'city': matchedSharedVisit['city'],
                'latitude': r2Lat,
                'longitude': r2Lon,
                'formatted_address': r2Addr,
              },
              'services': [
                {
                  'request_id': matchedSharedVisit['request_id'],
                  'service_name': matchedSharedVisit['sub_service_name'] ??
                      matchedSharedVisit['service'] ??
                      'Shared Service',
                  'display_service': matchedSharedVisit['service'] ?? 'Shared Service',
                  'status': 'Accepted',
                },
              ],
            }),
          );
        }
      }

      if (!mounted) return;

      setState(() {
        isLoadingData = false;
        lastSavedLocation = savedLoc;
        serviceAreaCenter = baseLoc;
        hasCheckedSavedBaseLocation = true;
        _activeServices = activeServicesList;
        _activeVisitResidentId = visitResidentId ??
            (widget.autoStartSimulation ? widget.targetResidentId : null);
        _activeVisitSubServiceId = visitSubServiceId;
        _activeVisitProviderId = visitProviderId;
        _activeVisitServiceName = visitServiceName ??
            (widget.autoStartSimulation ? widget.targetServiceName : null);
        _missingDestinationNotice = missingDestNotice;
        selectedLocation = widget.initialLocation ?? savedLoc;
        activeCustomers = customersList;
        if (widget.targetResidentId != null) {
          selectedCustomer = customersList
              .where((c) => c.residentId == widget.targetResidentId)
              .firstOrNull;
        }
        selectedCustomer ??= customersList.isNotEmpty ? customersList.first : null;
      });

      if (widget.autoStartSimulation && selectedCustomer != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _startRideSimulation(selectedCustomer!);
        });
      }

      // Move camera to provider location or saved base location or first customer location or default center
      WidgetsBinding.instance.addPostFrameCallback((_) {
        try {
          final target = selectedLocation ??
              serviceAreaCenter ??
              (activeCustomers.isNotEmpty
                  ? LatLng(activeCustomers.first.address.latitude!,
                      activeCustomers.first.address.longitude!)
                  : _defaultCenter);
          _mapController.move(target, 14.0);
        } catch (_) {}
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        isLoadingData = false;
        loadError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  // ============================================================
  // AUTO-SAVE LOCATION ON MAP TAP
  // ============================================================
  void handleMapTap(LatLng point) {
    if (isSavingLocation) return;

    // Prevent duplicate request if tapping the same point
    if (lastSavedLocation != null) {
      final double dLat = (point.latitude - lastSavedLocation!.latitude).abs();
      final double dLon = (point.longitude - lastSavedLocation!.longitude).abs();
      if (dLat < 0.00005 && dLon < 0.00005) {
        return;
      }
    }

    setState(() {
      selectedLocation = point;
      selectedCustomer = null; // dismiss any customer popup on tap
    });

    try {
      _mapController.move(point, _mapController.camera.zoom);
    } catch (_) {}

    _autoSaveLocation(point);
  }

  void _stopRideSimulation({String? message}) {
    _simTimer?.cancel();
    _simTimer = null;
    if (!mounted) return;
    setState(() {
      _isSimulating = false;
      _simTarget = null;
    });
    if (message != null) {
      _showMessage(message, isError: false);
    }
  }

  int? get _effectiveActiveVisitResidentId {
    if (_isSimulating && _simTarget != null) {
      return _simTarget!.residentId;
    }
    return _activeVisitResidentId;
  }

  static String _formatRadiusKm(double km) {
    if (km == km.roundToDouble()) {
      return km.round().toString();
    }
    return km.toStringAsFixed(1);
  }

  ({double? radiusKm, String? label}) _resolveServiceAreaDisplay() {
    double? maxRadiusKm;
    for (final svc in _activeServices) {
      final r = double.tryParse((svc['service_radius_km'] ?? '').toString());
      if (r != null && r > 0) {
        if (maxRadiusKm == null || r > maxRadiusKm) {
          maxRadiusKm = r;
        }
      }
    }
    if (maxRadiusKm == null) {
      return (radiusKm: null, label: null);
    }

    final activeResId = _effectiveActiveVisitResidentId;
    if (activeResId != null) {
      Map<String, dynamic>? matchedSvc;
      if (_activeVisitSubServiceId != null) {
        matchedSvc = _activeServices.where((s) {
          final sid = int.tryParse((s['sub_service_id'] ?? s['subservice_id'] ?? '').toString());
          return sid == _activeVisitSubServiceId;
        }).firstOrNull;
      }
      if (matchedSvc == null && _activeVisitProviderId != null) {
        matchedSvc = _activeServices.where((s) {
          final pid = int.tryParse((s['provider_id'] ?? '').toString());
          return pid == _activeVisitProviderId;
        }).firstOrNull;
      }
      if (matchedSvc != null) {
        final r = double.tryParse((matchedSvc['service_radius_km'] ?? '').toString());
        if (r != null && r > 0) {
          final svcName = (_activeVisitServiceName ??
                  matchedSvc['sub_service_name'] ??
                  matchedSvc['service_name'] ??
                  '')
              .toString()
              .trim();
          if (svcName.isNotEmpty) {
            return (
              radiusKm: r,
              label: '$svcName service area: ${_formatRadiusKm(r)} km',
            );
          }
        }
      }
    }

    return (
      radiusKm: maxRadiusKm,
      label: 'Maximum service area: ${_formatRadiusKm(maxRadiusKm)} km',
    );
  }

  void _startRideSimulation(ProviderCustomerModel target) {
    if (target.address.latitude == null || target.address.longitude == null) {
      _showMessage('Customer location coordinates are missing.', isError: true);
      return;
    }
    _simTimer?.cancel();
    final dest = LatLng(target.address.latitude!, target.address.longitude!);
    var current = selectedLocation ??
        LatLng(dest.latitude - 0.008, dest.longitude - 0.008);

    setState(() {
      selectedCustomer = target;
      _simTarget = target;
      selectedLocation = current;
      _isSimulating = true;
    });

    _postSimulatedPoint(current);

    _simTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted) {
        _simTimer?.cancel();
        return;
      }
      final distMeters = const Distance().as(LengthUnit.Meter, current, dest);
      if (distMeters <= 30) {
        _stopRideSimulation(
          message: "Arrived near ${target.residentName}'s house!",
        );
        return;
      }
      final nextLat = current.latitude + (dest.latitude - current.latitude) * 0.22;
      final nextLon = current.longitude + (dest.longitude - current.longitude) * 0.22;
      current = LatLng(nextLat, nextLon);
      setState(() {
        selectedLocation = current;
      });
      try {
        _mapController.move(current, _mapController.camera.zoom);
      } catch (_) {}
      _postSimulatedPoint(current);
    });
  }

  Future<void> _postSimulatedPoint(LatLng point) async {
    final userId = currentUser?.userId;
    if (userId == null) return;
    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) => ApiService.post(
                endpoint,
                body: body,
              );
      await poster(
        '/api/provider/location-history',
        body: {
          'provider_user_id': userId,
          'latitude': point.latitude,
          'longitude': point.longitude,
        },
      );
      if (mounted) {
        setState(() {
          lastSavedLocation = point;
        });
      }
    } catch (_) {}
  }

  void _onMapTapped(TapPosition tapPosition, LatLng point) {
    handleMapTap(point);
  }

  Future<void> _autoSaveLocation(LatLng point) async {
    final userId = currentUser?.userId;
    if (userId == null) {
      _showMessage("User is not logged in.", isError: true);
      return;
    }

    setState(() => isSavingLocation = true);

    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) => ApiService.post(
                endpoint,
                body: body,
              );

      final payload = {
        'provider_user_id': userId,
        'latitude': point.latitude,
        'longitude': point.longitude,
      };

      final res = await poster(
        '/api/provider/location-history',
        body: payload,
      );

      if (!mounted) return;

      final message = res is Map && res['message'] != null
          ? res['message'].toString()
          : "Location saved successfully.";

      setState(() {
        lastSavedLocation = point;
        selectedLocation = point;
        isSavingLocation = false;
      });

      _showMessage(message, isError: false);
    } catch (e) {
      if (!mounted) return;
      final err = e.toString().replaceFirst('Exception: ', '');
      setState(() => isSavingLocation = false);
      _showMessage("Failed to save location: $err", isError: true);
    }
  }

  void _showMessage(String text, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor:
              isError ? Colors.red.shade700 : Colors.green.shade700,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final LatLng initialCameraPosition =
        selectedLocation ?? serviceAreaCenter ?? lastSavedLocation ?? _defaultCenter;
    final areaDisplay = _resolveServiceAreaDisplay();
    final activeVisitResId = _effectiveActiveVisitResidentId;

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: const Text(
          "I Am Here",
          style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
        ),
        centerTitle: true,
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Open in Google Maps',
            icon: const Icon(Icons.map_rounded),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => const ProviderGoogleMapScreen(),
                ),
              ).then((_) => loadData());
            },
          ),
          IconButton(
            tooltip: "Refresh",
            icon: const Icon(Icons.refresh),
            onPressed: isLoadingData ? null : loadData,
          ),
        ],
      ),
      body: Stack(
        children: [
          // 1. FULL-SCREEN INTERACTIVE MAP
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: initialCameraPosition,
              initialZoom: 14.0,
              minZoom: 4.5,
              maxZoom: 18.0,
              onTap: _onMapTapped,
              onSecondaryTap: _onMapTapped,
              onLongPress: _onMapTapped,
              interactionOptions: const InteractionOptions(
                flags: InteractiveFlag.all,
              ),
            ),
            children: [
              const OfflineAwareTileLayers(),
              if (serviceAreaCenter != null && areaDisplay.radiusKm != null)
                CircleLayer(
                  circles: [
                    CircleMarker(
                      point: serviceAreaCenter!,
                      radius: areaDisplay.radiusKm! * 1000.0,
                      useRadiusInMeter: true,
                      color: Colors.blue.withValues(alpha: 0.10),
                      borderColor: Colors.blue.shade700.withValues(alpha: 0.65),
                      borderStrokeWidth: 2.0,
                    ),
                  ],
                ),
              if (selectedLocation != null &&
                  (_simTarget ?? selectedCustomer) != null &&
                  (_simTarget ?? selectedCustomer)!.hasValidCoordinates)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: [
                        selectedLocation!,
                        LatLng(
                          (_simTarget ?? selectedCustomer)!.address.latitude!,
                          (_simTarget ?? selectedCustomer)!.address.longitude!,
                        ),
                      ],
                      color: Colors.blue.shade700,
                      strokeWidth: 4.0,
                    ),
                  ],
                ),
              MarkerLayer(
                markers: [
                  // PROVIDER'S MARKER (Distinct Blue Style with "You" Badge)
                  if (selectedLocation != null)
                    Marker(
                      point: selectedLocation!,
                      width: 70,
                      height: 70,
                      alignment: Alignment.topCenter,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.blue.shade700,
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: const [
                                BoxShadow(
                                  color: Colors.black26,
                                  blurRadius: 4,
                                  offset: Offset(0, 2),
                                ),
                              ],
                            ),
                            child: const Text(
                              "You",
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Icon(
                            Icons.person_pin_circle_rounded,
                            size: 38,
                            color: Colors.blue.shade700,
                          ),
                        ],
                      ),
                    ),

                  // ACTIVE CUSTOMER MARKERS (Highlighted during active visit; others visually dimmed)
                  for (final customer in activeCustomers)
                    Marker(
                      point: LatLng(customer.address.latitude!,
                          customer.address.longitude!),
                      width: 72,
                      height: 70,
                      alignment: Alignment.topCenter,
                      child: Builder(
                        builder: (context) {
                          final hasActiveVisit = activeVisitResId != null;
                          final isHighlighted =
                              hasActiveVisit && customer.residentId == activeVisitResId;
                          final isDimmed = hasActiveVisit && !isHighlighted;
                          final markerColor = isHighlighted
                              ? Colors.green.shade600
                              : (isDimmed
                                  ? Colors.grey.shade400
                                  : Colors.deepOrange.shade700);
                          final badgeColor = isHighlighted
                              ? Colors.green.shade700
                              : (isDimmed
                                  ? Colors.grey.shade500
                                  : Colors.deepOrange.shade700);
                          return GestureDetector(
                            key: Key('customer_marker_${customer.residentId}'),
                            onTap: () {
                              setState(() {
                                selectedCustomer = customer;
                              });
                            },
                            child: Opacity(
                              opacity: isDimmed ? 0.65 : 1.0,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: badgeColor,
                                      borderRadius: BorderRadius.circular(6),
                                      border: isHighlighted
                                          ? Border.all(color: Colors.white, width: 1.5)
                                          : null,
                                      boxShadow: const [
                                        BoxShadow(
                                          color: Colors.black26,
                                          blurRadius: 4,
                                          offset: Offset(0, 1),
                                        ),
                                      ],
                                    ),
                                    child: Text(
                                      customer.residentName.trim().split(' ').first,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.bold,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Icon(
                                    Icons.location_on,
                                    size: isHighlighted ? 38 : 34,
                                    color: markerColor,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),

                  // RED SEARCH PIN MARKER (Separate from Provider "You" and customer markers)
                  if (_searchedLocation != null)
                    buildRedSearchPinMarker(
                      point: _searchedLocation!,
                      label: _searchedPlaceTitle,
                    ),
                ],
              ),
            ],
          ),

          // 2. TOP STATUS & SEARCH OVERLAY
          Positioned(
            top: 12,
            left: 12,
            right: 12,
            child: Column(
              children: [
                MapSearchBar(
                  dense: true,
                  hintText: 'Search city, area, market, street...',
                  onPlaceSelected: (place) {
                    final lat = double.tryParse(place['latitude']?.toString() ?? '');
                    final lon = double.tryParse(place['longitude']?.toString() ?? '');
                    if (lat == null || lon == null) return;
                    final pt = LatLng(lat, lon);
                    setState(() {
                      _searchedLocation = pt;
                      _searchedPlaceTitle = place['name']?.toString() ?? 'Selected Place';
                    });
                    _mapController.move(pt, MapSearchService.recommendedZoomForPlace(place));
                  },
                  onClear: () {
                    setState(() {
                      _searchedLocation = null;
                      _searchedPlaceTitle = null;
                    });
                  },
                ),
                const SizedBox(height: 8),
                // Tap Guidance & Saving Banner
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.95),
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.08),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      if (isSavingLocation)
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.blue,
                          ),
                        )
                      else
                        const Icon(Icons.touch_app,
                            color: Colors.blue, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          isSavingLocation
                              ? "Saving selected location to database..."
                              : "Tap anywhere on the map to set your location (auto-saves).",
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: isSavingLocation
                                ? Colors.blue.shade900
                                : Colors.black87,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 8),

                // Active Customers Count or Empty-State Chip
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    // Customers summary badge
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: activeCustomers.isNotEmpty
                            ? Colors.deepOrange.shade50
                            : Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: activeCustomers.isNotEmpty
                              ? Colors.deepOrange.shade200
                              : Colors.grey.shade300,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 4,
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.groups,
                            size: 16,
                            color: activeCustomers.isNotEmpty
                                ? Colors.deepOrange.shade700
                                : Colors.grey.shade600,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            activeCustomers.isNotEmpty
                                ? "${activeCustomers.length} Active Customer${activeCustomers.length > 1 ? 's' : ''}"
                                : "No active customers with saved locations",
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: activeCustomers.isNotEmpty
                                  ? Colors.deepOrange.shade900
                                  : Colors.grey.shade700,
                            ),
                          ),
                        ],
                      ),
                    ),

                    // Simulate Ride / Stop Route toggle badge
                    if (activeCustomers.isNotEmpty)
                      GestureDetector(
                        onTap: () {
                          if (_isSimulating) {
                            _stopRideSimulation(message: 'Route simulation stopped.');
                          } else {
                            final target = selectedCustomer ?? activeCustomers.first;
                            _startRideSimulation(target);
                          }
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: _isSimulating
                                ? Colors.red.shade600
                                : Colors.blue.shade700,
                            borderRadius: BorderRadius.circular(20),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.12),
                                blurRadius: 4,
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _isSimulating ? Icons.stop : Icons.navigation,
                                size: 14,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                _isSimulating ? "Stop Route" : "Simulate Ride",
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),

                if (_missingDestinationNotice != null && !isLoadingData) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: Colors.red.shade50,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.red.shade200),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.location_off_outlined,
                            size: 15,
                            color: Colors.red.shade700,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              _missingDestinationNotice!,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.red.shade800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                // Service-Area Radius Label or Missing Base Location Notice
                if (hasCheckedSavedBaseLocation &&
                    !isLoadingData &&
                    (serviceAreaCenter == null || areaDisplay.label != null)) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: serviceAreaCenter == null
                            ? Colors.amber.shade50
                            : Colors.blue.shade50,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: serviceAreaCenter == null
                              ? Colors.amber.shade300
                              : Colors.blue.shade200,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            serviceAreaCenter == null
                                ? Icons.location_off_outlined
                                : Icons.radar,
                            size: 15,
                            color: serviceAreaCenter == null
                                ? Colors.amber.shade900
                                : Colors.blue.shade800,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              serviceAreaCenter == null
                                  ? 'Saved service location is unavailable. Service-area circle cannot be shown.'
                                  : areaDisplay.label!,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: serviceAreaCenter == null
                                    ? Colors.amber.shade900
                                    : Colors.blue.shade900,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),

          // 3. BOTTOM OVERLAY: CUSTOMER INFO CARD OR COORDINATES BAR
          if (selectedCustomer != null)
            Positioned(
              bottom: 16,
              left: 12,
              right: 12,
              child: Card(
                elevation: 6,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          ProfileAvatar(
                            imageUrl: selectedCustomer!.residentImage,
                            name: selectedCustomer!.residentName,
                            radius: 18,
                            backgroundColor: Colors.deepOrange.shade50,
                            foregroundColor: Colors.deepOrange.shade700,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  selectedCustomer!.residentName,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.black87,
                                  ),
                                ),
                                Text(
                                  selectedCustomer!.services.isNotEmpty
                                      ? selectedCustomer!.services
                                          .map((s) => s.displayService)
                                          .join(', ')
                                      : "Subscribed Service",
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.blue.shade700,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close,
                                size: 20, color: Colors.grey),
                            onPressed: () {
                              setState(() {
                                selectedCustomer = null;
                              });
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Divider(height: 1),
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.location_on_outlined,
                              size: 16, color: Colors.grey.shade600),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              selectedCustomer!.address.formattedAddress,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Colors.grey.shade800,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            )
          else if (selectedLocation != null)
            Positioned(
              bottom: 16,
              left: 20,
              right: 20,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.95),
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.my_location,
                        size: 15, color: Colors.blue.shade700),
                    const SizedBox(width: 6),
                    Text(
                      "Lat: ${selectedLocation!.latitude.toStringAsFixed(5)}, Lon: ${selectedLocation!.longitude.toStringAsFixed(5)}",
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.blueGrey.shade800,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
