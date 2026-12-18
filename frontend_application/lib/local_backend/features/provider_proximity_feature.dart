import 'package:sqlite3/sqlite3.dart';

import '../helpers/app_helpers.dart';
import '../helpers/date_and_sharing_helpers.dart';
import '../helpers/schedule_helpers.dart';

class ProximityService {
  static const int nearRadiusMeters = 500;
  static const int exitRadiusMeters = 530;

  static Map<String, dynamic> resolveTodayShiftWindowsForSubscription({
    required Map<String, dynamic> row,
    required Map<String, dynamic>? parsed,
    required int providerUserId,
    required Set<int> resolvedProviderIdSet,
    required Map<int, Map<String, List<OfferedShiftEntry>>> offeredShiftsMap,
    required String todayDateStr,
    required String todayDayName,
  }) {
    final startDate = JsonScheduleHelper.formatSqlDate(row['start_date']);
    if (startDate != null && startDate.compareTo(todayDateStr) > 0) {
      return {'eligible': false, 'reason': 'Before start_date', 'shifts': <Map<String, String>>[]};
    }

    if (parsed == null) {
      return {'eligible': false, 'reason': 'No schedule data', 'shifts': <Map<String, String>>[]};
    }

    final cancelled = parsed['cancelled_dates'];
    if (cancelled is List && cancelled.contains(todayDateStr)) {
      return {'eligible': false, 'reason': 'Cancelled date', 'shifts': <Map<String, String>>[]};
    }

    final visitStatuses = parsed['visit_statuses'] is Map
        ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
        : <String, dynamic>{};
    final v = visitStatuses[todayDateStr] is Map
        ? Map<String, dynamic>.from(visitStatuses[todayDateStr] as Map)
        : null;

    if (JsonScheduleHelper.shouldSkipDeliveryForLifecycle(parsed, todayDateStr, v)) {
      return {
        'eligible': false,
        'reason': 'Subscription paused or ended',
        'shifts': <Map<String, String>>[],
      };
    }

    if (OneTimeSubscriptionHelper.isOneTimeSubscription(parsed)) {
      final oneTimeDate =
          OneTimeSubscriptionHelper.getOneTimeScheduledDate(parsed, row['start_date']);
      if (oneTimeDate != null && todayDateStr != oneTimeDate) {
        return {
          'eligible': false,
          'reason': 'One-time delivery date mismatch',
          'shifts': <Map<String, String>>[],
        };
      }
    }

    final srProvId = row['sr_provider_id'] as int?;
    final isOriginalProvider = row['provider_user_id'] == providerUserId ||
        srProvId == providerUserId ||
        (srProvId != null && resolvedProviderIdSet.contains(srProvId));

    var isAlternativeProvider = false;
    if (v != null) {
      final actualProv = (v['actual_provider_id'] ??
          v['alternative_user_id'] ??
          v['proposed_provider_id']) as int?;
      final isAssignedAlt = actualProv == providerUserId ||
          (actualProv != null && resolvedProviderIdSet.contains(actualProv));

      if (isAssignedAlt) {
        if (v['status'] == 'Alternative Proposed' || v['status'] == 'Alternative Rejected') {
          return {
            'eligible': false,
            'reason': 'Alternative proposal not accepted',
            'shifts': <Map<String, String>>[],
          };
        }
        isAlternativeProvider = true;
      } else if (isOriginalProvider) {
        if (v['status'] == 'Alternative Accepted' ||
            v['status'] == 'Alternative Assigned' ||
            v['accepted_at'] != null ||
            (actualProv != null &&
                actualProv != providerUserId &&
                !resolvedProviderIdSet.contains(actualProv) &&
                v['status'] != 'Alternative Proposed' &&
                v['status'] != 'Alternative Rejected')) {
          return {
            'eligible': false,
            'reason': 'Reassigned to alternative provider',
            'shifts': <Map<String, String>>[],
          };
        }
      }

      final normVStatus = (v['status'] ?? '').toString().trim().toLowerCase();
      if (normVStatus == 'completed' ||
          normVStatus == 'unable' ||
          normVStatus == 'cancelled') {
        return {
          'eligible': false,
          'reason': 'Visit already ${v['status']}',
          'shifts': <Map<String, String>>[],
        };
      }
    }

    final rowFromTime = row['from_time'] != null
        ? GeoHelper.normalizeTimeHHmm(row['from_time'], '06:00')
        : null;
    final rowToTime = row['to_time'] != null
        ? GeoHelper.normalizeTimeHHmm(row['to_time'], '10:00')
        : null;
    final shifts = <Map<String, String>>[];

    if (parsed['request_kind'] == 'Extra') {
      final sDates = parsed['selected_dates'] is List ? parsed['selected_dates'] as List : const [];
      for (final d in sDates) {
        final val = d is String ? d : (d is Map ? d['date']?.toString() : null);
        if (val == todayDateStr) {
          if (d is Map && d['shifts'] is List && (d['shifts'] as List).isNotEmpty) {
            for (final sh in d['shifts'] as List) {
              final title = ShiftValidationHelper.canonicalShiftTitle(
                  sh is Map ? sh['title'] : sh);
              final defaults = ShiftValidationHelper.defaultTimesForShift(title);
              shifts.add({
                'title': title,
                'from_time': GeoHelper.normalizeTimeHHmm(
                  sh is Map ? sh['from_time'] : null,
                  rowFromTime ?? defaults['from_time']!,
                ),
                'to_time': GeoHelper.normalizeTimeHHmm(
                  sh is Map ? sh['to_time'] : null,
                  rowToTime ?? defaults['to_time']!,
                ),
              });
            }
          } else {
            final shiftTitle = ShiftValidationHelper.canonicalShiftTitle(
                (d is Map ? d['shift'] : null) ?? 'Morning');
            final defaults = ShiftValidationHelper.defaultTimesForShift(shiftTitle);
            shifts.add({
              'title': shiftTitle,
              'from_time': GeoHelper.normalizeTimeHHmm(
                d is Map ? d['from_time'] : null,
                rowFromTime ?? defaults['from_time']!,
              ),
              'to_time': GeoHelper.normalizeTimeHHmm(
                d is Map ? d['to_time'] : null,
                rowToTime ?? defaults['to_time']!,
              ),
            });
          }
          break;
        }
      }
    } else {
      final days = parsed['days'] is List ? parsed['days'] as List : const [];
      for (final day in days) {
        if (day is Map &&
            day['day_title'] != null &&
            day['day_title'].toString().trim().toLowerCase() ==
                todayDayName.toLowerCase()) {
          final spProvId = row['resolved_sp_provider_id'] as int?;
          final providerDayMap = spProvId != null ? offeredShiftsMap[spProvId] : null;
          final providerHasConfig = providerDayMap != null && providerDayMap.isNotEmpty;
          final offeredForDay = providerHasConfig
              ? (providerDayMap[todayDayName.toLowerCase()] ?? const <OfferedShiftEntry>[])
              : const <OfferedShiftEntry>[];

          final filtered = ShiftValidationHelper.filterDayShiftsByProviderConfig(
            day['shifts'],
            offeredForDay,
            providerHasConfig,
            rowFromTime,
            rowToTime,
          );

          for (final shiftObj in filtered) {
            final title = ShiftValidationHelper.canonicalShiftTitle(shiftObj['title']);
            final defaults = ShiftValidationHelper.defaultTimesForShift(title);
            shifts.add({
              'title': title,
              'from_time': GeoHelper.normalizeTimeHHmm(
                shiftObj['from_time'],
                rowFromTime ?? defaults['from_time']!,
              ),
              'to_time': GeoHelper.normalizeTimeHHmm(
                shiftObj['to_time'],
                rowToTime ?? defaults['to_time']!,
              ),
            });
          }
          break;
        }
      }
    }

    if (shifts.isEmpty && isAlternativeProvider) {
      final altTitle = (v != null && v['shift_title'] != null)
          ? ShiftValidationHelper.canonicalShiftTitle(v['shift_title'])
          : 'Morning';
      final defaults = ShiftValidationHelper.defaultTimesForShift(altTitle);
      shifts.add({
        'title': altTitle,
        'from_time': rowFromTime ?? defaults['from_time']!,
        'to_time': rowToTime ?? defaults['to_time']!,
      });
    }

    if (shifts.isEmpty) {
      return {
        'eligible': false,
        'reason': 'Not scheduled for $todayDayName',
        'shifts': <Map<String, String>>[],
      };
    }

    return {'eligible': true, 'reason': null, 'shifts': shifts};
  }

