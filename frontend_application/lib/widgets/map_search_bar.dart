import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../services/map_search_service.dart';

/// Creates a clearly visible RED PIN MARKER at [point] separate from user/provider markers.
Marker buildRedSearchPinMarker({
  required LatLng point,
  String? label,
}) {
  return Marker(
    point: point,
    width: label != null && label.isNotEmpty ? 130 : 60,
    height: label != null && label.isNotEmpty ? 76 : 58,
    alignment: Alignment.topCenter,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label != null && label.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            margin: const EdgeInsets.only(bottom: 2),
            decoration: BoxDecoration(
              color: Colors.red.shade700,
              borderRadius: BorderRadius.circular(8),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black26,
                  blurRadius: 4,
                  offset: Offset(0, 1),
                ),
              ],
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.22),
                shape: BoxShape.circle,
              ),
            ),
            const Icon(
              Icons.location_pin,
              color: Colors.red,
              size: 40,
            ),
          ],
        ),
      ],
    ),
  );
}

/// Reusable debounced map search bar with suggestion dropdown, loading spinner,
/// stale-response guard, and online/offline source indicator.
class MapSearchBar extends StatefulWidget {
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String hintText;
  final bool dense;
  final MapSearchService? searchService;
  final OnlinePlacesFetcher? overrideOnlineFetcher;
  final ValueChanged<Map<String, dynamic>> onPlaceSelected;
  final VoidCallback? onClear;
  final String? externalQueryTrigger;

  const MapSearchBar({
    super.key,
    this.controller,
    this.focusNode,
    this.hintText = 'Search city, society, market, hospital, street...',
    this.dense = false,
    this.searchService,
    this.overrideOnlineFetcher,
    required this.onPlaceSelected,
    this.onClear,
    this.externalQueryTrigger,
  });

  @override
  State<MapSearchBar> createState() => _MapSearchBarState();
}

