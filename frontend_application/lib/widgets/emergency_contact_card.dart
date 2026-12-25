import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/api_service.dart';

const MethodChannel _dialerChannel = MethodChannel('com.dailyvisitor/dialer');

Future<bool> openNativePhoneDialer(String phoneNumber) async {
  final trimmed = phoneNumber.trim();
  if (trimmed.isEmpty) return false;
  try {
    final result = await _dialerChannel.invokeMethod<bool>('openDialer', {
      'phoneNumber': trimmed,
    });
    return result == true;
  } catch (_) {
    return false;
  }
}

typedef EmergencyContactApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});

/// Resident-only Emergency Contact management card (embedded in ProfileScreen).
/// Allows Add / View / Edit / Remove of one primary alternative contact.
class ResidentEmergencyContactCard extends StatefulWidget {
  final EmergencyContactApiGet? apiGet;

  const ResidentEmergencyContactCard({super.key, this.apiGet});

  @override
  State<ResidentEmergencyContactCard> createState() =>
      _ResidentEmergencyContactCardState();
}

class _ResidentEmergencyContactCardState
    extends State<ResidentEmergencyContactCard> {
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _contact;

  EmergencyContactApiGet get _get =>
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
      final res = await _get('/api/emergency-contacts/my');
      if (!mounted) return;
      setState(() {
        _contact = (res is Map && res['contact'] is Map)
            ? Map<String, dynamic>.from(res['contact'] as Map)
            : null;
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

  Future<void> _openEditDialog() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _EmergencyContactDialog(existing: _contact),
    );
    if (saved == true && mounted) {
      await _load();
    }
  }

  Future<void> _confirmRemove() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove Emergency Contact'),
        content: const Text(
          'Are you sure you want to remove your registered emergency contact?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await ApiService.delete('/api/emergency-contacts/my');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Emergency contact removed.'),
          backgroundColor: Colors.green,
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to remove contact: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _contact;
    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.contact_phone_outlined,
                  color: Colors.blue.shade700,
                  size: 20,
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Emergency Contact',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: LinearProgressIndicator(minHeight: 2),
              )
            else if (_error != null)
              Text(
                _error!,
                style: const TextStyle(color: Colors.red, fontSize: 12.5),
              )
            else if (c == null) ...[
              Text(
                'No emergency contact registered',
                style: TextStyle(
                  fontSize: 13,
                  color: Colors.grey.shade700,
                  fontStyle: FontStyle.italic,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Add an alternative contact so your assigned provider can reach someone if you are unavailable during delivery.',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _openEditDialog,
                  icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
                  label: const Text('Add Emergency Contact'),
                ),
              ),
            ] else ...[
              Text(
                (c['contact_name'] ?? '').toString(),
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 3),
              Text(
                (c['phone_number'] ?? '').toString(),
                style: TextStyle(
                  fontSize: 13.5,
                  color: Colors.blueGrey.shade800,
                  fontWeight: FontWeight.w500,
                ),
              ),
              if ((c['relationship'] ?? '').toString().trim().isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  'Relationship: ${c['relationship']}',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _openEditDialog,
                      icon: const Icon(Icons.edit_outlined, size: 16),
                      label: const Text('Edit'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _confirmRemove,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                        side: BorderSide(color: Colors.red.shade300),
                      ),
                      icon: const Icon(Icons.delete_outline, size: 16),
                      label: const Text('Remove'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EmergencyContactDialog extends StatefulWidget {
  final Map<String, dynamic>? existing;

  const _EmergencyContactDialog({this.existing});

  @override
  State<_EmergencyContactDialog> createState() =>
      _EmergencyContactDialogState();
}

class _EmergencyContactDialogState extends State<_EmergencyContactDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;
  late final TextEditingController _relationController;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(
      text: (widget.existing?['contact_name'] ?? '').toString(),
    );
    _phoneController = TextEditingController(
      text: (widget.existing?['phone_number'] ?? '').toString(),
    );
    _relationController = TextEditingController(
      text: (widget.existing?['relationship'] ?? '').toString(),
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _relationController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameController.text.trim();
    final phone = _phoneController.text.trim();
    final relation = _relationController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Contact person name is required.');
      return;
    }
    if (phone.replaceAll(RegExp(r'[^0-9]'), '').length < 7) {
      setState(() => _error = 'Please enter a valid phone number.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ApiService.post(
        '/api/emergency-contacts/my',
        body: {
          'contact_name': name,
          'phone_number': phone,
          if (relation.isNotEmpty) 'relationship': relation,
        },
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.existing != null;
    return AlertDialog(
      title: Text(isEdit ? 'Edit Emergency Contact' : 'Add Emergency Contact'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameController,
              enabled: !_saving,
              decoration: const InputDecoration(
                labelText: 'Contact Person Name *',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _phoneController,
              enabled: !_saving,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'Phone Number *',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _relationController,
              enabled: !_saving,
              decoration: const InputDecoration(
                labelText: 'Relationship (Optional)',
                hintText: 'e.g. Father, Sister, Neighbour',
                border: OutlineInputBorder(),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: const TextStyle(color: Colors.red, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Saving...' : 'Save'),
        ),
      ],
    );
  }
}

/// Read-only Emergency Contact card for assigned Service Providers inside
/// `ProviderVisitDetails`. Opens the native phone dialer (never auto-calls).
class ProviderEmergencyContactCard extends StatefulWidget {
  final int residentId;
  final String? serviceDate;
  final EmergencyContactApiGet? apiGet;

  const ProviderEmergencyContactCard({
    super.key,
    required this.residentId,
    this.serviceDate,
    this.apiGet,
  });

  @override
  State<ProviderEmergencyContactCard> createState() =>
      _ProviderEmergencyContactCardState();
}

class _ProviderEmergencyContactCardState
    extends State<ProviderEmergencyContactCard> {
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _contact;

  EmergencyContactApiGet get _get =>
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
      final res = await _get(
        '/api/emergency-contacts/resident/${widget.residentId}',
        queryParameters: widget.serviceDate != null
            ? {'date': widget.serviceDate!}
            : null,
      );
      if (!mounted) return;
      setState(() {
        _contact = (res is Map && res['contact'] is Map)
            ? Map<String, dynamic>.from(res['contact'] as Map)
            : null;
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
    final c = _contact;
    return Card(
      elevation: 0,
      color: Colors.blue.shade50.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.blue.shade100),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.contact_phone_outlined,
                  color: Colors.blue.shade800,
                  size: 19,
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Emergency Contact',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_loading)
              const LinearProgressIndicator(minHeight: 2)
            else if (_error != null)
              Text(
                _error!,
                style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
              )
            else if (c == null)
              Text(
                'No emergency contact registered',
                style: TextStyle(
                  fontSize: 13,
                  color: Colors.grey.shade700,
                  fontStyle: FontStyle.italic,
                ),
              )
            else
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          (c['contact_name'] ?? '').toString(),
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          (c['phone_number'] ?? '').toString(),
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.blueGrey.shade800,
                          ),
                        ),
                        if ((c['relationship'] ?? '')
                            .toString()
                            .trim()
                            .isNotEmpty)
                          Text(
                            'Relationship: ${c['relationship']}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade700,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    onPressed: () async {
                      final phone = (c['phone_number'] ?? '').toString().trim();
                      final ok = await openNativePhoneDialer(phone);
                      if (!ok && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Could not open the phone dialer.'),
                          ),
                        );
                      }
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade700,
                      foregroundColor: Colors.white,
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.call, size: 16),
                    label: const Text('Call'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
