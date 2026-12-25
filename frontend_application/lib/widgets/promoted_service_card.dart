import 'package:flutter/material.dart';

import 'profile_avatar.dart';

/// Displays an active, area-eligible promoted service card.
///
/// Calls [onBecameVisible] exactly once per mounted card instance after the
/// first frame renders so background data loads and widget rebuilds do not
/// inflate daily view counts.
class PromotedServiceCard extends StatefulWidget {
  final Map<String, dynamic> ad;
  final VoidCallback onViewService;
  final VoidCallback? onBecameVisible;

  const PromotedServiceCard({
    super.key,
    required this.ad,
    required this.onViewService,
    this.onBecameVisible,
  });

  @override
  State<PromotedServiceCard> createState() => _PromotedServiceCardState();
}

class _PromotedServiceCardState extends State<PromotedServiceCard> {
  bool _reportedVisible = false;

  @override
  void initState() {
    super.initState();
    _scheduleVisibilityReport();
  }

  @override
  void didUpdateWidget(covariant PromotedServiceCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ad['ad_request_id'] != widget.ad['ad_request_id']) {
      _reportedVisible = false;
      _scheduleVisibilityReport();
    }
  }

  void _scheduleVisibilityReport() {
    if (_reportedVisible || widget.onBecameVisible == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _reportedVisible) return;
      _reportedVisible = true;
      widget.onBecameVisible?.call();
    });
  }

  String _formatPrice(dynamic raw) {
    final n = double.tryParse((raw ?? '').toString());
    if (n == null) return '';
    if (n == n.roundToDouble()) return 'Rs. ${n.round()}';
    return 'Rs. ${n.toStringAsFixed(2)}';
  }

  @override
  Widget build(BuildContext context) {
    final providerName = (widget.ad['provider_name'] ?? 'Provider').toString();
    final serviceName = (widget.ad['subservice_name'] ??
            widget.ad['service_name'] ??
            'Service')
        .toString();
    final categoryName = (widget.ad['service_name'] ?? '').toString().trim();
    final distanceRaw = widget.ad['distance_km'];
    final distNum = double.tryParse((distanceRaw ?? '').toString());
    final distLabel =
        distNum != null ? '${distNum.toStringAsFixed(1)} km away' : '';
    final priceLabel = _formatPrice(widget.ad['unit_price']);
    final shiftsRaw = widget.ad['shifts'];
    final shiftsList = shiftsRaw is List
        ? shiftsRaw.map((e) => e.toString()).where((s) => s.isNotEmpty).toList()
        : <String>[];

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBF2),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.amber.shade400, width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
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
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.amber.shade700,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'PROMOTED SERVICE',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              const Spacer(),
              if (distLabel.isNotEmpty)
                Row(
                  children: [
                    Icon(Icons.location_on_outlined,
                        size: 14, color: Colors.grey.shade700),
                    const SizedBox(width: 2),
                    Text(
                      distLabel,
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              ProfileAvatar(
                imageUrl: widget.ad['provider_image']?.toString(),
                name: providerName,
                radius: 22,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      providerName,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      categoryName.isNotEmpty && categoryName != serviceName
                          ? '$serviceName • $categoryName'
                          : serviceName,
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey.shade800,
                      ),
                    ),
                    if (priceLabel.isNotEmpty || shiftsList.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (priceLabel.isNotEmpty) priceLabel,
                          if (shiftsList.isNotEmpty) shiftsList.join(', '),
                        ].join(' • '),
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Available in your area',
                  style: TextStyle(
                    fontSize: 12,
                    fontStyle: FontStyle.italic,
                    color: Colors.amber.shade900,
                  ),
                ),
              ),
              ElevatedButton(
                onPressed: widget.onViewService,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1565C0),
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                child: const Text('View Service'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
