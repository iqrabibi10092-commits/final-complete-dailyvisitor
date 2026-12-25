import 'package:flutter/material.dart';

import '../../models/provider_visit_model.dart';
import '../../widgets/attendance_status_badge.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/rating_dialog.dart';
import 'provider_visit_details.dart';

class ProviderVisitCard extends StatelessWidget {
  final ProviderVisitModel visit;
  final VoidCallback? onTap;
  final VoidCallback? onStartVisit;
  final VoidCallback? onStop;
  final VoidCallback? onResume;
  final VoidCallback? onUnable;
  final VoidCallback? onArrived;
  final VoidCallback? onComplete;
  final VoidCallback? onTakeBack;
  final VoidCallback? onNeither;
  final VoidCallback? onArrangeAlternative;
  final VoidCallback? onRateResident;
  final bool canStart;
  final String? cantStartReason;

  const ProviderVisitCard({
    super.key,
    required this.visit,
    this.onTap,
    this.onStartVisit,
    this.onStop,
    this.onResume,
    this.onUnable,
    this.onArrived,
    this.onComplete,
    this.onTakeBack,
    this.onNeither,
    this.onArrangeAlternative,
    this.onRateResident,
    this.canStart = true,
    this.cantStartReason,
  });

  /// Consistent delivery time label/format shared across all delivery cards.
  /// Example: `Delivery Time: 18:00 - 19:00 (Evening)`
  static String formatDeliveryTime(ProviderVisitModel visit) {
    final start = visit.time.trim();
    final end = (visit.toTime ?? '').trim();
    final timeRange = (end.isNotEmpty && end != start)
        ? '$start - $end'
        : start;
    final slot = (visit.shift ?? '').trim();
    if (timeRange.isEmpty) return '';
    return slot.isNotEmpty
        ? 'Delivery Time: $timeRange ($slot)'
        : 'Delivery Time: $timeRange';
  }

