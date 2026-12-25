import 'package:flutter/material.dart';

import '../local_backend/features/price_revisions_feature.dart';
import '../services/api_service.dart';
import '../services/global.dart';

/// Shows a dialog allowing the Service Provider to suggest a same-category
/// alternative product for one specific `(requestId, deliveryDate)` delivery.
Future<Map<String, dynamic>?> showSuggestAlternativeProductDialog(
  BuildContext context, {
  required int requestId,
  required String deliveryDate,
  Future<dynamic> Function(String endpoint, {Map<String, String>? queryParameters, Map<String, String>? headers})? apiGet,
  Future<dynamic> Function(String endpoint, {Map<String, dynamic>? body, Map<String, String>? headers})? apiPost,
}) {
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (_) => SuggestAlternativeProductDialog(
      requestId: requestId,
      deliveryDate: deliveryDate,
      apiGet: apiGet,
      apiPost: apiPost,
    ),
  );
}

class SuggestAlternativeProductDialog extends StatefulWidget {
  final int requestId;
  final String deliveryDate;
  final Future<dynamic> Function(String endpoint, {Map<String, String>? queryParameters, Map<String, String>? headers})? apiGet;
  final Future<dynamic> Function(String endpoint, {Map<String, dynamic>? body, Map<String, String>? headers})? apiPost;

  const SuggestAlternativeProductDialog({
    super.key,
    required this.requestId,
    required this.deliveryDate,
    this.apiGet,
    this.apiPost,
  });

  @override
  State<SuggestAlternativeProductDialog> createState() =>
      _SuggestAlternativeProductDialogState();
}

