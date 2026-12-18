import 'package:flutter/material.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';
import '../../services/global.dart';
import '../../widgets/profile_avatar.dart';

typedef OosApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

typedef OosApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

class OutOfStationScreen extends StatefulWidget {
  final String role; // 'RESIDENT' or 'PROVIDER'
  final bool openResumeSection;
  final VoidCallback? onSelectShareFriendOrCoProvider;
  final OosApiGet? apiGet;
  final OosApiPost? apiPost;

  const OutOfStationScreen({
    super.key,
    required this.role,
    this.openResumeSection = false,
    this.onSelectShareFriendOrCoProvider,
    this.apiGet,
    this.apiPost,
  });

  @override
  State<OutOfStationScreen> createState() => _OutOfStationScreenState();
}

class _OutOfStationScreenState extends State<OutOfStationScreen> {
  bool get _isProvider => widget.role.trim().toUpperCase() == 'PROVIDER';

  bool _isLoading = true;
  bool _isSubmitting = false;
  bool _didChange = false;
  String? _loadError;
  DateTime _appToday = AppClockService.instance.now;

  // Mode: 'pause' or 'resume' inside Temporary Pause flow
  late int _selectedModeIndex; // 0 = Pause Form, 1 = Paused Services / Early Resume

  // Resident state
  List<Map<String, dynamic>> _residentServices = [];
  int? _selectedResidentRequestId;
  List<Map<String, dynamic>> _residentPauses = [];

  // Provider state
  List<Map<String, dynamic>> _providerServices = [];
  int? _selectedProviderSubServiceId;
  List<Map<String, dynamic>> _providerCustomers = [];
  bool _isLoadingCustomers = false;
  final Set<int> _selectedCustomerRequestIds = <int>{};
  List<Map<String, dynamic>> _providerPauses = [];
  final Set<int> _selectedResumePauseIds = <int>{};

