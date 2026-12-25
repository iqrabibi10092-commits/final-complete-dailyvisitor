import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../helpers/app_helpers.dart';
import '../helpers/schedule_helpers.dart';
import 'price_revisions_feature.dart';

class ResidentCatalogAndSearchHandler {
  static const Map<String, String> _canonicalWeekdays = {
    'monday': 'Monday',
    'mon': 'Monday',
    'tuesday': 'Tuesday',
    'tue': 'Tuesday',
    'tues': 'Tuesday',
    'wednesday': 'Wednesday',
    'wed': 'Wednesday',
    'thursday': 'Thursday',
    'thu': 'Thursday',
    'thur': 'Thursday',
    'thurs': 'Thursday',
    'friday': 'Friday',
    'fri': 'Friday',
    'saturday': 'Saturday',
    'sat': 'Saturday',
    'sunday': 'Sunday',
    'sun': 'Sunday',
  };

  static String _normalizeDayTitle(dynamic raw) {
    if (raw == null) return '';
    final key = raw.toString().trim().toLowerCase();
    if (key.isEmpty) return '';
    if (_canonicalWeekdays.containsKey(key)) return _canonicalWeekdays[key]!;
    final cleaned = raw.toString().trim();
    return cleaned[0].toUpperCase() + cleaned.substring(1);
  }

