import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../../widgets/offline_aware_tile_layers.dart';
import '../../widgets/termination_notification_card.dart';
import '../../widgets/text_input_dialog.dart';

import '../../local_backend/features/price_revisions_feature.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../../services/map_search_service.dart';
import '../../services/notification_sort_helper.dart';
import '../../widgets/delivery_confirmation_card.dart';
import '../../widgets/map_search_bar.dart';
import '../../widgets/profile_avatar.dart';
import 'resident_services.dart';

typedef ResidentNotificationsApiGet = Future<dynamic> Function(String endpoint);
typedef ResidentNotificationsApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
});

class ResidentNotifications extends StatefulWidget {
  final ResidentNotificationsApiGet? apiGet;
  final ResidentNotificationsApiPost? apiPost;

  const ResidentNotifications({super.key, this.apiGet, this.apiPost});

  @override
  State<ResidentNotifications> createState() => _ResidentNotificationsState();
}

class _ResidentNotificationsState extends State<ResidentNotifications> {
  final List<Map<String, dynamic>> notifications = [];
  bool isLoading = true;
  String? errorMessage;
  final Set<String> _confirmingNotifKeys = <String>{};

  Future<void> _respondToNotificationAttendance(
    Map<String, dynamic> notification,
    bool delivered, {
    String? reason,
  }) async {
    final userId = currentUser?.userId;
    final reqId = notification['request_id'];
    final deliveryDate =
        (notification['service_date'] ?? notification['proposal_date'] ?? '')
            .toString();
    final opKey = '${reqId}_$deliveryDate';
    if (userId == null ||
        reqId == null ||
        deliveryDate.isEmpty ||
        _confirmingNotifKeys.contains(opKey)) {
      return;
    }

    setState(() => _confirmingNotifKeys.add(opKey));
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final res = await poster(
        '/api/attendance/resident/confirm',
        body: {
          'request_id': reqId,
          'delivery_date': deliveryDate,
          'resident_user_id': userId,
          'delivered': delivered,
          if (reason != null && reason.isNotEmpty) 'reason': reason,
        },
      );
      if (!mounted) return;
      final updatedAtt = (res is Map && res['attendance'] is Map)
          ? Map<String, dynamic>.from(res['attendance'] as Map)
          : null;
      setState(() {
        notification['attendance_status'] =
            updatedAtt?['attendance_status'] ??
                (delivered ? 'Confirmed' : 'Disputed');
        notification['resident_confirmed'] = delivered;
        notification['dispute_reason'] =
            updatedAtt?['dispute_reason'] ?? (delivered ? null : reason);
      });
      await markRead(notification);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              (res is Map ? res['message']?.toString() : null) ??
                  (delivered ? 'Delivery confirmed.' : 'Not Delivered recorded.'),
            ),
            backgroundColor: delivered ? Colors.green : Colors.red.shade700,
          ),
        );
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
        setState(() => _confirmingNotifKeys.remove(opKey));
      }
    }
  }

  Widget _buildDeliveryAttendanceNotificationCard(
    Map<String, dynamic> notification,
  ) {
    final reqId = notification['request_id'];
    final deliveryDate =
        (notification['service_date'] ?? notification['proposal_date'] ?? '')
            .toString();
    final key = '${reqId}_$deliveryDate';

    final attendancePayload = <String, dynamic>{
      'request_id': reqId,
      'service_name': notification['service_name'] ?? 'Scheduled Service',
      'provider_name': notification['sender_name'] ?? 'Provider',
      'provider_image':
          notification['sender_image'] ?? notification['provider_image'],
      'delivery_date': deliveryDate,
      'billable_quantity':
          notification['billable_quantity'] ?? notification['quantity'],
      'price_unit': notification['price_unit'] ?? 'unit',
      'attendance_status': notification['attendance_status'],
      'seconds_remaining': notification['seconds_remaining'],
      'dispute_reason': notification['dispute_reason'],
    };

    return DeliveryConfirmationCard(
      attendance: attendancePayload,
      isBusy: _confirmingNotifKeys.contains(key),
      onRespond: notification['attendance_status'] == 'Awaiting Resident'
          ? (delivered, {reason}) => _respondToNotificationAttendance(
                notification,
                delivered,
                reason: reason,
              )
          : null,
    );
  }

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
      final result = await (widget.apiGet ?? ApiService.get)(
        '/api/notifications/$userId',
      );
      final data = result['notifications'];
      if (data is! List) {
        throw Exception('Notifications were not returned by the server.');
      }
      if (!mounted) return;
      final sorted = NotificationSortHelper.sortNewestFirst(
        data.whereType<Map>().map(
          (item) => Map<String, dynamic>.from(item),
        ),
      );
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

  Future<void> markRead(Map<String, dynamic> notification) async {
    if (notification['is_read'] == true || notification['is_read'] == 1) return;
    final notificationId = int.tryParse(
      notification['notification_id']?.toString() ?? '',
    );
    final userId = currentUser?.userId;
    if (notificationId == null || userId == null) return;
    try {
      await (widget.apiPost ?? ApiService.post)(
        '/api/notifications/$notificationId/read',
        body: {'user_id': userId},
      );
      if (mounted) {
        setState(() => notification['is_read'] = true);
      }
    } catch (error) {
      if (mounted) _showMessage('Could not mark notification as read: $error');
    }
  }

  Future<void> respondToSharedService(
    Map<String, dynamic> notification,
    String action, // 'accept' or 'reject'
  ) async {
    final userId = currentUser?.userId;
    final requestId = int.tryParse(notification['request_id']?.toString() ?? '');
    final serviceDate = notification['service_date']?.toString() ?? notification['proposal_date']?.toString();
    final arrangementId = int.tryParse(notification['related_notification_id']?.toString() ?? '');

    if (userId == null) return;

    try {
      final result = await (widget.apiPost ?? ApiService.post)(
        '/api/friends/respond-service',
        body: {
          'arrangement_id': arrangementId,
          'service_request_id': requestId,
          'service_date': serviceDate,
          'action': action,
        },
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
    }
  }

  Future<void> respondToAlternative(
    Map<String, dynamic> notification,
    String action,
  ) async {
    final residentId = currentUser?.userId;
    final requestId = int.tryParse(
      notification['request_id']?.toString() ?? '',
    );
    final serviceDate = notification['proposal_date']?.toString() ?? notification['service_date']?.toString();
    if (residentId == null ||
        requestId == null ||
        serviceDate == null ||
        serviceDate.isEmpty) {
      _showMessage('This alternative proposal is no longer available.');
      return;
    }

    try {
      final result = await (widget.apiPost ?? ApiService.post)(
        '/api/visits/requests/$requestId/dates/$serviceDate/alternative/respond',
        body: {'resident_id': residentId, 'action': action},
      );
      if (!mounted) return;
      _showMessage(
        result['message']?.toString() ??
            (action == 'accept'
                ? 'Alternative provider confirmed.'
                : 'Alternative proposal cancelled.'),
      );
      await loadNotifications();
    } catch (error) {
      if (mounted) {
        _showMessage('Could not respond to the alternative proposal: $error');
      }
    }
  }

  Future<void> _handleAlternativeAction(
    Map<String, dynamic> notification,
    String action,
  ) async {
    final arrangementId = int.tryParse(notification['related_notification_id']?.toString() ?? '');
    if (arrangementId != null) {
      await respondToSharedService(notification, action);
    } else {
      await respondToAlternative(notification, action);
    }
  }

  Future<void> sendArrivalReply(Map<String, dynamic> notification) async {
    final residentId = currentUser?.userId;
    final requestId = int.tryParse(notification['request_id']?.toString() ?? '');
    final serviceDate = notification['service_date']?.toString() ??
        notification['proposal_date']?.toString() ??
        _formatToday();

    if (residentId == null || requestId == null) {
      _showMessage('Unable to identify service visit for messaging.');
      return;
    }

    final message = await TextInputDialog.show(
      context: context,
      title: 'Reply to Provider',
      description: 'Send a quick note, gate instructions, or directions for your delivery:',
      hintText: 'e.g., Gate is open, please place at the main door.',
      confirmText: 'Send',
      maxLines: 3,
      autofocus: true,
    );

    if (message == null || message.trim().isEmpty) return;

    try {
      final poster = widget.apiPost ?? ApiService.post;
      final result = await poster(
        '/api/visits/requests/$requestId/dates/$serviceDate/messages',
        body: {
          'sender_id': residentId,
          'message': message.trim(),
        },
      );
      if (!mounted) return;
      setState(() {
        notification['reply_sent'] = true;
      });
      _showMessage(result['message']?.toString() ?? 'Instructions sent successfully.');
    } catch (error) {
      if (mounted) _showMessage('Could not send instructions: $error');
    }
  }

  Future<void> _respondToAlternativeProduct(
    Map<String, dynamic> altProduct,
    String action,
  ) async {
    final userId = currentUser?.userId;
    final suggestionId =
        int.tryParse((altProduct['suggestion_id'] ?? '').toString());
    if (userId == null || suggestionId == null || suggestionId <= 0) return;

    try {
      final res = widget.apiPost != null
          ? await widget.apiPost!(
              '/api/alternative-products/$suggestionId/respond',
              body: {'action': action},
            )
          : await ApiService.post(
              '/api/alternative-products/$suggestionId/respond',
              body: {'action': action},
              headers: {'x-user-id': '$userId'},
            );
      if (!mounted) return;
      _showMessage(
        res is Map && res['message'] != null
            ? res['message'].toString()
            : (action == 'approve'
                ? 'Alternative product approved.'
                : 'Alternative product rejected.'),
      );
      await loadNotifications();
    } catch (e) {
      if (!mounted) return;
      _showMessage(
        'Could not update suggestion: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    }
  }

  Future<void> respondToFriendRequest(
    Map<String, dynamic> notification,
    String action, // 'accept' or 'reject'
  ) async {
    final userId = currentUser?.userId;
    final requestId = int.tryParse(notification['request_id']?.toString() ?? '');
    if (userId == null || requestId == null) {
      _showMessage('Unable to identify friend request.');
      return;
    }

    try {
      final result = await (widget.apiPost ?? ApiService.post)(
        '/api/friends/respond',
        body: {
          'friend_request_id': requestId,
          'action': action,
        },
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

    try {
      final result = await (widget.apiPost ?? ApiService.post)(
        '/api/subscriptions/termination-requests/$terminationId/respond',
        body: {'user_id': userId, 'action': action},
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
    }
  }

  String _formatToday() {
    final now = AppClockService.instance.now;
    return '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Extracts structured fields from the notification dictionary and message string
  Map<String, String?> _parseAlternativeRequestDetails(Map<String, dynamic> notification) {
    String? serviceName = notification['service_name']?.toString();
    String? senderName = notification['sharing_original_resident_name']?.toString() ??
        notification['sender_name']?.toString() ??
        notification['proposed_provider_name']?.toString() ??
        notification['sender_user_name']?.toString();
    String? requestDate = notification['service_date']?.toString() ??
        notification['proposal_date']?.toString();
    final formattedDates =
        notification['sharing_formatted_dates']?.toString().trim();
    final timeStr = (notification['sharing_time'] ?? notification['time_window'])
        ?.toString()
        .trim();
    final receivingResidentName =
        notification['sharing_receiving_resident_name']?.toString().trim();
    String? quantity = notification['quantity']?.toString();
    String? deliveryDays = notification['delivery_days']?.toString();
    String? deliveryAddress =
        (notification['sharing_delivery_address'] ?? notification['delivery_address'])
            ?.toString();
    String? notes = notification['notes']?.toString() ??
        notification['extra_details']?.toString();

    final msg = notification['message']?.toString() ?? '';

    // If senderName is missing, extract from message: "[Sender] has shared..."
    if (senderName == null || senderName.isEmpty) {
      final senderMatch = RegExp(r'^([^]+?)\s+(?:has\s+)?shared', caseSensitive: false).firstMatch(msg);
      if (senderMatch != null) {
        senderName = senderMatch.group(1)?.trim();
      }
    }

    // If serviceName is missing, extract from "for [Service Name]"
    if (serviceName == null || serviceName.isEmpty) {
      final svMatch = RegExp(r'for\s+([^(\[]+?)(?:\s*\(|\s+with|\s+on|\s*\[|$)', caseSensitive: false).firstMatch(msg);
      if (svMatch != null) {
        serviceName = svMatch.group(1)?.trim();
      }
    }

    // If quantity is missing, extract from "Qty: ..." or "([Qty])"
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

    // If requestDate is missing, extract from "on YYYY-MM-DD"
    if (requestDate == null || requestDate.isEmpty) {
      final dMatch = RegExp(r'on\s+(\d{4}-\d{2}-\d{2})', caseSensitive: false).firstMatch(msg);
      if (dMatch != null) {
        requestDate = dMatch.group(1)?.trim();
      }
    }

    // If deliveryDays is missing, extract from "Days: ..."
    if (deliveryDays == null || deliveryDays.isEmpty) {
      final daysMatch = RegExp(r'Days:\s*([^|\]]+)', caseSensitive: false).firstMatch(msg);
      if (daysMatch != null) {
        deliveryDays = daysMatch.group(1)?.trim();
      }
    }

    // If deliveryAddress is missing, extract from "Addr: ..."
    if (deliveryAddress == null || deliveryAddress.isEmpty) {
      final addrMatch = RegExp(r'Addr:\s*([^|\]]+)', caseSensitive: false).firstMatch(msg);
      if (addrMatch != null) {
        deliveryAddress = addrMatch.group(1)?.trim();
      }
    }

    // If notes is missing, extract from "Notes: ..."
    if (notes == null || notes.isEmpty) {
      final notesMatch = RegExp(r'Notes:\s*([^|\]]+)', caseSensitive: false).firstMatch(msg);
      if (notesMatch != null) {
        notes = notesMatch.group(1)?.trim();
      }
    }

    return {
      'sender_name': senderName,
      'receiving_resident_name': receivingResidentName,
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

  Widget _buildSharingResponseCard(Map<String, dynamic> notification, bool isRead) {
    final details = _parseAlternativeRequestDetails(notification);
    final recRes = (details['receiving_resident_name'] ?? '').trim();
    final svcName = (details['service_name'] ?? '').trim();
    final formattedDates = (details['formatted_dates'] ?? '').trim();
    final createdAt = notification['created_at']?.toString().trim() ?? '';
    final rawMsg = notification['message']?.toString().trim() ?? '';
    final isAccepted = notification['sharing_action'] == 'accepted' ||
        notification['type'] == 'accepted' ||
        notification['notification_type'] == 'RequestAccepted';

    final String summaryMsg;
    if (rawMsg.isNotEmpty && !rawMsg.contains('Your friend ')) {
      summaryMsg = rawMsg;
    } else {
      final recLabel = recRes.isNotEmpty ? recRes : 'Your neighbour';
      final svcLabel = svcName.isNotEmpty ? svcName : 'service';
      summaryMsg = isAccepted
          ? '$recLabel has agreed to receive your $svcLabel delivery on the selected date(s).'
          : '$recLabel has declined your request to receive your $svcLabel delivery on the selected date(s).';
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
        if (svcName.isNotEmpty || formattedDates.isNotEmpty || recRes.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (recRes.isNotEmpty)
                  _buildDetailRow(
                    icon: Icons.person_outline,
                    label: 'Shared With:',
                    value: recRes,
                    iconColor: Colors.blue.shade700,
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
              ],
            ),
          ),
        ],
        if (createdAt.isNotEmpty) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.access_time, size: 13, color: Colors.grey.shade500),
              const SizedBox(width: 4),
              Text(
                createdAt,
                style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildAlternativeServiceCard(Map<String, dynamic> notification, bool isRead) {
    final details = _parseAlternativeRequestDetails(notification);
    final senderName = (details['sender_name'] ?? '').trim();
    final serviceName = (details['service_name'] ?? '').trim();
    final formattedDates = (details['formatted_dates'] ?? '').trim();
    final timeStr = (details['time'] ?? '').trim();
    final quantityStr =
        (details['quantity'] ?? notification['quantity'] ?? '').toString().trim();
    final address = (details['delivery_address'] ?? '').trim();
    final notes = (details['notes'] ?? '').trim();
    final createdAt = notification['created_at']?.toString() ?? '';
    final arrangementStatus =
        (notification['arrangement_status'] ?? '').toString().trim();
    final isResolvedArrangement = arrangementStatus.isNotEmpty &&
        arrangementStatus.toLowerCase() != 'pending';
    final normalizedStatusLabel = arrangementStatus.toLowerCase() == 'rejected' ||
            arrangementStatus.toLowerCase() == 'declined'
        ? 'Declined'
        : arrangementStatus;

    final rawMsg = notification['message']?.toString().trim() ?? '';
    final String summaryMsg;
    if (notification['sharing_kind'] == 'resident_sharing' && rawMsg.isNotEmpty) {
      summaryMsg = rawMsg;
    } else {
      final origLabel = senderName.isNotEmpty ? senderName : 'A neighbour';
      final svcLabel = serviceName.isNotEmpty ? serviceName : 'service';
      summaryMsg =
          '$origLabel has asked you to receive their $svcLabel delivery on the selected date(s).';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Short readable message
        Text(
          summaryMsg,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: Colors.black87,
          ),
        ),
        if (senderName.isNotEmpty ||
            serviceName.isNotEmpty ||
            formattedDates.isNotEmpty ||
            timeStr.isNotEmpty ||
            address.isNotEmpty ||
            notes.isNotEmpty) ...[
          const SizedBox(height: 10),
          // Structured details box
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (senderName.isNotEmpty)
                  _buildDetailRow(
                    icon: Icons.person_outline,
                    label: 'Shared By:',
                    value: senderName,
                    iconColor: Colors.blue.shade700,
                  ),
                if (serviceName.isNotEmpty)
                  _buildDetailRow(
                    icon: Icons.inventory_2_outlined,
                    label: 'Service:',
                    value: serviceName,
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
                if (quantityStr.isNotEmpty)
                  _buildDetailRow(
                    icon: Icons.scale_outlined,
                    label: 'Quantity:',
                    value: quantityStr,
                    iconColor: Colors.teal.shade700,
                    highlightValue: true,
                  ),
                if (timeStr.isNotEmpty)
                  _buildDetailRow(
                    icon: Icons.schedule_outlined,
                    label: 'Time:',
                    value: timeStr,
                    iconColor: Colors.teal.shade700,
                  ),
                if (address.isNotEmpty)
                  _buildDetailRow(
                    icon: Icons.location_on_outlined,
                    label: 'Delivery Location:',
                    value: address,
                    iconColor: Colors.red.shade700,
                  ),
                if (notes.isNotEmpty)
                  _buildDetailRow(
                    icon: Icons.notes_outlined,
                    label: 'Notes:',
                    value: notes,
                    iconColor: Colors.teal.shade700,
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 8),

        // Notification timestamp
        Row(
          children: [
            Icon(Icons.access_time, size: 13, color: Colors.grey.shade500),
            const SizedBox(width: 4),
            Text(
              createdAt,
              style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
            ),
          ],
        ),
        const SizedBox(height: 12),

        if (isResolvedArrangement)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: normalizedStatusLabel.toLowerCase() == 'accepted'
                  ? Colors.green.shade50
                  : Colors.red.shade50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: normalizedStatusLabel.toLowerCase() == 'accepted'
                    ? Colors.green.shade200
                    : Colors.red.shade200,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  normalizedStatusLabel.toLowerCase() == 'accepted'
                      ? Icons.check_circle_outline
                      : Icons.cancel_outlined,
                  size: 16,
                  color: normalizedStatusLabel.toLowerCase() == 'accepted'
                      ? Colors.green.shade700
                      : Colors.red.shade700,
                ),
                const SizedBox(width: 6),
                Text(
                  'Status: $normalizedStatusLabel',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                    color: normalizedStatusLabel.toLowerCase() == 'accepted'
                        ? Colors.green.shade800
                        : Colors.red.shade800,
                  ),
                ),
              ],
            ),
          )
        else
          // Action Buttons: Decline and Accept Service
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _handleAlternativeAction(notification, 'reject'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red.shade700,
                    side: BorderSide(color: Colors.red.shade300),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text(
                    'Decline',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => _handleAlternativeAction(notification, 'accept'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.blue.shade700,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text(
                    'Accept Service',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildFriendRequestCard(Map<String, dynamic> notification, bool isRead) {
    final senderName = notification['sender_name'] ??
        notification['proposed_provider_name'] ??
        notification['sender_user_name'] ??
        'A user';
    final createdAt = notification['created_at']?.toString() ?? '';
    final friendReqId = int.tryParse(
      (notification['friend_request_id'] ?? '').toString(),
    );
    final rawStatus = (notification['friend_request_status'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final hasValidLink = friendReqId != null && friendReqId > 0;
    final canRespond = hasValidLink && rawStatus == 'pending';
    final displayMessage = (notification['message'] ?? '').toString().trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          displayMessage.isNotEmpty
              ? displayMessage
              : '$senderName sent you a friend request.',
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: Colors.black87,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Icon(Icons.access_time, size: 13, color: Colors.grey.shade500),
            const SizedBox(width: 4),
            Text(
              createdAt,
              style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
            ),
          ],
        ),
        if (canRespond) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => respondToFriendRequest(notification, 'reject'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.grey.shade700,
                    side: BorderSide(color: Colors.grey.shade400),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text(
                    'Reject',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => respondToFriendRequest(notification, 'accept'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.blue.shade700,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text(
                    'Accept Friend',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ] else if (rawStatus == 'accepted' || rawStatus == 'rejected') ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: (rawStatus == 'accepted' ? Colors.green : Colors.red)
                  .withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              rawStatus == 'accepted'
                  ? 'Friend request accepted'
                  : 'Friend request declined',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: rawStatus == 'accepted'
                    ? Colors.green.shade700
                    : Colors.red.shade700,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildArrivalCard(Map<String, dynamic> notification, bool isRead) {
    final message = notification['message']?.toString() ?? 'Provider has arrived at your location.';
    final createdAt = notification['created_at']?.toString() ?? '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          message,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: Colors.black87,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Icon(Icons.access_time, size: 13, color: Colors.grey.shade500),
            const SizedBox(width: 4),
            Text(
              createdAt,
              style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (notification['reply_sent'] == true) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.green.shade50,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Colors.green.shade300),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: const [
                Icon(Icons.check_circle, size: 16, color: Colors.green),
                SizedBox(width: 6),
                Text(
                  'Instructions sent to provider',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.green,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ] else ...[
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => sendArrivalReply(notification),
              icon: const Icon(Icons.reply, size: 18),
              label: const Text('Send Instructions (e.g. Gate / Directions)'),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.blue.shade700,
                side: BorderSide(color: Colors.blue.shade400),
                padding: const EdgeInsets.symmetric(vertical: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildServiceNearCard(Map<String, dynamic> notification, bool isRead) {
    final message = notification['message']?.toString().trim() ?? '';
    final createdAt = notification['created_at']?.toString().trim() ?? '';
    final serviceName = notification['service_name']?.toString().trim() ?? '';
    final senderName = notification['sender_name']?.toString().trim() ??
        notification['sender_user_name']?.toString().trim() ?? '';
    final distMeters = _extractDistanceMeters(notification);
    final displayMessage = message.isNotEmpty
        ? message
        : 'Your service provider is near your location.';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          displayMessage,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: Colors.black87,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (distMeters != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.deepOrange.shade50,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.deepOrange.shade200),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.near_me, size: 13, color: Colors.deepOrange.shade700),
                    const SizedBox(width: 4),
                    Text(
                      '$distMeters meters away',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: Colors.deepOrange.shade800,
                      ),
                    ),
                  ],
                ),
              ),
            if (serviceName.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.blue.shade50,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.blue.shade100),
                ),
                child: Text(
                  serviceName,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.blue.shade800,
                  ),
                ),
              ),
            if (senderName.isNotEmpty)
              Text(
                'By $senderName',
                style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700),
              ),
          ],
        ),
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
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.map_outlined, size: 14, color: Colors.deepOrange.shade700),
                const SizedBox(width: 4),
                Text(
                  'View Map Preview',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Colors.deepOrange.shade700,
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }

  int? _extractDistanceMeters(Map<String, dynamic> notification) {
    final direct = notification['distance_meters'];
    if (direct is num) return direct.round();
    if (direct != null) {
      final parsed = int.tryParse(direct.toString());
      if (parsed != null) return parsed;
    }
    final resCoords = _parseLatLng(notification['resident_coordinates']);
    final provCoords = _parseLatLng(notification['provider_coordinates']);
    if (resCoords != null && provCoords != null) {
      return const Distance().as(LengthUnit.Meter, resCoords, provCoords).round();
    }
    final msg = notification['message']?.toString() ?? '';
    final match = RegExp(r'(\d+)\s*(?:m|meters)\b', caseSensitive: false).firstMatch(msg);
    if (match != null) {
      return int.tryParse(match.group(1)!);
    }
    return null;
  }

  LatLng? _parseLatLng(dynamic raw) {
    if (raw is! Map) return null;
    final lat = double.tryParse(raw['latitude']?.toString() ?? '');
    final lon = double.tryParse(raw['longitude']?.toString() ?? '');
    if (lat == null || lon == null) return null;
    return LatLng(lat, lon);
  }

  Future<void> _openServiceNearDetails(Map<String, dynamic> notification) async {
    await markRead(notification);
    if (!mounted) return;
    final userId = currentUser?.userId;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return _ServiceNearDetailsSheet(
          initialNotification: Map<String, dynamic>.from(notification),
          userId: userId,
          apiGet: widget.apiGet,
        );
      },
    );
  }

  Widget _buildGeneralCard(Map<String, dynamic> notification, bool isRead) {
    final message = notification['message']?.toString().trim() ?? '';
    final createdAt = notification['created_at']?.toString().trim() ?? '';
    final serviceName = notification['service_name']?.toString().trim() ?? '';
    final senderName = notification['sender_name']?.toString().trim() ??
        notification['sender_user_name']?.toString().trim() ?? '';
    final isAlternativeAssigned = notification['type'] == 'alternative_assigned' ||
        notification['notification_type'] == 'AlternativeAssigned';

    // Fallback message if message field was somehow empty
    final displayMessage = message.isNotEmpty
        ? message
        : (serviceName.isNotEmpty
            ? 'Update regarding your $serviceName service.'
            : 'You have a new service update.');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          displayMessage,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: Colors.black87,
          ),
        ),
        if (serviceName.isNotEmpty || senderName.isNotEmpty) ...[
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
                  'By $senderName',
                  style: TextStyle(
                    fontSize: 11,
                    color: Colors.grey.shade600,
                  ),
                ),
            ],
          ),
        ],
        const SizedBox(height: 6),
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
          ),
        if (isAlternativeAssigned) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.blue.shade50,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Colors.blue.shade200),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline, size: 16, color: Colors.blue.shade700),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Co-Service Provider automatically confirmed.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.blue.shade800,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  IconData _getNotificationIcon(String type) {
    switch (type) {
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
                            'Important service updates will appear here.',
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
                      final isRead = notification['is_read'] == true ||
                          notification['is_read'] == 1;

                      final type = (notification['type'] ?? '').toString().toLowerCase();
                      final rawType = (notification['notification_type'] ?? '').toString();
                      final title = (notification['title'] ?? '').toString();
                      final senderAvatarUrl = (notification['sender_image'] ??
                              notification['proposed_provider_image'] ??
                              notification['provider_image'])
                          ?.toString();
                      final senderDisplayName = (notification['sender_name'] ??
                              notification['proposed_provider_name'] ??
                              notification['sender_user_name'] ??
                              '')
                          .toString();

                      final isAlternativeRequest = type == 'alternative_proposed' ||
                          rawType == 'AlternativeProposed' ||
                          title.toLowerCase().contains('alternative service request') ||
                          title.toLowerCase().contains('alternative proposed');

                      final isSharingResponse =
                          notification['sharing_kind'] == 'resident_sharing' &&
                          (notification['sharing_action'] == 'accepted' ||
                              notification['sharing_action'] == 'rejected');

                      // Classify strictly by actual notification type — NEVER by
                      // broad title substring matching ('friend request' matched
                      // Accepted / Declined notifications too!).
                      final titleLower = title.toLowerCase();
                      final isFriendDecision = rawType == 'FriendAccepted' ||
                          rawType == 'FriendRejected' ||
                          type == 'friend_accepted' ||
                          type == 'friend_rejected' ||
                          (titleLower.contains('friend request') &&
                              (titleLower.contains('accepted') ||
                                  titleLower.contains('declined') ||
                                  titleLower.contains('rejected')));
                      final isFriendRequest = !isFriendDecision &&
                          (type == 'friend_request' ||
                              rawType == 'FriendRequest');

                      final isArrival = type == 'provider_arrived' ||
                          rawType == 'ProviderArrived' ||
                          rawType == 'ServiceArrived';

                      final isServiceNear = type == 'provider_near' ||
                          rawType == 'ProviderNear' ||
                          rawType == 'ServiceNear';

                      final isServicePaused = type == 'service_paused' ||
                          rawType == 'ServicePaused';

                      final isTermination = type == 'termination_requested' ||
                          type == 'termination_approved' ||
                          type == 'termination_rejected' ||
                          rawType == 'TerminationRequested' ||
                          rawType == 'TerminationApproved' ||
                          rawType == 'TerminationRejected';

                      final icon = _getNotificationIcon(type);
                      final iconColor = _getNotificationColor(type);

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
                              onTap: () {
                                if (isServiceNear || isArrival || isServicePaused) {
                                  _openServiceNearDetails(notification);
                                } else {
                                  markRead(notification);
                                }
                              },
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
                                        // Header Row: Avatar/Icon + Title + (NEW Badge / Read Status)
                                        Row(
                                          crossAxisAlignment: CrossAxisAlignment.center,
                                          children: [
                                            (senderAvatarUrl != null &&
                                                    ApiService.resolveMediaUrl(senderAvatarUrl) != null)
                                                ? ProfileAvatar(
                                                    imageUrl: senderAvatarUrl,
                                                    name: senderDisplayName,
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
                                            if (!isRead) ...[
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
                                          ],
                                        ),
                                        const SizedBox(height: 10),

                                        // Body presentation based on notification type
                                        if (notification['alternative_product']
                                                is Map &&
                                            rawType == 'AlternativeProposed')
                                          Builder(
                                            builder: (_) {
                                              final ap =
                                                  Map<String, dynamic>.from(
                                                notification['alternative_product']
                                                    as Map,
                                              );
                                              final apStatus =
                                                  (ap['status'] ?? 'Pending')
                                                      .toString();
                                              final diff =
                                                  ((ap['price_difference']
                                                              as num?) ??
                                                          0)
                                                      .toDouble();
                                              final diffText =
                                                  '${diff >= 0 ? '+' : '-'}${PriceRevisionsHandler.formatRs(diff.abs())}';
                                              final expl = (ap['explanation'] ??
                                                      '')
                                                  .toString()
                                                  .trim();
                                              return Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    'Original: ${ap['original_product_name'] ?? ''} (${ap['service_category'] ?? ''})',
                                                    style: const TextStyle(
                                                      fontSize: 13,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    'Suggested: ${ap['alternative_product_name'] ?? ''}',
                                                    style: TextStyle(
                                                      fontSize: 13,
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      color: Colors
                                                          .blue.shade900,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    'Date: ${ap['delivery_date'] ?? ''} • Qty: ${ap['quantity'] ?? 1} ${ap['price_unit'] ?? ''}',
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      color:
                                                          Colors.grey.shade700,
                                                    ),
                                                  ),
                                                  Text(
                                                    'Price: ${PriceRevisionsHandler.formatRs((ap['original_price'] as num?) ?? 0)} → ${PriceRevisionsHandler.formatRs((ap['alternative_price'] as num?) ?? 0)} ($diffText)',
                                                    style: TextStyle(
                                                      fontSize: 12.5,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: diff > 0
                                                          ? Colors
                                                              .orange.shade900
                                                          : Colors
                                                              .green.shade800,
                                                    ),
                                                  ),
                                                  if (expl.isNotEmpty) ...[
                                                    const SizedBox(height: 4),
                                                    Text(
                                                      'Note: $expl',
                                                      style: TextStyle(
                                                        fontSize: 12,
                                                        fontStyle:
                                                            FontStyle.italic,
                                                        color: Colors
                                                            .grey.shade700,
                                                      ),
                                                    ),
                                                  ],
                                                  const SizedBox(height: 8),
                                                  if (apStatus == 'Pending')
                                                    Row(
                                                      children: [
                                                        Expanded(
                                                          child: OutlinedButton(
                                                            onPressed: () =>
                                                                _respondToAlternativeProduct(
                                                              ap,
                                                              'reject',
                                                            ),
                                                            style: OutlinedButton
                                                                .styleFrom(
                                                              foregroundColor:
                                                                  Colors.red
                                                                      .shade700,
                                                            ),
                                                            child: const Text(
                                                              'Reject',
                                                            ),
                                                          ),
                                                        ),
                                                        const SizedBox(
                                                          width: 8,
                                                        ),
                                                        Expanded(
                                                          child: ElevatedButton(
                                                            onPressed: () =>
                                                                _respondToAlternativeProduct(
                                                              ap,
                                                              'approve',
                                                            ),
                                                            style: ElevatedButton
                                                                .styleFrom(
                                                              backgroundColor:
                                                                  Colors.green
                                                                      .shade700,
                                                              foregroundColor:
                                                                  Colors.white,
                                                            ),
                                                            child: const Text(
                                                              'Approve',
                                                            ),
                                                          ),
                                                        ),
                                                      ],
                                                    )
                                                  else
                                                    Text(
                                                      'Decision: $apStatus',
                                                      style: TextStyle(
                                                        fontSize: 12.5,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        color: apStatus ==
                                                                'Approved'
                                                            ? Colors
                                                                .green.shade800
                                                            : Colors
                                                                .red.shade700,
                                                      ),
                                                    ),
                                                ],
                                              );
                                            },
                                          )
                                        else if (title ==
                                            'Service Ended by Provider')
                                          Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                (notification['message'] ?? '')
                                                    .toString(),
                                                style: TextStyle(
                                                  fontSize: 13.5,
                                                  color: Colors.grey.shade800,
                                                  height: 1.4,
                                                ),
                                              ),
                                              const SizedBox(height: 10),
                                              SizedBox(
                                                width: double.infinity,
                                                child: OutlinedButton.icon(
                                                  onPressed: () {
                                                    Navigator.of(context).push(
                                                      MaterialPageRoute(
                                                        builder: (_) =>
                                                            const ResidentServices(),
                                                      ),
                                                    );
                                                  },
                                                  icon: const Icon(
                                                    Icons.search,
                                                    size: 18,
                                                  ),
                                                  label: const Text(
                                                    'Find Another Provider',
                                                  ),
                                                  style: OutlinedButton.styleFrom(
                                                    foregroundColor:
                                                        Colors.blue.shade700,
                                                    side: BorderSide(
                                                      color:
                                                          Colors.blue.shade300,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          )
                                        else if (isTermination)
                                          TerminationNotificationBody(
                                            notification: notification,
                                            onRespond: (action) =>
                                                respondToTerminationRequest(
                                              notification,
                                              action,
                                            ),
                                          )
                                        else if (isAlternativeRequest)
                                          _buildAlternativeServiceCard(notification, isRead)
                                        else if (isSharingResponse)
                                          _buildSharingResponseCard(notification, isRead)
                                        else if (isFriendRequest)
                                          _buildFriendRequestCard(notification, isRead)
                                        else if (isArrival)
                                          _buildArrivalCard(notification, isRead)
                                        else if (isServiceNear)
                                          _buildServiceNearCard(notification, isRead)
                                        else if ((type == 'service_completed' ||
                                                rawType == 'ServiceCompleted') &&
                                            notification['request_id'] != null &&
                                            notification['attendance_status'] != null)
                                          _buildDeliveryAttendanceNotificationCard(
                                            notification,
                                          )
                                        else
                                          _buildGeneralCard(notification, isRead),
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

class _ServiceNearDetailsSheet extends StatefulWidget {
  final Map<String, dynamic> initialNotification;
  final int? userId;
  final ResidentNotificationsApiGet? apiGet;

  const _ServiceNearDetailsSheet({
    required this.initialNotification,
    required this.userId,
    required this.apiGet,
  });

  @override
  State<_ServiceNearDetailsSheet> createState() => _ServiceNearDetailsSheetState();
}

class _ServiceNearDetailsSheetState extends State<_ServiceNearDetailsSheet> {
  late Map<String, dynamic> _notification;
  final MapController _mapController = MapController();
  Timer? _refreshTimer;
  bool _isRefreshing = false;
  DateTime? _lastRefreshedAt;
  LatLng? _searchedLocation;
  String? _searchedPlaceTitle;

  @override
  void initState() {
    super.initState();
    _notification = widget.initialNotification;
    if (widget.userId != null) {
      _refreshTimer = Timer.periodic(const Duration(seconds: 8), (_) {
        _refreshLocationPreview();
      });
    }
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _mapController.dispose();
    super.dispose();
  }

  LatLng? _parseLatLng(dynamic raw) {
    if (raw is! Map) return null;
    final lat = double.tryParse(raw['latitude']?.toString() ?? '');
    final lon = double.tryParse(raw['longitude']?.toString() ?? '');
    if (lat == null || lon == null) return null;
    return LatLng(lat, lon);
  }

  int? _computeDistanceMeters(LatLng? home, LatLng? provider) {
    if (home != null && provider != null) {
      return const Distance().as(LengthUnit.Meter, home, provider).round();
    }
    final direct = _notification['distance_meters'];
    if (direct is num) return direct.round();
    if (direct != null) {
      final parsed = int.tryParse(direct.toString());
      if (parsed != null) return parsed;
    }
    final msg = _notification['message']?.toString() ?? '';
    final match = RegExp(r'(\d+)\s*(?:m|meters)\b', caseSensitive: false).firstMatch(msg);
    if (match != null) {
      return int.tryParse(match.group(1)!);
    }
    return null;
  }

  Future<void> _refreshLocationPreview() async {
    final userId = widget.userId;
    if (userId == null || _isRefreshing) return;
    setState(() {
      _isRefreshing = true;
    });
    try {
      final result = await (widget.apiGet ?? ApiService.get)(
        '/api/notifications/$userId',
      );
      final data = result['notifications'];
      if (data is List && mounted) {
        final targetId = _notification['notification_id']?.toString();
        final updated = data.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).where(
          (item) => targetId != null && item['notification_id']?.toString() == targetId,
        );
        if (updated.isNotEmpty) {
          final nextNotif = updated.first;
          setState(() {
            _notification = nextNotif;
            _lastRefreshedAt = AppClockService.instance.now;
          });
          _fitMapCamera();
        }
      }
    } catch (_) {
      // Keep last known preview cleanly if refresh temporarily fails
    } finally {
      if (mounted) {
        setState(() {
          _isRefreshing = false;
        });
      }
    }
  }

  void _fitMapCamera() {
    final home = _parseLatLng(_notification['resident_coordinates']);
    final provider = _parseLatLng(_notification['provider_coordinates']);
    if (home != null && provider != null) {
      final dist = const Distance().as(LengthUnit.Meter, home, provider);
      try {
        if (dist > 15) {
          _mapController.fitCamera(
            CameraFit.bounds(
              bounds: LatLngBounds.fromPoints([home, provider]),
              padding: const EdgeInsets.all(48),
              maxZoom: 17.0,
            ),
          );
        } else {
          _mapController.move(home, 16.5);
        }
      } catch (_) {
        // MapController might not yet be attached
      }
    } else if (home != null || provider != null) {
      try {
        _mapController.move((home ?? provider)!, 16.0);
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = (_notification['title']?.toString().trim().isNotEmpty ?? false)
        ? _notification['title'].toString().trim()
        : 'Service Is Near';
    final message = (_notification['message']?.toString().trim().isNotEmpty ?? false)
        ? _notification['message'].toString().trim()
        : 'Your service provider is near your location.';
    final serviceName = _notification['service_name']?.toString().trim() ?? '';
    final senderName = _notification['sender_name']?.toString().trim() ??
        _notification['sender_user_name']?.toString().trim() ?? '';
    final createdAt = _notification['created_at']?.toString().trim() ?? '';

    final homePoint = _parseLatLng(_notification['resident_coordinates']);
    final providerPoint = _parseLatLng(_notification['provider_coordinates']);
    final distanceMeters = _computeDistanceMeters(homePoint, providerPoint);

    final markers = <Marker>[
      if (homePoint != null)
        Marker(
          point: homePoint,
          width: 90,
          height: 76,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: Colors.blue.shade700,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                  boxShadow: const [
                    BoxShadow(color: Colors.black26, blurRadius: 4),
                  ],
                ),
                child: const Icon(Icons.home, color: Colors.white, size: 18),
              ),
              const SizedBox(height: 2),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text(
                  'Home',
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.black87),
                ),
              ),
            ],
          ),
        ),
      if (providerPoint != null)
        Marker(
          point: providerPoint,
          width: 90,
          height: 76,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: Colors.deepOrange.shade600,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                  boxShadow: const [
                    BoxShadow(color: Colors.black26, blurRadius: 4),
                  ],
                ),
                child: const Icon(Icons.delivery_dining, color: Colors.white, size: 18),
              ),
              const SizedBox(height: 2),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text(
                  'Provider',
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.black87),
                ),
              ),
            ],
          ),
        ),
      if (_searchedLocation != null)
        buildRedSearchPinMarker(
          point: _searchedLocation!,
          label: _searchedPlaceTitle,
        ),
    ];

    final hasAnyCoord = homePoint != null || providerPoint != null || _searchedLocation != null;
    final hasBothCoords = homePoint != null && providerPoint != null;
    final pointsDist = hasBothCoords
        ? const Distance().as(LengthUnit.Meter, homePoint, providerPoint)
        : 0.0;

    return SafeArea(
      child: Container(
        margin: const EdgeInsets.only(top: 48),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                children: [
                  (ApiService.resolveMediaUrl(
                              (_notification['sender_image'] ??
                                      _notification['provider_image'])
                                  ?.toString()) !=
                          null)
                      ? ProfileAvatar(
                          imageUrl: (_notification['sender_image'] ??
                                  _notification['provider_image'])
                              ?.toString(),
                          name: senderName,
                          radius: 20,
                          backgroundColor: Colors.deepOrange.shade50,
                          foregroundColor: Colors.deepOrange.shade600,
                          fallbackIcon: Icons.location_on,
                        )
                      : Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.deepOrange.shade50,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.location_on, color: Colors.deepOrange.shade600, size: 22),
                        ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                            color: Colors.black87,
                          ),
                        ),
                        if (serviceName.isNotEmpty || senderName.isNotEmpty)
                          Text(
                            [serviceName, senderName].where((s) => s.isNotEmpty).join(' • '),
                            style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Refresh location',
                    onPressed: _isRefreshing ? null : _refreshLocationPreview,
                    icon: _isRefreshing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                message,
                style: const TextStyle(fontSize: 14.5, color: Colors.black87, height: 1.35),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.deepOrange.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.deepOrange.shade200),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.near_me, size: 15, color: Colors.deepOrange.shade700),
                        const SizedBox(width: 6),
                        Text(
                          distanceMeters != null
                              ? '$distanceMeters meters away'
                              : 'Distance updating...',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: Colors.deepOrange.shade800,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  if (createdAt.isNotEmpty)
                    Text(
                      _lastRefreshedAt != null ? 'Updated just now' : createdAt,
                      style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              MapSearchBar(
                dense: true,
                hintText: 'Search area, street, landmark on map...',
                onPlaceSelected: (place) {
                  final lat = double.tryParse(place['latitude']?.toString() ?? '');
                  final lon = double.tryParse(place['longitude']?.toString() ?? '');
                  if (lat == null || lon == null) return;
                  final pt = LatLng(lat, lon);
                  setState(() {
                    _searchedLocation = pt;
                    _searchedPlaceTitle = place['name']?.toString() ?? 'Selected Place';
                  });
                  try {
                    _mapController.move(pt, MapSearchService.recommendedZoomForPlace(place));
                  } catch (_) {}
                },
                onClear: () {
                  setState(() {
                    _searchedLocation = null;
                    _searchedPlaceTitle = null;
                  });
                },
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  height: 240,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    border: Border.all(color: Colors.grey.shade300),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: !hasAnyCoord
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.location_off_outlined, size: 40, color: Colors.grey.shade500),
                                const SizedBox(height: 8),
                                Text(
                                  'Live map preview unavailable right now.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Tap refresh to check for updated provider coordinates.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                                ),
                              ],
                            ),
                          ),
                        )
                      : Stack(
                          children: [
                            FlutterMap(
                              mapController: _mapController,
                              options: MapOptions(
                                initialCenter: hasBothCoords && pointsDist <= 15
                                    ? homePoint
                                    : (homePoint ?? providerPoint)!,
                                initialZoom: hasBothCoords && pointsDist <= 15 ? 16.5 : 15.5,
                                minZoom: 4.5,
                                maxZoom: 18.0,
                                initialCameraFit: hasBothCoords && pointsDist > 15
                                    ? CameraFit.bounds(
                                        bounds: LatLngBounds.fromPoints([homePoint, providerPoint]),
                                        padding: const EdgeInsets.all(48),
                                        maxZoom: 17.0,
                                      )
                                    : null,
                                interactionOptions: const InteractionOptions(
                                  flags: InteractiveFlag.pinchZoom | InteractiveFlag.drag,
                                ),
                              ),
                              children: [
                                const OfflineAwareTileLayers(),
                                MarkerLayer(markers: markers),
                              ],
                            ),
                            if (!hasBothCoords)
                              Positioned(
                                bottom: 8,
                                left: 8,
                                right: 8,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.92),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    providerPoint == null
                                        ? 'Provider coordinates temporarily unavailable.'
                                        : 'Home coordinates unavailable; showing provider position.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(fontSize: 11.5, color: Colors.grey.shade800),
                                  ),
                                ),
                              ),
                          ],
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
