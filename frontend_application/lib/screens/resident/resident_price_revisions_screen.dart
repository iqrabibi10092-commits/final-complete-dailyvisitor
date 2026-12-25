import 'package:flutter/material.dart';

import '../../local_backend/features/price_revisions_feature.dart';
import '../../services/api_service.dart';

typedef ResidentPriceRevisionApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});

class ResidentPriceRevisionsScreen extends StatefulWidget {
  final ResidentPriceRevisionApiGet? apiGet;

  const ResidentPriceRevisionsScreen({super.key, this.apiGet});

  @override
  State<ResidentPriceRevisionsScreen> createState() =>
      _ResidentPriceRevisionsScreenState();
}

class _ResidentPriceRevisionsScreenState
    extends State<ResidentPriceRevisionsScreen> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _revisions = [];

  ResidentPriceRevisionApiGet get _get =>
      widget.apiGet ??
      (e, {queryParameters}) =>
          ApiService.get(e, queryParameters: queryParameters);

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
      final res = await _get('/api/price-revisions/resident');
      if (!mounted) return;
      final list = (res is Map && res['revisions'] is List)
          ? (res['revisions'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
          : <Map<String, dynamic>>[];
      setState(() {
        _revisions = list;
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
          : _error != null
          ? Center(child: Text(_error!))
          : _revisions.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'No price revisions announced for your active subscriptions.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey.shade700),
                ),
              ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView.builder(
                padding: const EdgeInsets.all(14),
                itemCount: _revisions.length,
                itemBuilder: (context, index) {
                  final r = _revisions[index];
                  final status = (r['status'] ?? 'Scheduled').toString();
                  final isApplied = status == 'Applied';
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  (r['service_name'] ?? 'Service').toString(),
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: isApplied
                                      ? Colors.green.shade50
                                      : Colors.orange.shade50,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  isApplied ? 'Active' : 'Upcoming',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: isApplied
                                        ? Colors.green.shade800
                                        : Colors.orange.shade900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Provider: ${r['provider_name'] ?? ''}',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Colors.blueGrey.shade700,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Previous Price: ${PriceRevisionsHandler.formatRs((r['previous_price'] as num?) ?? 0)}',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Colors.grey.shade700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${isApplied ? 'Updated Price' : 'Upcoming Price'}: ${PriceRevisionsHandler.formatRs((r['new_price'] as num?) ?? 0)}',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Effective from ${PriceRevisionsHandler.formatReadableDate((r['effective_date'] ?? '').toString())}',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Colors.grey.shade700,
                            ),
                          ),
                          if ((r['note'] ?? '')
                              .toString()
                              .trim()
                              .isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              'Note: ${r['note']}',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey.shade700,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
    );
  }
}
