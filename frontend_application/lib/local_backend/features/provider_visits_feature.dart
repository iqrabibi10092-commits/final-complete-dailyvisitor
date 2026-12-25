import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../db_manager.dart';
import '../features/alternative_products_feature.dart';
import '../features/attendance_tracking_feature.dart';
import '../features/provider_services_feature.dart';
import '../helpers/app_helpers.dart';
import '../helpers/date_and_sharing_helpers.dart';
import '../helpers/schedule_helpers.dart';

class ProviderVisitsHandler {
  static int _resolveProviderUserId(Database db, int idOrProviderId) {
    final userRes = db.select(
      "SELECT user_id FROM Users WHERE user_id = ? AND UPPER(role) = 'PROVIDER' LIMIT 1;",
      [idOrProviderId],
    );
    if (userRes.isNotEmpty) return idOrProviderId;
    final sp = db.select(
      'SELECT user_id FROM ServiceProviders WHERE provider_id = ? LIMIT 1;',
      [idOrProviderId],
    );
    if (sp.isNotEmpty) return sp.first['user_id'] as int;
    return idOrProviderId;
  }

  static Set<int> _getProviderOfferingIds(Database db, int providerUserId) {
    final rows = db.select(
      'SELECT provider_id FROM ServiceProviders WHERE user_id = ?;',
      [providerUserId],
    );
    return {
      providerUserId,
      ...rows.map((r) => r['provider_id'] as int),
    };
  }