  // Shared Date Range & Reason
  DateTime? _fromDate;
  DateTime? _toDate;
  final TextEditingController _reasonController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _selectedModeIndex = widget.openResumeSection ? 1 : 0;
    final now = AppClockService.instance.now;
    _appToday = DateTime(now.year, now.month, now.day);
    _fromDate = _appToday;
    _toDate = _appToday;
    _loadInitialData();
  }

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  Future<dynamic> _get(String endpoint, {Map<String, String>? queryParameters}) {
    final userId = currentUser?.userId;
    final headers = userId != null ? {'x-user-id': userId.toString()} : null;
    if (widget.apiGet != null) {
      return widget.apiGet!(
        endpoint,
        queryParameters: queryParameters,
        headers: headers,
      );
    }
    return ApiService.get(
      endpoint,
      queryParameters: queryParameters,
      headers: headers,
    );
  }

  Future<dynamic> _post(String endpoint, {Map<String, dynamic>? body}) {
    final userId = currentUser?.userId;
    final headers = userId != null ? {'x-user-id': userId.toString()} : null;
    if (widget.apiPost != null) {
      return widget.apiPost!(
        endpoint,
        body: body,
        headers: headers,
      );
    }
    return ApiService.post(
      endpoint,
      body: body,
      headers: headers,
    );
  }

  String _formatYmd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  DateTime? _tryParseYmd(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    if (s.length < 10) return null;
    try {
      final dt = DateTime.parse(s.substring(0, 10));
      return DateTime(dt.year, dt.month, dt.day);
    } catch (_) {
      return null;
    }
  }

  int get _durationDays {
    if (_fromDate == null || _toDate == null) return 0;
    return _toDate!.difference(_fromDate!).inDays + 1;
  }

  Future<void> _loadInitialData() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _loadError = 'Please log in first.';
        });
      }
      return;
    }

    setState(() {
      _isLoading = true;
      _loadError = null;
    });

    try {
      if (_isProvider) {
        final svcRes = await _get('/api/pause/provider/services');
        final pauseRes = await _get('/api/pause/provider/pauses');

        final serverToday = _tryParseYmd(svcRes['today_date'] ?? pauseRes['today_date']);
        if (serverToday != null) {
          _appToday = serverToday;
          if (_fromDate == null || _fromDate!.isBefore(_appToday)) {
            _fromDate = _appToday;
          }
          if (_toDate == null || _toDate!.isBefore(_fromDate!)) {
            _toDate = _fromDate;
          }
        }

        final svcs = svcRes['services'] is List
            ? (svcRes['services'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList()
            : <Map<String, dynamic>>[];

        final pauses = pauseRes['pauses'] is List
            ? (pauseRes['pauses'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList()
            : <Map<String, dynamic>>[];

        if (!mounted) return;
        setState(() {
          _providerServices = svcs;
          _providerPauses = pauses;
          _selectedResumePauseIds.removeWhere(
            (id) => !pauses.any((p) => p['pause_id'] == id),
          );
          if (_selectedProviderSubServiceId == null && svcs.isNotEmpty) {
            _selectedProviderSubServiceId = _asInt(svcs.first['sub_service_id']);
          } else if (_selectedProviderSubServiceId != null &&
              !svcs.any((s) => _asInt(s['sub_service_id']) == _selectedProviderSubServiceId)) {
            _selectedProviderSubServiceId =
                svcs.isNotEmpty ? _asInt(svcs.first['sub_service_id']) : null;
          }
          _isLoading = false;
        });

        if (_selectedProviderSubServiceId != null) {
          await _loadProviderCustomers(_selectedProviderSubServiceId!);
        }
      } else {
        final svcRes = await _get('/api/pause/resident/services');
        final pauseRes = await _get('/api/pause/resident/pauses');

        final serverToday = _tryParseYmd(svcRes['today_date'] ?? pauseRes['today_date']);
        if (serverToday != null) {
          _appToday = serverToday;
          if (_fromDate == null || _fromDate!.isBefore(_appToday)) {
            _fromDate = _appToday;
          }
          if (_toDate == null || _toDate!.isBefore(_fromDate!)) {
            _toDate = _fromDate;
          }
        }

        final svcs = svcRes['services'] is List
            ? (svcRes['services'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList()
            : <Map<String, dynamic>>[];

        final pauses = pauseRes['pauses'] is List
            ? (pauseRes['pauses'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList()
            : <Map<String, dynamic>>[];

        if (!mounted) return;
        setState(() {
          _residentServices = svcs;
          _residentPauses = pauses;
          if (_selectedResidentRequestId != null &&
              !svcs.any((s) => _asInt(s['request_id']) == _selectedResidentRequestId)) {
            _selectedResidentRequestId = null;
          }
          if (_selectedResidentRequestId == null && svcs.length == 1) {
            _selectedResidentRequestId = _asInt(svcs.first['request_id']);
          }
          _isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _loadProviderCustomers(int subServiceId) async {
    setState(() {
      _isLoadingCustomers = true;
      _selectedCustomerRequestIds.clear();
    });
    try {
      final res = await _get('/api/pause/provider/services/$subServiceId/customers');
      final list = res['customers'] is List
          ? (res['customers'] as List)
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList()
          : <Map<String, dynamic>>[];
      if (!mounted) return;
      setState(() {
        _providerCustomers = list;
        _isLoadingCustomers = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _providerCustomers = [];
        _isLoadingCustomers = false;
      });
      _showSnack('Failed to load customers: ${e.toString().replaceFirst('Exception: ', '')}', isError: true);
    }
  }

  int? _asInt(dynamic v) {
    if (v is int) return v;
    return int.tryParse(v?.toString() ?? '');
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? Colors.red.shade700 : Colors.green.shade700,
      ),
    );
  }

  Future<void> _pickFromDate() async {
    final initial = (_fromDate != null && !_fromDate!.isBefore(_appToday))
        ? _fromDate!
        : _appToday;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: _appToday,
      lastDate: _appToday.add(const Duration(days: 365)),
    );
    if (picked == null) return;
    setState(() {
      _fromDate = picked;
      if (_toDate == null || _toDate!.isBefore(picked)) {
        _toDate = picked;
      }
    });
  }

  Future<void> _pickToDate() async {
    final minDate = _fromDate ?? _appToday;
    final initial = (_toDate != null && !_toDate!.isBefore(minDate))
        ? _toDate!
        : minDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: minDate,
      lastDate: _appToday.add(const Duration(days: 365)),
    );
    if (picked == null) return;
    setState(() {
      _toDate = picked;
    });
  }

  Future<void> _confirmAndSubmitResidentPause() async {
    if (_selectedResidentRequestId == null) {
      _showSnack('Please select an active service to pause.', isError: true);
      return;
    }
    if (_fromDate == null || _toDate == null) {
      _showSnack('Please select both From Date and To Date.', isError: true);
      return;
    }
    if (_toDate!.isBefore(_fromDate!)) {
      _showSnack('To Date must be on or after From Date.', isError: true);
      return;
    }

    final svc = _residentServices.firstWhere(
      (s) => _asInt(s['request_id']) == _selectedResidentRequestId,
      orElse: () => {},
    );
    final serviceTitle = (svc['display_service'] ?? svc['service_name'] ?? 'Service').toString();
    final providerName = (svc['provider_name'] ?? 'Provider').toString();
    final fromStr = _formatYmd(_fromDate!);
    final toStr = _formatYmd(_toDate!);
    final daysCount = _durationDays;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Temporary Pause'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Service: $serviceTitle', style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text('Provider: $providerName'),
            const SizedBox(height: 4),
            Text('Pause Period: $fromStr to $toStr ($daysCount ${daysCount == 1 ? 'day' : 'days'})'),
            const SizedBox(height: 12),
            Text(
              'Only scheduled deliveries in this date range will be paused. Your subscription remains active and completed deliveries will not change.',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange.shade700,
              foregroundColor: Colors.white,
            ),
            child: const Text('Confirm Pause'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isSubmitting = true);
    try {
      final res = await _post(
        '/api/pause/resident',
        body: {
          'request_id': _selectedResidentRequestId,
          'from_date': fromStr,
          'to_date': toStr,
          if (_reasonController.text.trim().isNotEmpty)
            'reason': _reasonController.text.trim(),
        },
      );
      if (res['success'] == true) {
        _didChange = true;
        _reasonController.clear();
        _showSnack(res['message']?.toString() ?? 'Service temporarily paused.');
        setState(() => _selectedModeIndex = 1);
        await _loadInitialData();
      } else {
        _showSnack(res['message']?.toString() ?? 'Failed to pause service.', isError: true);
      }
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Exception: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _confirmAndSubmitProviderPause() async {
    if (_selectedProviderSubServiceId == null) {
      _showSnack('Please select a service first.', isError: true);
      return;
    }
    if (_selectedCustomerRequestIds.isEmpty) {
      _showSnack('Please select at least one customer.', isError: true);
      return;
    }
    if (_fromDate == null || _toDate == null || _toDate!.isBefore(_fromDate!)) {
      _showSnack('Please choose a valid From Date and To Date.', isError: true);
      return;
    }

    final svc = _providerServices.firstWhere(
      (s) => _asInt(s['sub_service_id']) == _selectedProviderSubServiceId,
      orElse: () => {},
    );
    final serviceTitle = (svc['display_service'] ?? svc['service_name'] ?? 'Service').toString();
    final selectedCustomers = _providerCustomers
        .where((c) => _selectedCustomerRequestIds.contains(_asInt(c['request_id'])))
        .toList();
    final customerNames = selectedCustomers
        .map((c) => (c['resident_name'] ?? 'Customer').toString())
        .toList();
    final fromStr = _formatYmd(_fromDate!);
    final toStr = _formatYmd(_toDate!);
    final daysCount = _durationDays;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Pause Deliveries'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Service: $serviceTitle', style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text('Customers (${customerNames.length}): ${customerNames.join(', ')}'),
              const SizedBox(height: 4),
              Text('Pause Period: $fromStr to $toStr ($daysCount ${daysCount == 1 ? 'day' : 'days'})'),
              const SizedBox(height: 12),
              Text(
                'Only the selected customer subscriptions will be paused and notified. Unselected customers will continue normally.',
                style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange.shade700,
              foregroundColor: Colors.white,
            ),
            child: const Text('Confirm Pause'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isSubmitting = true);
    try {
      final res = await _post(
        '/api/pause/provider',
        body: {
          'request_ids': _selectedCustomerRequestIds.toList(),
          'from_date': fromStr,
          'to_date': toStr,
          if (_reasonController.text.trim().isNotEmpty)
            'reason': _reasonController.text.trim(),
        },
      );
      if (res['success'] == true) {
        _didChange = true;
        _selectedCustomerRequestIds.clear();
        _reasonController.clear();
        _showSnack(res['message']?.toString() ?? 'Selected customer deliveries paused.');
        setState(() => _selectedModeIndex = 1);
        await _loadInitialData();
      } else {
        _showSnack(res['message']?.toString() ?? 'Failed to pause deliveries.', isError: true);
      }
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Exception: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _confirmAndResumeResident(Map<String, dynamic> pause) async {
    final pauseId = _asInt(pause['pause_id']);
    if (pauseId == null) return;
    final serviceTitle = (pause['display_service'] ?? pause['service_name'] ?? 'Service').toString();
    final providerName = (pause['provider_name'] ?? 'Provider').toString();
    final fromDate = (pause['from_date'] ?? '').toString();
    final toDate = (pause['to_date'] ?? '').toString();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Resume Service Early?'),
        content: Text(
          'Resume $serviceTitle with $providerName (currently paused $fromDate to $toDate)?\n\n'
          'Upcoming scheduled deliveries will become active again from today without restoring missed past dates.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green.shade700,
              foregroundColor: Colors.white,
            ),
            child: const Text('Resume Service'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isSubmitting = true);
    try {
      final res = await _post('/api/pause/resident/$pauseId/resume', body: {});
      if (res['success'] == true) {
        _didChange = true;
        _showSnack(res['message']?.toString() ?? 'Service resumed.');
        await _loadInitialData();
      } else {
        _showSnack(res['message']?.toString() ?? 'Failed to resume service.', isError: true);
      }
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Exception: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _confirmAndResumeProvider(List<Map<String, dynamic>> targetPauses) async {
    if (targetPauses.isEmpty) {
      _showSnack('Select at least one paused customer to resume.', isError: true);
      return;
    }
    final pauseIds = targetPauses
        .map((p) => _asInt(p['pause_id']))
        .whereType<int>()
        .toList();
    if (pauseIds.isEmpty) return;

    final names = targetPauses
        .map((p) => '${p['resident_name'] ?? 'Resident'} (${p['display_service'] ?? p['service_name'] ?? 'Service'})')
        .toList();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          pauseIds.length == 1
              ? 'Resume Customer Delivery?'
              : 'Resume ${pauseIds.length} Customer Deliveries?',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Customers (${names.length}): ${names.join(', ')}'),
              const SizedBox(height: 10),
              Text(
                'Only selected customers will be resumed and notified. Remaining paused customers will stay paused.',
                style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green.shade700,
              foregroundColor: Colors.white,
            ),
            child: const Text('Confirm Resume'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isSubmitting = true);
    try {
      final res = await _post(
        '/api/pause/provider/resume',
        body: {'pause_ids': pauseIds},
      );
      if (res['success'] == true) {
        _didChange = true;
        _selectedResumePauseIds.removeAll(pauseIds);
        _showSnack(res['message']?.toString() ?? 'Selected deliveries resumed.');
        await _loadInitialData();
      } else {
        _showSnack(res['message']?.toString() ?? 'Failed to resume deliveries.', isError: true);
      }
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Exception: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final activePauseCount =
        _isProvider ? _providerPauses.length : _residentPauses.length;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(_didChange);
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.of(context).pop(_didChange),
          ),
          title: const Text(
            'Out of Station',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
          backgroundColor: Colors.blue,
          foregroundColor: Colors.white,
          centerTitle: true,
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _loadError != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.error_outline,
                              size: 46, color: Colors.red.shade400),
                          const SizedBox(height: 10),
                          Text(_loadError!, textAlign: TextAlign.center),
                          const SizedBox(height: 14),
                          ElevatedButton.icon(
                            onPressed: _loadInitialData,
                            icon: const Icon(Icons.refresh),
                            label: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  )
                : RefreshIndicator(
                    onRefresh: _loadInitialData,
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        _buildChoiceHeader(),
                        const SizedBox(height: 14),
                        _buildModeToggle(activePauseCount),
                        const SizedBox(height: 14),
                        if (_selectedModeIndex == 0)
                          (_isProvider
                              ? _buildProviderPauseForm()
                              : _buildResidentPauseForm())
                        else
                          (_isProvider
                              ? _buildProviderPausedList()
                              : _buildResidentPausedList()),
                      ],
                    ),
                  ),
      ),
    );
  }

  Widget _buildChoiceHeader() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Choose Out of Station Action',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: Color(0xFF0F172A),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop(_didChange);
                    widget.onSelectShareFriendOrCoProvider?.call();
                  },
                  icon: Icon(
                    _isProvider ? Icons.handshake_outlined : Icons.people_outline,
                    size: 18,
                    color: Colors.blue.shade700,
                  ),
                  label: Text(
                    _isProvider
                        ? 'Arrange Co-Provider'
                        : 'Share Service with a Friend',
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.blue.shade800,
                    side: BorderSide(color: Colors.blue.shade200),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: () => setState(() => _selectedModeIndex = 0),
                  icon: const Icon(Icons.pause_circle_outline, size: 18),
                  label: Text(
                    _isProvider
                        ? 'Temporarily Pause Deliveries'
                        : 'Temporarily Pause My Service',
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.orange.shade700,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildModeToggle(int activePauseCount) {
    return Row(
      children: [
        Expanded(
          child: ChoiceChip(
            label: Text(
              _isProvider ? 'Pause Deliveries' : 'Pause Service',
              textAlign: TextAlign.center,
            ),
            selected: _selectedModeIndex == 0,
            selectedColor: Colors.blue.shade100,
            onSelected: (_) => setState(() => _selectedModeIndex = 0),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: ChoiceChip(
            label: Text(
              'Paused ($activePauseCount) • Resume',
              textAlign: TextAlign.center,
            ),
            selected: _selectedModeIndex == 1,
            selectedColor: Colors.amber.shade100,
            onSelected: (_) => setState(() => _selectedModeIndex = 1),
          ),
        ),
      ],
    );
  }

  Widget _buildDateRangeSection() {
    final fromStr = _fromDate != null ? _formatYmd(_fromDate!) : 'Select date';
    final toStr = _toDate != null ? _formatYmd(_toDate!) : 'Select date';
    final days = _durationDays;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: InkWell(
                key: const Key('oos_from_date_button'),
                onTap: _pickFromDate,
                borderRadius: BorderRadius.circular(10),
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'From Date',
                    prefixIcon: Icon(Icons.calendar_today, size: 18),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  child: Text(fromStr, style: const TextStyle(fontSize: 14)),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: InkWell(
                key: const Key('oos_to_date_button'),
                onTap: _pickToDate,
                borderRadius: BorderRadius.circular(10),
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'To Date',
                    prefixIcon: Icon(Icons.event, size: 18),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  child: Text(toStr, style: const TextStyle(fontSize: 14)),
                ),
              ),
            ),
          ],
        ),
        if (days > 0) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.amber.shade50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.amber.shade200),
            ),
            child: Text(
              'Duration: $days ${days == 1 ? 'day' : 'days'} ($fromStr → $toStr)',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Colors.amber.shade900,
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        TextField(
          controller: _reasonController,
          maxLength: 200,
          decoration: const InputDecoration(
            labelText: 'Note / Reason (Optional)',
            hintText: 'e.g., Out of station for family visit',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
      ],
    );
  }

  Widget _buildResidentPauseForm() {
    if (_residentServices.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: const Text(
          'You have no active service subscriptions eligible for temporary pause.',
          textAlign: TextAlign.center,
        ),
      );
    }

    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
          const Text(
            'Temporarily Pause a Service',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          Text(
            'Select an active service and pause dates. Only scheduled deliveries inside this range will be paused.',
            style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<int>(
            key: const Key('resident_pause_service_dropdown'),
            initialValue: _selectedResidentRequestId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Select Active Service',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: _residentServices.map((svc) {
              final reqId = _asInt(svc['request_id']);
              final name = (svc['display_service'] ?? svc['service_name'] ?? 'Service').toString();
              final prov = (svc['provider_name'] ?? 'Provider').toString();
              final daysList = svc['delivery_days'] is List
                  ? (svc['delivery_days'] as List).join(', ')
                  : '';
              final label = daysList.isNotEmpty
                  ? '$name • $prov ($daysList)'
                  : '$name • $prov';
              return DropdownMenuItem<int>(
                value: reqId,
                child: Text(label, overflow: TextOverflow.ellipsis),
              );
            }).toList(),
            onChanged: (val) => setState(() => _selectedResidentRequestId = val),
          ),
          const SizedBox(height: 14),
          _buildDateRangeSection(),
          const SizedBox(height: 12),
          SizedBox(
            height: 46,
            child: ElevatedButton.icon(
              key: const Key('resident_submit_pause_btn'),
              onPressed: _isSubmitting ? null : _confirmAndSubmitResidentPause,
              icon: _isSubmitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.pause_circle_filled),
              label: const Text('Pause Service'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange.shade700,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildResidentPausedList() {
    if (_residentPauses.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: const Text(
          'No services are currently paused or scheduled to pause.',
          textAlign: TextAlign.center,
        ),
      );
    }

    return Column(
      children: _residentPauses.map((p) {
        final serviceName = (p['display_service'] ?? p['service_name'] ?? 'Service').toString();
        final providerName = (p['provider_name'] ?? 'Provider').toString();
        final fromDate = (p['from_date'] ?? '').toString();
        final toDate = (p['to_date'] ?? '').toString();
        final source = (p['pause_source'] ?? 'Resident').toString();
        final isPausedNow = p['is_paused_today'] == true;
        final canResume = p['can_resume'] == true;

        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: Colors.amber.shade200),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    ProfileAvatar(
                      imageUrl: p['provider_image']?.toString(),
                      name: providerName,
                      radius: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            serviceName,
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                          ),
                          Text(
                            'Provider: $providerName • By $source',
                            style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.amber.shade100,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        isPausedNow ? 'Paused Now' : 'Scheduled Pause',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: Colors.amber.shade900,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Paused Period: $fromDate to $toDate (${p['duration_days'] ?? 1} days)',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                if (p['reason'] != null && p['reason'].toString().trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Note: ${p['reason']}',
                    style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                  ),
                ],
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    key: Key('resident_resume_btn_${p['pause_id']}'),
                    onPressed: (_isSubmitting || !canResume)
                        ? null
                        : () => _confirmAndResumeResident(p),
                    icon: const Icon(Icons.play_circle_fill, size: 18),
                    label: const Text('Resume Service'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade700,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildProviderPauseForm() {
    if (_providerServices.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: const Text(
          'No active customer subscriptions found for your services.',
          textAlign: TextAlign.center,
        ),
      );
    }

    final allReqIds = _providerCustomers
        .map((c) => _asInt(c['request_id']))
        .whereType<int>()
        .toSet();
    final allSelected =
        allReqIds.isNotEmpty && _selectedCustomerRequestIds.length == allReqIds.length;

    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
          const Text(
            'Temporarily Pause Deliveries',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          Text(
            'Select a service, choose the exact customers to pause, and pick the pause date range.',
            style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<int>(
            key: const Key('provider_pause_service_dropdown'),
            initialValue: _selectedProviderSubServiceId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Step 1: Select Service',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: _providerServices.map((svc) {
              final subId = _asInt(svc['sub_service_id']);
              final title = (svc['display_service'] ?? svc['service_name'] ?? 'Service').toString();
              final count = svc['active_customer_count'] ?? 0;
              return DropdownMenuItem<int>(
                value: subId,
                child: Text('$title ($count active)', overflow: TextOverflow.ellipsis),
              );
            }).toList(),
            onChanged: (val) {
              if (val == null) return;
              setState(() => _selectedProviderSubServiceId = val);
              _loadProviderCustomers(val);
            },
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Step 2: Select Customers (${_selectedCustomerRequestIds.length}/${_providerCustomers.length})',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
              ),
              if (_providerCustomers.isNotEmpty)
                TextButton(
                  key: const Key('provider_select_all_customers_btn'),
                  onPressed: () {
                    setState(() {
                      if (allSelected) {
                        _selectedCustomerRequestIds.clear();
                      } else {
                        _selectedCustomerRequestIds
                          ..clear()
                          ..addAll(allReqIds);
                      }
                    });
                  },
                  child: Text(allSelected ? 'Clear All' : 'Select All'),
                ),
            ],
          ),
          if (_isLoadingCustomers)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_providerCustomers.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                'No active customers found for this service.',
                style: TextStyle(color: Colors.grey.shade600),
              ),
            )
          else
            Container(
              constraints: const BoxConstraints(maxHeight: 230),
              decoration: BoxDecoration(
                border: Border.all(color: Colors.grey.shade300),
                borderRadius: BorderRadius.circular(10),
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _providerCustomers.length,
                separatorBuilder: (context, index) => Divider(height: 1, color: Colors.grey.shade200),
                itemBuilder: (ctx, index) {
                  final c = _providerCustomers[index];
                  final reqId = _asInt(c['request_id']);
                  if (reqId == null) return const SizedBox.shrink();
                  final isChecked = _selectedCustomerRequestIds.contains(reqId);
                  final name = (c['resident_name'] ?? 'Customer').toString();
                  final loc = [c['area'], c['city']]
                      .where((e) => e != null && e.toString().trim().isNotEmpty)
                      .join(', ');
                  final existingPause = c['active_temporary_pause'];
                  final pauseNote = existingPause is Map
                      ? 'Already paused ${existingPause['from_date']} to ${existingPause['to_date']}'
                      : null;

                  return CheckboxListTile(
                    key: Key('provider_customer_checkbox_$reqId'),
                    value: isChecked,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      [
                        if (loc.isNotEmpty) loc,
                        ?pauseNote,
                      ].join(' • '),
                      style: TextStyle(
                        fontSize: 12,
                        color: pauseNote != null ? Colors.amber.shade900 : Colors.grey.shade600,
                      ),
                    ),
                    onChanged: (checked) {
                      setState(() {
                        if (checked == true) {
                          _selectedCustomerRequestIds.add(reqId);
                        } else {
                          _selectedCustomerRequestIds.remove(reqId);
                        }
                      });
                    },
                  );
                },
              ),
            ),
          const SizedBox(height: 14),
          _buildDateRangeSection(),
          const SizedBox(height: 12),
          SizedBox(
            height: 46,
            child: ElevatedButton.icon(
              key: const Key('provider_submit_pause_btn'),
              onPressed: _isSubmitting ? null : _confirmAndSubmitProviderPause,
              icon: _isSubmitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.pause_circle_filled),
              label: Text(
                'Pause Selected Deliveries (${_selectedCustomerRequestIds.length})',
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange.shade700,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildProviderPausedList() {
    if (_providerPauses.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: const Text(
          'No customer deliveries are currently paused.',
          textAlign: TextAlign.center,
        ),
      );
    }

    final resumableIds = _providerPauses
        .where((p) => p['can_resume'] == true)
        .map((p) => _asInt(p['pause_id']))
        .whereType<int>()
        .toSet();
    final allSelected =
        resumableIds.isNotEmpty && _selectedResumePauseIds.length == resumableIds.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton(
              onPressed: () {
                setState(() {
                  if (allSelected) {
                    _selectedResumePauseIds.clear();
                  } else {
                    _selectedResumePauseIds
                      ..clear()
                      ..addAll(resumableIds);
                  }
                });
              },
              child: Text(allSelected ? 'Clear Selection' : 'Select All'),
            ),
            if (_selectedResumePauseIds.isNotEmpty)
              ElevatedButton.icon(
                key: const Key('provider_bulk_resume_btn'),
                onPressed: _isSubmitting
                    ? null
                    : () {
                        final targets = _providerPauses
                            .where((p) => _selectedResumePauseIds.contains(_asInt(p['pause_id'])))
                            .toList();
                        _confirmAndResumeProvider(targets);
                      },
                icon: const Icon(Icons.play_arrow, size: 18),
                label: Text('Resume Selected (${_selectedResumePauseIds.length})'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green.shade700,
                  foregroundColor: Colors.white,
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        ..._providerPauses.map((p) {
          final pauseId = _asInt(p['pause_id']);
          final residentName = (p['resident_name'] ?? 'Resident').toString();
          final serviceName = (p['display_service'] ?? p['service_name'] ?? 'Service').toString();
          final fromDate = (p['from_date'] ?? '').toString();
          final toDate = (p['to_date'] ?? '').toString();
          final source = (p['pause_source'] ?? 'Provider').toString();
          final canResume = p['can_resume'] == true;
          final isChecked = pauseId != null && _selectedResumePauseIds.contains(pauseId);

          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: Colors.amber.shade200),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (pauseId != null && canResume)
                        Checkbox(
                          key: Key('provider_resume_checkbox_$pauseId'),
                          value: isChecked,
                          onChanged: (checked) {
                            setState(() {
                              if (checked == true) {
                                _selectedResumePauseIds.add(pauseId);
                              } else {
                                _selectedResumePauseIds.remove(pauseId);
                              }
                            });
                          },
                        ),
                      ProfileAvatar(
                        imageUrl: p['resident_image']?.toString(),
                        name: residentName,
                        radius: 17,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              residentName,
                              style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.bold),
                            ),
                            Text(
                              '$serviceName • Paused by $source',
                              style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        key: Key('provider_resume_single_btn_$pauseId'),
                        onPressed: (_isSubmitting || !canResume)
                            ? null
                            : () => _confirmAndResumeProvider([p]),
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.green.shade800,
                        ),
                        child: const Text('Resume', style: TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 12, top: 4),
                    child: Text(
                      'Pause Period: $fromDate to $toDate (${p['duration_days'] ?? 1} days)',
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ],
    );
  }
}
