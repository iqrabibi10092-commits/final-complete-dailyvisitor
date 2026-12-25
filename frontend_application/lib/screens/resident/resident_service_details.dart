import 'package:flutter/material.dart';

import '../../local_backend/features/price_revisions_feature.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../../services/service_schedule_helper.dart';
import '../../widgets/attendance_status_badge.dart';
import '../../widgets/delivery_confirmation_card.dart';
import '../../widgets/rating_dialog.dart';
import '../../widgets/monthly_delivery_history_section.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/text_input_dialog.dart';
import 'resident_extra_service.dart';

typedef ResidentServiceDetailsApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

typedef ResidentServiceDetailsApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

class ResidentServiceDetails extends StatefulWidget {
  final String serviceName;
  final Map<String, dynamic>? serviceData;
  final ResidentServiceDetailsApiGet? apiGet;
  final ResidentServiceDetailsApiPost? apiPost;
  final bool showExtraSection;

  const ResidentServiceDetails({
    super.key,
    required this.serviceName,
    this.serviceData,
    this.apiGet,
    this.apiPost,
    this.showExtraSection = true,
  });

  @override
  State<ResidentServiceDetails> createState() => _ResidentServiceDetailsState();
}

class _ResidentServiceDetailsState extends State<ResidentServiceDetails> {
  Map<String, dynamic>? activeService;
  List<Map<String, dynamic>> extraRequestsList = [];
  bool isLoadingExtra = false;
  bool isSubmittingTermination = false;
  bool isTogglingTodayHold = false;
  bool isUpdatingSkipDates = false;
  bool _isTodayVisitStopped = false;
  List<Map<String, dynamic>> _serviceAttendances = [];
  final Set<String> _confirmingAttendanceKeys = <String>{};

  @override
  void initState() {
    super.initState();
    activeService = widget.serviceData;
    _extractExtraRequests(widget.serviceData);
    _extractInitialAttendance(widget.serviceData);
    _refreshParentService();
    _loadServiceAttendances();
  }

  void _extractInitialAttendance(Map<String, dynamic>? data) {
    if (data != null && data['today_attendance'] is Map) {
      _serviceAttendances = [
        Map<String, dynamic>.from(data['today_attendance'] as Map),
      ];
    }
  }

  Future<void> _loadServiceAttendances() async {
    final residentId = currentUser?.userId;
    final reqId = activeService?['request_id'] ??
        activeService?['id'] ??
        widget.serviceData?['request_id'];
    if (residentId == null || reqId == null) return;

    try {
      final getter = widget.apiGet ?? ApiService.get;
      final res = await getter('/api/attendance/resident/$residentId');
      if (!mounted) return;
      final rawList = res is Map ? res['attendances'] : null;
      if (rawList is List) {
        final filtered = rawList
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .where((a) => a['request_id']?.toString() == reqId.toString())
            .toList();
        setState(() {
          _serviceAttendances = filtered;
        });
      }
    } catch (_) {
      // Preserve initial data cleanly when offline/mocked
    }
  }

