import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/ad_feature_config.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../login_screen.dart';
import 'admin_announcements_screen.dart';

typedef AdminApiGetFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

typedef AdminApiPostFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

typedef AdminApiPutFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

class AdminDashboard extends StatefulWidget {
  final AdminApiGetFn? apiGet;
  final AdminApiPostFn? apiPost;
  final AdminApiPutFn? apiPut;

  const AdminDashboard({
    super.key,
    this.apiGet,
    this.apiPost,
    this.apiPut,
  });

  @override
  State<AdminDashboard> createState() => _AdminDashboardState();
}

class _AdminDashboardState extends State<AdminDashboard> {
  final TextEditingController _priceController = TextEditingController();
  final TextEditingController _limitController = TextEditingController();

  bool _isLoading = true;
  bool _isSavingSettings = false;
  bool _isProcessingAction = false;
  String? _errorMessage;
  bool _pricingAvailable = false;
  List<Map<String, dynamic>> _requests = [];
  Timer? _clockTickTimer;

  bool get _isAuthorizedAdmin =>
      (currentUser?.role ?? '').trim().toUpperCase() == 'ADMIN';

  Map<String, String> get _adminHeaders => {
        if (currentUser?.userId != null)
          'x-user-id': currentUser!.userId.toString(),
      };

  @override
  void initState() {
    super.initState();
    AppClockService.instance.clockVersionNotifier.addListener(_onAppClockChanged);
    _clockTickTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
    if (_isAuthorizedAdmin && isAdsFeatureEnabled) {
      _loadAll();
    } else {
      _isLoading = false;
    }
  }

