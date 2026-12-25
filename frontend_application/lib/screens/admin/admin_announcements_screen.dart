import 'package:flutter/material.dart';

import '../../services/ad_feature_config.dart';
import '../../services/api_service.dart';
import '../../services/global.dart';

/// Admin Announcements screen — strictly gated by the existing
/// [isAdsFeatureEnabled] (`enableAdvertisementFeature`) flag.
/// Do NOT introduce a second Admin visibility flag.
class AdminAnnouncementsScreen extends StatefulWidget {
  final Future<dynamic> Function(
    String endpoint, {
    Map<String, String>? queryParameters,
    Map<String, String>? headers,
  })? apiGet;
  final Future<dynamic> Function(
    String endpoint, {
    Map<String, dynamic>? body,
    Map<String, String>? headers,
  })? apiPost;

  const AdminAnnouncementsScreen({super.key, this.apiGet, this.apiPost});

  @override
  State<AdminAnnouncementsScreen> createState() =>
      _AdminAnnouncementsScreenState();
}

class _AdminAnnouncementsScreenState extends State<AdminAnnouncementsScreen> {
  final _titleCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _groupValCtrl = TextEditingController();

  bool _loading = true;
  bool _submitting = false;
  String? _error;

  String _targetRole = 'RESIDENT';
  String _audienceType = 'everyone';
  String _groupType = 'service';

  List<Map<String, dynamic>> _residents = [];
  List<Map<String, dynamic>> _providers = [];
  List<String> _services = [];
  List<String> _blocks = [];
  final Set<int> _selectedUserIds = {};
  List<Map<String, dynamic>> _history = [];

  Map<String, String> get _headers => {
        if (currentUser?.userId != null)
          'x-user-id': currentUser!.userId.toString(),
      };

