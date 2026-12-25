import 'package:flutter/material.dart';

import '../../services/api_service.dart';
import '../../services/global.dart';

typedef AdPayApiGetFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

typedef AdPayApiPostFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

/// Clean offline Virtual Wallet payment screen for accepted advertisement requests.
///
/// Shows actual service, duration, amount, current virtual wallet balance, and
/// balance after payment. Allows adding local virtual funds and paying atomically
/// (no real money is transferred).
class AdvertisementPaymentScreen extends StatefulWidget {
  final int adRequestId;
  final AdPayApiGetFn? apiGet;
  final AdPayApiPostFn? apiPost;

  const AdvertisementPaymentScreen({
    super.key,
    required this.adRequestId,
    this.apiGet,
    this.apiPost,
  });

  @override
  State<AdvertisementPaymentScreen> createState() =>
      _AdvertisementPaymentScreenState();
}

class _AdvertisementPaymentScreenState
    extends State<AdvertisementPaymentScreen> {
  bool _isLoading = true;
  bool _isPaying = false;
  String? _errorMessage;

  String _serviceName = '';
  int _durationDays = 0;
  double _amount = 0;
  double _walletBalance = 0;
  bool _canPay = false;
  String _status = '';
  String? _adminMessage;

  Map<String, String> get _headers => {
        if (currentUser?.userId != null)
          'x-user-id': currentUser!.userId.toString(),
      };

  @override
  void initState() {
    super.initState();
    _loadSummary();
  }

  String _fmt(double v) {
    if (v == v.roundToDouble()) return v.round().toString();
    return v.toStringAsFixed(2);
  }

  Future<void> _loadSummary() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      setState(() {
        _isLoading = false;
        _errorMessage = 'Please log in to view payment details.';
      });
      return;
    }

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
      final res = await getter(
        '/api/ads/requests/${widget.adRequestId}/payment-summary',
        queryParameters: {'user_id': '$userId'},
        headers: _headers,
      );
      if (!mounted) return;
      setState(() {
        _serviceName = (res['service_name'] ?? 'Service').toString();
        _durationDays = (res['duration_days'] as num?)?.toInt() ?? 0;
        _amount = (res['amount'] as num?)?.toDouble() ?? 0;
        _walletBalance = (res['wallet_balance'] as num?)?.toDouble() ?? 0;
        _canPay = res['can_pay'] == true;
        _status = (res['status'] ?? '').toString();
        final note = (res['admin_message'] ?? '').toString().trim();
        _adminMessage = note.isNotEmpty ? note : null;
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

  Future<void> _openAddBalanceDialog() async {
    final userId = currentUser?.userId;
    if (userId == null) return;
    final poster = widget.apiPost ??
        (e, {body, headers}) => ApiService.post(
              e,
              body: body,
              headers: headers,
            );

    final updatedBalance = await showDialog<double>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AddVirtualBalanceDialog(
        userId: userId,
        headers: _headers,
        apiPost: poster,
      ),
    );
    if (!mounted || updatedBalance == null) return;
    setState(() {
      _walletBalance = updatedBalance;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Virtual wallet updated: Rs. ${_fmt(updatedBalance)} available.',
        ),
      ),
    );
  }

  Future<void> _pay() async {
    if (_isPaying || !_canPay) return;
    final userId = currentUser?.userId;
    if (userId == null) return;
    if (_walletBalance < _amount) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Insufficient virtual wallet balance. Tap Add Balance to add virtual funds.',
          ),
        ),
      );
      return;
    }

    setState(() => _isPaying = true);
    try {
      final poster = widget.apiPost ??
          (e, {body, headers}) => ApiService.post(
                e,
                body: body,
                headers: headers,
              );
      final res = await poster(
        '/api/ads/requests/${widget.adRequestId}/pay',
        body: {'provider_user_id': userId},
        headers: _headers,
      );
      if (!mounted) return;
      final newBal = (res['wallet_balance'] as num?)?.toDouble();
      final msg = res['message']?.toString() ??
          'Payment submitted — waiting for Admin approval.';
      setState(() {
        if (newBal != null) _walletBalance = newBal;
        _canPay = false;
        _isPaying = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg)),
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isPaying = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final remaining = double.parse((_walletBalance - _amount).toStringAsFixed(2));
    final hasSufficient = _walletBalance >= _amount;

    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FB),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1565C0),
        foregroundColor: Colors.white,
        title: const Text(
          'Advertisement Payment',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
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
                          onPressed: _loadSummary,
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Service & Amount Card
                      Card(
                        elevation: 1,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Advertisement Details',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF1E293B),
                                ),
                              ),
                              const Divider(height: 20),
                              _infoRow('Service', _serviceName),
                              const SizedBox(height: 8),
                              _infoRow('Duration', '$_durationDays days'),
                              const SizedBox(height: 8),
                              _infoRow(
                                'Amount',
                                'Rs. ${_fmt(_amount)}',
                                valueStyle: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF1565C0),
                                ),
                              ),
                              if (_adminMessage != null) ...[
                                const SizedBox(height: 10),
                                Text(
                                  'Admin Note: $_adminMessage',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),

                      // Virtual Wallet Card
                      Card(
                        elevation: 1,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(
                                    Icons.account_balance_wallet_outlined,
                                    color: Color(0xFF1565C0),
                                    size: 20,
                                  ),
                                  const SizedBox(width: 8),
                                  const Expanded(
                                    child: Text(
                                      'Virtual Wallet',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.bold,
                                        color: Color(0xFF1E293B),
                                      ),
                                    ),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed:
                                        _isPaying ? null : _openAddBalanceDialog,
                                    icon: const Icon(Icons.add, size: 16),
                                    label: const Text('Add Balance'),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: const Color(0xFF1565C0),
                                      side: const BorderSide(
                                        color: Color(0xFF1565C0),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const Divider(height: 20),
                              _infoRow(
                                'Virtual wallet balance',
                                'Rs. ${_fmt(_walletBalance)}',
                              ),
                              const SizedBox(height: 8),
                              _infoRow(
                                'Balance after payment',
                                hasSufficient
                                    ? 'Rs. ${_fmt(remaining)}'
                                    : 'Insufficient balance',
                                valueStyle: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: hasSufficient
                                      ? Colors.green.shade700
                                      : Colors.red.shade700,
                                ),
                              ),
                              if (!hasSufficient && _canPay) ...[
                                const SizedBox(height: 10),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: Colors.orange.shade50,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: Colors.orange.shade200,
                                    ),
                                  ),
                                  child: Text(
                                    'Add at least Rs. ${_fmt(_amount - _walletBalance)} in virtual funds to pay for this advertisement.',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: Colors.orange.shade900,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),

                      if (!_canPay) ...[
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.blueGrey.shade50,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            'Status: $_status',
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(height: 14),
                      ],

                      // Actions Row
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: _isPaying
                                  ? null
                                  : () => Navigator.of(context).pop(false),
                              style: OutlinedButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 14),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              child: const Text('Cancel'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: ElevatedButton(
                              onPressed: (_isPaying || !_canPay || !hasSufficient)
                                  ? null
                                  : _pay,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF1565C0),
                                foregroundColor: Colors.white,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 14),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              child: Text(
                                _isPaying
                                    ? 'Processing...'
                                    : 'Pay Rs. ${_fmt(_amount)}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Virtual wallet only. No real money is transferred through this app.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }

  Widget _infoRow(String label, String value, {TextStyle? valueStyle}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 14, color: Colors.grey.shade700),
        ),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: valueStyle ??
                const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1E293B),
                ),
          ),
        ),
      ],
    );
  }
}