  void _onAppClockChanged() {
    if (!mounted) return;
    if (_isAuthorizedAdmin && isAdsFeatureEnabled) {
      _loadAll();
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _clockTickTimer?.cancel();
    AppClockService.instance.clockVersionNotifier.removeListener(_onAppClockChanged);
    _priceController.dispose();
    _limitController.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final getter = widget.apiGet ??
          (e, {queryParameters, headers}) => ApiService.get(
                e,
                queryParameters: queryParameters,
                headers: headers,
              );
      final settingsRes = await getter('/api/ads/settings');
      final requestsRes = await getter(
        '/api/ads/requests',
        queryParameters: {
          if (currentUser?.userId != null)
            'user_id': currentUser!.userId.toString(),
        },
        headers: _adminHeaders,
      );

      final settings = settingsRes is Map && settingsRes['settings'] is Map
          ? Map<String, dynamic>.from(settingsRes['settings'] as Map)
          : <String, dynamic>{};

      final rawPrice = settings['price_per_day'];
      final rawLimit = settings['daily_display_limit'];

      final reqList = requestsRes is Map && requestsRes['requests'] is List
          ? (requestsRes['requests'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : <Map<String, dynamic>>[];

      if (!mounted) return;
      setState(() {
        _pricingAvailable = settings['pricing_available'] == true;
        _priceController.text =
            rawPrice != null ? _formatNumber(rawPrice) : '';
        _limitController.text = rawLimit != null ? rawLimit.toString() : '2';
        _requests = reqList;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
        _isLoading = false;
      });
    }
  }

  Future<void> _saveSettings() async {
    if (_isSavingSettings) return;
    final price = double.tryParse(_priceController.text.trim());
    final limit = int.tryParse(_limitController.text.trim());
    if (price == null || price <= 0) {
      _showSnack('Enter a valid price per day greater than 0.');
      return;
    }
    if (limit == null || limit < 1 || limit > 50) {
      _showSnack('Daily display limit must be between 1 and 50.');
      return;
    }

    setState(() => _isSavingSettings = true);
    try {
      final putter = widget.apiPut ??
          (e, {body, headers}) => ApiService.put(
                e,
                body: body,
                headers: headers,
              );
      await putter(
        '/api/ads/settings',
        body: {
          'price_per_day': price,
          'daily_display_limit': limit,
          'admin_user_id': currentUser?.userId,
        },
        headers: _adminHeaders,
      );
      if (!mounted) return;
      _showSnack('Advertisement settings saved.');
      await _loadAll();
    } catch (e) {
      if (!mounted) return;
      _showSnack(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _isSavingSettings = false);
    }
  }

  Future<void> _showReviewRequestDialog(
    Map<String, dynamic> req, {
    required bool isAccept,
  }) async {
    if (_isProcessingAction) return;
    final adRequestId = req['ad_request_id'];
    final serviceName =
        (req['subservice_name'] ?? req['service_name'] ?? 'Service').toString();
    final providerName = (req['provider_name'] ?? 'Provider').toString();
    final durationDays = req['duration_days'];
    final rate = req['rate_per_day_snapshot'];
    final calcAmount = req['calculated_amount'];

    final poster = widget.apiPost ??
        (e, {body, headers}) => ApiService.post(
              e,
              body: body,
              headers: headers,
            );

    final succeeded = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AdminReviewDialog(
        title: isAccept
            ? 'Accept & Request Payment'
            : 'Reject Advertisement Request',
        subtitle: '$providerName — $serviceName ($durationDays days)',
        infoLines: isAccept
            ? ['Rate: Rs. ${_formatNumber(rate)} / day × $durationDays days']
            : const [],
        fixedAmountLabel: isAccept ? 'Rs. ${_formatNumber(calcAmount)}' : null,
        textFieldLabel: isAccept
            ? 'Optional message to Provider'
            : 'Reason for rejection (optional)',
        confirmText: isAccept ? 'Send Payment Request' : 'Reject Request',
        confirmColor:
            isAccept ? const Color(0xFF1976D2) : Colors.red.shade600,
        onSubmit: (noteText) async {
          await poster(
            '/api/ads/requests/$adRequestId/review',
            body: {
              'admin_user_id': currentUser?.userId,
              'action': isAccept ? 'accept' : 'reject',
              'message': noteText,
            },
            headers: _adminHeaders,
          );
        },
      ),
    );

    if (succeeded != true || !mounted) return;
    _showSnack(
      isAccept
          ? 'Payment request sent to $providerName.'
          : 'Advertisement request rejected.',
    );
    await _loadAll();
  }

  Future<void> _showReviewPaymentDialog(
    Map<String, dynamic> req, {
    required bool isApprove,
  }) async {
    if (_isProcessingAction) return;
    final adRequestId = req['ad_request_id'];
    final serviceName =
        (req['subservice_name'] ?? req['service_name'] ?? 'Service').toString();
    final providerName = (req['provider_name'] ?? 'Provider').toString();
    final amount = req['final_amount'] ?? req['calculated_amount'];
    final durationDays = req['duration_days'];

    final poster = widget.apiPost ??
        (e, {body, headers}) => ApiService.post(
              e,
              body: body,
              headers: headers,
            );

    final succeeded = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AdminReviewDialog(
        title: isApprove
            ? 'Approve Payment & Activate Ad'
            : 'Reject Payment',
        subtitle: '$providerName — $serviceName',
        infoLines: [
          'Amount: Rs. ${_formatNumber(amount)} ($durationDays days)',
          isApprove
              ? 'Approving will activate the advertisement for $durationDays days starting now. No money is transferred through this app.'
              : 'Provider will be notified and can resubmit payment confirmation on this same request.',
        ],
        textFieldLabel: isApprove
            ? 'Approval note (optional)'
            : 'Rejection reason (recommended)',
        confirmText: isApprove ? 'Approve & Activate' : 'Reject Payment',
        confirmColor:
            isApprove ? Colors.green.shade700 : Colors.red.shade600,
        onSubmit: (noteText) async {
          await poster(
            '/api/ads/requests/$adRequestId/payment-review',
            body: {
              'admin_user_id': currentUser?.userId,
              'action': isApprove ? 'approve' : 'reject',
              'reason': noteText,
            },
            headers: _adminHeaders,
          );
        },
      ),
    );

    if (succeeded != true || !mounted) return;
    _showSnack(
      isApprove
          ? 'Payment approved. Advertisement is now Active.'
          : 'Payment rejected. Provider can resubmit payment confirmation.',
    );
    await _loadAll();
  }

