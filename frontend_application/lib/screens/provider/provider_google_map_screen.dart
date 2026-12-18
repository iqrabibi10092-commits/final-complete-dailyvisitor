import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../../models/provider_customer_model.dart';
import '../../models/provider_location_history_model.dart';
import '../../services/api_service.dart';
import '../../services/global.dart';
import '../../services/location_permission_helper.dart';
import '../../widgets/app_google_map.dart';
import '../../widgets/profile_avatar.dart';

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

/// Google Maps Screen for Service Providers.
/// Displays provider's live/saved location, map tap / GPS updating, auto-saves to location-history,
/// and displays active subscribed customers with markers and customer detail cards.
class ProviderGoogleMapScreen extends StatefulWidget {
  final ApiGetFn? apiGet;
  final ApiPostFn? apiPost;
  final LatLng? initialLocation;
  final Widget Function(BuildContext context)? testMapBuilder;

  const ProviderGoogleMapScreen({
    super.key,
    this.apiGet,
    this.apiPost,
    this.initialLocation,
    this.testMapBuilder,
  });

  @override
  State<ProviderGoogleMapScreen> createState() => ProviderGoogleMapScreenState();
}

class ProviderGoogleMapScreenState extends State<ProviderGoogleMapScreen> {
  LatLng? selectedLocation;
  LatLng? lastSavedLocation;
  bool isSavingLocation = false;
  bool isLoadingData = true;
  String? loadError;

  List<ProviderCustomerModel> activeCustomers = [];
  ProviderCustomerModel? selectedCustomer;

  // Default camera center (Rawalpindi City Center)
  static const LatLng defaultCenter = LatLng(33.5970, 73.0550);

  GoogleMapController? mapController;

  @override
  void initState() {
    super.initState();
    if (widget.initialLocation != null) {
      selectedLocation = widget.initialLocation;
    }
    loadData();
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
          loadError = 'Provider account could not be identified.';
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
      } catch (_) {}

      if (!mounted) return;

      setState(() {
        isLoadingData = false;
        lastSavedLocation = savedLoc;
        selectedLocation = widget.initialLocation ?? savedLoc;
        activeCustomers = customersList;
      });