/// Owns its [TextEditingController] so disposal occurs strictly after the
/// dialog route exit animation completes and the [TextField] unmounts.
class _AddVirtualBalanceDialog extends StatefulWidget {
  final int userId;
  final Map<String, String> headers;
  final AdPayApiPostFn apiPost;

  const _AddVirtualBalanceDialog({
    required this.userId,
    required this.headers,
    required this.apiPost,
  });

  @override
  State<_AddVirtualBalanceDialog> createState() =>
      _AddVirtualBalanceDialogState();
}

class _AddVirtualBalanceDialogState extends State<_AddVirtualBalanceDialog> {
  final TextEditingController _amountCtrl = TextEditingController();
  bool _saving = false;
  String? _errorText;

  @override
  void dispose() {
    _amountCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    final parsed = double.tryParse(_amountCtrl.text.trim());
    if (parsed == null || parsed.isNaN || parsed.isInfinite || parsed <= 0) {
      setState(() {
        _errorText = 'Please enter a valid positive amount.';
      });
      return;
    }

    setState(() {
      _saving = true;
      _errorText = null;
    });
    try {
      final res = await widget.apiPost(
        '/api/ads/wallet/add',
        body: {
          'user_id': widget.userId,
          'amount': parsed,
        },
        headers: widget.headers,
      );
      if (!mounted) return;
      final newBal = (res['balance'] as num?)?.toDouble();
      Navigator.of(context).pop(newBal);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorText = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add Balance'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Add virtual funds to your local wallet. No real money is transferred through this app.',
            style: TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _amountCtrl,
            enabled: !_saving,
            keyboardType:
                const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Amount (Rs.)',
              hintText: 'e.g. 2000',
              border: OutlineInputBorder(),
            ),
          ),
          if (_errorText != null) ...[
            const SizedBox(height: 8),
            Text(
              _errorText!,
              style: TextStyle(color: Colors.red.shade700, fontSize: 12.5),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF1565C0),
            foregroundColor: Colors.white,
          ),
          child: Text(_saving ? 'Adding...' : 'Add Virtual Funds'),
        ),
      ],
    );
  }
}
