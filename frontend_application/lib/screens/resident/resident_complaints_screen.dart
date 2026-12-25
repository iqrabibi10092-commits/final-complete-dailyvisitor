import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../local_backend/api_router.dart';
import '../../services/api_service.dart';
import '../../services/global.dart';
import '../../widgets/complaint_status_badge.dart';

typedef ComplaintApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});

class ResidentComplaintsScreen extends StatefulWidget {
  final ComplaintApiGet? apiGet;

  const ResidentComplaintsScreen({super.key, this.apiGet});

  @override
  State<ResidentComplaintsScreen> createState() =>
      _ResidentComplaintsScreenState();
}

class _ResidentComplaintsScreenState extends State<ResidentComplaintsScreen> {
  bool _isLoading = true;
  String? _error;
  List<Map<String, dynamic>> _complaints = [];

  ComplaintApiGet get _get =>
      widget.apiGet ??
      (e, {queryParameters}) =>
          ApiService.get(e, queryParameters: queryParameters);

  @override
  void initState() {
    super.initState();
    _loadComplaints();
  }

  Future<void> _loadComplaints() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final res = await _get('/api/complaints/my');
      if (!mounted) return;
      final list = (res is Map && res['complaints'] is List)
          ? (res['complaints'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
          : <Map<String, dynamic>>[];
      setState(() {
        _complaints = list;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _openRegister() async {
    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const RegisterComplaintScreen()),
    );
    if (created == true && mounted) {
      await _loadComplaints();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text(
          'My Complaints',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loadComplaints,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openRegister,
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add_a_photo_outlined),
        label: const Text('New Complaint'),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.error_outline,
                      size: 42,
                      color: Colors.red,
                    ),
                    const SizedBox(height: 10),
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    ElevatedButton(
                      onPressed: _loadComplaints,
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
                      size: 54,
                      color: Colors.blueGrey.shade300,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'No complaints submitted yet',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF1E293B),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Tap "New Complaint" to report an issue with an active subscribed service.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : RefreshIndicator(
              onRefresh: _loadComplaints,
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                itemCount: _complaints.length,
                itemBuilder: (context, index) {
                  final c = _complaints[index];
                  final code =
                      (c['complaint_code'] ?? 'CMP-${c['complaint_id']}')
                          .toString();
                  final serviceName =
                      (c['service_name'] ?? c['complaint_type'] ?? 'Service')
                          .toString();
                  final providerName = (c['provider_name'] ?? '')
                      .toString()
                      .trim();
                  final status = (c['status'] ?? 'Submitted').toString();
                  final desc = (c['description'] ?? '').toString();
                  final dateStr = formatComplaintDate(
                    c['created_at']?.toString(),
                  );
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => ResidentComplaintDetailsScreen(
                              complaintId: c['complaint_id'] as int,
                            ),
                          ),
                        );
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
                                    '$code • $serviceName',
                                    style: const TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF0F172A),
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                ComplaintStatusBadge(status: status),
                              ],
                            ),
                            if (providerName.isNotEmpty) ...[
                              const SizedBox(height: 3),
                              Text(
                                'Provider: $providerName',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.blueGrey.shade700,
                                ),
                              ),
                            ],
                            const SizedBox(height: 5),
                            Text(
                              desc,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.grey.shade800,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Icon(
                                  Icons.schedule,
                                  size: 13,
                                  color: Colors.grey.shade600,
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    dateStr,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: Colors.grey.shade600,
                                    ),
                                  ),
                                ),
                                Text(
                                  'View Details →',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.blue.shade700,
                                  ),
                                ),
                              ],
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

class RegisterComplaintScreen extends StatefulWidget {
  final ComplaintApiGet? apiGet;

  const RegisterComplaintScreen({super.key, this.apiGet});

  @override
  State<RegisterComplaintScreen> createState() =>
      _RegisterComplaintScreenState();
}

class _RegisterComplaintScreenState extends State<RegisterComplaintScreen> {
  final _descController = TextEditingController();
  final _picker = ImagePicker();

  List<Map<String, dynamic>> _eligibleServices = [];
  int? _selectedSubscriptionId;
  bool _loadingServices = true;

  List<Map<String, dynamic>> _deliveries = [];
  int? _selectedDeliveryId;
  bool _loadingDeliveries = false;

  Uint8List? _photoBytes;
  String? _photoName;
  bool _submitting = false;
  String? _error;

  ComplaintApiGet get _get =>
      widget.apiGet ??
      (e, {queryParameters}) =>
          ApiService.get(e, queryParameters: queryParameters);

