import 'package:flutter/material.dart';

import '../../services/api_service.dart';
import '../../services/global.dart';
import '../../widgets/profile_avatar.dart';

typedef AddNewFriendApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

typedef AddNewFriendApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

class AddNewFriendScreen extends StatefulWidget {
  final AddNewFriendApiGet? apiGet;
  final AddNewFriendApiPost? apiPost;
  final int? initialRadiusKm;
  final VoidCallback? onRequestSentOrAccepted;
  final String? role;
  final String? serviceName;

  const AddNewFriendScreen({
    super.key,
    this.apiGet,
    this.apiPost,
    this.initialRadiusKm,
    this.onRequestSentOrAccepted,
    this.role,
    this.serviceName,
  });

  @override
  State<AddNewFriendScreen> createState() => _AddNewFriendScreenState();
}

class _AddNewFriendScreenState extends State<AddNewFriendScreen> {
  // Available radius steps: 1 KM → 2 KM → 5 KM → 10 KM → 15 KM → 20 KM
  static const List<int> radiusSteps = [1, 2, 5, 10, 15, 20];

  int currentRadiusIndex = 0; // Starts at 1 KM
  int get currentRadiusKm => radiusSteps[currentRadiusIndex];

  final TextEditingController searchController = TextEditingController();
  final List<Map<String, dynamic>> nearbyUsers = [];
  bool isLoading = false;
  String? errorMessage;
  bool currentUserHasLocation = true;

  // Track pending request loading state per user_id
  final Set<int> sendingRequestUserIds = {};

