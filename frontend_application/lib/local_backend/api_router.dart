import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'db_manager.dart';
import 'features/announcements_feature.dart';
import 'features/alternative_products_feature.dart';
import 'features/advertisements_feature.dart';
import 'features/app_settings_feature.dart';
import 'features/attendance_history_feature.dart';
import 'features/attendance_tracking_feature.dart';
import 'features/auth_feature.dart';
import 'features/complaints_feature.dart';
import 'features/emergency_contacts_feature.dart';
import 'features/friends_feature.dart';
import 'features/price_revisions_feature.dart';
import 'features/location_search_feature.dart';
import 'features/notifications_feature.dart';
import 'features/payments_feature.dart';
import 'features/provider_services_feature.dart';
import 'features/provider_visits_feature.dart';
import 'features/ratings_feature.dart';
import 'features/resident_my_services_feature.dart';
import 'features/resident_requests_feature.dart';
import 'features/resident_search_feature.dart';
import 'features/subscription_termination_feature.dart';
import 'features/temporary_pause_feature.dart';
import 'helpers/app_helpers.dart';

class LocalResponse {
  final int statusCode;
  final Map<String, dynamic> body;
  final Map<String, String> headers;

  const LocalResponse(
    this.statusCode,
    this.body, {
    this.headers = const {},
  });

  bool get isSuccess => statusCode >= 200 && statusCode < 300;
}

class LocalRouteException implements Exception {
  final int statusCode;
  final String message;
  final dynamic data;

  const LocalRouteException(this.statusCode, this.message, {this.data});

  @override
  String toString() => message;
}

/// Central in-process router replacing Express `server.js`.
///
/// Dispatches API requests from [ApiService] to Dart feature handlers backed
/// by [LocalDatabaseManager], attaches live AppClock sync headers, and runs
/// the background auto-confirm sweep timer.
class LocalBackendRouter {
  LocalBackendRouter._();

  static final LocalBackendRouter instance = LocalBackendRouter._();

  Timer? _autoConfirmTimer;

  void startAutoConfirmTimer({
    Duration interval = const Duration(seconds: 30),
  }) {
    _autoConfirmTimer?.cancel();
    _autoConfirmTimer = Timer.periodic(interval, (_) {
      try {
        if (!LocalDatabaseManager.instance.isOpen) return;
        AttendanceService.processExpiredConfirmations(
          LocalDatabaseManager.instance.database,
        );
        PriceRevisionsHandler.applyDuePriceRevisions(
          LocalDatabaseManager.instance.database,
        );
      } catch (_) {}
    });
  }

  void stopAutoConfirmTimer() {
    _autoConfirmTimer?.cancel();
    _autoConfirmTimer = null;
  }

  Future<LocalResponse> dispatch(
    String method,
    String endpoint, {
    Map<String, String>? queryParameters,
    Map<String, String>? headers,
    Map<String, dynamic>? body,
    Map<String, String>? fields,
    File? imageFile,
    Uint8List? imageBytes,
    String? imageFilename,
  }) async {
    final db = await LocalDatabaseManager.instance.getDatabase();
    return dispatchWithDb(
      db,
      method,
      endpoint,
      queryParameters: queryParameters,
      headers: headers,
      body: body,
      fields: fields,
      imageFile: imageFile,
      imageBytes: imageBytes,
      imageFilename: imageFilename,
    );
  }

  Future<LocalResponse> dispatchWithDb(
    Database db,
    String method,
    String endpoint, {
    Map<String, String>? queryParameters,
    Map<String, String>? headers,
    Map<String, dynamic>? body,
    Map<String, String>? fields,
    File? imageFile,
    Uint8List? imageBytes,
    String? imageFilename,
  }) async {
    final upperMethod = method.trim().toUpperCase();
    final parsedUri = Uri.tryParse(endpoint.trim());
    var path = parsedUri?.path ?? endpoint.trim();
    if (!path.startsWith('/')) path = '/$path';
    if (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }

    final mergedQuery = <String, String>{
      ...?parsedUri?.queryParameters,
      ...?queryParameters,
    };
    final normalizedHeaders = <String, String>{};
    headers?.forEach((k, v) {
      normalizedHeaders[k.toLowerCase()] = v;
    });
    final payload = body ?? <String, dynamic>{...?fields};

    LocalResponse response;
    try {
      response = await _route(
        db: db,
        method: upperMethod,
        path: path,
        query: mergedQuery,
        headers: normalizedHeaders,
        body: payload,
        fields: fields ?? const <String, String>{},
        imageFile: imageFile,
        imageBytes: imageBytes,
        imageFilename: imageFilename,
      );
    } on LocalRouteException catch (e) {
      response = LocalResponse(e.statusCode, {
        'success': false,
        'message': e.message,
      });
    } catch (e) {
      response = LocalResponse(500, {
        'success': false,
        'message': 'Local backend error: $e',
      });
    }

    // Attach AppClock sync headers (mirrors backend/server.js middleware)
    final clock = AppClockHelper.getAppClockSnapshot(db);
    final enrichedHeaders = <String, String>{
      ...response.headers,
      'x-app-datetime': clock['effective_app_datetime'].toString(),
      'x-app-clock-version': clock['version'].toString(),
      'x-app-utc-ms': clock['effective_app_utc_ms'].toString(),
    };

    return LocalResponse(
      response.statusCode,
      response.body,
      headers: enrichedHeaders,
    );
  }

