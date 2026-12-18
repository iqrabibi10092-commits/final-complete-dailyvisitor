import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../services/global.dart';
import '../services/service_schedule_helper.dart';

typedef MonthlyHistoryApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

class MonthlyDeliveryHistorySection extends StatefulWidget {
  final int requestId;
  final List<Map<String, dynamic>> fallbackVisits;
  final MonthlyHistoryApiGet? apiGet;

  const MonthlyDeliveryHistorySection({
    super.key,
    required this.requestId,
    this.fallbackVisits = const [],
    this.apiGet,
  });

  @override
  State<MonthlyDeliveryHistorySection> createState() =>
      _MonthlyDeliveryHistorySectionState();
}

class _MonthlyDeliveryHistorySectionState
    extends State<MonthlyDeliveryHistorySection> {
  static const List<String> _monthNames = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  late String _selectedMonth; // YYYY-MM
  bool _isLoading = true;
  String? _error;
  int _totalCompleted = 0;
  int _totalUnable = 0;
  int _totalPending = 0;
  List<Map<String, dynamic>> _records = [];

  @override
  void initState() {
    super.initState();
    final now = ServiceScheduleHelper.getNow();
    _selectedMonth =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final getter = widget.apiGet ??
          (endpoint, {queryParameters, headers}) => ApiService.get(
                endpoint,
                queryParameters: queryParameters,
                headers: headers,
              );
      final userId = currentUser?.userId;
      final res = await getter(
        '/api/subscriptions/${widget.requestId}/monthly-history',
        queryParameters: {'month': _selectedMonth},
        headers: userId != null ? {'x-user-id': '$userId'} : null,
      );

      if (!mounted) return;
      if (res is Map && res['success'] == true && res['summary'] is Map) {
        final summary = Map<String, dynamic>.from(res['summary'] as Map);
        final rawRecords = (res['records'] as List? ?? [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();

        setState(() {
          _totalCompleted = _toInt(summary['total_completed']);
          _totalUnable = _toInt(summary['total_unable']);
          _totalPending = _toInt(summary['total_pending']);
          _records = rawRecords;
          _isLoading = false;
        });
        return;
      }

      _applyFallbackFromVisits();
    } catch (e) {
      if (!mounted) return;
      if (widget.fallbackVisits.isNotEmpty) {
        _applyFallbackFromVisits();
      } else {
        setState(() {
          _isLoading = false;
          _error = 'Could not load monthly history.';
        });
      }
    }
  }

  void _applyFallbackFromVisits() {
    final seenDates = <String>{};
    final filtered = <Map<String, dynamic>>[];
    int completed = 0;
    int unable = 0;
    int pending = 0;

    for (final v in widget.fallbackVisits) {
      final rawDate = (v['date'] ?? v['service_date'] ?? '').toString().trim();
      if (rawDate.length < 7) continue;
      final dateStr = rawDate.substring(0, rawDate.length >= 10 ? 10 : rawDate.length);
      if (!dateStr.startsWith('$_selectedMonth-')) continue;
      if (!seenDates.add(dateStr)) continue;

      final rawStatus = (v['status'] ?? '').toString().trim();
      if (rawStatus.isEmpty) continue;
      final lower = rawStatus.toLowerCase();
      String canonical = rawStatus;
      if (lower == 'completed') {
        canonical = 'Completed';
        completed++;
      } else if (lower == 'unable') {
        canonical = 'Unable';
        unable++;
      } else if (lower == 'pending') {
        canonical = 'Pending';
        pending++;
      }

      filtered.add({
        'date': dateStr,
        'status': canonical,
        'reason': (v['unable_reason'] ?? v['reason'] ?? '').toString().trim(),
      });
    }

    filtered.sort((a, b) => (b['date'] ?? '').compareTo(a['date'] ?? ''));

    setState(() {
      _totalCompleted = completed;
      _totalUnable = unable;
      _totalPending = pending;
      _records = filtered;
      _isLoading = false;
    });
  }

  int _toInt(dynamic val) {
    if (val is int) return val;
    return int.tryParse(val?.toString() ?? '0') ?? 0;
  }

  void _shiftMonth(int delta) {
    final parts = _selectedMonth.split('-').map(int.tryParse).toList();
    if (parts.length != 2 || parts[0] == null || parts[1] == null) return;
    final dt = DateTime(parts[0]!, parts[1]! + delta, 1);
    final nextMonth =
        '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}';
    setState(() {
      _selectedMonth = nextMonth;
    });
    _loadHistory();
  }

  String _formatMonthLabel(String ym) {
    final parts = ym.split('-').map(int.tryParse).toList();
    if (parts.length != 2 || parts[0] == null || parts[1] == null) return ym;
    final mIdx = parts[1]! - 1;
    if (mIdx < 0 || mIdx >= _monthNames.length) return ym;
    return '${_monthNames[mIdx]} ${parts[0]}';
  }

  String _formatDateWithWeekday(String dateStr) {
    try {
      final dt = DateTime.parse(dateStr);
      final dayName = ServiceScheduleHelper.dayNames[dt.weekday - 1];
      return '$dayName, $dateStr';
    } catch (_) {
      return dateStr;
    }
  }

  @override
  Widget build(BuildContext context) {
    final monthLabel = _formatMonthLabel(_selectedMonth);

    return Container(
      key: const Key('monthly_delivery_history_section'),
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.calendar_month_outlined,
                color: Colors.blue,
                size: 20,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Monthly Delivery History',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Month selector bar (previous / current / next)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  key: const Key('history_prev_month_button'),
                  icon: const Icon(Icons.chevron_left),
                  tooltip: 'Previous Month',
                  visualDensity: VisualDensity.compact,
                  onPressed: _isLoading ? null : () => _shiftMonth(-1),
                ),
                Text(
                  monthLabel,
                  key: const Key('history_selected_month_label'),
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF1E293B),
                  ),
                ),
                IconButton(
                  key: const Key('history_next_month_button'),
                  icon: const Icon(Icons.chevron_right),
                  tooltip: 'Next Month',
                  visualDensity: VisualDensity.compact,
                  onPressed: _isLoading ? null : () => _shiftMonth(1),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          if (_isLoading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (_error != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.red.shade200),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _error!,
                      style: TextStyle(fontSize: 12.5, color: Colors.red.shade700),
                    ),
                  ),
                  TextButton(
                    onPressed: _loadHistory,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            )
          else ...[
            // Monthly Summary Cards
            Row(
              children: [
                _summaryCard(
                  label: 'Completed',
                  count: _totalCompleted,
                  bg: const Color(0xFFDCFCE7),
                  fg: const Color(0xFF15803D),
                  border: const Color(0xFF86EFAC),
                ),
                const SizedBox(width: 8),
                _summaryCard(
                  label: 'Unable',
                  count: _totalUnable,
                  bg: const Color(0xFFFEE2E2),
                  fg: const Color(0xFFB91C1C),
                  border: const Color(0xFFFCA5A5),
                ),
                const SizedBox(width: 8),
                _summaryCard(
                  label: 'Pending',
                  count: _totalPending,
                  bg: const Color(0xFFFEF3C7),
                  fg: const Color(0xFFB45309),
                  border: const Color(0xFFFDE68A),
                ),
              ],
            ),
            const SizedBox(height: 12),

            if (_records.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Text(
                  'No recorded deliveries for $monthLabel.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Colors.grey.shade600,
                    fontWeight: FontWeight.w500,
                  ),
                  textAlign: TextAlign.center,
                ),
              )
            else
              Column(
                children: _records.map((rec) {
                  final dateStr = (rec['date'] ?? '').toString();
                  final st = (rec['status'] ?? 'Pending').toString();
                  final reason = (rec['reason'] ?? '').toString().trim();
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.event_note_outlined,
                          size: 16,
                          color: Color(0xFF475569),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _formatDateWithWeekday(dateStr),
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF1E293B),
                                ),
                              ),
                              if (reason.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  'Reason: $reason',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        _statusPill(st),
                      ],
                    ),
                  );
                }).toList(),
              ),
          ],
        ],
      ),
    );
  }

  Widget _summaryCard({
    required String label,
    required int count,
    required Color bg,
    required Color fg,
    required Color border,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: border),
        ),
        child: Column(
          children: [
            Text(
              '$count',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: fg,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusPill(String status) {
    final lower = status.trim().toLowerCase();
    final Color bg;
    final Color fg;
    if (lower == 'completed') {
      bg = const Color(0xFFDCFCE7);
      fg = const Color(0xFF15803D);
    } else if (lower == 'unable' || lower == 'cancelled') {
      bg = const Color(0xFFFEE2E2);
      fg = const Color(0xFFB91C1C);
    } else if (lower == 'in progress' || lower == 'arrived') {
      bg = const Color(0xFFDBEAFE);
      fg = const Color(0xFF1D4ED8);
    } else {
      bg = const Color(0xFFFEF3C7);
      fg = const Color(0xFFB45309);
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        status,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.bold,
          color: fg,
        ),
      ),
    );
  }
}