  Future<void> _respondToServiceAttendance(
    Map<String, dynamic> attendance,
    bool delivered, {
    String? reason,
  }) async {
    final residentId = currentUser?.userId;
    final reqId = attendance['request_id'];
    final deliveryDate =
        (attendance['delivery_date'] ?? attendance['service_date'] ?? '')
            .toString();
    final opKey = '${reqId}_$deliveryDate';
    if (residentId == null ||
        reqId == null ||
        _confirmingAttendanceKeys.contains(opKey)) {
      return;
    }

    setState(() => _confirmingAttendanceKeys.add(opKey));
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final res = await poster(
        '/api/attendance/resident/confirm',
        body: {
          'request_id': reqId,
          'delivery_date': deliveryDate,
          'resident_user_id': residentId,
          'delivered': delivered,
          if (reason != null && reason.isNotEmpty) 'reason': reason,
        },
        headers: {'x-user-id': '$residentId'},
      );
      if (!mounted) return;
      _showMessage(
        (res is Map ? res['message']?.toString() : null) ??
            (delivered ? 'Delivery confirmed.' : 'Not Delivered recorded.'),
      );
      await Future.wait([
        _loadServiceAttendances(),
        _refreshParentService(),
      ]);
    } catch (e) {
      if (!mounted) return;
      _showMessage(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) {
        setState(() => _confirmingAttendanceKeys.remove(opKey));
      }
    }
  }

  void _extractExtraRequests(Map<String, dynamic>? data) {
    if (data == null) {
      if (mounted) setState(() => extraRequestsList = []);
      return;
    }
    final rawExtras = data['extra_requests'];
    if (rawExtras is List) {
      final list = rawExtras
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      if (mounted) {
        setState(() {
          extraRequestsList = list;
        });
      }
    } else {
      if (mounted) {
        setState(() {
          extraRequestsList = [];
        });
      }
    }
  }

  Future<void> _refreshParentService() async {
    final residentId = currentUser?.userId;
    if (residentId == null) return;

    try {
      final getter = widget.apiGet ?? ApiService.get;
      final result = await getter('/api/resident/services/$residentId');
      final services = result['services'];
      if (services is List) {
        final currentReqId = activeService?['request_id'] ??
            activeService?['id'] ??
            widget.serviceData?['request_id'];

        final matching = services.whereType<Map>().firstWhere(
          (s) => s['request_id'] == currentReqId,
          orElse: () => {},
        );

        if (matching.isNotEmpty && mounted) {
          setState(() {
            activeService = Map<String, dynamic>.from(matching);
            _extractExtraRequests(activeService);
          });
        }
      }
    } catch (_) {
      // Keep existing data on network/offline state
    }
  }

  Future<void> openExtraService() async {
    final service = activeService ?? widget.serviceData ?? {};
    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ResidentExtraServiceScreen(
          serviceName: widget.serviceName,
          service: service,
        ),
      ),
    );

    if (result == true || result is Map) {
      await _refreshParentService();
    }
  }

  Future<void> _cancelExtraDate(int requestId, String serviceDate) async {
    final residentId = currentUser?.userId;
    if (residentId == null) {
      _showMessage('User not logged in.');
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Cancel Extra Delivery'),
        content: Text(
          'Are you sure you want to cancel the extra delivery on $serviceDate?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Keep'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Yes, Cancel'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    setState(() => isLoadingExtra = true);
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final result = await poster(
        '/api/resident/requests/$requestId/extra-dates/$serviceDate/cancel',
        body: {'resident_id': residentId},
      );
      _showMessage(
        result['message']?.toString() ?? 'Extra service date cancelled.',
      );
      await _refreshParentService();
    } catch (e) {
      _showMessage('Failed to cancel extra date: $e');
    } finally {
      if (mounted) setState(() => isLoadingExtra = false);
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openUnsubscribeDialog(int requestId) async {
    final resultMap = await TextInputDialog.showWithOptionalComment(
      context: context,
      title: 'Request Unsubscribe',
      description:
          'Submitting this request will immediately pause future deliveries for this subscription while awaiting provider approval.',
      labelText: 'Termination Reason (private)',
      hintText: 'e.g., Moving out / No longer needed',
      secondaryLabelText: 'Written feedback about provider (optional)',
      secondaryHintText: 'Share optional feedback about your experience...',
      confirmText: 'Submit Request',
      confirmColor: Colors.red.shade600,
      maxLines: 3,
      minLength: 3,
      maxLength: 500,
      autofocus: false,
      fieldKey: const Key('termination_reason_field'),
      confirmKey: const Key('confirm_unsubscribe_button'),
    );
    final submittedReason = resultMap?['reason'];
    final submittedComment = resultMap?['comment'];
    final submittedIsPublic = resultMap?['is_public'] != '0';
    if (submittedReason == null || submittedReason.isEmpty || !mounted) return;

    final residentId = currentUser?.userId;
    if (residentId == null) {
      _showMessage('User session not found.');
      return;
    }

    setState(() => isSubmittingTermination = true);
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final result = await poster(
        '/api/subscriptions/$requestId/terminate-request',
        body: {
          'user_id': residentId,
          'reason': submittedReason,
          'comment': ?submittedComment,
          'is_public': submittedIsPublic,
        },
        headers: {'x-user-id': residentId.toString()},
      );
      if (!mounted) return;
      final updatedTerm = result['termination_request'];
      setState(() {
        final next = Map<String, dynamic>.from(
          activeService ?? widget.serviceData ?? {},
        );
        next['status'] = result['subscription_state'] ?? 'Paused';
        next['subscription_state'] = result['subscription_state'] ?? 'Paused';
        next['is_paused'] = true;
        next['is_ended'] = false;
        if (updatedTerm is Map) {
          next['termination_request'] = Map<String, dynamic>.from(updatedTerm);
        }
        activeService = next;
      });
      _showMessage(
        result['message']?.toString() ??
            'Unsubscribe request sent; subscription is now paused.',
      );
      await _refreshParentService();
    } catch (e) {
      _showMessage(
        'Could not submit unsubscribe request: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    } finally {
      if (mounted) setState(() => isSubmittingTermination = false);
    }
  }

  Future<void> _openSkipDatesDialog(int requestId) async {
    final residentId = currentUser?.userId;
    if (residentId == null) {
      _showMessage('User session not found.');
      return;
    }

    final now = AppClockService.instance.now;
    final today = DateTime(now.year, now.month, now.day);
    final selectedDates = <String>{};

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final sorted = selectedDates.toList()..sort();
          return AlertDialog(
            title: const Text('Skip Specific Delivery Dates'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Select one or more calendar dates to skip. Your regular subscription remains active and will not skip future weeks automatically.',
                    style: TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: ctx,
                        initialDate: today,
                        firstDate: today,
                        lastDate: today.add(const Duration(days: 365)),
                      );
                      if (picked != null) {
                        final iso =
                            '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
                        setDialogState(() {
                          selectedDates.add(iso);
                        });
                      }
                    },
                    icon: const Icon(Icons.add_circle_outline, size: 18),
                    label: const Text('Add Calendar Date'),
                  ),
                  if (sorted.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    const Text(
                      'Selected dates to skip:',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: sorted
                          .map(
                            (d) => Chip(
                              label: Text(d, style: const TextStyle(fontSize: 12)),
                              deleteIcon: const Icon(Icons.close, size: 15),
                              onDeleted: () {
                                setDialogState(() => selectedDates.remove(d));
                              },
                            ),
                          )
                          .toList(),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: sorted.isEmpty ? null : () => Navigator.pop(ctx, true),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.orange.shade700),
                child: const Text('Confirm Skip', style: TextStyle(color: Colors.white)),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed != true || selectedDates.isEmpty) return;

    setState(() => isUpdatingSkipDates = true);
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final res = await poster(
        '/api/resident/requests/$requestId/skip-dates',
        body: {
          'resident_id': residentId,
          'dates': selectedDates.toList()..sort(),
        },
        headers: {'x-user-id': residentId.toString()},
      );
      if (!mounted) return;
      if (res is Map && res['success'] == true) {
        final updatedCancelled = res['cancelled_dates'];
        if (updatedCancelled is List && activeService != null) {
          activeService!['cancelled_dates'] = List<dynamic>.from(updatedCancelled);
        }
        _showMessage('Selected delivery date(s) skipped. Provider has been notified.');
        await _refreshParentService();
      } else {
        _showMessage((res is Map ? res['message'] : null)?.toString() ?? 'Could not skip dates.');
      }
    } catch (e) {
      _showMessage(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => isUpdatingSkipDates = false);
    }
  }

  Future<void> _openResumeSkippedDatesDialog(
    int requestId,
    List<String> skippedDates,
  ) async {
    final residentId = currentUser?.userId;
    if (residentId == null) {
      _showMessage('User session not found.');
      return;
    }

    final toResume = <String>{};
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return AlertDialog(
            title: const Text('Resume Skipped Dates'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Select the skipped date(s) you want to resume. Unselected dates will stay skipped.',
                    style: TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 8),
                  ...skippedDates.map(
                    (d) => CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(d),
                      value: toResume.contains(d),
                      onChanged: (checked) {
                        setDialogState(() {
                          if (checked == true) {
                            toResume.add(d);
                          } else {
                            toResume.remove(d);
                          }
                        });
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: toResume.isEmpty ? null : () => Navigator.pop(ctx, true),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.blue.shade700),
                child: const Text('Resume Selected', style: TextStyle(color: Colors.white)),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed != true || toResume.isEmpty) return;

    setState(() => isUpdatingSkipDates = true);
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final res = await poster(
        '/api/resident/requests/$requestId/resume-dates',
        body: {
          'resident_id': residentId,
          'dates': toResume.toList()..sort(),
        },
        headers: {'x-user-id': residentId.toString()},
      );
      if (!mounted) return;
      if (res is Map && res['success'] == true) {
        final updatedCancelled = res['cancelled_dates'];
        if (updatedCancelled is List && activeService != null) {
          activeService!['cancelled_dates'] = List<dynamic>.from(updatedCancelled);
        }
        _showMessage('Selected delivery date(s) resumed. Provider has been notified.');
        await _refreshParentService();
      } else {
        _showMessage((res is Map ? res['message'] : null)?.toString() ?? 'Could not resume dates.');
      }
    } catch (e) {
      _showMessage(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => isUpdatingSkipDates = false);
    }
  }

  Future<void> _toggleTodayVisitHold(int requestId) async {
    final residentId = currentUser?.userId;
    if (residentId == null) {
      _showMessage('User session not found.');
      return;
    }
    final now = AppClockService.instance.now;
    final todayStr =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    String? reason;
    if (!_isTodayVisitStopped) {
      reason = await TextInputDialog.show(
        context: context,
        title: "Hold / Stop Today's Delivery",
        description:
            'Let your provider know why you are away for a few hours so they can serve other customers meanwhile.',
        hintText: 'e.g., Out for 2 hours, back by 10 AM',
        confirmText: 'Stop Delivery',
        confirmColor: Colors.orange,
        maxLines: 3,
      );
      if (reason == null || reason.trim().isEmpty) return;
    }

    setState(() => isTogglingTodayHold = true);
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final nextStatus = _isTodayVisitStopped ? 'Pending' : 'Stopped';
      await poster(
        '/api/visits/requests/$requestId/dates/$todayStr/status',
        body: {
          'resident_user_id': residentId,
          'initiated_by': 'RESIDENT',
          'status': nextStatus,
          if (reason != null) 'reason': reason.trim(),
        },
      );
      if (!mounted) return;
      setState(() {
        _isTodayVisitStopped = !_isTodayVisitStopped;
      });
      _showMessage(
        _isTodayVisitStopped
            ? "Today's delivery held. Provider has been notified."
            : "Today's delivery resumed. Provider has been notified.",
      );
      await _refreshParentService();
    } catch (e) {
      _showMessage('Could not update visit hold: $e');
    } finally {
      if (mounted) setState(() => isTogglingTodayHold = false);
    }
  }

  Future<void> _respondToTermination(int terminationId, String action) async {
    final residentId = currentUser?.userId;
    if (residentId == null) {
      _showMessage('User session not found.');
      return;
    }

    setState(() => isSubmittingTermination = true);
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final result = await poster(
        '/api/subscriptions/termination-requests/$terminationId/respond',
        body: {'user_id': residentId, 'action': action},
        headers: {'x-user-id': residentId.toString()},
      );
      if (!mounted) return;
      final newState = (result['subscription_state'] ??
              (action == 'approve' ? 'Ended' : 'Active'))
          .toString();
      final updatedTerm = result['termination_request'];
      setState(() {
        final next = Map<String, dynamic>.from(
          activeService ?? widget.serviceData ?? {},
        );
        next['status'] = newState == 'Active' ? 'Accepted' : newState;
        next['subscription_state'] = newState;
        next['is_paused'] = newState == 'Paused';
        next['is_ended'] = newState == 'Ended';
        if (updatedTerm is Map) {
          next['termination_request'] = Map<String, dynamic>.from(updatedTerm);
        }
        activeService = next;
      });
      _showMessage(
        result['message']?.toString() ??
            (action == 'approve'
                ? 'Termination approved. Subscription ended.'
                : 'Termination rejected. Subscription resumed.'),
      );
      await _refreshParentService();
    } catch (e) {
      _showMessage(
        'Could not process response: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    } finally {
      if (mounted) setState(() => isSubmittingTermination = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = activeService ?? widget.serviceData;
    final subserviceName =
        service?['subservice_name']?.toString() ?? widget.serviceName;
    final serviceCategory =
        service?['service_name']?.toString() ?? widget.serviceName;
    final providerName =
        service?['provider_name']?.toString() ?? 'Provider';
    final providerContact =
        service?['provider_contact']?.toString() ?? '';
    final status =
        ServiceScheduleHelper.normalizeStatus(service?['status'] ?? 'Active');
    final rawEffectivePrice =
        num.tryParse((service?['service_price'] ?? service?['unit_price'] ?? 0).toString()) ?? 0;
    final price = rawEffectivePrice == rawEffectivePrice.roundToDouble()
        ? rawEffectivePrice.round().toString()
        : rawEffectivePrice.toStringAsFixed(2);
    final upcomingRev = service?['upcoming_price_revision'] is Map
        ? Map<String, dynamic>.from(service!['upcoming_price_revision'] as Map)
        : null;
    final subscribedPriceNum =
        num.tryParse((service?['subscribed_price'] ?? 0).toString()) ?? 0;
    final latestAppliedRev = service?['latest_applied_revision'] is Map
        ? Map<String, dynamic>.from(service!['latest_applied_revision'] as Map)
        : null;
    final previousPriceNum = latestAppliedRev != null
        ? (num.tryParse((latestAppliedRev['previous_price'] ?? 0).toString()) ?? 0)
        : subscribedPriceNum;
    final unit = service?['price_unit'] ?? service?['unit'] ?? 'unit';
    final repeatType = service?['repeat_type']?.toString() ?? 'Weekly';
    final serviceType = service?['service_type']?.toString() ?? 'Regular';

    final schedule =
        ServiceScheduleHelper.decodeSchedule(service?['schedule']);
    final timeWindow =
        ServiceScheduleHelper.formatTimeWindow(service ?? {});
    final shiftDisplay =
        ServiceScheduleHelper.getDeliveryShifts(service ?? {});
    final fullAddress = (service?['address'] ?? '').toString().trim();
    final startDateRaw = (service?['start_date'] ?? '').toString().trim();
    final startDateFormatted =
        startDateRaw.length >= 10 ? startDateRaw.substring(0, 10) : startDateRaw;
    final requestIdInt =
        int.tryParse((service?['request_id'] ?? '').toString());
    final nextDate = service != null
        ? ServiceScheduleHelper.getNextOccurrence(service)
        : null;

    final themeColor =
        ServiceScheduleHelper.getServiceColor(serviceCategory);
    final iconData = ServiceScheduleHelper.getServiceIcon(serviceCategory);

    return Scaffold(
      backgroundColor: const Color(0xFFF7F9FC),
      appBar: AppBar(
        title: const Text(
          'Service Details',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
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
            // Service Header Card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFE2E8F0)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.03),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          color: themeColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(iconData, color: themeColor, size: 28),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              subserviceName,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF1E293B),
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              serviceCategory,
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.grey.shade600,
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      _buildStatusBadge(status),
                    ],
                  ),
                  const SizedBox(height: 14),
                  // Provider Clean Tile
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    child: Row(
                      children: [
                        ProfileAvatar(
                          imageUrl: service?['provider_image']?.toString(),
                          name: providerName,
                          radius: 18,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                providerName,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF0F172A),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (providerContact.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.phone_outlined,
                                        size: 12,
                                        color: Colors.grey.shade600,
                                      ),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: Text(
                                          providerContact,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Colors.grey.shade600,
                                            fontWeight: FontWeight.w500,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 18),

            if (_serviceAttendances.isNotEmpty) ...[
              const Text(
                'Delivery Attendance & Confirmation',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 10),
              ..._serviceAttendances.map((att) {
                final key = '${att['request_id']}_${att['delivery_date']}';
                final attStatus = (att['attendance_status'] ?? '').toString();
                final attId = int.tryParse(att['attendance_id']?.toString() ?? '');
                final canRate = attId != null &&
                    (attStatus == 'Confirmed' || attStatus == 'Auto-confirmed');
                final myRating = att['my_rating'] is Map
                    ? Map<String, dynamic>.from(att['my_rating'] as Map)
                    : null;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DeliveryConfirmationCard(
                      attendance: att,
                      isBusy: _confirmingAttendanceKeys.contains(key),
                      onRespond: (delivered, {reason}) =>
                          _respondToServiceAttendance(
                        att,
                        delivered,
                        reason: reason,
                      ),
                    ),
                    if (canRate)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: OutlinedButton.icon(
                          key: Key('rate_provider_btn_$attId'),
                          onPressed: () async {
                            final saved = await showRatingDialog(
                              context,
                              attendanceId: attId,
                              targetName:
                                  att['provider_name']?.toString() ?? 'Provider',
                              targetRoleLabel: 'Provider',
                              existingRating: myRating,
                            );
                            if (saved != null && mounted) {
                              _loadServiceAttendances();
                            }
                          },
                          icon: Icon(
                            myRating != null ? Icons.edit : Icons.star_rate_rounded,
                            color: Colors.amber.shade800,
                            size: 18,
                          ),
                          label: Text(
                            myRating != null
                                ? 'Edit Rating (★ ${myRating['stars']})'
                                : 'Rate Provider',
                          ),
                        ),
                      ),
                  ],
                );
              }),
              const SizedBox(height: 14),
            ],

            // Subscription & Schedule Details Section
            const Text(
              'Subscription Details',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
                color: Color(0xFF0F172A),
              ),
            ),
            const SizedBox(height: 10),

            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFE2E8F0)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.03),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _detailRow(
                    icon: Icons.repeat_rounded,
                    label: 'Frequency',
                    value: '$repeatType ($serviceType)',
                  ),
                  const SizedBox(height: 12),
                  _detailRow(
                    icon: Icons.access_time_rounded,
                    label: 'Time / Shift',
                    value: shiftDisplay.isNotEmpty &&
                            !timeWindow.toLowerCase().contains(shiftDisplay.toLowerCase())
                        ? '$shiftDisplay ($timeWindow)'
                        : timeWindow,
                  ),
                  const SizedBox(height: 12),
                  _detailRow(
                    icon: Icons.payments_outlined,
                    label: 'Current Price',
                    value: '${PriceRevisionsHandler.formatRs(rawEffectivePrice)} / $unit',
                  ),
                  if (previousPriceNum > 0 &&
                      (previousPriceNum - rawEffectivePrice).abs() > 0.001) ...[
                    const SizedBox(height: 6),
                    _detailRow(
                      icon: Icons.history,
                      label: 'Previous Price',
                      value: '${PriceRevisionsHandler.formatRs(previousPriceNum)} / $unit',
                    ),
                  ],
                  if (upcomingRev != null) ...[
                    const SizedBox(height: 6),
                    _detailRow(
                      icon: Icons.local_offer_outlined,
                      label: 'Upcoming Price',
                      value:
                          '${PriceRevisionsHandler.formatRs((upcomingRev['new_price'] as num?) ?? 0)} / $unit (from ${PriceRevisionsHandler.formatReadableDate((upcomingRev['effective_date'] ?? '').toString())})',
                    ),
                  ],
                  if (fullAddress.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _detailRow(
                      icon: Icons.location_on_outlined,
                      label: 'Delivery Address',
                      value: fullAddress,
                    ),
                  ],
                  if (requestIdInt != null || startDateFormatted.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _detailRow(
                      icon: Icons.confirmation_number_outlined,
                      label: 'Subscription Info',
                      value: [
                        if (requestIdInt != null) 'ID #$requestIdInt',
                        if (startDateFormatted.isNotEmpty) 'Started $startDateFormatted',
                      ].join(' • '),
                    ),
                  ],
                  if (nextDate != null) ...[
                    const SizedBox(height: 12),
                    _detailRow(
                      icon: Icons.event_available_rounded,
                      label: 'Next Delivery',
                      value:
                          '${ServiceScheduleHelper.dayNames[nextDate.weekday - 1]}, ${nextDate.year}-${nextDate.month.toString().padLeft(2, '0')}-${nextDate.day.toString().padLeft(2, '0')}',
                      valueColor: Colors.blue.shade700,
                    ),
                  ],
                  if (schedule.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 14),
                      child: Divider(height: 1, color: Color(0xFFE2E8F0)),
                    ),
                    const Text(
                      'Delivery Days & Quantities',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF334155),
                      ),
                    ),
                    const SizedBox(height: 10),
                    ...schedule.map((day) {
                      final dayTitle = (day['day_title'] ?? '').toString();
                      final shifts = ServiceScheduleHelper.formatShifts(day);
                      final qty = day['quantity']?.toString();
                      final qtyText =
                          (qty != null && qty.isNotEmpty) ? '$qty $unit' : '';

                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            // Day badge
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.blue.shade50,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: Colors.blue.shade100,
                                ),
                              ),
                              child: Text(
                                dayTitle,
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                  color: Colors.blue.shade800,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),

                            // Shift / delivery window
                            Expanded(
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.access_time_rounded,
                                    size: 14,
                                    color: Colors.blueGrey.shade400,
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: Text(
                                      shifts.isNotEmpty ? shifts : 'General',
                                      style: TextStyle(
                                        color: Colors.blueGrey.shade700,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),

                            // Quantity badge
                            if (qtyText.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFDCFCE7),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: const Color(0xFF86EFAC),
                                  ),
                                ),
                                child: Text(
                                  qtyText,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 11,
                                    color: Color(0xFF15803D),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    }),
                  ] else ...[
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 14),
                      child: Divider(height: 1, color: Color(0xFFE2E8F0)),
                    ),
                    _detailRow(
                      icon: Icons.calendar_today_outlined,
                      label: 'Delivery Days',
                      value: repeatType.toLowerCase() == 'daily'
                          ? 'Every day (Monday - Sunday)'
                          : 'All scheduled days',
                    ),
                    const SizedBox(height: 12),
                    _detailRow(
                      icon: Icons.scale_outlined,
                      label: 'Quantity',
                      value: (service?['quantity'] != null &&
                              service!['quantity'].toString().isNotEmpty)
                          ? '${service['quantity']} $unit'
                          : '1 $unit',
                    ),
                  ],
                ],
              ),
            ),

            if (widget.showExtraSection) ...[
              const SizedBox(height: 22),

              // Extra Service Section (kept for Dashboard / Shift Deliveries; hidden when opened from My Services)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Extra Service',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                  if (extraRequestsList.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.orange.shade200),
                      ),
                      child: Text(
                        '${extraRequestsList.length} Saved Request${extraRequestsList.length == 1 ? '' : 's'}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: Colors.orange.shade800,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Need something extra? Request an extra delivery.',
                style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
              ),
              const SizedBox(height: 12),

              // Display all saved Extra Requests
              if (extraRequestsList.isNotEmpty) ...[
                ...extraRequestsList.map((extra) => _buildExtraRequestCard(extra, price, unit)),
                const SizedBox(height: 4),
              ],

              // Request Extra Service Button (disabled if subscription is Paused or Ended)
              if (status != 'Paused' && status != 'Ended')
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton.icon(
                    onPressed: openExtraService,
                    icon: const Icon(
                      Icons.add_circle_outline,
                      color: Colors.white,
                      size: 18,
                    ),
                    label: Text(
                      extraRequestsList.isEmpty
                          ? 'Request Extra Service'
                          : 'Request Another Extra Service',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blue.shade600,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      elevation: 1,
                    ),
                  ),
                ),
            ],

            if (requestIdInt != null) ...[
              const SizedBox(height: 22),
              MonthlyDeliveryHistorySection(
                requestId: requestIdInt,
                fallbackVisits: (service?['visits'] as List? ?? [])
                    .whereType<Map>()
                    .map((e) => Map<String, dynamic>.from(e))
                    .toList(),
                apiGet: widget.apiGet,
              ),
            ],

            if (!(service?['is_shared_service'] == true ||
                    service?['request_kind']?.toString().toLowerCase() == 'shared') &&
                service?['request_id'] != null) ...[
              const SizedBox(height: 24),
              _buildTerminationSection(service ?? {}, status),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildExtraRequestCard(
    Map<String, dynamic> extra,
    String parentPrice,
    String unit,
  ) {
    final extraId = extra['request_id'];
    final extraStatus =
        ServiceScheduleHelper.normalizeStatus(extra['status'] ?? 'Pending');
    final extraDetails = (extra['extra_details'] ?? '').toString().trim();
    final rawDates = (extra['all_selected_dates'] is List &&
            (extra['all_selected_dates'] as List).isNotEmpty)
        ? extra['all_selected_dates']
        : extra['selected_dates'];
    final cancelledDates = (extra['cancelled_dates'] as List? ?? [])
        .map((e) => e.toString())
        .toSet();

    final List<Map<String, dynamic>> parsedDates = [];
    if (rawDates is List) {
      for (final d in rawDates) {
        if (d is Map) {
          parsedDates.add({
            'date': d['date']?.toString() ?? '',
            'quantity': d['quantity']?.toString() ?? '1',
          });
        } else if (d != null) {
          parsedDates.add({
            'date': d.toString(),
            'quantity': '1',
          });
        }
      }
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.orange.shade50.withValues(alpha: 0.5),
        border: Border.all(color: Colors.orange.shade300),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.pending_actions_rounded,
                color: Colors.orange,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  extraId != null
                      ? 'Extra Request #$extraId'
                      : 'Extra Service Request',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF9A3412),
                  ),
                ),
              ),
              _buildStatusBadge(extraStatus),
            ],
          ),
          if (extraDetails.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Notes: $extraDetails',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade800),
            ),
          ],
          const SizedBox(height: 10),
          const Text(
            'Requested Delivery Dates:',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: Color(0xFF7C2D12),
            ),
          ),
          const SizedBox(height: 6),
          if (parsedDates.isEmpty)
            Text(
              'No specific dates recorded.',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: parsedDates.map((item) {
                final dateStr = item['date'] ?? '';
                final qty = item['quantity'] ?? '1';
                final isCancelled = cancelledDates.contains(dateStr);

                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: isCancelled ? Colors.red.shade50 : Colors.white,
                    border: Border.all(
                      color: isCancelled
                          ? Colors.red.shade300
                          : Colors.orange.shade200,
                    ),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isCancelled
                            ? Icons.cancel_outlined
                            : Icons.calendar_today_rounded,
                        size: 13,
                        color: isCancelled ? Colors.red : Colors.orange.shade800,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '${_formatDateWithWeekday(dateStr)} ($qty $unit)',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          decoration: isCancelled
                              ? TextDecoration.lineThrough
                              : null,
                          color: isCancelled
                              ? Colors.red.shade700
                              : const Color(0xFF0F172A),
                        ),
                      ),
                      if (!isCancelled &&
                          extraId is int &&
                          (extraStatus == 'Pending' ||
                              extraStatus == 'Active' ||
                              extraStatus == 'Accepted')) ...[
                        const SizedBox(width: 4),
                        InkWell(
                          onTap: () => _cancelExtraDate(extraId, dateStr),
                          child: const Padding(
                            padding: EdgeInsets.all(2.0),
                            child: Icon(
                              Icons.close_rounded,
                              size: 14,
                              color: Colors.red,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              }).toList(),
            ),
          const SizedBox(height: 8),
          Text(
            'Rate: Rs. $parentPrice / $unit',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: Colors.grey.shade700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _detailRow({
    required IconData icon,
    required String label,
    required String value,
    Color? valueColor,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 17, color: Colors.blueGrey.shade400),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 110,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              color: Colors.blueGrey.shade600,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.bold,
              color: valueColor ?? const Color(0xFF1E293B),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTerminationSection(
    Map<String, dynamic> service,
    String normalizedStatus,
  ) {
    final requestId = int.tryParse(service['request_id']?.toString() ?? '');
    if (requestId == null) return const SizedBox.shrink();

    final termReq = service['termination_request'] is Map
        ? Map<String, dynamic>.from(service['termination_request'] as Map)
        : null;
    final termStatus = (termReq?['status'] ?? '').toString().trim();
    final termId = int.tryParse(termReq?['termination_id']?.toString() ?? '');
    final reason = (termReq?['reason'] ?? '').toString().trim();
    final initiatorRole = (termReq?['initiator_role'] ?? '').toString().trim().toUpperCase();
    final recipientRole = (termReq?['recipient_role'] ?? '').toString().trim().toUpperCase();
    final initiatorName = (termReq?['initiator_name'] ?? '').toString().trim();
    final pausedDate = (termReq?['paused_from_date'] ?? '').toString().trim();

    final isPaused = normalizedStatus == 'Paused' || termStatus == 'Pending';
    final isEnded = normalizedStatus == 'Ended' || termStatus == 'Approved';
    final isResidentApprover =
        recipientRole == 'RESIDENT' || initiatorRole == 'PROVIDER';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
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
            'Subscription Status & Termination',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: Color(0xFF0F172A),
            ),
          ),
          const SizedBox(height: 10),
          if (isPaused) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFFFBEB),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFFDE68A)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.pause_circle_filled,
                          color: Color(0xFFB45309), size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          initiatorRole == 'PROVIDER'
                              ? '${initiatorName.isNotEmpty ? initiatorName : 'Provider'} requested to end this subscription'
                              : 'Unsubscribe Request Pending Provider Approval',
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF92400E),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Status: Pending • Future deliveries are paused.',
                    style: TextStyle(fontSize: 12.5, color: Color(0xFF78350F)),
                  ),
                  if (reason.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Reason: $reason',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF78350F),
                      ),
                    ),
                  ],
                  if (pausedDate.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Paused since: $pausedDate',
                      style: const TextStyle(fontSize: 12, color: Color(0xFF92400E)),
                    ),
                  ],
                ],
              ),
            ),
            if (isResidentApprover && termId != null) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const Key('resident_reject_termination_button'),
                      onPressed: isSubmittingTermination
                          ? null
                          : () => _respondToTermination(termId, 'reject'),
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
                      key: const Key('resident_approve_termination_button'),
                      onPressed: isSubmittingTermination
                          ? null
                          : () => _respondToTermination(termId, 'approve'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red.shade600,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 11),
                      ),
                      child: const Text(
                        'Approve End',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ] else if (isEnded) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFFECACA)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.stop_circle, color: Color(0xFFB91C1C), size: 20),
                      SizedBox(width: 8),
                      Text(
                        'Subscription Ended (Approved)',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF991B1B),
                        ),
                      ),
                    ],
                  ),
                  if (reason.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Reason: $reason',
                      style: const TextStyle(fontSize: 12.5, color: Color(0xFF7F1D1D)),
                    ),
                  ],
                  const SizedBox(height: 4),
                  const Text(
                    'Future deliveries are stopped. Historical delivery records remain preserved.',
                    style: TextStyle(fontSize: 12, color: Color(0xFF7F1D1D)),
                  ),
                ],
              ),
            ),
          ] else ...[
            if (termStatus == 'Rejected') ...[
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF0FDF4),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFBBF7D0)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.play_circle_filled,
                            color: Color(0xFF15803D), size: 18),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Last Termination Request Rejected • Resumed Active',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF166534),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (reason.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Reason given: $reason',
                        style: const TextStyle(fontSize: 12, color: Color(0xFF166534)),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            if (normalizedStatus == 'Active') ...[
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: isTogglingTodayHold
                      ? null
                      : () => _toggleTodayVisitHold(requestId),
                  icon: isTogglingTodayHold
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          _isTodayVisitStopped
                              ? Icons.play_arrow_rounded
                              : Icons.pause_circle_outline,
                          size: 18,
                        ),
                  label: Text(
                    isTogglingTodayHold
                        ? 'Updating...'
                        : (_isTodayVisitStopped
                            ? "Resume Today's Visit"
                            : "Hold / Stop Today's Visit"),
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _isTodayVisitStopped
                        ? Colors.blue.shade700
                        : Colors.orange.shade800,
                    side: BorderSide(
                      color: _isTodayVisitStopped
                          ? Colors.blue.shade300
                          : Colors.orange.shade300,
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              if ((activeService?['request_kind'] ?? '')
                          .toString()
                          .toLowerCase() !=
                      'extra' &&
                  (activeService?['repeat_type'] ?? 'Weekly')
                          .toString()
                          .toLowerCase() !=
                      'one-time') ...[
                Builder(
                  builder: (context) {
                    final skippedDates = (activeService?['cancelled_dates'] is List)
                        ? (activeService!['cancelled_dates'] as List)
                            .map((d) => d.toString().trim())
                            .where((d) => d.isNotEmpty)
                            .toSet()
                            .toList()
                        : <String>[];
                    skippedDates.sort();
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('resident_skip_dates_button'),
                          onPressed: isUpdatingSkipDates
                              ? null
                              : () => _openSkipDatesDialog(requestId),
                          icon: const Icon(Icons.event_busy_outlined, size: 18),
                          label: const Text(
                            'Skip Specific Dates',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.orange.shade800,
                            side: BorderSide(color: Colors.orange.shade300),
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                        if (skippedDates.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            key: const Key('resident_resume_dates_button'),
                            onPressed: isUpdatingSkipDates
                                ? null
                                : () => _openResumeSkippedDatesDialog(
                                      requestId,
                                      skippedDates,
                                    ),
                            icon: const Icon(Icons.event_available_outlined, size: 18),
                            label: Text(
                              'Resume Skipped Dates (${skippedDates.length})',
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.blue.shade700,
                              side: BorderSide(color: Colors.blue.shade300),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                      ],
                    );
                  },
                ),
              ],
              Text(
                'Need to stop this service? Request unsubscribe; future deliveries pause immediately until approved.',
                style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const Key('resident_request_unsubscribe_button'),
                  onPressed: isSubmittingTermination
                      ? null
                      : () => _openUnsubscribeDialog(requestId),
                  icon: isSubmittingTermination
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.unsubscribe_outlined, size: 18),
                  label: Text(
                    isSubmittingTermination
                        ? 'Submitting...'
                        : 'Request to Unsubscribe',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red.shade700,
                    side: BorderSide(color: Colors.red.shade300),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildStatusBadge(String status) {
    Color bg;
    Color text;
    Color border;
    if (status == 'Active' || status == 'Accepted' || status == 'Completed') {
      bg = const Color(0xFFDCFCE7);
      text = const Color(0xFF15803D);
      border = const Color(0xFF86EFAC);
    } else if (status == 'Paused') {
      bg = const Color(0xFFFEF3C7);
      text = const Color(0xFFB45309);
      border = const Color(0xFFFDE68A);
    } else if (status == 'Ended') {
      bg = const Color(0xFFF1F5F9);
      text = const Color(0xFF475569);
      border = const Color(0xFFCBD5E1);
    } else if (status == 'Rejected' || status == 'Cancelled' || status == 'Unable') {
      bg = const Color(0xFFFEE2E2);
      text = const Color(0xFFB91C1C);
      border = const Color(0xFFFCA5A5);
    } else {
      bg = const Color(0xFFFEF3C7);
      text = const Color(0xFFB45309);
      border = const Color(0xFFFDE68A);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      child: Text(
        status,
        style: TextStyle(
          color: text,
          fontSize: 12,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  String _formatDateWithWeekday(String dateStr) {
    try {
      final dt = DateTime.parse(dateStr);
      final dayName = ServiceScheduleHelper.dayNames[dt.weekday - 1];
      return '$dayName, $dateStr';
    } catch (_) {
      return dateStr;
    }
  }
}