  static LocalResponse getCatalog(Database db) {
    PriceRevisionsHandler.applyDuePriceRevisions(db);

    final rows = db.select(
      '''
      SELECT Id AS id, name, service_name, unit
      FROM SubService
      ORDER BY
        service_name,
        CASE WHEN LOWER(name) = 'milk' THEN 0 ELSE 1 END,
        name;
      ''',
    );
    return LocalResponse(200, {
      'success': true,
      'message': 'Service catalog retrieved successfully',
      'services': rows.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }

  static LocalResponse searchProviders(
    Database db, {
    required Map<String, dynamic> body,
  }) {
    final residentId = body['resident_id'];
    final subserviceIdRaw = body['subservice_id'] ?? body['sub_service_id'];
    final serviceName = body['service_name'];
    final schedule = body['schedule'];
    final rawAvailStart =
        body['availability_start_time'] ?? body['start_time'] ?? body['from_time'];

    OneHourWindow? requestedWindow;
    if (rawAvailStart != null && rawAvailStart.toString().trim().isNotEmpty) {
      requestedWindow = ShiftValidationHelper.computeOneHourWindow(rawAvailStart);
      if (requestedWindow == null) {
        return const LocalResponse(400, {
          'success': false,
          'message': 'Invalid availability_start_time format. Use HH:mm or h:mm AM/PM.',
        });
      }
    }

    final subserviceIdNum = int.tryParse((subserviceIdRaw ?? '').toString());
    if (subserviceIdNum == null || subserviceIdNum <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'A valid subservice_id is required for provider search.',
      });
    }

    final subCheck = db.select(
      'SELECT Id AS id, name, service_name, unit FROM SubService WHERE Id = ?;',
      [subserviceIdNum],
    );
    if (subCheck.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Subservice does not exist.',
      });
    }
    final subserviceRecord = subCheck.first;

    if (serviceName is String && serviceName.trim().isNotEmpty) {
      if ((subserviceRecord['service_name'] ?? '').toString().trim().toLowerCase() !=
          serviceName.trim().toLowerCase()) {
        return LocalResponse(400, {
          'success': false,
          'message':
              "Invalid combination: '${subserviceRecord['name']}' belongs to '${subserviceRecord['service_name']}', not '$serviceName'.",
        });
      }
    }

    double? residentLat;
    double? residentLon;
    final resIdNum = int.tryParse((residentId ?? '').toString());
    if (resIdNum != null && resIdNum > 0) {
      final resAddr = db.select(
        'SELECT latitude, longitude FROM Addresses WHERE user_id = ? ORDER BY address_id DESC LIMIT 1;',
        [resIdNum],
      );
      if (resAddr.isNotEmpty) {
        residentLat = (resAddr.first['latitude'] as num?)?.toDouble();
        residentLon = (resAddr.first['longitude'] as num?)?.toDouble();
      }
    }

    PriceRevisionsHandler.applyDuePriceRevisions(db);

    final rows = db.select(
      '''
      SELECT
        sp.provider_id, sp.user_id, sp.subservice_id, sp.service_radius_km, sp.unit_price,
        s.name AS subservice_name, s.service_name, s.unit,
        u.user_name AS provider_name, u.contact_no AS provider_contact,
        u.user_image AS provider_image, u.user_image AS user_image,
        a_prov.latitude AS provider_lat, a_prov.longitude AS provider_lon,
        spd.detail_id, spd.day_title, spd.shift_id,
        ps.title AS shift_title,
        substr(ps.from_time, 1, 5) AS from_time,
        substr(ps.to_time, 1, 5) AS to_time
      FROM ServiceProviders sp
      INNER JOIN SubService s ON sp.subservice_id = s.Id
      INNER JOIN Users u ON sp.user_id = u.user_id
      LEFT JOIN Addresses a_prov ON a_prov.address_id = (
        SELECT a2.address_id FROM Addresses a2 WHERE a2.user_id = sp.user_id ORDER BY a2.address_id DESC LIMIT 1
      )
      LEFT JOIN ServiceProviderDetail spd ON sp.provider_id = spd.provider_id
      LEFT JOIN ProviderShift ps ON spd.shift_id = ps.shift_id AND ps.provider_id = sp.user_id
      WHERE sp.subservice_id = ?
        AND UPPER(TRIM(u.role)) = 'PROVIDER'
        AND sp.is_active = 1
        AND sp.unit_price IS NOT NULL AND sp.unit_price > 0
        AND sp.service_radius_km IS NOT NULL AND sp.service_radius_km > 0
      ORDER BY sp.provider_id, spd.day_title, spd.shift_id;
      ''',
      [subserviceIdNum],
    );

    if (rows.isEmpty) {
      return const LocalResponse(200, {
        'success': true,
        'message': 'No providers found for this service.',
        'providers': [],
      });
    }

    final hasResidentCoords = residentLat != null && residentLon != null;
    final providerMap = <int, Map<String, dynamic>>{};

    for (final raw in rows) {
      final row = Map<String, dynamic>.from(raw);
      final providerId = row['provider_id'] as int;

      if (!providerMap.containsKey(providerId)) {
        final pLat = (row['provider_lat'] as num?)?.toDouble();
        final pLon = (row['provider_lon'] as num?)?.toDouble();
        final hasProviderCoords = pLat != null && pLon != null;
        final distanceKm = (hasResidentCoords && hasProviderCoords)
            ? (GeoHelper.calculateDistanceKm(residentLat, residentLon, pLat, pLon) ?? 0.0)
            : 0.0;
        final radiusKm = (row['service_radius_km'] as num).toDouble();

        providerMap[providerId] = {
          'provider_id': providerId,
          'user_id': row['user_id'],
          'provider_name': row['provider_name'] ?? 'Provider',
          'provider_contact': row['provider_contact'] ?? '',
          'provider_image': row['provider_image'],
          'user_image': row['provider_image'],
          'service_name': row['service_name'] ?? subserviceRecord['service_name'],
          'subservice_name': row['subservice_name'] ?? subserviceRecord['name'],
          'unit_price': row['unit_price'],
          'service_radius_km': row['service_radius_km'],
          'unit': row['unit'] ?? subserviceRecord['unit'] ?? 'unit',
          'distance_km': distanceKm,
          'has_configured_schedule': false,
          'availability_type': 'open',
          '_within_radius': (!hasResidentCoords || !hasProviderCoords)
              ? true
              : distanceKm <= radiusKm,
          'schedule': <Map<String, dynamic>>[],
        };
      }

      final currentProvider = providerMap[providerId]!;
      if (row['detail_id'] != null) {
        currentProvider['has_configured_schedule'] = true;
        currentProvider['availability_type'] = 'fixed';
      }

      final normDay = _normalizeDayTitle(row['day_title']);
      if (normDay.isNotEmpty && row['shift_title'] != null) {
        final cleanShiftTitle =
            ShiftValidationHelper.canonicalShiftTitle(row['shift_title']);
        final defaults = ShiftValidationHelper.defaultTimesForShift(cleanShiftTitle);
        final fromTime = (row['from_time'] as String?) ?? defaults['from_time']!;
        final toTime = (row['to_time'] as String?) ?? defaults['to_time']!;
        final schedList = currentProvider['schedule'] as List<Map<String, dynamic>>;

        final alreadyExists = schedList.any((s) =>
            (s['day_title'] as String).toLowerCase() == normDay.toLowerCase() &&
            ShiftValidationHelper.normalizeShiftKey(s['shift_title']) ==
                ShiftValidationHelper.normalizeShiftKey(cleanShiftTitle) &&
            s['from_time'] == fromTime &&
            s['to_time'] == toTime);

        if (!alreadyExists) {
          schedList.add({
            'day_title': normDay,
            'shift_title': cleanShiftTitle,
            'from_time': fromTime,
            'to_time': toTime,
          });
        }
      }
    }

    var providerList =
        providerMap.values.where((p) => p['_within_radius'] == true).toList();

    final providerShiftsByUserId = <int, List<Map<String, String>>>{};
    if (requestedWindow != null && providerList.isNotEmpty) {
      final pUids = providerList
          .map((p) => p['user_id'] as int)
          .toSet()
          .toList();
      if (pUids.isNotEmpty) {
        final ph = List.filled(pUids.length, '?').join(',');
        final psRes = db.select(
          '''
          SELECT provider_id, title, substr(from_time, 1, 5) AS from_time, substr(to_time, 1, 5) AS to_time
          FROM ProviderShift
          WHERE provider_id IN ($ph);
          ''',
          pUids,
        );
        for (final row in psRes) {
          final uid = row['provider_id'] as int;
          providerShiftsByUserId.putIfAbsent(uid, () => []).add({
            'shift_key': ShiftValidationHelper.normalizeShiftKey(row['title']),
            'from_time': (row['from_time'] ?? '06:00').toString(),
            'to_time': (row['to_time'] ?? '10:00').toString(),
          });
        }
      }
    }

    if (schedule is List && schedule.isNotEmpty) {
      final requestedSchedule = schedule
          .where((item) =>
              item is Map &&
              item['day_title'] != null &&
              item['day_title'].toString().trim().isNotEmpty)
          .map((item) {
        final m = item as Map;
        final dayLower = _normalizeDayTitle(m['day_title']).toLowerCase();
        final rawShifts = m['shifts'] is List ? m['shifts'] as List : const [];
        final shiftKeys = rawShifts
            .map((sh) => ShiftValidationHelper.normalizeShiftKey(
                sh is Map ? sh['title'] : sh))
            .where((k) => k.isNotEmpty)
            .toList();
        return {'dayLower': dayLower, 'shiftKeys': shiftKeys};
      }).toList();

      if (requestedSchedule.isNotEmpty) {
        providerList = providerList.where((provider) {
          final schedList = provider['schedule'] as List<Map<String, dynamic>>;
          if (provider['has_configured_schedule'] != true && schedList.isEmpty) {
            if (requestedWindow == null) return true;
            final userShifts =
                providerShiftsByUserId[provider['user_id'] as int] ?? const [];
            return requestedSchedule.every((reqDay) {
              final keys = reqDay['shiftKeys'] as List<String>;
              final keysToCheck = keys.isNotEmpty ? keys : const ['morning'];
              return keysToCheck.any((reqKey) {
                final matching =
                    userShifts.where((us) => us['shift_key'] == reqKey).toList();
                if (matching.isNotEmpty) {
                  return matching.any((m) =>
                      ShiftValidationHelper.isWindowContainedInShift(
                        requestedWindow!.startMinutes,
                        requestedWindow.endMinutes,
                        m['from_time'],
                        m['to_time'],
                      ));
                }
                final def = ShiftValidationHelper.defaultTimesForShift(reqKey);
                return ShiftValidationHelper.isWindowContainedInShift(
                  requestedWindow!.startMinutes,
                  requestedWindow.endMinutes,
                  def['from_time'],
                  def['to_time'],
                );
              });
            });
          }

          if (schedList.isEmpty) return false;

          return requestedSchedule.every((reqDay) {
            final dayLower = reqDay['dayLower'] as String;
            final keys = reqDay['shiftKeys'] as List<String>;
            final offeredForDay = schedList
                .where((s) =>
                    (s['day_title'] as String).trim().toLowerCase() == dayLower)
                .toList();
            if (offeredForDay.isEmpty) return false;
            if (keys.isEmpty) {
              if (requestedWindow == null) return true;
              return offeredForDay.any((s) =>
                  ShiftValidationHelper.isWindowContainedInShift(
                    requestedWindow!.startMinutes,
                    requestedWindow.endMinutes,
                    s['from_time'],
                    s['to_time'],
                  ));
            }
            return keys.any((reqKey) {
              final matchingShifts = offeredForDay
                  .where((s) =>
                      ShiftValidationHelper.normalizeShiftKey(s['shift_title']) ==
                      reqKey)
                  .toList();
              if (matchingShifts.isEmpty) return false;
              if (requestedWindow == null) return true;
              return matchingShifts.any((s) =>
                  ShiftValidationHelper.isWindowContainedInShift(
                    requestedWindow!.startMinutes,
                    requestedWindow.endMinutes,
                    s['from_time'],
                    s['to_time'],
                  ));
            });
          });
        }).toList();
      }
    } else if (requestedWindow != null) {
      providerList = providerList.where((provider) {
        final schedList = provider['schedule'] as List<Map<String, dynamic>>;
        if (schedList.isNotEmpty) {
          return schedList.any((s) =>
              ShiftValidationHelper.isWindowContainedInShift(
                requestedWindow!.startMinutes,
                requestedWindow.endMinutes,
                s['from_time'],
                s['to_time'],
              ));
        }
        final userShifts =
            providerShiftsByUserId[provider['user_id'] as int] ?? const [];
        if (userShifts.isNotEmpty) {
          return userShifts.any((us) =>
              ShiftValidationHelper.isWindowContainedInShift(
                requestedWindow!.startMinutes,
                requestedWindow.endMinutes,
                us['from_time'],
                us['to_time'],
              ));
        }
        return false;
      }).toList();
    }

    providerList = providerList.map((p) {
      final clean = Map<String, dynamic>.from(p);
      clean.remove('_within_radius');
      return clean;
    }).toList();

    if (providerList.isNotEmpty) {
      final userIds = providerList.map((p) => p['user_id'] as int).toSet().toList();
      final ph = List.filled(userIds.length, '?').join(',');
      final ratingsRes = db.select(
        '''
        SELECT
          ratee_user_id,
          COUNT(*) AS total_ratings,
          ROUND(AVG(CAST(stars AS REAL)), 1) AS average_rating,
          (
            SELECT dr2.comment
            FROM DeliveryRatings dr2
            WHERE dr2.ratee_user_id = dr.ratee_user_id
              AND dr2.is_public = 1
              AND dr2.comment IS NOT NULL
              AND LENGTH(TRIM(dr2.comment)) > 0
            ORDER BY dr2.rating_id DESC
            LIMIT 1
          ) AS sample_comment
        FROM DeliveryRatings dr
        WHERE dr.ratee_user_id IN ($ph)
        GROUP BY dr.ratee_user_id;
        ''',
        userIds,
      );
      final ratingMap = <int, Map<String, dynamic>>{};
      for (final r in ratingsRes) {
        ratingMap[r['ratee_user_id'] as int] = {
          'average_rating':
              r['average_rating'] != null ? (r['average_rating'] as num).toDouble() : 0.0,
          'total_ratings': ((r['total_ratings'] as num?) ?? 0).toInt(),
          'latest_review_comment': r['sample_comment'] ?? '',
        };
      }
      for (final p in providerList) {
        final stats = ratingMap[p['user_id'] as int] ??
            const {
              'average_rating': 0.0,
              'total_ratings': 0,
              'latest_review_comment': '',
            };
        p['average_rating'] = stats['average_rating'];
        p['total_ratings'] = stats['total_ratings'];
        p['latest_review_comment'] = stats['latest_review_comment'];
      }
    }

    providerList.sort((a, b) =>
        ((a['distance_km'] as num).toDouble())
            .compareTo((b['distance_km'] as num).toDouble()));

    return LocalResponse(200, {
      'success': true,
      'message': 'Matching providers retrieved successfully',
      'providers': providerList,
    });
  }

  static LocalResponse getLocation(Database db, int userId) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid user_id is required.',
      });
    }
    final res = db.select(
      '''
      SELECT address_id, user_id, latitude, longitude, country, province, city, area, location_type, title, created_at
      FROM Addresses
      WHERE user_id = ?
      ORDER BY address_id DESC
      LIMIT 1;
      ''',
      [userId],
    );
    if (res.isEmpty) {
      return const LocalResponse(200, {'success': true, 'location': null});
    }
    final row = res.first;
    return LocalResponse(200, {
      'success': true,
      'location': {
        'address_id': row['address_id'],
        'user_id': row['user_id'],
        'latitude': (row['latitude'] as num).toDouble(),
        'longitude': (row['longitude'] as num).toDouble(),
        'country': row['country'] ?? 'Pakistan',
        'province': row['province'] ?? 'Punjab',
        'city': row['city'] ?? 'Rawalpindi',
        'area': row['area'] ?? 'Area',
        'location_type': row['location_type'] ?? 'Home',
        'title': row['title'] ?? row['area'] ?? 'My Location',
      },
    });
  }

  static LocalResponse saveLocation(
    Database db, {
    required int userId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid user_id is required.',
      });
    }
    final authUserId = int.tryParse((headers['x-user-id'] ?? '').toString());
    if (authUserId != null && authUserId > 0 && authUserId != userId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Forbidden: Cannot update location for another user.',
      });
    }

    final lat = double.tryParse((body['latitude'] ?? '').toString());
    final lon = double.tryParse((body['longitude'] ?? '').toString());
    if (lat == null ||
        lon == null ||
        lat < -90 ||
        lat > 90 ||
        lon < -180 ||
        lon > 180) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid latitude and longitude are required.',
      });
    }

    final userCheck = db.select('SELECT user_id FROM Users WHERE user_id = ?;', [userId]);
    if (userCheck.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Resident user not found.',
      });
    }

    final country = (body['country'] ?? 'Pakistan').toString();
    final province = (body['province'] ?? 'Punjab').toString();
    final city = (body['city'] ?? 'Rawalpindi').toString();
    final area = (body['area'] ?? 'Area').toString();
    final locType = (body['location_type'] ?? 'Home').toString();
    final title = (body['title'] ?? area).toString();

    final existing = db.select(
      'SELECT address_id FROM Addresses WHERE user_id = ? ORDER BY address_id DESC LIMIT 1;',
      [userId],
    );
    late int addressId;
    if (existing.isNotEmpty) {
      addressId = existing.first['address_id'] as int;
      db.execute(
        '''
        UPDATE Addresses
        SET latitude = ?, longitude = ?, country = ?, province = ?, city = ?, area = ?, location_type = ?, title = ?
        WHERE address_id = ?;
        ''',
        [lat, lon, country, province, city, area, locType, title, addressId],
      );
    } else {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      final ins = db.select(
        '''
        INSERT INTO Addresses (user_id, latitude, longitude, country, province, city, area, location_type, created_at, title)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        RETURNING address_id;
        ''',
        [userId, lat, lon, country, province, city, area, locType, nowIso, title],
      );
      addressId = ins.first['address_id'] as int;
    }

    return LocalResponse(200, {
      'success': true,
      'message': 'Location saved.',
      'location': {
        'address_id': addressId,
        'user_id': userId,
        'latitude': lat,
        'longitude': lon,
        'country': country,
        'province': province,
        'city': city,
        'area': area,
        'location_type': locType,
        'title': title,
      },
    });
  }

  static LocalResponse getProvidersMap(
    Database db, {
    required Map<String, String> query,
  }) {
    final category = query['service_category']?.trim();
    final hasFilter = category != null &&
        category.isNotEmpty &&
        category.toLowerCase() != 'all';

    PriceRevisionsHandler.applyDuePriceRevisions(db);

    final rows = db.select(
      '''
      SELECT
        sp.provider_id, sp.user_id,
        u.user_name AS provider_name, u.contact_no AS provider_contact,
        u.user_email AS provider_email, u.user_image AS provider_image, u.user_image AS user_image,
        s.service_name, s.name AS subservice_name, s.unit,
        sp.unit_price, sp.service_radius_km,
        a.address_id, a.area, a.city, a.province, a.title AS address_title, a.latitude, a.longitude
      FROM ServiceProviders sp
      INNER JOIN Users u ON sp.user_id = u.user_id
      INNER JOIN SubService s ON sp.subservice_id = s.Id
      LEFT JOIN Addresses a ON a.address_id = (
        SELECT a2.address_id FROM Addresses a2 WHERE a2.user_id = u.user_id ORDER BY a2.address_id DESC LIMIT 1
      )
      WHERE u.role = 'PROVIDER'
        AND sp.is_active = 1
        AND a.latitude IS NOT NULL AND a.longitude IS NOT NULL
        ${hasFilter ? 'AND LOWER(s.service_name) LIKE LOWER(?)' : ''}
      ORDER BY s.service_name ASC, u.user_name ASC;
      ''',
      hasFilter ? ['%$category%'] : const [],
    );

    final providers = rows.map((r) => Map<String, dynamic>.from(r)).toList();
    return LocalResponse(200, {
      'success': true,
      'total': providers.length,
      'providers': providers,
    });
  }
}
