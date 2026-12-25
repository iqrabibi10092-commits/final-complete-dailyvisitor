import 'package:flutter/material.dart';

import '../../services/ad_feature_config.dart';
import '../../services/api_service.dart';
import '../../services/global.dart';

/// Shared Announcements screen for Residents and Providers.
/// Displays ONLY eligible announcements and allows users to create, preview,
/// edit, and delete their own role-scoped announcements.
/// Gated by the existing [isAdsFeatureEnabled] flag.
class AnnouncementsFeedScreen extends StatefulWidget {
  final Future<dynamic> Function(
    String endpoint, {
    Map<String, String>? queryParameters,
    Map<String, String>? headers,
  })? apiGet;

  const AnnouncementsFeedScreen({super.key, this.apiGet});

  @override
  State<AnnouncementsFeedScreen> createState() =>
      _AnnouncementsFeedScreenState();
}

class _AnnouncementsFeedScreenState extends State<AnnouncementsFeedScreen> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _items = [];

  int? get _userId => currentUser?.userId;
  String get _role => (currentUser?.role ?? '').trim().toUpperCase();
  Map<String, String> get _headers => {
        if (_userId != null) 'x-user-id': '$_userId',
      };

  @override
  void initState() {
    super.initState();
    if (isAdsFeatureEnabled) {
      _load();
    } else {
      _loading = false;
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final getter = widget.apiGet ??
          (e, {queryParameters, headers}) => ApiService.get(
                e,
                queryParameters: queryParameters,
                headers: headers,
              );
      final res = await getter('/api/announcements/feed', headers: _headers);
      if (!mounted) return;
      setState(() {
        _items = (res is Map && res['announcements'] is List)
            ? (res['announcements'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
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

  Future<void> _openCreateDialog() async {
    Map<String, dynamic> opts = {};
    try {
      final res = await ApiService.get(
        '/api/announcements/composer-options',
        headers: _headers,
      );
      if (res is Map) opts = Map<String, dynamic>.from(res);
    } catch (_) {}
    if (!mounted) return;

    final isProvider = _role == 'PROVIDER';
    final allowedAreas = opts['allowed_areas'] is List
        ? List<String>.from(opts['allowed_areas'] as List)
        : <String>[];
    final providerServices = opts['services'] is List
        ? (opts['services'] as List)
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList()
        : <Map<String, dynamic>>[];

    final published = await showDialog<bool>(
      context: context,
      builder: (_) => _CreateAnnouncementDialog(
        isProvider: isProvider,
        allowedAreas: allowedAreas,
        providerServices: providerServices,
        headers: _headers,
      ),
    );
    if (published == true && mounted) {
      await _load();
    }
  }

  Future<void> _openEditDialog(Map<String, dynamic> item) async {
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => _EditAnnouncementDialog(
        initialTitle: (item['title'] ?? '').toString(),
        initialDescription: (item['description'] ?? '').toString(),
      ),
    );
    if (result != null && mounted) {
      try {
        await ApiService.put(
          '/api/announcements/${item['announcement_id']}',
          headers: _headers,
          body: result,
        );
        await _load();
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
    }
  }

  Future<void> _deleteItem(Map<String, dynamic> item) async {
    try {
      await ApiService.delete(
        '/api/announcements/${item['announcement_id']}',
        headers: _headers,
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!isAdsFeatureEnabled) {
      return Scaffold(
        appBar: AppBar(title: const Text('Announcements')),
        body: const Center(
          child: Text('Announcement features are currently disabled.'),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Announcements'),
        backgroundColor: Colors.blue.shade700,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      floatingActionButton: (_role == 'RESIDENT' || _role == 'PROVIDER')
          ? FloatingActionButton.extended(
              onPressed: _openCreateDialog,
              backgroundColor: Colors.blue.shade700,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add),
              label: const Text('Announce'),
            )
          : null,
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : _items.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'No announcements for you yet.',
                          style: TextStyle(fontSize: 15),
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 80),
                      itemCount: _items.length,
                      itemBuilder: (_, i) {
                        final a = _items[i];
                        final rawDate = (a['created_at'] ?? '').toString();
                        final shortDate = rawDate.length >= 16
                            ? rawDate.substring(0, 16).replaceFirst('T', ' ')
                            : rawDate;
                        final isMine =
                            (a['created_by_user_id'] as num?)?.toInt() ==
                                _userId;
                        final creatorRole =
                            (a['creator_role'] ?? 'ADMIN').toString();
                        return Card(
                          margin: const EdgeInsets.only(bottom: 10),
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
                                      Icons.campaign_outlined,
                                      size: 18,
                                      color: Colors.blue.shade700,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        (a['title'] ?? '').toString(),
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 14.5,
                                        ),
                                      ),
                                    ),
                                    if (isMine)
                                      PopupMenuButton<String>(
                                        onSelected: (val) {
                                          if (val == 'edit') {
                                            _openEditDialog(a);
                                          } else if (val == 'delete') {
                                            _deleteItem(a);
                                          }
                                        },
                                        itemBuilder: (_) => const [
                                          PopupMenuItem(
                                            value: 'edit',
                                            child: Text('Edit'),
                                          ),
                                          PopupMenuItem(
                                            value: 'delete',
                                            child: Text('Delete'),
                                          ),
                                        ],
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  (a['description'] ?? '').toString(),
                                  style: const TextStyle(fontSize: 13.5),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: [
                                    Text(
                                      '${a['creator_name'] ?? 'Admin'} ($creatorRole)',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.blue.shade800,
                                      ),
                                    ),
                                    if ((a['audience_label'] ?? '')
                                        .toString()
                                        .isNotEmpty)
                                      Text(
                                        '• ${a['audience_label']}',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: Colors.grey.shade700,
                                        ),
                                      ),
                                    Text(
                                      '• $shortDate',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: Colors.grey.shade600,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
    );
  }
}

class _CreateAnnouncementDialog extends StatefulWidget {
  final bool isProvider;
  final List<String> allowedAreas;
  final List<Map<String, dynamic>> providerServices;
  final Map<String, String> headers;

  const _CreateAnnouncementDialog({
    required this.isProvider,
    required this.allowedAreas,
    required this.providerServices,
    required this.headers,
  });

  @override
  State<_CreateAnnouncementDialog> createState() =>
      _CreateAnnouncementDialogState();
}

class _CreateAnnouncementDialogState extends State<_CreateAnnouncementDialog> {
  final _titleCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  late final TextEditingController _groupValCtrl;
  late String _audienceType;
  String _groupType = 'block';
  int? _selectedOfferingId;
  bool _submitting = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    _groupValCtrl = TextEditingController(
      text: widget.allowedAreas.isNotEmpty ? widget.allowedAreas.first : '',
    );
    _audienceType = widget.isProvider ? 'my_service_area' : 'my_area';
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _groupValCtrl.dispose();
    super.dispose();
  }

  Future<void> _publish() async {
    final t = _titleCtrl.text.trim();
    final d = _descCtrl.text.trim();
    if (t.isEmpty || d.isEmpty) {
      setState(() => _err = 'Title and description are required.');
      return;
    }
    setState(() {
      _submitting = true;
      _err = null;
    });
    try {
      await ApiService.post(
        '/api/announcements',
        headers: widget.headers,
        body: {
          'title': t,
          'description': d,
          'audience_type': _audienceType,
          if (_audienceType == 'specific_area') ...{
            'group_type': _groupType,
            'group_value': _groupValCtrl.text.trim(),
          },
          if (_audienceType == 'my_subscribers' && _selectedOfferingId != null)
            'provider_offering_id': _selectedOfferingId,
        },
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _err = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Create Announcement'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _titleCtrl,
              decoration: const InputDecoration(
                labelText: 'Title',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _descCtrl,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Description',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _audienceType,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Audience',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: widget.isProvider
                  ? const [
                      DropdownMenuItem(
                        value: 'my_service_area',
                        child: Text('My Service Area'),
                      ),
                      DropdownMenuItem(
                        value: 'specific_area',
                        child: Text('Specific Area'),
                      ),
                      DropdownMenuItem(
                        value: 'my_subscribers',
                        child: Text('My Service Subscribers'),
                      ),
                    ]
                  : const [
                      DropdownMenuItem(
                        value: 'my_area',
                        child: Text('My Area'),
                      ),
                      DropdownMenuItem(
                        value: 'specific_area',
                        child: Text('Specific Area (My Community)'),
                      ),
                    ],
              onChanged: (v) {
                if (v != null) setState(() => _audienceType = v);
              },
            ),
            if (_audienceType == 'specific_area') ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: _groupType,
                decoration: const InputDecoration(
                  labelText: 'Area Type',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(value: 'block', child: Text('Block / Area')),
                  DropdownMenuItem(value: 'floor', child: Text('Floor')),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _groupType = v);
                },
              ),
              if (_groupType == 'block' && widget.allowedAreas.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: widget.allowedAreas
                      .map(
                        (a) => ActionChip(
                          label: Text(a, style: const TextStyle(fontSize: 11.5)),
                          onPressed: () => setState(() => _groupValCtrl.text = a),
                        ),
                      )
                      .toList(),
                ),
              ],
              const SizedBox(height: 8),
              TextField(
                controller: _groupValCtrl,
                decoration: InputDecoration(
                  labelText: _groupType == 'floor'
                      ? 'Floor (e.g. Floor 2)'
                      : 'Block / Area',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
            if (_audienceType == 'my_subscribers' &&
                widget.providerServices.isNotEmpty) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<int?>(
                initialValue: _selectedOfferingId,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Service (optional)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('All My Service Subscribers'),
                  ),
                  ...widget.providerServices.map(
                    (s) => DropdownMenuItem<int?>(
                      value: (s['offering_id'] as num).toInt(),
                      child: Text(
                        '${s['product_name'] ?? s['category_name']}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
                onChanged: (v) => setState(() => _selectedOfferingId = v),
              ),
            ],
            if (_err != null) ...[
              const SizedBox(height: 8),
              Text(
                _err!,
                style: TextStyle(color: Colors.red.shade700, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _submitting ? null : _publish,
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.blue.shade700,
            foregroundColor: Colors.white,
          ),
          child: Text(_submitting ? 'Publishing...' : 'Publish'),
        ),
      ],
    );
  }
}

class _EditAnnouncementDialog extends StatefulWidget {
  final String initialTitle;
  final String initialDescription;

  const _EditAnnouncementDialog({
    required this.initialTitle,
    required this.initialDescription,
  });

  @override
  State<_EditAnnouncementDialog> createState() =>
      _EditAnnouncementDialogState();
}

class _EditAnnouncementDialogState extends State<_EditAnnouncementDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _descCtrl;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.initialTitle);
    _descCtrl = TextEditingController(text: widget.initialDescription);
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit Announcement'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _titleCtrl,
            decoration: const InputDecoration(
              labelText: 'Title',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _descCtrl,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'Description',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context, {
            'title': _titleCtrl.text.trim(),
            'description': _descCtrl.text.trim(),
          }),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
