import 'package:flutter/material.dart';

class TextInputDialog extends StatefulWidget {
  final String title;
  final String? description;
  final String? labelText;
  final String? hintText;
  final String confirmText;
  final Color? confirmColor;
  final int maxLines;
  final bool autofocus;
  final int minLength;
  final int? maxLength;
  final Key? fieldKey;
  final Key? confirmKey;
  final String? secondaryLabelText;
  final String? secondaryHintText;
  final int? secondaryMaxLength;

  const TextInputDialog({
    Key? key,
    required this.title,
    this.description,
    this.labelText,
    this.hintText,
    this.confirmText = 'Confirm',
    this.confirmColor,
    this.maxLines = 4,
    this.autofocus = true,
    this.minLength = 1,
    this.maxLength,
    this.fieldKey,
    this.confirmKey,
    this.secondaryLabelText,
    this.secondaryHintText,
    this.secondaryMaxLength,
  }) : super(key: key);

  static Future<String?> show({
    required BuildContext context,
    required String title,
    String? description,
    String? labelText,
    String? hintText,
    String confirmText = 'Confirm',
    Color? confirmColor,
    int maxLines = 4,
    bool autofocus = true,
    int minLength = 1,
    int? maxLength,
    Key? fieldKey,
    Key? confirmKey,
  }) {
    return showDialog<String>(
      context: context,
      builder: (context) => TextInputDialog(
        title: title,
        description: description,
        labelText: labelText,
        hintText: hintText,
        confirmText: confirmText,
        confirmColor: confirmColor,
        maxLines: maxLines,
        autofocus: autofocus,
        minLength: minLength,
        maxLength: maxLength,
        fieldKey: fieldKey,
        confirmKey: confirmKey,
      ),
    );
  }

  static Future<Map<String, String?>?> showWithOptionalComment({
    required BuildContext context,
    required String title,
    String? description,
    String? labelText,
    String? hintText,
    String secondaryLabelText = 'Explanatory comment (optional)',
    String secondaryHintText = 'Add any additional context...',
    String confirmText = 'Confirm',
    Color? confirmColor,
    int maxLines = 3,
    bool autofocus = false,
    int minLength = 1,
    int? maxLength,
    int secondaryMaxLength = 1000,
    Key? fieldKey,
    Key? confirmKey,
  }) {
    return showDialog<Map<String, String?>>(
      context: context,
      builder: (context) => TextInputDialog(
        title: title,
        description: description,
        labelText: labelText,
        hintText: hintText,
        secondaryLabelText: secondaryLabelText,
        secondaryHintText: secondaryHintText,
        secondaryMaxLength: secondaryMaxLength,
        confirmText: confirmText,
        confirmColor: confirmColor,
        maxLines: maxLines,
        autofocus: autofocus,
        minLength: minLength,
        maxLength: maxLength,
        fieldKey: fieldKey,
        confirmKey: confirmKey,
      ),
    );
  }

  @override
  State<TextInputDialog> createState() => _TextInputDialogState();
}

class _TextInputDialogState extends State<TextInputDialog> {
  late final TextEditingController _controller;
  late final TextEditingController _secondaryController;
  bool _commentIsPublic = true;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
    _secondaryController = TextEditingController();
  }

  @override
  void dispose() {
    _controller.dispose();
    _secondaryController.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.length < widget.minLength) {
      setState(() {
        _errorText = widget.minLength > 1
            ? 'Please enter at least ${widget.minLength} characters.'
            : 'Please enter a value.';
      });
      return;
    }
    if (widget.secondaryLabelText != null) {
      final comment = _secondaryController.text.trim();
      Navigator.of(context).pop(<String, String?>{
        'reason': text,
        'comment': comment.isEmpty ? null : comment,
        'is_public': _commentIsPublic ? '1' : '0',
      });
      return;
    }
    Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.description != null && widget.description!.isNotEmpty) ...[
              Text(
                widget.description!,
                style: const TextStyle(fontSize: 14),
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              key: widget.fieldKey,
              controller: _controller,
              maxLines: widget.maxLines,
              maxLength: widget.maxLength,
              autofocus: widget.autofocus,
              decoration: InputDecoration(
                labelText: widget.labelText,
                hintText: widget.hintText,
                errorText: _errorText,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (widget.secondaryLabelText != null) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _secondaryController,
                maxLines: 2,
                maxLength: widget.secondaryMaxLength,
                decoration: InputDecoration(
                  labelText: widget.secondaryLabelText,
                  hintText: widget.secondaryHintText,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  const Text(
                    'Comment:',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    key: const Key('termination_visibility_public'),
                    label: const Text('Public', style: TextStyle(fontSize: 11.5)),
                    selected: _commentIsPublic,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _commentIsPublic = true),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    key: const Key('termination_visibility_private'),
                    label: const Text('Private', style: TextStyle(fontSize: 11.5)),
                    selected: !_commentIsPublic,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _commentIsPublic = false),
                  ),
                ],
              ),
              Text(
                'Termination reason always stays private between both parties.',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          key: widget.confirmKey,
          style: widget.confirmColor != null
              ? ElevatedButton.styleFrom(
                  backgroundColor: widget.confirmColor,
                  foregroundColor: Colors.white,
                )
              : null,
          onPressed: _submit,
          child: Text(widget.confirmText),
        ),
      ],
    );
  }
}