class _SuggestAlternativeProductDialogState
    extends State<SuggestAlternativeProductDialog> {
  final _nameCtrl = TextEditingController();
  final _priceCtrl = TextEditingController();
  final _explanationCtrl = TextEditingController();

  bool _loading = true;
  bool _submitting = false;
  String? _error;

  String _category = '';
  String _originalProduct = '';
  double _originalPrice = 0;
  double _quantity = 1;
  String _unit = '';
  List<Map<String, dynamic>> _options = [];
  int? _selectedSubServiceId;
  late String _fromDate;
  late String _toDate;

  @override
  void initState() {
    super.initState();
    _fromDate = widget.deliveryDate;
    _toDate = widget.deliveryDate;
    _loadOptions();
  }

  String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _pickDate({required bool isFrom}) async {
    final base = DateTime.tryParse(isFrom ? _fromDate : _toDate) ??
        DateTime.tryParse(widget.deliveryDate) ??
        DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: base,
      firstDate: DateTime.tryParse(widget.deliveryDate) ?? DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 90)),
    );
    if (picked == null || !mounted) return;
    final ymd = _ymd(picked);
    setState(() {
      if (isFrom) {
        _fromDate = ymd;
        if (_toDate.compareTo(_fromDate) < 0) {
          _toDate = _fromDate;
        }
      } else {
        _toDate = ymd;
        if (_toDate.compareTo(_fromDate) < 0) {
          _fromDate = _toDate;
        }
      }
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _priceCtrl.dispose();
    _explanationCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadOptions() async {
    try {
      final getter = widget.apiGet ?? ApiService.get;
      final uid = currentUser?.userId;
      final res = await getter(
        '/api/alternative-products/options',
        queryParameters: {
          'request_id': '${widget.requestId}',
          'delivery_date': widget.deliveryDate,
        },
        headers: uid != null ? {'x-user-id': '$uid'} : null,
      );
      if (!mounted) return;
      final orig = (res is Map && res['original_product'] is Map)
          ? Map<String, dynamic>.from(res['original_product'] as Map)
          : <String, dynamic>{};
      final rawOpts = (res is Map && res['options'] is List)
          ? (res['options'] as List)
          : const [];
      setState(() {
        _category = (res is Map ? res['service_category'] : '')?.toString() ?? '';
        _originalProduct = (orig['product_name'] ?? 'Service').toString();
        _originalPrice =
            double.tryParse((orig['original_price'] ?? 0).toString()) ?? 0;
        _quantity = double.tryParse((orig['quantity'] ?? 1).toString()) ?? 1;
        _unit = (orig['price_unit'] ?? '').toString();
        _options = rawOpts
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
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

  Future<void> _submit() async {
    final name = _nameCtrl.text.trim();
    final price = double.tryParse(_priceCtrl.text.trim());
    if (name.isEmpty) {
      setState(() => _error = 'Please enter the alternative product name/brand.');
      return;
    }
    if (price == null || price < 0) {
      setState(() => _error = 'Please enter a valid non-negative price.');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final poster = widget.apiPost ?? ApiService.post;
      final uid = currentUser?.userId;
      final res = await poster(
        '/api/alternative-products',
        body: {
          'request_id': widget.requestId,
          'delivery_date': _fromDate,
          'from_date': _fromDate,
          'to_date': _toDate,
          if (_selectedSubServiceId != null)
            'alternative_sub_service_id': _selectedSubServiceId,
          'alternative_product_name': name,
          'alternative_price': price,
          'explanation': _explanationCtrl.text.trim(),
        },
        headers: uid != null ? {'x-user-id': '$uid'} : null,
      );
      if (!mounted) return;
      final sugg = (res is Map && res['suggestion'] is Map)
          ? Map<String, dynamic>.from(res['suggestion'] as Map)
          : <String, dynamic>{};
      Navigator.pop(context, sugg);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final altPriceVal = double.tryParse(_priceCtrl.text.trim());
    final diff =
        altPriceVal != null ? altPriceVal - _originalPrice : null;

    return AlertDialog(
      title: const Text('Suggest Alternative Product'),
      content: _loading
          ? const SizedBox(
              height: 80,
              child: Center(child: CircularProgressIndicator()),
            )
          : SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Category: $_category',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.blueGrey.shade700,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Original: $_originalProduct • Qty: $_quantity $_unit',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                  Text(
                    'Original Price: ${PriceRevisionsHandler.formatRs(_originalPrice)}',
                    style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const Key('alt_from_date_btn'),
                          onPressed: _submitting
                              ? null
                              : () => _pickDate(isFrom: true),
                          icon: const Icon(Icons.calendar_today, size: 14),
                          label: Text(
                            'From: $_fromDate',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 8,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const Key('alt_to_date_btn'),
                          onPressed: _submitting
                              ? null
                              : () => _pickDate(isFrom: false),
                          icon: const Icon(Icons.calendar_today, size: 14),
                          label: Text(
                            'To: $_toDate',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 8,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_options.isEmpty) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.orange.shade200),
                      ),
                      child: const Text(
                        'No alternative products available in this category.',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ] else ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<int?>(
                      key: const Key('alt_product_dropdown'),
                      initialValue: _selectedSubServiceId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Select Alternative Product',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: _options.map((o) {
                        final id = (o['sub_service_id'] as num).toInt();
                        final isInactive =
                            o['is_active'] == 0 || o['is_active'] == false;
                        final name = (o['product_name'] ?? 'Product').toString();
                        return DropdownMenuItem<int?>(
                          value: id,
                          child: Text(
                            isInactive ? '$name (Inactive)' : name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      }).toList(),
                      onChanged: _submitting
                          ? null
                          : (val) {
                              setState(() {
                                _selectedSubServiceId = val;
                                if (val != null) {
                                  final match = _options.firstWhere(
                                    (o) =>
                                        (o['sub_service_id'] as num).toInt() ==
                                        val,
                                  );
                                  _nameCtrl.text =
                                      (match['product_name'] ?? '').toString();
                                  final pp = match['provider_price'];
                                  if (pp != null) {
                                    _priceCtrl.text = pp.toString();
                                  }
                                }
                              });
                            },
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('alt_product_name_field'),
                    controller: _nameCtrl,
                    enabled: !_submitting,
                    decoration: const InputDecoration(
                      labelText: 'Alternative Product Name / Brand',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('alt_product_price_field'),
                    controller: _priceCtrl,
                    enabled: !_submitting,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Alternative Price',
                      prefixText: 'Rs. ',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  if (diff != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Price Difference: ${diff >= 0 ? '+' : '-'}${PriceRevisionsHandler.formatRs(diff.abs())}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: diff > 0
                            ? Colors.orange.shade900
                            : Colors.green.shade800,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('alt_product_explanation_field'),
                    controller: _explanationCtrl,
                    enabled: !_submitting,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Explanation (optional)',
                      hintText: 'Why is the original product unavailable?',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      style: TextStyle(color: Colors.red.shade700, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          key: const Key('alt_product_submit_btn'),
          onPressed: _loading || _submitting ? null : _submit,
          child: Text(_submitting ? 'Sending...' : 'Send Suggestion'),
        ),
      ],
    );
  }
}
