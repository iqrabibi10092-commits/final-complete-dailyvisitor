import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../local_backend/api_router.dart';
import 'api_service.dart';

class AppClockState {
  final bool isSynced;
  final int version;
  final int effectiveUtcMsAtSync;
  final String timezone;
  final int? updatedByUserId;
  final String? updatedByRole;
  final bool isLoading;

  const AppClockState({
    required this.isSynced,
    required this.version,
    required this.effectiveUtcMsAtSync,
    this.timezone = 'Asia/Karachi',
    this.updatedByUserId,
    this.updatedByRole,
    this.isLoading = false,
  });

  AppClockState copyWith({
    bool? isSynced,
    int? version,
    int? effectiveUtcMsAtSync,
    String? timezone,
    int? updatedByUserId,
    String? updatedByRole,
    bool? isLoading,
  }) {
    return AppClockState(
      isSynced: isSynced ?? this.isSynced,
      version: version ?? this.version,
      effectiveUtcMsAtSync: effectiveUtcMsAtSync ?? this.effectiveUtcMsAtSync,
      timezone: timezone ?? this.timezone,
      updatedByUserId: updatedByUserId ?? this.updatedByUserId,
      updatedByRole: updatedByRole ?? this.updatedByRole,
      isLoading: isLoading ?? this.isLoading,
    );
  }
}

/// Centralized application clock synchronized with the backend/SQL Server.
/// Advances continuously using a local monotonic [Stopwatch] between syncs.
class AppClockService {
  static final AppClockService instance = AppClockService();

  static const int _pktOffsetMs = 5 * 60 * 60 * 1000;
  static const Duration _syncInterval = Duration(seconds: 5);

  final ValueNotifier<AppClockState> stateNotifier = ValueNotifier(
    const AppClockState(
      isSynced: false,
      version: 0,
      effectiveUtcMsAtSync: 0,
    ),
  );

  /// Fires only when the authoritative clock version changes (e.g. another role
  /// updated the date/time), allowing dashboards to reload date-dependent data.
  final ValueNotifier<int> clockVersionNotifier = ValueNotifier<int>(0);

  final Stopwatch _elapsedSinceSync = Stopwatch();
  Timer? _syncTimer;
  Future<bool>? _inFlightFetch;
  http.Client? _httpClient;

  @visibleForTesting
  void setHttpClientForTest(http.Client? client) {
    _httpClient = client;
  }

  /// Current effective App Date & Time in Asia/Karachi wall-clock fields.
  DateTime get now {
    final state = stateNotifier.value;
    if (!state.isSynced || state.effectiveUtcMsAtSync <= 0) {
      return DateTime.now();
    }
    final currentUtcMs =
        state.effectiveUtcMsAtSync + _elapsedSinceSync.elapsedMilliseconds;
    final pktUtc = DateTime.fromMillisecondsSinceEpoch(
      currentUtcMs + _pktOffsetMs,
      isUtc: true,
    );
    return DateTime(
      pktUtc.year,
      pktUtc.month,
      pktUtc.day,
      pktUtc.hour,
      pktUtc.minute,
      pktUtc.second,
    );
  }

  DateTime get todayDateOnly {
    final n = now;
    return DateTime(n.year, n.month, n.day);
  }

  String get todayYmd {
    final n = now;
    return '${n.year.toString().padLeft(4, '0')}-'
        '${n.month.toString().padLeft(2, '0')}-'
        '${n.day.toString().padLeft(2, '0')}';
  }

  void startAutoSync() {
    if (_syncTimer != null) return;
    _syncTimer = Timer.periodic(_syncInterval, (_) {
      fetchFromServer();
    });
  }

  void stopAutoSync() {
    _syncTimer?.cancel();
    _syncTimer = null;
  }

  Future<bool> fetchFromServer() {
    final existing = _inFlightFetch;
    if (existing != null) return existing;

    final future = _doFetch().whenComplete(() => _inFlightFetch = null);
    _inFlightFetch = future;
    return future;
  }