  void _logout() {
    currentUser = null;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => const LoginScreen(),
      ),
      (route) => false,
    );
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _formatNumber(dynamic raw) {
    if (raw == null) return '0';
    final n = double.tryParse(raw.toString());
    if (n == null) return raw.toString();
    if (n == n.roundToDouble()) return n.round().toString();
    return n.toStringAsFixed(2);
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'Active':
        return Colors.green.shade700;
      case 'Pending Admin Review':
        return Colors.orange.shade800;
      case 'Waiting for Demo Payment':
        return Colors.blue.shade700;
      case 'Payment Submitted — Waiting for Admin Approval':
        return Colors.purple.shade700;
      case 'Rejected':
      case 'Payment Rejected':
        return Colors.red.shade700;
      case 'Expired':
      default:
        return Colors.grey.shade700;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!isAdsFeatureEnabled) {
      return Scaffold(
        appBar: AppBar(title: const Text('Admin Dashboard')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Admin and Advertisement features are currently disabled.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16),
            ),
          ),
        ),
      );
    }

    if (!_isAuthorizedAdmin) {
      return Scaffold(
        appBar: AppBar(title: const Text('Admin Dashboard')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Unauthorized: Admin role is required to access this screen.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FB),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1565C0),
        foregroundColor: Colors.white,
        title: const Text(
          'Admin Dashboard',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          if (isAdsFeatureEnabled)
            IconButton(
              tooltip: 'Announcements',
              icon: const Icon(Icons.campaign_outlined),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const AdminAnnouncementsScreen(),
                  ),
                );
              },
            ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _isLoading ? null : _loadAll,
          ),
          IconButton(
            tooltip: 'Logout',
            icon: const Icon(Icons.logout),
            onPressed: _logout,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _errorMessage != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _errorMessage!,
                          style: const TextStyle(color: Colors.red),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 12),
                        ElevatedButton(
                          onPressed: _loadAll,
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _loadAll,
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      _buildSharedAppClockBanner(),
                      const SizedBox(height: 10),
                      _buildDemoBanner(isAdsFeatureEnabled),
                      const SizedBox(height: 12),
                      _buildSettingsCard(),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Advertisement Requests',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          Text(
                            '${_requests.length} total',
                            style: TextStyle(color: Colors.grey.shade700),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (_requests.isEmpty)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              'No advertisement requests yet.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Colors.grey.shade700),
                            ),
                          ),
                        )
                      else
                        ..._requests.map(_buildRequestCard),
                    ],
                  ),
                ),
    );
  }

  String _formatSharedAppDateTime(DateTime dt) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final h24 = dt.hour;
    final h12 = h24 % 12 == 0 ? 12 : h24 % 12;
    final amPm = h24 >= 12 ? 'PM' : 'AM';
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${dt.day} ${months[dt.month - 1]} ${dt.year} • $h12:$mm $amPm';
  }

  String _formatIsoDate(String raw) {
    final parsed = DateTime.tryParse(raw.trim());
    if (parsed == null) {
      return raw.length >= 10 ? raw.substring(0, 10) : raw;
    }
    final local = parsed.isUtc ? parsed.toLocal() : parsed;
    final mm = local.month.toString().padLeft(2, '0');
    final dd = local.day.toString().padLeft(2, '0');
    return '${local.year}-$mm-$dd';
  }

  /// Read-only display of the shared App Date & Time used by Resident, Provider,
  /// and Admin advertisement business logic. Does NOT expose an Admin clock editor.
  Widget _buildSharedAppClockBanner() {
    return ValueListenableBuilder<AppClockState>(
      valueListenable: AppClockService.instance.stateNotifier,
      builder: (context, _, _) {
        final now = AppClockService.instance.now;
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.blue.shade50,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.blue.shade200),
          ),
          child: Row(
            children: [
              Icon(Icons.schedule, color: Colors.blue.shade800, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'App Date & Time: ${_formatSharedAppDateTime(now)}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Colors.blue.shade900,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDemoBanner(bool adsEnabled) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: adsEnabled ? const Color(0xFFE3F2FD) : Colors.amber.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: adsEnabled ? const Color(0xFF90CAF9) : Colors.amber.shade300,
        ),
      ),
     /* child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline,
            color: adsEnabled ? const Color(0xFF1565C0) : Colors.amber.shade900,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              adsEnabled
                  ? 'Offline Admin Panel — Advertisement payments are handled manually for confirmation. No money is transferred through this app.'
                  : 'Advertisement feature is currently OFF. Existing campaigns continue expiring normally and no records are deleted.',
              style: TextStyle(
                fontSize: 13,
                color: adsEnabled
                    ? const Color(0xFF0D47A1)
                    : Colors.amber.shade900,
              ),
            ),
          ),
        ],
      ),*/  
    );
  }

  Widget _buildSettingsCard() {
    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Advertisement Settings',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: _pricingAvailable
                        ? Colors.green.shade50
                        : Colors.orange.shade50,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _pricingAvailable ? 'Pricing Set' : 'Price Not Set',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: _pricingAvailable
                          ? Colors.green.shade800
                          : Colors.orange.shade900,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              'Price per day (Rs.)',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF334155),
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _priceController,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                hintText: 'e.g. 100',
                prefixIcon: Icon(Icons.payments_outlined),
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Daily views per resident, per ad',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF334155),
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _limitController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                hintText: 'e.g. 2',
                prefixIcon: Icon(Icons.visibility_outlined),
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _isSavingSettings ? null : _saveSettings,
                icon: const Icon(Icons.save),
                label: Text(
                  _isSavingSettings ? 'Saving...' : 'Save Settings',
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1565C0),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRequestCard(Map<String, dynamic> req) {
    final status = (req['status'] ?? '').toString();
    final color = _statusColor(status);
    final providerName = (req['provider_name'] ?? 'Provider').toString();
    final serviceName =
        (req['subservice_name'] ?? req['service_name'] ?? 'Service').toString();
    final durationDays = req['duration_days'] ?? 0;
    final rate = req['rate_per_day_snapshot'];
    final calcAmount = req['final_amount'] ?? req['calculated_amount'];
    final adminMsg = (req['admin_message'] ?? '').toString().trim();
    final payNote = (req['latest_payment_note'] ?? '').toString().trim();
    final activatedAt = (req['activated_at'] ?? '').toString().trim();
    final expiresAt = (req['expires_at'] ?? '').toString().trim();

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Provider: $providerName',
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: Color(0xFF1E293B),
              ),
            ),
            const SizedBox(height: 3),
            Text(
              'Service: $serviceName',
              style: const TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF334155),
              ),
            ),
            const SizedBox(height: 8),
            // Status badge on its own line so long statuses never squeeze names
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: color.withValues(alpha: 0.3)),
              ),
              child: Text(
                'Status: $status',
                softWrap: true,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ),
            const Divider(height: 18),
            Text(
              'Duration: $durationDays days',
              style: TextStyle(fontSize: 13.5, color: Colors.grey.shade800),
            ),
            const SizedBox(height: 3),
            Text(
              'Price per day: Rs. ${_formatNumber(rate)}',
              style: TextStyle(fontSize: 13.5, color: Colors.grey.shade800),
            ),
            const SizedBox(height: 3),
            Text(
              'Total amount: Rs. ${_formatNumber(calcAmount)}',
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: Color(0xFF1565C0),
              ),
            ),
            if (activatedAt.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                'Start date: ${_formatIsoDate(activatedAt)}',
                style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
              ),
            ],
            if (expiresAt.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                'End date: ${_formatIsoDate(expiresAt)}',
                style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
              ),
            ],
            if (adminMsg.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                "Admin's note:",
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey.shade800,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                adminMsg,
                style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
              ),
            ],
            if (payNote.isNotEmpty && payNote != adminMsg) ...[
              const SizedBox(height: 6),
              Text(
                'Payment note: $payNote',
                style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
              ),
            ],
            if (status == 'Pending Admin Review') ...[
              const SizedBox(height: 12),
              _buildActionButtons(
                secondary: OutlinedButton(
                  onPressed: _isProcessingAction
                      ? null
                      : () => _showReviewRequestDialog(
                            req,
                            isAccept: false,
                          ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red.shade700,
                  ),
                  child: const Text('Reject'),
                ),
                primary: ElevatedButton(
                  onPressed: _isProcessingAction
                      ? null
                      : () => _showReviewRequestDialog(
                            req,
                            isAccept: true,
                          ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1565C0),
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Request Payment'),
                ),
              ),
            ] else if (status ==
                'Payment Submitted — Waiting for Admin Approval') ...[
              const SizedBox(height: 12),
              _buildActionButtons(
                secondary: OutlinedButton(
                  onPressed: _isProcessingAction
                      ? null
                      : () => _showReviewPaymentDialog(
                            req,
                            isApprove: false,
                          ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red.shade700,
                  ),
                  child: const Text('Reject Payment'),
                ),
                primary: ElevatedButton(
                  onPressed: _isProcessingAction
                      ? null
                      : () => _showReviewPaymentDialog(
                            req,
                            isApprove: true,
                          ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green.shade700,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Approve & Activate'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Stacks action buttons vertically on narrow widths or large text scales
  /// so labels never wrap awkwardly or overflow.
  Widget _buildActionButtons({
    required Widget secondary,
    required Widget primary,
  }) {
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(
      builder: (context, constraints) {
        final stackVertically = constraints.maxWidth < 310 || textScale > 1.25;
        if (stackVertically) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              primary,
              const SizedBox(height: 8),
              secondary,
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: secondary),
            const SizedBox(width: 8),
            Expanded(child: primary),
          ],
        );
      },
    );
  }
}