  Future<LocalResponse> _route({
    required Database db,
    required String method,
    required String path,
    required Map<String, String> query,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
    required Map<String, String> fields,
    File? imageFile,
    Uint8List? imageBytes,
    String? imageFilename,
  }) async {
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    // Expect paths like /api/<module>/...
    final routeSegs =
        (segments.isNotEmpty && segments.first == 'api') ? segments.sublist(1) : segments;

    if (routeSegs.isEmpty) {
      return const LocalResponse(404, {'success': false, 'message': 'Route not found'});
    }

    final module = routeSegs[0];
    final rest = routeSegs.sublist(1);

    // 1. /api/settings/*
    if (module == 'settings') {
      if (rest.length == 1 && rest[0] == 'app-datetime') {
        if (method == 'GET') return AppSettingsHandler.getAppDateTime(db);
        if (method == 'PUT') {
          return AppSettingsHandler.updateAppDateTime(
            db,
            body: body,
            headers: headers,
          );
        }
      }
    }

    // 2. /api/auth/*
    if (module == 'auth') {
      if (rest.length == 1 && rest[0] == 'signup' && method == 'POST') {
        final mergedFields = <String, String>{...fields};
        body.forEach((k, v) {
          if (v != null && !mergedFields.containsKey(k)) {
            mergedFields[k] = v.toString();
          }
        });
        Uint8List? bytes = imageBytes;
        if (bytes == null && imageFile != null && imageFile.existsSync()) {
          bytes = await imageFile.readAsBytes();
        }
        return AuthHandler.signup(
          db,
          body: mergedFields,
          imageBytes: bytes,
          imageFilename: imageFilename ?? imageFile?.path.split(Platform.pathSeparator).last,
        );
      }
      if (rest.length == 1 && (rest[0] == 'login' || rest[0] == 'login_user') && (method == 'POST' || method == 'GET')) {
        final loginQuery = <String, String>{...query};
        body.forEach((k, v) {
          if (v != null && !loginQuery.containsKey(k)) {
            loginQuery[k] = v.toString();
          }
        });
        return AuthHandler.loginUser(db, query: loginQuery);
      }
      if (rest.length == 2 && rest[0] == 'profile' && method == 'GET') {
        final userId = int.tryParse(rest[1]) ?? 0;
        return AuthHandler.getProfile(db, userId);
      }
      if (rest.length == 3 && rest[0] == 'profile' && rest[2] == 'image') {
        final userId = int.tryParse(rest[1]) ?? 0;
        if (method == 'POST' || method == 'PUT') {
          Uint8List? bytes = imageBytes;
          if (bytes == null && imageFile != null && imageFile.existsSync()) {
            bytes = await imageFile.readAsBytes();
          }
          return AuthHandler.updateProfileImage(
            db,
            targetUserId: userId,
            headers: headers,
            body: body,
            imageBytes: bytes,
            imageFilename: imageFilename ?? imageFile?.path.split(Platform.pathSeparator).last,
          );
        }
        if (method == 'DELETE') {
          return AuthHandler.deleteProfileImage(
            db,
            targetUserId: userId,
            headers: headers,
            query: query,
          );
        }
      }
    }

    // 3. /api/location/*
    if (module == 'location') {
      if (rest.length == 1 && rest[0] == 'search' && method == 'GET') {
        return LocationSearchHandler.searchPlaces(query);
      }
      if (rest.length == 1 && rest[0] == 'reverse' && method == 'GET') {
        return LocationSearchHandler.reverseGeocode(query);
      }
    }

    // 4. /api/provider/*
    if (module == 'provider') {
      if (rest.isNotEmpty && rest[0] == 'visits') {
        return _routeVisits(
          db: db,
          method: method,
          rest: rest.sublist(1),
          query: query,
          body: body,
        );
      }
      if (rest.length == 2 && rest[0] == 'services' && method == 'GET') {
        return ProviderHandler.getProviderCatalogForUser(
          db,
          int.tryParse(rest[1]) ?? 0,
          serviceNameQuery: query['service_name'] ?? query['serviceType'],
        );
      }
      if (rest.length == 2 && rest[0] == 'profile' && method == 'GET') {
        return ProviderHandler.getProviderProfile(
          db,
          int.tryParse(rest[1]) ?? 0,
        );
      }
      if (rest.length == 2 && rest[0] == 'shifts') {
        final uid = int.tryParse(rest[1]) ?? 0;
        if (method == 'GET') return ProviderHandler.getProviderShifts(db, uid);
        if (method == 'POST') return ProviderHandler.saveProviderShifts(db, uid, body);
      }
      if (rest.length == 2 && rest[0] == 'location') {
        final uid = int.tryParse(rest[1]) ?? 0;
        if (method == 'GET') return ProviderHandler.getProviderLocation(db, uid);
        if (method == 'PUT' || method == 'POST') {
          return ProviderHandler.updateProviderLocation(db, uid, body);
        }
      }
      if (rest.length == 1 && rest[0] == 'service' && method == 'POST') {
        return ProviderHandler.addProviderService(db, body);
      }
      if (rest.length == 2 && rest[0] == 'service' && method == 'PUT') {
        return ProviderHandler.updateProviderService(db, int.tryParse(rest[1]) ?? 0, body);
      }
      if (rest.length == 3 && rest[0] == 'service') {
        final pid = int.tryParse(rest[1]) ?? 0;
        if (rest[2] == 'active-residents' && method == 'GET') {
          return ProviderHandler.getActiveRegularResidentsForOffering(
            db,
            pid,
            headers: headers,
            query: query,
          );
        }
        if (rest[2] == 'end-resident' && method == 'POST') {
          return ProviderHandler.endServiceForOneResident(
            db,
            pid,
            headers: headers,
            body: body,
          );
        }
        if (rest[2] == 'deactivate' && (method == 'PATCH' || method == 'PUT' || method == 'POST')) {
          return ProviderHandler.setProviderServiceStatus(
            db,
            pid,
            isActive: false,
            headers: headers,
            body: body,
          );
        }
        if (rest[2] == 'reactivate' && (method == 'PATCH' || method == 'PUT')) {
          return ProviderHandler.setProviderServiceStatus(db, pid, isActive: true);
        }
        if (rest[2] == 'status' && method == 'PATCH') {
          final active = body['is_active'] == true || body['is_active'] == 1;
          return ProviderHandler.setProviderServiceStatus(db, pid, isActive: active);
        }
      }
      if (rest.isNotEmpty && rest[0] == 'customers' && method == 'GET') {
        final pid = rest.length >= 2 ? int.tryParse(rest[1]) : null;
        return ProviderHandler.getProviderCustomers(
          db,
          providerIdParam: pid,
          userIdQuery: query['user_id'] ?? query['provider_id'],
        );
      }
      if (rest.isNotEmpty && rest[0] == 'location-history') {
        if (rest.length == 1) {
          if (method == 'POST') {
            return ProviderHandler.recordLocationAndProximity(db, body: body);
          }
          if (method == 'GET') {
            return ProviderHandler.getLocationHistory(db, query: query);
          }
        }
        if (rest.length == 2) {
          if (rest[1] == 'current-location' && method == 'GET') {
            return ProviderHandler.getCurrentLocation(db, query: query);
          }
          if (rest[1] == 'i-am-here' && method == 'POST') {
            return ProviderHandler.recordLocationAndProximity(
              db,
              body: body,
              forceImmediateBroadcast: true,
            );
          }
          if (method == 'POST') {
            return ProviderHandler.recordLocationAndProximity(
              db,
              pathUserId: int.tryParse(rest[1]),
              body: body,
            );
          }
          if (method == 'GET') {
            return ProviderHandler.getLocationHistory(
              db,
              pathUserId: int.tryParse(rest[1]),
              query: query,
            );
          }
        }
      }
      if (rest.isNotEmpty && rest[0] == 'current-location') {
        final uid = rest.length >= 2 ? int.tryParse(rest[1]) : null;
        if (method == 'POST') {
          return ProviderHandler.recordLocationAndProximity(
            db,
            pathUserId: uid,
            body: body,
          );
        }
        if (method == 'GET') {
          final q = uid != null ? <String, String>{...query, 'user_id': uid.toString()} : query;
          return ProviderHandler.getCurrentLocation(db, query: q);
        }
      }
      if (rest.length == 1 && rest[0] == 'i-am-here') {
        if (method == 'POST') {
          return ProviderHandler.recordLocationAndProximity(
            db,
            body: body,
            forceImmediateBroadcast: true,
          );
        }
        if (method == 'GET') {
          return ProviderHandler.getLocationHistory(db, query: query);
        }
      }
      if (rest.isNotEmpty && rest[0] == 'live-location' && method == 'POST') {
        final uid = rest.length >= 2 ? int.tryParse(rest[1]) : null;
        return ProviderHandler.recordLocationAndProximity(
          db,
          pathUserId: uid,
          body: body,
        );
      }
      if (rest.length == 1 && method == 'GET') {
        final uid = int.tryParse(rest[0]);
        if (uid != null && uid > 0) {
          return ProviderHandler.getMyServices(
            db,
            uid,
            statusFilter: query['status'],
          );
        }
      }
    }

    // 5. /api/provider-visits/* & /api/visits/*
    if (module == 'provider-visits' || module == 'visits') {
      return _routeVisits(
        db: db,
        method: method,
        rest: rest,
        query: query,
        body: body,
      );
    }

    // 6. /api/resident/*
    if (module == 'resident') {
      if (rest.length == 1 && rest[0] == 'catalog' && method == 'GET') {
        return ResidentCatalogAndSearchHandler.getCatalog(db);
      }
      if (rest.isNotEmpty && rest[0] == 'services' && method == 'GET') {
        if (rest.length == 1 && query['resident_id'] == null && query['user_id'] == null) {
          return ResidentCatalogAndSearchHandler.getCatalog(db);
        }
        final uid = rest.length >= 2
            ? int.tryParse(rest[1])
            : int.tryParse(query['resident_id'] ?? query['user_id'] ?? '');
        final authUid =
            int.tryParse((headers['x-user-id'] ?? headers['user-id'] ?? '').trim());
        return ResidentMyServicesHandler.getResidentServices(
          db,
          paramResidentId: uid,
          authUserId: authUid,
          query: query,
        );
      }
      if (rest.isNotEmpty && rest[0] == 'my-services' && method == 'GET') {
        final uid = rest.length >= 2
            ? int.tryParse(rest[1])
            : int.tryParse(query['user_id'] ?? '');
        final authUid =
            int.tryParse((headers['x-user-id'] ?? headers['user-id'] ?? '').trim());
        return ResidentMyServicesHandler.getResidentServices(
          db,
          paramResidentId: uid,
          authUserId: authUid,
          query: query,
        );
      }
      if (rest.length == 2 &&
          rest[0] == 'providers' &&
          rest[1] == 'search' &&
          (method == 'GET' || method == 'POST')) {
        final searchBody = <String, dynamic>{...query, ...body};
        if (searchBody['resident_id'] == null && searchBody['user_id'] != null) {
          searchBody['resident_id'] = searchBody['user_id'];
        }
        return ResidentCatalogAndSearchHandler.searchProviders(db, body: searchBody);
      }
      if (rest.length == 1 &&
          rest[0] == 'search-providers' &&
          (method == 'GET' || method == 'POST')) {
        final searchBody = <String, dynamic>{...query, ...body};
        if (searchBody['resident_id'] == null && searchBody['user_id'] != null) {
          searchBody['resident_id'] = searchBody['user_id'];
        }
        return ResidentCatalogAndSearchHandler.searchProviders(db, body: searchBody);
      }
      if (rest.length == 2 &&
          rest[0] == 'providers' &&
          rest[1] == 'map' &&
          method == 'GET') {
        return ResidentCatalogAndSearchHandler.getProvidersMap(db, query: query);
      }
      if (rest.length == 1 && rest[0] == 'providers-map' && method == 'GET') {
        return ResidentCatalogAndSearchHandler.getProvidersMap(db, query: query);
      }
      if (rest.isNotEmpty && rest[0] == 'location') {
        final uid = rest.length >= 2
            ? int.tryParse(rest[1]) ?? 0
            : int.tryParse((query['user_id'] ?? body['user_id'] ?? '').toString()) ?? 0;
        if (method == 'GET') {
          return ResidentCatalogAndSearchHandler.getLocation(db, uid);
        }
        if (method == 'PUT' || method == 'POST') {
          return ResidentCatalogAndSearchHandler.saveLocation(
            db,
            userId: uid,
            headers: headers,
            body: body,
          );
        }
      }
      if (rest.length == 1 &&
          (rest[0] == 'requests' || rest[0] == 'service-request') &&
          method == 'POST') {
        return ResidentRequestsHandler.createServiceRequest(db, body: body);
      }
      if (rest.length == 2 &&
          rest[0] == 'requests' &&
          (method == 'PUT' || method == 'PATCH')) {
        return ResidentRequestsHandler.updateServiceRequest(
          db,
          requestId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 3 &&
          rest[0] == 'requests' &&
          rest[2] == 'skip-dates' &&
          method == 'POST') {
        return ResidentRequestsHandler.skipDeliveryDates(
          db,
          requestId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 3 &&
          rest[0] == 'requests' &&
          rest[2] == 'resume-dates' &&
          method == 'POST') {
        return ResidentRequestsHandler.resumeDeliveryDates(
          db,
          requestId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if ((rest.length == 4 || (rest.length == 5 && rest[4] == 'cancel')) &&
          rest[0] == 'requests' &&
          rest[2] == 'extra-dates' &&
          (method == 'DELETE' || method == 'POST')) {
        return ResidentRequestsHandler.cancelExtraDate(
          db,
          requestId: int.tryParse(rest[1]) ?? 0,
          serviceDate: rest[3],
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 3 &&
          rest[0] == 'requests' &&
          (rest[2] == 'accept' || rest[2] == 'reject') &&
          (method == 'POST' || method == 'PUT')) {
        return ResidentRequestsHandler.decideRequest(
          db,
          requestId: int.tryParse(rest[1]) ?? 0,
          decision: rest[2] == 'accept' ? 'Accepted' : 'Rejected',
          body: body,
        );
      }
    }

    // 7. /api/provider-requests/*
    if (module == 'provider-requests') {
      if (rest.length == 2 &&
          (rest[1] == 'accept' || rest[1] == 'reject') &&
          (method == 'POST' || method == 'PUT')) {
        return ResidentRequestsHandler.decideRequest(
          db,
          requestId: int.tryParse(rest[0]) ?? 0,
          decision: rest[1] == 'accept' ? 'Accepted' : 'Rejected',
          body: body,
        );
      }
    }

    // 8. /api/attendance/*
    if (module == 'attendance') {
      if ((rest.length == 1 && rest[0] == 'provider-complete' ||
              rest.length == 2 && rest[0] == 'provider' && rest[1] == 'complete') &&
          method == 'POST') {
        return AttendanceHandler.providerComplete(db, body: body, headers: headers);
      }
      if ((rest.length == 1 && rest[0] == 'resident-confirm' ||
              rest.length == 2 && rest[0] == 'resident' && rest[1] == 'confirm') &&
          method == 'POST') {
        return AttendanceHandler.residentConfirm(db, body: body, headers: headers);
      }
      if (rest.length == 1 &&
          (rest[0] == 'auto-confirm' || rest[0] == 'run-auto-confirm') &&
          method == 'POST') {
        return AttendanceHandler.runAutoConfirm(db);
      }
      if (rest.length == 2 && rest[0] == 'resident' && method == 'GET') {
        return AttendanceHandler.getResidentAttendances(
          db,
          int.tryParse(rest[1]) ?? 0,
        );
      }
      if (rest.length == 2 && rest[0] == 'provider' && method == 'GET') {
        return AttendanceHandler.getProviderAttendances(
          db,
          providerUserId: int.tryParse(rest[1]) ?? 0,
          query: query,
        );
      }
      if (rest.length == 2 && rest[0] == 'request' && method == 'GET') {
        return AttendanceHandler.getRequestAttendances(
          db,
          requestId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          query: query,
        );
      }
      if (rest.isNotEmpty && rest[0] == 'calendar' && method == 'GET') {
        final mergedQuery = rest.length >= 2
            ? <String, String>{...query, 'request_id': rest[1]}
            : query;
        return AttendanceHandler.getCalendar(
          db,
          headers: headers,
          query: mergedQuery,
        );
      }
    }

    // 9. /api/payments/*
    if (module == 'payments') {
      if (rest.length == 2 && rest[0] == 'resident' && method == 'GET') {
        return PaymentsHandler.getResidentPayments(
          db,
          userId: int.tryParse(rest[1]) ?? 0,
          query: query,
        );
      }
      if (rest.length == 2 && rest[0] == 'provider' && method == 'GET') {
        return PaymentsHandler.getProviderPayments(
          db,
          userId: int.tryParse(rest[1]) ?? 0,
          query: query,
        );
      }
      if (rest.length == 2 &&
          rest[1] == 'status' &&
          (method == 'PATCH' || method == 'PUT' || method == 'POST')) {
        return PaymentsHandler.updatePaymentStatus(
          db,
          paymentId: int.tryParse(rest[0]) ?? 0,
          body: body,
        );
      }
    }

    // 10. /api/ratings/*
    if (module == 'ratings') {
      if (rest.isEmpty || (rest.length == 1 && rest[0] == 'submit')) {
        if (method == 'POST') {
          return RatingsHandler.submitRating(db, headers: headers, body: body);
        }
      }
      if (rest.length == 1 && (method == 'PUT' || method == 'PATCH')) {
        return RatingsHandler.updateRating(
          db,
          ratingId: int.tryParse(rest[0]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 2 && rest[0] == 'attendance' && method == 'GET') {
        return RatingsHandler.getAttendanceRatings(
          db,
          attendanceId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          query: query,
        );
      }
      if (rest.length == 2 && rest[0] == 'user' && method == 'GET') {
        return RatingsHandler.getUserReputation(
          db,
          int.tryParse(rest[1]) ?? 0,
          headers: headers,
          query: query,
        );
      }
    }

    // 11. /api/notifications/*
    if (module == 'notifications') {
      if (rest.length == 2 && rest[0] == 'user' && method == 'GET') {
        return NotificationsHandler.getNotifications(
          db,
          userId: int.tryParse(rest[1]) ?? 0,
          query: query,
        );
      }
      if (rest.length == 3 &&
          rest[0] == 'user' &&
          rest[2] == 'unread-count' &&
          method == 'GET') {
        return NotificationsHandler.getUnreadCount(
          db,
          userId: int.tryParse(rest[1]) ?? 0,
          query: query,
        );
      }
      if (rest.length == 2 &&
          rest[1] == 'unread-count' &&
          method == 'GET') {
        return NotificationsHandler.getUnreadCount(
          db,
          userId: int.tryParse(rest[0]) ?? 0,
          query: query,
        );
      }
      if (rest.length == 2 &&
          rest[0] == 'unread-count' &&
          method == 'GET') {
        return NotificationsHandler.getUnreadCount(
          db,
          userId: int.tryParse(rest[1]) ?? 0,
          query: query,
        );
      }
      if (rest.length == 2 &&
          rest[1] == 'read' &&
          (method == 'PATCH' || method == 'PUT' || method == 'POST')) {
        return NotificationsHandler.markRead(
          db,
          notificationId: int.tryParse(rest[0]) ?? 0,
          body: body,
        );
      }
      if (rest.length == 1 && method == 'GET') {
        final uid = int.tryParse(rest[0]);
        if (uid != null && uid > 0) {
          return NotificationsHandler.getNotifications(
            db,
            userId: uid,
            query: query,
          );
        }
      }
    }

    // 12. /api/temporary-pause/* & /api/pause/*
    if (module == 'temporary-pause' || module == 'pause') {
      if (rest.length == 1 && rest[0] == 'resident' && method == 'POST') {
        return TemporaryPauseHandler.createResidentPause(
          db,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 3 &&
          rest[0] == 'resident' &&
          rest[2] == 'resume' &&
          method == 'POST') {
        return TemporaryPauseHandler.resumeResidentPause(
          db,
          pauseId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 2 && rest[0] == 'resident' && method == 'GET') {
        if (rest[1] == 'services') {
          return TemporaryPauseHandler.getResidentServices(
            db,
            headers: headers,
            query: query,
          );
        }
        if (rest[1] == 'pauses') {
          return TemporaryPauseHandler.getResidentPauses(
            db,
            headers: headers,
            query: query,
          );
        }
      }
      if (rest.length == 3 && rest[0] == 'resident' && method == 'GET') {
        final mergedQuery = <String, String>{...query, 'user_id': rest[1]};
        if (rest[2] == 'services') {
          return TemporaryPauseHandler.getResidentServices(
            db,
            headers: headers,
            query: mergedQuery,
          );
        }
        if (rest[2] == 'pauses') {
          return TemporaryPauseHandler.getResidentPauses(
            db,
            headers: headers,
            query: mergedQuery,
          );
        }
      }
      if (rest.length == 2 && rest[0] == 'resident' && method == 'POST') {
        if (rest[1] == 'pause') {
          return TemporaryPauseHandler.createResidentPause(
            db,
            headers: headers,
            body: body,
          );
        }
        if (rest[1] == 'resume') {
          return TemporaryPauseHandler.resumeResidentPause(
            db,
            pauseId: int.tryParse((body['pause_id'] ?? '').toString()) ?? 0,
            headers: headers,
            body: body,
          );
        }
      }
      if (rest.length == 4 &&
          rest[0] == 'resident' &&
          rest[1] == 'pause' &&
          rest[3] == 'resume' &&
          method == 'POST') {
        return TemporaryPauseHandler.resumeResidentPause(
          db,
          pauseId: int.tryParse(rest[2]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 1 && rest[0] == 'provider' && method == 'POST') {
        return TemporaryPauseHandler.createProviderPause(
          db,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 4 &&
          rest[0] == 'provider' &&
          rest[1] == 'services' &&
          rest[3] == 'customers' &&
          method == 'GET') {
        return TemporaryPauseHandler.getProviderServiceCustomers(
          db,
          subServiceId: int.tryParse(rest[2]) ?? 0,
          headers: headers,
          query: query,
        );
      }
      if (rest.length == 2 && rest[0] == 'provider' && method == 'GET') {
        if (rest[1] == 'services') {
          return TemporaryPauseHandler.getProviderServices(
            db,
            headers: headers,
            query: query,
          );
        }
        if (rest[1] == 'pauses') {
          return TemporaryPauseHandler.getProviderPauses(
            db,
            headers: headers,
            query: query,
          );
        }
      }
      if (rest.length == 3 && rest[0] == 'provider' && method == 'GET') {
        final mergedQuery = <String, String>{...query, 'user_id': rest[1]};
        if (rest[2] == 'services') {
          return TemporaryPauseHandler.getProviderServices(
            db,
            headers: headers,
            query: mergedQuery,
          );
        }
        if (rest[2] == 'pauses') {
          return TemporaryPauseHandler.getProviderPauses(
            db,
            headers: headers,
            query: mergedQuery,
          );
        }
      }
      if (rest.length == 5 &&
          rest[0] == 'provider' &&
          rest[2] == 'service' &&
          rest[4] == 'customers' &&
          method == 'GET') {
        final mergedQuery = <String, String>{...query, 'user_id': rest[1]};
        return TemporaryPauseHandler.getProviderServiceCustomers(
          db,
          subServiceId: int.tryParse(rest[3]) ?? 0,
          headers: headers,
          query: mergedQuery,
        );
      }
      if (rest.length == 2 && rest[0] == 'provider' && method == 'POST') {
        if (rest[1] == 'pause') {
          return TemporaryPauseHandler.createProviderPause(
            db,
            headers: headers,
            body: body,
          );
        }
        if (rest[1] == 'resume') {
          return TemporaryPauseHandler.resumeProviderPause(
            db,
            headers: headers,
            body: body,
          );
        }
      }
      if (rest.length == 4 &&
          rest[0] == 'provider' &&
          rest[1] == 'pause' &&
          rest[3] == 'resume' &&
          method == 'POST') {
        final mergedBody = <String, dynamic>{...body, 'pause_id': int.tryParse(rest[2]) ?? 0};
        return TemporaryPauseHandler.resumeProviderPause(
          db,
          headers: headers,
          body: mergedBody,
        );
      }
    }

    // 13. /api/subscription-termination/* & /api/subscriptions/*
    if (module == 'subscription-termination' || module == 'subscriptions') {
      if (rest.length == 2 && rest[1] == 'terminate-request' && method == 'POST') {
        return SubscriptionTerminationHandler.createTerminationRequest(
          db,
          requestId: int.tryParse(rest[0]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 3 &&
          rest[0] == 'termination-requests' &&
          rest[2] == 'respond' &&
          method == 'POST') {
        return SubscriptionTerminationHandler.respondTerminationRequest(
          db,
          terminationId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 2 && rest[1] == 'termination-status' && method == 'GET') {
        return SubscriptionTerminationHandler.getTerminationStatus(
          db,
          requestId: int.tryParse(rest[0]) ?? 0,
          headers: headers,
          query: query,
        );
      }
      if (rest.length == 2 && rest[1] == 'monthly-history' && method == 'GET') {
        return SubscriptionTerminationHandler.getMonthlyHistory(
          db,
          requestId: int.tryParse(rest[0]) ?? 0,
          headers: headers,
          query: query,
        );
      }
      if (rest.length == 1 && rest[0] == 'request' && method == 'POST') {
        return SubscriptionTerminationHandler.createTerminationRequest(
          db,
          requestId: int.tryParse((body['request_id'] ?? '').toString()) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 1 && rest[0] == 'respond' && method == 'POST') {
        return SubscriptionTerminationHandler.respondTerminationRequest(
          db,
          terminationId: int.tryParse((body['termination_id'] ?? '').toString()) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 2 && rest[1] == 'respond' && method == 'POST') {
        return SubscriptionTerminationHandler.respondTerminationRequest(
          db,
          terminationId: int.tryParse(rest[0]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 2 && rest[0] == 'status' && method == 'GET') {
        return SubscriptionTerminationHandler.getTerminationStatus(
          db,
          requestId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          query: query,
        );
      }
      if (rest.length == 2 &&
          (rest[0] == 'history' || rest[0] == 'monthly-history') &&
          method == 'GET') {
        return SubscriptionTerminationHandler.getMonthlyHistory(
          db,
          requestId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          query: query,
        );
      }
    }

    // 14. /api/friends/*
    if (module == 'friends') {
      final headerUserId = headers['x-user-id'] ?? headers['user-id'];
      final effectiveQuery = (query['user_id'] == null || query['user_id']!.isEmpty) &&
              headerUserId != null &&
              headerUserId.isNotEmpty
          ? {...query, 'user_id': headerUserId}
          : query;
      if (rest.length == 1 && rest[0] == 'nearby' && method == 'GET') {
        return FriendsHandler.getNearbyResidents(db, effectiveQuery);
      }
      if (rest.length == 1 && rest[0] == 'accepted' && method == 'GET') {
        return FriendsHandler.getAcceptedFriends(db, effectiveQuery);
      }
      if (rest.length == 1 && rest[0] == 'request' && method == 'POST') {
        return FriendsHandler.sendFriendRequest(db, {
          ...body,
          if (body['user_id'] == null &&
              body['requester_user_id'] == null &&
              headerUserId != null &&
              headerUserId.isNotEmpty)
            'user_id': int.tryParse(headerUserId) ?? headerUserId,
        });
      }
      if (rest.length == 1 && rest[0] == 'respond' && method == 'POST') {
        return FriendsHandler.respondToFriendRequest(db, {
          ...body,
          if (body['user_id'] == null &&
              headerUserId != null &&
              headerUserId.isNotEmpty)
            'user_id': int.tryParse(headerUserId) ?? headerUserId,
        });
      }
      if (rest.length == 1 && rest[0] == 'split-service' && method == 'POST') {
        return FriendsHandler.splitService(db, {
          ...body,
          if (body['owner_user_id'] == null &&
              body['requester_user_id'] == null &&
              body['user_id'] == null &&
              headerUserId != null &&
              headerUserId.trim().isNotEmpty)
            'owner_user_id': int.tryParse(headerUserId) ?? headerUserId,
        });
      }
      if (rest.length == 1 && rest[0] == 'share-service' && method == 'POST') {
        return FriendsHandler.shareService(db, {
          ...body,
          if (body['owner_user_id'] == null &&
              body['requester_user_id'] == null &&
              body['user_id'] == null &&
              headerUserId != null &&
              headerUserId.isNotEmpty)
            'user_id': int.tryParse(headerUserId) ?? headerUserId,
        });
      }
      if (rest.length == 1 && rest[0] == 'respond-service' && method == 'POST') {
        return FriendsHandler.respondToSharedService(db, {
          ...body,
          if (body['user_id'] == null &&
              headerUserId != null &&
              headerUserId.isNotEmpty)
            'user_id': int.tryParse(headerUserId) ?? headerUserId,
        });
      }
      if (rest.length == 1 && rest[0] == 'assign-alternative' && method == 'POST') {
        return ProviderVisitsHandler.proposeAlternativeProvider(
          db,
          requestId: int.tryParse((body['request_id'] ?? '').toString()) ?? 0,
          body: {
            ...body,
            if (body['provider_user_id'] == null && headerUserId != null)
              'provider_user_id': int.tryParse(headerUserId) ?? headerUserId,
          },
        );
      }
      if (rest.length == 3 &&
          rest[0] == 'arrangement' &&
          rest[2] == 'received' &&
          method == 'POST') {
        return FriendsHandler.markArrangementReceived(
          db,
          int.tryParse(rest[1]) ?? 0,
        );
      }
      if (rest.length == 2 && rest[0] == 'shared-details' && method == 'GET') {
        return FriendsHandler.getSharedArrangementDetails(
          db,
          int.tryParse(rest[1]) ?? 0,
        );
      }
      if (rest.length == 1 && rest[0] == 'user-services' && method == 'GET') {
        return FriendsHandler.getUserServicesForSharing(db, effectiveQuery);
      }
      if (rest.length == 1 && rest[0] == 'shared-services' && method == 'GET') {
        return FriendsHandler.getSharedServices(db, effectiveQuery);
      }
    }

    // 15. /api/ads/* (Provider Service Advertisements & Admin Settings)
    if (module == 'ads') {
      if (rest.length == 1 && rest[0] == 'settings' && method == 'GET') {
        return AdvertisementsHandler.getSettings(db);
      }
      if (rest.length == 1 && rest[0] == 'settings' && (method == 'PUT' || method == 'POST')) {
        return AdvertisementsHandler.updateSettings(db, headers: headers, body: body);
      }
      if (rest.length == 1 && rest[0] == 'requests' && method == 'GET') {
        return AdvertisementsHandler.listRequests(db, headers: headers, query: query);
      }
      if (rest.length == 1 && rest[0] == 'requests' && method == 'POST') {
        return AdvertisementsHandler.createAdRequest(db, headers: headers, body: body);
      }
      if (rest.length == 3 &&
          rest[0] == 'requests' &&
          rest[2] == 'review' &&
          method == 'POST') {
        return AdvertisementsHandler.adminReviewRequest(
          db,
          adRequestId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 1 && rest[0] == 'wallet' && method == 'GET') {
        return AdvertisementsHandler.getWallet(db, headers: headers, query: query);
      }
      if (rest.length == 2 &&
          rest[0] == 'wallet' &&
          rest[1] == 'add' &&
          method == 'POST') {
        return AdvertisementsHandler.addWalletBalance(
          db,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 3 &&
          rest[0] == 'requests' &&
          rest[2] == 'payment-summary' &&
          method == 'GET') {
        return AdvertisementsHandler.getPaymentSummary(
          db,
          adRequestId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          query: query,
        );
      }
      if (rest.length == 3 &&
          rest[0] == 'requests' &&
          rest[2] == 'pay' &&
          method == 'POST') {
        return AdvertisementsHandler.submitDemoPayment(
          db,
          adRequestId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 3 &&
          rest[0] == 'requests' &&
          rest[2] == 'payment-review' &&
          method == 'POST') {
        return AdvertisementsHandler.adminReviewPayment(
          db,
          adRequestId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 1 && rest[0] == 'eligible' && method == 'GET') {
        final resId = int.tryParse(
              (query['resident_id'] ?? query['user_id'] ?? headers['x-user-id'] ?? '').trim(),
            ) ??
            0;
        final subId = int.tryParse((query['subservice_id'] ?? '').trim());
        return AdvertisementsHandler.getEligibleAdsForResident(
          db,
          residentUserId: resId,
          subserviceId: subId,
        );
      }
      if (rest.length == 3 &&
          rest[0] == 'requests' &&
          rest[2] == 'view' &&
          method == 'POST') {
        return AdvertisementsHandler.recordAdView(
          db,
          adRequestId: int.tryParse(rest[1]) ?? 0,
          headers: headers,
          body: body,
        );
      }
    }

    // 10. /api/complaints/* (Resident and assigned Service Provider only)
    if (module == 'complaints') {
      if (rest.isEmpty && method == 'POST') {
        return ComplaintsHandler.createComplaint(
          db,
          headers: headers,
          body: body,
          imageFile: imageFile,
          imageBytes: imageBytes,
          imageFilename: imageFilename,
        );
      }
      if (rest.length == 1 && rest[0] == 'my' && method == 'GET') {
        return ComplaintsHandler.getMyComplaints(db, headers: headers);
      }
      if (rest.length == 1 && rest[0] == 'provider' && method == 'GET') {
        return ComplaintsHandler.getProviderComplaints(
          db,
          headers: headers,
          query: query,
        );
      }
      if (rest.length == 1 &&
          rest[0] == 'eligible-services' &&
          method == 'GET') {
        return ComplaintsHandler.getEligibleSubscribedServices(
          db,
          headers: headers,
        );
      }
      if (rest.length == 1 && rest[0] == 'deliveries' && method == 'GET') {
        return ComplaintsHandler.getResidentDeliveriesForComplaint(
          db,
          headers: headers,
          query: query,
        );
      }
      if (rest.length == 2 &&
          rest[1] == 'provider-action' &&
          (method == 'PUT' || method == 'POST')) {
        final cid = int.tryParse(rest[0]);
        if (cid != null && cid > 0) {
          return ComplaintsHandler.providerRespondToComplaint(
            db,
            complaintId: cid,
            headers: headers,
            body: body,
          );
        }
      }
      if (rest.length == 1 && method == 'GET') {
        final cid = int.tryParse(rest[0]);
        if (cid != null && cid > 0) {
          return ComplaintsHandler.getComplaintDetails(
            db,
            complaintId: cid,
            headers: headers,
          );
        }
      }
    }

    // 11. /api/emergency-contacts/* (Resident and assigned Service Provider only; no Admin)
    if (module == 'emergency-contacts') {
      if (rest.length == 1 && rest[0] == 'my') {
        if (method == 'GET') {
          return EmergencyContactsHandler.getMyEmergencyContact(
            db,
            headers: headers,
          );
        }
        if (method == 'POST' || method == 'PUT') {
          return EmergencyContactsHandler.upsertMyEmergencyContact(
            db,
            headers: headers,
            body: body,
          );
        }
        if (method == 'DELETE') {
          return EmergencyContactsHandler.deleteMyEmergencyContact(
            db,
            headers: headers,
          );
        }
      }
      if (rest.length == 2 && rest[0] == 'resident' && method == 'GET') {
        final residentId = int.tryParse(rest[1]) ?? 0;
        return EmergencyContactsHandler.getForAssignedProvider(
          db,
          residentId: residentId,
          headers: headers,
          serviceDate: query['date'],
        );
      }
    }

    // 12. /api/price-revisions/* (Service Provider and Resident only; no Admin)
    if (module == 'price-revisions') {
      if (rest.isEmpty && method == 'POST') {
        return PriceRevisionsHandler.announcePriceRevision(
          db,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 2 &&
          rest[0] == 'provider' &&
          rest[1] == 'offerings' &&
          method == 'GET') {
        return PriceRevisionsHandler.getProviderOfferings(
          db,
          headers: headers,
        );
      }
      if (rest.length == 1 && rest[0] == 'provider' && method == 'GET') {
        return PriceRevisionsHandler.getProviderRevisions(
          db,
          headers: headers,
        );
      }
      if (rest.length == 1 && rest[0] == 'resident' && method == 'GET') {
        return PriceRevisionsHandler.getResidentRevisions(
          db,
          headers: headers,
        );
      }
    }

    // 13. /api/alternative-products/* (Service Provider and Resident only; no Admin)
    if (module == 'alternative-products') {
      if (rest.length == 1 && rest[0] == 'options' && method == 'GET') {
        return AlternativeProductsHandler.getOptions(
          db,
          headers: headers,
          query: query,
        );
      }
      if (rest.isEmpty && method == 'POST') {
        return AlternativeProductsHandler.createSuggestion(
          db,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 2 && rest[1] == 'respond' && method == 'POST') {
        return AlternativeProductsHandler.respondToSuggestion(
          db,
          suggestionId: int.tryParse(rest[0]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 1 && rest[0] == 'for-delivery' && method == 'GET') {
        return AlternativeProductsHandler.getForDelivery(
          db,
          headers: headers,
          query: query,
        );
      }
    }

    // 14. /api/announcements/* (gated by existing isAdsFeatureEnabled flag)
    if (module == 'announcements') {
      if (rest.length == 2 &&
          rest[0] == 'admin' &&
          rest[1] == 'targets' &&
          method == 'GET') {
        return AnnouncementsHandler.getTargets(db, headers: headers);
      }
      if (rest.length == 1 && rest[0] == 'composer-options' && method == 'GET') {
        return AnnouncementsHandler.getComposerOptions(db, headers: headers);
      }
      if (rest.length == 1 && rest[0] == 'admin' && method == 'GET') {
        return AnnouncementsHandler.getAdminAnnouncements(db, headers: headers);
      }
      if (rest.isEmpty && method == 'POST') {
        return AnnouncementsHandler.createAnnouncement(
          db,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 1 && (method == 'PUT' || method == 'PATCH')) {
        return AnnouncementsHandler.updateAnnouncement(
          db,
          announcementId: int.tryParse(rest[0]) ?? 0,
          headers: headers,
          body: body,
        );
      }
      if (rest.length == 1 && method == 'DELETE') {
        return AnnouncementsHandler.deleteAnnouncement(
          db,
          announcementId: int.tryParse(rest[0]) ?? 0,
          headers: headers,
        );
      }
      if (rest.length == 1 && rest[0] == 'feed' && method == 'GET') {
        return AnnouncementsHandler.getUserFeed(db, headers: headers);
      }
    }

    return LocalResponse(404, {
      'success': false,
      'message': 'Unknown local API route: $method $path',
    });
  }

  LocalResponse _routeVisits({
    required Database db,
    required String method,
    required List<String> rest,
    required Map<String, String> query,
    required Map<String, dynamic> body,
  }) {
    if (rest.isNotEmpty && rest[0] == 'today' && method == 'GET') {
      final uid = rest.length >= 2 ? int.tryParse(rest[1]) : null;
      return ProviderVisitsHandler.getTodayVisits(db, pathUserId: uid, query: query);
    }
    if (rest.isNotEmpty && rest[0] == 'weekly' && method == 'GET') {
      final uid = rest.length >= 2 ? int.tryParse(rest[1]) : null;
      return ProviderVisitsHandler.getWeeklyVisits(db, pathUserId: uid, query: query);
    }
    if (rest.length == 2 && rest[0] == 'provider' && method == 'GET') {
      final pid = int.tryParse(rest[1]);
      if ((query['view'] ?? '').toLowerCase() == 'weekly') {
        return ProviderVisitsHandler.getWeeklyVisits(
          db,
          pathUserId: pid,
          query: query,
        );
      }
      return ProviderVisitsHandler.getTodayVisits(
        db,
        pathUserId: pid,
        query: query,
      );
    }
    if (rest.length == 3 &&
        rest[0] == 'provider' &&
        rest[2] == 'alternative-requests' &&
        method == 'GET') {
      return ProviderVisitsHandler.getAlternativeRequestsForProvider(
        db,
        int.tryParse(rest[1]) ?? 0,
      );
    }
    if (rest.length == 4 &&
        rest[0] == 'requests' &&
        rest[2] == 'alternatives' &&
        rest[3] == 'providers' &&
        method == 'GET') {
      return ProviderVisitsHandler.getEligibleAlternativeProviders(
        db,
        requestId: int.tryParse(rest[1]) ?? 0,
        query: query,
      );
    }
    if (rest.length == 3 &&
        rest[0] == 'requests' &&
        rest[2] == 'alternatives' &&
        method == 'POST') {
      return ProviderVisitsHandler.proposeAlternativeProvider(
        db,
        requestId: int.tryParse(rest[1]) ?? 0,
        body: body,
      );
    }
    if (rest.length == 5 && rest[0] == 'requests' && rest[2] == 'dates') {
      final reqId = int.tryParse(rest[1]) ?? 0;
      final dateStr = rest[3];
      if (rest[4] == 'status' && (method == 'POST' || method == 'PUT')) {
        return ProviderVisitsHandler.updateVisitStatus(
          db,
          requestId: reqId,
          dateStr: dateStr,
          body: body,
        );
      }
      if (rest[4] == 'arrive' && method == 'POST') {
        return ProviderVisitsHandler.markVisitArrived(
          db,
          requestId: reqId,
          dateStr: dateStr,
          body: body,
        );
      }
      if (rest[4] == 'messages') {
        if (method == 'GET') {
          return ProviderVisitsHandler.getVisitMessages(
            db,
            requestId: reqId,
            dateStr: dateStr,
          );
        }
        if (method == 'POST') {
          return ProviderVisitsHandler.sendVisitMessage(
            db,
            requestId: reqId,
            dateStr: dateStr,
            body: body,
          );
        }
      }
    }
    if (rest.length == 6 &&
        rest[0] == 'requests' &&
        rest[2] == 'dates' &&
        rest[4] == 'alternative' &&
        method == 'POST') {
      final reqId = int.tryParse(rest[1]) ?? 0;
      final dateStr = rest[3];
      if (rest[5] == 'respond') {
        return ProviderVisitsHandler.respondToAlternative(
          db,
          requestId: reqId,
          dateStr: dateStr,
          body: body,
        );
      }
      if (rest[5] == 'cancel') {
        return ProviderVisitsHandler.cancelAlternative(
          db,
          requestId: reqId,
          dateStr: dateStr,
        );
      }
    }

    return LocalResponse(404, {
      'success': false,
      'message': 'Unknown local visits route: $method /${rest.join('/')}',
    });
  }
}