      final target = selectedLocation ??
          (activeCustomers.isNotEmpty
              ? LatLng(activeCustomers.first.address.latitude!,
                  activeCustomers.first.address.longitude!)
              : defaultCenter);
      _animateToLocation(target);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        isLoadingData = false;
        loadError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _animateToLocation(LatLng target) {
    mapController?.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(target: target, zoom: 14.5),
      ),
    );
  }

  // ============================================================
  // GPS LOCATION
  // ============================================================
  Future<void> useCurrentGpsLocation() async {
    final pos = await LocationPermissionHelper.getCurrentPosition(context);
    if (pos == null) return;

    final point = LatLng(pos.latitude, pos.longitude);
    handleMapTap(point);
  }

  // ============================================================
  // AUTO-SAVE ON MAP TAP
  // ============================================================
  void handleMapTap(LatLng point) {
    if (isSavingLocation) return;

    if (lastSavedLocation != null) {
      final double dLat = (point.latitude - lastSavedLocation!.latitude).abs();
      final double dLon = (point.longitude - lastSavedLocation!.longitude).abs();
      if (dLat < 0.00005 && dLon < 0.00005) {
        return;
      }
    }

    setState(() {
      selectedLocation = point;
      selectedCustomer = null;
    });

    _animateToLocation(point);
    _autoSaveLocation(point);
  }

  Future<void> _autoSaveLocation(LatLng point) async {
    final userId = currentUser?.userId;
    if (userId == null) {
      _showMessage('User is not logged in.', isError: true);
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

      await poster('/api/provider/location-history', body: payload);

      if (!mounted) return;
      setState(() {
        isSavingLocation = false;
        lastSavedLocation = point;
      });

      _showMessage('Location saved successfully');
    } catch (e) {
      if (!mounted) return;
      setState(() => isSavingLocation = false);
      _showMessage('Failed to save location: $e', isError: true);
    }
  }

  void _showMessage(String text, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: isError ? Colors.red : Colors.green,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  // ============================================================
  // MARKERS
  // ============================================================
  Set<Marker> _buildMarkers() {
    final markers = <Marker>{};

    // 1. Provider Marker ("You" - Blue)
    if (selectedLocation != null) {
      markers.add(
        Marker(
          markerId: const MarkerId('provider_self_marker'),
          position: selectedLocation!,
          icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
          infoWindow: const InfoWindow(title: 'You (Provider)', snippet: 'Your current location'),
          zIndexInt: 2,
        ),
      );
    }

    // 2. Active Customer Markers (Orange)
    for (final c in activeCustomers) {
      if (!c.hasValidCoordinates) continue;
      final isSel = selectedCustomer?.residentId == c.residentId;
      markers.add(
        Marker(
          markerId: MarkerId('customer_${c.residentId}'),
          position: LatLng(c.address.latitude!, c.address.longitude!),
          icon: BitmapDescriptor.defaultMarkerWithHue(
            isSel ? BitmapDescriptor.hueRed : BitmapDescriptor.hueOrange,
          ),
          onTap: () {
            setState(() {
              selectedCustomer = c;
            });
          },
        ),
      );
    }

    return markers;
  }

  @override
  Widget build(BuildContext context) {
    final initialPos = selectedLocation ?? defaultCenter;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Google Maps — Provider',
          style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
        ),
        backgroundColor: Colors.blue.shade700,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: isLoadingData ? null : loadData,
          ),
        ],
      ),
      body: Stack(
        children: [
          // 1. Google Map
          AppGoogleMap(
            initialCameraPosition: CameraPosition(target: initialPos, zoom: 14.0),
            markers: _buildMarkers(),
            onMapCreated: (ctrl) {
              mapController = ctrl;
            },
            onTap: handleMapTap,
            myLocationButtonEnabled: false,
            testBuilder: widget.testMapBuilder ?? (ctx) => _buildTestMapFallback(initialPos),
          ),

          // 2. Customer summary count chip
          Positioned(
            top: 12,
            left: 12,
            child: Card(
              elevation: 4,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              color: Colors.white,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.group_rounded, size: 18, color: Colors.blue),
                    const SizedBox(width: 8),
                    Text(
                      '${activeCustomers.length} Active Customer${activeCustomers.length == 1 ? '' : 's'}',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // 3. Saving Indicator
          if (isSavingLocation)
            Positioned(
              top: 60,
              left: 20,
              right: 20,
              child: Card(
                color: Colors.blue.shade800.withValues(alpha: 0.9),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      ),
                      SizedBox(width: 12),
                      Text(
                        'Updating location...',
                        style: TextStyle(color: Colors.white, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // 4. GPS FAB
          Positioned(
            right: 16,
            bottom: selectedCustomer != null ? 220 : 24,
            child: FloatingActionButton(
              heroTag: 'provider_gps_fab',
              backgroundColor: Colors.blue.shade700,
              foregroundColor: Colors.white,
              onPressed: useCurrentGpsLocation,
              tooltip: 'Current GPS Location',
              child: const Icon(Icons.my_location_rounded),
            ),
          ),

          // 5. Selected Customer Detail Card
          if (selectedCustomer != null)
            Positioned(
              left: 16,
              right: 16,
              bottom: 24,
              child: _buildCustomerCard(selectedCustomer!),
            ),

          // 6. Loading indicator
          if (isLoadingData)
            Container(
              color: Colors.white.withValues(alpha: 0.7),
              child: const Center(child: CircularProgressIndicator()),
            ),
        ],
      ),
    );
  }

  Widget _buildTestMapFallback(LatLng initialPos) {
    return Container(
      color: Colors.grey.shade100,
      alignment: Alignment.center,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.map, size: 48, color: Colors.blue),
          const SizedBox(height: 8),
          Text(
            'Google Map (Provider)\nTarget: ${initialPos.latitude.toStringAsFixed(4)}, ${initialPos.longitude.toStringAsFixed(4)}',
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text('Active customers visible: ${activeCustomers.length}'),
        ],
      ),
    );
  }

  Widget _buildCustomerCard(ProviderCustomerModel customer) {
    final firstService = customer.services.isNotEmpty ? customer.services.first : null;
    final serviceDisplay = firstService?.displayService ?? 'Subscribed Customer';
    final addressDisplay = customer.address.formattedAddress;
    final shiftDisplay = firstService?.shift;

    return Card(
      elevation: 6,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ProfileAvatar(
                  imageUrl: customer.residentImage,
                  name: customer.residentName,
                  radius: 20,
                  backgroundColor: Colors.orange.shade100,
                  foregroundColor: Colors.deepOrange,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        customer.residentName,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        serviceDisplay,
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.blue.shade700,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 20),
                  onPressed: () => setState(() => selectedCustomer = null),
                ),
              ],
            ),
            const Divider(height: 16),
            Row(
              children: [
                const Icon(Icons.home_outlined, size: 16, color: Colors.grey),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    addressDisplay,
                    style: const TextStyle(fontSize: 13, color: Colors.black87),
                  ),
                ),
              ],
            ),
            if (customer.residentContact != null && customer.residentContact!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const Icon(Icons.phone_outlined, size: 16, color: Colors.grey),
                  const SizedBox(width: 4),
                  Text(
                    customer.residentContact!,
                    style: const TextStyle(fontSize: 13, color: Colors.black87),
                  ),
                ],
              ),
            ],
            if (shiftDisplay != null && shiftDisplay.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const Icon(Icons.access_time_rounded, size: 16, color: Colors.grey),
                  const SizedBox(width: 4),
                  Text(
                    'Shift: $shiftDisplay',
                    style: const TextStyle(fontSize: 13, color: Colors.black87),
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