/// Owns its [TextEditingController] so disposal happens strictly after the
/// dialog route exit animation completes and the [TextField] unmounts.
class _AdminReviewDialog extends StatefulWidget {
  final String title;
  final String subtitle;
  final List<String> infoLines;
  final String? fixedAmountLabel;
  final String textFieldLabel;
  final String confirmText;
  final Color confirmColor;
  final Future<void> Function(String noteText) onSubmit;

  const _AdminReviewDialog({
    required this.title,
    required this.subtitle,
    this.infoLines = const [],
    this.fixedAmountLabel,
    required this.textFieldLabel,
    required this.confirmText,
    required this.confirmColor,
    required this.onSubmit,
  });

  @override
  State<_AdminReviewDialog> createState() => _AdminReviewDialogState();
}

class _AdminReviewDialogState extends State<_AdminReviewDialog> {
  final TextEditingController _noteCtrl = TextEditingController();
  bool _submitting = false;
  String? _inlineError;

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleConfirm() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _inlineError = null;
    });
    try {
      await widget.onSubmit(_noteCtrl.text.trim());
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _inlineError = e.toString().replaceFirst('Exception: ', '');
      });
    }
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
            Text(
              widget.subtitle,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (widget.infoLines.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final line in widget.infoLines) ...[
                Text(
                  line,
                  style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
                ),
                const SizedBox(height: 6),
              ],
            ],
            if (widget.fixedAmountLabel != null) ...[
              const SizedBox(height: 4),
              TextFormField(
                initialValue: widget.fixedAmountLabel,
                readOnly: true,
                decoration: const InputDecoration(
                  labelText: 'Calculated Amount (Fixed)',
                  border: OutlineInputBorder(),
                  filled: true,
                  helperText:
                      'Fixed from saved rate × days. No money is transferred through this app.',
                ),
              ),
              const SizedBox(height: 12),
            ],
            const SizedBox(height: 4),
            TextField(
              controller: _noteCtrl,
              enabled: !_submitting,
              maxLines: 3,
              decoration: InputDecoration(
                labelText: widget.textFieldLabel,
                border: const OutlineInputBorder(),
              ),
            ),
            if (_inlineError != null && _inlineError!.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                _inlineError!,
                style: TextStyle(
                  color: Colors.red.shade700,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: widget.confirmColor,
            foregroundColor: Colors.white,
          ),
          onPressed: _submitting ? null : _handleConfirm,
          child: Text(_submitting ? 'Sending...' : widget.confirmText),
        ),
      ],
    );
  }
}
