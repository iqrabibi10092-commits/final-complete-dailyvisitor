import 'package:flutter/material.dart';

import '../services/api_service.dart';

typedef RatingApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

typedef RatingApiPut = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

Future<Map<String, dynamic>?> showRatingDialog(
  BuildContext context, {
  required int attendanceId,
  required String targetName,
  required String targetRoleLabel,
  Map<String, dynamic>? existingRating,
  RatingApiPost? apiPost,
  RatingApiPut? apiPut,
}) {
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (_) => RatingDialog(
      attendanceId: attendanceId,
      targetName: targetName,
      targetRoleLabel: targetRoleLabel,
      existingRating: existingRating,
      apiPost: apiPost,
      apiPut: apiPut,
    ),
  );
}

class RatingDialog extends StatefulWidget {
  final int attendanceId;
  final String targetName;
  final String targetRoleLabel;
  final Map<String, dynamic>? existingRating;
  final RatingApiPost? apiPost;
  final RatingApiPut? apiPut;

  const RatingDialog({
    super.key,
    required this.attendanceId,
    required this.targetName,
    required this.targetRoleLabel,
    this.existingRating,
    this.apiPost,
    this.apiPut,
  });

  @override
  State<RatingDialog> createState() => _RatingDialogState();
}

class _RatingDialogState extends State<RatingDialog> {
  late int _selectedStars;
  late TextEditingController _commentController;
  bool _isPublic = true;
  bool _isSubmitting = false;
  String? _errorText;

  bool get _isEditing =>
      widget.existingRating != null &&
      widget.existingRating!['rating_id'] != null;

  @override
  void initState() {
    super.initState();
    _selectedStars =
        int.tryParse(widget.existingRating?['stars']?.toString() ?? '') ?? 0;
    _commentController = TextEditingController(
      text: widget.existingRating?['comment']?.toString() ?? '',
    );
    final rawPub = widget.existingRating?['is_public'];
    if (rawPub == false ||
        rawPub == 0 ||
        rawPub?.toString().trim().toLowerCase() == 'false' ||
        rawPub?.toString().trim() == '0') {
      _isPublic = false;
    } else {
      _isPublic = true;
    }
  }

  @override
  void dispose() {
    _commentController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_selectedStars < 1 || _selectedStars > 5) {
      setState(() => _errorText = 'Please select 1 to 5 stars.');
      return;
    }

    setState(() {
      _isSubmitting = true;
      _errorText = null;
    });

    try {
      final comment = _commentController.text.trim();
      dynamic res;
      if (_isEditing) {
        final ratingId = widget.existingRating!['rating_id'];
        final putter = widget.apiPut ?? ApiService.put;
        res = await putter(
          '/api/ratings/$ratingId',
          body: {
            'stars': _selectedStars,
            'comment': comment.isEmpty ? null : comment,
            'is_public': _isPublic,
          },
        );
      } else {
        final poster = widget.apiPost ?? ApiService.post;
        res = await poster(
          '/api/ratings',
          body: {
            'attendance_id': widget.attendanceId,
            'stars': _selectedStars,
            'comment': comment.isEmpty ? null : comment,
            'is_public': _isPublic,
          },
        );
      }

      if (!mounted) return;
      final saved = res is Map && res['rating'] is Map
          ? Map<String, dynamic>.from(res['rating'] as Map)
          : <String, dynamic>{
              'rating_id': widget.existingRating?['rating_id'],
              'attendance_id': widget.attendanceId,
              'stars': _selectedStars,
              'comment': comment.isEmpty ? null : comment,
              'is_public': _isPublic,
            };
      Navigator.pop(context, saved);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _errorText = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        _isEditing
            ? 'Edit ${widget.targetRoleLabel} Rating'
            : 'Rate ${widget.targetRoleLabel}',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.targetName,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(5, (index) {
                final starValue = index + 1;
                final isSelected = starValue <= _selectedStars;
                return IconButton(
                  key: Key('rating_star_$starValue'),
                  onPressed: _isSubmitting
                      ? null
                      : () => setState(() {
                            _selectedStars = starValue;
                            _errorText = null;
                          }),
                  icon: Icon(
                    isSelected ? Icons.star_rounded : Icons.star_border_rounded,
                    color: isSelected ? Colors.amber.shade700 : Colors.grey,
                    size: 34,
                  ),
                );
              }),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('rating_comment_field'),
              controller: _commentController,
              maxLength: 500,
              maxLines: 3,
              enabled: !_isSubmitting,
              decoration: const InputDecoration(
                labelText: 'Feedback comment (optional)',
                hintText: 'Share your experience...',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                const Text(
                  'Visibility:',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  key: const Key('rating_visibility_public'),
                  label: const Text('Public', style: TextStyle(fontSize: 12)),
                  selected: _isPublic,
                  visualDensity: VisualDensity.compact,
                  onSelected: _isSubmitting
                      ? null
                      : (_) => setState(() => _isPublic = true),
                ),
                const SizedBox(width: 6),
                ChoiceChip(
                  key: const Key('rating_visibility_private'),
                  label: const Text('Private', style: TextStyle(fontSize: 12)),
                  selected: !_isPublic,
                  visualDensity: VisualDensity.compact,
                  onSelected: _isSubmitting
                      ? null
                      : (_) => setState(() => _isPublic = false),
                ),
              ],
            ),
            Text(
              _isPublic
                  ? 'Visible on the user\'s profile. Star rating always counts.'
                  : 'Comment visible only to you and the recipient. Star rating always counts.',
              style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 6),
              Text(
                _errorText!,
                style: TextStyle(color: Colors.red.shade700, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSubmitting ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          key: const Key('submit_rating_button'),
          onPressed: _isSubmitting ? null : _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.blue,
            foregroundColor: Colors.white,
          ),
          child: _isSubmitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : Text(_isEditing ? 'Update Rating' : 'Submit Rating'),
        ),
      ],
    );
  }
}
