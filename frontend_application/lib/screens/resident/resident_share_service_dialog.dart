import 'package:flutter/material.dart';
import '../../services/api_service.dart';
import '../../services/app_clock_service.dart';

typedef ResidentApiGet = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
});

typedef ResidentApiPost = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
});

class ResidentShareServiceDialog extends StatefulWidget {
  final List<Map<String, dynamic>> friends;
  final Map<String, dynamic> initialFriend;
  final ResidentApiGet? apiGet;
  final ResidentApiPost? apiPost;

  const ResidentShareServiceDialog({
    super.key,
    required this.friends,
    required this.initialFriend,
    this.apiGet,
    this.apiPost,
  });

  @override
  State<ResidentShareServiceDialog> createState() =>
      _ResidentShareServiceDialogState();
}

class _ResidentShareServiceDialogState
    extends State<ResidentShareServiceDialog> {
  static const List<String> _allWeekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  static const Map<String, String> _shortDayLabels = {
    'Monday': 'Mon',
    'Tuesday': 'Tue',
    'Wednesday': 'Wed',
    'Thursday': 'Thu',
    'Friday': 'Fri',
    'Saturday': 'Sat',
    'Sunday': 'Sun',
  };

  static const List<String> _defaultShifts = [
    'Morning',
    'Afternoon',
    'Evening',
  ];

  late List<Map<String, dynamic>> _friendOptions;
  int? _selectedFriendId;

  bool _isLoadingAddress = true;
  bool _hasSavedAddress = false;
  String _friendAddress = '';
  String? _addressError;

  bool _isLoadingServices = true;
  List<Map<String, dynamic>> _services = [];
  int? _selectedServiceRequestId;
  String? _servicesError;

  final Set<String> _selectedDays = <String>{};
  String? _dayError;

  final TextEditingController _quantityController =
      TextEditingController(text: '1');
  final TextEditingController _notesController = TextEditingController();
  String _selectedShift = 'Morning';
  DateTime _selectedDate = AppClockService.instance.now;
  final List<DateTime> _selectedDates = <DateTime>[];

  bool _isSubmitting = false;
  String? _submitError;

  ResidentApiGet get _get =>
      widget.apiGet ??
      (endpoint, {queryParameters}) =>
          ApiService.get(endpoint, queryParameters: queryParameters);

  ResidentApiPost get _post =>
      widget.apiPost ??
      (endpoint, {body}) => ApiService.post(endpoint, body: body);

  @override
  void initState() {
    super.initState();
    _selectedDates.add(DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day));
    _friendOptions = _buildUniqueFriendsList();
    _selectedFriendId = _toInt(widget.initialFriend['user_id']) ??
        (_friendOptions.isNotEmpty
            ? _toInt(_friendOptions.first['user_id'])
            : null);

    if (_selectedFriendId != null) {
      _loadFriendAddress(_selectedFriendId!);
    } else {
      _isLoadingAddress = false;
      _addressError = 'No friend selected.';
    }
    _loadResidentServices();
  }

  @override
  void dispose() {
    _quantityController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _buildUniqueFriendsList() {
    final seenIds = <int>{};
    final result = <Map<String, dynamic>>[];

    void addIfValid(Map<String, dynamic> item) {
      final id = _toInt(item['user_id']);
      if (id != null && seenIds.add(id)) {
        result.add(item);
      }
    }

    addIfValid(widget.initialFriend);
    for (final f in widget.friends) {
      addIfValid(f);
    }
    return result;
  }

  int? _toInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    return int.tryParse(value.toString().trim());
  }

  Map<String, dynamic>? get _selectedFriend {
    if (_selectedFriendId == null) return null;
    for (final f in _friendOptions) {
      if (_toInt(f['user_id']) == _selectedFriendId) return f;
    }
    return null;
  }

  Map<String, dynamic>? get _selectedService {
    if (_selectedServiceRequestId == null) return null;
    for (final s in _services) {
      if (_toInt(s['request_id']) == _selectedServiceRequestId) return s;
    }
    return null;
  }

  String _formatLocationParts(Map<String, dynamic> loc) {
    final rawParts = [
      loc['title'],
      loc['area'],
      loc['city'],
      loc['province'],
    ];
    final seen = <String>{};
    final cleanParts = <String>[];
    for (final part in rawParts) {
      final str = (part ?? '').toString().trim();
      if (str.isEmpty) continue;
      if (str.toLowerCase() == 'not available') continue;
      if (seen.add(str.toLowerCase())) {
        cleanParts.add(str);
      }
    }
    return cleanParts.join(', ');
  }

  Future<void> _loadFriendAddress(int friendId) async {
    if (!mounted) return;
    setState(() {
      _isLoadingAddress = true;
      _hasSavedAddress = false;
      _friendAddress = '';
      _addressError = null;
      _submitError = null;
    });

    try {
      final res = await _get('/api/resident/location/$friendId');
      if (!mounted) return;
      if (_selectedFriendId != friendId) return;

      final loc = (res is Map) ? res['location'] : null;
      if (loc is Map<String, dynamic> || loc is Map) {
        final locMap = Map<String, dynamic>.from(loc as Map);
        final formatted = _formatLocationParts(locMap);
        if (formatted.isNotEmpty) {
          setState(() {
            _friendAddress = formatted;
            _hasSavedAddress = true;
            _isLoadingAddress = false;
            _addressError = null;
          });
          return;
        }
      }

      final friendName =
          (_selectedFriend?['user_name'] ?? 'Selected friend').toString();
      setState(() {
        _friendAddress = '';
        _hasSavedAddress = false;
        _isLoadingAddress = false;
        _addressError =
            '$friendName has no saved delivery address. Sharing cannot proceed until they add an address.';
      });
    } catch (e) {
      if (!mounted) return;
      if (_selectedFriendId != friendId) return;
      setState(() {
        _friendAddress = '';
        _hasSavedAddress = false;
        _isLoadingAddress = false;
        _addressError =
            'Could not load friend\'s saved delivery address. Please try again.';
      });
    }
  }

  Future<void> _loadResidentServices() async {
    if (!mounted) return;
    setState(() {
      _isLoadingServices = true;
      _servicesError = null;
    });

    try {
      final res = await _get(
        '/api/friends/user-services',
        queryParameters: {'role': 'RESIDENT'},
      );
      if (!mounted) return;

      final rawList = (res is Map && res['services'] is List)
          ? res['services'] as List
          : <dynamic>[];
      final seenReqIds = <int>{};
      final parsedServices = <Map<String, dynamic>>[];
      for (final item in rawList.whereType<Map>()) {
        final m = Map<String, dynamic>.from(item);
        final reqId = _toInt(m['request_id']);
        if (reqId != null && seenReqIds.add(reqId)) {
          parsedServices.add(m);
        }
      }

      setState(() {
        _services = parsedServices;
        _isLoadingServices = false;
        if (parsedServices.isEmpty) {
          _selectedServiceRequestId = null;
        } else {
          final currentExists = parsedServices.any(
            (s) => _toInt(s['request_id']) == _selectedServiceRequestId,
          );
          final firstService = currentExists
              ? _services.firstWhere(
                  (s) => _toInt(s['request_id']) == _selectedServiceRequestId,
                )
              : parsedServices.first;
          _applySelectedService(firstService);
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoadingServices = false;
        _servicesError = 'Failed to load your active services.';
      });
    }
  }

  void _applySelectedService(Map<String, dynamic> service) {
    _selectedServiceRequestId = _toInt(service['request_id']);

    final rawQty = (service['raw_quantity'] ?? '').toString().trim();
    final qty = (service['quantity'] ?? '').toString().trim();
    _quantityController.text =
        rawQty.isNotEmpty ? rawQty : (qty.isNotEmpty ? qty : '1');

    final shiftRaw = (service['shift'] ?? 'Morning').toString().trim();
    final matchedShift = _defaultShifts.firstWhere(
      (s) => s.toLowerCase() == shiftRaw.toLowerCase(),
      orElse: () => shiftRaw.isNotEmpty ? shiftRaw : 'Morning',
    );
    _selectedShift = matchedShift;

    final rawDays = service['scheduled_days'] ?? service['delivery_days'];
    _selectedDays.clear();
    if (rawDays is List) {
      for (final d in rawDays) {
        final dayName = _normalizeWeekday(d.toString());
        if (dayName != null) _selectedDays.add(dayName);
      }
    }
    _dayError = null;
  }

  String? _normalizeWeekday(String value) {
    final trimmed = value.trim().toLowerCase();
    for (final day in _allWeekdays) {
      if (day.toLowerCase() == trimmed ||
          day.substring(0, 3).toLowerCase() == trimmed) {
        return day;
      }
    }
    return null;
  }

  String _formatDateIso(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String _formatDateReadable(DateTime dt) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec'
    ];
    return '${months[dt.month - 1]} ${dt.day}, ${dt.year}';
  }

  Future<void> _pickDate({bool addMode = false}) async {
    final now = AppClockService.instance.now;
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(now.year + 1),
    );
    if (picked != null && mounted) {
      final normalized = DateTime(picked.year, picked.month, picked.day);
      final iso = _formatDateIso(normalized);
      setState(() {
        if (!addMode) {
          _selectedDates
            ..clear()
            ..add(normalized);
        } else if (!_selectedDates.any((d) => _formatDateIso(d) == iso)) {
          _selectedDates.add(normalized);
          _selectedDates.sort((a, b) => a.compareTo(b));
        }
        _selectedDate = _selectedDates.first;
      });
    }
  }

  void _toggleDay(String day) {
    setState(() {
      if (_selectedDays.contains(day)) {
        _selectedDays.remove(day);
      } else {
        _selectedDays.add(day);
      }
      if (_selectedDays.isEmpty) {
        _dayError = 'Please select at least one delivery day.';
      } else {
        _dayError = null;
      }
    });
  }

  Future<void> _submit() async {
    if (_selectedFriendId == null) {
      setState(() => _submitError = 'Please select a friend first.');
      return;
    }
    if (!_hasSavedAddress || _friendAddress.trim().isEmpty) {
      setState(
        () => _submitError =
            'Selected friend must have a saved delivery address before sharing.',
      );
      return;
    }
    if (_selectedServiceRequestId == null) {
      setState(() => _submitError = 'Please select a service to share.');
      return;
    }
    final orderedSelectedDays =
        _allWeekdays.where((d) => _selectedDays.contains(d)).toList();
    if (orderedSelectedDays.isEmpty) {
      setState(() {
        _dayError = 'Please select at least one delivery day.';
        _submitError = 'Please select at least one delivery day.';
      });
      return;
    }
    final qtyText = _quantityController.text.trim();
    if (qtyText.isEmpty) {
      setState(() => _submitError = 'Please enter a valid quantity.');
      return;
    }

    setState(() {
      _isSubmitting = true;
      _submitError = null;
    });

    final isoDates = (_selectedDates.isNotEmpty ? _selectedDates : <DateTime>[_selectedDate])
        .map(_formatDateIso)
        .toSet()
        .toList()
      ..sort();

    try {
      final response = await _post(
        '/api/friends/share-service',
        body: {
          'service_request_id': _selectedServiceRequestId,
          'friend_user_id': _selectedFriendId,
          'delivery_address': _friendAddress.trim(),
          'selected_days': orderedSelectedDays,
          'selected_dates': isoDates,
          'quantity': qtyText,
          'shift_title': _selectedShift,
          'service_date': isoDates.first,
          'instructions': _notesController.text.trim(),
        },
      );

      if (!mounted) return;
      final success = (response is Map) ? (response['success'] != false) : true;
      if (!success) {
        setState(() {
          _isSubmitting = false;
          _submitError = (response['message'] ?? 'Failed to share service.')
              .toString();
        });
        return;
      }

      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _submitError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final shiftOptions = <String>[..._defaultShifts];
    if (!_defaultShifts.contains(_selectedShift) && _selectedShift.isNotEmpty) {
      shiftOptions.add(_selectedShift);
    }

    final serviceUnit = (_selectedService?['unit'] ?? '').toString().trim();

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF009688).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.handshake_outlined,
                      color: Color(0xFF00796B),
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Share Service with Friend',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF1A233A),
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Delivered to your friend\'s saved address',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Color(0xFF64748B),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed:
                        _isSubmitting ? null : () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // A. Select Friend
              _sectionHeader('A. Select Friend'),
              const SizedBox(height: 8),
              InputDecorator(
                decoration: _inputDecoration(
                  label: 'Friend',
                  icon: Icons.person_outline,
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<int>(
                    key: const Key('resident_share_friend_dropdown'),
                    value: _selectedFriendId,
                    isExpanded: true,
                    isDense: true,
                    items: _friendOptions.map((friend) {
                      final id = _toInt(friend['user_id']);
                      final name =
                          (friend['user_name'] ?? 'Friend').toString().trim();
                      return DropdownMenuItem<int>(
                        value: id,
                        child: Text(
                          name,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      );
                    }).toList(),
                    onChanged: _isSubmitting
                        ? null
                        : (newId) {
                            if (newId == null || newId == _selectedFriendId) {
                              return;
                            }
                            setState(() {
                              _selectedFriendId = newId;
                            });
                            _loadFriendAddress(newId);
                          },
                  ),
                ),
              ),
              const SizedBox(height: 14),

              // B. Friend's Delivery Address
              _sectionHeader('B. Friend\'s Delivery Address'),
              const SizedBox(height: 8),
              _buildFriendAddressBox(),
              const SizedBox(height: 16),

              // C. Select Service
              _sectionHeader('C. Select Your Service'),
              const SizedBox(height: 8),
              _buildServiceDropdown(),
              const SizedBox(height: 16),

              // D. Select Delivery Days
              _sectionHeader('D. Select Delivery Days'),
              const SizedBox(height: 4),
              const Text(
                'Choose any weekday(s) to share delivery at your friend\'s home.',
                style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _allWeekdays.map((day) {
                  final isSelected = _selectedDays.contains(day);
                  return InkWell(
                    key: Key('resident_share_day_$day'),
                    onTap: _isSubmitting ? null : () => _toggleDay(day),
                    borderRadius: BorderRadius.circular(10),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? const Color(0xFF00796B)
                            : const Color(0xFFF1F5F9),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: isSelected
                              ? const Color(0xFF00796B)
                              : const Color(0xFFCBD5E1),
                          width: 1.2,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isSelected
                                ? Icons.check_box
                                : Icons.check_box_outline_blank,
                            size: 16,
                            color: isSelected
                                ? Colors.white
                                : const Color(0xFF64748B),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _shortDayLabels[day] ?? day,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: isSelected
                                  ? Colors.white
                                  : const Color(0xFF334155),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }).toList(),
              ),
              if (_dayError != null) ...[
                const SizedBox(height: 6),
                Text(
                  _dayError!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.red,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
              const SizedBox(height: 16),

              // E. Quantity, Shift, Date & Notes
              _sectionHeader('E. Delivery Details & Notes'),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _quantityController,
                      enabled: !_isSubmitting,
                      decoration: _inputDecoration(
                        label: serviceUnit.isNotEmpty
                            ? 'Quantity ($serviceUnit)'
                            : 'Quantity',
                        icon: Icons.inventory_2_outlined,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: InputDecorator(
                      decoration: _inputDecoration(
                        label: 'Shift',
                        icon: Icons.access_time,
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _selectedShift,
                          isExpanded: true,
                          isDense: true,
                          items: shiftOptions
                              .map(
                                (s) => DropdownMenuItem<String>(
                                  value: s,
                                  child: Text(s),
                                ),
                              )
                              .toList(),
                          onChanged: _isSubmitting
                              ? null
                              : (val) {
                                  if (val != null) {
                                    setState(() => _selectedShift = val);
                                  }
                                },
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              InkWell(
                onTap: _isSubmitting ? null : () => _pickDate(addMode: false),
                borderRadius: BorderRadius.circular(12),
                child: InputDecorator(
                  decoration: _inputDecoration(
                    label: 'Selected Calendar Date(s)',
                    icon: Icons.calendar_today_outlined,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            _formatDateReadable(_selectedDate),
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TextButton.icon(
                                onPressed: _isSubmitting
                                    ? null
                                    : () => _pickDate(addMode: true),
                                icon: const Icon(Icons.add, size: 16),
                                label: const Text('Add Date'),
                                style: TextButton.styleFrom(
                                  foregroundColor: const Color(0xFF00796B),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 2),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Icon(
                                Icons.edit_calendar_outlined,
                                size: 18,
                                color: Color(0xFF00796B),
                              ),
                            ],
                          ),
                        ],
                      ),
                      if (_selectedDates.length > 1) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: _selectedDates.map((d) {
                            return Chip(
                              label: Text(
                                _formatDateReadable(d),
                                style: const TextStyle(fontSize: 12),
                              ),
                              deleteIcon: const Icon(Icons.close, size: 15),
                              onDeleted: _isSubmitting
                                  ? null
                                  : () {
                                      setState(() {
                                        _selectedDates.remove(d);
                                        if (_selectedDates.isNotEmpty) {
                                          _selectedDate = _selectedDates.first;
                                        }
                                      });
                                    },
                            );
                          }).toList(),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Sharing applies only to the selected calendar date(s) and does not repeat weekly.',
                style: TextStyle(
                  fontSize: 11.5,
                  color: Colors.teal.shade800,
                  fontWeight: FontWeight.w500,
                ),
              ),
              if (_selectedService != null &&
                  (_selectedService!['provider_name'] ?? '')
                      .toString()
                      .trim()
                      .isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF0FDFA),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.teal.shade100),
                  ),
                  child: Text(
                    'Provider: ${_selectedService!['provider_name']} • ${_selectedService!['service_name'] ?? 'Service'}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.teal.shade900,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              TextField(
                controller: _notesController,
                enabled: !_isSubmitting,
                maxLines: 2,
                decoration: _inputDecoration(
                  label: 'Instructions / Notes (Optional)',
                  icon: Icons.note_alt_outlined,
                ),
              ),

              if (_submitError != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.red.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.red.shade200),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.error_outline,
                          size: 18, color: Colors.red.shade700),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _submitError!,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Colors.red.shade800,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 18),

              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed:
                          _isSubmitting ? null : () => Navigator.pop(context),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton.icon(
                      key: const Key('resident_share_submit_button'),
                      onPressed: (_isSubmitting ||
                              _isLoadingAddress ||
                              !_hasSavedAddress ||
                              _isLoadingServices ||
                              _services.isEmpty)
                          ? null
                          : _submit,
                      icon: _isSubmitting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.send_rounded, size: 18),
                      label: Text(
                        _isSubmitting ? 'Sharing...' : 'Share Service',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF00796B),
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: Colors.grey.shade300,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFriendAddressBox() {
    if (_isLoadingAddress) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: const Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Loading friend\'s saved delivery address...',
                style: TextStyle(fontSize: 13, color: Color(0xFF64748B)),
              ),
            ),
          ],
        ),
      );
    }

    if (!_hasSavedAddress || _friendAddress.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.red.shade50,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.red.shade200),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber_rounded,
                size: 20, color: Colors.red.shade700),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _addressError ??
                    'Selected friend does not have a saved delivery address.',
                style: TextStyle(
                  fontSize: 13,
                  color: Colors.red.shade800,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFE0F2F1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF80CBC4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.location_on_outlined,
            size: 20,
            color: Color(0xFF00695C),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (_selectedFriend?['user_name'] ?? 'Friend').toString(),
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF00695C),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _friendAddress,
                  style: const TextStyle(
                    fontSize: 13.5,
                    color: Color(0xFF1E293B),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildServiceDropdown() {
    if (_isLoadingServices) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: const Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Loading your active services...',
                style: TextStyle(fontSize: 13, color: Color(0xFF64748B)),
              ),
            ),
          ],
        ),
      );
    }

    if (_servicesError != null) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.red.shade50,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.red.shade200),
        ),
        child: Text(
          _servicesError!,
          style: TextStyle(fontSize: 13, color: Colors.red.shade700),
        ),
      );
    }

    if (_services.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.orange.shade50,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.orange.shade200),
        ),
        child: Text(
          'You do not have any active regular services to share yet.',
          style: TextStyle(fontSize: 13, color: Colors.orange.shade900),
        ),
      );
    }

    return InputDecorator(
      decoration: _inputDecoration(
        label: 'Service',
        icon: Icons.cleaning_services_outlined,
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: _selectedServiceRequestId,
          isExpanded: true,
          isDense: true,
          items: _services.map((s) {
            final id = _toInt(s['request_id']);
            final name = (s['service_name'] ?? 'Service').toString().trim();
            final prov = (s['provider_name'] ?? '').toString().trim();
            final label = prov.isNotEmpty ? '$name • $prov' : name;
            return DropdownMenuItem<int>(
              value: id,
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w500),
              ),
            );
          }).toList(),
          onChanged: _isSubmitting
              ? null
              : (newReqId) {
                  if (newReqId == null) return;
                  final match = _services.firstWhere(
                    (s) => _toInt(s['request_id']) == newReqId,
                    orElse: () => <String, dynamic>{},
                  );
                  if (match.isNotEmpty) {
                    setState(() {
                      _applySelectedService(match);
                    });
                  }
                },
        ),
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Text(
      title,
      style: const TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w700,
        color: Color(0xFF1E293B),
      ),
    );
  }

  InputDecoration _inputDecoration({
    required String label,
    required IconData icon,
  }) {
    return InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon, size: 19, color: const Color(0xFF00796B)),
      isDense: true,
      filled: true,
      fillColor: const Color(0xFFF8FAFC),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFF00796B), width: 1.4),
      ),
    );
  }
}
