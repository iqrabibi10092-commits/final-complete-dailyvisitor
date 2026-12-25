import 'dart:convert';

import 'package:flutter/material.dart';

import '../../services/ad_feature_config.dart';
import '../../services/api_service.dart';
import '../../services/global.dart';
import '../../services/notification_sort_helper.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/termination_notification_card.dart';
import '../../widgets/user_reputation_sheet.dart';
import 'advertisement_payment_screen.dart';
import 'provider_visits.dart';

typedef ProviderNotificationsApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

typedef ProviderNotificationsApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

class ProviderNotifications extends StatefulWidget {
  final ProviderNotificationsApiGet? apiGet;
  final ProviderNotificationsApiPost? apiPost;

  const ProviderNotifications({super.key, this.apiGet, this.apiPost});

  @override
  State<ProviderNotifications> createState() => _ProviderNotificationsState();
}

class _ProviderNotificationsState extends State<ProviderNotifications> {
  final List<Map<String, dynamic>> notifications = [];
  bool isLoading = true;
  String? errorMessage;
  int? processingRequestId;
  String? processingExtraDateKey;
  final Map<int, String> _adRequestStatusById = <int, String>{};

  @override
  void initState() {
    super.initState();
    loadNotifications();
  }

  Future<void> loadNotifications() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      if (mounted) {
        setState(() {
          isLoading = false;
          errorMessage = 'Please log in to view notifications.';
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
          (endpoint, {headers, queryParameters}) =>
              ApiService.get(endpoint, headers: headers, queryParameters: queryParameters);
      final result = await getter('/api/notifications/$userId');
      final items = result['notifications'];
      if (items is! List) {
        throw Exception('Notifications were not returned by the server.');
      }
      if (!mounted) return;
      final sorted = NotificationSortHelper.sortNewestFirst(
        items.whereType<Map>().map(
          (item) => Map<String, dynamic>.from(item),
        ),
      );
      if (isAdsFeatureEnabled) {
        try {
          final adsRes = await getter(
            '/api/ads/requests',
            queryParameters: {'user_id': '$userId'},
            headers: {'x-user-id': '$userId'},
          );
          if (adsRes is Map && adsRes['requests'] is List) {
            _adRequestStatusById.clear();
            for (final raw in (adsRes['requests'] as List)) {
              if (raw is! Map) continue;
              final id = int.tryParse((raw['ad_request_id'] ?? '').toString());
              final st = (raw['status'] ?? '').toString().trim();
              if (id != null && st.isNotEmpty) {
                _adRequestStatusById[id] = st;
              }
            }
          }
        } catch (_) {
          // Non-blocking: notifications still render if ad lookup fails.
        }
      }
      if (!mounted) return;
      setState(() {
        notifications
          ..clear()
          ..addAll(sorted);
        isLoading = false;
        errorMessage = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        isLoading = false;
        errorMessage = error.toString().replaceFirst('Exception: ', '');
      });
      _showMessage('Could not load notifications: $error');
    }
  }

  Future<void> acceptRequest(Map<String, dynamic> notification) async {
    final requestId = int.tryParse(
      (notification['friend_request_id'] ?? notification['request_id'] ?? '')
          .toString(),
    );
    final userId = currentUser?.userId;
    if (requestId == null || userId == null) {
      _showMessage('This service request is invalid.');
      return;
    }
    setState(() => processingRequestId = requestId);
    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) =>
              ApiService.post(endpoint, body: body, headers: headers);
      final result = await poster(
        '/api/resident/requests/$requestId/accept',
        body: {'provider_user_id': userId},
      );
      await markRead(notification);
      if (!mounted) return;
      _showMessage(
        result['message']?.toString() ?? 'Service request accepted.',
      );
      await loadNotifications();
    } catch (error) {
      if (!mounted) return;
      _showMessage('Could not accept request: $error');
    } finally {
      if (mounted) setState(() => processingRequestId = null);
    }
  }

  Future<void> respondToSharedService(
    Map<String, dynamic> notification,
    String action, // 'accept' or 'reject'
  ) async {
    final userId = currentUser?.userId;
    final requestId = int.tryParse(
      (notification['friend_request_id'] ?? notification['request_id'] ?? '')
          .toString(),
    );
    final serviceDate = notification['service_date']?.toString() ?? notification['proposal_date']?.toString();
    final arrangementId = int.tryParse(notification['related_notification_id']?.toString() ?? '');

    if (userId == null) return;
    setState(() => processingRequestId = requestId ?? arrangementId);

    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) =>
              ApiService.post(endpoint, body: body, headers: headers);
      final result = await poster(
        '/api/friends/respond-service',
        body: {
          'arrangement_id': arrangementId,
          'service_request_id': requestId,
          'service_date': serviceDate,
          'action': action,
        },
        headers: {'x-user-id': userId.toString()},
      );
      if (!mounted) return;
      _showMessage(
        result['message']?.toString() ??
            (action == 'accept'
                ? 'Alternative service accepted.'
                : 'Alternative service declined.'),
      );
      await loadNotifications();
    } catch (error) {
      if (mounted) {
        _showMessage('Could not respond: $error');
      }
    } finally {
      if (mounted) setState(() => processingRequestId = null);
    }
  }

  Future<void> _submitDemoPaymentForAd(
    Map<String, dynamic> notification,
  ) async {
    final userId = currentUser?.userId;
    final adRequestId = int.tryParse(
      (notification['related_notification_id'] ??
              notification['ad_request_id'] ??
              '')
          .toString(),
    );
    if (userId == null || adRequestId == null || adRequestId <= 0) {
      _showMessage('Unable to identify advertisement request.');
      return;
    }

    final paid = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AdvertisementPaymentScreen(
          adRequestId: adRequestId,
          apiGet: widget.apiGet,
          apiPost: widget.apiPost,
        ),
      ),
    );
    if (paid != true || !mounted) return;
    await markRead(notification);
    if (!mounted) return;
    await loadNotifications();
  }

  Future<void> respondToFriendRequest(
    Map<String, dynamic> notification,
    String action, // 'accept' or 'reject'
  ) async {
    final userId = currentUser?.userId;
    final requestId = int.tryParse(
      (notification['friend_request_id'] ?? notification['request_id'] ?? '')
          .toString(),
    );
    if (userId == null || requestId == null) {
      _showMessage('Unable to identify friend request.');
      return;
    }

    setState(() => processingRequestId = requestId);
    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) =>
              ApiService.post(endpoint, body: body, headers: headers);
      final result = await poster(
        '/api/friends/respond',
        body: {
          'friend_request_id': requestId,
          'action': action,
        },
        headers: {'x-user-id': userId.toString()},
      );
      if (!mounted) return;
      _showMessage(
        result['message']?.toString() ??
            (action == 'accept' ? 'Friend request accepted!' : 'Friend request rejected.'),
      );
      await loadNotifications();
    } catch (error) {
      if (mounted) {
        _showMessage('Could not respond to friend request: $error');
      }
    } finally {
      if (mounted) setState(() => processingRequestId = null);
    }
  }

  Future<void> respondToTerminationRequest(
    Map<String, dynamic> notification,
    String action,
  ) async {
    final userId = currentUser?.userId;
    final terminationId = int.tryParse(
      (notification['termination_id'] ??
              notification['related_notification_id'] ??
              '')
          .toString(),
    );
    if (userId == null || terminationId == null) {
      _showMessage('Unable to identify termination request.');
      return;
    }

    setState(() => processingRequestId = terminationId);
    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) =>
              ApiService.post(endpoint, body: body, headers: headers);
      final result = await poster(
        '/api/subscriptions/termination-requests/$terminationId/respond',
        body: {'user_id': userId, 'action': action},
        headers: {'x-user-id': '$userId'},
      );
      if (!mounted) return;
      _showMessage(
        result['message']?.toString() ??
            (action == 'approve'
                ? 'Termination approved; subscription ended.'
                : 'Termination rejected; subscription resumed.'),
      );
      await loadNotifications();
    } catch (error) {
      if (mounted) {
        _showMessage('Could not respond to termination request: $error');
      }
    } finally {
      if (mounted) setState(() => processingRequestId = null);
    }
  }

  Future<void> respondToExtraDate(
    Map<String, dynamic> notification,
    String dateStr,
    String action, // 'accept' or 'reject'
  ) async {
    final provider = currentUser;
    final requestId = int.tryParse(
      (notification['friend_request_id'] ?? notification['request_id'] ?? '')
          .toString(),
    );
    if (provider == null || requestId == null || dateStr.isEmpty) return;

    final opKey = '${requestId}_$dateStr';
    setState(() => processingExtraDateKey = opKey);
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final result = await poster(
        '/api/resident/requests/$requestId/$action',
        body: {
          'provider_user_id': provider.userId,
          'date': dateStr,
        },
      );
      if (!mounted) return;
      _showMessage(
        result['message']?.toString() ??
            (action == 'accept'
                ? 'Extra date accepted.'
                : 'Extra date rejected.'),
      );
      await loadNotifications();
    } catch (error) {
      if (!mounted) return;
      _showMessage('Could not update extra date: $error');
    } finally {
      if (mounted) {
        setState(() => processingExtraDateKey = null);
      }
    }
  }

  Future<void> rejectRequest(Map<String, dynamic> notification) async {
    final requestId = int.tryParse(
      (notification['friend_request_id'] ?? notification['request_id'] ?? '')
          .toString(),
    );
    final userId = currentUser?.userId;
    if (requestId == null || userId == null) {
      _showMessage('This service request is invalid.');
      return;
    }
    setState(() => processingRequestId = requestId);
    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) =>
              ApiService.post(endpoint, body: body, headers: headers);
      final result = await poster(
        '/api/resident/requests/$requestId/reject',
        body: {'provider_user_id': userId},
      );
      await markRead(notification);
      if (!mounted) return;
      _showMessage(
        result['message']?.toString() ?? 'Service request declined.',
      );
      await loadNotifications();
    } catch (error) {
      if (!mounted) return;
      _showMessage('Could not decline request: $error');
    } finally {
      if (mounted) setState(() => processingRequestId = null);
    }
  }

  Future<void> markRead(Map<String, dynamic> notification) async {
    if (notification['is_read'] == true || notification['is_read'] == 1) return;
    final notificationId = int.tryParse(
      notification['notification_id']?.toString() ?? '',
    );
    final userId = currentUser?.userId;
    if (notificationId == null || userId == null) return;
    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) =>
              ApiService.post(endpoint, body: body, headers: headers);
      await poster(
        '/api/notifications/$notificationId/read',
        body: {'user_id': userId},
      );
      if (mounted) setState(() => notification['is_read'] = true);
    } catch (error) {
      if (mounted) _showMessage('Could not mark notification as read: $error');
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  List<Map<String, dynamic>> _decodeExtraDateEntries(
    dynamic value,
    String fallbackStatus,
  ) {
    dynamic decoded = value;
    if (value is String) {
      try {
        decoded = jsonDecode(value);
      } on FormatException {
        return [];
      }
    }
    if (decoded is! List) return [];
    final out = <Map<String, dynamic>>[];
    for (final item in decoded) {
      if (item is Map) {
        final d = (item['date'] ?? item['service_date'] ?? '').toString().trim();
        if (d.isEmpty) continue;
        final rawSt = (item['status'] ?? fallbackStatus).toString().trim();
        final normSt = rawSt.toLowerCase() == 'accepted'
            ? 'Accepted'
            : (rawSt.toLowerCase() == 'rejected' || rawSt.toLowerCase() == 'declined'
                ? 'Rejected'
                : 'Pending');
        out.add({
          'date': d.length >= 10 ? d.substring(0, 10) : d,
          'day_name': (item['day_name'] ?? '').toString().trim(),
          'quantity': item['quantity'],
          'status': normSt,
        });
      } else {
        final d = item.toString().trim();
        if (d.isEmpty) continue;
        out.add({
          'date': d.length >= 10 ? d.substring(0, 10) : d,
          'day_name': '',
          'quantity': null,
          'status': fallbackStatus,
        });
      }
    }
    return out;
  }

  String _formatReadableExtraDate(String ymd, String? dayName) {
    final parts = ymd.split('-');
    if (parts.length < 3) return ymd;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null || m < 1 || m > 12) return ymd;
    const months = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December',
    ];
    const days = [
      'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday',
    ];
    String resolvedDay = (dayName ?? '').trim();
    if (resolvedDay.isEmpty) {
      try {
        resolvedDay = days[DateTime.utc(y, m, d).weekday - 1];
      } catch (_) {}
    }
    final dateLabel = '$d ${months[m - 1]} $y';
    return resolvedDay.isNotEmpty ? '$resolvedDay – $dateLabel' : dateLabel;
  }

  List<String> _decodeDateList(dynamic value) {
    dynamic decoded = value;
    if (value is String) {
      try {
        decoded = jsonDecode(value);
      } on FormatException {
        return [];
      }
    }
    if (decoded is! List) return [];
    return decoded.map((item) {
      if (item is Map) {
        final date = item['date']?.toString() ?? '';
        final quantity = item['quantity'];
        return quantity == null ? date : '$date (quantity $quantity)';
      }
      return item.toString();
    }).toList();
  }

  Map<String, String?> _parseAlternativeRequestDetails(Map<String, dynamic> notification) {
    String? serviceName = notification['service_name']?.toString();
    String? senderName = notification['sender_name']?.toString() ??
        notification['proposed_provider_name']?.toString() ??
        notification['sender_user_name']?.toString();
    final requestDate = notification['service_date']?.toString() ??
        notification['proposal_date']?.toString();
    final formattedDates =
        notification['sharing_formatted_dates']?.toString().trim();
    final timeStr = (notification['sharing_time'] ?? notification['time_window'])
        ?.toString()
        .trim();
    final originalProviderName =
        notification['sharing_original_provider_name']?.toString().trim();
    final alternativeProviderName =
        notification['sharing_alternative_provider_name']?.toString().trim();
    final originalResidentName =
        notification['sharing_original_resident_name']?.toString().trim();
    final receivingResidentName =
        notification['sharing_receiving_resident_name']?.toString().trim();
    final residentName = notification['sharing_resident_name']?.toString().trim();
    String? quantity = notification['quantity']?.toString();
    String? deliveryDays = notification['delivery_days']?.toString();
    String? deliveryAddress =
        (notification['sharing_delivery_address'] ?? notification['delivery_address'])
            ?.toString();
    String? notes = notification['notes']?.toString() ??
        notification['extra_details']?.toString();

    final msg = notification['message']?.toString() ?? '';

    if (senderName == null || senderName.isEmpty) {
      final senderMatch = RegExp(r'^([^]+?)\s+(?:has\s+)?shared', caseSensitive: false).firstMatch(msg);
      if (senderMatch != null) {
        senderName = senderMatch.group(1)?.trim();
      }
    }

    if (serviceName == null || serviceName.isEmpty) {
      final svMatch = RegExp(r'for\s+([^(\[]+?)(?:\s*\(|\s+with|\s+on|\s*\[|$)', caseSensitive: false).firstMatch(msg);
      if (svMatch != null) {
        serviceName = svMatch.group(1)?.trim();
      }
    }

    if (quantity == null || quantity.isEmpty) {
      final qMatch = RegExp(r'Qty:\s*([^|\]]+)', caseSensitive: false).firstMatch(msg);
      if (qMatch != null) {
        quantity = qMatch.group(1)?.trim();
      } else {
        final parenMatch = RegExp(r'\(([^)]+)\)\s+with', caseSensitive: false).firstMatch(msg);
        if (parenMatch != null) {
          quantity = parenMatch.group(1)?.trim();
        }
      }
    }

    if (requestDate == null || requestDate.isEmpty) {
      final dMatch = RegExp(r'on\s+(\d{4}-\d{2}-\d{2})', caseSensitive: false).firstMatch(msg);
      if (dMatch != null) {
        final extracted = dMatch.group(1)?.trim();
        return {
          'sender_name': senderName,
          'original_provider_name': originalProviderName ?? senderName,
          'alternative_provider_name': alternativeProviderName,
          'resident_name': residentName,
          'service_name': serviceName,
          'request_date': extracted,
          'formatted_dates': (formattedDates != null && formattedDates.isNotEmpty)
              ? formattedDates
              : _formatCalendarDateFallback(extracted),
          'time': timeStr,
          'quantity': quantity,
          'delivery_days': deliveryDays,
          'delivery_address': deliveryAddress,
          'notes': notes,
        };
      }
    }

    if (deliveryDays == null || deliveryDays.isEmpty) {
      final daysMatch = RegExp(r'Days:\s*([^|\]]+)', caseSensitive: false).firstMatch(msg);
      if (daysMatch != null) {
        deliveryDays = daysMatch.group(1)?.trim();
      }
    }

    if (deliveryAddress == null || deliveryAddress.isEmpty) {
      final addrMatch = RegExp(r'Addr:\s*([^|\]]+)', caseSensitive: false).firstMatch(msg);
      if (addrMatch != null) {
        deliveryAddress = addrMatch.group(1)?.trim();
      }
    }

    if (notes == null || notes.isEmpty) {
      final notesMatch = RegExp(r'Notes:\s*([^|\]]+)', caseSensitive: false).firstMatch(msg);
      if (notesMatch != null) {
        notes = notesMatch.group(1)?.trim();
      }
    }

    return {
      'sender_name': senderName,
      'original_provider_name': originalProviderName ?? senderName,
      'alternative_provider_name': alternativeProviderName,
      'original_resident_name': originalResidentName,
      'receiving_resident_name': receivingResidentName,
      'resident_name': residentName,
      'service_name': serviceName,
      'request_date': requestDate,
      'formatted_dates': (formattedDates != null && formattedDates.isNotEmpty)
          ? formattedDates
          : _formatCalendarDateFallback(requestDate),
      'time': timeStr,
      'quantity': quantity,
      'delivery_days': deliveryDays,
      'delivery_address': deliveryAddress,
      'notes': notes,
    };
  }

  String? _formatCalendarDateFallback(String? rawDate) {
    if (rawDate == null || rawDate.trim().isEmpty) return null;
    final clean = rawDate.trim();
    final iso = clean.length >= 10 ? clean.substring(0, 10) : clean;
    final dt = DateTime.tryParse(iso);
    if (dt == null) return clean;
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${dt.day} ${months[dt.month - 1]} ${dt.year}';
  }

  Widget _buildDetailRow({
    required IconData icon,
    required String label,
    required String value,
    Color? iconColor,
    bool highlightValue = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: iconColor ?? Colors.blue.shade700),
          const SizedBox(width: 8),
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.grey.shade700,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: highlightValue ? Colors.blue.shade800 : Colors.black87,
              ),
            ),
          ),
        ],
      ),
    );
  }

  IconData _getNotificationIcon(String type) {
    switch (type) {
      case 'request':
        return Icons.assignment_turned_in_outlined;
      case 'accepted':
      case 'alternative_accepted':
        return Icons.check_circle;
      case 'rejected':
      case 'extra_cancelled':
      case 'alternative_rejected':
      case 'alternative_cancelled':
      case 'alternative_expired':
        return Icons.cancel;
      case 'alternative_proposed':
        return Icons.swap_horiz_rounded;
      case 'alternative_assigned':
        return Icons.verified_user_outlined;
      case 'friend_request':
        return Icons.person_add_alt_1;
      case 'friend_accepted':
        return Icons.people_alt;
      case 'provider_arrived':
        return Icons.near_me;
      case 'provider_near':
        return Icons.location_on;
      case 'provider_left':
        return Icons.location_off;
      case 'delivery_started':
        return Icons.delivery_dining;
      case 'service_completed':
        return Icons.done_all;
      case 'attendance_confirmed':
        return Icons.verified_rounded;
      case 'attendance_disputed':
        return Icons.report_problem_rounded;
      case 'attendance_auto_confirmed':
        return Icons.autorenew_rounded;
      case 'service_unable':
        return Icons.warning_amber_rounded;
      case 'resident_instruction':
        return Icons.message_outlined;
      case 'termination_requested':
      case 'service_paused':
        return Icons.pause_circle_outline;
      case 'termination_approved':
        return Icons.stop_circle_outlined;
      case 'termination_rejected':
      case 'service_resumed':
        return Icons.play_circle_outline;
      default:
        return Icons.notifications_active;
    }
  }

  Color _getNotificationColor(String type) {
    switch (type) {
      case 'request':
        return Colors.blue.shade700;
      case 'accepted':
      case 'service_completed':
      case 'attendance_confirmed':
      case 'friend_accepted':
      case 'alternative_accepted':
      case 'termination_rejected':
      case 'service_resumed':
        return Colors.green.shade600;
      case 'attendance_auto_confirmed':
        return Colors.teal.shade600;
      case 'rejected':
      case 'attendance_disputed':
      case 'extra_cancelled':
      case 'alternative_rejected':
      case 'alternative_cancelled':
      case 'alternative_expired':
      case 'termination_approved':
        return Colors.red.shade600;
      case 'service_unable':
      case 'termination_requested':
      case 'service_paused':
        return Colors.orange.shade700;
      case 'alternative_proposed':
        return Colors.blue.shade800;
      case 'alternative_assigned':
        return Colors.indigo.shade600;
      case 'friend_request':
        return Colors.blue.shade700;
      case 'provider_arrived':
        return Colors.indigo.shade700;
      case 'provider_near':
        return Colors.deepOrange.shade600;
      case 'provider_left':
        return Colors.blueGrey.shade600;
      case 'delivery_started':
        return Colors.blue.shade700;
      case 'resident_instruction':
        return Colors.teal.shade700;
      default:
        return Colors.blue.shade600;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
        title: const Text('Notifications', style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: isLoading
          ? const Center(child: CircularProgressIndicator())
          : errorMessage != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.error_outline, size: 56, color: Colors.red.shade400),
                    const SizedBox(height: 12),
                    Text(
                      'Failed to load notifications',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey.shade800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      errorMessage!,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton.icon(
                      onPressed: loadNotifications,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('Try Again'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.blue,
                        foregroundColor: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : notifications.isEmpty
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.notifications_none, size: 64, color: Colors.grey.shade400),
                  const SizedBox(height: 12),
                  Text(
                    'No notifications yet',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Colors.grey.shade700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Customer requests and delivery updates will appear here.',
                    style: TextStyle(fontSize: 13, color: Colors.grey.shade500),
                  ),
                ],
              ),
            )
          : RefreshIndicator(
              onRefresh: loadNotifications,
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                itemCount: notifications.length,
                itemBuilder: (context, index) {
                  final notification = notifications[index];
                  final isRead =
                      notification['is_read'] == true ||
                      notification['is_read'] == 1;
                  final type = (notification['type'] ?? '').toString().trim().toLowerCase();
                  final rawType = (notification['notification_type'] ?? '').toString().trim();
                  final title = (notification['title'] ?? '').toString().trim();
                  final message = (notification['message'] ?? '').toString().trim();
                  final serviceName = (notification['service_name'] ?? '').toString().trim();
                  final senderName = (notification['sender_name'] ??
                          notification['sender_user_name'] ??
                          '')
                      .toString()
                      .trim();
                  final senderAvatarUrl = (notification['sender_image'] ??
                          notification['resident_image'] ??
                          notification['provider_image'])
                      ?.toString();
                  final serviceDate = (notification['service_date'] ??
                          notification['proposal_date'] ??
                          '')
                      .toString()
                      .trim();
                  final createdAt = (notification['created_at'] ?? '').toString().trim();

                  final isFriendRequest =
                      type == 'friend_request' || rawType == 'FriendRequest';
                  final isSharedService =
                      type == 'alternative_proposed' ||
                      rawType == 'AlternativeProposed';
                  final isSharingResponse =
                      notification['sharing_kind'] == 'provider_sharing' &&
                      (notification['sharing_action'] == 'accepted' ||
                          notification['sharing_action'] == 'rejected') ||
                      type == 'alternative_accepted' ||
                      type == 'alternative_rejected' ||
                      rawType == 'AlternativeAccepted' ||
                      rawType == 'AlternativeRejected';
                  final isResidentSharedConfirmed =
                      notification['sharing_kind'] == 'resident_sharing_confirmed' ||
                      ((type == 'alternative_assigned' || rawType == 'AlternativeAssigned') &&
                          title == 'Shared Delivery Confirmed');
                  final isTermination =
                      type == 'termination_requested' ||
                      type == 'termination_approved' ||
                      type == 'termination_rejected' ||
                      rawType == 'TerminationRequested' ||
                      rawType == 'TerminationApproved' ||
                      rawType == 'TerminationRejected';
                  final isPendingRequest =
                      (type == 'request' || rawType == 'RequestPending') &&
                      notification['request_id'] != null &&
                      (notification['request_status']?.toString().toLowerCase() == 'pending');
                  final isExtraRequest =
                      notification['request_kind']?.toString().toLowerCase() == 'extra';
                  final selectedDates = _decodeDateList(
                    notification['selected_dates'],
                  );
                  final extraDateEntries = isExtraRequest
                      ? _decodeExtraDateEntries(
                          notification['selected_dates'],
                          notification['request_status']?.toString() ?? 'Pending',
                        )
                      : <Map<String, dynamic>>[];
                  final extraGroupStatus =
                      notification['extra_group_status']?.toString().trim() ?? '';

                  final iconType = type.isNotEmpty
                      ? type
                      : (isSharedService
                          ? 'alternative_proposed'
                          : isFriendRequest
                              ? 'friend_request'
                              : isPendingRequest
                                  ? 'request'
                                  : '');
                  final icon = _getNotificationIcon(iconType);
                  final iconColor = _getNotificationColor(iconType);
                  final displayMessage = message.isNotEmpty
                      ? message
                      : (serviceName.isNotEmpty
                          ? 'Update regarding $serviceName service.'
                          : 'You have a new service notification.');
                  final altDetails =
                      (isSharedService || isSharingResponse || isResidentSharedConfirmed)
                          ? _parseAlternativeRequestDetails(notification)
                          : null;

                  return Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: isRead ? Colors.white : const Color(0xFFF0F7FF),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: isRead ? Colors.grey.shade200 : Colors.blue.shade300,
                        width: isRead ? 1.0 : 1.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.03),
                          blurRadius: 4,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(11),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => markRead(notification),
                          child: Stack(
                            children: [
                              if (!isRead)
                                Positioned(
                                  left: 0,
                                  top: 0,
                                  bottom: 0,
                                  width: 4,
                                  child: Container(color: Colors.blue.shade700),
                                ),
                              Padding(
                                padding: EdgeInsets.fromLTRB(
                                  isRead ? 14 : 18,
                                  14,
                                  14,
                                  14,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.center,
                                      children: [
                                        (senderAvatarUrl != null &&
                                                ApiService.resolveMediaUrl(senderAvatarUrl) != null)
                                            ? ProfileAvatar(
                                                imageUrl: senderAvatarUrl,
                                                name: senderName,
                                                radius: 17,
                                                backgroundColor:
                                                    iconColor.withValues(alpha: 0.12),
                                                foregroundColor: iconColor,
                                                fallbackIcon: icon,
                                              )
                                            : Container(
                                                padding: const EdgeInsets.all(6),
                                                decoration: BoxDecoration(
                                                  color: iconColor.withValues(alpha: 0.12),
                                                  shape: BoxShape.circle,
                                                ),
                                                child: Icon(icon, color: iconColor, size: 20),
                                              ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            title.isNotEmpty ? title : 'Notification',
                                            style: TextStyle(
                                              fontSize: 15,
                                              fontWeight: isRead ? FontWeight.w600 : FontWeight.bold,
                                              color: isRead ? Colors.black87 : Colors.blue.shade900,
                                            ),
                                          ),
                                        ),
                                        if (!isRead)
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: Colors.blue.shade700,
                                              borderRadius: BorderRadius.circular(10),
                                            ),
                                            child: const Text(
                                              'NEW',
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 10,
                                                fontWeight: FontWeight.bold,
                                                letterSpacing: 0.5,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    if ((type == 'request' || rawType == 'RequestPending') &&
                                        notification['sender_user_id'] != null) ...[
                                      Builder(builder: (context) {
                                        final senderUid = int.tryParse(
                                          notification['sender_user_id'].toString(),
                                        );
                                        final avgR = double.tryParse(
                                              notification['sender_average_rating']
                                                      ?.toString() ??
                                                  '0',
                                            ) ??
                                            0.0;
                                        final totalR = int.tryParse(
                                              notification['sender_total_ratings']
                                                      ?.toString() ??
                                                  '0',
                                            ) ??
                                            0;
                                        final publicComment =
                                            (notification['sender_latest_public_comment'] ??
                                                    '')
                                                .toString()
                                                .trim();
                                        if (senderUid == null) {
                                          return const SizedBox.shrink();
                                        }
                                        return Padding(
                                          padding: const EdgeInsets.only(bottom: 8),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Icon(
                                                    Icons.star_rounded,
                                                    size: 16,
                                                    color: Colors.amber.shade700,
                                                  ),
                                                  const SizedBox(width: 4),
                                                  Text(
                                                    totalR > 0
                                                        ? 'Resident Rating: ${avgR.toStringAsFixed(1)} ($totalR)'
                                                        : 'Resident Rating: New',
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      fontWeight: FontWeight.w600,
                                                      color: Colors.grey.shade800,
                                                    ),
                                                  ),
                                                  const Spacer(),
                                                  TextButton(
                                                    onPressed: () =>
                                                        showUserReputationSheet(
                                                      context,
                                                      userId: senderUid,
                                                      userName: senderName,
                                                      userImage: senderAvatarUrl,
                                                      roleLabel: 'Resident',
                                                      apiGet: widget.apiGet,
                                                    ),
                                                    style: TextButton.styleFrom(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 2,
                                                      ),
                                                      minimumSize: Size.zero,
                                                      tapTargetSize:
                                                          MaterialTapTargetSize
                                                              .shrinkWrap,
                                                    ),
                                                    child: const Text(
                                                      'View Reputation',
                                                      style: TextStyle(fontSize: 12),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              if (publicComment.isNotEmpty) ...[
                                                const SizedBox(height: 3),
                                                Text(
                                                  '"$publicComment"',
                                                  maxLines: 2,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    fontStyle: FontStyle.italic,
                                                    color: Colors.grey.shade700,
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        );
                                      }),
                                    ],
                                    if (isTermination) ...[
                                      TerminationNotificationBody(
                                        notification: notification,
                                        isBusy: processingRequestId != null,
                                        onRespond: (action) =>
                                            respondToTerminationRequest(
                                          notification,
                                          action,
                                        ),
                                      ),
                                    ] else if (isResidentSharedConfirmed && altDetails != null) ...[
                                      Builder(
                                        builder: (context) {
                                          final origRes =
                                              (altDetails['original_resident_name'] ?? '').trim();
                                          final recRes =
                                              (altDetails['receiving_resident_name'] ?? '').trim();
                                          final svcName =
                                              (altDetails['service_name'] ?? '').trim();
                                          final formattedDates =
                                              (altDetails['formatted_dates'] ?? '').trim();
                                          final timeVal = (altDetails['time'] ?? '').trim();
                                          final qtyVal = (altDetails['quantity'] ?? '').trim();
                                          final addrVal =
                                              (altDetails['delivery_address'] ?? '').trim();
                                          final notesVal = (altDetails['notes'] ?? '').trim();
                                          final summaryMsg = message.isNotEmpty
                                              ? message
                                              : '${origRes.isNotEmpty ? origRes : 'Resident'} has shared their ${svcName.isNotEmpty ? svcName : 'service'} delivery with ${recRes.isNotEmpty ? recRes : 'a friend'} for ${formattedDates.isNotEmpty ? formattedDates : 'the selected date(s)'}.';
                                          return Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                summaryMsg,
                                                style: const TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w600,
                                                  color: Colors.black87,
                                                ),
                                              ),
                                              const SizedBox(height: 10),
                                              Container(
                                                padding: const EdgeInsets.symmetric(
                                                  horizontal: 12,
                                                  vertical: 10,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: Colors.white,
                                                  borderRadius: BorderRadius.circular(10),
                                                  border: Border.all(color: Colors.grey.shade200),
                                                ),
                                                child: Column(
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  children: [
                                                    if (origRes.isNotEmpty)
                                                      _buildDetailRow(
                                                        icon: Icons.person_outline,
                                                        label: 'Original Resident:',
                                                        value: origRes,
                                                        iconColor: Colors.blue.shade700,
                                                      ),
                                                    if (recRes.isNotEmpty)
                                                      _buildDetailRow(
                                                        icon: Icons.how_to_reg_outlined,
                                                        label: 'Deliver To:',
                                                        value: recRes,
                                                        iconColor: Colors.teal.shade700,
                                                      ),
                                                    if (svcName.isNotEmpty)
                                                      _buildDetailRow(
                                                        icon: Icons.inventory_2_outlined,
                                                        label: 'Service:',
                                                        value: svcName,
                                                        iconColor: Colors.blue.shade700,
                                                      ),
                                                    if (formattedDates.isNotEmpty)
                                                      _buildDetailRow(
                                                        icon: Icons.event_outlined,
                                                        label: 'Shared Date(s):',
                                                        value: formattedDates,
                                                        iconColor: Colors.blue.shade700,
                                                        highlightValue: true,
                                                      ),
                                                    if (addrVal.isNotEmpty)
                                                      _buildDetailRow(
                                                        icon: Icons.location_on_outlined,
                                                        label: 'Delivery Location:',
                                                        value: addrVal,
                                                        iconColor: Colors.red.shade700,
                                                      ),
                                                    if (timeVal.isNotEmpty)
                                                      _buildDetailRow(
                                                        icon: Icons.schedule_outlined,
                                                        label: 'Shift / Time:',
                                                        value: timeVal,
                                                        iconColor: Colors.teal.shade700,
                                                      ),
                                                    if (qtyVal.isNotEmpty)
                                                      _buildDetailRow(
                                                        icon: Icons.format_list_numbered,
                                                        label: 'Quantity:',
                                                        value: qtyVal,
                                                        iconColor: Colors.orange.shade700,
                                                      ),
                                                    if (notesVal.isNotEmpty)
                                                      _buildDetailRow(
                                                        icon: Icons.notes_outlined,
                                                        label: 'Note:',
                                                        value: notesVal,
                                                        iconColor: Colors.teal.shade700,
                                                      ),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(height: 8),
                                              Align(
                                                alignment: Alignment.centerRight,
                                                child: OutlinedButton.icon(
                                                  onPressed: () {
                                                    markRead(notification);
                                                    Navigator.push(
                                                      context,
                                                      MaterialPageRoute(
                                                        builder: (_) => ProviderVisits(
                                                          serviceType: svcName.isNotEmpty
                                                              ? svcName
                                                              : 'Service',
                                                        ),
                                                      ),
                                                    );
                                                  },
                                                  icon: const Icon(Icons.visibility_outlined, size: 16),
                                                  label: const Text('View Delivery Details'),
                                                  style: OutlinedButton.styleFrom(
                                                    foregroundColor: Colors.blue.shade700,
                                                    side: BorderSide(color: Colors.blue.shade200),
                                                    padding: const EdgeInsets.symmetric(
                                                      horizontal: 12,
                                                      vertical: 6,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          );
                                        },
                                      ),
                                    ] else if ((isSharedService || isSharingResponse) && altDetails != null) ...[
                                      Builder(
                                        builder: (context) {
                                          final origProv =
                                              (altDetails['original_provider_name'] ?? '').trim();
                                          final altProv =
                                              (altDetails['alternative_provider_name'] ?? '')
                                                  .trim();
                                          final resName =
                                              (altDetails['resident_name'] ?? '').trim();
                                          final svcName =
                                              (altDetails['service_name'] ?? '').trim();
                                          final formattedDates =
                                              (altDetails['formatted_dates'] ?? '').trim();
                                          final timeVal = (altDetails['time'] ?? '').trim();
                                          final addrVal =
                                              (altDetails['delivery_address'] ?? '').trim();
                                          final notesVal = (altDetails['notes'] ?? '').trim();
                                          final isAcceptedResp =
                                              notification['sharing_action'] == 'accepted' ||
                                              type == 'alternative_accepted' ||
                                              rawType == 'AlternativeAccepted';
                                          final isRejectedResp =
                                              notification['sharing_action'] == 'rejected' ||
                                              type == 'alternative_rejected' ||
                                              rawType == 'AlternativeRejected';

                                          final String summaryMsg;
                                          if (isSharedService) {
                                            if (notification['sharing_kind'] ==
                                                    'provider_sharing' &&
                                                message.isNotEmpty) {
                                              summaryMsg = message;
                                            } else {
                                              final origLabel = origProv.isNotEmpty
                                                  ? origProv
                                                  : 'Another provider';
                                              final svcLabel = svcName.isNotEmpty
                                                  ? svcName
                                                  : 'this service';
                                              summaryMsg = resName.isNotEmpty
                                                  ? '$origLabel has asked you to provide $svcLabel for $resName on the selected date(s).'
                                                  : '$origLabel has asked you to provide $svcLabel on the selected date(s).';
                                            }
                                          } else {
                                            if (message.isNotEmpty &&
                                                !message.contains('receiving your delivery')) {
                                              summaryMsg = message;
                                            } else {
                                              final altLabel = altProv.isNotEmpty
                                                  ? altProv
                                                  : 'The alternative provider';
                                              final svcLabel = svcName.isNotEmpty
                                                  ? svcName
                                                  : 'this service';
                                              if (isAcceptedResp) {
                                                summaryMsg = resName.isNotEmpty
                                                    ? '$altLabel has accepted your request and will provide $svcLabel for $resName on the selected date(s).'
                                                    : '$altLabel has accepted your request and will provide $svcLabel on the selected date(s).';
                                              } else {
                                                summaryMsg =
                                                    '$altLabel has declined your request to provide $svcLabel on the selected date(s).';
                                              }
                                            }
                                          }

                                          return Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                summaryMsg,
                                                style: const TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w600,
                                                  color: Colors.black87,
                                                ),
                                              ),
                                              if (origProv.isNotEmpty ||
                                                  altProv.isNotEmpty ||
                                                  resName.isNotEmpty ||
                                                  svcName.isNotEmpty ||
                                                  formattedDates.isNotEmpty ||
                                                  timeVal.isNotEmpty ||
                                                  addrVal.isNotEmpty ||
                                                  notesVal.isNotEmpty) ...[
                                                const SizedBox(height: 10),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(
                                                    horizontal: 12,
                                                    vertical: 10,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: Colors.white,
                                                    borderRadius: BorderRadius.circular(10),
                                                    border:
                                                        Border.all(color: Colors.grey.shade200),
                                                  ),
                                                  child: Column(
                                                    crossAxisAlignment: CrossAxisAlignment.start,
                                                    children: [
                                                      if (isSharedService && origProv.isNotEmpty)
                                                        _buildDetailRow(
                                                          icon: Icons.person_outline,
                                                          label: 'Original Provider:',
                                                          value: origProv,
                                                          iconColor: Colors.blue.shade700,
                                                        ),
                                                      if (!isSharedService && altProv.isNotEmpty)
                                                        _buildDetailRow(
                                                          icon: Icons.person_outline,
                                                          label: 'Alternative Provider:',
                                                          value: altProv,
                                                          iconColor: Colors.blue.shade700,
                                                        ),
                                                      if (!isRejectedResp && resName.isNotEmpty)
                                                        _buildDetailRow(
                                                          icon: Icons.home_outlined,
                                                          label: 'Resident:',
                                                          value: resName,
                                                          iconColor: Colors.indigo.shade700,
                                                        ),
                                                      if (svcName.isNotEmpty)
                                                        _buildDetailRow(
                                                          icon: Icons.inventory_2_outlined,
                                                          label: 'Service:',
                                                          value: svcName,
                                                          iconColor: Colors.blue.shade700,
                                                        ),
                                                      if (formattedDates.isNotEmpty)
                                                        _buildDetailRow(
                                                          icon: Icons.event_outlined,
                                                          label: 'Shared Date(s):',
                                                          value: formattedDates,
                                                          iconColor: Colors.blue.shade700,
                                                          highlightValue: true,
                                                        ),
                                                      if (!isRejectedResp && timeVal.isNotEmpty)
                                                        _buildDetailRow(
                                                          icon: Icons.schedule_outlined,
                                                          label: 'Time:',
                                                          value: timeVal,
                                                          iconColor: Colors.teal.shade700,
                                                        ),
                                                      if (!isRejectedResp && addrVal.isNotEmpty)
                                                        _buildDetailRow(
                                                          icon: Icons.location_on_outlined,
                                                          label: 'Delivery Location:',
                                                          value: addrVal,
                                                          iconColor: Colors.red.shade700,
                                                        ),
                                                      if (isSharedService && notesVal.isNotEmpty)
                                                        _buildDetailRow(
                                                          icon: Icons.notes_outlined,
                                                          label: 'Notes:',
                                                          value: notesVal,
                                                          iconColor: Colors.teal.shade700,
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ],
                                          );
                                        },
                                      ),
                                    ] else ...[
                                      Text(
                                        displayMessage,
                                        style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w500,
                                          color: Colors.black87,
                                        ),
                                      ),
                                      if (serviceName.isNotEmpty || senderName.isNotEmpty || serviceDate.isNotEmpty) ...[
                                        const SizedBox(height: 6),
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 4,
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          children: [
                                            if (serviceName.isNotEmpty)
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: Colors.blue.shade50,
                                                  borderRadius: BorderRadius.circular(4),
                                                  border: Border.all(color: Colors.blue.shade100),
                                                ),
                                                child: Text(
                                                  serviceName,
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w600,
                                                    color: Colors.blue.shade800,
                                                  ),
                                                ),
                                              ),
                                            if (senderName.isNotEmpty)
                                              Text(
                                                'From $senderName',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: Colors.grey.shade600,
                                                ),
                                              ),
                                            if (serviceDate.isNotEmpty)
                                              Text(
                                                'Date: $serviceDate',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: Colors.grey.shade600,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ],
                                      Builder(
                                        builder: (context) {
                                          final timeWindow = (notification['time_window'] ?? '').toString().trim();
                                          final availStart = (notification['availability_start_time'] ?? notification['from_time'] ?? '').toString().trim();
                                          final availEnd = (notification['availability_end_time'] ?? notification['to_time'] ?? '').toString().trim();
                                          final resolvedTime = timeWindow.isNotEmpty
                                              ? timeWindow
                                              : ((availStart.isNotEmpty && availEnd.isNotEmpty)
                                                  ? '$availStart - $availEnd'
                                                  : availStart);
                                          final qtyRaw = (notification['quantity'] ?? '').toString().trim();
                                          final unitRaw = (notification['unit'] ?? '').toString().trim();
                                          final rawDayQtys = notification['day_quantities'];
                                          final hasVaryingQtys =
                                              notification['has_varying_day_quantities'] == true &&
                                              rawDayQtys is List &&
                                              rawDayQtys.length > 1;
                                          final resolvedQty = hasVaryingQtys
                                              ? (() {
                                                  final lines = <String>[];
                                                  for (final dq in rawDayQtys) {
                                                    if (dq is Map) {
                                                      final dName = (dq['day'] ?? '').toString().trim();
                                                      final qVal = (dq['quantity'] ?? '').toString().trim();
                                                      if (dName.isNotEmpty && qVal.isNotEmpty) {
                                                        lines.add(unitRaw.isNotEmpty && !qVal.toLowerCase().contains(unitRaw.toLowerCase())
                                                            ? '$dName: $qVal $unitRaw'
                                                            : '$dName: $qVal');
                                                      }
                                                    }
                                                  }
                                                  final total = notification['total_weekly_quantity'];
                                                  if (total is num) {
                                                    final totalStr = (total == total.roundToDouble())
                                                        ? total.round().toString()
                                                        : total.toStringAsFixed(2);
                                                    lines.add(unitRaw.isNotEmpty
                                                        ? 'Total: $totalStr $unitRaw'
                                                        : 'Total: $totalStr');
                                                  }
                                                  return lines.join('\n');
                                                })()
                                              : (qtyRaw.isNotEmpty
                                                  ? (unitRaw.isNotEmpty ? '$qtyRaw $unitRaw' : qtyRaw)
                                                  : '');
                                          final daysRaw = (notification['delivery_days'] ?? '').toString().trim();
                                          final shiftRaw = (notification['shift'] ?? '').toString().trim();
                                          final addrRaw = (notification['delivery_address'] ?? '').toString().trim();
                                          if (resolvedTime.isEmpty &&
                                              resolvedQty.isEmpty &&
                                              daysRaw.isEmpty &&
                                              shiftRaw.isEmpty &&
                                              addrRaw.isEmpty) {
                                            return const SizedBox.shrink();
                                          }
                                          return Container(
                                            margin: const EdgeInsets.only(top: 8),
                                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                            decoration: BoxDecoration(
                                              color: Colors.blue.shade50.withValues(alpha: 0.45),
                                              borderRadius: BorderRadius.circular(8),
                                              border: Border.all(color: Colors.blue.shade100),
                                            ),
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                if (resolvedTime.isNotEmpty)
                                                  _buildDetailRow(
                                                    icon: Icons.schedule,
                                                    label: 'Available Time:',
                                                    value: shiftRaw.isNotEmpty ? '$resolvedTime ($shiftRaw)' : resolvedTime,
                                                    iconColor: Colors.blue.shade700,
                                                  ),
                                                if (resolvedQty.isNotEmpty)
                                                  _buildDetailRow(
                                                    icon: Icons.format_list_numbered,
                                                    label: 'Quantity:',
                                                    value: resolvedQty,
                                                    iconColor: Colors.blue.shade700,
                                                  ),
                                                if (daysRaw.isNotEmpty)
                                                  _buildDetailRow(
                                                    icon: Icons.calendar_today_outlined,
                                                    label: 'Days:',
                                                    value: daysRaw,
                                                    iconColor: Colors.blue.shade700,
                                                  ),
                                                if (addrRaw.isNotEmpty)
                                                  _buildDetailRow(
                                                    icon: Icons.location_on_outlined,
                                                    label: 'Location:',
                                                    value: addrRaw,
                                                    iconColor: Colors.blue.shade700,
                                                  ),
                                              ],
                                            ),
                                          );
                                        },
                                      ),
                                    ],
                                    if (isExtraRequest && extraDateEntries.isNotEmpty) ...[
                                      const SizedBox(height: 8),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              'Requested Extra Dates (${extraDateEntries.length})',
                                              style: const TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.bold,
                                                color: Color(0xFF0F172A),
                                              ),
                                            ),
                                          ),
                                          if (extraGroupStatus.isNotEmpty)
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                              decoration: BoxDecoration(
                                                color: extraGroupStatus == 'Fully Processed'
                                                    ? Colors.green.shade50
                                                    : (extraGroupStatus == 'Partially Processed'
                                                        ? Colors.blue.shade50
                                                        : Colors.orange.shade50),
                                                borderRadius: BorderRadius.circular(8),
                                                border: Border.all(
                                                  color: extraGroupStatus == 'Fully Processed'
                                                      ? Colors.green.shade200
                                                      : (extraGroupStatus == 'Partially Processed'
                                                          ? Colors.blue.shade200
                                                          : Colors.orange.shade200),
                                                ),
                                              ),
                                              child: Text(
                                                extraGroupStatus,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color: extraGroupStatus == 'Fully Processed'
                                                      ? Colors.green.shade800
                                                      : (extraGroupStatus == 'Partially Processed'
                                                          ? Colors.blue.shade800
                                                          : Colors.orange.shade800),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      ...extraDateEntries.map((entry) {
                                        final dStr = entry['date']?.toString() ?? '';
                                        final dStatus = entry['status']?.toString() ?? 'Pending';
                                        final dQty = entry['quantity'];
                                        final opKey = '${notification['request_id']}_$dStr';
                                        final isRowBusy = processingExtraDateKey == opKey;
                                        final canActOnDate = (type == 'request' || rawType == 'RequestPending') &&
                                            dStatus == 'Pending' &&
                                            notification['request_id'] != null;
                                        final stColor = dStatus == 'Accepted'
                                            ? Colors.green.shade700
                                            : (dStatus == 'Rejected'
                                                ? Colors.red.shade700
                                                : Colors.orange.shade800);
                                        return Container(
                                          margin: const EdgeInsets.only(bottom: 6),
                                          padding: const EdgeInsets.all(8),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFFF8FAFC),
                                            borderRadius: BorderRadius.circular(8),
                                            border: Border.all(color: const Color(0xFFE2E8F0)),
                                          ),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Expanded(
                                                    child: Text(
                                                      '${_formatReadableExtraDate(dStr, entry['day_name']?.toString())}${dQty != null ? ' • Qty: $dQty' : ''}',
                                                      style: const TextStyle(
                                                        fontSize: 12.5,
                                                        fontWeight: FontWeight.w600,
                                                        color: Color(0xFF1E293B),
                                                      ),
                                                    ),
                                                  ),
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                                    decoration: BoxDecoration(
                                                      color: stColor.withValues(alpha: 0.1),
                                                      borderRadius: BorderRadius.circular(6),
                                                    ),
                                                    child: Text(
                                                      dStatus,
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        fontWeight: FontWeight.bold,
                                                        color: stColor,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              if (canActOnDate) ...[
                                                const SizedBox(height: 6),
                                                Row(
                                                  children: [
                                                    Expanded(
                                                      child: OutlinedButton(
                                                        onPressed: processingExtraDateKey == null
                                                            ? () => respondToExtraDate(notification, dStr, 'reject')
                                                            : null,
                                                        style: OutlinedButton.styleFrom(
                                                          foregroundColor: Colors.red,
                                                          minimumSize: const Size.fromHeight(32),
                                                          padding: EdgeInsets.zero,
                                                        ),
                                                        child: Text(isRowBusy ? '...' : 'Reject'),
                                                      ),
                                                    ),
                                                    const SizedBox(width: 8),
                                                    Expanded(
                                                      child: ElevatedButton(
                                                        onPressed: processingExtraDateKey == null
                                                            ? () => respondToExtraDate(notification, dStr, 'accept')
                                                            : null,
                                                        style: ElevatedButton.styleFrom(
                                                          minimumSize: const Size.fromHeight(32),
                                                          padding: EdgeInsets.zero,
                                                        ),
                                                        child: Text(isRowBusy ? '...' : 'Accept'),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ],
                                            ],
                                          ),
                                        );
                                      }),
                                    ] else if (selectedDates.isNotEmpty) ...[
                                      const SizedBox(height: 8),
                                      Text(
                                        'Requested dates: ${selectedDates.join(', ')}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          color: Color(0xFF6B4A12),
                                        ),
                                      ),
                                    ],
                                    if (!isSharedService &&
                                        (notification['extra_details']?.toString().trim() ?? '').isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      Text(
                                        'Instructions: ${notification['extra_details']}',
                                        style: TextStyle(fontSize: 13, color: Colors.grey.shade800),
                                      ),
                                    ],
                                    const SizedBox(height: 8),
                                    Row(
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        if (createdAt.isNotEmpty)
                                          Row(
                                            children: [
                                              Icon(Icons.access_time, size: 13, color: Colors.grey.shade500),
                                              const SizedBox(width: 4),
                                              Text(
                                                createdAt,
                                                style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                                              ),
                                            ],
                                          )
                                        else
                                          const SizedBox.shrink(),
                                        if (!isRead)
                                          TextButton(
                                            onPressed: () => markRead(notification),
                                            style: TextButton.styleFrom(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                              minimumSize: Size.zero,
                                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                            ),
                                            child: const Text('Mark as read', style: TextStyle(fontSize: 12)),
                                          ),
                                      ],
                                    ),
                                    if (isAdsFeatureEnabled &&
                                        ((notification['notification_type'] ?? '')
                                                    .toString() ==
                                                'AdPaymentRequested' ||
                                            (notification['notification_type'] ?? '')
                                                    .toString() ==
                                                'AdPaymentRejected')) ...[
                                      const SizedBox(height: 10),
                                      Builder(
                                        builder: (context) {
                                          final adId = int.tryParse(
                                            (notification['related_notification_id'] ??
                                                    notification['ad_request_id'] ??
                                                    '')
                                                .toString(),
                                          );
                                          final liveStatus = adId != null
                                              ? _adRequestStatusById[adId]
                                              : null;
                                          final canPayNow = liveStatus == null ||
                                              liveStatus ==
                                                  'Waiting for Demo Payment' ||
                                              liveStatus == 'Payment Rejected';
                                          if (!canPayNow) {
                                            final isActive = liveStatus == 'Active';
                                            final badgeColor = isActive
                                                ? Colors.green.shade700
                                                : liveStatus == 'Expired'
                                                    ? Colors.grey.shade700
                                                    : Colors.purple.shade700;
                                            return Container(
                                              width: double.infinity,
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 10,
                                                vertical: 8,
                                              ),
                                              decoration: BoxDecoration(
                                                color: badgeColor.withValues(alpha: 0.1),
                                                borderRadius: BorderRadius.circular(8),
                                                border: Border.all(
                                                  color: badgeColor.withValues(alpha: 0.3),
                                                ),
                                              ),
                                              child: Text(
                                                'Status: $liveStatus',
                                                style: TextStyle(
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: badgeColor,
                                                ),
                                              ),
                                            );
                                          }
                                          return SizedBox(
                                            width: double.infinity,
                                            child: ElevatedButton.icon(
                                              onPressed: processingRequestId == null
                                                  ? () => _submitDemoPaymentForAd(
                                                        notification,
                                                      )
                                                  : null,
                                              icon: const Icon(
                                                Icons.payments_outlined,
                                                size: 18,
                                              ),
                                              style: ElevatedButton.styleFrom(
                                                backgroundColor:
                                                    const Color(0xFF1565C0),
                                                foregroundColor: Colors.white,
                                              ),
                                              label: Text(
                                                (liveStatus ??
                                                            notification[
                                                                'notification_type']) ==
                                                        'Payment Rejected' ||
                                                    (notification['notification_type'] ??
                                                                '')
                                                            .toString() ==
                                                        'AdPaymentRejected'
                                                    ? 'Resubmit Payment Confirmation'
                                                    : 'Submit Payment Confirmation',
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ],
                                    if (isSharedService) ...[
                                      const SizedBox(height: 10),
                                      Builder(
                                        builder: (context) {
                                          final arrStatus =
                                              (notification['arrangement_status'] ?? '')
                                                  .toString()
                                                  .trim();
                                          final isResolved = arrStatus.isNotEmpty &&
                                              arrStatus.toLowerCase() != 'pending';
                                          if (isResolved) {
                                            final isAcc =
                                                arrStatus.toLowerCase() == 'accepted';
                                            final statusText = isAcc ? 'Accepted' : 'Declined';
                                            return Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 12,
                                                vertical: 8,
                                              ),
                                              decoration: BoxDecoration(
                                                color: isAcc
                                                    ? Colors.green.shade50
                                                    : Colors.red.shade50,
                                                borderRadius: BorderRadius.circular(8),
                                                border: Border.all(
                                                  color: isAcc
                                                      ? Colors.green.shade200
                                                      : Colors.red.shade200,
                                                ),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    isAcc
                                                        ? Icons.check_circle_outline
                                                        : Icons.cancel_outlined,
                                                    size: 16,
                                                    color: isAcc
                                                        ? Colors.green.shade700
                                                        : Colors.red.shade700,
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Text(
                                                    'Status: $statusText',
                                                    style: TextStyle(
                                                      fontSize: 12.5,
                                                      fontWeight: FontWeight.bold,
                                                      color: isAcc
                                                          ? Colors.green.shade800
                                                          : Colors.red.shade800,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            );
                                          }
                                          return Row(
                                            children: [
                                              Expanded(
                                                child: OutlinedButton(
                                                  onPressed: processingRequestId == null
                                                      ? () => respondToSharedService(
                                                          notification, 'reject')
                                                      : null,
                                                  style: OutlinedButton.styleFrom(
                                                    foregroundColor: Colors.red,
                                                  ),
                                                  child: Text(
                                                    processingRequestId ==
                                                            (int.tryParse(notification['request_id']?.toString() ?? '') ??
                                                                int.tryParse(notification['related_notification_id']?.toString() ?? ''))
                                                        ? 'Processing...'
                                                        : 'Decline',
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 10),
                                              Expanded(
                                                child: ElevatedButton(
                                                  onPressed: processingRequestId == null
                                                      ? () => respondToSharedService(
                                                          notification, 'accept')
                                                      : null,
                                                  style: ElevatedButton.styleFrom(
                                                      backgroundColor: Colors.blue),
                                                  child: Text(
                                                    processingRequestId ==
                                                            (int.tryParse(notification['request_id']?.toString() ?? '') ??
                                                                int.tryParse(notification['related_notification_id']?.toString() ?? ''))
                                                        ? 'Processing...'
                                                        : 'Accept Service',
                                                    style: const TextStyle(color: Colors.white),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          );
                                        },
                                      ),
                                    ],
                                    if (isFriendRequest) ...[
                                      const SizedBox(height: 10),
                                      if ((int.tryParse((notification['friend_request_id'] ?? '').toString()) ?? 0) > 0 &&
                                          (notification['friend_request_status'] ?? '')
                                                  .toString()
                                                  .trim()
                                                  .toLowerCase() ==
                                              'pending')
                                        Row(
                                          children: [
                                            Expanded(
                                              child: OutlinedButton(
                                                onPressed: processingRequestId == null
                                                    ? () => respondToFriendRequest(notification, 'reject')
                                                    : null,
                                                style: OutlinedButton.styleFrom(
                                                  foregroundColor: Colors.red,
                                                ),
                                                child: Text(
                                                  processingRequestId == int.tryParse(notification['request_id']?.toString() ?? '')
                                                      ? 'Processing...'
                                                      : 'Reject',
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: ElevatedButton(
                                                onPressed: processingRequestId == null
                                                    ? () => respondToFriendRequest(notification, 'accept')
                                                    : null,
                                                style: ElevatedButton.styleFrom(backgroundColor: Colors.blue),
                                                child: Text(
                                                  processingRequestId == int.tryParse(notification['request_id']?.toString() ?? '')
                                                      ? 'Processing...'
                                                      : 'Accept Friend',
                                                  style: const TextStyle(color: Colors.white),
                                                ),
                                              ),
                                            ),
                                          ],
                                        )
                                      else
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                          decoration: BoxDecoration(
                                            color: (notification['friend_request_status'].toString().toLowerCase() == 'accepted'
                                                    ? Colors.green
                                                    : Colors.red)
                                                .withValues(alpha: 0.1),
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: Text(
                                            'Friend request ${notification['friend_request_status']}',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              color: notification['friend_request_status'].toString().toLowerCase() == 'accepted'
                                                  ? Colors.green.shade700
                                                  : Colors.red.shade700,
                                            ),
                                          ),
                                        ),
                                    ],
                                    if (isPendingRequest && !(isExtraRequest && extraDateEntries.isNotEmpty)) ...[
                                      const SizedBox(height: 10),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: OutlinedButton(
                                              onPressed: processingRequestId == null
                                                  ? () => rejectRequest(notification)
                                                  : null,
                                              style: OutlinedButton.styleFrom(
                                                foregroundColor: Colors.red,
                                              ),
                                              child: Text(
                                                processingRequestId == int.tryParse(notification['request_id']?.toString() ?? '')
                                                    ? 'Processing...'
                                                    : 'Reject',
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: ElevatedButton(
                                              onPressed: processingRequestId == null
                                                  ? () => acceptRequest(notification)
                                                  : null,
                                              child: Text(
                                                processingRequestId == int.tryParse(notification['request_id']?.toString() ?? '')
                                                    ? 'Processing...'
                                                    : isExtraRequest
                                                    ? 'Accept Extra'
                                                    : 'Accept Request',
                                              ),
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
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
    );
  }
}