  Future<bool> _doFetch() async {
    try {
      if (_httpClient != null) {
        final uri = Uri.parse('${ApiService.baseUrl}/api/settings/app-datetime');
        final response =
            await _httpClient!.get(uri).timeout(const Duration(seconds: 6));
        if (response.statusCode >= 200 && response.statusCode < 300) {
          final decoded = jsonDecode(response.body);
          if (decoded is Map<String, dynamic> && decoded['success'] == true) {
            _applyServerSnapshot(decoded);
            return true;
          }
        }
        return false;
      }

      final response = await LocalBackendRouter.instance.dispatch(
        'GET',
        '/api/settings/app-datetime',
      );
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final decoded = response.body;
        if (decoded['success'] == true) {
          _applyServerSnapshot(decoded);
          return true;
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> updateDateTime(DateTime selectedPktDateTime) async {
    final formatted =
        '${selectedPktDateTime.year.toString().padLeft(4, '0')}-'
        '${selectedPktDateTime.month.toString().padLeft(2, '0')}-'
        '${selectedPktDateTime.day.toString().padLeft(2, '0')}T'
        '${selectedPktDateTime.hour.toString().padLeft(2, '0')}:'
        '${selectedPktDateTime.minute.toString().padLeft(2, '0')}:00';

    stateNotifier.value = stateNotifier.value.copyWith(isLoading: true);
    try {
      final res = await ApiService.put(
        '/api/settings/app-datetime',
        body: {'app_datetime': formatted},
      );
      if (res is Map<String, dynamic>) {
        _applyServerSnapshot(res);
      }
      return Map<String, dynamic>.from(res as Map);
    } finally {
      stateNotifier.value = stateNotifier.value.copyWith(isLoading: false);
    }
  }

  Future<Map<String, dynamic>> resetToRealTime() async {
    stateNotifier.value = stateNotifier.value.copyWith(isLoading: true);
    try {
      final res = await ApiService.put(
        '/api/settings/app-datetime',
        body: {'reset_to_real_time': true},
      );
      if (res is Map<String, dynamic>) {
        _applyServerSnapshot(res);
      }
      return Map<String, dynamic>.from(res as Map);
    } finally {
      stateNotifier.value = stateNotifier.value.copyWith(isLoading: false);
    }
  }

  /// Syncs immediately from response headers attached by backend middleware.
  void syncFromHeaders(Map<String, String> headers) {
    final versionRaw = headers['x-app-clock-version'];
    final utcMsRaw = headers['x-app-utc-ms'];
    if (versionRaw == null || utcMsRaw == null) return;

    final newVersion = int.tryParse(versionRaw);
    final newUtcMs = int.tryParse(utcMsRaw);
    if (newVersion == null || newUtcMs == null || newUtcMs <= 0) return;

    final prev = stateNotifier.value;
    final versionChanged = prev.isSynced && newVersion != prev.version;
    final needsRefresh = !prev.isSynced || newVersion != prev.version;

    if (needsRefresh) {
      _elapsedSinceSync
        ..reset()
        ..start();
      stateNotifier.value = prev.copyWith(
        isSynced: true,
        version: newVersion,
        effectiveUtcMsAtSync: newUtcMs,
      );
      if (versionChanged) {
        clockVersionNotifier.value = newVersion;
      }
    }
  }

  void _applyServerSnapshot(Map<String, dynamic> data) {
    final utcMs = (data['effective_app_utc_ms'] as num?)?.toInt();
    final version = (data['version'] as num?)?.toInt() ?? 0;
    if (utcMs == null || utcMs <= 0) return;

    final prev = stateNotifier.value;
    final versionChanged = prev.isSynced && version != prev.version;

    _elapsedSinceSync
      ..reset()
      ..start();

    stateNotifier.value = AppClockState(
      isSynced: true,
      version: version,
      effectiveUtcMsAtSync: utcMs,
      timezone: data['timezone']?.toString() ?? 'Asia/Karachi',
      updatedByUserId: (data['updated_by_user_id'] as num?)?.toInt(),
      updatedByRole: data['updated_by_role']?.toString(),
      isLoading: false,
    );

    if (versionChanged || (prev.version == 0 && version > 0)) {
      clockVersionNotifier.value = version;
    }
  }

  @visibleForTesting
  void setSimulatedNowForTest(DateTime pktDateTime, {int version = 1}) {
    final utcMs = DateTime.utc(
          pktDateTime.year,
          pktDateTime.month,
          pktDateTime.day,
          pktDateTime.hour,
          pktDateTime.minute,
          pktDateTime.second,
        ).millisecondsSinceEpoch -
        _pktOffsetMs;
    _elapsedSinceSync
      ..reset()
      ..start();
    stateNotifier.value = AppClockState(
      isSynced: true,
      version: version,
      effectiveUtcMsAtSync: utcMs,
      timezone: 'Asia/Karachi',
    );
    clockVersionNotifier.value = version;
  }

  @visibleForTesting
  void resetForTest() {
    stopAutoSync();
    _elapsedSinceSync
      ..stop()
      ..reset();
    stateNotifier.value = const AppClockState(
      isSynced: false,
      version: 0,
      effectiveUtcMsAtSync: 0,
    );
    clockVersionNotifier.value = 0;
    _httpClient = null;
  }
}
