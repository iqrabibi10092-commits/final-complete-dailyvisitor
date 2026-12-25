import 'package:flutter/material.dart';

import '../services/api_service.dart';
import 'profile_avatar.dart';

typedef ReputationApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

Future<void> showUserReputationSheet(
  BuildContext context, {
  required int userId,
  required String userName,
  String? userImage,
  required String roleLabel,
  ReputationApiGet? apiGet,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.45,
      maxChildSize: 0.92,
      builder: (_, scrollController) => UserReputationSheet(
        userId: userId,
        userName: userName,
        userImage: userImage,
        roleLabel: roleLabel,
        scrollController: scrollController,
        apiGet: apiGet,
      ),
    ),
  );
}

class UserReputationSheet extends StatefulWidget {
  final int userId;
  final String userName;
  final String? userImage;
  final String roleLabel;
  final ScrollController? scrollController;
  final ReputationApiGet? apiGet;

  const UserReputationSheet({
    super.key,
    required this.userId,
    required this.userName,
    this.userImage,
    required this.roleLabel,
    this.scrollController,
    this.apiGet,
  });

  @override
  State<UserReputationSheet> createState() => _UserReputationSheetState();
}

class _UserReputationSheetState extends State<UserReputationSheet> {
  bool _loading = true;
  String? _error;
  double _avgRating = 0.0;
  int _totalRatings = 0;
  Map<String, dynamic> _distribution = const {};
  List<Map<String, dynamic>> _reviews = [];
  List<Map<String, dynamic>> _discontinuations = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final getter = widget.apiGet ?? ApiService.get;
      final res = await getter('/api/ratings/user/${widget.userId}');
      if (!mounted) return;
      final rep = (res is Map && res['reputation'] is Map)
          ? Map<String, dynamic>.from(res['reputation'] as Map)
          : <String, dynamic>{};

