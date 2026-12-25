import 'package:flutter/material.dart';

import '../../models/provider_customer_model.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../../widgets/attendance_status_badge.dart';
import '../../widgets/monthly_delivery_history_section.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/rating_dialog.dart';
import '../../widgets/text_input_dialog.dart';
import '../../widgets/user_reputation_sheet.dart';

typedef ProviderServiceDetailsApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

typedef ProviderServiceDetailsApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

class ProviderCustomerServiceDetailsScreen extends StatefulWidget {
  final ProviderCustomerModel customer;
  final CustomerSubscribedServiceModel service;
  final ProviderServiceDetailsApiGet? apiGet;
  final ProviderServiceDetailsApiPost? apiPost;

  const ProviderCustomerServiceDetailsScreen({
    super.key,
    required this.customer,
    required this.service,
    this.apiGet,
    this.apiPost,
  });

  @override
  State<ProviderCustomerServiceDetailsScreen> createState() =>
      _ProviderCustomerServiceDetailsScreenState();
}

class _ProviderCustomerServiceDetailsScreenState
    extends State<ProviderCustomerServiceDetailsScreen> {
  late String _status;
  late String _subscriptionState;
  Map<String, dynamic>? _terminationRequest;
  bool _isSubmitting = false;
  late String _todayAttendanceStatus;
  Map<String, dynamic>? _todayAttendance;
  List<Map<String, dynamic>> _requestAttendances = [];
  bool _isMarkingComplete = false;

  @override
  void initState() {
    super.initState();
    _status = widget.service.status;
    _subscriptionState = widget.service.subscriptionState;
    _todayAttendanceStatus = widget.service.todayAttendanceStatus;
    _todayAttendance = widget.service.todayAttendance != null
        ? Map<String, dynamic>.from(widget.service.todayAttendance!)
        : null;
    _terminationRequest = widget.service.terminationRequest != null
        ? Map<String, dynamic>.from(widget.service.terminationRequest!)
        : null;
    _refreshStatus();
  }

  Future<void> _markDeliveryComplete() async {
    final userId = currentUser?.userId;
    if (userId == null || _isMarkingComplete) return;
    final now = AppClockService.instance.now;
    final deliveryDate = widget.service.todayDate ??
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    setState(() => _isMarkingComplete = true);
    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) =>
              ApiService.post(endpoint, body: body, headers: headers);
      final res = await poster(
        '/api/attendance/provider/complete',
        body: {
          'request_id': widget.service.requestId,
          'delivery_date': deliveryDate,
          'provider_user_id': userId,
        },
        headers: {'x-user-id': '$userId'},
      );
      if (!mounted) return;
      if (res is Map && res['attendance'] is Map) {
        final att = Map<String, dynamic>.from(res['attendance'] as Map);
        setState(() {
          _todayAttendance = att;
          _todayAttendanceStatus =
              att['attendance_status']?.toString() ?? 'Awaiting Resident';
        });
      } else {
        setState(() {
          _todayAttendanceStatus = 'Awaiting Resident';
        });
      }
      _showMessage(
        (res is Map ? res['message']?.toString() : null) ??
            'Marked complete. Awaiting resident confirmation.',
      );
    } catch (e) {
      _showMessage(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _isMarkingComplete = false);
    }
  }

  Future<void> _refreshStatus() async {
    final userId = currentUser?.userId;
    if (userId == null) return;
    final getter = widget.apiGet ??
        (endpoint, {queryParameters, headers}) => ApiService.get(
              endpoint,
              queryParameters: queryParameters,
              headers: headers,
            );
    try {
      final res = await getter(
        '/api/subscriptions/${widget.service.requestId}/termination-status',
        headers: {'x-user-id': '$userId'},
      );
      if (!mounted) return;
      if (res is Map && res['success'] == true) {
        final stateStr = (res['subscription_state'] ?? _subscriptionState).toString();
        final latest = res['latest_request'];
        setState(() {
          _subscriptionState = stateStr;
          if (stateStr == 'Paused' || stateStr == 'Ended') {
            _status = stateStr;
          } else if (stateStr == 'Active') {
            _status = 'Accepted';
          }
          if (latest is Map) {
            _terminationRequest = Map<String, dynamic>.from(latest);
          }
        });
      }
    } catch (_) {
      // Preserve initial card data cleanly when offline/mocked
    }

    try {
      final attRes = await getter(
        '/api/attendance/request/${widget.service.requestId}',
        headers: {'x-user-id': '$userId'},
      );
      if (!mounted) return;
      if (attRes is Map && attRes['attendances'] is List) {
        final list = (attRes['attendances'] as List)
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
        setState(() {
          _requestAttendances = list;
        });
      }
    } catch (_) {
      // Preserve initial card data cleanly when offline/mocked
    }
  }

  void _showMessage(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _openRequestUnsubscribeDialog() async {
    final resultMap = await TextInputDialog.showWithOptionalComment(
      context: context,
      title: 'Request Unsubscribe',
      description:
          'Ending "${widget.service.displayService}" for ${widget.customer.residentName} will pause future deliveries for this service only until approved by the resident.',
      labelText: 'Termination Reason (private)',
      hintText: 'e.g., Service no longer available / Schedule change',
      secondaryLabelText:
          'Written feedback about ${widget.customer.residentName} (optional)',
      secondaryHintText:
          'e.g., Resident was cooperative and communication was good',
      confirmText: 'Submit Request',
      confirmColor: Colors.red.shade600,
      maxLines: 3,
      minLength: 3,
      maxLength: 500,
      autofocus: false,
      fieldKey: const Key('provider_termination_reason_field'),
      confirmKey: const Key('provider_confirm_unsubscribe_button'),
    );
    final reason = resultMap?['reason'];
    final comment = resultMap?['comment'];
    final isPublic = resultMap?['is_public'] != '0';
    if (reason == null || reason.isEmpty || !mounted) return;

    final userId = currentUser?.userId;
    if (userId == null) {
      _showMessage('Provider session not found.');
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) =>
              ApiService.post(endpoint, body: body, headers: headers);
      final res = await poster(
        '/api/subscriptions/${widget.service.requestId}/terminate-request',
        body: {
          'user_id': userId,
          'reason': reason,
          'comment': ?comment,
          'is_public': isPublic,
        },
        headers: {'x-user-id': '$userId'},
      );
      if (!mounted) return;
      final term = res['termination_request'];
      setState(() {
        _subscriptionState = (res['subscription_state'] ?? 'Paused').toString();
        _status = 'Paused';
        if (term is Map) {
          _terminationRequest = Map<String, dynamic>.from(term);
        }
      });
      _showMessage(
        res['message']?.toString() ??
            'Unsubscribe request sent to resident. Deliveries paused.',
      );
    } catch (e) {
      _showMessage(
        'Failed to submit request: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _respondToRequest(int terminationId, String action) async {
    final userId = currentUser?.userId;
    if (userId == null) {
      _showMessage('Provider session not found.');
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) =>
              ApiService.post(endpoint, body: body, headers: headers);
      final res = await poster(
        '/api/subscriptions/termination-requests/$terminationId/respond',
        body: {'user_id': userId, 'action': action},
        headers: {'x-user-id': '$userId'},
      );
      if (!mounted) return;
      final newState = (res['subscription_state'] ??
              (action == 'approve' ? 'Ended' : 'Active'))
          .toString();
      final term = res['termination_request'];
      setState(() {
        _subscriptionState = newState;
        _status = newState == 'Active' ? 'Accepted' : newState;
        if (term is Map) {
          _terminationRequest = Map<String, dynamic>.from(term);
        }
      });
      _showMessage(
        res['message']?.toString() ??
            (action == 'approve'
                ? 'Termination approved; subscription ended.'
                : 'Termination rejected; subscription resumed.'),
      );
    } catch (e) {
      _showMessage(
        'Could not submit response: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  String _displayStatusLabel() {
    final s = _status.trim().toLowerCase();
    if (_subscriptionState == 'Ended' || s == 'ended') return 'Ended';
    if (_subscriptionState == 'Paused' || s == 'paused') return 'Paused';
    if (s == 'accepted' || s == 'active') return 'Active';
    return _status;
  }

  @override
  Widget build(BuildContext context) {
    final statusLabel = _displayStatusLabel();
    final isPaused = statusLabel == 'Paused';
    final isEnded = statusLabel == 'Ended';
    final isActive = statusLabel == 'Active';
    final isExtra = widget.service.requestKind.toLowerCase() == 'extra';

    final termStatus = (_terminationRequest?['status'] ?? '').toString().trim();
    final termId = int.tryParse(
      _terminationRequest?['termination_id']?.toString() ?? '',
    );
    final reason = (_terminationRequest?['reason'] ?? '').toString().trim();
    final initiatorRole =
        (_terminationRequest?['initiator_role'] ?? '').toString().trim().toUpperCase();
    final recipientRole =
        (_terminationRequest?['recipient_role'] ?? '').toString().trim().toUpperCase();
    final pausedDate =
        (_terminationRequest?['paused_from_date'] ?? '').toString().trim();

    final isProviderApprover =
        recipientRole == 'PROVIDER' || initiatorRole == 'RESIDENT';

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text(
          'Subscription Details',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Resident Customer Card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      ProfileAvatar(
                        imageUrl: widget.customer.residentImage,
                        name: widget.customer.residentName,
                        radius: 22,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.customer.residentName,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                            if (widget.customer.residentContact != null &&
                                widget.customer.residentContact!.isNotEmpty)
                              Text(
                                widget.customer.residentContact!,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                          ],
                        ),
                      ),
                      _statusChip(statusLabel),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.location_on, size: 16, color: Colors.redAccent),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          widget.customer.address.formattedAddress,
                          style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Service Schedule & Pricing Details
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.service.displayService,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (widget.service.deliveryDays.isNotEmpty)
                    _infoRow(
                      Icons.calendar_view_week_outlined,
                      'Delivery Days',
                      widget.service.deliveryDays.join(', '),
                    ),
                  if ((widget.service.quantity ?? '').isNotEmpty)
                    _infoRow(
                      Icons.scale_outlined,
                      'Quantity',
                      widget.service.quantity!,
                    ),
                  if ((widget.service.shift ?? '').isNotEmpty)
                    _infoRow(
                      Icons.access_time,
                      'Shift',
                      '${widget.service.shift}${widget.service.fromTime != null ? ' (${widget.service.fromTime} - ${widget.service.toTime ?? ''})' : ''}',
                    ),
                  if (widget.service.servicePrice != null)
                    _infoRow(
                      Icons.payments_outlined,
                      'Rate',
                      'Rs. ${widget.service.servicePrice!.toStringAsFixed(0)}${widget.service.priceUnit != null && widget.service.priceUnit!.isNotEmpty ? ' / ${widget.service.priceUnit}' : ''}',
                    ),
                  if (widget.service.startDate != null)
                    _infoRow(
                      Icons.event_available,
                      'Started On',
                      widget.service.startDate!,
                    ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Today's Delivery Attendance Confirmation Card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Delivery Attendance Confirmation',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                      ),
                      AttendanceStatusBadge(status: _todayAttendanceStatus),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Delivery Date: ${widget.service.todayDate ?? 'Today'}'
                    '${(widget.service.quantity ?? '').isNotEmpty ? ' • Qty: ${widget.service.quantity}' : ''}',
                    style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                  ),
                  if (_todayAttendanceStatus == 'Awaiting Resident') ...[
                    const SizedBox(height: 6),
                    Text(
                      formatRemainingWindow(
                        int.tryParse(
                          (_todayAttendance?['seconds_remaining'] ?? '').toString(),
                        ),
                      ),
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.orange.shade800,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  if (_todayAttendanceStatus == 'Disputed' &&
                      (_todayAttendance?['dispute_reason'] ?? '').toString().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Dispute reason: ${_todayAttendance!['dispute_reason']}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.red.shade700,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                  if (isActive && _todayAttendanceStatus == 'Scheduled') ...[
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        key: Key('details_mark_complete_${widget.service.requestId}'),
                        onPressed: _isMarkingComplete ? null : _markDeliveryComplete,
                        icon: _isMarkingComplete
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.check_circle_outline),
                        label: Text(
                          _isMarkingComplete ? 'Submitting...' : 'Mark Complete',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.green.shade600,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (_requestAttendances.any((a) =>
                      a['attendance_status'] == 'Confirmed' ||
                      a['attendance_status'] == 'Auto-confirmed')) ...[
                    const SizedBox(height: 10),
                    const Text(
                      'Completed Deliveries — Rate Resident',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    ..._requestAttendances
                        .where((a) =>
                            a['attendance_status'] == 'Confirmed' ||
                            a['attendance_status'] == 'Auto-confirmed')
                        .map((att) {
                      final attId = int.tryParse(att['attendance_id']?.toString() ?? '');
                      if (attId == null) return const SizedBox.shrink();
                      final myRating = att['my_rating'] is Map
                          ? Map<String, dynamic>.from(att['my_rating'] as Map)
                          : null;
                      final dDate = (att['delivery_date'] ?? '').toString();
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: OutlinedButton.icon(
                          key: Key('rate_resident_btn_$attId'),
                          onPressed: () async {
                            final saved = await showRatingDialog(
                              context,
                              attendanceId: attId,
                              targetName: widget.service.residentName,
                              targetRoleLabel: 'Resident',
                              existingRating: myRating,
                            );
                            if (saved != null && mounted) {
                              _refreshStatus();
                            }
                          },
                          icon: Icon(
                            myRating != null ? Icons.edit : Icons.star_rate_rounded,
                            color: Colors.amber.shade800,
                            size: 18,
                          ),
                          label: Text(
                            myRating != null
                                ? '$dDate • Edit Rating (★ ${myRating['stars']})'
                                : '$dDate • Rate Resident',
                          ),
                        ),
                      );
                    }),
                  ] else if ((_todayAttendanceStatus == 'Confirmed' ||
                          _todayAttendanceStatus == 'Auto-confirmed') &&
                      _todayAttendance?['attendance_id'] != null) ...[
                    const SizedBox(height: 10),
                    Builder(builder: (context) {
                      final attId = int.parse(
                        _todayAttendance!['attendance_id'].toString(),
                      );
                      final myRating = _todayAttendance?['my_rating'] is Map
                          ? Map<String, dynamic>.from(
                              _todayAttendance!['my_rating'] as Map,
                            )
                          : null;
                      return SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          key: Key('rate_resident_btn_$attId'),
                          onPressed: () async {
                            final saved = await showRatingDialog(
                              context,
                              attendanceId: attId,
                              targetName: widget.service.residentName,
                              targetRoleLabel: 'Resident',
                              existingRating: myRating,
                            );
                            if (saved != null && mounted) {
                              setState(() {
                                _todayAttendance = {
                                  ...(_todayAttendance ?? {}),
                                  'my_rating': saved,
                                };
                              });
                              _refreshStatus();
                            }
                          },
                          icon: Icon(
                            myRating != null ? Icons.edit : Icons.star_rate_rounded,
                            color: Colors.amber.shade800,
                            size: 18,
                          ),
                          label: Text(
                            myRating != null
                                ? 'Edit Resident Rating (★ ${myRating['stars']})'
                                : 'Rate Resident',
                          ),
                        ),
                      );
                    }),
                  ],
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => showUserReputationSheet(
                        context,
                        userId: widget.service.residentId,
                        userName: widget.service.residentName,
                        userImage: widget.service.residentImage,
                        roleLabel: 'Resident',
                        apiGet: widget.apiGet,
                      ),
                      icon: const Icon(Icons.reviews_outlined, size: 17),
                      label: const Text('View Resident Reputation & Feedback'),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),
            MonthlyDeliveryHistorySection(
              requestId: widget.service.requestId,
              fallbackVisits: widget.service.visits,
              apiGet: widget.apiGet,
            ),

            if (!isExtra) ...[
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: isPaused
                        ? Colors.amber.shade300
                        : (isEnded ? Colors.red.shade200 : const Color(0xFFE2E8F0)),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Subscription Termination & Status',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (isPaused || termStatus == 'Pending') ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFFBEB),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFFDE68A)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              initiatorRole == 'RESIDENT'
                                  ? '${widget.customer.residentName} requested to unsubscribe (Pending your approval)'
                                  : 'Unsubscribe Request Pending Resident Approval',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF92400E),
                              ),
                            ),
                            if (reason.isNotEmpty) ...[
                              const SizedBox(height: 5),
                              Text(
                                'Reason: $reason',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: Color(0xFF78350F),
                                ),
                              ),
                            ],
                            if (pausedDate.isNotEmpty) ...[
                              const SizedBox(height: 3),
                              Text(
                                'Paused since: $pausedDate',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFF92400E),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (isProviderApprover && termId != null) ...[
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                key: const Key('provider_reject_termination_button'),
                                onPressed: _isSubmitting
                                    ? null
                                    : () => _respondToRequest(termId, 'reject'),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.green.shade700,
                                  side: BorderSide(color: Colors.green.shade400),
                                  padding: const EdgeInsets.symmetric(vertical: 11),
                                ),
                                child: const Text(
                                  'Reject (Resume)',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: ElevatedButton(
                                key: const Key('provider_approve_termination_button'),
                                onPressed: _isSubmitting
                                    ? null
                                    : () => _respondToRequest(termId, 'approve'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.red.shade600,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(vertical: 11),
                                ),
                                child: const Text(
                                  'Accept & End',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ] else if (isEnded || termStatus == 'Approved') ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFEF2F2),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFFECACA)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Subscription Ended (Approved)',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF991B1B),
                              ),
                            ),
                            if (reason.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                'Reason: $reason',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: Color(0xFF7F1D1D),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ] else ...[
                      if (termStatus == 'Rejected') ...[
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF0FDF4),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: const Color(0xFFBBF7D0)),
                          ),
                          child: Text(
                            reason.isNotEmpty
                                ? 'Last Unsubscribe Request Rejected • Active & Resumed (Reason: $reason)'
                                : 'Last Unsubscribe Request Rejected • Active & Resumed',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF166534),
                            ),
                          ),
                        ),
                      ],
                      if (isActive)
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            key: const Key('provider_request_unsubscribe_button'),
                            onPressed: _isSubmitting
                                ? null
                                : _openRequestUnsubscribeDialog,
                            icon: const Icon(Icons.unsubscribe_outlined, size: 18),
                            label: Text(
                              _isSubmitting
                                  ? 'Submitting...'
                                  : 'Request to Unsubscribe',
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.red.shade700,
                              side: BorderSide(color: Colors.red.shade300),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: Colors.blueGrey.shade500),
          const SizedBox(width: 8),
          SizedBox(
            width: 100,
            child: Text(
              '$label:',
              style: TextStyle(
                fontSize: 13,
                color: Colors.grey.shade700,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: Color(0xFF1E293B),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusChip(String status) {
    Color bg;
    Color fg;
    switch (status.trim().toLowerCase()) {
      case 'active':
      case 'accepted':
      case 'completed':
        bg = const Color(0xFFDCFCE7);
        fg = const Color(0xFF15803D);
        break;
      case 'paused':
      case 'pending':
        bg = const Color(0xFFFEF3C7);
        fg = const Color(0xFFB45309);
        break;
      case 'ended':
        bg = const Color(0xFFF1F5F9);
        fg = const Color(0xFF475569);
        break;
      case 'rejected':
      case 'unable':
      case 'cancelled':
        bg = const Color(0xFFFEE2E2);
        fg = const Color(0xFFB91C1C);
        break;
      default:
        bg = const Color(0xFFE2E8F0);
        fg = const Color(0xFF334155);
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        status,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.bold,
          color: fg,
        ),
      ),
    );
  }
}
