import 'package:flutter/material.dart';

import '../../models/resident_provider_model.dart';
import '../../models/resident_service_model.dart';
import '../../services/ad_feature_config.dart';
import '../../services/api_service.dart';
import '../../services/global.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/promoted_service_card.dart';
import '../../widgets/user_reputation_sheet.dart';

typedef ResidentProviderSearchApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
});

class ResidentSearchProviders extends StatefulWidget {
  final ResidentServiceModel service;
  final String? serviceDate;
  final ResidentProviderSearchApiPost? apiPost;

  const ResidentSearchProviders({
    super.key,
    required this.service,
    this.serviceDate,
    this.apiPost,
  });

  @override
  State<ResidentSearchProviders> createState() =>
      _ResidentSearchProvidersState();
}

class _ResidentSearchProvidersState extends State<ResidentSearchProviders> {
  final List<ResidentProviderModel> providers = [];
  List<Map<String, dynamic>> _promotedAds = [];
  final Set<int> _countedAdIdsThisScreen = <int>{};
  bool isLoading = true;
  int? sendingProviderId;

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    search();
    _loadPromotedAds();
  }

  Future<void> _loadPromotedAds() async {
    if (!isAdsFeatureEnabled) {
      if (mounted) setState(() => _promotedAds = []);
      return;
    }
    final residentId = currentUser?.userId;
    if (residentId == null) return;
    try {
      final res = await ApiService.get(
        '/api/ads/eligible',
        queryParameters: {
          'resident_id': '$residentId',
          if (widget.service.subserviceId > 0)
            'subservice_id': '${widget.service.subserviceId}',
        },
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
      // Non-blocking
    }
  }

  Future<void> _recordPromotedAdView(Map<String, dynamic> ad) async {
    final adId = int.tryParse((ad['ad_request_id'] ?? '').toString());
    final residentId = currentUser?.userId;
    if (adId == null || residentId == null || !isAdsFeatureEnabled) return;
    if (_countedAdIdsThisScreen.contains(adId)) return;
    _countedAdIdsThisScreen.add(adId);
    try {
      await ApiService.post(
        '/api/ads/requests/$adId/view',
        body: {'resident_user_id': residentId},
        headers: {'x-user-id': '$residentId'},
      );
    } catch (_) {}
  }

  void _onViewPromotedAd(Map<String, dynamic> ad) {
    final targetProviderId =
        int.tryParse((ad['provider_offering_id'] ?? ad['provider_id'] ?? '').toString());
    final match = providers.where((p) => p.providerId == targetProviderId).toList();
    if (match.isNotEmpty) {
      final prov = match.first;
      setState(() {
        _searchController.text = prov.providerName;
        _searchQuery = prov.providerName;
      });
      return;
    }
    final name = (ad['provider_name'] ?? '').toString();
    if (name.isNotEmpty) {
      setState(() {
        _searchController.text = name;
        _searchQuery = name;
      });
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<ResidentProviderModel> get _filteredProviders {
    final query = _searchQuery.trim().toLowerCase();
    if (query.isEmpty) return providers;
    return providers.where((p) {
      final name = p.providerName.toLowerCase();
      final service = p.serviceName.toLowerCase();
      final subService = p.subService.toLowerCase();
      final time = p.availableTime.toLowerCase();
      final distance = p.distance.toLowerCase();
      return name.contains(query) ||
          service.contains(query) ||
          subService.contains(query) ||
          time.contains(query) ||
          distance.contains(query);
    }).toList();
  }

  Future<void> search() async {
    final resident = currentUser;
    if (resident == null) {
      if (mounted) setState(() => isLoading = false);
      return;
    }

    if (mounted) setState(() => isLoading = true);
    try {
      final result = await (widget.apiPost ?? ApiService.post)(
        '/api/resident/providers/search',
        body: {
          'resident_id': resident.userId,
          'subservice_id': widget.service.subserviceId,
          'schedule': widget.service.schedule,
          if (widget.service.availabilityStartTime != null &&
              widget.service.availabilityStartTime!.isNotEmpty)
            'availability_start_time': widget.service.availabilityStartTime,
        },
      );
      final data = result['providers'];
      if (data is! List) {
        throw Exception('The server did not return provider results.');
      }

      final items = data.whereType<Map>().map((raw) {
        final item = Map<String, dynamic>.from(raw);
        final schedule = (item['schedule'] as List? ?? [])
            .whereType<Map>()
            .map((entry) => Map<String, dynamic>.from(entry))
            .toList();
        final availableTime = formatProviderScheduleSummary(schedule);
        final avgRating =
            double.tryParse(item['average_rating']?.toString() ?? '0') ?? 0.0;
        final totalRatings =
            int.tryParse(item['total_ratings']?.toString() ?? '0') ?? 0;
        return ResidentProviderModel(
          providerId: int.parse(item['provider_id'].toString()),
          userId: int.parse(item['user_id'].toString()),
          providerName: item['provider_name']?.toString() ?? 'Provider',
          serviceName: item['service_name']?.toString() ?? '',
          subService: item['subservice_name']?.toString() ?? '',
          distance:
              '${double.parse(item['distance_km'].toString()).toStringAsFixed(1)} km',
          rating: totalRatings > 0
              ? '${avgRating.toStringAsFixed(1)} ($totalRatings)'
              : '—',
          price: 'Rs. ${item['unit_price']}',
          availableTime: availableTime,
          feedback: item['latest_review_comment']?.toString() ?? '',
          providerImage: (item['provider_image'] ?? item['user_image'])
              ?.toString(),
          averageRating: avgRating,
          totalRatings: totalRatings,
          schedule: schedule,
        );
      }).toList();

      if (!mounted) return;
      setState(() {
        providers
          ..clear()
          ..addAll(items);
        isLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => isLoading = false);
      _showMessage('Could not search providers: $error');
    }
  }

  String _normalizeShiftKey(dynamic raw) {
    final s = (raw ?? '').toString().trim().toLowerCase();
    if (s == 'morning' || s == 'morning shift') return 'morning';
    if (s == 'afternoon' || s == 'afternoon shift') return 'afternoon';
    if (s == 'evening' || s == 'evening shift') return 'evening';
    return s;
  }

  /// Validates that every requested weekday and shift is offered by [provider].
  /// Returns null when valid, or a user-facing error message when invalid.
  String? _validateScheduleForProvider(ResidentProviderModel provider) {
    if (provider.schedule.isEmpty) {
      return null; // Open availability
    }

    for (final dayEntry in widget.service.schedule) {
      final dayTitle = (dayEntry['day_title'] ?? '').toString().trim();
      if (dayTitle.isEmpty) continue;
      final dayLower = dayTitle.toLowerCase();

      final offeredForDay = provider.schedule.where((s) {
        return (s['day_title'] ?? '').toString().trim().toLowerCase() ==
            dayLower;
      }).toList();

      if (offeredForDay.isEmpty) {
        return '${provider.providerName} is not available on $dayTitle.';
      }

      final reqShifts = dayEntry['shifts'];
      if (reqShifts is List && reqShifts.isNotEmpty) {
        final offeredKeys = offeredForDay
            .map((s) => _normalizeShiftKey(s['shift_title']))
            .where((k) => k.isNotEmpty)
            .toSet();
        final offeredLabels = offeredForDay
            .map((s) => (s['shift_title'] ?? '').toString().trim())
            .where((t) => t.isNotEmpty)
            .toSet()
            .join(', ');

        // for (final req in reqShifts) {
        //     final rawTitle = req is Map ? req['title'] : req;
        //     final reqKey = _normalizeShiftKey(rawTitle);
        //     if (reqKey.isNotEmpty && !offeredKeys.contains(reqKey)) {
        //       return '${provider.providerName} only offers $offeredLabels on $dayTitle (not $rawTitle).';
        //     }
        // }

        final requestedKeys = reqShifts
            .map((req) {
              final rawTitle = req is Map ? req['title'] : req;
              return _normalizeShiftKey(rawTitle);
            })
            .where((k) => k.isNotEmpty)
            .toSet();

        final hasMatchingShift = requestedKeys.any(
          (key) => offeredKeys.contains(key),
        );

        if (requestedKeys.isNotEmpty && !hasMatchingShift) {
          return '${provider.providerName} is not available in any of the selected shifts on $dayTitle.';
        }
      }
    }

    return null;
  }

  void selectProvider(ResidentProviderModel provider) {
    sendRequest(provider);
  }

  Future<void> sendRequest(ResidentProviderModel provider) async {
    final resident = currentUser;
    if (resident == null) {
      _showMessage('Please sign in again.');
      return;
    }

    final validationError = _validateScheduleForProvider(provider);
    if (validationError != null) {
      _showMessage(validationError);
      return;
    }

    setState(() => sendingProviderId = provider.providerId);
    try {
      final result = await (widget.apiPost ?? ApiService.post)(
        '/api/resident/requests',
        body: {
          'resident_id': resident.userId,
          'provider_id': provider.providerId,
          'provider_user_id': provider.userId,
          'subservice_id': widget.service.subserviceId,
          'service_type': widget.service.serviceType,
          'repeat_type': widget.service.repeatType,
          'schedule': widget.service.schedule,
          'price': widget.service.price,
          'start_date': widget.serviceDate,
          if (widget.service.availabilityStartTime != null &&
              widget.service.availabilityStartTime!.isNotEmpty)
            'availability_start_time': widget.service.availabilityStartTime,
        },
      );
      if (!mounted) return;
      _showMessage(
        result['message']?.toString() ?? 'Request sent to provider.',
      );
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      _showMessage('Could not send request: $error');
    } finally {
      if (mounted) setState(() => sendingProviderId = null);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final displayedProviders = _filteredProviders;

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
        elevation: 1,
        title: const Text(
          'Search Providers',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh provider availability',
            onPressed: isLoading ? null : search,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          // Top Search Bar & Summary Card
          _buildSearchHeader(displayedProviders.length),

          // Main Provider Results
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : providers.isEmpty
                ? _buildEmptyState()
                : displayedProviders.isEmpty
                ? _buildNoSearchResults()
                : RefreshIndicator(
                    onRefresh: () async {
                      await search();
                      await _loadPromotedAds();
                    },
                    child: ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      itemCount: (isAdsFeatureEnabled ? _promotedAds.length : 0) +
                          displayedProviders.length,
                      itemBuilder: (context, index) {
                        final adCount =
                            isAdsFeatureEnabled ? _promotedAds.length : 0;
                        if (index < adCount) {
                          final ad = _promotedAds[index];
                          return PromotedServiceCard(
                            key: ValueKey('search_ad_${ad['ad_request_id']}'),
                            ad: ad,
                            onBecameVisible: () => _recordPromotedAdView(ad),
                            onViewService: () => _onViewPromotedAd(ad),
                          );
                        }
                        return _buildProviderCard(
                          displayedProviders[index - adCount],
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchHeader(int matchCount) {
    final serviceTitle = widget.service.subService.isNotEmpty
        ? '${widget.service.serviceName} • ${widget.service.subService}'
        : widget.service.serviceName;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(
          bottom: BorderSide(color: const Color(0xFFE2E8F0), width: 1.2),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Service name and available count badge
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: Colors.blue.shade50,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  Icons.room_service_outlined,
                  size: 16,
                  color: Colors.blue.shade700,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  serviceTitle,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (!isLoading)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: matchCount > 0
                        ? const Color(0xFFDCFCE7)
                        : Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: matchCount > 0
                          ? const Color(0xFF86EFAC)
                          : Colors.grey.shade300,
                    ),
                  ),
                  child: Text(
                    '$matchCount Available',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                      color: matchCount > 0
                          ? const Color(0xFF15803D)
                          : Colors.grey.shade700,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),

          // Search text input
          Container(
            height: 44,
            decoration: BoxDecoration(
              color: const Color(0xFFF1F5F9),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFCBD5E1)),
            ),
            child: TextField(
              controller: _searchController,
              onChanged: (val) {
                setState(() => _searchQuery = val);
              },
              style: const TextStyle(fontSize: 14, color: Color(0xFF0F172A)),
              decoration: InputDecoration(
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                prefixIcon: const Icon(
                  Icons.search_rounded,
                  color: Color(0xFF64748B),
                  size: 20,
                ),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: Color(0xFF64748B),
                        ),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                      )
                    : null,
                hintText: 'Search by provider name, shift, or area...',
                hintStyle: const TextStyle(
                  fontSize: 13,
                  color: Color(0xFF94A3B8),
                ),
                border: InputBorder.none,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.blue.shade50,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.person_search_rounded,
                size: 48,
                color: Colors.blue.shade300,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'No Providers Found Nearby',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
                color: Color(0xFF1E293B),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'No providers with this service and available shifts were found. Check that your location is saved and providers serve your area.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                color: Color(0xFF64748B),
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: search,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('Try Again'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blue,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNoSearchResults() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.search_off_rounded,
              size: 46,
              color: Colors.grey.shade400,
            ),
            const SizedBox(height: 12),
            Text(
              "No providers matching '$_searchQuery'",
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: Color(0xFF1E293B),
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Try adjusting your search terms or clear the filter to see all providers.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 14),
            OutlinedButton(
              onPressed: () {
                _searchController.clear();
                setState(() => _searchQuery = '');
              },
              child: const Text('Clear Search'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProviderCard(ResidentProviderModel provider) {
    final isSending = sendingProviderId == provider.providerId;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0), width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Provider Header Row (Avatar, Name, Distance)
            Row(
              children: [
                ProfileAvatar(
                  imageUrl: provider.providerImage,
                  name: provider.providerName,
                  radius: 22,
                  backgroundColor: Colors.blue.shade100,
                  foregroundColor: Colors.blue.shade800,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        provider.providerName,
                        style: const TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF0F172A),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Service: ${provider.serviceName} • Item: ${provider.subService}',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: Colors.grey.shade700,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.blue.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.blue.shade200),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.location_on_rounded,
                        size: 13,
                        color: Colors.blue.shade700,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        'Distance: ${provider.distance}',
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
            if (provider.feedback.trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                '"${provider.feedback.trim()}"',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                  color: Colors.grey.shade700,
                ),
              ),
            ],

            const SizedBox(height: 10),
            const Divider(height: 1, color: Color(0xFFF1F5F9)),
            const SizedBox(height: 10),

            // Price and Rating Row
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFDCFCE7),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFF86EFAC)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.payments_outlined,
                        size: 14,
                        color: Colors.green.shade800,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Provider price: ${provider.price}',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.bold,
                          color: Colors.green.shade900,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => showUserReputationSheet(
                    context,
                    userId: provider.userId,
                    userName: provider.providerName,
                    userImage: provider.providerImage,
                    roleLabel: 'Provider',
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.amber.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.amber.shade200),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.star_rounded,
                          size: 14,
                          color: Colors.amber.shade700,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          provider.rating.isNotEmpty && provider.rating != '—'
                              ? provider.rating
                              : 'No ratings yet',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.amber.shade900,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (provider.feedback.trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                '"${provider.feedback.trim()}"',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                  color: Colors.grey.shade700,
                ),
              ),
            ],

            const SizedBox(height: 10),

            // Available Shifts Container
            _buildAvailableShiftsSection(provider),

            const SizedBox(height: 12),

            // Request Action Button
            SizedBox(
              width: double.infinity,
              height: 44,
              child: ElevatedButton(
                onPressed: sendingProviderId == null
                    ? () => selectProvider(provider)
                    : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,
                  foregroundColor: Colors.white,
                  elevation: 1,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                child: isSending
                    ? const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          ),
                          SizedBox(width: 8),
                          Text(
                            'Sending...',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      )
                    : const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.send_rounded, size: 16),
                          SizedBox(width: 6),
                          Text(
                            'Request This Provider',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAvailableShiftsSection(ResidentProviderModel provider) {
    return AvailableShiftsScheduleCard(schedule: provider.schedule);
  }
}

/// Structured, weekday-ordered schedule panel for the Available Shifts section.
class AvailableShiftsScheduleCard extends StatelessWidget {
  final List<Map<String, dynamic>> schedule;

  const AvailableShiftsScheduleCard({
    super.key,
    required this.schedule,
  });

  @override
  Widget build(BuildContext context) {
    final groupedDays = groupAndSortProviderSchedule(schedule);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.schedule_rounded,
                size: 14,
                color: Color(0xFF475569),
              ),
              const SizedBox(width: 5),
              const Expanded(
                child: Text(
                  'Available shifts',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF334155),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (groupedDays.isEmpty)
            Text(
              'Flexible / Open availability',
              style: TextStyle(
                fontSize: 12,
                color: Colors.blueGrey.shade700,
              ),
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (int i = 0; i < groupedDays.length; i++) ...[
                  if (i > 0)
                    const Divider(
                      height: 12,
                      thickness: 0.7,
                      color: Color(0xFFE2E8F0),
                    ),
                  _buildDayScheduleItem(groupedDays[i]),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildDayScheduleItem(DayScheduleGroup group) {
    if (group.shifts.length == 1) {
      final slot = group.shifts.first;
      return Row(
        children: [
          Expanded(
            flex: 3,
            child: Text(
              group.dayTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF1E293B),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            flex: 0,
            child: _buildShiftBadge(slot.shiftTitle),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 4,
            child: Align(
              alignment: Alignment.centerRight,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text(
                  slot.timeRange,
                  maxLines: 1,
                  softWrap: false,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: Colors.blueGrey.shade800,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          group.dayTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: Color(0xFF1E293B),
          ),
        ),
        for (final slot in group.shifts)
          Padding(
            padding: const EdgeInsets.only(left: 10, top: 5),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 4,
                  margin: const EdgeInsets.only(right: 6),
                  decoration: BoxDecoration(
                    color: Colors.blueGrey.shade400,
                    shape: BoxShape.circle,
                  ),
                ),
                Flexible(
                  flex: 0,
                  child: _buildShiftBadge(slot.shiftTitle),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(
                        slot.timeRange,
                        maxLines: 1,
                        softWrap: false,
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: Colors.blueGrey.shade800,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildShiftBadge(String shiftTitle) {
    final lower = shiftTitle.trim().toLowerCase();
    final Color bg;
    final Color fg;
    final Color border;

    if (lower.contains('morning')) {
      bg = Colors.amber.shade50;
      fg = Colors.orange.shade900;
      border = Colors.amber.shade200;
    } else if (lower.contains('afternoon')) {
      bg = Colors.lightBlue.shade50;
      fg = Colors.blue.shade800;
      border = Colors.lightBlue.shade200;
    } else if (lower.contains('evening')) {
      bg = Colors.indigo.shade50;
      fg = Colors.indigo.shade800;
      border = Colors.indigo.shade200;
    } else {
      bg = Colors.blueGrey.shade50;
      fg = Colors.blueGrey.shade800;
      border = Colors.blueGrey.shade200;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: border),
      ),
      child: Text(
        shiftTitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
    );
  }
}

/// Structured shift slot for display in a day's schedule row.
class ShiftScheduleSlot {
  final String shiftTitle;
  final String timeRange;
  final int shiftOrder;

  const ShiftScheduleSlot({
    required this.shiftTitle,
    required this.timeRange,
    required this.shiftOrder,
  });
}

/// Grouped shifts for a single weekday ordered Monday -> Sunday.
class DayScheduleGroup {
  final String dayTitle;
  final int dayOrder;
  final List<ShiftScheduleSlot> shifts;

  const DayScheduleGroup({
    required this.dayTitle,
    required this.dayOrder,
    required this.shifts,
  });
}

const Map<String, ({int order, String label})> _weekdayMeta = {
  'monday': (order: 0, label: 'Monday'),
  'mon': (order: 0, label: 'Monday'),
  'tuesday': (order: 1, label: 'Tuesday'),
  'tue': (order: 1, label: 'Tuesday'),
  'tues': (order: 1, label: 'Tuesday'),
  'wednesday': (order: 2, label: 'Wednesday'),
  'wed': (order: 2, label: 'Wednesday'),
  'thursday': (order: 3, label: 'Thursday'),
  'thu': (order: 3, label: 'Thursday'),
  'thur': (order: 3, label: 'Thursday'),
  'thurs': (order: 3, label: 'Thursday'),
  'friday': (order: 4, label: 'Friday'),
  'fri': (order: 4, label: 'Friday'),
  'saturday': (order: 5, label: 'Saturday'),
  'sat': (order: 5, label: 'Saturday'),
  'sunday': (order: 6, label: 'Sunday'),
  'sun': (order: 6, label: 'Sunday'),
};

/// Safely converts a 24-hour time string (e.g., "06:00", "17:00", "00:00", "12:00:00")
/// into 12-hour AM/PM format (e.g., "6:00 AM", "5:00 PM", "12:00 AM", "12:00 PM").
/// Returns an empty string for null, empty, or invalid inputs.
String formatTimeTo12Hour(dynamic rawTime) {
  if (rawTime == null) return '';
  final trimmed = rawTime.toString().trim();
  if (trimmed.isEmpty || trimmed.toLowerCase() == 'null') return '';

  // Handle already formatted AM/PM inputs safely while normalizing spacing/casing
  final amPmMatch = RegExp(
    r'^(\d{1,2})(?::(\d{2}))?(?::\d{2})?\s*(am|pm)$',
    caseSensitive: false,
  ).firstMatch(trimmed);
  if (amPmMatch != null) {
    final hour = int.tryParse(amPmMatch.group(1)!);
    final minute = int.tryParse(amPmMatch.group(2) ?? '00');
    final period = amPmMatch.group(3)!.toUpperCase();
    if (hour == null ||
        minute == null ||
        hour < 1 ||
        hour > 12 ||
        minute < 0 ||
        minute > 59) {
      return '';
    }
    return '$hour:${minute.toString().padLeft(2, '0')} $period';
  }

  // Handle 24-hour inputs like "00:00", "6:30", "17:00", "20:00:00", or "17"
  final match24 = RegExp(
    r'^(\d{1,2})(?::(\d{2}))?(?::\d{2}(?:\.\d+)?)?$',
  ).firstMatch(trimmed);
  if (match24 == null) return '';

  final hour24 = int.tryParse(match24.group(1)!);
  final minute = int.tryParse(match24.group(2) ?? '00');
  if (hour24 == null ||
      minute == null ||
      hour24 < 0 ||
      hour24 > 23 ||
      minute < 0 ||
      minute > 59) {
    return '';
  }

  final period = hour24 >= 12 ? 'PM' : 'AM';
  final hour12 = hour24 % 12 == 0 ? 12 : hour24 % 12;
  return '$hour12:${minute.toString().padLeft(2, '0')} $period';
}

/// Safely formats a start/end 24-hour range into 12-hour AM/PM display text.
String formatTimeRange12Hour(dynamic rawFrom, dynamic rawTo) {
  final from = formatTimeTo12Hour(rawFrom);
  final to = formatTimeTo12Hour(rawTo);
  if (from.isNotEmpty && to.isNotEmpty) return '$from – $to';
  if (from.isNotEmpty) return 'From $from';
  if (to.isNotEmpty) return 'Until $to';
  return 'Timing unavailable';
}

({int order, String label}) _resolveDayMeta(dynamic rawDay) {
  final cleaned = (rawDay ?? '').toString().trim();
  if (cleaned.isEmpty) return (order: 99, label: 'Day');
  final key = cleaned.toLowerCase();
  final known = _weekdayMeta[key];
  if (known != null) return known;
  return (
    order: 99,
    label: cleaned[0].toUpperCase() + cleaned.substring(1),
  );
}

({int order, String label}) _resolveShiftMeta(dynamic rawShift) {
  final cleaned = (rawShift ?? '').toString().trim();
  if (cleaned.isEmpty) return (order: 10, label: 'Shift');
  final lower = cleaned.toLowerCase();
  if (lower == 'morning' || lower == 'morning shift') {
    return (order: 0, label: 'Morning');
  }
  if (lower == 'afternoon' || lower == 'afternoon shift') {
    return (order: 1, label: 'Afternoon');
  }
  if (lower == 'evening' || lower == 'evening shift') {
    return (order: 2, label: 'Evening');
  }
  if (lower == 'night' || lower == 'night shift') {
    return (order: 3, label: 'Night');
  }
  return (
    order: 10,
    label: cleaned[0].toUpperCase() + cleaned.substring(1),
  );
}

/// Groups raw provider schedule entries by weekday in strict Monday -> Sunday order
/// without mutating [rawSchedule] or dropping multiple shifts on the same day.
List<DayScheduleGroup> groupAndSortProviderSchedule(
  List<Map<String, dynamic>> rawSchedule,
) {
  if (rawSchedule.isEmpty) return const [];

  final byDay = <String, ({int order, String label, List<ShiftScheduleSlot> slots, Set<String> seen})>{};

  for (final entry in rawSchedule) {
    final dayMeta = _resolveDayMeta(entry['day_title']);
    final shiftMeta = _resolveShiftMeta(entry['shift_title']);
    final timeRange = formatTimeRange12Hour(entry['from_time'], entry['to_time']);
    final dedupeKey = '${shiftMeta.label.toLowerCase()}|$timeRange';

    final bucket = byDay.putIfAbsent(
      dayMeta.label.toLowerCase(),
      () => (
        order: dayMeta.order,
        label: dayMeta.label,
        slots: <ShiftScheduleSlot>[],
        seen: <String>{},
      ),
    );

    if (bucket.seen.add(dedupeKey)) {
      bucket.slots.add(
        ShiftScheduleSlot(
          shiftTitle: shiftMeta.label,
          timeRange: timeRange,
          shiftOrder: shiftMeta.order,
        ),
      );
    }
  }

  final groups = byDay.values.map((bucket) {
    final sortedSlots = List<ShiftScheduleSlot>.from(bucket.slots)
      ..sort((a, b) {
        if (a.shiftOrder != b.shiftOrder) {
          return a.shiftOrder.compareTo(b.shiftOrder);
        }
        return a.shiftTitle.compareTo(b.shiftTitle);
      });
    return DayScheduleGroup(
      dayTitle: bucket.label,
      dayOrder: bucket.order,
      shifts: sortedSlots,
    );
  }).toList()
    ..sort((a, b) {
      if (a.dayOrder != b.dayOrder) return a.dayOrder.compareTo(b.dayOrder);
      return a.dayTitle.compareTo(b.dayTitle);
    });

  return groups;
}

/// Builds a readable 12-hour weekday-sorted summary string for live search filtering.
String formatProviderScheduleSummary(List<Map<String, dynamic>> rawSchedule) {
  final groups = groupAndSortProviderSchedule(rawSchedule);
  return groups
      .expand(
        (day) => day.shifts.map(
          (slot) => '${day.dayTitle}: ${slot.shiftTitle} (${slot.timeRange})',
        ),
      )
      .join(', ');
}