      setState(() {
        _avgRating =
            double.tryParse(rep['average_rating']?.toString() ?? '0') ?? 0.0;
        _totalRatings =
            int.tryParse(rep['total_ratings']?.toString() ?? '0') ?? 0;
        _distribution = rep['distribution'] is Map
            ? Map<String, dynamic>.from(rep['distribution'] as Map)
            : {};
        _reviews = (res is Map && res['reviews'] is List)
            ? (res['reviews'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList()
            : [];
        _discontinuations =
            (res is Map && res['discontinuation_feedback'] is List)
                ? (res['discontinuation_feedback'] as List)
                    .whereType<Map>()
                    .map((m) => Map<String, dynamic>.from(m))
                    .toList()
                : [];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(
        children: [
          Container(
            width: 40,
            height: 4,
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: Colors.grey.shade300,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          Row(
            children: [
              ProfileAvatar(
                imageUrl: widget.userImage,
                name: widget.userName,
                radius: 24,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.userName,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      '${widget.roleLabel} Reputation & Feedback',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const Divider(height: 20),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Could not load reputation: $_error',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 8),
                            ElevatedButton(
                              onPressed: _load,
                              child: const Text('Retry'),
                            ),
                          ],
                        ),
                      )
                    : ListView(
                        controller: widget.scrollController,
                        children: [
                          // SECTION 1: Star Ratings & Reviews
                          Card(
                            color: Colors.amber.shade50,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Row(
                                children: [
                                  Column(
                                    children: [
                                      Text(
                                        _totalRatings > 0
                                            ? _avgRating.toStringAsFixed(1)
                                            : '—',
                                        style: TextStyle(
                                          fontSize: 28,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.amber.shade900,
                                        ),
                                      ),
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: List.generate(5, (i) {
                                          return Icon(
                                            (i + 1) <= _avgRating.round()
                                                ? Icons.star_rounded
                                                : Icons.star_border_rounded,
                                            size: 16,
                                            color: Colors.amber.shade700,
                                          );
                                        }),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '$_totalRatings rating${_totalRatings == 1 ? '' : 's'}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: Colors.grey.shade700,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(width: 16),
                                  Expanded(
                                    child: Column(
                                      children: ['5', '4', '3', '2', '1'].map((star) {
                                        final count = int.tryParse(
                                              _distribution[star]?.toString() ?? '0',
                                            ) ??
                                            0;
                                        final ratio = _totalRatings > 0
                                            ? count / _totalRatings
                                            : 0.0;
                                        return Padding(
                                          padding: const EdgeInsets.symmetric(vertical: 1.5),
                                          child: Row(
                                            children: [
                                              Text('$star★', style: const TextStyle(fontSize: 11)),
                                              const SizedBox(width: 6),
                                              Expanded(
                                                child: LinearProgressIndicator(
                                                  value: ratio,
                                                  backgroundColor: Colors.amber.shade100,
                                                  color: Colors.amber.shade700,
                                                  minHeight: 6,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Text('$count', style: const TextStyle(fontSize: 11)),
                                            ],
                                          ),
                                        );
                                      }).toList(),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'Star Ratings & Reviews',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 6),
                          if (_reviews.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                'No star ratings yet.',
                                style: TextStyle(color: Colors.grey.shade600),
                              ),
                            )
                          else
                            ..._reviews.map((rev) {
                              final stars = int.tryParse(rev['stars']?.toString() ?? '0') ?? 0;
                              final comment = (rev['comment'] ?? '').toString().trim();
                              final isPrivate = rev['is_public'] == false ||
                                  rev['is_public'] == 0 ||
                                  rev['is_public']?.toString().toLowerCase() == 'false' ||
                                  rev['is_public']?.toString() == '0';
                              return Card(
                                margin: const EdgeInsets.only(bottom: 8),
                                child: ListTile(
                                  leading: ProfileAvatar(
                                    imageUrl: rev['rater_image']?.toString(),
                                    name: rev['rater_name']?.toString() ?? 'User',
                                    radius: 18,
                                  ),
                                  title: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          rev['rater_name']?.toString() ?? 'User',
                                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                                        ),
                                      ),
                                      if (isPrivate) ...[
                                        Container(
                                          margin: const EdgeInsets.only(right: 6),
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: Colors.grey.shade200,
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(Icons.lock_outline, size: 11, color: Colors.grey.shade700),
                                              const SizedBox(width: 2),
                                              Text(
                                                'Private',
                                                style: TextStyle(fontSize: 10, color: Colors.grey.shade800, fontWeight: FontWeight.w600),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                      Icon(Icons.star_rounded, size: 15, color: Colors.amber.shade700),
                                      const SizedBox(width: 2),
                                      Text('$stars', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                                    ],
                                  ),
                                  subtitle: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${rev['service_name'] ?? 'Service'} • ${rev['delivery_date'] ?? ''}',
                                        style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                                      ),
                                      if (comment.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(comment, style: const TextStyle(fontSize: 13)),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                            }),
                          const SizedBox(height: 16),
                          // SECTION 2: Separate Subscription Discontinuation Feedback
                          const Text(
                            'Subscription Discontinuation Feedback',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Separate from star ratings; does not affect star average.',
                            style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                          ),
                          const SizedBox(height: 6),
                          if (_discontinuations.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                'No approved discontinuation feedback.',
                                style: TextStyle(color: Colors.grey.shade600),
                              ),
                            )
                          else
                            ..._discontinuations.map((d) {
                              final comment = (d['comment'] ?? '').toString().trim();
                              final reason = (d['reason'] ?? '').toString().trim();
                              final isPrivate = d['is_public'] == false ||
                                  d['is_public'] == 0 ||
                                  d['is_public']?.toString().toLowerCase() == 'false' ||
                                  d['is_public']?.toString() == '0';
                              return Card(
                                color: Colors.red.shade50,
                                margin: const EdgeInsets.only(bottom: 8),
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Icon(Icons.info_outline, size: 16, color: Colors.red.shade700),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              '${d['service_name'] ?? 'Service'} • Discontinued by ${d['initiator_name'] ?? d['initiator_role']}',
                                              style: TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 12.5,
                                                color: Colors.red.shade900,
                                              ),
                                            ),
                                          ),
                                          if (isPrivate)
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                              decoration: BoxDecoration(
                                                color: Colors.white,
                                                borderRadius: BorderRadius.circular(8),
                                                border: Border.all(color: Colors.red.shade200),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(Icons.lock_outline, size: 11, color: Colors.red.shade800),
                                                  const SizedBox(width: 2),
                                                  Text(
                                                    'Private',
                                                    style: TextStyle(fontSize: 10, color: Colors.red.shade800, fontWeight: FontWeight.w600),
                                                  ),
                                                ],
                                              ),
                                            ),
                                        ],
                                      ),
                                      if (reason.isNotEmpty) ...[
                                        const SizedBox(height: 6),
                                        Text(
                                          'Termination Reason (private): $reason',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w500,
                                            fontSize: 12.5,
                                            color: Colors.grey.shade800,
                                          ),
                                        ),
                                      ],
                                      if (comment.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          'Feedback: $comment',
                                          style: const TextStyle(fontSize: 12.5),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                            }),
                        ],
                      ),
          ),
        ],
      ),
    );
  }
}
