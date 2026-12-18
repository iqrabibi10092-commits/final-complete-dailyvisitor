import 'package:flutter/material.dart';

import 'attendance_status_badge.dart';
import 'profile_avatar.dart';

/// Shared Resident Delivery Confirmation card used on Resident Dashboard,
/// Resident Service Details, and Resident Notifications.
/// Displays Provider identity, service & quantity, delivery date, countdown,
/// and Delivered / Not Delivered actions when status is 'Awaiting Resident'.
class DeliveryConfirmationCard extends StatelessWidget {
  final Map<String, dynamic> attendance;
  final bool isBusy;
  final Future<void> Function(bool delivered, {String? reason})? onRespond;
  final bool promptDisputeReason;

  const DeliveryConfirmationCard({
    super.key,
    required this.attendance,
    this.isBusy = false,
    this.onRespond,
    this.promptDisputeReason = true,
  });

  Future<void> _handleNotDeliveredTap(BuildContext context) async {
    if (onRespond == null || isBusy) return;
    if (!promptDisputeReason) {
      await onRespond!(false, reason: 'Not Delivered');
      return;
    }

    final reason = await showDialog<String>(
      context: context,
      builder: (_) => _NotDeliveredReasonDialog(
        serviceName: (attendance['service_name'] ?? 'this service').toString(),
        deliveryDate: (attendance['delivery_date'] ?? '').toString(),
      ),
    );

    if (reason == null) return;
    await onRespond!(false, reason: reason);
  }

  @override
  Widget build(BuildContext context) {
    final requestId = attendance['request_id'];
    final providerName =
        (attendance['provider_name'] ?? attendance['sender_name'] ?? 'Provider')
            .toString();
    final providerImage =
        (attendance['provider_image'] ?? attendance['sender_image'])?.toString();
    final serviceName =
        (attendance['service_name'] ?? 'Scheduled Service').toString();
    final deliveryDate =
        (attendance['delivery_date'] ?? attendance['service_date'] ?? '')
            .toString();
    final qtyRaw = attendance['billable_quantity'] ?? attendance['quantity'];
    final unit = (attendance['price_unit'] ?? 'unit').toString();
    final qtyDisplay = qtyRaw != null ? '$qtyRaw $unit'.trim() : '';
    final status =
        (attendance['attendance_status'] ?? 'Awaiting Resident').toString();
    final secondsRemaining = attendance['seconds_remaining'] is int
        ? attendance['seconds_remaining'] as int
        : int.tryParse(attendance['seconds_remaining']?.toString() ?? '');
    final disputeReason = attendance['dispute_reason']?.toString();
    final isAwaiting = status == 'Awaiting Resident';

    return Container(
      key: Key('delivery_confirmation_card_${requestId}_$deliveryDate'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isAwaiting ? const Color(0xFFFFFBF2) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isAwaiting
              ? Colors.orange.shade300
              : AttendanceVisualStyle.of(status).color.withValues(alpha: 0.35),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ProfileAvatar(
                imageUrl: providerImage,
                name: providerName,
                radius: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      serviceName,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    Text(
                      'Provider: $providerName',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ],
                ),
              ),
              AttendanceStatusBadge(status: status, compact: true),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              if (deliveryDate.isNotEmpty)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.calendar_today, size: 13, color: Colors.grey.shade600),
                    const SizedBox(width: 4),
                    Text(
                      deliveryDate,
                      style: TextStyle(fontSize: 12.5, color: Colors.grey.shade800),
                    ),
                  ],
                ),
              if (qtyDisplay.isNotEmpty)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.scale_outlined, size: 13, color: Colors.grey.shade600),
                    const SizedBox(width: 4),
                    Text(
                      'Qty: $qtyDisplay',
                      style: TextStyle(fontSize: 12.5, color: Colors.grey.shade800),
                    ),
                  ],
                ),
              if (isAwaiting)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.timer_outlined, size: 13, color: Colors.orange.shade800),
                    const SizedBox(width: 4),
                    Text(
                      formatRemainingWindow(secondsRemaining),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.orange.shade900,
                      ),
                    ),
                  ],
                ),
            ],
          ),
          if (status == 'Auto-confirmed') ...[
            const SizedBox(height: 6),
            Text(
              'Automatically confirmed after the 24-hour window expired.',
              style: TextStyle(fontSize: 12, color: Colors.teal.shade800),
            ),
          ] else if (status == 'Disputed' &&
              disputeReason != null &&
              disputeReason.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Dispute recorded: $disputeReason',
              style: TextStyle(fontSize: 12, color: Colors.red.shade700),
            ),
          ],
          if (isAwaiting && onRespond != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    key: Key('confirm_delivered_${requestId}_$deliveryDate'),
                    onPressed: isBusy ? null : () => onRespond!(true),
                    icon: isBusy
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check_circle_outline, size: 16),
                    label: const Text(
                      'Delivered / Received',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade600,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    key: Key('confirm_not_delivered_${requestId}_$deliveryDate'),
                    onPressed:
                        isBusy ? null : () => _handleNotDeliveredTap(context),
                    icon: const Icon(Icons.cancel_outlined, size: 16),
                    label: const Text(
                      'Not Delivered',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red.shade700,
                      side: BorderSide(color: Colors.red.shade300),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _NotDeliveredReasonDialog extends StatefulWidget {
  final String serviceName;
  final String deliveryDate;

  const _NotDeliveredReasonDialog({
    required this.serviceName,
    required this.deliveryDate,
  });

  @override
  State<_NotDeliveredReasonDialog> createState() =>
      _NotDeliveredReasonDialogState();
}

class _NotDeliveredReasonDialogState extends State<_NotDeliveredReasonDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Report Not Delivered'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Confirming Not Delivered will mark ${widget.serviceName} on ${widget.deliveryDate} as Disputed and exclude it from billing.',
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Reason (optional)',
                hintText: 'Example: Provider did not arrive / wrong quantity',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          key: const Key('confirm_not_delivered_dialog_button'),
          onPressed: () {
            final text = _controller.text.trim();
            Navigator.pop(context, text.isEmpty ? 'Not Delivered' : text);
          },
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.red,
            foregroundColor: Colors.white,
          ),
          child: const Text('Confirm Not Delivered'),
        ),
      ],
    );
  }
}
