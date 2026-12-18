import 'share_service_dialog.dart';
import '../resident/resident_share_service_dialog.dart';
import 'package:flutter/material.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../../widgets/profile_avatar.dart';
import 'add_new_friend_screen.dart';
import 'out_of_station_screen.dart';

typedef AlternativeScreenApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

class AlternativeServiceScreen extends StatefulWidget {
  final String role; // 'PROVIDER' or 'RESIDENT'
  final int? serviceRequestId;
  final String? serviceDate;
  final String? serviceName;
  final AlternativeScreenApiGet? apiGet;

  const AlternativeServiceScreen({
    super.key,
    required this.role,
    this.serviceRequestId,
    this.serviceDate,
    this.serviceName,
    this.apiGet,
  });

  @override
  State<AlternativeServiceScreen> createState() =>
      _AlternativeServiceScreenState();
}

class _AlternativeServiceScreenState extends State<AlternativeServiceScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  List<Map<String, dynamic>> acceptedFriends = [];
  bool isLoadingFriends = true;
  String? friendsError;

  List<Map<String, dynamic>> sharedServices = [];
  bool isLoadingShared = true;
  String? sharedError;

  bool isAssigning = false;
  int _activePauseCount = 0;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    loadAcceptedFriends();
    loadSharedServices();
    _loadActivePauseCount();
  }

  Future<void> _loadActivePauseCount() async {
    final userId = currentUser?.userId;
    if (userId == null) return;
    try {
      final isProv = widget.role.trim().toUpperCase() == 'PROVIDER';
      final endpoint = isProv ? '/api/pause/provider/pauses' : '/api/pause/resident/pauses';
      final getter = widget.apiGet ?? ApiService.get;
      final res = await getter(
        endpoint,
        headers: {'x-user-id': userId.toString()},
      );
      if (!mounted) return;
      if (res['success'] == true && res['pauses'] is List) {
        setState(() {
          _activePauseCount = (res['pauses'] as List).length;
        });
      }
    } catch (_) {}
  }

  Future<void> _openOutOfStationScreen({bool openResumeSection = false}) async {
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => OutOfStationScreen(
          role: widget.role,
          openResumeSection: openResumeSection,
          onSelectShareFriendOrCoProvider: () {
            if (_tabController.index != 0) {
              _tabController.animateTo(0);
            }
          },
        ),
      ),
    );
    if (mounted) {
      await Future.wait([
        _loadActivePauseCount(),
        loadSharedServices(),
      ]);
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> loadAcceptedFriends() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      if (mounted) {
        setState(() {
          isLoadingFriends = false;
          friendsError = 'User not logged in';
        });
      }
      return;
    }

    setState(() {
      isLoadingFriends = true;
      friendsError = null;
    });

    try {
      final getter = widget.apiGet ?? ApiService.get;
      final res = await getter(
        '/api/friends/accepted',
        queryParameters: {
          'user_id': userId.toString(),
          'role': widget.role,
          if (widget.serviceName != null && widget.serviceName!.isNotEmpty)
            'service_name': widget.serviceName!,
        },
        headers: {'x-user-id': userId.toString()},
      );

      if (res['success'] == true && res['friends'] is List) {
        if (!mounted) return;
        setState(() {
          acceptedFriends = List<Map<String, dynamic>>.from(res['friends']);
          isLoadingFriends = false;
        });
      } else {
        if (!mounted) return;
        setState(() {
          isLoadingFriends = false;
          friendsError = res['message'] ?? 'Failed to load friends';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        isLoadingFriends = false;
        friendsError = e.toString().replaceAll('Exception: ', '');
      });
    }
  }

  Future<void> _assignAlternative(Map<String, dynamic> friend) async {
    final userId = currentUser?.userId;
    if (userId == null) return;

    final isResident = widget.role.toUpperCase().trim() == 'RESIDENT';
    final shared = await showDialog<bool>(
      context: context,
      builder: (ctx) => isResident
          ? ResidentShareServiceDialog(
              friends: acceptedFriends,
              initialFriend: friend,
            )
          : ShareServiceDialog(
              friend: friend,
              role: widget.role,
              initialServiceRequestId: widget.serviceRequestId,
              initialServiceDate: widget.serviceDate,
            ),
    );

    if (!mounted) return;
    if (shared == true) {
      if (isResident) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Service shared! Waiting for your friend\'s response.'),
            backgroundColor: Color(0xFF00796B),
          ),
        );
      }
      await loadSharedServices();
      if (!mounted) return;
      if (widget.serviceRequestId != null) {
        Navigator.pop(context, true);
      }
    }
  }

  Future<void> loadSharedServices() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      if (mounted) {
        setState(() {
          isLoadingShared = false;
          sharedError = 'User not logged in';
        });
      }
      return;
    }

    if (mounted) {
      setState(() {
        isLoadingShared = true;
        sharedError = null;
      });
    }

    try {
      final getter = widget.apiGet ?? ApiService.get;
      final res = await getter(
        '/api/friends/shared-services',
        headers: {'x-user-id': userId.toString()},
        queryParameters: {
          'user_id': userId.toString(),
          'role': widget.role.trim().toUpperCase(),
        },
      );
      if (!mounted) return;
      if (res is Map && res['success'] == true) {
        final rawList = (res['shared_services'] as List?) ?? [];
        setState(() {
          sharedServices = rawList
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          isLoadingShared = false;
        });
      } else {
        setState(() {
          isLoadingShared = false;
          sharedError = (res is Map ? res['message']?.toString() : null) ??
              'Failed to load shared services';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        isLoadingShared = false;
        sharedError = e.toString().replaceAll('Exception: ', '');
      });
    }
  }

  Future<void> _openShareNewService() async {
    if (acceptedFriends.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please add and accept a friend first to share a service.'),
        ),
      );
      _tabController.animateTo(1);
      return;
    }
    await _assignAlternative(acceptedFriends.first);
  }

  String _formatSharedDate(String? rawDate) {
    if (rawDate == null || rawDate.trim().isEmpty) return '';
    final clean = rawDate.trim().substring(0, rawDate.trim().length >= 10 ? 10 : rawDate.trim().length);
    try {
      final dt = DateTime.parse(clean);
      const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
      const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      return '${days[dt.weekday - 1]}, ${dt.day} ${months[dt.month - 1]} ${dt.year}';
    } catch (_) {
      return clean;
    }
  }

  Widget _buildPreviouslySharedSection() {
    final isResident = widget.role.toUpperCase().trim() == 'RESIDENT';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.history, size: 18, color: Colors.blue.shade800),
            const SizedBox(width: 6),
            const Expanded(
              child: Text(
                'Previously Shared Services',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0F172A),
                ),
              ),
            ),
            if (sharedServices.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.blue.shade50,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '${sharedServices.length}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Colors.blue.shade800,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (isLoadingShared)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (sharedError != null)
          Card(
            color: Colors.red.shade50,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Icon(Icons.error_outline, color: Colors.red.shade700, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      sharedError!,
                      style: TextStyle(fontSize: 12.5, color: Colors.red.shade900),
                    ),
                  ),
                  TextButton(
                    onPressed: loadSharedServices,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          )
        else if (sharedServices.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Text(
              'No previously shared services yet.',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
            ),
          )
        else
          ...sharedServices.map((rec) {
            final serviceName = (rec['service_name'] ?? 'Service').toString();
            final subserviceName = (rec['subservice_name'] ?? '').toString().trim();
            final dateDisplay = _formatSharedDate(rec['service_date']?.toString());
            final origProvName = (rec['original_provider_name'] ?? 'Provider').toString();
            final resName = (rec['resident_name'] ?? 'Resident').toString();
            final altName = (rec['alternative_provider_name'] ?? 'Alternative Provider').toString();
            final status = (rec['status'] ?? 'Shared / Assigned').toString();

            Color stColor = Colors.blue.shade700;
            if (status == 'Delivered') {
              stColor = Colors.green.shade700;
            } else if (status == 'Delivery Pending') {
              stColor = Colors.orange.shade800;
            } else if (status == 'Cancelled' || status == 'Rejected') {
              stColor = Colors.red.shade700;
            }

            return Card(
              elevation: 1,
              margin: const EdgeInsets.only(bottom: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: Colors.grey.shade200),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            subserviceName.isNotEmpty && subserviceName != serviceName
                                ? '$serviceName – $subserviceName'
                                : serviceName,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: stColor.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: stColor.withValues(alpha: 0.35)),
                          ),
                          child: Text(
                            status,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                              color: stColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    if (dateDisplay.isNotEmpty)
                      Text(
                        'Date: $dateDisplay',
                        style: TextStyle(fontSize: 12.5, color: Colors.grey.shade800),
                      ),
                    if (isResident)
                      Text(
                        'Original Provider: $origProvName',
                        style: TextStyle(fontSize: 12.5, color: Colors.grey.shade800),
                      )
                    else
                      Text(
                        'Resident: $resName',
                        style: TextStyle(fontSize: 12.5, color: Colors.grey.shade800),
                      ),
                    Text(
                      'Shared With: $altName',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.blue.shade900,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
        const SizedBox(height: 10),
        ElevatedButton.icon(
          key: const Key('share_new_service_btn'),
          onPressed: isAssigning ? null : _openShareNewService,
          icon: const Icon(Icons.share, size: 18),
          label: const Text(
            'Share New Service',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.blue,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  Future<void> _legacyDirectAssign(Map<String, dynamic> friend) async {
    final userId = currentUser?.userId;
    if (userId == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(widget.role == 'PROVIDER' ? 'Assign Co-Service Provider' : 'Assign Alternative Service'),
        content: Text(
          'Are you sure you want to assign ${friend['user_name']} (${friend['role']}) as the alternative for ${widget.serviceName ?? 'this service'}${widget.serviceDate != null ? ' on ${widget.serviceDate}' : ''}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.blue),
            child: const Text('Confirm', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() => isAssigning = true);

    try {
      final res = await ApiService.post(
        '/api/friends/assign-alternative',
        headers: {'x-user-id': userId.toString()},
        body: {
          'request_id': widget.serviceRequestId,
          'service_date': widget.serviceDate ??
              '${AppClockService.instance.now.year}-${AppClockService.instance.now.month.toString().padLeft(2, '0')}-${AppClockService.instance.now.day.toString().padLeft(2, '0')}',
          'alternative_user_id': friend['user_id'],
          'notes': 'Assigned via DailyVisitor Alternative Service workflow',
        },
      );

      if (!mounted) return;
      setState(() => isAssigning = false);

      if (res['success'] == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message'] ?? 'Alternative service assigned!'),
            backgroundColor: Colors.green,
          ),
        );
        Navigator.pop(context, true);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message'] ?? 'Assignment failed'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => isAssigning = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeColor = Colors.blue;

    return Scaffold(
      backgroundColor: Colors.grey.shade50,
      appBar: AppBar(
        title: Text(
          widget.role == 'PROVIDER' ? 'Co-Service Provider' : 'Alternative Service',
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        backgroundColor: themeColor,
        foregroundColor: Colors.white,
        centerTitle: true,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: TextButton.icon(
              key: const Key('appbar_out_of_station_btn'),
              onPressed: () => _openOutOfStationScreen(
                openResumeSection: _activePauseCount > 0,
              ),
              icon: const Icon(Icons.flight_takeoff, color: Colors.white, size: 18),
              label: Text(
                _activePauseCount > 0
                    ? 'Out of Station ($_activePauseCount)'
                    : 'Out of Station',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 12.5,
                ),
              ),
            ),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: Colors.white,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          labelStyle: const TextStyle(fontWeight: FontWeight.bold),
          tabs: const [
            Tab(icon: Icon(Icons.people), text: 'My Friends'),
            Tab(icon: Icon(Icons.person_add), text: 'Add New Friend'),
          ],
        ),
      ),
      body: Column(
        children: [
          _buildOutOfStationQuickBar(),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildFriendsTab(),
                AddNewFriendScreen(
                  role: widget.role,
                  serviceName: widget.serviceName,
                  onRequestSentOrAccepted: () {
                    loadAcceptedFriends();
                  },
                ),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () {
          _tabController.animateTo(1);
        },
        backgroundColor: themeColor,
        icon: const Icon(Icons.person_add, color: Colors.white),
        label: const Text(
          'Find Nearby Users',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  Widget _buildOutOfStationQuickBar() {
    final isProv = widget.role.trim().toUpperCase() == 'PROVIDER';
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.orange.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.orange.shade200),
      ),
      child: Row(
        children: [
          Icon(Icons.pause_circle_outline, color: Colors.orange.shade800, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isProv
                      ? 'Out of Station? Pause or Resume Deliveries'
                      : 'Out of Station? Pause or Share Your Service',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: Colors.orange.shade900,
                  ),
                ),
                Text(
                  _activePauseCount > 0
                      ? '$_activePauseCount temporary pause(s) active — tap to manage or resume early.'
                      : 'Tap Out of Station to temporarily pause scheduled dates.',
                  style: TextStyle(fontSize: 11.5, color: Colors.orange.shade800),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ElevatedButton(
            key: const Key('banner_out_of_station_btn'),
            onPressed: () => _openOutOfStationScreen(
              openResumeSection: _activePauseCount > 0,
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange.shade700,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: Text(
              _activePauseCount > 0 ? 'Manage' : 'Out of Station',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFriendsTab() {
    if (isLoadingFriends) {
      return const Center(child: CircularProgressIndicator());
    }

    if (friendsError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 48, color: Colors.red.shade400),
              const SizedBox(height: 12),
              Text(
                friendsError!,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 15, color: Colors.black87),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: loadAcceptedFriends,
                icon: const Icon(Icons.refresh),
                label: const Text('Try Again'),
              ),
            ],
          ),
        ),
      );
    }

    if (acceptedFriends.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.people_outline, size: 64, color: Colors.blue.shade300),
              const SizedBox(height: 16),
              const Text(
                'No Friends Added Yet',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                'Add nearby residents or providers as friends so they can receive or fulfill your services when you are away or unavailable.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: Colors.grey.shade600),
              ),
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: () => _tabController.animateTo(1),
                icon: const Icon(Icons.person_add, color: Colors.white),
                label: const Text(
                  'Add New Friend',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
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

    return RefreshIndicator(
      onRefresh: () async {
        await Future.wait([
          loadAcceptedFriends(),
          loadSharedServices(),
        ]);
      },
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 80),
        itemCount: acceptedFriends.length + 2,
        itemBuilder: (context, index) {
          if (index == 0) {
            return _buildPreviouslySharedSection();
          }
          if (index == 1) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                'Accepted Friends (${acceptedFriends.length})',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0F172A),
                ),
              ),
            );
          }
          final friend = acceptedFriends[index - 2];
          final name = friend['user_name'] ?? 'Friend';
          final role = (friend['role'] ?? 'USER').toString().toUpperCase();
          final distance = friend['distance_km'];
          final area = friend['area'] ?? '';
          final city = friend['city'] ?? '';
          final locationStr = [area, city].where((s) => s.isNotEmpty).join(', ');

          return Card(
            elevation: 1,
            margin: const EdgeInsets.only(bottom: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: Colors.grey.shade200),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  ProfileAvatar(
                    imageUrl: friend['user_image']?.toString(),
                    name: name.toString(),
                    radius: 26,
                    backgroundColor: role == 'PROVIDER'
                        ? Colors.orange.shade100
                        : Colors.blue.shade100,
                    foregroundColor: role == 'PROVIDER'
                        ? Colors.orange.shade800
                        : Colors.blue.shade800,
                    fallbackIcon: role == 'PROVIDER' ? Icons.handyman : Icons.person,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                name,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: role == 'PROVIDER'
                                    ? Colors.orange.shade50
                                    : Colors.blue.shade50,
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: role == 'PROVIDER'
                                      ? Colors.orange.shade200
                                      : Colors.blue.shade200,
                                ),
                              ),
                              child: Text(
                                (friend['service_category'] != null && friend['service_category'].toString().isNotEmpty)
                                    ? friend['service_category'].toString().toUpperCase()
                                    : role,
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  color: role == 'PROVIDER'
                                      ? Colors.orange.shade800
                                      : Colors.blue.shade800,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (locationStr.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            locationStr,
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.grey.shade700,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                        if (distance != null) ...[
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Icon(Icons.near_me,
                                  size: 13, color: Colors.blue.shade700),
                              const SizedBox(width: 4),
                              Text(
                                '$distance km away',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.blue.shade800,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  ElevatedButton(
                    onPressed: isAssigning ? null : () => _assignAlternative(friend),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blue,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    child: Text(
                      widget.serviceRequestId != null ? 'Assign' : 'Select',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