  static List<Map<String, dynamic>> _buildVisitsForDate(
    Database db, {
    required int providerUserId,
    required String targetDateStr,
  }) {
    ProviderHandler.finalizeDueScheduledEndings(db);
    final offeringIds = _getProviderOfferingIds(db, providerUserId);
    final provCoordsRows = db.select(
      '''
      SELECT latitude, longitude
      FROM Addresses
      WHERE user_id = ? AND latitude IS NOT NULL AND longitude IS NOT NULL
      ORDER BY address_id DESC
      LIMIT 1;
      ''',
      [providerUserId],
    );
    final provLat = provCoordsRows.isNotEmpty
        ? (provCoordsRows.first['latitude'] as num?)?.toDouble()
        : null;
    final provLon = provCoordsRows.isNotEmpty
        ? (provCoordsRows.first['longitude'] as num?)?.toDouble()
        : null;
    final todayStr = AppClockHelper.getAppDateStr(db);
    final nowTimeStr = AppClockHelper.getAppTimeString(db);

    final rows = db.select(
      '''
      SELECT
        sr.request_id,
        sr.resident_id,
        sr.provider_id,
        sr.sub_service_id,
        sr.status AS request_status,
        substr(sr.start_date, 1, 10) AS start_date,
        substr(sr.from_time, 1, 5) AS sr_from_time,
        substr(sr.to_time, 1, 5) AS sr_to_time,
        sr.selected_days,
        sr.service_price,
        sr.price_unit,
        u_res.user_name AS resident_name,
        u_res.contact_no AS resident_phone,
        a_res.title AS resident_house_name,
        a_res.area AS resident_area,
        a_res.city AS resident_city,
        a_res.latitude AS resident_lat,
        a_res.longitude AS resident_lon,
        u_res.user_image AS resident_image,
        s.name AS sub_service_name,
        s.service_name,
        s.unit,
        sp.provider_id AS sp_provider_id,
        sp.user_id AS sp_user_id,
        sp.unit_price AS sp_unit_price
      FROM ServiceRequests sr
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN Addresses a_res ON a_res.address_id = (
        SELECT a2.address_id FROM Addresses a2
        WHERE a2.user_id = u_res.user_id
        ORDER BY a2.address_id DESC
        LIMIT 1
      )
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN ServiceProviders sp ON sp.provider_id = (
        SELECT sp2.provider_id FROM ServiceProviders sp2
        WHERE sp2.provider_id = sr.provider_id
           OR (sp2.user_id = sr.provider_id AND sp2.subservice_id = sr.sub_service_id)
        ORDER BY CASE WHEN sp2.provider_id = sr.provider_id THEN 0 ELSE 1 END,
                 sp2.is_active DESC, sp2.provider_id DESC
        LIMIT 1
      )
      WHERE UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE')
      ORDER BY sr.request_id DESC;
      ''',
    );

    final dayName = ExtraDatesHelper.getDayNameFromYmd(targetDateStr);
    final visits = <Map<String, dynamic>>[];
    final seenRequestIds = <int>{};

    for (final raw in rows) {
      final row = Map<String, dynamic>.from(raw);
      final reqId = row['request_id'] as int;
      if (!seenRequestIds.add(reqId)) continue;
      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
      final srProviderId = row['provider_id'] as int?;
      final spUserId = row['sp_user_id'] as int?;

      final isOriginal = (spUserId == providerUserId) ||
          (srProviderId != null && offeringIds.contains(srProviderId));

      final visitStatuses = parsed['visit_statuses'] is Map
          ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
          : <String, dynamic>{};
      final v = visitStatuses[targetDateStr] is Map
          ? Map<String, dynamic>.from(visitStatuses[targetDateStr] as Map)
          : null;

      bool isAssignedAlt = false;
      if (!isOriginal && v != null) {
        final altUserId = int.tryParse(
          (v['alternative_user_id'] ?? v['actual_provider_id'] ?? '').toString(),
        );
        if (altUserId != null && offeringIds.contains(altUserId)) {
          if (v['status'] != 'Alternative Proposed' &&
              v['status'] != 'Alternative Rejected') {
            isAssignedAlt = true;
          }
        }
      }

      if (!isOriginal && !isAssignedAlt) continue;
      final altInfo = AlternateAssignmentHelper.resolveAlternateAssignmentForDate(
        parsed,
        targetDateStr,
        row['resident_id'] as int?,
        spUserId,
      );
      if (isOriginal &&
          !isAssignedAlt &&
          altInfo.isProviderSubstituted &&
          altInfo.alternateProviderUserId != providerUserId) {
        continue;
      }

      final startDate = JsonScheduleHelper.formatSqlDate(row['start_date']);
      if (startDate != null && startDate.compareTo(targetDateStr) > 0) continue;

      final cancelled = parsed['cancelled_dates'];
      if (cancelled is List && cancelled.contains(targetDateStr)) continue;

      final lifecycleInfo = JsonScheduleHelper.getLifecycleInfo(parsed);
      if (lifecycleInfo.isEnded) continue;
      if (!altInfo.hasAlternateRecipient &&
          JsonScheduleHelper.shouldSkipDeliveryForLifecycle(parsed, targetDateStr, v)) {
        continue;
      }

      if (OneTimeSubscriptionHelper.isOneTimeSubscription(parsed)) {
        final oneTimeDate =
            OneTimeSubscriptionHelper.getOneTimeScheduledDate(parsed, startDate);
        if (oneTimeDate != null && oneTimeDate != targetDateStr) continue;
      }

      // Check scheduled match for targetDateStr
      var matchedShifts = <Map<String, dynamic>>[];
      dynamic dayQuantity;
      var scheduledForDate = false;

      if ((parsed['request_kind'] ?? '').toString() == 'Extra' &&
          parsed['selected_dates'] is List) {
        final normalizedExtras = ExtraDatesHelper.normalizeExtraDates(
          parsed['selected_dates'],
          row['request_status']?.toString() ?? 'Pending',
        );
        final ed = normalizedExtras.where((e) => e['date'] == targetDateStr).firstOrNull;
        if (ed != null) {
          scheduledForDate = true;
          dayQuantity = ed['quantity'];
          if (ed['shifts'] is List) {
            matchedShifts = (ed['shifts'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList();
          }
        }
      } else if (parsed['days'] is List && (parsed['days'] as List).isNotEmpty) {
        final targetDayLower = dayName.toLowerCase();
        for (final d in parsed['days'] as List) {
          if (d is String) {
            final titleLower = d.trim().toLowerCase();
            if (titleLower == targetDayLower ||
                titleLower == 'every day' ||
                titleLower == 'everyday' ||
                titleLower == 'all days') {
              scheduledForDate = true;
              break;
            }
          } else if (d is Map) {
            final titleLower =
                (d['day_title'] ?? d['day'] ?? d['name'] ?? '')
                    .toString()
                    .trim()
                    .toLowerCase();
            if (titleLower == targetDayLower ||
                titleLower == 'every day' ||
                titleLower == 'everyday' ||
                titleLower == 'all days') {
              scheduledForDate = true;
              dayQuantity = d['quantity'];
              if (d['shifts'] is List) {
                matchedShifts = (d['shifts'] as List)
                    .whereType<Map>()
                    .map((m) => Map<String, dynamic>.from(m))
                    .toList();
              }
              break;
            }
          }
        }
      }

      if (!scheduledForDate &&
          (parsed['repeat_type'] ?? '').toString().trim().toLowerCase() ==
              'daily') {
        scheduledForDate = true;
      }

      if (!scheduledForDate &&
          parsed['selected_dates'] is List &&
          (parsed['selected_dates'] as List).isNotEmpty) {
        for (final sd in parsed['selected_dates'] as List) {
          final sdStr = sd is Map
              ? JsonScheduleHelper.formatSqlDate(sd['date'])
              : JsonScheduleHelper.formatSqlDate(sd);
          if (sdStr == targetDateStr) {
            scheduledForDate = true;
            if (sd is Map) {
              dayQuantity ??= sd['quantity'];
              if (matchedShifts.isEmpty && sd['shifts'] is List) {
                matchedShifts = (sd['shifts'] as List)
                    .whereType<Map>()
                    .map((m) => Map<String, dynamic>.from(m))
                    .toList();
              }
            }
            break;
          }
        }
      }

      if (!scheduledForDate && !isAssignedAlt && !altInfo.hasAlternateRecipient) {
        continue;
      }
      if (isAssignedAlt && v != null) {
        if (dayQuantity == null && v['quantity'] != null) {
          dayQuantity = v['quantity'];
        }
        if (matchedShifts.isEmpty &&
            v['shift_title'] != null &&
            v['shift_title'].toString().trim().isNotEmpty) {
          matchedShifts = [
            {
              'title': v['shift_title'].toString().trim(),
              'from_time': row['sr_from_time'] ?? '',
              'to_time': row['sr_to_time'] ?? '',
            }
          ];
        }
      }

      final attRows = db.select(
        '''
        SELECT attendance_id, attendance_status, provider_confirmed_at, resident_confirmed_at,
               confirmation_deadline, dispute_reason, payment_id
        FROM DeliveryAttendances
        WHERE request_id = ? AND substr(delivery_date, 1, 10) = ?
        LIMIT 1;
        ''',
        [row['request_id'], targetDateStr],
      );
      final att = attRows.isNotEmpty ? Map<String, dynamic>.from(attRows.first) : null;

      final firstShift = matchedShifts.isNotEmpty ? matchedShifts.first : null;
      var shiftTitle = (firstShift?['title'] ?? firstShift?['shift'] ?? '').toString().trim();
      var rawAvailStart = (parsed['availability_start_time'] ?? '').toString().trim();
      var rawAvailEnd = (parsed['availability_end_time'] ?? '').toString().trim();
      final rawSrFrom = (row['sr_from_time'] ?? '').toString().trim();
      final rawSrTo = (row['sr_to_time'] ?? '').toString().trim();
      var rawShiftFrom = (firstShift?['from_time'] ?? '').toString().trim();
      var rawShiftTo = (firstShift?['to_time'] ?? '').toString().trim();

      // Ordinary Extra requests linked to a parent Regular subscription follow
      // the parent's selected delivery window for targetDateStr rather than the
      // provider's broader shift window. Does NOT rewrite historical DB rows.
      final parentReqIdVal = int.tryParse((parsed['parent_request_id'] ?? '').toString());
      if ((parsed['request_kind'] ?? '').toString() == 'Extra' &&
          parentReqIdVal != null &&
          parentReqIdVal > 0) {
        final parentRows = db.select(
          '''
          SELECT selected_days, from_time, to_time
          FROM ServiceRequests
          WHERE request_id = ?
          LIMIT 1;
          ''',
          [parentReqIdVal],
        );
        if (parentRows.isNotEmpty) {
          final pRow = parentRows.first;
          final pParsed = JsonScheduleHelper.parseSelectedDaysSafe(pRow['selected_days']);
          final pAvailStart = (pParsed['availability_start_time'] ?? '').toString().trim();
          final pAvailEnd = (pParsed['availability_end_time'] ?? '').toString().trim();
          final pFromCol = (pRow['from_time'] ?? '').toString().trim();
          final pToCol = (pRow['to_time'] ?? '').toString().trim();
          if (pAvailStart.isNotEmpty && pAvailEnd.isNotEmpty) {
            rawAvailStart = pAvailStart;
            rawAvailEnd = pAvailEnd;
          } else if (pFromCol.isNotEmpty && pToCol.isNotEmpty) {
            rawAvailStart = pFromCol;
            rawAvailEnd = pToCol;
          }
          if (pParsed['days'] is List) {
            final targetDayLower = dayName.toLowerCase();
            for (final pd in pParsed['days'] as List) {
              if (pd is! Map) continue;
              final pdName = (pd['day_title'] ?? pd['day'] ?? pd['name'] ?? '')
                  .toString()
                  .trim()
                  .toLowerCase();
              if (pdName == targetDayLower || pdName == 'every day' || pdName == 'all days') {
                final pdShifts = pd['shifts'];
                if (pdShifts is List && pdShifts.isNotEmpty && pdShifts.first is Map) {
                  final psh = pdShifts.first as Map;
                  final pTitle = (psh['title'] ?? psh['shift'] ?? '').toString().trim();
                  if (pTitle.isNotEmpty) shiftTitle = pTitle;
                  if (rawAvailStart.isEmpty && (psh['from_time'] ?? '').toString().trim().isNotEmpty) {
                    rawShiftFrom = psh['from_time'].toString().trim();
                  }
                  if (rawAvailEnd.isEmpty && (psh['to_time'] ?? '').toString().trim().isNotEmpty) {
                    rawShiftTo = psh['to_time'].toString().trim();
                  }
                }
                break;
              }
            }
          }
        }
      }

      String trimHhMm(String t) => t.length >= 5 ? t.substring(0, 5) : t;
      final visitFromTime = trimHhMm(
        rawAvailStart.isNotEmpty
            ? rawAvailStart
            : (rawSrFrom.isNotEmpty ? rawSrFrom : rawShiftFrom),
      );
      final visitToTime = trimHhMm(
        rawAvailEnd.isNotEmpty
            ? rawAvailEnd
            : (rawSrTo.isNotEmpty ? rawSrTo : rawShiftTo),
      );

      var effectiveHouseName = (row['resident_house_name'] ?? '').toString().trim();
      var effectiveArea = (row['resident_area'] ?? '').toString().trim();
      var effectiveCity = (row['resident_city'] ?? '').toString().trim();
      var fullAddress = [effectiveHouseName, effectiveArea, effectiveCity]
          .where((s) => s.isNotEmpty)
          .join(', ');
      var resLat = (row['resident_lat'] as num?)?.toDouble();
      var resLon = (row['resident_lon'] as num?)?.toDouble();
      var effectiveShiftTitle = shiftTitle;
      var effectiveQty = dayQuantity;
      String? deliverToName;
      int? deliverToUserId;
      String? sharedNote;

      if (altInfo.hasAlternateRecipient && altInfo.alternateRecipientUserId != null) {
        deliverToUserId = altInfo.alternateRecipientUserId;
        deliverToName = altInfo.alternateRecipientName;
        // Reset location to R2's saved address/coords (never fall back to R1's private coords)
        effectiveHouseName = '';
        effectiveArea = '';
        effectiveCity = '';
        fullAddress = '';
        resLat = null;
        resLon = null;

        final r2Rows = db.select(
          '''
          SELECT u.user_name, a.title, a.area, a.city, a.latitude, a.longitude
          FROM Users u
          LEFT JOIN Addresses a ON a.address_id = (
            SELECT a2.address_id FROM Addresses a2
            WHERE a2.user_id = u.user_id
            ORDER BY CASE WHEN a2.latitude IS NOT NULL AND a2.longitude IS NOT NULL THEN 0 ELSE 1 END,
                     a2.address_id DESC
            LIMIT 1
          )
          WHERE u.user_id = ?
          LIMIT 1;
          ''',
          [deliverToUserId],
        );
        if (r2Rows.isNotEmpty) {
          final r2 = r2Rows.first;
          if ((deliverToName ?? '').trim().isEmpty && r2['user_name'] != null) {
            deliverToName = r2['user_name'].toString().trim();
          }
          effectiveHouseName = (r2['title'] ?? '').toString().trim();
          effectiveArea = (r2['area'] ?? '').toString().trim();
          effectiveCity = (r2['city'] ?? '').toString().trim();
          fullAddress = [effectiveHouseName, effectiveArea, effectiveCity]
              .where((s) => s.isNotEmpty)
              .join(', ');
          resLat = (r2['latitude'] as num?)?.toDouble();
          resLon = (r2['longitude'] as num?)?.toDouble();
        }
        if (fullAddress.isEmpty &&
            (altInfo.alternateDeliveryAddress ?? '').trim().isNotEmpty) {
          fullAddress = altInfo.alternateDeliveryAddress!.trim();
        }

        // Read confirmed quantity, shift, and optional note from shared_arrangements
        final sharedMap = parsed['shared_arrangements'];
        if (sharedMap is Map && altInfo.arrangementId != null) {
          final arrEntry = sharedMap[altInfo.arrangementId.toString()];
          if (arrEntry is Map) {
            if (arrEntry['quantity'] != null &&
                arrEntry['quantity'].toString().trim().isNotEmpty) {
              effectiveQty = arrEntry['quantity'].toString().trim();
            }
            if (arrEntry['shift_title'] != null &&
                arrEntry['shift_title'].toString().trim().isNotEmpty) {
              effectiveShiftTitle = arrEntry['shift_title'].toString().trim();
            }
            if (arrEntry['instructions'] != null &&
                arrEntry['instructions'].toString().trim().isNotEmpty) {
              sharedNote = arrEntry['instructions'].toString().trim();
            }
          }
        }
      }

      final hasCoords = resLat != null && resLon != null;
      final distanceKm = (provLat != null && provLon != null && hasCoords)
          ? GeoHelper.calculateDistanceKm(provLat, provLon, resLat, resLon)
          : null;
      final distanceDisplay = distanceKm != null
          ? '${distanceKm.toStringAsFixed(1)} km away'
          : (hasCoords
              ? 'Coordinates available'
              : 'Delivery address not configured by resident');

      final rawVisitStatus = (v?['status'] ?? 'Pending').toString().trim();
      final visitStatus = (altInfo.hasAlternateRecipient && rawVisitStatus == 'Paused')
          ? 'Pending'
          : (rawVisitStatus.isEmpty ? 'Pending' : rawVisitStatus);
      final attStatus = (att?['attendance_status'] ?? '').toString().trim();
      final isAttConfirmed =
          attStatus == 'Confirmed' || attStatus == 'Auto-confirmed';
      final isAttAwaitingResident = attStatus == 'Awaiting Resident';
      final isAttDisputed = attStatus == 'Disputed';
      final isInProgress = visitStatus == 'In Progress';
      final isStopped = visitStatus == 'Stopped';
      final isArrived = visitStatus == 'Arrived';
      final isCompleted = visitStatus == 'Completed' ||
          isAttConfirmed ||
          isAttAwaitingResident ||
          isAttDisputed;
      final isUnable = visitStatus == 'Unable';
      final isCancelled = visitStatus == 'Cancelled';

      int? toMin(String t) {
        final parts = t.split(':');
        if (parts.length < 2) return null;
        final h = int.tryParse(parts[0]);
        final m = int.tryParse(parts[1]);
        if (h == null || m == null) return null;
        return h * 60 + m;
      }

      var isOverdue = false;
      var isDueNow = false;
      var isUpcoming = false;
      if (!isInProgress && !isStopped && !isArrived && !isCompleted && !isUnable && !isCancelled) {
        if (targetDateStr.compareTo(todayStr) < 0) {
          isOverdue = true;
        } else if (targetDateStr == todayStr) {
          final nowMin = toMin(nowTimeStr);
          final startMin = toMin(visitFromTime);
          final endMin = toMin(visitToTime.isNotEmpty ? visitToTime : visitFromTime);
          if (nowMin != null && endMin != null && nowMin > endMin) {
            isOverdue = true;
          } else if (nowMin != null &&
              startMin != null &&
              endMin != null &&
              nowMin >= startMin &&
              nowMin <= endMin) {
            isDueNow = true;
            isUpcoming = true;
          } else {
            isUpcoming = true;
          }
        } else {
          isUpcoming = true;
        }
      }

      final effectiveDisplayStatus = isAttDisputed
          ? 'Disputed'
          : (isAttAwaitingResident
              ? 'Awaiting Resident'
              : (isCompleted
                  ? 'Completed'
                  : (isArrived
                      ? 'Arrived'
                      : (isStopped
                          ? 'Stopped'
                          : (isInProgress
                              ? 'In Progress'
                              : (isUnable
                                  ? 'Unable'
                                  : (isOverdue ? 'Overdue' : visitStatus)))))));

      final priorityGroup = (isArrived || isInProgress || isStopped)
          ? 0
          : (isOverdue
              ? 1
              : (isDueNow
                  ? 2
                  : (isUpcoming
                      ? 3
                      : (isCompleted ? 4 : 5))));
      final priorityReason = isArrived
          ? 'Provider has arrived at delivery location'
          : (isStopped
              ? 'Delivery temporarily stopped: ${(v?['reason'] ?? 'Hold')}'
              : (isInProgress
                  ? 'Delivery currently in progress'
                  : (isOverdue
                      ? 'Delivery window has passed'
                      : (isDueNow
                          ? 'Delivery due now'
                          : (isUnable
                              ? 'Marked unable: ${(v?['reason'] ?? 'Provider unavailable')}'
                              : (isCompleted ? 'Delivery completed' : 'Scheduled visit'))))));

      final unableReason = v?['reason']?.toString();
      final scheduledDaysList = (parsed['days'] is List)
          ? (parsed['days'] as List)
              .map((d) => d is Map
                  ? (d['day_title'] ?? d['day'] ?? '').toString().trim()
                  : d.toString().trim())
              .where((s) => s.isNotEmpty)
              .toList()
          : <String>[];

      final builtVisit = <String, dynamic>{
        'request_id': row['request_id'],
        'resident_id': row['resident_id'],
        'provider_id': row['provider_id'],
        'sub_service_id': row['sub_service_id'],
        'resident_name': row['resident_name'],
        'original_resident_id': row['resident_id'],
        'original_resident_name': row['resident_name'],
        'is_shared_delivery': altInfo.hasAlternateRecipient,
        if (deliverToUserId != null) 'deliver_to_user_id': deliverToUserId,
        if (deliverToName != null && deliverToName.isNotEmpty)
          'deliver_to_name': deliverToName,
        if (sharedNote != null) 'shared_note': sharedNote,
        'resident_phone': row['resident_phone'],
        'resident_address': fullAddress,
        'destination_address': fullAddress,
        'house_name': effectiveHouseName.isNotEmpty
            ? effectiveHouseName
            : (effectiveArea.isNotEmpty ? effectiveArea : 'Resident home'),
        if (effectiveArea.isNotEmpty) 'area': effectiveArea,
        if (effectiveCity.isNotEmpty) 'city': effectiveCity,
        'resident_lat': resLat,
        'resident_lon': resLon,
        'resident_latitude': resLat,
        'resident_longitude': resLon,
        if (resLat != null && resLon != null)
          'destination_coordinates': {
            'latitude': resLat,
            'longitude': resLon,
          },
        'resident_image': row['resident_image'],
        'sub_service_name': row['sub_service_name'],
        'service_name': row['service_name'],
        'service': row['sub_service_name'] ?? row['service_name'] ?? 'Service',
        'unit': row['unit'],
        'service_price': row['service_price'] ?? row['sp_unit_price'],
        'price_unit': row['price_unit'] ?? row['unit'],
        'delivery_date': targetDateStr,
        'service_date': targetDateStr,
        'day_title': dayName,
        'scheduled_days': scheduledDaysList,
        'request_kind': (parsed['request_kind'] ?? 'Regular').toString(),
        'extra_details': parsed['extra_details']?.toString(),
        'quantity': effectiveQty ?? 1,
        'time': visitFromTime,
        'start_time': visitFromTime,
        'from_time': visitFromTime,
        'to_time': visitToTime,
        'end_time': visitToTime,
        'availability_start_time': visitFromTime,
        'availability_end_time': visitToTime,
        if (effectiveShiftTitle.isNotEmpty) 'shift': effectiveShiftTitle,
        'shifts': matchedShifts,
        'visit_status': visitStatus,
        'status': effectiveDisplayStatus,
        'reason': unableReason,
        'is_in_progress': isInProgress,
        'is_stopped': isStopped,
        'is_arrived': isArrived,
        'is_due_now': isDueNow,
        'is_upcoming': isUpcoming,
        'is_overdue': isOverdue,
        'is_completed': isCompleted,
        'is_unable': isUnable,
        'is_alternative_provider': isAssignedAlt,
        'is_original_provider': isOriginal,
        'is_location_configured': hasCoords || fullAddress.isNotEmpty,
        'distance_km': distanceKm,
        'distance_display': distanceDisplay,
        'priority_group': priorityGroup,
        'priority_reason': priorityReason,
        'attendance_status': att?['attendance_status'] ??
            v?['attendance_status'] ??
            (isCompleted ? 'Awaiting Resident' : 'Scheduled'),
        'attendance_id': att?['attendance_id'],
        'my_rating': () {
          final attId = att?['attendance_id'];
          if (attId == null) return null;
          final rRows = db.select(
            '''
            SELECT dr.rating_id, dr.attendance_id, dr.request_id, dr.rater_user_id,
                   dr.ratee_user_id, dr.rater_role,
                   da.service_name, substr(da.delivery_date, 1, 10) AS delivery_date,
                   dr.stars, dr.comment, dr.created_at, dr.updated_at
            FROM DeliveryRatings dr
            LEFT JOIN DeliveryAttendances da ON dr.attendance_id = da.attendance_id
            WHERE dr.attendance_id = ? AND dr.rater_user_id = ?
            LIMIT 1;
            ''',
            [attId, providerUserId],
          );
          return rRows.isNotEmpty ? Map<String, dynamic>.from(rRows.first) : null;
        }(),
        'is_delayed': v?['is_delayed'] == true,
        'delay_minutes': v?['delay_minutes'],
        'provider_confirmed': att?['provider_confirmed_at'] != null || isCompleted,
        'resident_confirmed': att?['resident_confirmed_at'] != null,
        'confirmation_deadline': att?['confirmation_deadline'],
        'dispute_reason': att?['dispute_reason'],
        'arrived_at': v?['arrived_at'],
        'resident_message': () {
          final vmRows = db.select(
            '''
            SELECT message_text FROM VisitMessages
            WHERE request_id = ? AND substr(service_date, 1, 10) = ? AND sender_id = ?
            ORDER BY message_id DESC
            LIMIT 1;
            ''',
            [reqId, targetDateStr, row['resident_id']],
          );
          return vmRows.isNotEmpty ? vmRows.first['message_text']?.toString() : null;
        }(),
        'is_alternative': isAssignedAlt,
        'alternative_product': AlternativeProductsHandler.getSuggestionForDelivery(
          db,
          reqId,
          targetDateStr,
        ),
        'alternative_info': v != null &&
                (v['proposed_provider_id'] != null ||
                    v['alternative_user_id'] != null ||
                    v['actual_provider_id'] != null)
            ? {
                'status': v['status'],
                'proposed_provider_id': v['proposed_provider_id'],
                'alternative_user_id': v['alternative_user_id'],
                'actual_provider_id': v['actual_provider_id'],
              }
            : null,
      };

      final splitRecipientsForDate =
          AlternateAssignmentHelper.resolveAllSplitRecipientsForDate(
        parsed,
        targetDateStr,
      );
      if (splitRecipientsForDate.isNotEmpty) {
        for (final spEntry in splitRecipientsForDate) {
          final spUid = int.tryParse(
            (spEntry['recipient_user_id'] ?? '').toString(),
          );
          if (spUid == null || spUid <= 0) continue;
          final spName = (spEntry['recipient_name'] ?? '').toString().trim();
          final spQty = (spEntry['quantity'] ?? '').toString().trim();
          final spAddrRaw = (spEntry['delivery_address'] ??
                  spEntry['recipient_address'] ??
                  '')
              .toString()
              .trim();
          final spAddrRows = db.select(
            '''
            SELECT title, area, city, latitude, longitude
            FROM Addresses
            WHERE user_id = ?
            ORDER BY CASE WHEN latitude IS NOT NULL AND longitude IS NOT NULL THEN 0 ELSE 1 END,
                     address_id DESC
            LIMIT 1;
            ''',
            [spUid],
          );
          final spAddrRow = spAddrRows.isNotEmpty ? spAddrRows.first : null;
          final spArea = (spAddrRow?['area'] ?? '').toString().trim();
          final spCity = (spAddrRow?['city'] ?? '').toString().trim();
          final spTitle = (spAddrRow?['title'] ?? '').toString().trim();
          final spLat = spAddrRow?['latitude'] as num?;
          final spLon = spAddrRow?['longitude'] as num?;
          final spFullAddr = spAddrRaw.isNotEmpty
              ? spAddrRaw
              : [spTitle, spArea, spCity]
                  .where((p) => p.isNotEmpty)
                  .join(', ');
          final spHasCoords = spLat != null && spLon != null;
          final spDistKm = (spHasCoords && provLat != null && provLon != null)
              ? GeoHelper.calculateDistanceKm(
                  provLat,
                  provLon,
                  spLat.toDouble(),
                  spLon.toDouble(),
                )
              : null;
          visits.add({
            ...builtVisit,
            'is_shared_delivery': true,
            'is_split_service': true,
            'arrangement_id': spEntry['arrangement_id'],
            'split_group_id': spEntry['split_group_id'],
            'split_original_quantity': spEntry['split_original_quantity'],
            'deliver_to_user_id': spUid,
            if (spName.isNotEmpty) 'deliver_to_name': spName,
            if (spQty.isNotEmpty) 'quantity': spQty,
            if ((spEntry['instructions'] ?? '').toString().trim().isNotEmpty)
              'shared_note': spEntry['instructions'].toString().trim(),
            'resident_address': spFullAddr.isNotEmpty ? spFullAddr : builtVisit['resident_address'],
            'destination_address': spFullAddr.isNotEmpty ? spFullAddr : builtVisit['destination_address'],
            if (spTitle.isNotEmpty) 'house_name': spTitle,
            if (spArea.isNotEmpty) 'area': spArea,
            if (spCity.isNotEmpty) 'city': spCity,
            if (spHasCoords) 'resident_lat': spLat.toDouble(),
            if (spHasCoords) 'resident_lon': spLon.toDouble(),
            if (spHasCoords) 'resident_latitude': spLat.toDouble(),
            if (spHasCoords) 'resident_longitude': spLon.toDouble(),
            if (spHasCoords)
              'destination_coordinates': {
                'latitude': spLat.toDouble(),
                'longitude': spLon.toDouble(),
              },
            'is_location_configured': spHasCoords || spFullAddr.isNotEmpty,
            if (spDistKm != null) 'distance_km': spDistKm,
            if (spDistKm != null) 'distance_display': '${spDistKm.toStringAsFixed(1)} km away',
          });
        }
      } else {
        visits.add(builtVisit);
      }
    }

    visits.sort((a, b) {
      final ga = (a['priority_group'] as int?) ?? 5;
      final gb = (b['priority_group'] as int?) ?? 5;
      if (ga != gb) return ga.compareTo(gb);
      final ta = (a['time'] ?? '').toString();
      final tb = (b['time'] ?? '').toString();
      final tc = ta.compareTo(tb);
      if (tc != 0) return tc;
      final da = (a['distance_km'] as double?) ?? 999999.0;
      final dbDist = (b['distance_km'] as double?) ?? 999999.0;
      return da.compareTo(dbDist);
    });
    for (var i = 0; i < visits.length; i++) {
      visits[i]['priority_rank'] = i + 1;
    }

    return visits;
  }

  static LocalResponse getTodayVisits(
    Database db, {
    int? pathUserId,
    Map<String, String> query = const {},
  }) {
    final rawId = pathUserId ??
        int.tryParse(query['user_id'] ?? query['provider_id'] ?? '');
    if (rawId == null || rawId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid provider user_id is required',
      });
    }
    final providerUserId = _resolveProviderUserId(db, rawId);
    final dateStr = JsonScheduleHelper.formatSqlDate(query['date']) ??
        AppClockHelper.getAppDateStr(db);

    final visits = _buildVisitsForDate(
      db,
      providerUserId: providerUserId,
      targetDateStr: dateStr,
    );
    final activeVisitsCount = visits
        .where((v) => v['is_completed'] != true && v['status'] != 'Cancelled')
        .length;

    return LocalResponse(200, {
      'success': true,
      'date': dateStr,
      'service_date': dateStr,
      'weekday': ExtraDatesHelper.getDayNameFromYmd(dateStr),
      'total_count': visits.length,
      'active_visits_count': activeVisitsCount,
      'visits_count': visits.length,
      'visits': visits,
    });
  }