  void _defaultOnTap(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ProviderVisitDetails(
          clientName: visit.clientName,
          time: visit.time,
          deliveryWindow: visit.deliveryWindowDisplay,
          date: visit.date,
          quantity: visit.quantity,
          distance: visit.distanceDisplay ??
              (visit.distanceKm != null
                  ? '${visit.distanceKm} km away'
                  : 'Location unconfigured'),
          service: visit.service,
          status: visit.status,
          reason: visit.reason,
          destinationAddress: visit.destinationAddress,
          residentMessage: visit.residentMessage,
          area: visit.area,
          city: visit.city,
          houseName: visit.houseName,
          destinationLat: visit.destinationLat,
          destinationLon: visit.destinationLon,
          priorityRank: visit.priorityRank,
          priorityReason: visit.priorityReason,
          residentImage: visit.residentImage,
          attendanceId: visit.attendanceId,
          attendanceStatus: visit.attendanceStatus,
          residentId: visit.residentId,
          requestId: visit.requestId,
          alternativeProduct: visit.alternativeProduct,
          myRating: visit.myRating,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 1.5,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      color: Colors.white,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap ?? () => _defaultOnTap(context),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ==========================================
              // TOP ROW: Customer Name, Status & Chevron
              // ==========================================
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  ProfileAvatar(
                    imageUrl: visit.residentImage,
                    name: visit.clientName,
                    radius: 14,
                    backgroundColor: Colors.blue.shade50,
                    foregroundColor: Colors.blue.shade800,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      visit.clientName,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0F172A),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 6),
                  _buildStatusBadge(visit.status),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: Colors.grey.shade400,
                  ),
                ],
              ),

              const SizedBox(height: 5),

              // ==========================================
              // ROW 2: Service Name & Quantity
              // ==========================================
              Row(
                children: [
                  Flexible(
                    child: Text(
                      visit.service,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.blueGrey.shade800,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (visit.quantity.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.blue.shade50,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        visit.quantity,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: Colors.blue.shade800,
                        ),
                      ),
                    ),
                  ],
                  if (visit.shift != null && visit.shift!.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Text(
                      '• ${visit.shift}',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ],
              ),

              if (visit.isSharedDelivery &&
                  (visit.deliverToName ?? '').trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.teal.shade50,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.teal.shade200),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Original resident: ${visit.originalResidentName ?? visit.clientName}',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.teal.shade900,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Deliver to: ${visit.deliverToName}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: Colors.teal.shade900,
                        ),
                      ),
                      if (visit.sharedNote != null &&
                          visit.sharedNote!.trim().isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          'Note: ${visit.sharedNote}',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.teal.shade800,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 6),

              // ==========================================
              // ROW 3: Date and consistent Delivery Time format
              // ==========================================
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.calendar_today_rounded,
                        size: 12,
                        color: Colors.blue.shade700,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        visit.date,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: Color(0xFF1E293B),
                        ),
                      ),
                    ],
                  ),
                  if (formatDeliveryTime(visit).isNotEmpty)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.access_time_rounded,
                          size: 12,
                          color: Colors.blue.shade700,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            formatDeliveryTime(visit),
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF1E293B),
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                ],
              ),

              const SizedBox(height: 5),

              // ==========================================
              // ROW 4: Location & Distance in balanced layout
              // ==========================================
              Row(
                children: [
                  Icon(
                    visit.isLocationConfigured
                        ? Icons.location_on_rounded
                        : Icons.location_off_rounded,
                    size: 13,
                    color: visit.isLocationConfigured
                        ? Colors.redAccent
                        : Colors.grey.shade400,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      visit.areaCityDisplay,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: Colors.grey.shade700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (visit.distanceKm != null ||
                      (visit.distanceDisplay != null &&
                          visit.distanceDisplay != 'Location unconfigured' &&
                          visit.distanceDisplay !=
                              'Delivery address not configured by resident')) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.green.shade50,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: Colors.green.shade200,
                          width: 0.8,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.near_me_rounded,
                            size: 10,
                            color: Colors.green.shade700,
                          ),
                          const SizedBox(width: 2),
                          Text(
                            visit.distanceDisplay ?? '${visit.distanceKm} km',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                              color: Colors.green.shade800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),

              // ==========================================
              // ROW 5: Priority & Notes as small badges
              // ==========================================
              if (visit.priorityRank != null ||
                  visit.isAlternativeProvider ||
                  (visit.residentMessage != null &&
                      visit.residentMessage!.isNotEmpty)) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    // Priority rank badge
                    if (visit.priorityRank != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: visit.priorityRank == 1
                              ? Colors.amber.shade100
                              : Colors.grey.shade100,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: visit.priorityRank == 1
                                ? Colors.amber.shade600
                                : Colors.grey.shade300,
                            width: 0.8,
                          ),
                        ),
                        child: Text(
                          visit.priorityRank == 1
                              ? '#1 Next'
                              : '#${visit.priorityRank}',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                            color: visit.priorityRank == 1
                                ? Colors.amber.shade900
                                : Colors.grey.shade800,
                          ),
                        ),
                      ),

                    // Co-service badge
                    if (visit.isAlternativeProvider)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.deepOrange.shade50,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Text(
                          'Co-Service',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                            color: Colors.deepOrange,
                          ),
                        ),
                      ),

                    // Delayed badge
                    if (visit.isDelayed)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: Colors.red.shade200),
                        ),
                        child: Text(
                          (visit.delayMinutes != null && visit.delayMinutes! > 0)
                              ? 'Delayed (+${visit.delayMinutes}m)'
                              : 'Delayed',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                            color: Colors.red.shade800,
                          ),
                        ),
                      ),

                    // Resident note preview
                    if (visit.residentMessage != null &&
                        visit.residentMessage!.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.mark_chat_unread_outlined,
                              size: 11,
                              color: Colors.brown,
                            ),
                            const SizedBox(width: 3),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 160),
                              child: Text(
                                visit.residentMessage!,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.brown,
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
              ],

              // Unable or disputed reason if present
              if ((visit.disputeReason != null && visit.disputeReason!.isNotEmpty) ||
                  (visit.reason != null && visit.reason!.isNotEmpty)) ...[
                const SizedBox(height: 4),
                Text(
                  visit.disputeReason != null && visit.disputeReason!.isNotEmpty
                      ? 'Dispute reason: ${visit.disputeReason}'
                      : (visit.status == 'Stopped'
                          ? 'Stopped reason: ${visit.reason}'
                          : 'Unable reason: ${visit.reason}'),
                  style: TextStyle(
                    fontSize: 11,
                    color: visit.status == 'Stopped'
                        ? Colors.orange.shade800
                        : Colors.red.shade700,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
              if (visit.attendanceStatus == 'Awaiting Resident' ||
                  visit.attendanceStatus == 'Confirmed' ||
                  visit.attendanceStatus == 'Auto-confirmed' ||
                  visit.attendanceStatus == 'Disputed') ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    AttendanceStatusBadge(
                      status: visit.attendanceStatus,
                      compact: true,
                    ),
                    if (visit.attendanceStatus == 'Awaiting Resident')
                      Text(
                        formatRemainingWindow(visit.secondsRemaining),
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.orange.shade800,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                  ],
                ),
              ],

              if (visit.alternativeProduct != null) ...[
                const SizedBox(height: 6),
                Builder(builder: (_) {
                  final ap = visit.alternativeProduct!;
                  final st = (ap['status'] ?? 'Pending').toString();
                  final name = (ap['alternative_product_name'] ?? '').toString();
                  final priceNum = (ap['alternative_price'] as num?)?.toDouble();
                  final isApproved = st == 'Approved';
                  final isRejected = st == 'Rejected';
                  final fg = isApproved
                      ? Colors.green.shade800
                      : (isRejected
                          ? Colors.red.shade700
                          : Colors.orange.shade900);
                  final bg = isApproved
                      ? Colors.green.shade50
                      : (isRejected
                          ? Colors.red.shade50
                          : Colors.orange.shade50);
                  final label = isApproved
                      ? 'Approved: $name${priceNum != null ? ' (Rs. ${priceNum.toStringAsFixed(priceNum == priceNum.roundToDouble() ? 0 : 2)})' : ''}'
                      : (isRejected
                          ? 'Rejected: $name'
                          : 'Alternative Suggested: $name • Pending Approval');
                  return Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: bg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: fg.withValues(alpha: 0.35)),
                    ),
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
                    ),
                  );
                }),
              ],

              const Divider(height: 12, thickness: 0.6),

              // ==========================================
              // ACTIONS (Aligned, balanced, easy to tap)
              // ==========================================
              _buildActionButtons(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatusBadge(String status) {
    final effectiveLabel = (status == 'Completed' &&
            visit.attendanceStatus != null &&
            visit.attendanceStatus!.isNotEmpty)
        ? visit.attendanceStatus!
        : status;
    if (effectiveLabel == 'Awaiting Resident' ||
        effectiveLabel == 'Confirmed' ||
        effectiveLabel == 'Auto-confirmed' ||
        effectiveLabel == 'Disputed') {
      return AttendanceStatusBadge(status: effectiveLabel, compact: true);
    }
    final color = switch (effectiveLabel) {
      'Completed' => Colors.green,
      'In Progress' => Colors.blue,
      'Stopped' => Colors.orange.shade800,
      'Arrived' => Colors.indigo,
      'Unable' => Colors.red,
      'Alternative Assigned' => Colors.deepOrange,
      'Overdue' => Colors.redAccent,
      _ => Colors.orange,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        effectiveLabel,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.bold,
          fontSize: 11,
        ),
      ),
    );
  }

  Widget _buildActionButtons() {
    if (visit.status == 'Alternative Assigned' &&
        visit.isOriginalProvider &&
        !visit.isAlternativeProvider) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: onTakeBack,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(36),
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text(
                    'Take back',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextButton(
                  onPressed: onNeither,
                  style: TextButton.styleFrom(
                    minimumSize: const Size.fromHeight(36),
                    padding: EdgeInsets.zero,
                  ),
                  child: const Text(
                    'Neither can deliver',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
        ],
      );
    }

    final isActionableStatus = visit.status == 'Pending' ||
        visit.status == 'Accepted' ||
        visit.status == 'Alternative Assigned' ||
        visit.status == 'Overdue' ||
        visit.status == 'Due Now' ||
        visit.status == 'Upcoming';

    if (isActionableStatus) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: canStart ? onStartVisit : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.blue,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(36),
                    padding: EdgeInsets.zero,
                    elevation: 0.5,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text(
                    'Start Visit',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: onUnable,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red,
                    side: BorderSide(color: Colors.red.shade300),
                    minimumSize: const Size.fromHeight(36),
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text(
                    'Unable',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
          if (!canStart && cantStartReason != null) ...[
            const SizedBox(height: 3),
            Text(
              cantStartReason!,
              style: TextStyle(
                fontSize: 10.5,
                color: Colors.grey.shade600,
                fontStyle: FontStyle.italic,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      );
    }

    if (visit.status == 'In Progress') {
      return Row(
        children: [
          Expanded(
            flex: 3,
            child: ElevatedButton.icon(
              onPressed: onArrived,
              icon: const Icon(Icons.near_me, size: 15),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.indigo,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(36),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              label: const Text(
                "I Am Arrived",
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            flex: 2,
            child: ElevatedButton.icon(
              onPressed: onStop,
              icon: const Icon(Icons.pause_circle_outline, size: 15),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange.shade700,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(36),
                padding: const EdgeInsets.symmetric(horizontal: 4),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              label: const Text(
                'Stop',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            flex: 2,
            child: ElevatedButton(
              onPressed: onUnable,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(36),
                padding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              child: const Text(
                'Unable',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ],
      );
    }

    if (visit.status == 'Stopped') {
      return Row(
        children: [
          Expanded(
            flex: 3,
            child: ElevatedButton.icon(
              onPressed: onResume,
              icon: const Icon(Icons.play_arrow_rounded, size: 17),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blue.shade700,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(36),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              label: const Text(
                'Resume Delivery',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: ElevatedButton(
              onPressed: onUnable,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(36),
                padding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              child: const Text(
                'Unable',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ],
      );
    }

    if (visit.status == 'Arrived') {
      return Row(
        children: [
          Expanded(
            child: ElevatedButton.icon(
              onPressed: onComplete,
              icon: const Icon(Icons.check_circle_outline, size: 16),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.green,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(36),
                padding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              label: const Text(
                'Complete Delivery',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: ElevatedButton(
              onPressed: onUnable,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(36),
                padding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              child: const Text(
                'Unable',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ],
      );
    }

    if (visit.status == 'Unable' &&
        visit.isOriginalProvider &&
        !visit.isAlternativeProvider) {
      return SizedBox(
        width: double.infinity,
        child: OutlinedButton(
          onPressed: onArrangeAlternative,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(36),
            padding: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          child: const Text(
            'Arrange co-service provider for this date',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
          ),
        ),
      );
    }

    if ((visit.attendanceStatus == 'Confirmed' ||
            visit.attendanceStatus == 'Auto-confirmed') &&
        visit.attendanceId != null) {
      final hasRating = visit.myRating != null && visit.myRating!['stars'] != null;
      return Builder(
        builder: (context) => SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            key: Key('visit_rate_resident_btn_${visit.attendanceId}'),
            onPressed: onRateResident ??
                () => showRatingDialog(
                      context,
                      attendanceId: visit.attendanceId!,
                      targetName: visit.clientName,
                      targetRoleLabel: 'Resident',
                      existingRating: visit.myRating,
                    ),
            icon: Icon(
              hasRating ? Icons.edit : Icons.star_rate_rounded,
              color: Colors.amber.shade800,
              size: 18,
            ),
            label: Text(
              hasRating
                  ? 'Edit Rating (★ ${visit.myRating!['stars']})'
                  : 'Rate Resident',
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
            ),
          ),
        ),
      );
    }

    return const SizedBox.shrink();
  }
}
