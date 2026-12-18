import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../models/provider_customer_model.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../../services/map_search_service.dart';
import '../../widgets/attendance_status_badge.dart';
import '../../widgets/map_search_bar.dart';
import '../../widgets/offline_aware_tile_layers.dart';
import '../../widgets/profile_avatar.dart';
import 'provider_customer_service_details.dart';

typedef ProviderCustomersApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

typedef ProviderCustomersApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

class ProviderCustomersScreen extends StatefulWidget {
  final String serviceType;
  final ProviderCustomersApiGet? apiGet;
  final ProviderCustomersApiPost? apiPost;

  const ProviderCustomersScreen({
    super.key,
    required this.serviceType,
    this.apiGet,
    this.apiPost,
  });

  @override
  State<ProviderCustomersScreen> createState() =>
      _ProviderCustomersScreenState();
}

class _ProviderCustomersScreenState extends State<ProviderCustomersScreen> {
  bool isLoading = true;
  String? errorMessage;
  List<ProviderCustomerModel> allCustomers = [];
  List<ProviderCustomerModel> filteredCustomers = [];
  int totalSubscriptions = 0;
  ProviderLiveLocationModel? providerLiveLocation;
  bool isMapView = false;
  ProviderCustomerModel? selectedCustomer;
  LatLng? _mapSearchedLocation;
  String? _mapSearchedPlaceTitle;
  late final MapController _mapController;

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  final Set<int> _completingRequestIds = <int>{};