  static Map<String, dynamic> evaluateProximityAndNotify(
    Database db, {
    required int providerUserId,
    required double lat,
    required double lon,
    bool trackGeofenceState = false,
  }) {
    final snap = AppClockHelper.getAppClockSnapshot(db);
    final todayPakistanDate = snap['app_date'] as String;
    final currentTimeStr = snap['app_time'] as String;
    final todayDayName = GeoHelper.getDayNameFromDateString(todayPakistanDate);
    final nowIso = AppClockHelper.getAppNowIso(db);

    final spOwnedRes = db.select(
      'SELECT provider_id FROM ServiceProviders WHERE user_id = ?;',
      [providerUserId],
    );
    final resolvedProviderIds = spOwnedRes
        .map((r) => r['provider_id'] as int)
        .where((id) => id > 0)
        .toList();
    final resolvedProviderIdSet = resolvedProviderIds.toSet();

    final extraOrClauses = <String>[
      'sp.user_id = ?',
      'sr.provider_id = ?',
      "sr.selected_days LIKE ?",
      "sr.selected_days LIKE ?",
    ];
    final args = <Object?>[
      providerUserId,
      providerUserId,
      '%"actual_provider_id":$providerUserId%',
      '%"alternative_user_id":$providerUserId%',
    ];

    if (resolvedProviderIds.isNotEmpty) {
      final ph = List.filled(resolvedProviderIds.length, '?').join(',');
      extraOrClauses.add('sr.provider_id IN ($ph)');
      args.addAll(resolvedProviderIds);
      for (final id in resolvedProviderIds) {
        extraOrClauses.add('sr.selected_days LIKE ?');
        args.add('%"actual_provider_id":$id%');
        extraOrClauses.add('sr.selected_days LIKE ?');
        args.add('%"alternative_user_id":$id%');
      }
    }

    final rows = db.select(
      '''
      SELECT DISTINCT
        sr.request_id, sr.resident_id, sr.provider_id AS sr_provider_id,
        sr.selected_days, substr(sr.start_date, 1, 10) AS start_date,
        substr(sr.from_time, 1, 5) AS from_time, substr(sr.to_time, 1, 5) AS to_time,
        sp.provider_id AS resolved_sp_provider_id, sp.user_id AS provider_user_id,
        u_res.user_name AS resident_name, u_prov.user_name AS provider_name,
        COALESCE(sub.service_name, u_prov.service_name, 'Service') AS service_name,
        sub.name AS subservice_name,
        la.latitude AS res_latitude, la.longitude AS res_longitude
      FROM ServiceRequests sr
      LEFT JOIN ServiceProviders sp ON sp.provider_id = (
        SELECT sp2.provider_id FROM ServiceProviders sp2
        WHERE sp2.provider_id = sr.provider_id
           OR (sp2.user_id = sr.provider_id AND sp2.subservice_id = sr.sub_service_id)
           OR sp2.user_id = sr.provider_id
        ORDER BY CASE
          WHEN sp2.provider_id = sr.provider_id THEN 0
          WHEN sp2.user_id = sr.provider_id AND sp2.subservice_id = sr.sub_service_id THEN 1
          ELSE 2 END, sp2.is_active DESC, sp2.provider_id DESC
        LIMIT 1
      )
      INNER JOIN Users u_prov ON COALESCE(sp.user_id, ?) = u_prov.user_id
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN SubService sub ON sr.sub_service_id = sub.Id
      INNER JOIN Addresses la ON la.address_id = (
        SELECT a2.address_id FROM Addresses a2
        WHERE a2.user_id = sr.resident_id
          AND a2.latitude IS NOT NULL AND a2.longitude IS NOT NULL
        ORDER BY a2.address_id DESC LIMIT 1
      )
      WHERE UPPER(sr.status) IN ('ACCEPTED', 'IN PROGRESS')
        AND (${extraOrClauses.join(' OR ')});
      ''',
      [providerUserId, ...args],
    );

    final spIds = rows
        .map((r) => r['resolved_sp_provider_id'] as int?)
        .whereType<int>()
        .toList();
    final offeredShiftsMap =
        ShiftValidationHelper.fetchProviderOfferedShiftsMap(db, spIds);

    final proximityResults = <Map<String, dynamic>>[];
    final geofenceEvents = <Map<String, dynamic>>[];

    for (final rawRow in rows) {
      final resRow = Map<String, dynamic>.from(rawRow);
      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(resRow['selected_days']);
      final scheduleEval = resolveTodayShiftWindowsForSubscription(
        row: resRow,
        parsed: parsed,
        providerUserId: providerUserId,
        resolvedProviderIdSet: resolvedProviderIdSet,
        offeredShiftsMap: offeredShiftsMap,
        todayDateStr: todayPakistanDate,
        todayDayName: todayDayName,
      );

      if (scheduleEval['eligible'] != true) {
        proximityResults.add({
          'resident_id': resRow['resident_id'],
          'resident_name': resRow['resident_name'],
          'request_id': resRow['request_id'],
          'distance_meters': null,
          'notified': false,
          'reason': scheduleEval['reason'],
        });
        continue;
      }

      final shifts = scheduleEval['shifts'] as List<Map<String, String>>;
      Map<String, String>? activeShift;
      for (final s in shifts) {
        if (GeoHelper.isCurrentTimeInWindow(
            currentTimeStr, s['from_time'], s['to_time'])) {
          activeShift = s;
          break;
        }
      }
      if (activeShift == null) {
        proximityResults.add({
          'resident_id': resRow['resident_id'],
          'resident_name': resRow['resident_name'],
          'request_id': resRow['request_id'],
          'distance_meters': null,
          'notified': false,
          'reason': 'Outside scheduled shift window ($currentTimeStr)',
        });
        continue;
      }

      final oosCheck = db.select(
        '''
        SELECT availability_id FROM ResidentOutOfStation
        WHERE resident_id = ? AND ? BETWEEN start_date AND end_date AND UPPER(status) = 'ACTIVE'
        LIMIT 1;
        ''',
        [resRow['resident_id'], todayPakistanDate],
      );
      if (oosCheck.isNotEmpty) {
        proximityResults.add({
          'resident_id': resRow['resident_id'],
          'resident_name': resRow['resident_name'],
          'request_id': resRow['request_id'],
          'distance_meters': null,
          'notified': false,
          'reason': 'Resident out of station',
        });
        continue;
      }

      final skipCheck = db.select(
        '''
        SELECT skip_request_id FROM ResidentGarbageSkipRequests
        WHERE resident_id = ? AND service_request_id = ? AND service_date = ? AND UPPER(status) = 'ACTIVE'
        LIMIT 1;
        ''',
        [resRow['resident_id'], resRow['request_id'], todayPakistanDate],
      );
      if (skipCheck.isNotEmpty) {
        proximityResults.add({
          'resident_id': resRow['resident_id'],
          'resident_name': resRow['resident_name'],
          'request_id': resRow['request_id'],
          'distance_meters': null,
          'notified': false,
          'reason': 'Delivery skipped by resident',
        });
        continue;
      }

      final tempPauseCheck = db.select(
        '''
        SELECT pause_id FROM TemporaryServicePauses
        WHERE request_id = ? AND status = 'Active' AND ? BETWEEN from_date AND to_date
        LIMIT 1;
        ''',
        [resRow['request_id'], todayPakistanDate],
      );
      if (tempPauseCheck.isNotEmpty) {
        proximityResults.add({
          'resident_id': resRow['resident_id'],
          'resident_name': resRow['resident_name'],
          'request_id': resRow['request_id'],
          'distance_meters': null,
          'notified': false,
          'reason': 'Service temporarily paused',
        });
        continue;
      }

      final altProxInfo = AlternateAssignmentHelper.resolveAlternateAssignmentForDate(
        parsed,
        todayPakistanDate,
        resRow['resident_id'] as int?,
        resRow['provider_user_id'] as int?,
      );
      int? proxRecipientUserId = resRow['resident_id'] as int?;
      if (altProxInfo.hasAlternateRecipient &&
          altProxInfo.alternateRecipientUserId != null) {
        proxRecipientUserId = altProxInfo.alternateRecipientUserId;
      } else if (altProxInfo.isResidentSharedAway &&
          altProxInfo.alternateProviderUserId == providerUserId) {
        proxRecipientUserId = null;
      }

      final distMeters = GeoHelper.calculateDistanceMeters(
        lat,
        lon,
        resRow['res_latitude'],
        resRow['res_longitude'],
      );
      if (distMeters == null) continue;

      Map<String, dynamic>? prevState;
      var wasInside = false;
      if (trackGeofenceState) {
        final stateQuery = db.select(
          '''
          SELECT is_inside, last_distance_meters, last_transition_time
          FROM ProviderGeofenceState
          WHERE provider_user_id = ? AND resident_user_id = ? AND request_id = ? AND service_date = ?;
          ''',
          [providerUserId, resRow['resident_id'], resRow['request_id'], todayPakistanDate],
        );
        if (stateQuery.isNotEmpty) {
          prevState = Map<String, dynamic>.from(stateQuery.first);
          wasInside = prevState['is_inside'] == 1 || prevState['is_inside'] == true;
        }
      }

      if (distMeters <= nearRadiusMeters) {
        if (trackGeofenceState && (prevState == null || !wasInside)) {
          db.execute(
            '''
            INSERT INTO ProviderGeofenceState (
              provider_user_id, resident_user_id, request_id, service_date,
              is_inside, last_distance_meters, last_transition_time, created_at, updated_at
            ) VALUES (?, ?, ?, ?, 1, ?, ?, ?, ?)
            ON CONFLICT (provider_user_id, resident_user_id, request_id, service_date)
            DO UPDATE SET
              is_inside = 1, last_distance_meters = excluded.last_distance_meters,
              last_transition_time = excluded.last_transition_time, updated_at = excluded.updated_at;
            ''',
            [
              providerUserId,
              resRow['resident_id'],
              resRow['request_id'],
              todayPakistanDate,
              distMeters,
              nowIso,
              nowIso,
              nowIso,
            ],
          );
        } else if (trackGeofenceState && prevState != null) {
          db.execute(
            '''
            UPDATE ProviderGeofenceState
            SET last_distance_meters = ?, updated_at = ?
            WHERE provider_user_id = ? AND resident_user_id = ? AND request_id = ? AND service_date = ?;
            ''',
            [
              distMeters,
              nowIso,
              providerUserId,
              resRow['resident_id'],
              resRow['request_id'],
              todayPakistanDate,
            ],
          );
        }

        if (proxRecipientUserId != null) {
          final dupNear = db.select(
            '''
            SELECT notification_id FROM Notifications
            WHERE user_id = ? AND sender_user_id = ? AND request_id = ? AND service_date = ?
              AND notification_type IN ('ProviderNear', 'ServiceNear')
            LIMIT 1;
            ''',
            [proxRecipientUserId, providerUserId, resRow['request_id'], todayPakistanDate],
          );
          if (dupNear.isEmpty) {
            db.execute(
              '''
              INSERT INTO Notifications (
                user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
              ) VALUES (?, ?, 'ProviderNear', 'Service Is Near', ?, 0, ?, ?, ?);
              ''',
              [
                proxRecipientUserId,
                resRow['request_id'],
                'Your service provider is near your location. Currently $distMeters meters away.',
                nowIso,
                todayPakistanDate,
                providerUserId,
              ],
            );
            proximityResults.add({
              'resident_id': proxRecipientUserId,
              'resident_name': resRow['resident_name'],
              'request_id': resRow['request_id'],
              'shift': activeShift['title'],
              'distance_meters': distMeters,
              'notified': true,
            });
            geofenceEvents.add({
              'event': 'ENTER',
              'resident_id': proxRecipientUserId,
              'resident_name': resRow['resident_name'],
              'request_id': resRow['request_id'],
              'shift': activeShift['title'],
              'distance_meters': distMeters,
              'notification_type': 'ProviderNear',
            });
          } else {
            proximityResults.add({
              'resident_id': proxRecipientUserId,
              'resident_name': resRow['resident_name'],
              'request_id': resRow['request_id'],
              'shift': activeShift['title'],
              'distance_meters': distMeters,
              'notified': false,
              'reason': "Already notified for today's delivery",
            });
          }
        }
      } else if (trackGeofenceState && distMeters > exitRadiusMeters && wasInside) {
        db.execute(
          '''
          UPDATE ProviderGeofenceState
          SET is_inside = 0, last_distance_meters = ?, last_transition_time = ?, updated_at = ?
          WHERE provider_user_id = ? AND resident_user_id = ? AND request_id = ? AND service_date = ?;
          ''',
          [
            distMeters,
            nowIso,
            nowIso,
            providerUserId,
            resRow['resident_id'],
            resRow['request_id'],
            todayPakistanDate,
          ],
        );

        if (proxRecipientUserId != null) {
          final dupLeft = db.select(
            '''
            SELECT notification_id FROM Notifications
            WHERE user_id = ? AND sender_user_id = ? AND request_id = ? AND service_date = ?
              AND notification_type = 'ProviderLeft'
            LIMIT 1;
            ''',
            [proxRecipientUserId, providerUserId, resRow['request_id'], todayPakistanDate],
          );
          if (dupLeft.isEmpty) {
            db.execute(
              '''
              INSERT INTO Notifications (
                user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
              ) VALUES (?, ?, 'ProviderLeft', ?, ?, 0, ?, ?, ?);
              ''',
              [
                proxRecipientUserId,
                resRow['request_id'],
                'Provider Left (${resRow['service_name']})',
                'Your ${resRow['service_name']} provider (${resRow['provider_name']}) has left your delivery area (currently ${distMeters}m away).',
                nowIso,
                todayPakistanDate,
                providerUserId,
              ],
            );
          }
        }

        geofenceEvents.add({
          'event': 'EXIT',
          'resident_id': resRow['resident_id'],
          'resident_name': resRow['resident_name'],
          'request_id': resRow['request_id'],
          'distance_meters': distMeters,
          'notification_type': 'ProviderLeft',
        });
      } else {
        if (trackGeofenceState) {
          if (prevState != null) {
            db.execute(
              '''
              UPDATE ProviderGeofenceState
              SET last_distance_meters = ?, updated_at = ?
              WHERE provider_user_id = ? AND resident_user_id = ? AND request_id = ? AND service_date = ?;
              ''',
              [
                distMeters,
                nowIso,
                providerUserId,
                resRow['resident_id'],
                resRow['request_id'],
                todayPakistanDate,
              ],
            );
          } else if (distMeters > nearRadiusMeters) {
            db.execute(
              '''
              INSERT INTO ProviderGeofenceState (
                provider_user_id, resident_user_id, request_id, service_date,
                is_inside, last_distance_meters, last_transition_time, created_at, updated_at
              ) VALUES (?, ?, ?, ?, 0, ?, ?, ?, ?);
              ''',
              [
                providerUserId,
                resRow['resident_id'],
                resRow['request_id'],
                todayPakistanDate,
                distMeters,
                nowIso,
                nowIso,
                nowIso,
              ],
            );
          }
        }

        proximityResults.add({
          'resident_id': resRow['resident_id'],
          'resident_name': resRow['resident_name'],
          'request_id': resRow['request_id'],
          'distance_meters': distMeters,
          'notified': false,
          'reason': 'Outside ${nearRadiusMeters}m threshold',
        });
      }
    }

    return {'proximityResults': proximityResults, 'geofenceEvents': geofenceEvents};
  }
}