  static LocalResponse getWeeklyVisits(
    Database db, {
    int? pathUserId,
    Map<String, String> query = const {},
  }) {
    final rawId = pathUserId ??
        int.tryParse(query['user_id'] ?? query['provider_id'] ?? '');
    if (rawId == null || rawId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid provider user_id is required',
      });
    }
    final providerUserId = _resolveProviderUserId(db, rawId);
    final startStr = JsonScheduleHelper.formatSqlDate(query['start_date']) ??
        AppClockHelper.getAppDateStr(db);
    final startDt = DateTime.tryParse(startStr) ?? AppClockHelper.getAppNow(db);

    final days = <Map<String, dynamic>>[];
    final allVisits = <Map<String, dynamic>>[];

    for (var i = 0; i < 7; i++) {
      final d = startDt.add(Duration(days: i));
      final dStr =
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final dayVisits = _buildVisitsForDate(
        db,
        providerUserId: providerUserId,
        targetDateStr: dStr,
      );
      days.add({
        'date': dStr,
        'day_title': ExtraDatesHelper.getDayNameFromYmd(dStr),
        'visits': dayVisits,
      });
      allVisits.addAll(dayVisits);
    }

    final customersMap = <int, Map<String, dynamic>>{};
    for (final v in allVisits) {
      final resId = (v['resident_id'] as int?) ?? 0;
      final customerEntry = customersMap.putIfAbsent(resId, () => {
            'resident_id': resId,
            'customer_name': v['resident_name'] ?? 'Customer',
            'house_name': v['house_name'] ?? 'Resident home',
            'area': v['area'] ?? '',
            'resident_image': v['resident_image'],
            'user_image': v['resident_image'],
            'services': <Map<String, dynamic>>[],
            'extra_items': <Map<String, dynamic>>[],
          });

      final reqId = v['request_id'];
      final svcName = (v['sub_service_name'] ?? v['service_name'] ?? 'Service').toString();
      final shiftBase = (v['shift'] ?? 'Shift').toString();
      final fromT = (v['time'] ?? '').toString();
      final toT = (v['to_time'] ?? '').toString();
      final shiftDisplay = (fromT.isNotEmpty && toT.isNotEmpty)
          ? '$shiftBase ($fromT - $toT)'
          : (fromT.isNotEmpty ? '$shiftBase ($fromT)' : shiftBase);
      final qtyUnit = (v['unit'] ?? v['price_unit'] ?? '').toString().trim();
      final qtyStr = qtyUnit.isNotEmpty ? '${v['quantity']} $qtyUnit' : '${v['quantity']}';
      final isExtraVisit = (v['request_kind'] ?? '').toString().toLowerCase() == 'extra';

      if (isExtraVisit) {
        final extras = customerEntry['extra_items'] as List<Map<String, dynamic>>;
        final existingEx = extras.where((e) => e['request_id'] == reqId).firstOrNull;
        final dayDateLabel = '${v['day_title']} (${v['delivery_date']})';
        if (existingEx == null) {
          final extraDesc = (v['extra_details'] ?? '').toString().trim();
          extras.add({
            'request_id': reqId,
            'item_name': extraDesc.isNotEmpty ? extraDesc : svcName,
            'delivery_days': [dayDateLabel],
            'day_quantities': [
              {'day': dayDateLabel, 'quantity': qtyStr},
            ],
            'shift': shiftDisplay,
            'quantity': qtyStr,
          });
        } else {
          final dList = existingEx['delivery_days'] as List<String>;
          if (!dList.contains(dayDateLabel)) dList.add(dayDateLabel);
          final dqList =
              existingEx['day_quantities'] as List<Map<String, dynamic>>;
          if (!dqList.any((dq) => dq['day'] == dayDateLabel)) {
            dqList.add({'day': dayDateLabel, 'quantity': qtyStr});
          }
          final distinctEx =
              dqList.map((dq) => dq['quantity'].toString()).toSet();
          if (distinctEx.length > 1) {
            existingEx['quantity'] =
                dqList.map((dq) => '${dq['day']}: ${dq['quantity']}').join(', ');
          }
        }
      } else {
        final services = customerEntry['services'] as List<Map<String, dynamic>>;
        final existingSvc = services.where((s) => s['request_id'] == reqId).firstOrNull;
        final dayTitle = (v['day_title'] ?? '').toString();
        if (existingSvc == null) {
          final initialDays = <String>[
            if (dayTitle.isNotEmpty) dayTitle,
          ];
          final initialDayQtys = <Map<String, dynamic>>[
            if (dayTitle.isNotEmpty) {'day': dayTitle, 'quantity': qtyStr},
          ];
          services.add({
            'request_id': reqId,
            'service_name': svcName,
            'subservice_name': svcName,
            'delivery_days': initialDays,
            'day_quantities': initialDayQtys,
            'shift': shiftDisplay,
            'quantity': qtyStr,
            'is_alternative_provider': v['is_alternative_provider'] == true,
            'is_shared_service': v['is_alternative_provider'] == true,
          });
        } else if (dayTitle.isNotEmpty) {
          final dList = existingSvc['delivery_days'] as List<String>;
          if (!dList.contains(dayTitle)) dList.add(dayTitle);
          final dqList =
              existingSvc['day_quantities'] as List<Map<String, dynamic>>;
          if (!dqList.any((dq) => dq['day'] == dayTitle)) {
            dqList.add({'day': dayTitle, 'quantity': qtyStr});
          }
          final distinctQtys =
              dqList.map((dq) => dq['quantity'].toString()).toSet();
          if (distinctQtys.length > 1) {
            existingSvc['quantity'] =
                dqList.map((dq) => '${dq['day']}: ${dq['quantity']}').join(', ');
          }
        }
      }
    }

    return LocalResponse(200, {
      'success': true,
      'start_date': startStr,
      'days': days,
      'visits': allVisits,
      'customers': customersMap.values.toList(),
    });
  }

  static LocalResponse updateVisitStatus(
    Database db, {
    required int requestId,
    required String dateStr,
    required Map<String, dynamic> body,
  }) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    if (requestId <= 0 || cleanDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId and date are required',
      });
    }

    final status = (body['status'] ?? '').toString().trim();
    const allowedStatuses = [
      'In Progress',
      'Stopped',
      'Arrived',
      'Received',
      'Completed',
      'Unable',
      'Pending',
    ];
    if (status.isEmpty || !allowedStatuses.contains(status)) {
      return LocalResponse(400, {
        'success': false,
        'message': status.isEmpty
            ? 'status is required'
            : 'Invalid visit status: $status',
      });
    }

    final reqRows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.provider_id, sr.selected_days,
             s.name AS sub_service_name,
             u_prov.user_id AS provider_user_id, u_prov.user_name AS provider_name,
             u_res.user_name AS resident_name
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN ServiceProviders sp ON sp.provider_id = (
        SELECT sp2.provider_id FROM ServiceProviders sp2
        WHERE sp2.provider_id = sr.provider_id
           OR (sp2.user_id = sr.provider_id AND sp2.subservice_id = sr.sub_service_id)
        ORDER BY CASE WHEN sp2.provider_id = sr.provider_id THEN 0 ELSE 1 END,
                 sp2.is_active DESC, sp2.provider_id DESC
        LIMIT 1
      )
      LEFT JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }

    final row = reqRows.first;
    final rawProvId = int.tryParse(
      (body['provider_user_id'] ?? body['user_id'] ?? body['provider_id'] ?? '')
          .toString(),
    );
    final effectiveProvUserId = (rawProvId != null && rawProvId > 0)
        ? _resolveProviderUserId(db, rawProvId)
        : (row['provider_user_id'] as int? ?? 0);

    if (status == 'Completed' && effectiveProvUserId > 0) {
      final result = AttendanceService.markProviderCompleted(
        db,
        requestId: requestId,
        deliveryDate: cleanDate,
        providerUserId: effectiveProvUserId,
        reason: body['reason']?.toString(),
        deadlineSeconds: int.tryParse((body['deadline_seconds'] ?? '').toString()),
        deliverAsAlternative: body['deliver_as_alternative'] == true,
        alternativeSuggestionId: int.tryParse(
          (body['alternative_suggestion_id'] ?? '').toString(),
        ),
        deliveredProductName: body['delivered_product_name']?.toString(),
      );
      if (result['ok'] != true) {
        return LocalResponse(
          (result['statusCode'] as int?) ?? 400,
          {'success': false, 'message': result['message'] ?? 'Failed to complete delivery'},
        );
      }
      return LocalResponse(200, {
        'success': true,
        'message': result['message'] ?? 'Delivery marked completed',
        'attendance': result['attendance'],
        'status': 'Completed',
      });
    }

    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
    final visitStatuses = parsed['visit_statuses'] is Map
        ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
        : <String, dynamic>{};
    final current = visitStatuses[cleanDate] is Map
        ? Map<String, dynamic>.from(visitStatuses[cleanDate] as Map)
        : <String, dynamic>{};
    final currentStatus = (current['status'] ?? 'Pending').toString();

    if (status == 'In Progress') {
      if (currentStatus == 'In Progress') {
        return const LocalResponse(200, {
          'success': true,
          'status': 'In Progress',
          'message': 'Visit is already in progress.',
        });
      }
      if (currentStatus == 'Completed' ||
          currentStatus == 'Arrived' ||
          currentStatus == 'Unable' ||
          currentStatus == 'Cancelled') {
        return LocalResponse(400, {
          'success': false,
          'message':
              'Cannot start visit: visit is already ${currentStatus.toLowerCase()}.',
        });
      }
      final todayStr = AppClockHelper.getAppDateStr(db);
      if (cleanDate.compareTo(todayStr) > 0) {
        return LocalResponse(400, {
          'success': false,
          'message':
              'Cannot start visit: this visit is scheduled for a future date ($cleanDate).',
        });
      }
    } else if (currentStatus == 'Completed' && status != 'Completed') {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Visit is already completed and cannot be transitioned back.',
      });
    }

    final initiatedBy =
        (body['initiated_by'] ?? body['role'] ?? '').toString().trim().toUpperCase();
    final isResidentInitiated =
        initiatedBy == 'RESIDENT' || body['resident_user_id'] != null;

    if (status == 'Stopped' || (isResidentInitiated && status == 'Pending')) {
      final attCheck = db.select(
        '''
        SELECT attendance_status
        FROM DeliveryAttendances
        WHERE request_id = ? AND substr(delivery_date, 1, 10) = ?
        LIMIT 1;
        ''',
        [requestId, cleanDate],
      );
      final attStatus = attCheck.isNotEmpty
          ? (attCheck.first['attendance_status'] ?? '').toString().trim()
          : '';
      const finalAttendanceStatuses = {
        'Confirmed',
        'Auto-confirmed',
        'Awaiting Resident',
        'Disputed',
      };
      if (currentStatus == 'Completed' ||
          finalAttendanceStatuses.contains(attStatus)) {
        return LocalResponse(409, {
          'success': false,
          'message':
              'This delivery is already completed or awaiting confirmation and cannot be put on hold.',
        });
      }
    }

    final reason = body['reason']?.toString().trim();
    final nowIso = AppClockHelper.getAppNowIso(db);
    current['status'] = status;
    current['reason'] = (reason != null && reason.isNotEmpty) ? reason : null;
    if (effectiveProvUserId > 0 && !isResidentInitiated) {
      current['actual_provider_id'] = effectiveProvUserId;
    }
    current['updated_at'] = nowIso;
    if (status == 'In Progress') {
      current['started_at'] = current['started_at'] ?? nowIso;
      if (currentStatus == 'Stopped') {
        current['resumed_at'] = nowIso;
      }
    } else if (status == 'Stopped') {
      current['stopped_at'] = nowIso;
      current['stopped_by'] = isResidentInitiated ? 'RESIDENT' : 'PROVIDER';
    } else if (status == 'Pending' && currentStatus == 'Stopped') {
      current['resumed_at'] = nowIso;
      current['stopped_by'] = null;
    } else if (status == 'Arrived') {
      current['arrived_at'] = current['arrived_at'] ?? nowIso;
    } else if (status == 'Received') {
      current['received_at'] = current['received_at'] ?? nowIso;
      if (effectiveProvUserId > 0) {
        current['received_by_user_id'] = effectiveProvUserId;
      }
    } else if (status == 'Completed') {
      current['completed_at'] = current['completed_at'] ?? nowIso;
    }

    visitStatuses[cleanDate] = current;
    parsed['visit_statuses'] = visitStatuses;

    int? autoResidentHoldCount;
    if (isResidentInitiated && status == 'Stopped') {
      final nextHoldCount =
          ((parsed['resident_hold_count'] as num?)?.toInt() ?? 0) + 1;
      parsed['resident_hold_count'] = nextHoldCount;
      if (nextHoldCount >= 2) {
        parsed['pending_hold_penalty_count'] = nextHoldCount;
        autoResidentHoldCount = nextHoldCount;
      }
    }

    final serviceName = (row['sub_service_name'] ?? 'service').toString();
    final providerName = (row['provider_name'] ?? 'Provider').toString();
    final residentName = (row['resident_name'] ?? 'Resident').toString();
    var notifTitle = 'Visit Update';
    var notifMsg = 'Your visit for $serviceName on $cleanDate has been updated to $status.';
    var notifType = 'ServiceStarted';

    if (isResidentInitiated && status == 'Stopped') {
      notifTitle = 'Resident Stopped Delivery ($serviceName)';
      notifMsg =
          '$residentName temporarily stopped $serviceName delivery on $cleanDate.${(reason != null && reason.isNotEmpty) ? ' Reason: $reason' : ''}';
      notifType = 'ServicePaused';
    } else if (isResidentInitiated && status == 'Pending' && currentStatus == 'Stopped') {
      notifTitle = 'Resident Resumed Delivery ($serviceName)';
      notifMsg =
          '$residentName is back and resumed $serviceName delivery for $cleanDate.';
      notifType = 'ServiceResumed';
    } else if (status == 'In Progress') {
      if (currentStatus == 'Stopped') {
        notifTitle = 'Delivery Resumed';
        notifMsg =
            '$providerName has resumed your $serviceName delivery and is back on the way.';
        notifType = 'ServiceResumed';
      } else {
        notifTitle = 'Delivery on the Way';
        notifMsg =
            'Your $serviceName delivery is being prepared. The Provider is on the way and is expected to arrive soon.';
        notifType = 'ServiceStarted';
      }
    } else if (status == 'Stopped') {
      notifTitle = 'Delivery Temporarily Stopped';
      notifMsg =
          '$providerName temporarily stopped $serviceName delivery on $cleanDate.${(reason != null && reason.isNotEmpty) ? ' Reason: $reason' : ''}';
      notifType = 'ServicePaused';
    } else if (status == 'Arrived') {
      notifTitle = 'Provider Arrived';
      notifMsg = 'Your Provider has arrived for your $serviceName delivery.';
      notifType = 'ServiceArrived';
    } else if (status == 'Received') {
      notifTitle = 'Delivery Received by Alternate Provider';
      notifMsg = 'Your Alternate Provider has received your service delivery.';
      notifType = 'ServiceArrived';
    } else if (status == 'Unable') {
      notifTitle = 'Unable to Visit';
      notifMsg =
          '$providerName is unable to deliver $serviceName on $cleanDate.${(reason != null && reason.isNotEmpty) ? ' Reason: $reason' : ''}';
      notifType = 'ServiceUnable';
    }

    final altInfo = AlternateAssignmentHelper.resolveAlternateAssignmentForDate(
      parsed,
      cleanDate,
      row['resident_id'] as int?,
      row['provider_user_id'] as int?,
    );
    int? notifRecipientId = isResidentInitiated
        ? (effectiveProvUserId > 0
            ? effectiveProvUserId
            : (row['provider_user_id'] as int?))
        : (row['resident_id'] as int?);
    if (!isResidentInitiated) {
      if (status == 'Received') {
        notifRecipientId = row['resident_id'] as int?;
      } else if (altInfo.hasAlternateRecipient && altInfo.alternateRecipientUserId != null) {
        notifRecipientId = altInfo.alternateRecipientUserId;
      } else if (altInfo.isResidentSharedAway) {
        notifRecipientId = (altInfo.alternateProviderUserId != null &&
                altInfo.alternateProviderUserId != effectiveProvUserId)
            ? altInfo.alternateProviderUserId
            : null;
      }
    }

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      if (autoResidentHoldCount != null &&
          row['resident_id'] != null &&
          (row['provider_user_id'] ?? effectiveProvUserId) != null) {
        final provUid =
            (row['provider_user_id'] as int?) ?? effectiveProvUserId;
        final resUid = row['resident_id'] as int;
        if (provUid > 0 && provUid != resUid) {
          final attCandidates = txDb.select(
            '''
            SELECT da.attendance_id
            FROM DeliveryAttendances da
            LEFT JOIN DeliveryRatings dr
              ON dr.attendance_id = da.attendance_id AND dr.rater_user_id = ?
            WHERE da.request_id = ? AND dr.rating_id IS NULL
            ORDER BY da.attendance_id DESC
            LIMIT 1;
            ''',
            [provUid, requestId],
          );
          if (attCandidates.isNotEmpty) {
            final targetAttId = attCandidates.first['attendance_id'] as int;
            final holdStars = autoResidentHoldCount >= 4 ? 1 : 2;
            final holdComment =
                'Auto-feedback: Resident frequently held/stopped deliveries ($autoResidentHoldCount time(s)).';
            txDb.execute(
              '''
              INSERT INTO DeliveryRatings (
                attendance_id, request_id, rater_user_id, ratee_user_id,
                rater_role, stars, comment, created_at, updated_at
              ) VALUES (?, ?, ?, ?, 'PROVIDER', ?, ?, ?, ?);
              ''',
              [
                targetAttId,
                requestId,
                provUid,
                resUid,
                holdStars,
                holdComment,
                nowIso,
                nowIso,
              ],
            );
            parsed.remove('pending_hold_penalty_count');
          }
        }
      }
      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsed), requestId],
      );
      final splitRecipientsForNotif = !isResidentInitiated
          ? AlternateAssignmentHelper.resolveAllSplitRecipientsForDate(
              parsed,
              cleanDate,
            )
          : const <Map<String, dynamic>>[];
      final splitTargetIds = <int>[];
      if (splitRecipientsForNotif.isNotEmpty) {
        for (final sp in splitRecipientsForNotif) {
          final uid = int.tryParse((sp['recipient_user_id'] ?? '').toString());
          if (uid != null && uid > 0 && !splitTargetIds.contains(uid)) {
            splitTargetIds.add(uid);
          }
        }
      }
      final finalNotifRecipients = splitTargetIds.isNotEmpty
          ? splitTargetIds
          : (notifRecipientId != null && notifRecipientId > 0
              ? <int>[notifRecipientId]
              : <int>[]);
      for (final targetUid in finalNotifRecipients) {
        String targetMsg = notifMsg;
        if (splitRecipientsForNotif.isNotEmpty) {
          final match = splitRecipientsForNotif.firstWhere(
            (sp) =>
                int.tryParse((sp['recipient_user_id'] ?? '').toString()) ==
                targetUid,
            orElse: () => const <String, dynamic>{},
          );
          final allocQty = (match['quantity'] ?? '').toString().trim();
          if (allocQty.isNotEmpty && !targetMsg.contains(allocQty)) {
            targetMsg = '$targetMsg (Quantity: $allocQty)';
          }
        }
        final dup = txDb.select(
          '''
          SELECT notification_id FROM Notifications
          WHERE user_id = ? AND request_id = ? AND substr(service_date, 1, 10) = ? AND notification_type = ?
          LIMIT 1;
          ''',
          [targetUid, requestId, cleanDate, notifType],
        );
        if (dup.isEmpty) {
          txDb.execute(
            '''
            INSERT INTO Notifications (
              user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
            ) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?);
            ''',
            [
              targetUid,
              requestId,
              notifType,
              notifTitle,
              targetMsg,
              nowIso,
              cleanDate,
              isResidentInitiated
                  ? (row['resident_id'] as int?)
                  : (effectiveProvUserId > 0 ? effectiveProvUserId : row['provider_user_id']),
            ],
          );
        }
      }
    });

    return LocalResponse(200, {
      'success': true,
      'message': 'Visit status updated to $status',
      'status': status,
      'date': cleanDate,
    });
  }

  static LocalResponse markVisitArrived(
    Database db, {
    required int requestId,
    required String dateStr,
    required Map<String, dynamic> body,
  }) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    if (requestId <= 0 || cleanDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId and date are required',
      });
    }

    final reqRows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.selected_days,
             s.name AS sub_service_name,
             u_prov.user_id AS provider_user_id, u_prov.user_name AS provider_name
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN ServiceProviders sp ON sp.provider_id = (
        SELECT sp2.provider_id FROM ServiceProviders sp2
        WHERE sp2.provider_id = sr.provider_id
           OR (sp2.user_id = sr.provider_id AND sp2.subservice_id = sr.sub_service_id)
        ORDER BY CASE WHEN sp2.provider_id = sr.provider_id THEN 0 ELSE 1 END,
                 sp2.is_active DESC, sp2.provider_id DESC
        LIMIT 1
      )
      LEFT JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }

    final row = reqRows.first;
    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
    final visitStatuses = parsed['visit_statuses'] is Map
        ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
        : <String, dynamic>{};
    final current = visitStatuses[cleanDate] is Map
        ? Map<String, dynamic>.from(visitStatuses[cleanDate] as Map)
        : <String, dynamic>{};
    final currentStatus = (current['status'] ?? 'Pending').toString();

    if (currentStatus == 'Arrived') {
      return const LocalResponse(200, {
        'success': true,
        'status': 'Arrived',
        'message': 'Provider already marked arrived.',
      });
    }
    if (currentStatus != 'In Progress') {
      return LocalResponse(400, {
        'success': false,
        'message':
            "Visit must be 'In Progress' before verifying arrival (current status: $currentStatus).",
      });
    }

    final rawProvId = int.tryParse(
      (body['provider_user_id'] ?? body['user_id'] ?? body['provider_id'] ?? '')
          .toString(),
    );
    final effectiveProvUserId = (rawProvId != null && rawProvId > 0)
        ? _resolveProviderUserId(db, rawProvId)
        : (row['provider_user_id'] as int? ?? 0);

    final nowIso = AppClockHelper.getAppNowIso(db);
    current['status'] = 'Arrived';
    current['arrived_at'] = nowIso;
    if (effectiveProvUserId > 0) {
      current['actual_provider_id'] = effectiveProvUserId;
    }
    current['updated_at'] = nowIso;
    visitStatuses[cleanDate] = current;
    parsed['visit_statuses'] = visitStatuses;

    final altArriveInfo = AlternateAssignmentHelper.resolveAlternateAssignmentForDate(
      parsed,
      cleanDate,
      row['resident_id'] as int?,
      row['provider_user_id'] as int?,
    );
    int? arriveRecipientId = row['resident_id'] as int?;
    if (altArriveInfo.hasAlternateRecipient &&
        altArriveInfo.alternateRecipientUserId != null) {
      arriveRecipientId = altArriveInfo.alternateRecipientUserId;
    } else if (altArriveInfo.isResidentSharedAway) {
      arriveRecipientId = (altArriveInfo.alternateProviderUserId != null &&
              altArriveInfo.alternateProviderUserId != effectiveProvUserId)
          ? altArriveInfo.alternateProviderUserId
          : null;
    }

    final arriveMsg =
        'Your Provider has arrived for your ${row['sub_service_name']} delivery.';

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsed), requestId],
      );
      final splitArriveRecipients =
          AlternateAssignmentHelper.resolveAllSplitRecipientsForDate(
        parsed,
        cleanDate,
      );
      final arriveTargetIds = <int>[];
      if (splitArriveRecipients.isNotEmpty) {
        for (final sp in splitArriveRecipients) {
          final uid = int.tryParse((sp['recipient_user_id'] ?? '').toString());
          if (uid != null && uid > 0 && !arriveTargetIds.contains(uid)) {
            arriveTargetIds.add(uid);
          }
        }
      } else if (arriveRecipientId != null && arriveRecipientId > 0) {
        arriveTargetIds.add(arriveRecipientId);
      }
      for (final targetUid in arriveTargetIds) {
        String targetArriveMsg = arriveMsg;
        if (splitArriveRecipients.isNotEmpty) {
          final match = splitArriveRecipients.firstWhere(
            (sp) =>
                int.tryParse((sp['recipient_user_id'] ?? '').toString()) ==
                targetUid,
            orElse: () => const <String, dynamic>{},
          );
          final allocQty = (match['quantity'] ?? '').toString().trim();
          if (allocQty.isNotEmpty) {
            targetArriveMsg =
                'Your Provider has arrived for your ${row['sub_service_name']} delivery ($allocQty).';
          }
        }
        final dup = txDb.select(
          '''
          SELECT notification_id FROM Notifications
          WHERE user_id = ? AND request_id = ? AND substr(service_date, 1, 10) = ? AND notification_type = 'ServiceArrived'
          LIMIT 1;
          ''',
          [targetUid, requestId, cleanDate],
        );
        if (dup.isEmpty) {
          txDb.execute(
            '''
            INSERT INTO Notifications (
              user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
            ) VALUES (?, ?, 'ServiceArrived', ?, ?, 0, ?, ?, ?);
            ''',
            [
              targetUid,
              requestId,
              'Provider Arrived',
              targetArriveMsg,
              nowIso,
              cleanDate,
              effectiveProvUserId > 0 ? effectiveProvUserId : row['provider_user_id'],
            ],
          );
        }
      }
    });

    return LocalResponse(200, {
      'success': true,
      'message': 'Arrival marked successfully.',
      'status': 'Arrived',
      'arrived_at': nowIso,
    });
  }

  static LocalResponse getVisitMessages(
    Database db, {
    required int requestId,
    required String dateStr,
  }) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    if (requestId <= 0 || cleanDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId and date are required',
      });
    }

    final rows = db.select(
      '''
      SELECT vm.message_id, vm.request_id, vm.sender_id AS sender_user_id,
             vm.receiver_id AS recipient_user_id, vm.message_text AS message, vm.created_at,
             substr(vm.service_date, 1, 10) AS service_date,
             u.user_name AS sender_name, u.role AS sender_role
      FROM VisitMessages vm
      LEFT JOIN Users u ON vm.sender_id = u.user_id
      WHERE vm.request_id = ? AND substr(vm.service_date, 1, 10) = ?
      ORDER BY vm.message_id ASC;
      ''',
      [requestId, cleanDate],
    );

    return LocalResponse(200, {
      'success': true,
      'messages': rows.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }

  static LocalResponse sendVisitMessage(
    Database db, {
    required int requestId,
    required String dateStr,
    required Map<String, dynamic> body,
  }) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    final senderId = int.tryParse(
      (body['sender_user_id'] ?? body['sender_id'] ?? body['user_id'] ?? '').toString(),
    );
    final message = (body['message'] ?? body['message_text'] ?? '').toString().trim();

    if (requestId <= 0 || cleanDate == null || senderId == null || message.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId, date, sender_user_id, and message are required',
      });
    }

    final reqRows = db.select(
      '''
      SELECT sr.resident_id,
             u_res.user_name AS resident_name,
             s.name AS sub_service_name,
             sp.user_id AS provider_user_id
      FROM ServiceRequests sr
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN ServiceProviders sp ON sp.provider_id = (
        SELECT sp2.provider_id FROM ServiceProviders sp2
        WHERE sp2.provider_id = sr.provider_id
           OR (sp2.user_id = sr.provider_id AND sp2.subservice_id = sr.sub_service_id)
        ORDER BY CASE WHEN sp2.provider_id = sr.provider_id THEN 0 ELSE 1 END,
                 sp2.is_active DESC, sp2.provider_id DESC
        LIMIT 1
      )
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }

    final row = reqRows.first;
    final provUserId = (row['provider_user_id'] as int?) ?? 0;
    final recipientId = (senderId == row['resident_id'])
        ? provUserId
        : (row['resident_id'] as int);
    final nowIso = AppClockHelper.getAppNowIso(db);

    final ins = LocalDatabaseManager.instance.runInTransaction((txDb) {
      final inserted = txDb.select(
        '''
        INSERT INTO VisitMessages (
          request_id, service_date, sender_id, receiver_id, message_text, created_at
        ) VALUES (?, ?, ?, ?, ?, ?)
        RETURNING message_id, request_id, sender_id AS sender_user_id, receiver_id AS recipient_user_id, message_text AS message, created_at, service_date;
        ''',
        [requestId, cleanDate, senderId, recipientId, message, nowIso],
      );
      if (senderId == row['resident_id'] && recipientId > 0) {
        final resName = (row['resident_name'] ?? 'Resident').toString();
        final svcName = (row['sub_service_name'] ?? 'service').toString();
        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
          ) VALUES (?, ?, 'ResidentMessage', ?, ?, 0, ?, ?, ?);
          ''',
          [
            recipientId,
            requestId,
            'Resident Instructions ($svcName)',
            '$resName: $message',
            nowIso,
            cleanDate,
            senderId,
          ],
        );
      }
      return inserted;
    });

    return LocalResponse(201, {
      'success': true,
      'message': 'Instructions sent successfully.',
      'data': Map<String, dynamic>.from(ins.first),
    });
  }

  static LocalResponse getAlternativeRequestsForProvider(
    Database db,
    int providerIdOrUserId,
  ) {
    final providerUserId = _resolveProviderUserId(db, providerIdOrUserId);
    final rows = db.select(
      '''
      SELECT
        sr.request_id, sr.resident_id, sr.sub_service_id, sr.selected_days,
        u_res.user_name AS resident_name, a_res.area AS resident_address,
        u_orig.user_id AS original_provider_user_id, u_orig.user_name AS original_provider_name,
        s.name AS sub_service_name, s.service_name
      FROM ServiceRequests sr
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN Addresses a_res ON u_res.user_id = a_res.user_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_orig ON sp.user_id = u_orig.user_id
      WHERE UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE');
      ''',
    );

    final requests = <Map<String, dynamic>>[];
    for (final r in rows) {
      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(r['selected_days']);
      final visitStatuses = parsed['visit_statuses'];
      if (visitStatuses is! Map) continue;
      for (final entry in visitStatuses.entries) {
        if (entry.value is! Map) continue;
        final v = entry.value as Map;
        final proposed = int.tryParse((v['proposed_provider_id'] ?? '').toString());
        final altUser = int.tryParse((v['alternative_user_id'] ?? '').toString());
        if (proposed == providerUserId || altUser == providerUserId) {
          requests.add({
            'request_id': r['request_id'],
            'date': entry.key,
            'status': v['status'],
            'resident_id': r['resident_id'],
            'resident_name': r['resident_name'],
            'resident_address': r['resident_address'],
            'original_provider_user_id': r['original_provider_user_id'],
            'original_provider_name': r['original_provider_name'],
            'sub_service_name': r['sub_service_name'],
            'service_name': r['service_name'],
            'reason': v['alternative_reason'],
          });
        }
      }
    }

    return LocalResponse(200, {
      'success': true,
      'requests': requests,
    });
  }

  static LocalResponse getEligibleAlternativeProviders(
    Database db, {
    required int requestId,
    Map<String, String> query = const {},
  }) {
    final reqRows = db.select(
      '''
      SELECT sr.request_id, sr.sub_service_id, sr.resident_id,
             sp.user_id AS current_provider_user_id,
             a_res.latitude AS res_lat, a_res.longitude AS res_lon
      FROM ServiceRequests sr
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN Addresses a_res ON u_res.user_id = a_res.user_id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }
    final req = reqRows.first;
    final subServiceId = req['sub_service_id'] as int;
    final currentProvUserId = req['current_provider_user_id'] as int;
    final resLat = (req['res_lat'] as num?)?.toDouble();
    final resLon = (req['res_lon'] as num?)?.toDouble();

    final candidates = db.select(
      '''
      SELECT sp.provider_id, sp.user_id, sp.unit_price,
             u.user_name, u.contact_no AS phone_num, a.area AS address, a.latitude, a.longitude, u.user_image
      FROM ServiceProviders sp
      INNER JOIN Users u ON sp.user_id = u.user_id
      LEFT JOIN Addresses a ON u.user_id = a.user_id
      WHERE sp.subservice_id = ?
        AND sp.is_active = 1
        AND sp.user_id != ?
        AND LOWER(u.role) = 'provider';
      ''',
      [subServiceId, currentProvUserId],
    );

    final providers = candidates.map((c) {
      final pLat = (c['latitude'] as num?)?.toDouble();
      final pLon = (c['longitude'] as num?)?.toDouble();
      final dist = GeoHelper.calculateDistanceKm(resLat, resLon, pLat, pLon);
      return {
        'provider_id': c['provider_id'],
        'user_id': c['user_id'],
        'user_name': c['user_name'],
        'phone_num': c['phone_num'],
        'address': c['address'],
        'unit_price': c['unit_price'],
        'user_image': c['user_image'],
        'distance_km': dist != null ? double.parse(dist.toStringAsFixed(2)) : null,
      };
    }).toList();

    providers.sort((a, b) {
      final da = a['distance_km'] as double?;
      final db = b['distance_km'] as double?;
      if (da == null && db == null) return 0;
      if (da == null) return 1;
      if (db == null) return -1;
      return da.compareTo(db);
    });

    return LocalResponse(200, {
      'success': true,
      'providers': providers,
    });
  }

  static LocalResponse proposeAlternativeProvider(
    Database db, {
    required int requestId,
    required Map<String, dynamic> body,
  }) {
    final dateStr = JsonScheduleHelper.formatSqlDate(body['date'] ?? body['delivery_date']);
    final altIdRaw = int.tryParse(
      (body['alternative_provider_id'] ?? body['proposed_provider_id'] ?? body['provider_user_id'] ?? '')
          .toString(),
    );
    if (requestId <= 0 || dateStr == null || altIdRaw == null || altIdRaw <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'requestId, date, and alternative_provider_id are required',
      });
    }

    final altUserId = _resolveProviderUserId(db, altIdRaw);
    final reqRows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.selected_days, s.name AS sub_service_name,
             sp.user_id AS original_provider_user_id,
             u_orig.user_name AS original_provider_name,
             u_res.user_name AS resident_name
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      LEFT JOIN Users u_orig ON sp.user_id = u_orig.user_id
      LEFT JOIN Users u_res ON sr.resident_id = u_res.user_id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }

    final row = reqRows.first;
    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
    final visitStatuses = parsed['visit_statuses'] is Map
        ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
        : <String, dynamic>{};
    final current = visitStatuses[dateStr] is Map
        ? Map<String, dynamic>.from(visitStatuses[dateStr] as Map)
        : <String, dynamic>{};

    final nowIso = AppClockHelper.getAppNowIso(db);
    current['status'] = 'Alternative Proposed';
    current['proposed_provider_id'] = altUserId;
    current['alternative_reason'] = body['reason']?.toString();
    current['updated_at'] = nowIso;
    visitStatuses[dateStr] = current;
    parsed['visit_statuses'] = visitStatuses;

    final origProvName = (row['original_provider_name'] ?? '').toString().trim();
    final resName = (row['resident_name'] ?? '').toString().trim();
    final svcName = (row['sub_service_name'] ?? '').toString().trim();
    final origProvLabel = origProvName.isNotEmpty ? origProvName : 'Another provider';
    final svcLabel = svcName.isNotEmpty ? svcName : 'this service';
    final proposeMsg = resName.isNotEmpty
        ? '$origProvLabel has asked you to provide $svcLabel for $resName on the selected date(s).'
        : '$origProvLabel has asked you to provide $svcLabel on the selected date(s).';

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsed), requestId],
      );
      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
        ) VALUES (?, ?, 'AlternativeProposed', ?, ?, 0, ?, ?, ?);
        ''',
        [
          altUserId,
          requestId,
          'Service Sharing Request',
          proposeMsg,
          nowIso,
          dateStr,
          row['original_provider_user_id'],
        ],
      );
    });

    return LocalResponse(200, {
      'success': true,
      'message': 'Alternative provider proposed successfully',
      'date': dateStr,
      'proposed_provider_id': altUserId,
    });
  }

  static LocalResponse respondToAlternative(
    Database db, {
    required int requestId,
    required String dateStr,
    required Map<String, dynamic> body,
  }) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    final action = (body['action'] ?? body['decision'] ?? '').toString().trim().toLowerCase();
    if (requestId <= 0 ||
        cleanDate == null ||
        (action != 'accept' && action != 'reject' && action != 'accepted' && action != 'rejected')) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId, date, and action (accept/reject) are required',
      });
    }

    final isAccept = action == 'accept' || action == 'accepted';
    final reqRows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.selected_days,
             sp.user_id AS original_provider_user_id,
             s.name AS sub_service_name,
             u_res.user_name AS resident_name
      FROM ServiceRequests sr
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN Users u_res ON sr.resident_id = u_res.user_id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }

    final row = reqRows.first;
    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
    final visitStatuses = parsed['visit_statuses'] is Map
        ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
        : <String, dynamic>{};
    final current = visitStatuses[cleanDate] is Map
        ? Map<String, dynamic>.from(visitStatuses[cleanDate] as Map)
        : <String, dynamic>{};

    final nowIso = AppClockHelper.getAppNowIso(db);
    final altId = current['proposed_provider_id'] ?? current['alternative_user_id'];
    current['status'] = isAccept ? 'Alternative Accepted' : 'Alternative Rejected';
    if (isAccept && altId != null) {
      current['alternative_user_id'] = altId;
      current['actual_provider_id'] = altId;
    }
    current['updated_at'] = nowIso;
    visitStatuses[cleanDate] = current;
    parsed['visit_statuses'] = visitStatuses;

    String altProvName = '';
    if (altId != null) {
      final altIdInt = int.tryParse(altId.toString());
      if (altIdInt != null) {
        final uRows = db.select(
          'SELECT user_name FROM Users WHERE user_id = ? LIMIT 1;',
          [altIdInt],
        );
        if (uRows.isNotEmpty) {
          altProvName = (uRows.first['user_name'] ?? '').toString().trim();
        }
      }
    }
    final altProvLabel = altProvName.isNotEmpty ? altProvName : 'The alternative provider';
    final svcName = (row['sub_service_name'] ?? '').toString().trim();
    final svcLabel = svcName.isNotEmpty ? svcName : 'this service';
    final resName = (row['resident_name'] ?? '').toString().trim();
    final respMsg = isAccept
        ? (resName.isNotEmpty
            ? '$altProvLabel has accepted your request and will provide $svcLabel for $resName on the selected date(s).'
            : '$altProvLabel has accepted your request and will provide $svcLabel on the selected date(s).')
        : '$altProvLabel has declined your request to provide $svcLabel on the selected date(s).';

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsed), requestId],
      );
      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
        ) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?);
        ''',
        [
          row['original_provider_user_id'],
          requestId,
          isAccept ? 'AlternativeAccepted' : 'AlternativeRejected',
          isAccept ? 'Shared Service Accepted' : 'Shared Service Declined',
          respMsg,
          nowIso,
          cleanDate,
          altId,
        ],
      );
    });

    return LocalResponse(200, {
      'success': true,
      'message': isAccept
          ? 'Alternative request accepted'
          : 'Alternative request rejected',
      'status': current['status'],
    });
  }

  static LocalResponse cancelAlternative(
    Database db, {
    required int requestId,
    required String dateStr,
  }) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    if (requestId <= 0 || cleanDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId and date are required',
      });
    }

    final reqRows = db.select(
      'SELECT request_id, selected_days FROM ServiceRequests WHERE request_id = ? LIMIT 1;',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }

    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(reqRows.first['selected_days']);
    final visitStatuses = parsed['visit_statuses'] is Map
        ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
        : <String, dynamic>{};
    final current = visitStatuses[cleanDate] is Map
        ? Map<String, dynamic>.from(visitStatuses[cleanDate] as Map)
        : <String, dynamic>{};

    current.remove('proposed_provider_id');
    current.remove('alternative_user_id');
    current.remove('actual_provider_id');
    current['status'] = 'Scheduled';
    current['updated_at'] = AppClockHelper.getAppNowIso(db);
    visitStatuses[cleanDate] = current;
    parsed['visit_statuses'] = visitStatuses;

    db.execute(
      'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
      [jsonEncode(parsed), requestId],
    );

    return LocalResponse(200, {
      'success': true,
      'message': 'Alternative assignment cancelled',
    });
  }
}
