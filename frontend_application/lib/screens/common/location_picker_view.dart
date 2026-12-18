import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../services/api_service.dart';
import '../../services/global.dart';
import '../../services/map_search_service.dart';
import '../../widgets/map_search_bar.dart';
import '../../widgets/offline_aware_tile_layers.dart';
import '../resident/resident_google_map_screen.dart';
import '../provider/provider_google_map_screen.dart';

typedef ApiGetFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});

typedef ApiPutFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
});

typedef PlaceSearchFn = Future<List<Map<String, dynamic>>> Function(
  String query,
);

typedef ReverseGeocodeFn = Future<Map<String, dynamic>?> Function(
  double lat,
  double lon,
);

class LocationPickerView extends StatefulWidget {
  final String title;
  final String role; // "RESIDENT" or "PROVIDER"
  final String locationApiEndpoint;
  final ApiGetFn? apiGet;
  final ApiPutFn? apiPut;
  final PlaceSearchFn? searchPlaces;
  final ReverseGeocodeFn? reverseGeocode;
  final LatLng? initialLocation;
  final Future<void> Function(BuildContext context)? onLocationSaved;

  const LocationPickerView({
    super.key,
    required this.title,
    required this.role,
    required this.locationApiEndpoint,
    this.apiGet,
    this.apiPut,
    this.searchPlaces,
    this.reverseGeocode,
    this.initialLocation,
    this.onLocationSaved,
  });

  @override
  State<LocationPickerView> createState() => _LocationPickerViewState();
}

class _LocationPickerViewState extends State<LocationPickerView> {
  late LatLng selectedLocation;
  late final MapController _mapController;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final MapSearchService _mapSearchService = MapSearchService();

  bool isLoadingLocation = true;
  bool isSaving = false;
  bool isReverseGeocoding = false;
  String selectedPlaceTitle = '';
  Map<String, String> addressDetails = {};
  String? _quickSearchTrigger;

  @override
  void initState() {
    super.initState();
    _mapController = MapController();
    selectedLocation = widget.initialLocation ??
        (widget.role == 'PROVIDER'
            ? const LatLng(33.5651, 73.0169) // Rawalpindi Provider Default
            : const LatLng(33.5970, 73.0550)); // Rawalpindi Resident Default
    _loadSavedLocation();
  }