  Future<void> _markServiceComplete(
    CustomerSubscribedServiceModel service,
  ) async {
    final providerUserId = currentUser?.userId;
    if (providerUserId == null || _completingRequestIds.contains(service.requestId)) {
      return;
    }

    final now = AppClockService.instance.now;
    final deliveryDate = service.todayDate ??
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    setState(() {
      _completingRequestIds.add(service.requestId);
    });

    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) =>
              ApiService.post(endpoint, body: body, headers: headers);
      final res = await poster(
        '/api/attendance/provider/complete',
        body: {
          'request_id': service.requestId,
          'delivery_date': deliveryDate,
          'provider_user_id': providerUserId,
        },
        headers: {'x-user-id': '$providerUserId'},
      );
      if (!mounted) return;
      final msg = (res is Map ? res['message']?.toString() : null) ??
          'Marked complete. Awaiting resident confirmation.';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(msg), backgroundColor: Colors.orange.shade700));
      await loadCustomers();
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
        setState(() {
          _completingRequestIds.remove(service.requestId);
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _mapController = MapController();
    loadCustomers();
  }

  @override
  void dispose() {
    _mapController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> loadCustomers() async {
    final providerUserId = currentUser?.userId;
    if (providerUserId == null) {
      if (mounted) {
        setState(() {
          isLoading = false;
          errorMessage = 'Provider account could not be identified.';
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

      final result = await getter(
        '/api/provider/customers/$providerUserId',
        headers: {'x-user-id': '$providerUserId'},
      );

      if (result['success'] == true && result['customers'] is List) {
        final list = (result['customers'] as List)
            .whereType<Map>()
            .map((item) => ProviderCustomerModel.fromJson(
                Map<String, dynamic>.from(item)))
            .toList();

        final subsCount = result['total_subscriptions'] is int
            ? result['total_subscriptions'] as int
            : int.tryParse(result['total_subscriptions']?.toString() ?? '0') ??
                list.fold<int>(0, (sum, c) => sum + c.services.length);

        ProviderLiveLocationModel? provLoc;
        if (result['provider_location'] is Map) {
          provLoc = ProviderLiveLocationModel.fromJson(
            Map<String, dynamic>.from(result['provider_location']),
          );
        }

        if (!mounted) return;
        setState(() {
          allCustomers = list;
          totalSubscriptions = subsCount;
          providerLiveLocation = provLoc;
          isLoading = false;
          _applyFilter();
        });
      } else {
        throw Exception(
            result['message']?.toString() ?? 'Failed to load customers');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        isLoading = false;
        errorMessage = e.toString().replaceAll('Exception: ', '');
      });
    }
  }

  void _applyFilter() {
    if (_searchQuery.trim().isEmpty) {
      filteredCustomers = List.from(allCustomers);
    } else {
      final q = _searchQuery.trim().toLowerCase();
      filteredCustomers = allCustomers.where((c) {
        final nameMatch = c.residentName.toLowerCase().contains(q);
        final contactMatch = (c.residentContact ?? '').toLowerCase().contains(q);
        final emailMatch = (c.residentEmail ?? '').toLowerCase().contains(q);
        final addressMatch =
            c.address.formattedAddress.toLowerCase().contains(q);
        final serviceMatch = c.services.any((s) =>
            s.serviceName.toLowerCase().contains(q) ||
            s.parentService.toLowerCase().contains(q) ||
            s.displayService.toLowerCase().contains(q));

        return nameMatch ||
            contactMatch ||
            emailMatch ||
            addressMatch ||
            serviceMatch;
      }).toList();
    }
  }

  Color _getStatusColor(String status) {
    switch (status.trim().toLowerCase()) {
      case 'accepted':
      case 'active':
        return Colors.green;
      case 'paused':
        return Colors.amber.shade800;
      case 'ended':
        return Colors.blueGrey.shade700;
      case 'in progress':
        return Colors.blue;
      case 'pending':
        return Colors.orange;
      case 'completed':
        return Colors.teal;
      case 'cancelled':
      case 'rejected':
        return Colors.red;
      default:
        return Colors.grey.shade700;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey.shade100,
      appBar: AppBar(
        title: Text(
          widget.serviceType.isNotEmpty
              ? (isMapView ? 'Customer Map - ${widget.serviceType}' : 'My Customers - ${widget.serviceType}')
              : (isMapView ? 'Customer Map' : 'My Customers'),
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
        actions: [
          IconButton(
            icon: Icon(isMapView ? Icons.view_list_rounded : Icons.map_rounded),
            tooltip: isMapView ? 'Switch to List View' : 'Switch to Customer Map',
            onPressed: () {
              setState(() {
                isMapView = !isMapView;
                if (!isMapView) selectedCustomer = null;
              });
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: loadCustomers,
          ),
        ],
      ),
      body: isMapView
          ? _buildCustomerMapView()
          : RefreshIndicator(
              onRefresh: loadCustomers,
              child: Column(
                children: [
                  // Top Summary Badge & Search bar
                  _buildTopSearchBar(),

                  // Main body content
                  Expanded(
                    child: _buildBodyContent(),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _buildTopSearchBar() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        children: [
          // Counts row
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  const Icon(Icons.groups, color: Colors.blue, size: 22),
                  const SizedBox(width: 6),
                  Text(
                    'Customers: ${allCustomers.length}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                      color: Colors.black87,
                    ),
                  ),
                ],
              ),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.blue.shade50,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.blue.shade200),
                    ),
                    child: Text(
                      'Active: $totalSubscriptions',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.blue.shade800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  InkWell(
                    onTap: () {
                      setState(() {
                        isMapView = true;
                      });
                    },
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.indigo.shade50,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.indigo.shade200),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.map_rounded, size: 14, color: Colors.indigo.shade700),
                          const SizedBox(width: 4),
                          Text(
                            'Map',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Colors.indigo.shade800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Search Field
          TextField(
            controller: _searchController,
            decoration: InputDecoration(
              hintText: 'Search by resident, phone, address, or service...',
              hintStyle: TextStyle(fontSize: 13, color: Colors.grey.shade500),
              prefixIcon: const Icon(Icons.search, size: 20, color: Colors.blue),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear, size: 18),
                      onPressed: () {
                        setState(() {
                          _searchController.clear();
                          _searchQuery = '';
                          _applyFilter();
                        });
                      },
                    )
                  : null,
              contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 16),
              filled: true,
              fillColor: Colors.grey.shade100,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide.none,
              ),
            ),
            onChanged: (val) {
              setState(() {
                _searchQuery = val;
                _applyFilter();
              });
            },
          ),
        ],
      ),
    );
  }

  Widget _buildBodyContent() {
    if (isLoading) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text(
              'Loading customers from server...',
              style: TextStyle(color: Colors.grey),
            ),
          ],
        ),
      );
    }

    if (errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.error_outline, size: 48, color: Colors.red),
              const SizedBox(height: 12),
              Text(
                'Could not load customers',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                errorMessage!,
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey.shade700),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: loadCustomers,
                icon: const Icon(Icons.refresh),
                label: const Text('Try Again'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (filteredCustomers.isEmpty) {
      final isSearching = _searchQuery.trim().isNotEmpty;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                isSearching ? Icons.search_off : Icons.people_outline,
                size: 54,
                color: Colors.grey.shade400,
              ),
              const SizedBox(height: 12),
              Text(
                isSearching ? 'No Matching Customers' : 'No Subscribed Customers',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Colors.black87,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                isSearching
                    ? 'Try searching with a different name, location, or service.'
                    : 'When residents subscribe to your services, they will appear here.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey.shade600),
              ),
              if (isSearching) ...[
                const SizedBox(height: 12),
                TextButton(
                  onPressed: () {
                    setState(() {
                      _searchController.clear();
                      _searchQuery = '';
                      _applyFilter();
                    });
                  },
                  child: const Text('Clear Search Filter'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      itemCount: filteredCustomers.length,
      itemBuilder: (context, index) {
        final customer = filteredCustomers[index];
        return _buildCustomerCard(customer);
      },
    );
  }

  Widget _buildCustomerCard(ProviderCustomerModel customer) {
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Top Resident Header (Avatar, Name, Gender, Total Services chip)
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                ProfileAvatar(
                  imageUrl: customer.residentImage,
                  name: customer.residentName,
                  radius: 24,
                  backgroundColor: Colors.blue.shade100,
                  foregroundColor: Colors.blue.shade900,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        customer.residentName,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: Colors.black87,
                        ),
                      ),
                      if (customer.residentGender != null &&
                          customer.residentGender!.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          customer.residentGender!,
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.indigo.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.indigo.shade100),
                  ),
                  child: Text(
                    '${customer.services.length} ${customer.services.length == 1 ? 'Service' : 'Services'}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.indigo.shade700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Contact Information
            if (customer.residentContact != null &&
                customer.residentContact!.isNotEmpty) ...[
              Row(
                children: [
                  const Icon(Icons.phone, size: 16, color: Colors.green),
                  const SizedBox(width: 8),
                  Text(
                    customer.residentContact!,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Colors.black87,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
            ],

            if (customer.residentEmail != null &&
                customer.residentEmail!.isNotEmpty) ...[
              Row(
                children: [
                  const Icon(Icons.email_outlined, size: 16, color: Colors.blueGrey),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      customer.residentEmail!,
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey.shade800,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
            ],

            // Address and Location
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.location_on, size: 16, color: Colors.redAccent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    customer.address.formattedAddress,
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.grey.shade800,
                      height: 1.25,
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 8),
            // Proximity & Geofence Badge with View Map shortcut
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: customer.geofenceStatus == 'inside'
                    ? Colors.green.shade50
                    : (customer.geofenceStatus == 'outside'
                        ? Colors.blue.shade50
                        : Colors.grey.shade50),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: customer.geofenceStatus == 'inside'
                      ? Colors.green.shade200
                      : (customer.geofenceStatus == 'outside'
                          ? Colors.blue.shade200
                          : Colors.grey.shade300),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    customer.geofenceStatus == 'inside'
                        ? Icons.verified_user_rounded
                        : (customer.geofenceStatus == 'outside'
                            ? Icons.location_on_outlined
                            : Icons.help_outline_rounded),
                    size: 16,
                    color: customer.geofenceStatus == 'inside'
                        ? Colors.green.shade700
                        : (customer.geofenceStatus == 'outside'
                            ? Colors.blue.shade700
                            : Colors.grey.shade600),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      customer.geofenceStatus == 'inside'
                          ? 'Within 200m Geofence${customer.distanceMeters != null ? ' (${customer.distanceMeters}m away)' : ''}'
                          : (customer.geofenceStatus == 'outside'
                              ? 'Outside 200m Geofence${customer.distanceMeters != null ? ' (${customer.distanceMeters}m away)' : ''}'
                              : 'Proximity calculating...'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: customer.geofenceStatus == 'inside'
                            ? Colors.green.shade800
                            : (customer.geofenceStatus == 'outside'
                                ? Colors.blue.shade800
                                : Colors.grey.shade700),
                      ),
                    ),
                  ),
                  if (customer.hasValidCoordinates)
                    InkWell(
                      onTap: () {
                        setState(() {
                          selectedCustomer = customer;
                          isMapView = true;
                        });
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          try {
                            _mapController.move(
                              LatLng(customer.address.latitude!,
                                  customer.address.longitude!),
                              15.5,
                            );
                          } catch (_) {}
                        });
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.blue.shade600,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.map, size: 12, color: Colors.white),
                            SizedBox(width: 4),
                            Text(
                              'View Map',
                              style: TextStyle(
                                fontSize: 11,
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
            ),

            const Divider(height: 24, thickness: 1),

            // Subscribed Services Section Header
            Row(
              children: [
                const Icon(Icons.check_circle_outline,
                    size: 16, color: Colors.blue),
                const SizedBox(width: 6),
                const Text(
                  'Subscribed Services',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: Colors.blueGrey,
                    letterSpacing: 0.3,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // Services list under this resident profile
            ...customer.services.map((service) => _buildServiceTile(service, customer)),
          ],
        ),
      ),
    );
  }

  Widget _buildServiceTile(
    CustomerSubscribedServiceModel service,
    ProviderCustomerModel customer,
  ) {
    final normalizedStatus = service.status.trim().toLowerCase() == 'accepted'
        ? 'Active'
        : service.status;
    final statusColor = _getStatusColor(normalizedStatus);
    final termReq = service.terminationRequest;
    final termStatus = (termReq?['status'] ?? '').toString().trim();

    return InkWell(
      key: Key('provider_customer_service_${service.requestId}'),
      onTap: () async {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ProviderCustomerServiceDetailsScreen(
              customer: customer,
              service: service,
              apiGet: widget.apiGet,
              apiPost: widget.apiPost,
            ),
          ),
        );
        if (mounted) loadCustomers();
      },
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.grey.shade50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: normalizedStatus == 'Paused'
                ? Colors.amber.shade300
                : Colors.grey.shade200,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Service Title + Status Chip + Chevron
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    service.displayService,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Colors.black87,
                    ),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    normalizedStatus,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: statusColor,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(Icons.chevron_right_rounded,
                    size: 18, color: Colors.grey.shade500),
              ],
            ),
            const SizedBox(height: 6),

          // Details row: Start date, Price, Shift
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              if (service.startDate != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.calendar_today,
                        size: 13, color: Colors.grey.shade600),
                    const SizedBox(width: 4),
                    Text(
                      'Since: ${service.startDate}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ],
                ),

              if (service.servicePrice != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.payments_outlined,
                        size: 13, color: Colors.grey.shade600),
                    const SizedBox(width: 4),
                    Text(
                      'Rs. ${service.servicePrice!.toStringAsFixed(0)}${service.priceUnit != null && service.priceUnit!.isNotEmpty ? ' / ${service.priceUnit}' : ''}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade800,
                      ),
                    ),
                  ],
                ),

              if (service.shift != null && service.shift!.isNotEmpty)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.access_time,
                        size: 13, color: Colors.grey.shade600),
                    const SizedBox(width: 4),
                    Text(
                      '${service.shift}${service.fromTime != null ? ' (${service.fromTime} - ${service.toTime ?? ''})' : ''}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ],
                ),

              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.grey.shade200,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  service.requestKind,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: Colors.grey.shade800,
                  ),
                ),
              ),
            ],
          ),
          if (termStatus == 'Pending') ...[
            const SizedBox(height: 6),
            Text(
              'Unsubscribe Request Pending • Tap to view or respond',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Colors.amber.shade900,
              ),
            ),
          ] else if (termStatus == 'Approved') ...[
            const SizedBox(height: 6),
            Text(
              'Subscription Ended',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Colors.red.shade700,
              ),
            ),
          ],
          if (service.activeTemporaryPause != null) ...[
            const SizedBox(height: 6),
            Text(
              service.isTemporarilyPausedToday
                  ? 'Temporarily Paused: ${service.activeTemporaryPause!['from_date'] ?? ''} to ${service.activeTemporaryPause!['to_date'] ?? ''}'
                  : 'Pause Scheduled: ${service.activeTemporaryPause!['from_date'] ?? ''} to ${service.activeTemporaryPause!['to_date'] ?? ''}',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Colors.amber.shade900,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Delivery: ${service.todayDate ?? 'Today'}',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.grey.shade700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      AttendanceStatusBadge(
                        status: service.isTemporarilyPausedToday
                            ? 'Paused'
                            : service.todayAttendanceStatus,
                        compact: true,
                      ),
                      if (service.todayAttendanceStatus == 'Awaiting Resident' &&
                          service.todayAttendance?['seconds_remaining'] != null) ...[
                        const SizedBox(height: 3),
                        Text(
                          formatRemainingWindow(
                            int.tryParse(
                              service.todayAttendance!['seconds_remaining'].toString(),
                            ),
                          ),
                          style: TextStyle(
                            fontSize: 10.5,
                            color: Colors.orange.shade800,
                          ),
                        ),
                      ],
                      if (service.todayAttendanceStatus == 'Disputed' &&
                          (service.todayAttendance?['dispute_reason'] ?? '')
                              .toString()
                              .isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          'Reason: ${service.todayAttendance!['dispute_reason']}',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: Colors.red.shade700,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (normalizedStatus == 'Active' &&
                    service.todayAttendanceStatus == 'Scheduled' &&
                    !service.isTemporarilyPausedToday)
                  ElevatedButton.icon(
                    key: Key('mark_complete_service_${service.requestId}'),
                    onPressed: _completingRequestIds.contains(service.requestId)
                        ? null
                        : () => _markServiceComplete(service),
                    icon: _completingRequestIds.contains(service.requestId)
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check_circle_outline, size: 15),
                    label: Text(
                      _completingRequestIds.contains(service.requestId)
                          ? 'Saving...'
                          : 'Mark Complete',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade600,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
    );
  }

  // ============================================================
  // CUSTOMER MAP VIEW IMPLEMENTATION
  // ============================================================
  Widget _buildCustomerMapView() {
    final customersWithCoords = filteredCustomers
        .where((c) => c.hasValidCoordinates)
        .toList();

    final insideCount =
        allCustomers.where((c) => c.geofenceStatus == 'inside').length;
    final outsideCount =
        allCustomers.where((c) => c.geofenceStatus == 'outside').length;

    LatLng initialCenter;
    if (selectedCustomer != null && selectedCustomer!.hasValidCoordinates) {
      initialCenter = LatLng(
        selectedCustomer!.address.latitude!,
        selectedCustomer!.address.longitude!,
      );
    } else if (providerLiveLocation != null) {
      initialCenter = LatLng(
        providerLiveLocation!.latitude,
        providerLiveLocation!.longitude,
      );
    } else if (customersWithCoords.isNotEmpty) {
      initialCenter = LatLng(
        customersWithCoords.first.address.latitude!,
        customersWithCoords.first.address.longitude!,
      );
    } else {
      initialCenter = const LatLng(33.5970, 73.0550);
    }

    final markers = <Marker>[];

    // 1. Provider Live Location Marker (Blue navigation icon with pulsing halo)
    if (providerLiveLocation != null) {
      markers.add(
        Marker(
          point: LatLng(
            providerLiveLocation!.latitude,
            providerLiveLocation!.longitude,
          ),
          width: 80,
          height: 80,
          alignment: Alignment.center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.blue.shade700,
                  borderRadius: BorderRadius.circular(8),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.15),
                      blurRadius: 4,
                    ),
                  ],
                ),
                child: const Text(
                  'You (GPS)',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Stack(
                alignment: Alignment.center,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.blue.withValues(alpha: 0.25),
                    ),
                  ),
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.blue.shade600,
                      border: Border.all(color: Colors.white, width: 2.5),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.2),
                          blurRadius: 4,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.navigation,
                      size: 15,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    // 2. Customer Delivery Address Markers
    for (final customer in customersWithCoords) {
      final isSelected = selectedCustomer?.residentId == customer.residentId;
      markers.add(
        Marker(
          point: LatLng(
            customer.address.latitude!,
            customer.address.longitude!,
          ),
          width: 90,
          height: 90,
          alignment: Alignment.topCenter,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              // Crucial requirement: Marker click only sets state to view details.
              // It does NOT trigger geofence transitions or send notifications.
              setState(() {
                selectedCustomer = customer;
              });
              try {
                _mapController.move(
                  LatLng(
                    customer.address.latitude!,
                    customer.address.longitude!,
                  ),
                  15.5,
                );
              } catch (_) {}
            },
            child: _buildCustomerMarkerIcon(customer, isSelected),
          ),
        ),
      );
    }

    // 3. Red Search Pin Marker (separate from live GPS and customer markers)
    if (_mapSearchedLocation != null) {
      markers.add(
        buildRedSearchPinMarker(
          point: _mapSearchedLocation!,
          label: _mapSearchedPlaceTitle,
        ),
      );
    }

    return Stack(
      children: [
        // Flutter Map Canvas
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: initialCenter,
            initialZoom: 14.5,
            minZoom: 4.5,
            maxZoom: 18.0,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all,
            ),
            onTap: (_, __) {
              if (selectedCustomer != null) {
                setState(() {
                  selectedCustomer = null;
                });
              }
            },
          ),
          children: [
            const OfflineAwareTileLayers(),
            MarkerLayer(markers: markers),
          ],
        ),

        // Top Floating Summary Pill + Map Search
        Positioned(
          top: 12,
          left: 14,
          right: 14,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.95),
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.12),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: const BoxDecoration(
                            color: Colors.green,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          'Inside: $insideCount',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.black87,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: Colors.indigo.shade600,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          'Outside: $outsideCount',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.black87,
                          ),
                        ),
                      ],
                    ),
                    Text(
                      '${customersWithCoords.length} on Map / ${allCustomers.length} Total',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              MapSearchBar(
                dense: true,
                hintText: 'Search city, market, street on map...',
                onPlaceSelected: (place) {
                  final lat = double.tryParse(place['latitude']?.toString() ?? '');
                  final lon = double.tryParse(place['longitude']?.toString() ?? '');
                  if (lat == null || lon == null) return;
                  final pt = LatLng(lat, lon);
                  setState(() {
                    _mapSearchedLocation = pt;
                    _mapSearchedPlaceTitle = place['name']?.toString() ?? 'Selected Place';
                  });
                  _mapController.move(pt, MapSearchService.recommendedZoomForPlace(place));
                },
                onClear: () {
                  setState(() {
                    _mapSearchedLocation = null;
                    _mapSearchedPlaceTitle = null;
                  });
                },
              ),
            ],
          ),
        ),

        // Floating Action Buttons (Recenter & Refresh)
        Positioned(
          right: 14,
          bottom: selectedCustomer != null ? 240 : 20,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FloatingActionButton.small(
                heroTag: 'recenter_provider_btn',
                backgroundColor: Colors.white,
                foregroundColor: Colors.blue.shade700,
                tooltip: 'My Live GPS Location',
                onPressed: () {
                  if (providerLiveLocation != null) {
                    _mapController.move(
                      LatLng(
                        providerLiveLocation!.latitude,
                        providerLiveLocation!.longitude,
                      ),
                      15.5,
                    );
                  } else if (customersWithCoords.isNotEmpty) {
                    _mapController.move(
                      LatLng(
                        customersWithCoords.first.address.latitude!,
                        customersWithCoords.first.address.longitude!,
                      ),
                      14.5,
                    );
                  }
                },
                child: const Icon(Icons.my_location),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'refresh_customers_map_btn',
                backgroundColor: Colors.white,
                foregroundColor: Colors.black87,
                tooltip: 'Refresh Customer Data',
                onPressed: loadCustomers,
                child: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),

        // Bottom Selected Customer Detail Card
        if (selectedCustomer != null)
          Positioned(
            left: 14,
            right: 14,
            bottom: 16,
            child: _buildCustomerDetailCard(selectedCustomer!),
          ),

        // No Coordinates Notice
        if (customersWithCoords.isEmpty)
          Positioned(
            bottom: 20,
            left: 20,
            right: 20,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.amber.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.shade300),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline,
                      size: 20, color: Colors.amber.shade900),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'None of your active customers have saved delivery coordinates yet.',
                      style: TextStyle(fontSize: 12, color: Colors.black87),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  // ============================================================
  // CUSTOMER MARKER ICON
  // ============================================================
  Widget _buildCustomerMarkerIcon(
      ProviderCustomerModel customer, bool isSelected) {
    Color markerColor;
    String statusLabel;
    if (customer.geofenceStatus == 'inside') {
      markerColor = Colors.green.shade600;
      statusLabel = customer.distanceMeters != null
          ? '${customer.distanceMeters}m'
          : 'Inside';
    } else if (customer.geofenceStatus == 'outside') {
      markerColor = Colors.indigo.shade600;
      statusLabel = customer.distanceMeters != null
          ? '${customer.distanceMeters}m'
          : 'Outside';
    } else {
      markerColor = Colors.amber.shade800;
      statusLabel = 'Pending';
    }

    final firstName = customer.residentName.trim().split(' ').first;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Name & Distance Pill
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: isSelected ? Colors.black87 : Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isSelected ? Colors.amber : markerColor,
              width: isSelected ? 1.5 : 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.15),
                blurRadius: 4,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: Text(
            '$firstName ($statusLabel)',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.bold,
              color: isSelected ? Colors.white : Colors.black87,
            ),
          ),
        ),
        const SizedBox(height: 2),
        // Pin icon with halo
        Stack(
          alignment: Alignment.center,
          children: [
            if (isSelected || customer.geofenceStatus == 'inside')
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: markerColor.withValues(alpha: 0.25),
                ),
              ),
            Icon(
              Icons.location_on,
              size: isSelected ? 38 : 32,
              color: markerColor,
            ),
            Positioned(
              top: isSelected ? 8 : 6,
              child: Container(
                width: 10,
                height: 10,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ============================================================
  // CUSTOMER DETAIL CARD (Tapped Marker Inspector)
  // ============================================================
  Widget _buildCustomerDetailCard(ProviderCustomerModel customer) {
    final isInside = customer.geofenceStatus == 'inside';
    final isOutside = customer.geofenceStatus == 'outside';

    Color badgeColor = isInside
        ? Colors.green
        : (isOutside ? Colors.indigo : Colors.amber.shade800);
    String badgeText = isInside
        ? 'Inside 200m Geofence'
        : (isOutside ? 'Outside 200m Geofence' : 'Proximity Pending');
    IconData badgeIcon = isInside
        ? Icons.verified
        : (isOutside ? Icons.location_off : Icons.help_outline);

    return Card(
      elevation: 8,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Top row: Avatar, Name, Phone, Close button
            Row(
              children: [
                ProfileAvatar(
                  imageUrl: customer.residentImage,
                  name: customer.residentName,
                  radius: 20,
                  backgroundColor: Colors.blue.shade100,
                  foregroundColor: Colors.blue.shade900,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        customer.residentName,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: Colors.black87,
                        ),
                      ),
                      if (customer.residentContact != null &&
                          customer.residentContact!.isNotEmpty)
                        Text(
                          customer.residentContact!,
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 20),
                  onPressed: () {
                    setState(() {
                      selectedCustomer = null;
                    });
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),

            // Geofence status and distance badge
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: badgeColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: badgeColor.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  Icon(badgeIcon, size: 16, color: badgeColor),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      customer.distanceMeters != null
                          ? '$badgeText (${customer.distanceMeters}m away)'
                          : badgeText,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: badgeColor,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),

            // Delivery Address
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.location_on,
                    size: 16, color: Colors.redAccent),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    customer.address.formattedAddress,
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey.shade800,
                      height: 1.25,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // Subscribed Services Chips
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: customer.services.map((svc) {
                final statusColor = _getStatusColor(svc.status);
                return Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        svc.displayService,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Colors.black87,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '(${svc.status})',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: statusColor,
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          ],
        ),
      ),
    );
  }
}

