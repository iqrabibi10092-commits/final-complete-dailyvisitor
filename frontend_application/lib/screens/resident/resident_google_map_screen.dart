import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../../models/map_provider_model.dart';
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

typedef ApiPutFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

/// Google Maps Screen for Residents.
/// Displays resident's location marker, map tapping to pick/save coordinates,
/// GPS current location button, category filter chips, and nearby active service providers.
class ResidentGoogleMapScreen extends StatefulWidget {
  final ApiGetFn? apiGet;
  final ApiPutFn? apiPut;
  final LatLng? initialLocation;
  final Widget Function(BuildContext context)? testMapBuilder;

  const ResidentGoogleMapScreen({
    super.key,
    this.apiGet,
    this.apiPut,
    this.initialLocation,
    this.testMapBuilder,
  });

  @override
  State<ResidentGoogleMapScreen> createState() => ResidentGoogleMapScreenState();
}

class ResidentGoogleMapScreenState extends State<ResidentGoogleMapScreen> {
  // Coordinates
  LatLng? selectedLocation;
  LatLng? savedLocation;
  bool isLoading = true;
  bool isSavingLocation = false;
  String? errorMessage;

  // Providers on map
  List<MapProviderModel> providers = [];
  MapProviderModel? selectedProvider;
  String selectedCategory = 'All';

  // Default camera center (Rawalpindi City Center)
  static const LatLng defaultCenter = LatLng(33.5970, 73.0550);

  GoogleMapController? mapController;

  final List<String> categories = ['All', 'Milkman', 'Garbage', 'Newspaper'];

  @override
  void initState() {
    super.initState();
    if (widget.initialLocation != null) {
      selectedLocation = widget.initialLocation;
    }
    loadData();
  }