class _MapSearchBarState extends State<MapSearchBar> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  late final bool _ownsController;
  late final bool _ownsFocusNode;
  late final MapSearchService _searchService;

  Timer? _debounce;
  int _requestSequence = 0;
  bool _isSearching = false;
  bool _hasSearchedOnce = false;
  String? _statusHint;
  MapSearchSourceMode _sourceMode = MapSearchSourceMode.online;
  List<Map<String, dynamic>> _results = const [];

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _ownsFocusNode = widget.focusNode == null;
    _controller = widget.controller ?? TextEditingController();
    _focusNode = widget.focusNode ?? FocusNode();
    _searchService = widget.searchService ?? MapSearchService.instance;
  }

  @override
  void didUpdateWidget(covariant MapSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final trigger = widget.externalQueryTrigger;
    if (trigger != null &&
        trigger.isNotEmpty &&
        trigger != oldWidget.externalQueryTrigger) {
      _controller.text = trigger;
      _onQueryChanged(trigger);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    if (_ownsController) _controller.dispose();
    if (_ownsFocusNode) _focusNode.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    final trimmed = value.trim();
    if (trimmed.length < 2) {
      _requestSequence++;
      setState(() {
        _isSearching = false;
        _hasSearchedOnce = false;
        _results = const [];
        _statusHint = null;
      });
      return;
    }

    setState(() {
      _isSearching = true;
    });

    final int mySeq = ++_requestSequence;
    _debounce = Timer(const Duration(milliseconds: 300), () async {
      final resp = await _searchService.searchPlaces(
        trimmed,
        limit: 8,
        overrideOnlineFetcher: widget.overrideOnlineFetcher,
      );
      if (!mounted || mySeq != _requestSequence) return;
      setState(() {
        _isSearching = false;
        _hasSearchedOnce = true;
        _results = resp.places;
        _sourceMode = resp.sourceMode;
        _statusHint = resp.statusHint;
      });
    });
  }

  void _clearSearch() {
    _debounce?.cancel();
    _requestSequence++;
    _controller.clear();
    _focusNode.unfocus();
    setState(() {
      _isSearching = false;
      _hasSearchedOnce = false;
      _results = const [];
      _statusHint = null;
    });
    widget.onClear?.call();
  }

  void _selectResult(Map<String, dynamic> place) {
    _debounce?.cancel();
    _requestSequence++;
    final name = (place['name'] ?? place['display_name'] ?? 'Selected Place')
        .toString();
    _controller.text = name;
    _focusNode.unfocus();
    setState(() {
      _isSearching = false;
      _hasSearchedOnce = false;
      _results = const [];
    });
    widget.onPlaceSelected(place);
  }

  IconData _iconForCategory(String type) {
    switch (type.toLowerCase()) {
      case 'city':
      case 'town':
        return Icons.location_city;
      case 'hospital':
      case 'clinic':
        return Icons.local_hospital;
      case 'education':
      case 'school':
      case 'university':
      case 'college':
        return Icons.school;
      case 'market':
      case 'mall':
      case 'shop':
        return Icons.storefront;
      case 'road':
      case 'street':
      case 'residential':
      case 'motorway':
      case 'primary':
      case 'secondary':
        return Icons.add_road;
      default:
        return Icons.place;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _controller,
          focusNode: _focusNode,
          onChanged: _onQueryChanged,
          textInputAction: TextInputAction.search,
          onSubmitted: _onQueryChanged,
          decoration: InputDecoration(
            hintText: widget.hintText,
            hintStyle: TextStyle(fontSize: widget.dense ? 12.5 : 14),
            prefixIcon: const Icon(Icons.search, color: Colors.blue),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_isSearching)
                  const Padding(
                    padding: EdgeInsets.only(right: 6),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                if (_controller.text.isNotEmpty)
                  IconButton(
                    tooltip: 'Clear search',
                    icon: const Icon(Icons.clear, color: Colors.grey, size: 20),
                    onPressed: _clearSearch,
                  ),
              ],
            ),
            filled: true,
            fillColor: Colors.white,
            isDense: widget.dense,
            contentPadding: EdgeInsets.symmetric(
              horizontal: 14,
              vertical: widget.dense ? 8 : 12,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: Colors.grey.shade300),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: Colors.grey.shade300),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: Colors.blue, width: 1.5),
            ),
          ),
        ),
        if (_results.isNotEmpty || (_hasSearchedOnce && !_isSearching))
          Container(
            margin: const EdgeInsets.only(top: 6),
            constraints: BoxConstraints(maxHeight: widget.dense ? 190 : 250),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.grey.shade300),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.12),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(11),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_statusHint != null)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      color: _sourceMode == MapSearchSourceMode.offlineOnly
                          ? Colors.orange.shade50
                          : Colors.blue.shade50,
                      child: Row(
                        children: [
                          Icon(
                            _sourceMode == MapSearchSourceMode.offlineOnly
                                ? Icons.offline_pin_outlined
                                : Icons.public,
                            size: 13,
                            color: _sourceMode == MapSearchSourceMode.offlineOnly
                                ? Colors.orange.shade800
                                : Colors.blue.shade800,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _statusHint!,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color:
                                    _sourceMode == MapSearchSourceMode.offlineOnly
                                    ? Colors.orange.shade900
                                    : Colors.blue.shade900,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (_results.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Text(
                        _sourceMode == MapSearchSourceMode.offlineOnly
                            ? 'No matching place found in offline Punjab index. Try a Punjab city, locality, or major road, or tap the map directly.'
                            : 'No matching Pakistani locations found. Search is filtered to Pakistan — try another spelling or tap the map.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        itemCount: _results.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final place = _results[index];
                          final name = place['name']?.toString() ?? 'Place';
                          final display =
                              place['display_name']?.toString() ?? '';
                          final type = place['type']?.toString() ?? 'place';
                          final isOffline = place['source'] == 'offline';
                          return ListTile(
                            dense: true,
                            leading: Icon(
                              _iconForCategory(type),
                              color: Colors.red.shade600,
                              size: 20,
                            ),
                            title: Text(
                              name,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13.5,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              display,
                              style: TextStyle(
                                color: Colors.grey.shade700,
                                fontSize: 11.5,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: isOffline
                                    ? Colors.orange.shade50
                                    : Colors.green.shade50,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                isOffline ? 'Offline' : 'Online',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: isOffline
                                      ? Colors.orange.shade800
                                      : Colors.green.shade800,
                                ),
                              ),
                            ),
                            onTap: () => _selectResult(place),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