  @override
  void initState() {
    super.initState();
    if (isAdsFeatureEnabled &&
        (currentUser?.role ?? '').trim().toUpperCase() == 'ADMIN') {
      _load();
    } else {
      _loading = false;
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _groupValCtrl.dispose();
    super.dispose();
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
      final targetsRes = await getter(
        '/api/announcements/admin/targets',
        headers: _headers,
      );
      final listRes = await getter(
        '/api/announcements/admin',
        headers: _headers,
      );
      if (!mounted) return;
      setState(() {
        _residents = (targetsRes is Map && targetsRes['residents'] is List)
            ? (targetsRes['residents'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList()
            : [];
        _providers = (targetsRes is Map && targetsRes['providers'] is List)
            ? (targetsRes['providers'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList()
            : [];
        _services = (targetsRes is Map && targetsRes['services'] is List)
            ? List<String>.from(targetsRes['services'] as List)
            : [];
        _blocks = (targetsRes is Map && targetsRes['blocks'] is List)
            ? List<String>.from(targetsRes['blocks'] as List)
            : [];
        _history = (listRes is Map && listRes['announcements'] is List)
            ? (listRes['announcements'] as List)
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

  List<Map<String, dynamic>> get _peopleForRole {
    if (_targetRole == 'RESIDENT') return _residents;
    if (_targetRole == 'PROVIDER') return _providers;
    return [..._residents, ..._providers];
  }

  Future<void> _publish() async {
    final title = _titleCtrl.text.trim();
    final desc = _descCtrl.text.trim();
    if (title.isEmpty || desc.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Title and description are required.')),
      );
      return;
    }
    if (_audienceType == 'specific_people' && _selectedUserIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select at least one person.')),
      );
      return;
    }
    if (_audienceType == 'specific_group' && _groupValCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter or pick a target group value.')),
      );
      return;
    }

    setState(() => _submitting = true);
    try {
      final poster = widget.apiPost ??
          (e, {body, headers}) =>
              ApiService.post(e, body: body, headers: headers);
      await poster(
        '/api/announcements',
        headers: _headers,
        body: {
          'title': title,
          'description': desc,
          'target_role': _targetRole,
          'audience_type': _audienceType,
          if (_audienceType == 'specific_people')
            'target_user_ids': _selectedUserIds.toList(),
          if (_audienceType == 'specific_group') ...{
            'group_type': _groupType,
            'group_value': _groupValCtrl.text.trim(),
          },
        },
      );
      if (!mounted) return;
      _titleCtrl.clear();
      _descCtrl.clear();
      _groupValCtrl.clear();
      _selectedUserIds.clear();
      setState(() => _submitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Announcement published.')),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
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
          child: Text('Admin features are currently disabled.'),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Announcements'),
        backgroundColor: const Color(0xFF1565C0),
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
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
                              'Publish Announcement',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              key: const Key('announcement_title_field'),
                              controller: _titleCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Title',
                                border: OutlineInputBorder(),
                                isDense: true,
                              ),
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              key: const Key('announcement_desc_field'),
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
                              initialValue: _targetRole,
                              decoration: const InputDecoration(
                                labelText: 'Target Role',
                                border: OutlineInputBorder(),
                                isDense: true,
                              ),
                              items: const [
                                DropdownMenuItem(
                                  value: 'RESIDENT',
                                  child: Text('Residents'),
                                ),
                                DropdownMenuItem(
                                  value: 'PROVIDER',
                                  child: Text('Providers'),
                                ),
                                DropdownMenuItem(
                                  value: 'ALL',
                                  child: Text('Everyone (Residents & Providers)'),
                                ),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  setState(() {
                                    _targetRole = v;
                                    _selectedUserIds.clear();
                                  });
                                }
                              },
                            ),
                            const SizedBox(height: 10),
                            DropdownButtonFormField<String>(
                              initialValue: _audienceType,
                              decoration: const InputDecoration(
                                labelText: 'Audience',
                                border: OutlineInputBorder(),
                                isDense: true,
                              ),
                              items: const [
                                DropdownMenuItem(
                                  value: 'everyone',
                                  child: Text('Everyone'),
                                ),
                                DropdownMenuItem(
                                  value: 'specific_people',
                                  child: Text('Specific People'),
                                ),
                                DropdownMenuItem(
                                  value: 'specific_group',
                                  child: Text('Specific Group (Block / Floor / Service)'),
                                ),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  setState(() => _audienceType = v);
                                }
                              },
                            ),
                            if (_audienceType == 'specific_people') ...[
                              const SizedBox(height: 10),
                              const Text(
                                'Select Users:',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              ..._peopleForRole.map((u) {
                                final id = (u['user_id'] as num).toInt();
                                final checked = _selectedUserIds.contains(id);
                                return CheckboxListTile(
                                  dense: true,
                                  value: checked,
                                  title: Text(
                                    (u['user_name'] ?? 'User').toString(),
                                  ),
                                  subtitle: Text(
                                    (u['area'] ?? u['service_name'] ?? u['user_email'] ?? '')
                                        .toString(),
                                  ),
                                  onChanged: (val) {
                                    setState(() {
                                      if (val == true) {
                                        _selectedUserIds.add(id);
                                      } else {
                                        _selectedUserIds.remove(id);
                                      }
                                    });
                                  },
                                );
                              }),
                            ],
                            if (_audienceType == 'specific_group') ...[
                              const SizedBox(height: 10),
                              DropdownButtonFormField<String>(
                                initialValue: _groupType,
                                decoration: const InputDecoration(
                                  labelText: 'Group Type',
                                  border: OutlineInputBorder(),
                                  isDense: true,
                                ),
                                items: const [
                                  DropdownMenuItem(
                                    value: 'block',
                                    child: Text('Block / Area'),
                                  ),
                                  DropdownMenuItem(
                                    value: 'floor',
                                    child: Text('Floor'),
                                  ),
                                  DropdownMenuItem(
                                    value: 'service',
                                    child: Text('Service Subscription'),
                                  ),
                                ],
                                onChanged: (v) {
                                  if (v != null) {
                                    setState(() {
                                      _groupType = v;
                                      _groupValCtrl.clear();
                                    });
                                  }
                                },
                              ),
                              const SizedBox(height: 8),
                              if (_groupType == 'service' && _services.isNotEmpty)
                                Wrap(
                                  spacing: 6,
                                  children: _services
                                      .map(
                                        (s) => ActionChip(
                                          label: Text(s),
                                          onPressed: () => setState(
                                            () => _groupValCtrl.text = s,
                                          ),
                                        ),
                                      )
                                      .toList(),
                                ),
                              if (_groupType == 'block' && _blocks.isNotEmpty)
                                Wrap(
                                  spacing: 6,
                                  children: _blocks
                                      .map(
                                        (b) => ActionChip(
                                          label: Text(b),
                                          onPressed: () => setState(
                                            () => _groupValCtrl.text = b,
                                          ),
                                        ),
                                      )
                                      .toList(),
                                ),
                              const SizedBox(height: 8),
                              TextField(
                                key: const Key('announcement_group_value_field'),
                                controller: _groupValCtrl,
                                decoration: InputDecoration(
                                  labelText: _groupType == 'service'
                                      ? 'Service name (e.g. Milkman, Newspaper)'
                                      : (_groupType == 'floor'
                                          ? 'Floor (e.g. Floor 2)'
                                          : 'Block / Area (e.g. Block A)'),
                                  border: const OutlineInputBorder(),
                                  isDense: true,
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            ElevatedButton.icon(
                              key: const Key('announcement_publish_btn'),
                              onPressed: _submitting ? null : _publish,
                              icon: const Icon(Icons.campaign_outlined),
                              label: Text(
                                _submitting
                                    ? 'Publishing...'
                                    : 'Publish Announcement',
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF1565C0),
                                foregroundColor: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Published Announcements',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    if (_history.isEmpty)
                      const Card(
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Text('No announcements published yet.'),
                        ),
                      )
                    else
                      ..._history.map(
                        (a) => Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            title: Text(
                              (a['title'] ?? '').toString(),
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            subtitle: Text(
                              '${a['description'] ?? ''}\n'
                              'Audience: ${a['audience_type']} • Role: ${a['target_role']}'
                              '${a['group_value'] != null ? ' • ${a['group_type']}: ${a['group_value']}' : ''}',
                            ),
                            isThreeLine: true,
                          ),
                        ),
                      ),
                  ],
                ),
    );
  }
}
