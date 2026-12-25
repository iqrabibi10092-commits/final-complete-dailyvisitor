import 'package:flutter/material.dart';

import '../../services/api_service.dart';
import '../../widgets/complaint_status_badge.dart';
import '../../widgets/text_input_dialog.dart';

typedef ProviderComplaintApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});

typedef ProviderComplaintApiPut = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
});

class ProviderComplaintsScreen extends StatefulWidget {
  final ProviderComplaintApiGet? apiGet;
  final ProviderComplaintApiPut? apiPut;

  const ProviderComplaintsScreen({super.key, this.apiGet, this.apiPut});

  @override
  State<ProviderComplaintsScreen> createState() =>
      _ProviderComplaintsScreenState();
}

class _ProviderComplaintsScreenState extends State<ProviderComplaintsScreen> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _complaints = [];

  ProviderComplaintApiGet get _get =>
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
      final res = await _get('/api/complaints/provider');
      if (!mounted) return;
      final list = (res is Map && res['complaints'] is List)
          ? (res['complaints'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
          : <Map<String, dynamic>>[];
      setState(() {
        _complaints = list;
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
          'Complaints',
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
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    ElevatedButton(
                      onPressed: _load,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            )
          : _complaints.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.verified_outlined,
                      size: 52,
                      color: Colors.blueGrey.shade300,
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'No complaints assigned to you',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView.builder(
                padding: const EdgeInsets.all(12),
                itemCount: _complaints.length,
                itemBuilder: (context, index) {
                  final c = _complaints[index];
                  final code =
                      (c['complaint_code'] ?? 'CMP-${c['complaint_id']}')
                          .toString();
                  final svc =
                      (c['service_name'] ?? c['complaint_type'] ?? 'Service')
                          .toString();
                  final resident = (c['resident_name'] ?? 'Resident')
                      .toString();
                  final status = (c['status'] ?? 'Submitted').toString();
                  final desc = (c['description'] ?? '').toString();
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        final changed = await Navigator.push<bool>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => ProviderComplaintDetailsScreen(
                              complaintId: c['complaint_id'] as int,
                              apiGet: widget.apiGet,
                              apiPut: widget.apiPut,
                            ),
                          ),
                        );
                        if (changed == true && mounted) {
                          await _load();
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '$code • $svc',
                                    style: const TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                ComplaintStatusBadge(status: status),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Resident: $resident',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.blueGrey.shade800,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              desc,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.grey.shade800,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              formatComplaintDate(c['created_at']?.toString()),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.grey.shade600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
    );
  }
}

class ProviderComplaintDetailsScreen extends StatefulWidget {
  final int complaintId;
  final ProviderComplaintApiGet? apiGet;
  final ProviderComplaintApiPut? apiPut;

  const ProviderComplaintDetailsScreen({
    super.key,
    required this.complaintId,
    this.apiGet,
    this.apiPut,
  });

  @override
  State<ProviderComplaintDetailsScreen> createState() =>
      _ProviderComplaintDetailsScreenState();
}

class _ProviderComplaintDetailsScreenState
    extends State<ProviderComplaintDetailsScreen> {
  final _remarksController = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  bool _didChange = false;
  String? _error;
  Map<String, dynamic>? _complaint;
  List<Map<String, dynamic>> _history = [];

  ProviderComplaintApiGet get _get =>
      widget.apiGet ??
      (e, {queryParameters}) =>
          ApiService.get(e, queryParameters: queryParameters);

  ProviderComplaintApiPut get _put =>
      widget.apiPut ?? (e, {body}) => ApiService.put(e, body: body);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _remarksController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await _get('/api/complaints/${widget.complaintId}');
      if (!mounted) return;
      final c = res['complaint'] is Map
          ? Map<String, dynamic>.from(res['complaint'] as Map)
          : null;
      final hist = (res['history'] is List)
          ? (res['history'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
          : <Map<String, dynamic>>[];
      setState(() {
        _complaint = c;
        _history = hist;
        _remarksController.text = (c?['provider_remarks'] ?? '').toString();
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

  Future<void> _performAction(String action, {String? rejectionReason}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await _put(
        '/api/complaints/${widget.complaintId}/provider-action',
        body: {
          'action': action,
          'remarks': _remarksController.text.trim(),
          if (rejectionReason != null) 'rejection_reason': rejectionReason,
        },
      );
      if (!mounted) return;
      final c = res['complaint'] is Map
          ? Map<String, dynamic>.from(res['complaint'] as Map)
          : _complaint;
      final hist = (res['history'] is List)
          ? (res['history'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
          : _history;
      setState(() {
        _complaint = c;
        _history = hist;
        _busy = false;
        _didChange = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Complaint updated to ${c?['status'] ?? action}.'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _rejectWithReason() async {
    final reason = await TextInputDialog.show(
      context: context,
      title: 'Reject Complaint',
      labelText: 'Rejection Reason (Required)',
      hintText: 'Explain why this complaint is being rejected...',
      confirmText: 'Reject Complaint',
      confirmColor: Colors.red,
      maxLines: 3,
    );
    if (reason == null || reason.trim().isEmpty) return;
    await _performAction('reject', rejectionReason: reason.trim());
  }

  @override
  Widget build(BuildContext context) {
    final c = _complaint;
    final status = (c?['status'] ?? '').toString();

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_didChange);
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        appBar: AppBar(
          title: Text(
            c != null
                ? '${c['complaint_code'] ?? 'Complaint'}'
                : 'Complaint Details',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          backgroundColor: Colors.blue,
          foregroundColor: Colors.white,
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : c == null
            ? Center(child: Text(_error ?? 'Complaint not found.'))
            : SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Card(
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
                                    (c['service_name'] ??
                                            c['complaint_type'] ??
                                            '')
                                        .toString(),
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                ComplaintStatusBadge(status: status),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Resident: ${c['resident_name'] ?? ''}',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              'Submitted: ${formatComplaintDate(c['created_at']?.toString())}',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey.shade600,
                              ),
                            ),
                            const Divider(height: 18),
                            const Text(
                              'Description',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 4),
                            Text((c['description'] ?? '').toString()),
                            if ((c['rejection_reason'] ?? '')
                                .toString()
                                .trim()
                                .isNotEmpty) ...[
                              const Divider(height: 18),
                              Text(
                                'Rejection Reason',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.red.shade800,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                c['rejection_reason'].toString(),
                                style: TextStyle(color: Colors.red.shade800),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Photographic Evidence',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ComplaintPhotoView(photoPath: c['photo_path']?.toString()),
                    if (status == 'Submitted' ||
                        status == 'Accepted' ||
                        status == 'In Progress') ...[
                      const SizedBox(height: 16),
                      Card(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Text(
                                'Provider Action',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                              if (status != 'Submitted') ...[
                                const SizedBox(height: 10),
                                TextFormField(
                                  controller: _remarksController,
                                  enabled: !_busy,
                                  maxLines: 3,
                                  decoration: InputDecoration(
                                    labelText: 'Action / Resolution Remarks',
                                    hintText:
                                        'Describe action taken to resolve...',
                                    alignLabelWithHint: true,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                ),
                              ],
                              if (_error != null) ...[
                                const SizedBox(height: 8),
                                Text(
                                  _error!,
                                  style: const TextStyle(
                                    color: Colors.red,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 12),
                              if (status == 'Submitted')
                                Row(
                                  children: [
                                    Expanded(
                                      child: ElevatedButton.icon(
                                        onPressed: _busy
                                            ? null
                                            : () => _performAction('accept'),
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: Colors.green,
                                          foregroundColor: Colors.white,
                                        ),
                                        icon: const Icon(
                                          Icons.check_circle_outline,
                                          size: 18,
                                        ),
                                        label: const Text('Accept'),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: OutlinedButton.icon(
                                        onPressed: _busy
                                            ? null
                                            : _rejectWithReason,
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: Colors.red,
                                          side: const BorderSide(
                                            color: Colors.red,
                                          ),
                                        ),
                                        icon: const Icon(
                                          Icons.cancel_outlined,
                                          size: 18,
                                        ),
                                        label: const Text('Reject'),
                                      ),
                                    ),
                                  ],
                                ),
                              if (status == 'Accepted') ...[
                                ElevatedButton.icon(
                                  onPressed: _busy
                                      ? null
                                      : () => _performAction('in_progress'),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.orange.shade700,
                                    foregroundColor: Colors.white,
                                  ),
                                  icon: const Icon(Icons.work_outline),
                                  label: const Text('Mark In Progress'),
                                ),
                                const SizedBox(height: 8),
                                OutlinedButton.icon(
                                  onPressed: _busy
                                      ? null
                                      : () => _performAction('resolved'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.green.shade800,
                                  ),
                                  icon: const Icon(Icons.task_alt),
                                  label: const Text('Mark Resolved'),
                                ),
                              ],
                              if (status == 'In Progress')
                                ElevatedButton.icon(
                                  onPressed: _busy
                                      ? null
                                      : () => _performAction('resolved'),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.green,
                                    foregroundColor: Colors.white,
                                  ),
                                  icon: const Icon(Icons.task_alt),
                                  label: const Text('Mark Resolved'),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    const Text(
                      'Status Update History',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final h in _history)
                      Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          title: Row(
                            children: [
                              ComplaintStatusBadge(
                                status: (h['new_status'] ?? '').toString(),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  formatComplaintDate(
                                    h['created_at']?.toString(),
                                  ),
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.grey.shade600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          subtitle:
                              (h['remarks'] ?? '').toString().trim().isNotEmpty
                              ? Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(h['remarks'].toString()),
                                )
                              : null,
                        ),
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}