  @override
  void dispose() {
    _mapSearchService.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  Future<void> _loadSavedLocation() async {
    try {
      final userId = currentUser?.userId;
      if (userId == null) {
        throw Exception('User is not logged in.');
      }

      final getter = widget.apiGet ?? ApiService.get;
      final result = await getter(widget.locationApiEndpoint);
      final location = result['location'];

      if (location is Map && mounted) {
        final lat = double.tryParse(location['latitude'].toString());
        final lon = double.tryParse(location['longitude'].toString());

        if (lat != null && lon != null) {
          final loadedPoint = LatLng(lat, lon);
          setState(() {
            selectedLocation = loadedPoint;
            selectedPlaceTitle = location['title']?.toString() ??
                location['area']?.toString() ??
                'Saved Location';
            addressDetails = {
              for (final field in [
                'area',
                'city',
                'province',
                'country',
                'title'
              ])
                if (location[field] != null &&
                    location[field].toString() != 'Not available')
                  field: location[field].toString(),
            };
          });
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _mapController.move(loadedPoint, 15.0);
            }
          });
        }
      }
    } catch (e) {
      if (mounted) {
        _showMessage('Could not load saved location: $e');
      }
    } finally {
      if (mounted) {
        setState(() => isLoadingLocation = false);
      }
    }
  }

  void _triggerQuickSearch(String query) {
    setState(() {
      _quickSearchTrigger = query;
    });
  }

  void _selectSearchResult(Map<String, dynamic> place) {
    final lat = double.tryParse(place['latitude']?.toString() ?? '');
    final lon = double.tryParse(place['longitude']?.toString() ?? '');
    if (lat == null || lon == null) return;

    final newPoint = LatLng(lat, lon);
    final placeName = place['name']?.toString() ??
        place['display_name']?.toString() ??
        'Selected Place';

    final addr = place['address'] is Map ? place['address'] as Map : {};

    setState(() {
      selectedLocation = newPoint;
      selectedPlaceTitle = placeName;
      _searchController.text = placeName;
      final resolvedCity = addr['city']?.toString().trim() ?? '';
      final resolvedProvince = addr['province']?.toString().trim() ?? '';
      final resolvedCountry = addr['country']?.toString().trim() ?? '';
      addressDetails = {
        'title': placeName,
        'area': addr['area']?.toString() ?? placeName,
        'city': resolvedCity.isNotEmpty ? resolvedCity : placeName,
        'province': resolvedProvince,
        'country': resolvedCountry.isNotEmpty ? resolvedCountry : 'Pakistan',
      };
    });

    _searchFocusNode.unfocus();
    _mapController.move(newPoint, MapSearchService.recommendedZoomForPlace(place));
  }

  Future<void> _onMapTapped(TapPosition tapPos, LatLng point) async {
    setState(() {
      selectedLocation = point;
      isReverseGeocoding = true;
    });

    try {
      Map<String, dynamic>? placeInfo;
      if (widget.reverseGeocode != null) {
        placeInfo = await widget.reverseGeocode!(point.latitude, point.longitude);
      } else {
        final res = await ApiService.get(
          '/api/location/reverse',
          queryParameters: {
            'lat': point.latitude.toString(),
            'lon': point.longitude.toString(),
          },
        );
        if (res is Map && res['place'] is Map) {
          placeInfo = Map<String, dynamic>.from(res['place']);
        }
      }

      if (!mounted) return;
      if (placeInfo != null) {
        final name = placeInfo['name']?.toString() ?? 'Pinned Location';
        final addr = placeInfo['address'] is Map ? placeInfo['address'] as Map : {};
        setState(() {
          selectedPlaceTitle = name;
          addressDetails = {
            'title': name,
            'area': addr['area']?.toString() ?? name,
            'city': addr['city']?.toString() ?? '',
            'province': addr['province']?.toString() ?? '',
            'country': addr['country']?.toString() ?? 'Pakistan',
          };
          _searchController.text = name;
        });
      } else {
        setState(() {
          selectedPlaceTitle = 'Pinned Location';
          addressDetails = {
            'title': 'Pinned Location',
            'area': 'Selected Area',
            'city': '',
            'province': '',
            'country': 'Pakistan',
          };
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          selectedPlaceTitle = 'Pinned Location';
          addressDetails = {
            'title': 'Pinned Location',
            'area': 'Selected Area',
            'city': '',
            'province': '',
            'country': 'Pakistan',
          };
        });
      }
    } finally {
      if (mounted) {
        setState(() => isReverseGeocoding = false);
      }
    }
  }

  void _useCurrentLocationFallback() {
    // Graceful GPS fallback: moves to Rawalpindi center coordinates
    const defaultCenter = LatLng(33.5970, 73.0550);
    setState(() {
      selectedLocation = defaultCenter;
      selectedPlaceTitle = 'Rawalpindi City Center';
      addressDetails = {
        'title': 'Rawalpindi City Center',
        'area': 'Saddar / City Center',
        'city': 'Rawalpindi',
        'province': 'Punjab',
        'country': 'Pakistan',
      };
      _searchController.text = 'Rawalpindi City Center';
    });
    _mapController.move(defaultCenter, 15.0);
    _showMessage('Centered to Rawalpindi. Tap map or search to adjust.');
  }

  Future<void> _saveLocation() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      _showMessage('User is not logged in.');
      return;
    }

    setState(() => isSaving = true);
    try {
      final putter = widget.apiPut ?? ApiService.put;
      final payload = {
        'latitude': selectedLocation.latitude,
        'longitude': selectedLocation.longitude,
        'country': (addressDetails['country']?.isNotEmpty == true)
            ? addressDetails['country']
            : 'Pakistan',
        'province': addressDetails['province'] ?? '',
        'city': (addressDetails['city']?.isNotEmpty == true)
            ? addressDetails['city']
            : (selectedPlaceTitle.isNotEmpty ? selectedPlaceTitle : 'Pakistan'),
        'area': addressDetails['area'] ??
            addressDetails['title'] ??
            (selectedPlaceTitle.isNotEmpty ? selectedPlaceTitle : 'Selected Area'),
        'title': selectedPlaceTitle.isNotEmpty
            ? selectedPlaceTitle
            : (addressDetails['title'] ?? 'My Location'),
        'location_type': widget.role == 'PROVIDER' ? 'Business' : 'Home',
      };

      final result = await putter(widget.locationApiEndpoint, body: payload);
      if (!mounted) return;

      final message = result is Map && result['message'] != null
          ? result['message'].toString()
          : 'Location saved successfully.';

      _showMessage(message);
      if (widget.onLocationSaved != null) {
        await widget.onLocationSaved!(context);
      } else {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (!mounted) return;
      _showMessage('Could not save location: $e');
    } finally {
      if (mounted) {
        setState(() => isSaving = false);
      }
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(
          widget.title,
          style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
        ),
        centerTitle: true,
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        actions: [
          TextButton.icon(
            onPressed: () {
              if (widget.role == 'RESIDENT') {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const ResidentGoogleMapScreen(),
                  ),
                ).then((_) => _loadSavedLocation());
              } else {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const ProviderGoogleMapScreen(),
                  ),
                ).then((_) => _loadSavedLocation());
              }
            },
            icon: const Icon(Icons.map_rounded, color: Colors.white, size: 18),
            label: const Text(
              'Google Map',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ),
        ],
      ),
      body: isLoadingLocation
          ? const Center(child: CircularProgressIndicator())
          : Stack(
              children: [
                Column(
                  children: [
                    const SizedBox(height: 68),
                    // Quick suggestion chips
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                      child: Row(
                        children: [
                          ActionChip(
                            avatar: const Icon(Icons.my_location, size: 16, color: Colors.blue),
                            label: const Text('Use Current Location'),
                            onPressed: _useCurrentLocationFallback,
                          ),
                          const SizedBox(width: 8),
                          ActionChip(
                            label: const Text('Holy Family Hospital'),
                            onPressed: () => _triggerQuickSearch('Holy Family Hospital Rawalpindi'),
                          ),
                          const SizedBox(width: 8),
                          ActionChip(
                            label: const Text('Saddar'),
                            onPressed: () => _triggerQuickSearch('Saddar Rawalpindi'),
                          ),
                          const SizedBox(width: 8),
                          ActionChip(
                            label: const Text('Bahria Town'),
                            onPressed: () => _triggerQuickSearch('Bahria Town Rawalpindi'),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 6),

                    // Map View
                    Expanded(
                      child: ClipRRect(
                        child: FlutterMap(
                          mapController: _mapController,
                          options: MapOptions(
                            initialCenter: selectedLocation,
                            initialZoom: 14.5,
                            minZoom: 4.5,
                            maxZoom: 18.0,
                            onTap: _onMapTapped,
                          ),
                          children: [
                            const OfflineAwareTileLayers(),
                            MarkerLayer(
                              markers: [
                                buildRedSearchPinMarker(
                                  point: selectedLocation,
                                  label: selectedPlaceTitle.isNotEmpty
                                      ? selectedPlaceTitle
                                      : null,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),

                    // Selected Location Card & Save Button
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.08),
                            blurRadius: 8,
                            offset: const Offset(0, -3),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.location_on, color: Colors.blue, size: 22),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  selectedPlaceTitle.isNotEmpty
                                      ? selectedPlaceTitle
                                      : 'Selected Location',
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (isReverseGeocoding)
                                const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Lat: ${selectedLocation.latitude.toStringAsFixed(6)}, Lon: ${selectedLocation.longitude.toStringAsFixed(6)}',
                            style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                          ),
                          if (addressDetails.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              [
                                if (addressDetails['area'] != null &&
                                    addressDetails['area'] != 'Not available')
                                  addressDetails['area'],
                                if (addressDetails['city'] != null &&
                                    addressDetails['city'] != 'Not available')
                                  addressDetails['city'],
                                if (addressDetails['province'] != null &&
                                    addressDetails['province'] != 'Not available')
                                  addressDetails['province'],
                              ].join(', '),
                              style: const TextStyle(fontSize: 13, color: Colors.black87),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            height: 48,
                            child: ElevatedButton(
                              onPressed: isSaving ? null : _saveLocation,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.blue,
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              child: isSaving
                                  ? const SizedBox(
                                      width: 22,
                                      height: 22,
                                      child: CircularProgressIndicator(
                                        color: Colors.white,
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Text(
                                      'Save Location',
                                      style: TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),

                // Floating Search Bar + Suggestions Overlay (never compresses map or overflows)
                Positioned(
                  top: 12,
                  left: 16,
                  right: 16,
                  child: MapSearchBar(
                    controller: _searchController,
                    focusNode: _searchFocusNode,
                    hintText: 'Search city, society, market, hospital, street...',
                    searchService: _mapSearchService,
                    externalQueryTrigger: _quickSearchTrigger,
                    overrideOnlineFetcher: widget.searchPlaces != null
                        ? (q, limit) => widget.searchPlaces!(q)
                        : null,
                    onPlaceSelected: _selectSearchResult,
                  ),
                ),
              ],
            ),
    );
  }
}