  // ============================================================
  // LOAD RESIDENT LOCATION & NEARBY PROVIDERS
  // ============================================================
  Future<void> loadData() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      if (mounted) {
        setState(() {
          isLoading = false;
          errorMessage = 'Resident account could not be identified.';
        });
      }
      return;
    }

    setState(() {
      isLoading = true;
      errorMessage = null;
    });

    try {
      final getter = widget.apiGet ??
          (endpoint, {queryParameters, headers}) => ApiService.get(
                endpoint,
                queryParameters: queryParameters,
                headers: headers,
              );

      // 1. Load saved Resident location
      LatLng? residentCoord;
      try {
        final locRes = await getter('/api/resident/location/$userId');
        if (locRes is Map && locRes['location'] is Map) {
          final loc = Map<String, dynamic>.from(locRes['location'] as Map);
          final lat = loc['latitude'] != null ? double.tryParse(loc['latitude'].toString()) : null;
          final lon = loc['longitude'] != null ? double.tryParse(loc['longitude'].toString()) : null;
          if (lat != null && lon != null) {
            residentCoord = LatLng(lat, lon);
          }
        }
      } catch (_) {
        // Fallback or ignore
      }

      // 2. Load providers on map
      final provList = await _fetchProviders(getter, selectedCategory);

      if (!mounted) return;

      setState(() {
        isLoading = false;
        savedLocation = residentCoord;
        selectedLocation = widget.initialLocation ?? residentCoord;
        providers = provList;
      });

      _animateToLocation(selectedLocation ?? defaultCenter);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        isLoading = false;
        errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<List<MapProviderModel>> _fetchProviders(
    ApiGetFn getter,
    String category,
  ) async {
    try {
      final query = <String, String>{};
      if (category != 'All') {
        query['service_category'] = category;
      }
      final res = await getter(
        '/api/resident/providers/map',
        queryParameters: query.isNotEmpty ? query : null,
      );

      if (res is Map && res['providers'] is List) {
        return (res['providers'] as List)
            .whereType<Map>()
            .map((item) => MapProviderModel.fromJson(Map<String, dynamic>.from(item)))
            .where((p) => p.hasValidCoordinates)
            .toList();
      }
    } catch (_) {}
    return [];
  }

  Future<void> onCategorySelected(String category) async {
    if (selectedCategory == category) return;
    setState(() {
      selectedCategory = category;
      selectedProvider = null;
    });

    final getter = widget.apiGet ??
        (endpoint, {queryParameters, headers}) => ApiService.get(
              endpoint,
              queryParameters: queryParameters,
              headers: headers,
            );

    final list = await _fetchProviders(getter, category);
    if (!mounted) return;
    setState(() {
      providers = list;
    });
  }

  void _animateToLocation(LatLng target) {
    mapController?.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(target: target, zoom: 14.5),
      ),
    );
  }

  // ============================================================
  // GPS LOCATION RETRIEVAL
  // ============================================================
  Future<void> useCurrentGpsLocation() async {
    final pos = await LocationPermissionHelper.getCurrentPosition(context);
    if (pos == null) return;

    final point = LatLng(pos.latitude, pos.longitude);
    handleMapTap(point);
  }

  // ============================================================
  // MAP TAP & AUTO-SAVE
  // ============================================================
  void handleMapTap(LatLng point) {
    if (isSavingLocation) return;

    setState(() {
      selectedLocation = point;
      selectedProvider = null;
    });

    _animateToLocation(point);
    _saveResidentLocation(point);
  }

  Future<void> _saveResidentLocation(LatLng point) async {
    final userId = currentUser?.userId;
    if (userId == null) return;

    setState(() => isSavingLocation = true);

    try {
      final putter = widget.apiPut ??
          (endpoint, {body, headers}) => ApiService.put(
                endpoint,
                body: body,
              );

      final payload = {
        'latitude': point.latitude,
        'longitude': point.longitude,
      };

      await putter('/api/resident/location/$userId', body: payload);

      if (!mounted) return;
      setState(() {
        isSavingLocation = false;
        savedLocation = point;
      });

      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Location updated successfully!'),
          backgroundColor: Colors.green,
          duration: Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => isSavingLocation = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to save location: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  // ============================================================
  // MARKERS CREATION
  // ============================================================
  Set<Marker> _buildMarkers() {
    final markers = <Marker>{};

    // 1. Resident Location Marker (Blue)
    if (selectedLocation != null) {
      markers.add(
        Marker(
          markerId: const MarkerId('resident_selected_location'),
          position: selectedLocation!,
          icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
          infoWindow: const InfoWindow(title: 'My Location', snippet: 'Your delivery address'),
          zIndexInt: 2,
        ),
      );
    }

    // 2. Available Provider Markers
    for (final p in providers) {
      final isSelected = selectedProvider?.providerId == p.providerId;
      markers.add(
        Marker(
          markerId: MarkerId('provider_${p.providerId}'),
          position: LatLng(p.latitude, p.longitude),
          icon: BitmapDescriptor.defaultMarkerWithHue(
            isSelected ? BitmapDescriptor.hueOrange : BitmapDescriptor.hueCyan,
          ),
          onTap: () {
            setState(() {
              selectedProvider = p;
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
          'Google Maps — Resident',
          style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
        ),
        backgroundColor: Colors.blue.shade700,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: isLoading ? null : loadData,
          ),
        ],
      ),
      body: Stack(
        children: [
          // 1. Main Google Map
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

          // 2. Top Category Filters Bar
          Positioned(
            top: 12,
            left: 12,
            right: 12,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: categories.map((cat) {
                  final isSel = selectedCategory == cat;
                  return Padding(
                    padding: const EdgeInsets.only(right: 8.0),
                    child: FilterChip(
                      selected: isSel,
                      label: Text(
                        cat,
                        style: TextStyle(
                          color: isSel ? Colors.white : Colors.blue.shade900,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      selectedColor: Colors.blue.shade700,
                      backgroundColor: Colors.white,
                      elevation: 3,
                      onSelected: (_) => onCategorySelected(cat),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),

          // 3. Saving Indicator Overlay
          if (isSavingLocation)
            Positioned(
              top: 70,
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
                        'Updating delivery location...',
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
            bottom: selectedProvider != null ? 190 : 24,
            child: FloatingActionButton(
              heroTag: 'resident_gps_fab',
              backgroundColor: Colors.blue.shade700,
              foregroundColor: Colors.white,
              onPressed: useCurrentGpsLocation,
              tooltip: 'Current GPS Location',
              child: const Icon(Icons.my_location_rounded),
            ),
          ),

          // 5. Selected Provider Card at Bottom
          if (selectedProvider != null)
            Positioned(
              left: 16,
              right: 16,
              bottom: 24,
              child: _buildProviderDetailCard(selectedProvider!),
            ),

          // 6. Loading screen indicator
          if (isLoading)
            Container(
              color: Colors.white.withValues(alpha: 0.7),
              child: const Center(
                child: CircularProgressIndicator(),
              ),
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
            'Google Map (Resident)\nTarget: ${initialPos.latitude.toStringAsFixed(4)}, ${initialPos.longitude.toStringAsFixed(4)}',
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text('Providers visible: ${providers.length}'),
        ],
      ),
    );
  }

  Widget _buildProviderDetailCard(MapProviderModel provider) {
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
                  imageUrl: provider.providerImage,
                  name: provider.name,
                  radius: 20,
                  backgroundColor: Colors.blue.shade50,
                  foregroundColor: Colors.blue.shade700,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        provider.name,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        provider.serviceName,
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
                  onPressed: () => setState(() => selectedProvider = null),
                ),
              ],
            ),
            const Divider(height: 16),
            if (provider.area.isNotEmpty || provider.city.isNotEmpty)
              Row(
                children: [
                  const Icon(Icons.location_on_outlined, size: 16, color: Colors.grey),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      [provider.area, provider.city].where((s) => s.isNotEmpty).join(', '),
                      style: const TextStyle(fontSize: 13, color: Colors.black87),
                    ),
                  ),
                ],
              ),
            if (provider.price > 0) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const Icon(Icons.payments_outlined, size: 16, color: Colors.green),
                  const SizedBox(width: 4),
                  Text(
                    'Rs. ${provider.price.toStringAsFixed(0)} ${provider.unit}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: Colors.green,
                    ),
                  ),
                ],
              ),
            ],
            if (provider.contact.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const Icon(Icons.phone_outlined, size: 16, color: Colors.grey),
                  const SizedBox(width: 4),
                  Text(
                    provider.contact,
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
