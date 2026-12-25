import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../db_manager.dart';
import '../features/price_revisions_feature.dart';
import '../features/provider_proximity_feature.dart';
import '../helpers/app_helpers.dart';
import '../helpers/schedule_helpers.dart';

class ProviderHandler {
  static String _formatTimeHhMm(dynamic raw, {String fallback = '06:00'}) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty) return fallback;
    final match = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(s);
    if (match == null) return fallback;
    final h = int.tryParse(match.group(1)!) ?? 6;
    final m = int.tryParse(match.group(2)!) ?? 0;
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
  }

  static int? _toMinutes(String hhmm) {
    final parts = hhmm.split(':');
    if (parts.length < 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return null;
    }
    return h * 60 + m;
  }

  static int _resolveProviderUserId(Database db, int idOrProviderId) {
    final userRes = db.select(
      "SELECT user_id FROM Users WHERE user_id = ? AND UPPER(role) = 'PROVIDER' LIMIT 1;",
      [idOrProviderId],
    );
    if (userRes.isNotEmpty) return idOrProviderId;
    final spRes = db.select(
      'SELECT user_id FROM ServiceProviders WHERE provider_id = ? LIMIT 1;',
      [idOrProviderId],
    );
    if (spRes.isNotEmpty) {
      return spRes.first['user_id'] as int;
    }
    return idOrProviderId;
  }

  static String _canonicalCategory(dynamic raw) {
    final lower = (raw ?? '').toString().trim().toLowerCase();
    if (lower.contains('milk')) return 'Milkman';
    if (lower.contains('garbage') || lower.contains('waste')) return 'Garbage Collector';
    if (lower.contains('news') || lower.contains('paper')) return 'Newspaper';
    return (raw ?? '').toString().trim();
  }

  /// Catalog endpoint for Add New Service (`GET /api/provider/services/:user_id`).
  static LocalResponse getProviderCatalogForUser(
    Database db,
    int userId, {
    String? serviceNameQuery,
  }) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid user_id is required',
      });
    }

    final userRows = db.select(
      'SELECT user_id, role, service_name FROM Users WHERE user_id = ? LIMIT 1;',
      [userId],
    );
    if (userRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Provider not found',
      });
    }

    final categoriesRows = db.select(
      'SELECT service_name FROM Services ORDER BY service_id ASC;',
    );
    final categories = categoriesRows
        .map((r) => (r['service_name'] ?? '').toString().trim())
        .where((s) => s.isNotEmpty)
        .toList();

    var effectiveCategory = _canonicalCategory(
      (serviceNameQuery != null && serviceNameQuery.trim().isNotEmpty)
          ? serviceNameQuery
          : userRows.first['service_name'],
    );
    if (effectiveCategory.isEmpty && categories.isNotEmpty) {
      effectiveCategory = categories.first;
    }

    final subRows = effectiveCategory.isNotEmpty
        ? db.select(
            '''
            SELECT Id AS id, name, service_name, unit
            FROM SubService
            WHERE LOWER(service_name) = LOWER(?)
            ORDER BY CASE WHEN LOWER(name) = 'milk' THEN 0 ELSE 1 END, name ASC;
            ''',
            [effectiveCategory],
          )
        : db.select(
            '''
            SELECT Id AS id, name, service_name, unit
            FROM SubService
            ORDER BY service_name ASC, CASE WHEN LOWER(name) = 'milk' THEN 0 ELSE 1 END, name ASC;
            ''',
          );

    return LocalResponse(200, {
      'success': true,
      'service_name': effectiveCategory,
      'categories': categories,
      'services': subRows.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }

  /// Provider's own offerings (`GET /api/provider/:user_id`).
  static LocalResponse getMyServices(
    Database db,
    int userId, {
    String? statusFilter,
  }) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid user_id is required',
      });
    }

    PriceRevisionsHandler.applyDuePriceRevisions(db);

    final rows = db.select(
      '''
      SELECT
        sp.provider_id,
        sp.user_id,
        sp.subservice_id AS sub_service_id,
        sp.service_radius_km,
        sp.unit_price,
        sp.is_active,
        s.name AS sub_service_name,
        s.service_name,
        s.unit
      FROM ServiceProviders sp
      INNER JOIN SubService s ON sp.subservice_id = s.Id
      WHERE sp.user_id = ?
      ORDER BY sp.provider_id DESC;
      ''',
      [userId],
    );

    final providerIds = rows.map((r) => r['provider_id'] as int).toList();
    final detailsByProvider = <int, List<Map<String, dynamic>>>{};
    final commitmentCounts = <int, int>{};

    if (providerIds.isNotEmpty) {
      final placeholders = List.filled(providerIds.length, '?').join(',');
      final detailRows = db.select(
        '''
        SELECT
          spd.provider_id,
          spd.day_title,
          ps.shift_id,
          ps.title AS shift_title,
          substr(ps.from_time, 1, 5) AS from_time,
          substr(ps.to_time, 1, 5) AS to_time
        FROM ServiceProviderDetail spd
        INNER JOIN ProviderShift ps ON spd.shift_id = ps.shift_id
        WHERE spd.provider_id IN ($placeholders)
        ORDER BY
          CASE LOWER(spd.day_title)
            WHEN 'monday' THEN 1
            WHEN 'tuesday' THEN 2
            WHEN 'wednesday' THEN 3
            WHEN 'thursday' THEN 4
            WHEN 'friday' THEN 5
            WHEN 'saturday' THEN 6
            WHEN 'sunday' THEN 7
            ELSE 8
          END,
          ps.from_time ASC;
        ''',
        providerIds,
      );

      for (final d in detailRows) {
        final pid = d['provider_id'] as int;
        detailsByProvider.putIfAbsent(pid, () => <Map<String, dynamic>>[]).add(
              Map<String, dynamic>.from(d),
            );
      }

      final commitRows = db.select(
        '''
        SELECT provider_id, COUNT(*) AS cnt
        FROM ServiceRequests
        WHERE provider_id IN ($placeholders)
          AND UPPER(status) IN ('ACCEPTED', 'ACTIVE', 'PENDING')
        GROUP BY provider_id;
        ''',
        providerIds,
      );
      for (final c in commitRows) {
        commitmentCounts[c['provider_id'] as int] = (c['cnt'] as num).toInt();
      }
    }

    final services = rows.map((r) {
      final pid = r['provider_id'] as int;
      final details = detailsByProvider[pid] ?? const <Map<String, dynamic>>[];

      final daysSet = <String>{};
      final shiftMap = <int, Map<String, dynamic>>{};
      final scheduleByDay = <String, List<Map<String, dynamic>>>{};
      final dayShiftsMap = <String, List<int>>{};
      final shiftLabelsMap = <String, String>{};

      for (final d in details) {
        final dayTitle = (d['day_title'] ?? '').toString().trim();
        final shiftId = d['shift_id'] as int;
        final shiftTitle = (d['shift_title'] ?? '').toString();
        final shiftObj = {
          'shift_id': shiftId,
          'title': shiftTitle,
          'shift_title': shiftTitle,
          'from_time': _formatTimeHhMm(d['from_time']),
          'to_time': _formatTimeHhMm(d['to_time']),
        };
        if (dayTitle.isNotEmpty) {
          daysSet.add(dayTitle);
          scheduleByDay
              .putIfAbsent(dayTitle, () => <Map<String, dynamic>>[])
              .add(shiftObj);
          final ids = dayShiftsMap.putIfAbsent(dayTitle, () => <int>[]);
          if (!ids.contains(shiftId)) {
            ids.add(shiftId);
          }
        }
        shiftMap[shiftId] = shiftObj;
        if (shiftTitle.isNotEmpty) {
          shiftLabelsMap[shiftId.toString()] = shiftTitle;
        }
      }

      final scheduleList = scheduleByDay.entries
          .map((e) => {
                'day_title': e.key,
                'shifts': e.value,
              })
          .toList();

      final isActive = r['is_active'] == 1 || r['is_active'] == true;
      final upcomingRev =
          PriceRevisionsHandler.getUpcomingRevisionForOffering(db, pid);
      final latestAppliedRev =
          PriceRevisionsHandler.getLatestAppliedRevisionForOffering(db, pid);

      return {
        'provider_id': pid,
        'user_id': r['user_id'],
        'subservice_id': r['sub_service_id'],
        'sub_service_id': r['sub_service_id'],
        'subservice_name': r['sub_service_name'],
        'sub_service_name': r['sub_service_name'],
        'name': r['sub_service_name'],
        'service_name': r['service_name'],
        'unit': r['unit'],
        'unit_price': r['unit_price'],
        'service_price': r['unit_price'],
        'upcoming_price_revision': upcomingRev,
        'latest_applied_revision': latestAppliedRev,
        'service_radius_km': r['service_radius_km'] ?? 5,
        'is_active': isActive,
        'active_commitments': commitmentCounts[pid] ?? 0,
        'available_days': daysSet.toList(),
        'shifts': shiftMap.values.toList(),
        'shift_labels': shiftLabelsMap,
        'day_shifts': dayShiftsMap,
        'schedule': scheduleList,
      };
    }).toList();

    final activeServices = services.where((s) => s['is_active'] == true).toList();
    final inactiveServices = services.where((s) => s['is_active'] != true).toList();

    final filter = (statusFilter ?? 'all').trim().toLowerCase();
    final filtered = filter == 'active'
        ? activeServices
        : (filter == 'inactive' ? inactiveServices : services);

    return LocalResponse(200, {
      'success': true,
      'services': filtered,
      'active_services': activeServices,
      'inactive_services': inactiveServices,
      'total_active': activeServices.length,
      'total_inactive': inactiveServices.length,
    });
  }

  static LocalResponse getProviderShifts(Database db, int userId) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid user_id is required',
      });
    }

    var rows = db.select(
      '''
      SELECT
        shift_id,
        provider_id,
        title,
        substr(from_time, 1, 5) AS from_time,
        substr(to_time, 1, 5) AS to_time
      FROM ProviderShift
      WHERE provider_id = ?
      ORDER BY from_time ASC, shift_id ASC;
      ''',
      [userId],
    );

    if (rows.isEmpty) {
      final userExists = db.select(
        'SELECT user_id FROM Users WHERE user_id = ? LIMIT 1;',
        [userId],
      );
      if (userExists.isNotEmpty) {
        LocalDatabaseManager.instance.runInTransaction((txDb) {
          txDb.execute(
            '''
            INSERT INTO ProviderShift (provider_id, title, from_time, to_time) VALUES
            (?, 'Morning', '06:00', '10:00'),
            (?, 'Afternoon', '12:00', '16:00'),
            (?, 'Evening', '18:00', '22:00');
            ''',
            [userId, userId, userId],
          );
        });
        rows = db.select(
          '''
          SELECT
            shift_id,
            provider_id,
            title,
            substr(from_time, 1, 5) AS from_time,
            substr(to_time, 1, 5) AS to_time
          FROM ProviderShift
          WHERE provider_id = ?
          ORDER BY from_time ASC, shift_id ASC;
          ''',
          [userId],
        );
      }
    }

    final shifts = rows
        .map((r) {
          final canonical = ShiftValidationHelper.canonicalShiftTitle(r['title']);
          return {
            'shift_id': r['shift_id'],
            'provider_id': r['provider_id'],
            'title': canonical,
            'label': canonical,
            'from_time': _formatTimeHhMm(r['from_time']),
            'to_time': _formatTimeHhMm(r['to_time']),
          };
        })
        .toList();

    return LocalResponse(200, {
      'success': true,
      'shifts': shifts,
    });
  }

  static LocalResponse saveProviderShifts(
    Database db,
    int userId,
    Map<String, dynamic> body,
  ) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid user_id is required',
      });
    }

    final rawShifts = body['shifts'];
    if (rawShifts is! List) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'shifts array is required',
      });
    }

    final existingRows = db.select(
      'SELECT shift_id, title FROM ProviderShift WHERE provider_id = ?;',
      [userId],
    );
    final existingTitleById = <int, String>{};
    final existingByKey = <String, int>{};
    for (final row in existingRows) {
      final sid = row['shift_id'] as int;
      final t = (row['title'] ?? '').toString();
      existingTitleById[sid] = t;
      existingByKey[ShiftValidationHelper.normalizeShiftKey(t)] = sid;
    }

    final normalized = <Map<String, dynamic>>[];
    final seenTitles = <String>{};

    for (final item in rawShifts) {
      if (item is! Map) continue;
      final shiftId = int.tryParse((item['shift_id'] ?? '').toString());
      final rawTitle = item['title'] ??
          item['shift_title'] ??
          item['name'] ??
          item['label'] ??
          (shiftId != null ? existingTitleById[shiftId] : null);
      final title = ShiftValidationHelper.canonicalShiftTitle(rawTitle);
      final key = ShiftValidationHelper.normalizeShiftKey(title);
      if (seenTitles.contains(key)) {
        return LocalResponse(400, {
          'success': false,
          'message': 'Duplicate shift title: $title',
        });
      }
      seenTitles.add(key);

      final defaults = ShiftValidationHelper.defaultTimesForShift(title);
      final fromTime = _formatTimeHhMm(
        item['from_time'] ?? item['start_time'],
        fallback: defaults['from_time']!,
      );
      final toTime = _formatTimeHhMm(
        item['to_time'] ?? item['end_time'],
        fallback: defaults['to_time']!,
      );

      final fromMin = _toMinutes(fromTime);
      final toMin = _toMinutes(toTime);
      if (fromMin == null || toMin == null || fromMin >= toMin) {
        return LocalResponse(400, {
          'success': false,
          'message': 'Invalid time range for $title shift ($fromTime - $toTime).',
        });
      }

      normalized.add({
        'shift_id': shiftId,
        'title': title,
        'key': key,
        'from_time': fromTime,
        'to_time': toTime,
        'from_min': fromMin,
        'to_min': toMin,
      });
    }

    // Validate no overlapping shifts
    normalized.sort((a, b) => (a['from_min'] as int).compareTo(b['from_min'] as int));
    for (var i = 1; i < normalized.length; i++) {
      final prev = normalized[i - 1];
      final curr = normalized[i];
      if ((curr['from_min'] as int) < (prev['to_min'] as int)) {
        return LocalResponse(400, {
          'success': false,
          'message':
              'Shift "${curr['title']}" (${curr['from_time']}-${curr['to_time']}) overlaps with "${prev['title']}" (${prev['from_time']}-${prev['to_time']}).',
        });
      }
    }

    return LocalDatabaseManager.instance.runInTransaction((txDb) {
      final keptIds = <int>{};
      for (final item in normalized) {
        final key = item['key'] as String;
        final explicitId = item['shift_id'] as int?;
        final existingId = (explicitId != null && existingTitleById.containsKey(explicitId))
            ? explicitId
            : existingByKey[key];
        if (existingId != null) {
          txDb.execute(
            'UPDATE ProviderShift SET title = ?, from_time = ?, to_time = ? WHERE shift_id = ?;',
            [item['title'], item['from_time'], item['to_time'], existingId],
          );
          keptIds.add(existingId);
        } else {
          final ins = txDb.select(
            '''
            INSERT INTO ProviderShift (provider_id, title, from_time, to_time)
            VALUES (?, ?, ?, ?)
            RETURNING shift_id;
            ''',
            [userId, item['title'], item['from_time'], item['to_time']],
          );
          keptIds.add(ins.first['shift_id'] as int);
        }
      }

      for (final row in existingRows) {
        final sid = row['shift_id'] as int;
        if (!keptIds.contains(sid)) {
          txDb.execute('DELETE FROM ServiceProviderDetail WHERE shift_id = ?;', [sid]);
          txDb.execute('DELETE FROM ProviderShift WHERE shift_id = ?;', [sid]);
        }
      }

      final updatedRes = getProviderShifts(txDb, userId);
      return LocalResponse(200, {
        ...updatedRes.body,
        'message': 'Shifts updated successfully.',
      });
    });
  }

  static LocalResponse getProviderLocation(Database db, int userId) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid user_id is required',
      });
    }
    final userRows = db.select(
      'SELECT user_id, user_name FROM Users WHERE user_id = ? LIMIT 1;',
      [userId],
    );
    if (userRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Provider not found',
      });
    }
    final rows = db.select(
      '''
      SELECT address_id, user_id, latitude, longitude, country, province, city, area, location_type, title
      FROM Addresses
      WHERE user_id = ?
      ORDER BY address_id DESC
      LIMIT 1;
      ''',
      [userId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(200, {
        'success': true,
        'location': null,
      });
    }
    final a = rows.first;
    return LocalResponse(200, {
      'success': true,
      'location': {
        'address_id': a['address_id'],
        'user_id': a['user_id'],
        'user_name': userRows.first['user_name'],
        'latitude': (a['latitude'] as num?)?.toDouble(),
        'longitude': (a['longitude'] as num?)?.toDouble(),
        'country': a['country'] ?? 'Pakistan',
        'province': a['province'] ?? 'Punjab',
        'city': a['city'] ?? 'Rawalpindi',
        'area': a['area'] ?? 'Area',
        'address': a['area'] ?? 'Area',
        'location_type': a['location_type'] ?? 'Home',
        'title': a['title'] ?? a['area'] ?? 'My Location',
      },
    });
  }

  static LocalResponse updateProviderLocation(
    Database db,
    int userId,
    Map<String, dynamic> body,
  ) {
    final lat = double.tryParse((body['latitude'] ?? body['lat'] ?? '').toString());
    final lon = double.tryParse((body['longitude'] ?? body['lng'] ?? '').toString());
    final area = (body['area'] ?? body['address'])?.toString();
    final country = body['country']?.toString();
    final province = body['province']?.toString();
    final city = body['city']?.toString();
    final locationType = body['location_type']?.toString();
    final title = body['title']?.toString();

    final exists = db.select(
      'SELECT user_id FROM Users WHERE user_id = ? LIMIT 1;',
      [userId],
    );
    if (exists.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Provider not found',
      });
    }

    final existingAddr = db.select(
      'SELECT address_id FROM Addresses WHERE user_id = ? ORDER BY address_id DESC LIMIT 1;',
      [userId],
    );
    if (existingAddr.isNotEmpty) {
      db.execute(
        '''
        UPDATE Addresses
        SET latitude = COALESCE(?, latitude),
            longitude = COALESCE(?, longitude),
            country = COALESCE(?, country),
            province = COALESCE(?, province),
            city = COALESCE(?, city),
            area = COALESCE(?, area),
            location_type = COALESCE(?, location_type),
            title = COALESCE(?, title)
        WHERE address_id = ?;
        ''',
        [lat, lon, country, province, city, area, locationType, title, existingAddr.first['address_id']],
      );
    } else {
      db.execute(
        '''
        INSERT INTO Addresses (user_id, latitude, longitude, country, province, city, area, location_type, title)
        VALUES (?, ?, ?, COALESCE(?, 'Pakistan'), COALESCE(?, 'Punjab'), COALESCE(?, 'Rawalpindi'), ?, ?, ?);
        ''',
        [userId, lat, lon, country, province, city, area, locationType, title],
      );
    }

    return getProviderLocation(db, userId);
  }

  static List<Map<String, dynamic>> _saveProviderScheduleDetails(
    Database txDb, {
    required int providerId,
    required int userId,
    required dynamic schedule,
    dynamic availableDays,
    dynamic shifts,
  }) {
    txDb.execute('DELETE FROM ServiceProviderDetail WHERE provider_id = ?;', [providerId]);

    // Ensure provider shifts lookup
    var providerShifts = txDb.select(
      'SELECT shift_id, title FROM ProviderShift WHERE provider_id = ?;',
      [userId],
    ).map((r) => Map<String, dynamic>.from(r)).toList();

    int ensureShiftId(dynamic shiftRef) {
      if (shiftRef is int) {
        final match = providerShifts.where((s) => s['shift_id'] == shiftRef).firstOrNull;
        if (match != null) return match['shift_id'] as int;
      }
      final refInt = int.tryParse(shiftRef?.toString() ?? '');
      if (refInt != null) {
        final match = providerShifts.where((s) => s['shift_id'] == refInt).firstOrNull;
        if (match != null) return match['shift_id'] as int;
      }

      final key = ShiftValidationHelper.normalizeShiftKey(shiftRef);
      final matchByName = providerShifts.where(
        (s) => ShiftValidationHelper.normalizeShiftKey(s['title']) == key,
      ).firstOrNull;
      if (matchByName != null) return matchByName['shift_id'] as int;

      final title = ShiftValidationHelper.canonicalShiftTitle(shiftRef);
      final defaults = ShiftValidationHelper.defaultTimesForShift(title);
      final ins = txDb.select(
        '''
        INSERT INTO ProviderShift (provider_id, title, from_time, to_time)
        VALUES (?, ?, ?, ?)
        RETURNING shift_id, title;
        ''',
        [userId, title, defaults['from_time'], defaults['to_time']],
      );
      final newRow = Map<String, dynamic>.from(ins.first);
      providerShifts.add(newRow);
      return newRow['shift_id'] as int;
    }

    final pairs = <(String, int)>{};

    if (schedule is List && schedule.isNotEmpty) {
      for (final dayEntry in schedule) {
        if (dayEntry is! Map) continue;
        final dayTitle = (dayEntry['day_title'] ?? dayEntry['day'] ?? '').toString().trim();
        if (dayTitle.isEmpty) continue;
        final dayShifts = dayEntry['shifts'];
        if (dayShifts is List && dayShifts.isNotEmpty) {
          for (final sh in dayShifts) {
            final shiftRef = sh is Map ? (sh['shift_id'] ?? sh['title'] ?? sh['name']) : sh;
            final sid = ensureShiftId(shiftRef);
            pairs.add((dayTitle, sid));
          }
        } else if (dayEntry['shift_id'] != null || dayEntry['shift_title'] != null) {
          final sid = ensureShiftId(dayEntry['shift_id'] ?? dayEntry['shift_title']);
          pairs.add((dayTitle, sid));
        }
      }
    } else if (availableDays is List && availableDays.isNotEmpty) {
      final shiftRefs = (shifts is List && shifts.isNotEmpty)
          ? shifts
          : (providerShifts.isNotEmpty
              ? providerShifts.map((s) => s['shift_id']).toList()
              : ['Morning']);
      for (final d in availableDays) {
        final dayTitle = d.toString().trim();
        if (dayTitle.isEmpty) continue;
        for (final sh in shiftRefs) {
          final sid = ensureShiftId(sh);
          pairs.add((dayTitle, sid));
        }
      }
    }

    for (final (dayTitle, sid) in pairs) {
      txDb.execute(
        '''
        INSERT INTO ServiceProviderDetail (provider_id, day_title, shift_id)
        VALUES (?, ?, ?);
        ''',
        [providerId, dayTitle, sid],
      );
    }

    final persistedRows = txDb.select(
      '''
      SELECT spd.detail_id, spd.provider_id, spd.day_title, spd.shift_id,
             ps.title AS shift_title,
             substr(ps.from_time, 1, 5) AS from_time,
             substr(ps.to_time, 1, 5) AS to_time
      FROM ServiceProviderDetail spd
      INNER JOIN ProviderShift ps ON spd.shift_id = ps.shift_id
      WHERE spd.provider_id = ?
      ORDER BY spd.detail_id ASC;
      ''',
      [providerId],
    );
    return persistedRows.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  static LocalResponse addProviderService(Database db, Map<String, dynamic> body) {
    final userId = int.tryParse((body['user_id'] ?? '').toString());
    final subServiceId = int.tryParse((body['sub_service_id'] ?? body['subservice_id'] ?? '').toString());
    final serviceRadiusKm = int.tryParse((body['service_radius_km'] ?? body['radius'] ?? '5').toString()) ?? 5;
    final unitPrice = double.tryParse(
      (body['unit_price'] ?? body['service_price'] ?? '').toString(),
    );
    final reactivateIfExists =
        body['reactivate_if_exists'] == true || body['reactivate_if_exists'] == 1;

    if (userId == null || userId <= 0 || subServiceId == null || subServiceId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'user_id and sub_service_id are required',
      });
    }
    if (unitPrice == null || unitPrice < 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid unit_price is required',
      });
    }

    final existing = db.select(
      '''
      SELECT provider_id, is_active FROM ServiceProviders
      WHERE user_id = ? AND subservice_id = ?
      ORDER BY provider_id DESC
      LIMIT 1;
      ''',
      [userId, subServiceId],
    );
    if (existing.isNotEmpty) {
      final isExistingActive =
          existing.first['is_active'] == 1 || existing.first['is_active'] == true;
      if (isExistingActive) {
        return const LocalResponse(409, {
          'success': false,
          'code': 'ALREADY_ACTIVE',
          'message': 'You already offer this service.',
        });
      }
      if (!reactivateIfExists) {
        return LocalResponse(409, {
          'success': false,
          'code': 'INACTIVE_OFFERING_EXISTS',
          'provider_id': existing.first['provider_id'],
          'message': 'You previously deactivated this service. Would you like to reactivate it?',
        });
      }

      final existingPid = existing.first['provider_id'] as int;
      final persisted = LocalDatabaseManager.instance.runInTransaction((txDb) {
        txDb.execute(
          '''
          UPDATE ServiceProviders
          SET is_active = 1, service_radius_km = ?, unit_price = ?
          WHERE provider_id = ?;
          ''',
          [serviceRadiusKm, unitPrice, existingPid],
        );
        return _saveProviderScheduleDetails(
          txDb,
          providerId: existingPid,
          userId: userId,
          schedule: body['schedule'] ?? body['day_shifts'],
          availableDays: body['available_days'] ?? body['days'],
          shifts: body['shifts'],
        );
      });

      return LocalResponse(200, {
        'success': true,
        'message': 'Service reactivated successfully',
        'provider_id': existingPid,
        'day_shifts': persisted,
        'schedule': persisted,
      });
    }

    final txResult = LocalDatabaseManager.instance.runInTransaction((txDb) {
      final ins = txDb.select(
        '''
        INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active)
        VALUES (?, ?, ?, ?, 1)
        RETURNING provider_id;
        ''',
        [userId, subServiceId, serviceRadiusKm, unitPrice],
      );
      final pid = ins.first['provider_id'] as int;

      final persisted = _saveProviderScheduleDetails(
        txDb,
        providerId: pid,
        userId: userId,
        schedule: body['schedule'] ?? body['day_shifts'],
        availableDays: body['available_days'] ?? body['days'],
        shifts: body['shifts'],
      );
      return {'provider_id': pid, 'persisted': persisted};
    });

    final persistedList = txResult['persisted'] as List<Map<String, dynamic>>;
    return LocalResponse(201, {
      'success': true,
      'message': 'Service added successfully',
      'provider_id': txResult['provider_id'],
      'day_shifts': persistedList,
      'schedule': persistedList,
    });
  }

  static LocalResponse updateProviderService(
    Database db,
    int providerId,
    Map<String, dynamic> body,
  ) {
    final existing = db.select(
      'SELECT provider_id, user_id, subservice_id AS sub_service_id, unit_price, is_active FROM ServiceProviders WHERE provider_id = ? LIMIT 1;',
      [providerId],
    );
    if (existing.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Provider service not found',
      });
    }
    final row = existing.first;
    final userId = row['user_id'] as int;
    final unitPrice = body['unit_price'] != null || body['service_price'] != null
        ? double.tryParse((body['unit_price'] ?? body['service_price']).toString())
        : (row['unit_price'] as num).toDouble();
    final subServiceId = body['sub_service_id'] != null || body['subservice_id'] != null
        ? int.tryParse((body['sub_service_id'] ?? body['subservice_id']).toString())
        : row['sub_service_id'] as int;

    if (unitPrice == null || unitPrice < 0 || subServiceId == null || subServiceId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Invalid unit_price or sub_service_id',
      });
    }

    final serviceRadiusKm = body['service_radius_km'] != null || body['radius'] != null
        ? int.tryParse((body['service_radius_km'] ?? body['radius']).toString())
        : null;

    List<Map<String, dynamic>>? persisted;
    LocalDatabaseManager.instance.runInTransaction((txDb) {
      txDb.execute(
        '''
        UPDATE ServiceProviders
        SET subservice_id = ?,
            unit_price = ?,
            service_radius_km = COALESCE(?, service_radius_km)
        WHERE provider_id = ?;
        ''',
        [subServiceId, unitPrice, serviceRadiusKm, providerId],
      );

      if (body.containsKey('schedule') ||
          body.containsKey('day_shifts') ||
          body.containsKey('available_days') ||
          body.containsKey('days') ||
          body.containsKey('shifts')) {
        persisted = _saveProviderScheduleDetails(
          txDb,
          providerId: providerId,
          userId: userId,
          schedule: body['schedule'] ?? body['day_shifts'],
          availableDays: body['available_days'] ?? body['days'],
          shifts: body['shifts'],
        );
      }
    });

    return LocalResponse(200, {
      'success': true,
      'message': 'Service updated successfully',
      'provider_id': providerId,
      if (persisted != null) 'day_shifts': persisted,
      if (persisted != null) 'schedule': persisted,
    });
  }

  // ============================================================
  // PROVIDER STOP / END SERVICE (ONE RESIDENT OR ALL RESIDENTS)
  // ============================================================

  static String _addOneDay(String ymd) {
    final dt = DateTime.tryParse('${ymd}T00:00:00Z');
    if (dt == null) return ymd;
    final next = dt.add(const Duration(days: 1));
    return '${next.year.toString().padLeft(4, '0')}-${next.month.toString().padLeft(2, '0')}-${next.day.toString().padLeft(2, '0')}';
  }

  static bool _isExtraRequest(Map<String, dynamic> parsed) {
    return (parsed['request_kind'] ?? '').toString().trim().toLowerCase() ==
        'extra';
  }

  static String _extractShiftSummary(Map<String, dynamic> parsed) {
    final rawDays = parsed['days'];
    if (rawDays is List && rawDays.isNotEmpty) {
      final shifts = <String>{};
      for (final d in rawDays) {
        if (d is Map) {
          final sh = (d['shift'] ?? d['shift_title'] ?? '').toString().trim();
          if (sh.isNotEmpty) shifts.add(sh);
        }
      }
      if (shifts.isNotEmpty) return shifts.join(', ');
    }
    return '';
  }

  static String _formatServiceEndedMessage({
    required String providerName,
    required String serviceName,
    required String effectiveDate,
    required bool isScheduledFuture,
    required String shiftSummary,
    required String reason,
  }) {
    final lines = <String>[
      isScheduledFuture
          ? '$providerName will stop providing your $serviceName service from $effectiveDate.'
          : '$providerName has stopped providing your $serviceName service.',
      'Service: $serviceName',
      'Provider: $providerName',
      if (shiftSummary.isNotEmpty) 'Shift: $shiftSummary',
      'Effective date: $effectiveDate',
      if (reason.isNotEmpty) 'Reason: $reason',
    ];
    return lines.join('\n');
  }

  /// Lazily finalizes any regular subscriptions whose provider-scheduled ending
  /// date (from an In Progress / Arrived visit) has been reached according to
  /// the shared App Date & Time. Never deletes rows, attendance, or payments.
  static void finalizeDueScheduledEndings(Database db) {
    final todayStr = AppClockHelper.getAppDateStr(db);
    final nowIso = AppClockHelper.getAppNowIso(db);
    final rows = db.select(
      '''
      SELECT request_id, selected_days
      FROM ServiceRequests
      WHERE UPPER(status) IN ('ACCEPTED', 'ACTIVE')
        AND selected_days LIKE '%EndingScheduled%';
      ''',
    );
    for (final row in rows) {
      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
      final lc = parsed['subscription_lifecycle'];
      if (lc is! Map) continue;
      if ((lc['state'] ?? '').toString() != 'EndingScheduled') continue;
      final schedDate = (lc['scheduled_end_date'] ?? '').toString().trim();
      if (schedDate.isNotEmpty && todayStr.compareTo(schedDate) >= 0) {
        parsed['subscription_lifecycle'] = {
          ...Map<String, dynamic>.from(lc),
          'state': 'Ended',
          'ended_from_date': schedDate,
          'finalized_at': nowIso,
        };
        db.execute(
          '''
          UPDATE ServiceRequests
          SET status = 'Terminated', selected_days = ?
          WHERE request_id = ?;
          ''',
          [jsonEncode(parsed), row['request_id']],
        );
      }
    }
  }

  static List<Map<String, dynamic>> _findFutureAcceptedSharings(
    Database db,
    int requestId,
    String todayStr,
  ) {
    return db
        .select(
          '''
          SELECT rna.arrangement_id, substr(rna.service_date, 1, 10) AS service_date,
                 u_rec.user_name AS recipient_name
          FROM ResidentNeighbourArrangements rna
          LEFT JOIN Users u_rec ON rna.recipient_user_id = u_rec.user_id
          WHERE rna.service_request_id = ?
            AND rna.status = 'Accepted'
            AND substr(rna.service_date, 1, 10) >= ?
          ORDER BY rna.service_date ASC;
          ''',
          [requestId, todayStr],
        )
        .map((r) => Map<String, dynamic>.from(r))
        .toList();
  }

  static LocalResponse getActiveRegularResidentsForOffering(
    Database db,
    int providerId, {
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    finalizeDueScheduledEndings(db);
    final spRows = db.select(
      '''
      SELECT sp.provider_id, sp.user_id, sp.subservice_id, sp.is_active,
             s.name AS subservice_name, s.service_name
      FROM ServiceProviders sp
      INNER JOIN SubService s ON sp.subservice_id = s.Id
      WHERE sp.provider_id = ?
      LIMIT 1;
      ''',
      [providerId],
    );
    if (spRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Provider service not found.',
      });
    }
    final sp = spRows.first;
    final ownerId = sp['user_id'] as int;
    final subId = sp['subservice_id'] as int;
    final todayStr = AppClockHelper.getAppDateStr(db);

    final reqRows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.status, sr.selected_days,
             u.user_name AS resident_name, u.user_image AS resident_image
      FROM ServiceRequests sr
      INNER JOIN Users u ON sr.resident_id = u.user_id
      WHERE (sr.provider_id = ? OR (sr.provider_id = ? AND sr.sub_service_id = ?))
        AND sr.sub_service_id = ?
        AND UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE')
      ORDER BY u.user_name ASC;
      ''',
      [providerId, ownerId, subId, subId],
    );

    final customers = <Map<String, dynamic>>[];
    int acceptedExtraCount = 0;
    for (final r in reqRows) {
      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(r['selected_days']);
      if (_isExtraRequest(parsed)) {
        acceptedExtraCount++;
        continue;
      }
      final lc = parsed['subscription_lifecycle'] is Map
          ? Map<String, dynamic>.from(parsed['subscription_lifecycle'] as Map)
          : const <String, dynamic>{};
      if ((lc['state'] ?? '').toString() == 'Ended') continue;
      final sharings = _findFutureAcceptedSharings(
        db,
        r['request_id'] as int,
        todayStr,
      );
      customers.add({
        'request_id': r['request_id'],
        'resident_id': r['resident_id'],
        'resident_name': r['resident_name'],
        'resident_image': r['resident_image'],
        'shift': _extractShiftSummary(parsed),
        'lifecycle_state': lc['state'] ?? 'Active',
        'scheduled_end_date': lc['scheduled_end_date'],
        'future_accepted_sharings': sharings,
      });
    }

    return LocalResponse(200, {
      'success': true,
      'provider_id': providerId,
      'service_name': sp['subservice_name'] ?? sp['service_name'] ?? 'Service',
      'active_regular_count': customers.length,
      'accepted_extra_count': acceptedExtraCount,
      'residents': customers,
    });
  }

  static LocalResponse endServiceForOneResident(
    Database db,
    int providerId, {
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    finalizeDueScheduledEndings(db);
    final requestId = int.tryParse((body['request_id'] ?? '').toString()) ?? 0;
    final cleanReason = (body['reason'] ?? '').toString().trim();
    if (requestId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid request_id is required.',
      });
    }
    if (cleanReason.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Please provide a reason for ending this service.',
      });
    }

    final spRows = db.select(
      '''
      SELECT sp.provider_id, sp.user_id, sp.subservice_id,
             u.user_name AS provider_name, s.name AS subservice_name, s.service_name
      FROM ServiceProviders sp
      INNER JOIN Users u ON sp.user_id = u.user_id
      INNER JOIN SubService s ON sp.subservice_id = s.Id
      WHERE sp.provider_id = ?
      LIMIT 1;
      ''',
      [providerId],
    );
    if (spRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Provider service not found.',
      });
    }
    final sp = spRows.first;
    final ownerId = sp['user_id'] as int;
    final authHeaderId = int.tryParse((headers['x-user-id'] ?? '').toString());
    if (authHeaderId != null && authHeaderId > 0 && authHeaderId != ownerId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You do not own this service offering.',
      });
    }

    final subId = sp['subservice_id'] as int;
    final providerName = (sp['provider_name'] ?? 'Provider').toString();
    final serviceName =
        (sp['subservice_name'] ?? sp['service_name'] ?? 'Service').toString();
    final todayStr = AppClockHelper.getAppDateStr(db);
    final tomorrowStr = _addOneDay(todayStr);
    final nowIso = AppClockHelper.getAppNowIso(db);

    return LocalDatabaseManager.instance.runInTransaction<LocalResponse>((txDb) {
      final srRows = txDb.select(
        '''
        SELECT sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
               sr.status, sr.selected_days
        FROM ServiceRequests sr
        WHERE sr.request_id = ?
          AND (sr.provider_id = ? OR (sr.provider_id = ? AND sr.sub_service_id = ?))
          AND sr.sub_service_id = ?
        LIMIT 1;
        ''',
        [requestId, providerId, ownerId, subId, subId],
      );
      if (srRows.isEmpty) {
        return const LocalResponse(404, {
          'success': false,
          'message': 'Subscription not found for this service offering.',
        });
      }
      final sr = srRows.first;
      final srStatusUpper = (sr['status'] ?? '').toString().trim().toUpperCase();
      if (srStatusUpper != 'ACCEPTED' && srStatusUpper != 'ACTIVE') {
        return const LocalResponse(409, {
          'success': false,
          'message': 'This subscription is already ended or not active.',
        });
      }

      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(sr['selected_days']);
      if (_isExtraRequest(parsed)) {
        return const LocalResponse(400, {
          'success': false,
          'message':
              'One-time / extra deliveries cannot be ended via regular unsubscribe.',
        });
      }
      final existingLc = parsed['subscription_lifecycle'] is Map
          ? Map<String, dynamic>.from(parsed['subscription_lifecycle'] as Map)
          : <String, dynamic>{};
      if ((existingLc['state'] ?? '').toString() == 'Ended' ||
          (existingLc['state'] ?? '').toString() == 'EndingScheduled') {
        return const LocalResponse(409, {
          'success': false,
          'message':
              'This subscription has already ended or is already scheduled to end.',
        });
      }

      // Rule 3: Block if future accepted sharing exists.
      final futureSharings =
          _findFutureAcceptedSharings(txDb, requestId, todayStr);
      if (futureSharings.isNotEmpty) {
        final datesLabel = futureSharings
            .map((sh) => sh['service_date'].toString())
            .toSet()
            .join(', ');
        return LocalResponse(409, {
          'success': false,
          'conflict_type': 'FUTURE_ACCEPTED_SHARING',
          'conflicts': futureSharings,
          'message':
              'Cannot end this service while future accepted sharing exists ($datesLabel). Please manage the sharing arrangement first.',
        });
      }

      // Rule 2: If today's visit is In Progress or Arrived, schedule ending from tomorrow.
      final visitStatuses = parsed['visit_statuses'] is Map
          ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
          : <String, dynamic>{};
      final todayVisit = visitStatuses[todayStr] is Map
          ? (visitStatuses[todayStr]['status'] ?? '').toString().trim()
          : '';
      final isVisitActiveToday =
          todayVisit == 'In Progress' || todayVisit == 'Arrived';
      final effectiveDate = isVisitActiveToday ? tomorrowStr : todayStr;

      parsed['subscription_lifecycle'] = {
        ...existingLc,
        'state': isVisitActiveToday ? 'EndingScheduled' : 'Ended',
        if (isVisitActiveToday) 'scheduled_end_date': tomorrowStr,
        'ended_from_date': effectiveDate,
        'ended_by_provider': true,
        'reason': cleanReason,
        'status': isVisitActiveToday ? 'ScheduledByProvider' : 'EndedByProvider',
        'responded_at': nowIso,
      };

      txDb.execute(
        '''
        UPDATE ServiceRequests
        SET status = ?, selected_days = ?
        WHERE request_id = ?;
        ''',
        [
          isVisitActiveToday ? sr['status'] : 'Terminated',
          jsonEncode(parsed),
          requestId,
        ],
      );

      final shiftSummary = _extractShiftSummary(parsed);
      final notifMsg = _formatServiceEndedMessage(
        providerName: providerName,
        serviceName: serviceName,
        effectiveDate: effectiveDate,
        isScheduledFuture: isVisitActiveToday,
        shiftSummary: shiftSummary,
        reason: cleanReason,
      );
      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, notification_type, title, message, is_read, created_at,
          sender_user_id, request_id
        ) VALUES (?, 'TerminationApproved', 'Service Ended by Provider', ?, 0, ?, ?, ?);
        ''',
        [sr['resident_id'], notifMsg, nowIso, ownerId, requestId],
      );

      return LocalResponse(200, {
        'success': true,
        'request_id': requestId,
        'resident_id': sr['resident_id'],
        'effective_date': effectiveDate,
        'scheduled_from_tomorrow': isVisitActiveToday,
        'message': isVisitActiveToday
            ? 'Today\'s active visit will continue. Service will end from $tomorrowStr.'
            : 'Service ended for this resident and notification sent.',
      });
    });
  }

  static LocalResponse setProviderServiceStatus(
    Database db,
    int providerId, {
    required bool isActive,
    Map<String, String> headers = const {},
    Map<String, dynamic> body = const {},
  }) {
    finalizeDueScheduledEndings(db);
    final existing = db.select(
      '''
      SELECT sp.provider_id, sp.user_id, sp.subservice_id,
             u.user_name AS provider_name, s.name AS subservice_name, s.service_name
      FROM ServiceProviders sp
      INNER JOIN Users u ON sp.user_id = u.user_id
      INNER JOIN SubService s ON sp.subservice_id = s.Id
      WHERE sp.provider_id = ?
      LIMIT 1;
      ''',
      [providerId],
    );
    if (existing.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Provider service not found',
      });
    }

    if (isActive) {
      db.execute(
        'UPDATE ServiceProviders SET is_active = 1 WHERE provider_id = ?;',
        [providerId],
      );
      return LocalResponse(200, {
        'success': true,
        'provider_id': providerId,
        'is_active': true,
        'message': 'Service reactivated successfully',
      });
    }

    final sp = existing.first;
    final ownerId = sp['user_id'] as int;
    final authHeaderId = int.tryParse((headers['x-user-id'] ?? '').toString());
    if (authHeaderId != null && authHeaderId > 0 && authHeaderId != ownerId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You do not own this service offering.',
      });
    }

    final subId = sp['subservice_id'] as int;
    final providerName = (sp['provider_name'] ?? 'Provider').toString();
    final serviceName =
        (sp['subservice_name'] ?? sp['service_name'] ?? 'Service').toString();
    final cleanReason = (body['reason'] ?? '').toString().trim();
    final todayStr = AppClockHelper.getAppDateStr(db);
    final tomorrowStr = _addOneDay(todayStr);
    final nowIso = AppClockHelper.getAppNowIso(db);

    return LocalDatabaseManager.instance.runInTransaction<LocalResponse>((txDb) {
      // Find ALL accepted/active requests for this offering
      final activeRows = txDb.select(
        '''
        SELECT sr.request_id, sr.resident_id, sr.status, sr.selected_days,
               u.user_name AS resident_name
        FROM ServiceRequests sr
        INNER JOIN Users u ON sr.resident_id = u.user_id
        WHERE (sr.provider_id = ? OR (sr.provider_id = ? AND sr.sub_service_id = ?))
          AND sr.sub_service_id = ?
          AND UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE');
        ''',
        [providerId, ownerId, subId, subId],
      );

      final regularToEnd = <Map<String, dynamic>>[];
      int preservedAcceptedExtras = 0;
      final sharingConflicts = <Map<String, dynamic>>[];

      for (final r in activeRows) {
        final parsed = JsonScheduleHelper.parseSelectedDaysSafe(r['selected_days']);
        if (_isExtraRequest(parsed)) {
          preservedAcceptedExtras++;
          continue; // Rule 1: Preserve accepted one-time/extra deliveries!
        }
        final lc = parsed['subscription_lifecycle'] is Map
            ? Map<String, dynamic>.from(parsed['subscription_lifecycle'] as Map)
            : <String, dynamic>{};
        if ((lc['state'] ?? '').toString() == 'Ended' ||
            (lc['state'] ?? '').toString() == 'EndingScheduled') {
          continue; // Already ended/scheduled — idempotent!
        }

        // Rule 3: Check future accepted sharing BEFORE changing ANY record!
        final sharings = _findFutureAcceptedSharings(
          txDb,
          r['request_id'] as int,
          todayStr,
        );
        if (sharings.isNotEmpty) {
          sharingConflicts.add({
            'request_id': r['request_id'],
            'resident_id': r['resident_id'],
            'resident_name': r['resident_name'],
            'dates': sharings.map((sh) => sh['service_date']).toList(),
          });
        }
        regularToEnd.add({
          'row': r,
          'parsed': parsed,
          'lc': lc,
        });
      }

      if (sharingConflicts.isNotEmpty) {
        return LocalResponse(409, {
          'success': false,
          'conflict_type': 'FUTURE_ACCEPTED_SHARING',
          'conflicts': sharingConflicts,
          'message':
              'Cannot stop this service yet: ${sharingConflicts.length} active subscription(s) have future accepted sharing arrangements. Please resolve sharing first.',
        });
      }

      // Mark the offering inactive so it stops accepting new requests.
      txDb.execute(
        'UPDATE ServiceProviders SET is_active = 0 WHERE provider_id = ?;',
        [providerId],
      );

      int endedNowCount = 0;
      int scheduledCount = 0;
      final notifiedResidentIds = <int>{};

      for (final entry in regularToEnd) {
        final r = entry['row'] as Map<String, dynamic>;
        final parsed = entry['parsed'] as Map<String, dynamic>;
        final existingLc = entry['lc'] as Map<String, dynamic>;
        final reqId = r['request_id'] as int;
        final resId = r['resident_id'] as int;

        final visitStatuses = parsed['visit_statuses'] is Map
            ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
            : <String, dynamic>{};
        final todayVisit = visitStatuses[todayStr] is Map
            ? (visitStatuses[todayStr]['status'] ?? '').toString().trim()
            : '';
        final isVisitActiveToday =
            todayVisit == 'In Progress' || todayVisit == 'Arrived';
        final effectiveDate = isVisitActiveToday ? tomorrowStr : todayStr;

        parsed['subscription_lifecycle'] = {
          ...existingLc,
          'state': isVisitActiveToday ? 'EndingScheduled' : 'Ended',
          if (isVisitActiveToday) 'scheduled_end_date': tomorrowStr,
          'ended_from_date': effectiveDate,
          'ended_by_provider': true,
          if (cleanReason.isNotEmpty) 'reason': cleanReason,
          'status': isVisitActiveToday ? 'ScheduledByProvider' : 'EndedByProvider',
          'responded_at': nowIso,
        };

        txDb.execute(
          '''
          UPDATE ServiceRequests
          SET status = ?, selected_days = ?
          WHERE request_id = ?;
          ''',
          [
            isVisitActiveToday ? r['status'] : 'Terminated',
            jsonEncode(parsed),
            reqId,
          ],
        );

        if (isVisitActiveToday) {
          scheduledCount++;
        } else {
          endedNowCount++;
        }

        final shiftSummary = _extractShiftSummary(parsed);
        final notifMsg = _formatServiceEndedMessage(
          providerName: providerName,
          serviceName: serviceName,
          effectiveDate: effectiveDate,
          isScheduledFuture: isVisitActiveToday,
          shiftSummary: shiftSummary,
          reason: cleanReason,
        );
        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, notification_type, title, message, is_read, created_at,
            sender_user_id, request_id
          ) VALUES (?, 'TerminationApproved', 'Service Ended by Provider', ?, 0, ?, ?, ?);
          ''',
          [resId, notifMsg, nowIso, ownerId, reqId],
        );
        notifiedResidentIds.add(resId);
      }

      // Rule 4: Decline pending NEW REGULAR service requests for this offering.
      // Pending one-time/extra requests are intentionally left untouched.
      final pendingRows = txDb.select(
        '''
        SELECT sr.request_id, sr.resident_id, sr.selected_days
        FROM ServiceRequests sr
        WHERE (sr.provider_id = ? OR (sr.provider_id = ? AND sr.sub_service_id = ?))
          AND sr.sub_service_id = ?
          AND UPPER(sr.status) = 'PENDING';
        ''',
        [providerId, ownerId, subId, subId],
      );
      int declinedPendingRegularCount = 0;
      int untouchedPendingExtraCount = 0;
      for (final pr in pendingRows) {
        final parsed = JsonScheduleHelper.parseSelectedDaysSafe(pr['selected_days']);
        if (_isExtraRequest(parsed)) {
          untouchedPendingExtraCount++;
          continue;
        }
        txDb.execute(
          "UPDATE ServiceRequests SET status = 'Rejected' WHERE request_id = ?;",
          [pr['request_id']],
        );
        final declineMsg =
            '$providerName is no longer accepting the $serviceName service.${cleanReason.isNotEmpty ? ' Reason: $cleanReason' : ''}';
        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, notification_type, title, message, is_read, created_at,
            sender_user_id, request_id
          ) VALUES (?, 'RequestRejected', 'Service No Longer Available', ?, 0, ?, ?, ?);
          ''',
          [pr['resident_id'], declineMsg, nowIso, ownerId, pr['request_id']],
        );
        declinedPendingRegularCount++;
      }

      return LocalResponse(200, {
        'success': true,
        'provider_id': providerId,
        'is_active': false,
        'ended_regular_count': endedNowCount,
        'scheduled_end_count': scheduledCount,
        'notified_resident_count': notifiedResidentIds.length,
        'declined_pending_regular_count': declinedPendingRegularCount,
        'preserved_accepted_extra_count': preservedAcceptedExtras,
        'untouched_pending_extra_count': untouchedPendingExtraCount,
        'message':
            'Service stopped. $endedNowCount ended now, $scheduledCount scheduled from tomorrow, $declinedPendingRegularCount pending regular request(s) declined.',
      });
    });
  }

  static LocalResponse getProviderCustomers(
    Database db, {
    int? providerIdParam,
    String? userIdQuery,
  }) {
    final targetId = providerIdParam ?? int.tryParse(userIdQuery ?? '');
    if (targetId == null || targetId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid provider_id or user_id is required',
      });
    }

    final resolvedUserId = _resolveProviderUserId(db, targetId);
    final spRows = db.select(
      'SELECT provider_id FROM ServiceProviders WHERE user_id = ?;',
      [resolvedUserId],
    );
    final allIds = <int>{
      resolvedUserId,
      targetId,
      ...spRows.map((r) => r['provider_id'] as int),
    }.toList();
    final placeholders = List.filled(allIds.length, '?').join(',');

    final rows = db.select(
      '''
      SELECT
        sr.request_id,
        sr.resident_id,
        sr.provider_id,
        sr.sub_service_id,
        sr.status,
        substr(sr.start_date, 1, 10) AS start_date,
        sr.created_at,
        sr.selected_days,
        substr(sr.from_time, 1, 5) AS from_time,
        substr(sr.to_time, 1, 5) AS to_time,
        sr.service_price,
        sr.price_unit,
        u.user_name AS resident_name,
        u.contact_no AS resident_phone,
        u.user_email AS resident_email,
        u.gender AS resident_gender,
        u.user_image AS resident_image,
        a.address_id,
        a.title AS address_title,
        a.area AS resident_area,
        a.city AS resident_city,
        a.province AS resident_province,
        a.country AS resident_country,
        a.location_type AS resident_location_type,
        a.latitude AS resident_lat,
        a.longitude AS resident_lon,
        s.name AS sub_service_name,
        s.service_name,
        s.unit
      FROM ServiceRequests sr
      INNER JOIN Users u ON sr.resident_id = u.user_id
      LEFT JOIN Addresses a ON a.address_id = (
        SELECT a2.address_id FROM Addresses a2
        WHERE a2.user_id = u.user_id
        ORDER BY CASE WHEN a2.latitude IS NOT NULL AND a2.longitude IS NOT NULL THEN 0 ELSE 1 END,
                 a2.address_id DESC
        LIMIT 1
      )
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      WHERE sr.provider_id IN ($placeholders)
        AND UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE')
      ORDER BY sr.request_id DESC;
      ''',
      allIds,
    );

    final liveRows = db.select(
      '''
      SELECT latitude, longitude, accuracy, updated_at
      FROM ProviderLiveLocation
      WHERE provider_user_id = ?
      LIMIT 1;
      ''',
      [resolvedUserId],
    );
    final provLoc = liveRows.isNotEmpty
        ? Map<String, dynamic>.from(liveRows.first)
        : null;
    final provLat = (provLoc?['latitude'] as num?)?.toDouble();
    final provLon = (provLoc?['longitude'] as num?)?.toDouble();

    final todayDate = AppClockHelper.getAppDateStr(db);
    final geofenceRows = db.select(
      '''
      SELECT resident_user_id, is_inside, last_distance_meters, last_transition_time
      FROM ProviderGeofenceState
      WHERE provider_user_id = ? AND substr(service_date, 1, 10) = ?;
      ''',
      [resolvedUserId, todayDate],
    );
    final geofenceByRes = <int, Map<String, dynamic>>{};
    for (final g in geofenceRows) {
      geofenceByRes[g['resident_user_id'] as int] = Map<String, dynamic>.from(g);
    }

    final customersMap = <int, Map<String, dynamic>>{};
    for (final raw in rows) {
      final r = Map<String, dynamic>.from(raw);
      final resId = r['resident_id'] as int;
      final resLat = (r['resident_lat'] as num?)?.toDouble();
      final resLon = (r['resident_lon'] as num?)?.toDouble();

      final customer = customersMap.putIfAbsent(resId, () {
        final fullAddr = [
          r['address_title'],
          r['resident_area'],
          r['resident_city'],
        ].where((v) => v != null && v.toString().trim().isNotEmpty).join(', ');

        final gs = geofenceByRes[resId];
        String geofenceStatus = 'unknown';
        int? distMeters;
        String? lastTransition;
        if (gs != null) {
          final isInside = gs['is_inside'] == 1 || gs['is_inside'] == true;
          geofenceStatus = isInside ? 'inside' : 'outside';
          distMeters = (gs['last_distance_meters'] as num?)?.toInt() ??
              ((provLat != null && provLon != null && resLat != null && resLon != null)
                  ? GeoHelper.calculateDistanceMeters(provLat, provLon, resLat, resLon)
                  : null);
          lastTransition = gs['last_transition_time']?.toString();
        } else if (provLat != null && provLon != null && resLat != null && resLon != null) {
          distMeters = GeoHelper.calculateDistanceMeters(provLat, provLon, resLat, resLon);
          if (distMeters != null) {
            geofenceStatus = distMeters <= 500 ? 'inside' : 'outside';
          }
        }

        return {
          'resident_id': resId,
          'resident_name': r['resident_name'],
          'resident_email': r['resident_email'],
          'resident_contact': r['resident_phone'],
          'resident_phone': r['resident_phone'],
          'resident_gender': r['resident_gender'],
          'resident_image': r['resident_image'],
          'resident_address': fullAddr,
          'resident_lat': resLat,
          'resident_lon': resLon,
          'geofence_status': geofenceStatus,
          'distance_meters': distMeters,
          'last_transition_time': lastTransition,
          'address': {
            'address_id': r['address_id'],
            'title': r['address_title'],
            'house_name': r['address_title'],
            'area': r['resident_area'],
            'city': r['resident_city'],
            'province': r['resident_province'],
            'country': r['resident_country'],
            'location_type': r['resident_location_type'],
            'latitude': resLat,
            'longitude': resLon,
            'formatted_address':
                fullAddr.isNotEmpty ? fullAddr : 'Address not available',
          },
          'services': <Map<String, dynamic>>[],
        };
      });

      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(r['selected_days']);
      final daysList = (parsed['days'] is List) ? parsed['days'] as List : const [];
      final dayNames = daysList
          .map((d) => d is Map ? (d['day_title'] ?? d['day'] ?? '').toString().trim() : d.toString().trim())
          .where((s) => s.isNotEmpty)
          .toList();
      String? shiftTitle;
      String? qtyStr;
      if (daysList.isNotEmpty && daysList.first is Map) {
        final fd = daysList.first as Map;
        if (fd['quantity'] != null) qtyStr = fd['quantity'].toString();
        if (fd['shifts'] is List && (fd['shifts'] as List).isNotEmpty) {
          final sh = (fd['shifts'] as List).first;
          shiftTitle = sh is Map ? sh['title']?.toString() : sh.toString();
        }
      }

      (customer['services'] as List<Map<String, dynamic>>).add({
        'request_id': r['request_id'],
        'service_name': r['sub_service_name'],
        'parent_service': r['service_name'],
        'display_service': r['sub_service_name'] ?? r['service_name'] ?? 'Service',
        'subservice_unit': r['unit'] ?? '',
        'status': r['status'],
        'start_date': r['start_date'],
        'created_at': r['created_at'],
        'service_price': r['service_price'],
        'price_unit': r['price_unit'] ?? r['unit'],
        'request_kind': (parsed['request_kind'] ?? 'Regular').toString(),
        'shift': shiftTitle,
        'from_time': r['from_time'],
        'to_time': r['to_time'],
        'delivery_days': dayNames,
        'quantity': qtyStr,
      });
    }

    final customers = customersMap.values.toList();
    return LocalResponse(200, {
      'success': true,
      'provider_id': resolvedUserId,
      'provider_location': provLoc,
      'total_customers': customers.length,
      'customers': customers,
      'count': customers.length,
    });
  }

  static LocalResponse recordLocationAndProximity(
    Database db, {
    int? pathUserId,
    required Map<String, dynamic> body,
    bool forceImmediateBroadcast = false,
  }) {
    final userId = pathUserId ??
        int.tryParse((body['user_id'] ?? body['provider_user_id'] ?? '').toString());
    final lat = double.tryParse((body['latitude'] ?? body['lat'] ?? '').toString());
    final lon = double.tryParse((body['longitude'] ?? body['lng'] ?? '').toString());
    final accuracy = body['accuracy'] != null
        ? double.tryParse(body['accuracy'].toString())
        : null;

    if (userId == null || userId <= 0 || lat == null || lon == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid user_id, latitude, and longitude are required',
      });
    }

    final nowIso = AppClockHelper.getAppNowIso(db);

    final ins = db.select(
      '''
      INSERT INTO CurrentLocation (
        provider_user_id, latitude, longitude, created_at
      ) VALUES (?, ?, ?, ?)
      RETURNING id AS location_id, provider_user_id AS user_id, latitude, longitude, created_at AS recorded_at;
      ''',
      [userId, lat, lon, nowIso],
    );

    db.execute(
      '''
      INSERT INTO ProviderLiveLocation (
        provider_user_id, latitude, longitude, accuracy, updated_at
      ) VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(provider_user_id) DO UPDATE SET
        latitude = excluded.latitude,
        longitude = excluded.longitude,
        accuracy = excluded.accuracy,
        updated_at = excluded.updated_at;
      ''',
      [userId, lat, lon, accuracy, nowIso],
    );

    final prox = ProximityService.evaluateProximityAndNotify(
      db,
      providerUserId: userId,
      lat: lat,
      lon: lon,
      trackGeofenceState: !forceImmediateBroadcast,
    );

    return LocalResponse(200, {
      'success': true,
      'location': Map<String, dynamic>.from(ins.first),
      'proximity_results': prox['proximityResults'],
      'geofence_events': prox['geofenceEvents'],
      'message': forceImmediateBroadcast
          ? 'Arrival broadcast processed'
          : 'Location recorded successfully',
    });
  }

  static LocalResponse getCurrentLocation(
    Database db, {
    required Map<String, String> query,
  }) {
    final userId = int.tryParse(query['user_id'] ?? query['provider_id'] ?? '');
    if (userId == null || userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'user_id is required',
      });
    }

    final resolvedUserId = _resolveProviderUserId(db, userId);
    final rows = db.select(
      '''
      SELECT provider_user_id AS user_id, latitude, longitude, accuracy, updated_at AS recorded_at
      FROM ProviderLiveLocation
      WHERE provider_user_id = ?
      LIMIT 1;
      ''',
      [resolvedUserId],
    );

    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'No live location recorded yet',
      });
    }

    return LocalResponse(200, {
      'success': true,
      'location': Map<String, dynamic>.from(rows.first),
    });
  }

  static LocalResponse getLocationHistory(
    Database db, {
    int? pathUserId,
    Map<String, String> query = const {},
  }) {
    final userId = pathUserId ?? int.tryParse(query['user_id'] ?? '');
    final limit = (int.tryParse(query['limit'] ?? '50') ?? 50).clamp(1, 500);

    if (userId == null || userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'user_id is required',
      });
    }

    final resolvedUserId = _resolveProviderUserId(db, userId);
    final rows = db.select(
      '''
      SELECT id AS location_id, provider_user_id AS user_id, latitude, longitude, created_at AS recorded_at
      FROM CurrentLocation
      WHERE provider_user_id = ?
      ORDER BY id DESC
      LIMIT ?;
      ''',
      [resolvedUserId, limit],
    );

    return LocalResponse(200, {
      'success': true,
      'history': rows.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }

  static LocalResponse getProviderProfile(Database db, int userId) {
    final resolvedUserId = _resolveProviderUserId(db, userId);
    final rows = db.select(
      '''
      SELECT
        u.user_id, u.user_name, u.user_email AS email, u.contact_no AS phone_num,
        u.role, u.user_image, a.area AS address, a.latitude, a.longitude
      FROM Users u
      LEFT JOIN Addresses a ON u.user_id = a.user_id
      WHERE u.user_id = ?
      ORDER BY a.address_id DESC
      LIMIT 1;
      ''',
      [resolvedUserId],
    );

    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Provider not found',
      });
    }

    final user = Map<String, dynamic>.from(rows.first);
    final ratingAgg = db.select(
      '''
      SELECT COALESCE(AVG(CAST(stars AS REAL)), 0.0) AS avg_rating, COUNT(*) AS total_ratings
      FROM DeliveryRatings
      WHERE ratee_user_id = ?;
      ''',
      [resolvedUserId],
    );
    final agg = ratingAgg.first;

    user['average_rating'] =
        double.parse(((agg['avg_rating'] as num?) ?? 0).toStringAsFixed(2));
    user['total_ratings'] = ((agg['total_ratings'] as num?) ?? 0).toInt();

    return LocalResponse(200, {
      'success': true,
      'provider': user,
    });
  }
}