  Map<String, dynamic>? get _selectedService {
    if (_selectedSubscriptionId == null) return null;
    for (final s in _eligibleServices) {
      if (s['subscription_id'] == _selectedSubscriptionId) return s;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _loadEligibleServices();
  }

  @override
  void dispose() {
    _descController.dispose();
    super.dispose();
  }

  Future<void> _loadEligibleServices() async {
    setState(() {
      _loadingServices = true;
      _error = null;
    });
    try {
      final res = await _get('/api/complaints/eligible-services');
      if (!mounted) return;
      final list = (res is Map && res['services'] is List)
          ? (res['services'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
          : <Map<String, dynamic>>[];
      setState(() {
        _eligibleServices = list;
        _loadingServices = false;
        _selectedSubscriptionId = list.isNotEmpty
            ? list.first['subscription_id'] as int?
            : null;
      });
      if (_selectedSubscriptionId != null) {
        await _loadDeliveries(_selectedSubscriptionId!);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _eligibleServices = [];
        _selectedSubscriptionId = null;
        _loadingServices = false;
      });
    }
  }

  Future<void> _loadDeliveries(int subscriptionId) async {
    setState(() {
      _loadingDeliveries = true;
      _selectedDeliveryId = null;
    });
    try {
      final res = await _get(
        '/api/complaints/deliveries',
        queryParameters: {'subscription_id': '$subscriptionId'},
      );
      if (!mounted) return;
      final list = (res is Map && res['deliveries'] is List)
          ? (res['deliveries'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
          : <Map<String, dynamic>>[];
      setState(() {
        _deliveries = list;
        _loadingDeliveries = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _deliveries = [];
        _loadingDeliveries = false;
      });
    }
  }

  Future<void> _pickPhoto(ImageSource source) async {
    try {
      final picked = await _picker.pickImage(
        source: source,
        imageQuality: 85,
        maxWidth: 1600,
      );
      if (picked == null || !mounted) return;
      final bytes = await picked.readAsBytes();
      setState(() {
        _photoBytes = bytes;
        _photoName = picked.name;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not access the selected photo. Please try again.';
      });
    }
  }

  Future<void> _submit() async {
    if (_eligibleServices.isEmpty || _selectedSubscriptionId == null) {
      setState(
        () => _error =
            'You have no active subscribed services available for complaints.',
      );
      return;
    }
    final desc = _descController.text.trim();
    if (desc.isEmpty) {
      setState(() => _error = 'Please describe the delivery issue.');
      return;
    }
    if (_photoBytes == null || _photoBytes!.isEmpty) {
      setState(
        () =>
            _error = 'Photographic evidence is required to submit a complaint.',
      );
      return;
    }
    final uid = currentUser?.userId;
    if (uid == null) {
      setState(() => _error = 'You must be logged in as a resident.');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      final svc = _selectedService;
      final res = await LocalBackendRouter.instance.dispatch(
        'POST',
        '/api/complaints',
        headers: {'x-user-id': '$uid'},
        body: {
          'subscription_id': _selectedSubscriptionId,
          'complaint_type': (svc?['service_name'] ?? 'Service').toString(),
          'description': desc,
          if (_selectedDeliveryId != null) 'delivery_id': _selectedDeliveryId,
        },
        imageBytes: _photoBytes,
        imageFilename: _photoName,
      );
      if (!mounted) return;
      if (!res.isSuccess) {
        setState(() {
          _submitting = false;
          _error = (res.body['message'] ?? 'Failed to submit complaint.')
              .toString();
        });
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            (res.body['message'] ?? 'Complaint submitted successfully.')
                .toString(),
          ),
          backgroundColor: Colors.green,
        ),
      );
      Navigator.of(context).pop(true);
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
    final selectedSvc = _selectedService;
    final hasServices = _eligibleServices.isNotEmpty;

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text(
          'Register Complaint',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
      ),
      body: _loadingServices
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!hasServices) ...[
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.amber.shade50,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.amber.shade300),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.info_outline,
                            color: Colors.amber.shade900,
                          ),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Text(
                              'You have no active subscribed services available for complaints.',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF78350F),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ] else ...[
                    DropdownButtonFormField<int>(
                      initialValue: _selectedSubscriptionId,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: 'Subscribed Service',
                        filled: true,
                        fillColor: Colors.white,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      items: _eligibleServices.map((s) {
                        final id = s['subscription_id'] as int;
                        final svcName = (s['service_name'] ?? 'Service')
                            .toString();
                        final provName = (s['provider_name'] ?? 'Provider')
                            .toString();
                        return DropdownMenuItem<int>(
                          value: id,
                          child: Text(
                            '$svcName — $provName',
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      }).toList(),
                      onChanged: _submitting
                          ? null
                          : (v) {
                              if (v == null) return;
                              setState(() => _selectedSubscriptionId = v);
                              _loadDeliveries(v);
                            },
                    ),
                    if (selectedSvc != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.blue.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.blue.shade200),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Service: ${selectedSvc['service_name'] ?? ''}',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: Colors.blue.shade900,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Assigned Provider: ${selectedSvc['provider_name'] ?? ''}',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Colors.blue.shade800,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    if (!_loadingDeliveries && _deliveries.isNotEmpty) ...[
                      DropdownButtonFormField<int?>(
                        initialValue: _selectedDeliveryId,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: 'Related Delivery (Optional)',
                          filled: true,
                          fillColor: Colors.white,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        items: [
                          const DropdownMenuItem<int?>(
                            value: null,
                            child: Text('None / Not listed'),
                          ),
                          ..._deliveries.map((d) {
                            final id = d['attendance_id'] as int;
                            final label =
                                '${d['delivery_date'] ?? ''} • ${d['service_name'] ?? 'Delivery'}';
                            return DropdownMenuItem<int?>(
                              value: id,
                              child: Text(
                                label,
                                overflow: TextOverflow.ellipsis,
                              ),
                            );
                          }),
                        ],
                        onChanged: _submitting
                            ? null
                            : (v) => setState(() => _selectedDeliveryId = v),
                      ),
                      const SizedBox(height: 14),
                    ],
                    TextFormField(
                      controller: _descController,
                      enabled: !_submitting,
                      maxLines: 4,
                      decoration: InputDecoration(
                        labelText: 'Description',
                        hintText: 'Explain the issue with your delivery...',
                        alignLabelWithHint: true,
                        filled: true,
                        fillColor: Colors.white,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Photographic Evidence *',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _submitting
                                ? null
                                : () => _pickPhoto(ImageSource.camera),
                            icon: const Icon(Icons.camera_alt_outlined),
                            label: const Text('Camera'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _submitting
                                ? null
                                : () => _pickPhoto(ImageSource.gallery),
                            icon: const Icon(Icons.photo_library_outlined),
                            label: const Text('Gallery'),
                          ),
                        ),
                      ],
                    ),
                    if (_photoBytes != null) ...[
                      const SizedBox(height: 12),
                      Stack(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Image.memory(
                              _photoBytes!,
                              height: 200,
                              width: double.infinity,
                              fit: BoxFit.cover,
                            ),
                          ),
                          Positioned(
                            top: 8,
                            right: 8,
                            child: CircleAvatar(
                              backgroundColor: Colors.black54,
                              child: IconButton(
                                icon: const Icon(
                                  Icons.close,
                                  color: Colors.white,
                                ),
                                onPressed: _submitting
                                    ? null
                                    : () => setState(() {
                                        _photoBytes = null;
                                        _photoName = null;
                                      }),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.red.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.red.shade200),
                      ),
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: Colors.red.shade800,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  ElevatedButton.icon(
                    onPressed: (_submitting || !hasServices) ? null : _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blue,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(48),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: _submitting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.send_rounded),
                    label: Text(
                      _submitting ? 'Submitting...' : 'Submit Complaint',
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

class ResidentComplaintDetailsScreen extends StatefulWidget {
  final int complaintId;

  const ResidentComplaintDetailsScreen({super.key, required this.complaintId});

  @override
  State<ResidentComplaintDetailsScreen> createState() =>
      _ResidentComplaintDetailsScreenState();
}

class _ResidentComplaintDetailsScreenState
    extends State<ResidentComplaintDetailsScreen> {
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _complaint;
  List<Map<String, dynamic>> _history = [];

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
      final res = await ApiService.get('/api/complaints/${widget.complaintId}');
      if (!mounted) return;
      setState(() {
        _complaint = res['complaint'] is Map
            ? Map<String, dynamic>.from(res['complaint'] as Map)
            : null;
        _history = (res['history'] is List)
            ? (res['history'] as List)
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList()
            : [];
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
    final c = _complaint;
    return Scaffold(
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
          : _error != null || c == null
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
                              ComplaintStatusBadge(
                                status: (c['status'] ?? 'Submitted').toString(),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Submitted: ${formatComplaintDate(c['created_at']?.toString())}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade600,
                            ),
                          ),
                          if ((c['provider_name'] ?? '')
                              .toString()
                              .trim()
                              .isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              'Assigned Provider: ${c['provider_name']}',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.blueGrey.shade800,
                              ),
                            ),
                          ],
                          if (c['delivery_service_name'] != null) ...[
                            const SizedBox(height: 6),
                            Text(
                              'Related Delivery: ${c['delivery_service_name']} (${c['delivery_date'] ?? ''})',
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                          const Divider(height: 20),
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
                            const Divider(height: 20),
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
                          if ((c['provider_remarks'] ?? '')
                              .toString()
                              .trim()
                              .isNotEmpty) ...[
                            const Divider(height: 20),
                            const Text(
                              'Provider Remarks',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              c['provider_remarks'].toString(),
                              style: TextStyle(color: Colors.teal.shade900),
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
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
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
    );
  }
}