  @override
  void initState() {
    super.initState();
    if (widget.initialRadiusKm != null) {
      final idx = radiusSteps.indexOf(widget.initialRadiusKm!);
      if (idx != -1) currentRadiusIndex = idx;
    }
    loadNearbyUsers();
  }

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  Future<void> loadNearbyUsers() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      setState(() {
        errorMessage = 'Please sign in to discover nearby users.';
      });
      return;
    }

    if (isLoading) return; // Prevent concurrent requests

    setState(() {
      isLoading = true;
      errorMessage = null;
    });

    try {
      final getter = widget.apiGet ?? ApiService.get;
      final effectiveRole = widget.role ?? currentUser?.role;
      final queryParams = {
        'radius': '$currentRadiusKm',
        if (searchController.text.trim().isNotEmpty)
          'search': searchController.text.trim(),
        if (effectiveRole != null && effectiveRole.isNotEmpty)
          'role': effectiveRole,
        if (widget.serviceName != null && widget.serviceName!.isNotEmpty)
          'service_name': widget.serviceName!,
      };

      final result = await getter(
        '/api/friends/nearby',
        queryParameters: queryParams,
        headers: {'x-user-id': '$userId'},
      );

      if (!mounted) return;

      if (result['success'] == true) {
        final list = result['users'];
        setState(() {
          currentUserHasLocation = result['current_user_has_location'] != false;
          nearbyUsers
            ..clear()
            ..addAll(
              (list as List? ?? []).whereType<Map>().map(
                    (u) => Map<String, dynamic>.from(u),
                  ),
            );
          isLoading = false;
        });
      } else {
        setState(() {
          errorMessage = result['message']?.toString() ?? 'Failed to load users.';
          isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        errorMessage = e.toString().replaceFirst('Exception: ', '');
        isLoading = false;
      });
    }
  }

  void increaseRadius() {
    if (currentRadiusIndex < radiusSteps.length - 1 && !isLoading) {
      setState(() => currentRadiusIndex++);
      loadNearbyUsers();
    }
  }

  void decreaseRadius() {
    if (currentRadiusIndex > 0 && !isLoading) {
      setState(() => currentRadiusIndex--);
      loadNearbyUsers();
    }
  }

  Future<void> sendFriendRequest(Map<String, dynamic> user) async {
    final targetUserId = int.tryParse(user['user_id'].toString());
    final currentId = currentUser?.userId;
    if (targetUserId == null || currentId == null) return;

    setState(() => sendingRequestUserIds.add(targetUserId));

    try {
      final poster = widget.apiPost ?? ApiService.post;
      final result = await poster(
        '/api/friends/request',
        body: {'recipient_user_id': targetUserId},
        headers: {'x-user-id': '$currentId'},
      );

      if (!mounted) return;

      if (result['success'] == true) {
        setState(() {
          user['friend_status'] = 'RequestSent';
          user['friend_request_id'] = result['friend_request_id'];
        });
        _showMessage(result['message']?.toString() ?? 'Friend request sent!');
        widget.onRequestSentOrAccepted?.call();
      } else {
        _showMessage(result['message']?.toString() ?? 'Could not send request.');
      }
    } catch (e) {
      if (mounted) {
        final errText = e.toString().replaceFirst('Exception: ', '');
        _showMessage(errText);
      }
    } finally {
      if (mounted) {
        setState(() => sendingRequestUserIds.remove(targetUserId));
      }
    }
  }

  Future<void> respondToRequest(Map<String, dynamic> user, String action) async {
    final requestId = int.tryParse(user['friend_request_id']?.toString() ?? '');
    final currentId = currentUser?.userId;
    final targetUserId = int.tryParse(user['user_id'].toString());
    if (requestId == null || currentId == null || targetUserId == null) return;

    setState(() => sendingRequestUserIds.add(targetUserId));

    try {
      final poster = widget.apiPost ?? ApiService.post;
      final result = await poster(
        '/api/friends/respond',
        body: {
          'friend_request_id': requestId,
          'action': action,
        },
        headers: {'x-user-id': '$currentId'},
      );

      if (!mounted) return;

      if (result['success'] == true) {
        _showMessage(result['message']?.toString() ?? 'Updated.');
        // Refresh the list so accepted friend disappears from discovery and appears in accepted list
        await loadNearbyUsers();
        widget.onRequestSentOrAccepted?.call();
      } else {
        _showMessage(result['message']?.toString() ?? 'Could not respond.');
      }
    } catch (e) {
      if (mounted) _showMessage('Error: $e');
    } finally {
      if (mounted && targetUserId != null) {
        setState(() => sendingRequestUserIds.remove(targetUserId));
      }
    }
  }

  void _showMessage(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final isMinRadius = (currentRadiusIndex == 0);
    final isMaxRadius = (currentRadiusIndex == radiusSteps.length - 1);

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text(
          'Add New Friend',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
      ),
      body: Column(
        children: [
          // 1. Search Bar & Radius Controls Container
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Column(
              children: [
                // Search field
                TextField(
                  controller: searchController,
                  onSubmitted: (_) => loadNearbyUsers(),
                  decoration: InputDecoration(
                    hintText: 'Search by name, area or role...',
                    prefixIcon: const Icon(Icons.search, color: Colors.blue),
                    suffixIcon: searchController.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear, size: 20),
                            onPressed: () {
                              searchController.clear();
                              loadNearbyUsers();
                            },
                          )
                        : null,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: Colors.grey.shade300),
                    ),
                    filled: true,
                    fillColor: const Color(0xFFF1F5F9),
                  ),
                ),

                const SizedBox(height: 12),

                // Radius Selector Controls
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.radar, color: Colors.blue, size: 22),
                        const SizedBox(width: 8),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Search Radius',
                              style: TextStyle(fontSize: 12, color: Colors.grey, fontWeight: FontWeight.w600),
                            ),
                            Text(
                              '$currentRadiusKm KM',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        // Decrease Radius Button
                        OutlinedButton.icon(
                          onPressed: (isMinRadius || isLoading) ? null : decreaseRadius,
                          icon: const Icon(Icons.remove, size: 16),
                          label: const Text('Decrease'),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            visualDensity: VisualDensity.compact,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                        ),
                        const SizedBox(width: 8),
                        // Increase Radius Button
                        ElevatedButton.icon(
                          onPressed: (isMaxRadius || isLoading) ? null : increaseRadius,
                          icon: const Icon(Icons.add, size: 16),
                          label: const Text('Increase'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.blue,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            visualDensity: VisualDensity.compact,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),

          const Divider(height: 1),

          // 2. Main Content
          Expanded(
            child: !currentUserHasLocation
                ? _buildNoLocationState()
                : isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : errorMessage != null
                        ? _buildErrorState()
                        : nearbyUsers.isEmpty
                            ? _buildEmptyState()
                            : RefreshIndicator(
                                onRefresh: loadNearbyUsers,
                                child: ListView.builder(
                                  padding: const EdgeInsets.all(16),
                                  itemCount: nearbyUsers.length,
                                  itemBuilder: (context, index) {
                                    final user = nearbyUsers[index];
                                    return _buildUserCard(user);
                                  },
                                ),
                              ),
          ),
        ],
      ),
    );
  }

  Widget _buildUserCard(Map<String, dynamic> user) {
    final userId = int.tryParse(user['user_id']?.toString() ?? '') ?? 0;
    final name = user['user_name']?.toString() ?? 'User';
    final role = user['role']?.toString() ?? '';
    final area = user['area']?.toString() ?? '';
    final city = user['city']?.toString() ?? '';
    final distanceKm = user['distance_km'];
    final friendStatus = user['friend_status']?.toString() ?? 'None';
    final isProcessing = sendingRequestUserIds.contains(userId);

    final distanceStr = (distanceKm != null) ? '${distanceKm.toString()} km away' : '';
    final locationStr = [area, city].where((s) => s.isNotEmpty && s != 'Not available').join(', ');

    final isProvider = (role.toUpperCase() == 'PROVIDER');

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            Row(
              children: [
                // Avatar with role indicator
                ProfileAvatar(
                  imageUrl: user['user_image']?.toString(),
                  name: name,
                  radius: 26,
                  backgroundColor: isProvider ? Colors.teal.shade50 : Colors.blue.shade50,
                  foregroundColor: isProvider ? Colors.teal.shade700 : Colors.blue.shade700,
                  fallbackIcon: isProvider ? Icons.engineering_rounded : Icons.person_rounded,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              name,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF0F172A),
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: isProvider ? Colors.teal.shade50 : Colors.blue.shade50,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              (user['service_category'] != null && user['service_category'].toString().isNotEmpty)
                                  ? user['service_category'].toString().toUpperCase()
                                  : role.toUpperCase(),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: isProvider ? Colors.teal.shade800 : Colors.blue.shade800,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      if (locationStr.isNotEmpty)
                        Row(
                          children: [
                            Icon(Icons.location_on, size: 14, color: Colors.blueGrey.shade400),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                locationStr,
                                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      if (distanceStr.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Icon(Icons.navigation_outlined, size: 14, color: Colors.blue.shade700),
                            const SizedBox(width: 4),
                            Text(
                              distanceStr,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Colors.blue.shade800,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),

            const Divider(height: 18),

            // Friend Request Button / Status
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (friendStatus == 'RequestReceived') ...[
                  // Incoming request: Accept / Reject
                  OutlinedButton(
                    onPressed: isProcessing ? null : () => respondToRequest(user, 'reject'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red,
                      side: const BorderSide(color: Colors.red),
                    ),
                    child: const Text('Reject'),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: isProcessing ? null : () => respondToRequest(user, 'accept'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green,
                      foregroundColor: Colors.white,
                    ),
                    child: isProcessing
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                        : const Text('Accept Request'),
                  ),
                ] else if (friendStatus == 'RequestSent') ...[
                  // Outgoing request pending
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.amber.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.amber.shade300),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.access_time_rounded, size: 16, color: Colors.amber.shade800),
                        const SizedBox(width: 6),
                        Text(
                          'Request Sent',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: Colors.amber.shade900,
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else ...[
                  // Send Friend Request
                  ElevatedButton.icon(
                    onPressed: isProcessing ? null : () => sendFriendRequest(user),
                    icon: isProcessing
                        ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                        : const Icon(Icons.person_add_alt_1_rounded, size: 18),
                    label: const Text('Send Friend Request'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blue,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.person_search_rounded, size: 56, color: Colors.blueGrey.shade300),
            const SizedBox(height: 12),
            Text(
              'No users found within $currentRadiusKm KM',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Try increasing the search radius using the "Increase" button above to find more registered users.',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
              textAlign: TextAlign.center,
            ),
            if (currentRadiusIndex < radiusSteps.length - 1) ...[
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: increaseRadius,
                icon: const Icon(Icons.add_circle_outline),
                label: Text('Expand to ${radiusSteps[currentRadiusIndex + 1]} KM'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildNoLocationState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.location_off_rounded, size: 56, color: Colors.amber.shade700),
            const SizedBox(height: 12),
            const Text(
              'Location Required',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              'Please set your location on your dashboard first so we can find nearby neighbors and providers.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 48, color: Colors.red),
            const SizedBox(height: 10),
            Text(errorMessage ?? 'Error', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            ElevatedButton(onPressed: loadNearbyUsers, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}

