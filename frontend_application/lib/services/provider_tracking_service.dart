import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import 'api_service.dart';
import 'global.dart';

/// Background GPS tracking and live geofence synchronization service for Providers.
///
/// Principles:
/// 1. GPS is NEVER compulsory. Startup, login, and all dashboard features work
///    normally without GPS or location permissions.
/// 2. Tracking starts automatically upon Provider login ONLY when permissions and GPS are available.
/// 3. Residents are NEVER tracked.
/// 4. Operates in background (and screen lock) via platform-specific foreground service on Android
///    and background location updates on iOS.
/// 5. Automatically stops on Provider logout or session expiration.
class ProviderTrackingService {
  ProviderTrackingService._internal();
  static final ProviderTrackingService instance = ProviderTrackingService._internal();

  StreamSubscription<Position>? _positionSubscription;
  Timer? _resumeMonitorTimer;
  int? _activeProviderUserId;
  bool _isTracking = false;

  bool get isTracking => _isTracking;
  int? get activeProviderUserId => _activeProviderUserId;

  /// Starts live location tracking for the logged-in Provider.
  /// Never blocks the caller, never throws, and never prompts aggressively.
  Future<void> startTrackingForProvider(int providerUserId) async {
    // Safety check: only Providers may be tracked
    if (currentUser?.role != "PROVIDER" || currentUser?.userId != providerUserId) {
      debugPrint("[ProviderTrackingService] Aborted: user is not an active provider.");
      return;
    }

    _activeProviderUserId = providerUserId;

    // Stop any existing stream before starting a new one
    await stopTracking(keepSession: true);

    try {
      // 1. Check if location service (GPS) is enabled on the device
      final bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        debugPrint("[ProviderTrackingService] GPS is disabled on device. Tracking is inactive.");
        _startResumeMonitor();
        return;
      }

      // 2. Check location permissions gently without blocking or spamming
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) {
          debugPrint("[ProviderTrackingService] Location permission denied. Tracking is inactive.");
          _startResumeMonitor();
          return;
        }
      }

      if (permission == LocationPermission.deniedForever) {
        debugPrint("[ProviderTrackingService] Location permission permanently denied. Tracking is inactive.");
        _startResumeMonitor();
        return;
      }

      // 3. Configure platform-specific background location settings
      LocationSettings locationSettings;
      if (kIsWeb) {
        locationSettings = const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 10,
        );
      } else if (Platform.isAndroid) {
        locationSettings = AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 10,
          forceLocationManager: true,
          intervalDuration: const Duration(seconds: 15),
          foregroundNotificationConfig: const ForegroundNotificationConfig(
            notificationTitle: "DailyVisitor Service Tracking",
            notificationText: "Live location is active to notify nearby residents when your delivery service approaches.",
            enableWakeLock: true,
          ),
        );
      } else if (Platform.isIOS) {
        locationSettings = AppleSettings(
          accuracy: LocationAccuracy.high,
          activityType: ActivityType.fitness,
          distanceFilter: 10,
          pauseLocationUpdatesAutomatically: true,
          showBackgroundLocationIndicator: true,
        );
      } else {
        locationSettings = const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 10,
        );
      }

      // 4. Start listening to live location stream
      _positionSubscription = Geolocator.getPositionStream(
        locationSettings: locationSettings,
      ).listen(
        (Position position) => _onPositionUpdate(position),
        onError: (error) {
          debugPrint("[ProviderTrackingService] Position stream error: $error");
          _isTracking = false;
        },
        cancelOnError: false,
      );

      _isTracking = true;
      _stopResumeMonitor();
      debugPrint("[ProviderTrackingService] Tracking started successfully for provider $providerUserId");

      // Send initial position immediately if available
      try {
        final lastKnown = await Geolocator.getLastKnownPosition();
        if (lastKnown != null) {
          _sendLiveLocationUpdate(lastKnown);
        }
      } catch (_) {}
    } catch (e) {
      debugPrint("[ProviderTrackingService] Failed to initialize tracking: $e");
      _isTracking = false;
      _startResumeMonitor();
    }
  }

  /// Handles incoming GPS position update from device stream.
  void _onPositionUpdate(Position position) {
    // Validate session: if user has logged out or changed, stop immediately
    if (currentUser == null ||
        currentUser?.role != "PROVIDER" ||
        currentUser?.userId != _activeProviderUserId) {
      debugPrint("[ProviderTrackingService] Provider session ended. Stopping tracking stream.");
      stopTracking();
      return;
    }

    _sendLiveLocationUpdate(position);
  }

  /// Sends live coordinates to backend endpoint POST /api/provider/live-location.
  Future<void> _sendLiveLocationUpdate(Position position) async {
    final providerId = _activeProviderUserId;
    if (providerId == null || currentUser == null) return;

    // Filter out completely invalid or excessively inaccurate GPS pings (> 100m)
    if (position.accuracy > 100) {
      debugPrint("[ProviderTrackingService] Inaccurate GPS reading ignored: ${position.accuracy}m");
      return;
    }

    try {
      final payload = {
        'provider_user_id': providerId,
        'latitude': position.latitude,
        'longitude': position.longitude,
        'accuracy': position.accuracy,
        'heading': position.heading,
        'speed': position.speed,
      };

      await ApiService.post(
        '/api/provider/live-location',
        body: payload,
        headers: {'x-user-id': '$providerId'},
      );
    } catch (e) {
      // Non-fatal background network blip
      debugPrint("[ProviderTrackingService] Failed to send live location: $e");
    }
  }

  /// Monitors silently for GPS/permission restoration while Provider session is active.
  void _startResumeMonitor() {
    _resumeMonitorTimer?.cancel();
    _resumeMonitorTimer = Timer.periodic(const Duration(seconds: 30), (timer) async {
      if (currentUser == null ||
          currentUser?.role != "PROVIDER" ||
          _activeProviderUserId == null) {
        timer.cancel();
        return;
      }

      if (_isTracking) {
        timer.cancel();
        return;
      }

      try {
        final serviceEnabled = await Geolocator.isLocationServiceEnabled();
        if (!serviceEnabled) return;

        final permission = await Geolocator.checkPermission();
        if (permission == LocationPermission.always ||
            permission == LocationPermission.whileInUse) {
          timer.cancel();
          debugPrint("[ProviderTrackingService] GPS/Permission restored. Resuming tracking...");
          startTrackingForProvider(_activeProviderUserId!);
        }
      } catch (_) {}
    });
  }

  void _stopResumeMonitor() {
    _resumeMonitorTimer?.cancel();
    _resumeMonitorTimer = null;
  }

  /// Stops tracking when Provider logs out or session is invalidated.
  Future<void> stopTracking({bool keepSession = false}) async {
    try {
      await _positionSubscription?.cancel();
    } catch (_) {}
    _positionSubscription = null;
    _isTracking = false;

    if (!keepSession) {
      _stopResumeMonitor();
      _activeProviderUserId = null;
    }

    debugPrint("[ProviderTrackingService] Tracking stopped.");
  }
}
