import 'package:flutter/material.dart';

import '../../local_backend/features/price_revisions_feature.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';

typedef PriceRevisionApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});

typedef PriceRevisionApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
});

class ProviderPriceRevisionsScreen extends StatefulWidget {
  final PriceRevisionApiGet? apiGet;
  final PriceRevisionApiPost? apiPost;

  const ProviderPriceRevisionsScreen({super.key, this.apiGet, this.apiPost});

  @override
  State<ProviderPriceRevisionsScreen> createState() =>
      _ProviderPriceRevisionsScreenState();
}

class _ProviderPriceRevisionsScreenState
    extends State<ProviderPriceRevisionsScreen> {
  final _priceController = TextEditingController();
  final _noteController = TextEditingController();

  bool _loading = true;
  bool _submitting = false;
  bool _replaceExisting = false;
  String? _error;

  List<Map<String, dynamic>> _offerings = [];
  List<Map<String, dynamic>> _revisions = [];
  int? _selectedOfferingId;
  DateTime? _effectiveDate;

  PriceRevisionApiGet get _get =>
      widget.apiGet ??
      (e, {queryParameters}) =>
          ApiService.get(e, queryParameters: queryParameters);

  PriceRevisionApiPost get _post =>
      widget.apiPost ?? (e, {body}) => ApiService.post(e, body: body);

  Map<String, dynamic>? get _selectedOffering {
    if (_selectedOfferingId == null) return null;
    for (final o in _offerings) {
      if (o['provider_offering_id'] == _selectedOfferingId) return o;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _effectiveDate = AppClockService.instance.now.add(const Duration(days: 7));
    _load();
  }

  @override
  void dispose() {
    _priceController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  String _isoDate(DateTime dt) =>
      '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final offRes = await _get('/api/price-revisions/provider/offerings');
      final revRes = await _get('/api/price-revisions/provider');
      if (!mounted) return;
      final offs = (offRes is Map && offRes['offerings'] is List)
          ? (offRes['offerings'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
          : <Map<String, dynamic>>[];
      final revs = (revRes is Map && revRes['revisions'] is List)
          ? (revRes['revisions'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
          : <Map<String, dynamic>>[];
      setState(() {
        _offerings = offs;
        _revisions = revs;
        _selectedOfferingId =
            offs.any((o) => o['provider_offering_id'] == _selectedOfferingId)
            ? _selectedOfferingId
            : (offs.isNotEmpty
                  ? offs.first['provider_offering_id'] as int?
                  : null);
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

  Future<void> _pickDate() async {
    final tomorrow = AppClockService.instance.now.add(const Duration(days: 1));
    final initial =
        (_effectiveDate != null && !_effectiveDate!.isBefore(tomorrow))
        ? _effectiveDate!
        : tomorrow;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: tomorrow,
      lastDate: tomorrow.add(const Duration(days: 365)),
    );
    if (picked != null && mounted) {
      setState(() => _effectiveDate = picked);
    }
  }

  Future<void> _announce() async {
    final offering = _selectedOffering;
    if (offering == null) {
      setState(() => _error = 'Please select an active service.');
      return;
    }
    final newPrice = double.tryParse(_priceController.text.trim());
    if (newPrice == null || newPrice <= 0) {
      setState(() => _error = 'New revised price must be greater than zero.');
      return;
    }
    if (_effectiveDate == null) {
      setState(() => _error = 'Please select a future effective date.');
      return;
    }
    final iso = _isoDate(_effectiveDate!);
    final currentPrice = (offering['unit_price'] as num?)?.toDouble() ?? 0;
    final svcName = (offering['service_name'] ?? 'Service').toString();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Price Revision'),
        content: Text(
          'Announce revised price for $svcName:\n\n'
          'Current Price: ${PriceRevisionsHandler.formatRs(currentPrice)}\n'
          'New Price: ${PriceRevisionsHandler.formatRs(newPrice)}\n'
          'Effective Date: ${PriceRevisionsHandler.formatReadableDate(iso)}\n\n'
          'All active subscribed residents will be notified immediately. '
          'The old price remains active until the effective date.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Announce'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final res = await _post(
        '/api/price-revisions',
        body: {
          'provider_offering_id': offering['provider_offering_id'],
          'new_price': newPrice,
          'effective_date': iso,
          'note': _noteController.text.trim(),
          'replace_existing': _replaceExisting,
        },
      );
      if (!mounted) return;
      _priceController.clear();
      _noteController.clear();
      setState(() {
        _submitting = false;
        _replaceExisting = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            (res is Map ? res['message'] : null)?.toString() ??
                'Price revision announced.',
          ),
          backgroundColor: Colors.green,
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'Applied':
        return Colors.green.shade700;
      case 'Superseded':
        return Colors.grey.shade600;
      default:
        return Colors.orange.shade800;
    }
  }

  @override
  Widget build(BuildContext context) {
    final offering = _selectedOffering;
    final currentPrice = (offering?['unit_price'] as num?)?.toDouble() ?? 0;

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text(
          'Price Revisions',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            'Announce Revised Price',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 12),
                          if (_offerings.isEmpty)
                            Text(
                              'No active services found for price revision.',
                              style: TextStyle(color: Colors.grey.shade700),
                            )
                          else ...[
                            DropdownButtonFormField<int>(
                              initialValue: _selectedOfferingId,
                              isExpanded: true,
                              decoration: InputDecoration(
                                labelText: 'Service',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              items: _offerings.map((o) {
                                final id = o['provider_offering_id'] as int;
                                final name = (o['service_name'] ?? 'Service')
                                    .toString();
                                final cat = (o['category_name'] ?? '')
                                    .toString();
                                return DropdownMenuItem(
                                  value: id,
                                  child: Text(
                                    cat.isNotEmpty ? '$cat – $name' : name,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                );
                              }).toList(),
                              onChanged: _submitting
                                  ? null
                                  : (v) =>
                                        setState(() => _selectedOfferingId = v),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Current Price: ${PriceRevisionsHandler.formatRs(currentPrice)}',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Colors.blue.shade800,
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _priceController,
                              enabled: !_submitting,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: InputDecoration(
                                labelText: 'New Revised Price (Rs.)',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              onPressed: _submitting ? null : _pickDate,
                              icon: const Icon(Icons.calendar_today, size: 18),
                              label: Text(
                                _effectiveDate != null
                                    ? 'Effective Date: ${PriceRevisionsHandler.formatReadableDate(_isoDate(_effectiveDate!))}'
                                    : 'Select Effective Date',
                              ),
                            ),
                            const SizedBox(height: 10),
                            TextFormField(
                              controller: _noteController,
                              enabled: !_submitting,
                              maxLines: 2,
                              decoration: InputDecoration(
                                labelText: 'Reason / Note (Optional)',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                            CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              value: _replaceExisting,
                              onChanged: _submitting
                                  ? null
                                  : (v) => setState(
                                      () => _replaceExisting = v == true,
                                    ),
                              title: const Text(
                                'Update existing scheduled revision for this date',
                                style: TextStyle(fontSize: 12.5),
                              ),
                            ),
                            if (_error != null) ...[
                              Text(
                                _error!,
                                style: const TextStyle(
                                  color: Colors.red,
                                  fontSize: 12.5,
                                ),
                              ),
                              const SizedBox(height: 8),
                            ],
                            ElevatedButton.icon(
                              onPressed: _submitting ? null : _announce,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.blue,
                                foregroundColor: Colors.white,
                                minimumSize: const Size.fromHeight(46),
                              ),
                              icon: const Icon(Icons.campaign_outlined),
                              label: Text(
                                _submitting
                                    ? 'Announcing...'
                                    : 'Announce Price Revision',
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  const Text(
                    'Price Revision History',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  if (_revisions.isEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          'No price revisions announced yet.',
                          style: TextStyle(color: Colors.grey.shade600),
                        ),
                      ),
                    )
                  else
                    for (final r in _revisions)
                      Card(
                        margin: const EdgeInsets.only(bottom: 10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: ListTile(
                          title: Text(
                            (r['service_name'] ?? 'Service').toString(),
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          subtitle: Text(
                            '${PriceRevisionsHandler.formatRs((r['previous_price'] as num?) ?? 0)} → ${PriceRevisionsHandler.formatRs((r['new_price'] as num?) ?? 0)}\n'
                            'Effective: ${PriceRevisionsHandler.formatReadableDate((r['effective_date'] ?? '').toString())}'
                            '${((r['note'] ?? '').toString().trim().isNotEmpty) ? '\nNote: ${r['note']}' : ''}',
                          ),
                          isThreeLine: true,
                          trailing: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: _statusColor(
                                (r['status'] ?? 'Scheduled').toString(),
                              ).withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              (r['status'] ?? 'Scheduled').toString(),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: _statusColor(
                                  (r['status'] ?? 'Scheduled').toString(),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                ],
              ),
            ),
    );
  }
}
