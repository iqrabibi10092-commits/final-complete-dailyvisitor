import 'package:flutter/material.dart';

class TerminationNotificationBody extends StatelessWidget {
  final Map<String, dynamic> notification;
  final bool isBusy;
  final Future<void> Function(String action)? onRespond;

  const TerminationNotificationBody({
    super.key,
    required this.notification,
    this.isBusy = false,
    this.onRespond,
  });

  @override
  Widget build(BuildContext context) {
    final type = (notification['type'] ?? '').toString().trim().toLowerCase();
    final rawType = (notification['notification_type'] ?? '').toString().trim();
    final serviceName = (notification['service_name'] ?? 'Subscription').toString().trim();
    final initiatorName = (notification['sender_name'] ??
            notification['sender_user_name'] ??
            'Account User')
        .toString()
        .trim();
    final reason = (notification['termination_reason'] ?? '').toString().trim();
    final message = (notification['message'] ?? '').toString().trim();
    final reqDate = (notification['termination_request_date'] ??
            notification['service_date'] ??
            notification['created_at'] ??
            '')
        .toString()
        .trim();
    final termStatusRaw = (notification['termination_status'] ??
            (type == 'termination_approved' || rawType == 'TerminationApproved'
                ? 'Approved'
                : (type == 'termination_rejected' || rawType == 'TerminationRejected'
                    ? 'Rejected'
                    : 'Pending')))
        .toString()
        .trim();
    final isPendingRequest =
        (type == 'termination_requested' || rawType == 'TerminationRequested') &&
            termStatusRaw.toLowerCase() == 'pending';
    final isAuthorizedRecipient =
        notification['is_termination_recipient'] == true ||
            notification['is_termination_recipient'] == 1;
    final termId = int.tryParse(
      (notification['termination_id'] ??
              notification['related_notification_id'] ??
              '')
          .toString(),
    );

    final Color statusBg;
    final Color statusFg;
    if (termStatusRaw.toLowerCase() == 'approved') {
      statusBg = const Color(0xFFFEE2E2);
      statusFg = const Color(0xFFB91C1C);
    } else if (termStatusRaw.toLowerCase() == 'rejected') {
      statusBg = const Color(0xFFDCFCE7);
      statusFg = const Color(0xFF15803D);
    } else {
      statusBg = const Color(0xFFFEF3C7);
      statusFg = const Color(0xFFB45309);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (message.isNotEmpty)
          Text(
            message,
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
              color: Colors.black87,
            ),
          ),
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
              _row(Icons.miscellaneous_services_outlined, 'Service:', serviceName),
              _row(Icons.person_outline, 'From:', initiatorName),
              if (reason.isNotEmpty)
                _row(Icons.notes_outlined, 'Reason:', reason),
              if (reqDate.isNotEmpty)
                _row(Icons.event_outlined, 'Date:', reqDate),
              const SizedBox(height: 2),
              Row(
                children: [
                  const SizedBox(
                    width: 90,
                    child: Text(
                      'Status:',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF64748B),
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: statusBg,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      termStatusRaw,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: statusFg,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (isPendingRequest &&
            isAuthorizedRecipient &&
            termId != null &&
            onRespond != null) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: Key('notif_reject_termination_$termId'),
                  onPressed: isBusy ? null : () => onRespond!('reject'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.green.shade700,
                    side: BorderSide(color: Colors.green.shade400),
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
                  key: Key('notif_accept_termination_$termId'),
                  onPressed: isBusy ? null : () => onRespond!('approve'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red.shade600,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text(
                    'Accept',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _row(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 15, color: Colors.blueGrey.shade500),
          const SizedBox(width: 6),
          SizedBox(
            width: 68,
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
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.bold,
                color: Color(0xFF0F172A),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
