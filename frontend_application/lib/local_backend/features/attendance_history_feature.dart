import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../features/attendance_tracking_feature.dart';
import '../features/price_revisions_feature.dart';
import '../features/ratings_feature.dart';
import '../features/temporary_pause_rules.dart';
import '../helpers/app_helpers.dart';
import '../helpers/date_and_sharing_helpers.dart';
import '../helpers/schedule_helpers.dart';

class AttendanceHandler {
  static List<String> _resolveDaysInMonth(String ym) {
    final parts = ym.split('-');
    final year = int.parse(parts[0]);
    final month = int.parse(parts[1]);
    final totalDays = DateTime.utc(year, month + 1, 0).day;
    return List.generate(
      totalDays,
      (i) => '${parts[0]}-${parts[1]}-${(i + 1).toString().padLeft(2, '0')}',
    );
  }

  static Map<String, dynamic> buildMonthlyAttendanceCalendar(
    Database db, {
    required int userId,
    required String role,
    String? month,
  }) {
    AttendanceService.processExpiredConfirmations(db);

    final targetMonth = (month != null && RegExp(r'^\d{4}-\d{2}$').hasMatch(month.trim()))
        ? month.trim()
        : AppClockHelper.getAppTodayDateString(db).substring(0, 7);

    final upperRole = role.trim().toUpperCase();
    final roleFilter = upperRole == 'PROVIDER'
        ? '(sp.user_id = ? OR sr.provider_id = ?)'
        : 'sr.resident_id = ?';
    final roleArgs = upperRole == 'PROVIDER' ? [userId, userId] : [userId];

    final srRes = db.select(
      '''
      SELECT
        sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
        sr.start_date, sr.selected_days, sr.service_price, sr.price_unit,
        sr.status AS request_status,
        s.name AS subservice_name, s.service_name AS parent_service_name, s.unit AS subservice_unit,
        sp.unit_price, sp.user_id AS provider_user_id,
        u_prov.user_name AS provider_name, u_prov.user_image AS provider_image,
        u_res.user_name AS resident_name, u_res.user_image AS resident_image
      FROM ServiceRequests sr
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      WHERE $roleFilter
        AND UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE');
      ''',
      roleArgs,
    );

    final attRes = db.select(
      '''
      SELECT
        da.*,
        p.status AS payment_status, p.amount AS payment_amount, p.amount_paid AS payment_amount_paid
      FROM DeliveryAttendances da
      INNER JOIN ServiceRequests sr ON da.request_id = sr.request_id
      LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      LEFT JOIN Payments p ON da.payment_id = p.payment_id
      WHERE $roleFilter
        AND substr(da.delivery_date, 1, 7) = ?;
      ''',
      [...roleArgs, targetMonth],
    );

    final attByKey = <String, Map<String, dynamic>>{};
    for (final row in attRes) {
      final dStr = JsonScheduleHelper.formatSqlDate(row['delivery_date']);
      attByKey['${row['request_id']}:$dStr'] = Map<String, dynamic>.from(row);
    }

    final reqIds = srRes.map((r) => r['request_id'] as int).toList();
    final activePausesMap =
        TemporaryPauseService.fetchActivePausesMapByRequestIds(db, reqIds);

    final monthDates = _resolveDaysInMonth(targetMonth);
    final calendarDates = <String, List<Map<String, dynamic>>>{};
    final flatAttendances = <Map<String, dynamic>>[];
    final summary = <String, dynamic>{
      'month': targetMonth,
      'confirmed_count': 0,
      'auto_confirmed_count': 0,
      'awaiting_resident_count': 0,
      'disputed_count': 0,
      'paused_count': 0,
      'scheduled_count': 0,
      'total_billable_amount': 0.0,
    };

    final requestById = <int, Map<String, dynamic>>{};
    for (final srRow in srRes) {
      final rid = srRow['request_id'] as int;
      requestById.putIfAbsent(rid, () => Map<String, dynamic>.from(srRow));
    }

    final seenEntries = <String>{};

    for (final srRow in requestById.values) {
      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(srRow['selected_days']);
      final paymentType = AttendanceService.determinePaymentType(parsed);
      final serviceDisplay =
          (srRow['subservice_name'] ?? srRow['parent_service_name'] ?? 'Service').toString();
      final reqActivePauses = activePausesMap[srRow['request_id']] ?? const [];

      for (final dateStr in monthDates) {
        final attRow = attByKey['${srRow['request_id']}:$dateStr'];
        final visitStatuses = parsed['visit_statuses'];
        final vEntry = visitStatuses is Map ? visitStatuses[dateStr] : null;
        final tempPause = TemporaryPauseService.getTemporaryPauseStatusForDate(
          srRow['selected_days'],
          dateStr,
          reqActivePauses,
        );
        final isPausedDate = attRow == null &&
            (tempPause != null || (vEntry is Map && vEntry['status'] == 'Paused'));

        if (attRow == null) {
          if (isPausedDate) {
            final baseRow = {
              ...srRow,
              'selected_days': jsonEncode({
                ...parsed,
                'visit_statuses': <String, dynamic>{},
                'temporary_pause': null,
              }),
            };
            if (!TemporaryPauseService.isDateScheduledForRequest(baseRow, dateStr)) {
              continue;
            }
          } else if (!TemporaryPauseService.isDateScheduledForRequest(srRow, dateStr)) {
            continue;
          }
        }

        final entryKey = '${srRow['request_id']}:$dateStr';
        if (seenEntries.contains(entryKey)) continue;
        seenEntries.add(entryKey);

        late Map<String, dynamic> entry;
        if (attRow != null) {
          final formatted = AttendanceService.formatAttendanceRow(attRow)!;
          entry = {
            ...formatted,
            'payment_type': paymentType,
            'provider_name': srRow['provider_name'],
            'provider_image': srRow['provider_image'],
            'resident_name': srRow['resident_name'],
            'resident_image': srRow['resident_image'],
          };
        } else {
          final pricing = AttendanceService.extractDeliveryQuantityAndRate(srRow, dateStr);
          final qty = pricing['quantity'] as double;
          final resolvedOfferingId = PriceRevisionsHandler.resolveOfferingId(
                db,
                providerIdOrUserId: srRow['provider_id'],
                subServiceId: srRow['sub_service_id'],
              ) ??
              0;
          final revisedPrice = resolvedOfferingId > 0
              ? PriceRevisionsHandler.resolveEffectivePriceForDate(
                  db,
                  providerOfferingId: resolvedOfferingId,
                  dateStr: dateStr,
                )
              : null;
          final unitPrice = revisedPrice ?? (pricing['unitPrice'] as double);
          entry = {
            'attendance_id': null,
            'request_id': srRow['request_id'],
            'resident_id': srRow['resident_id'],
            'provider_user_id': srRow['provider_user_id'],
            'sub_service_id': srRow['sub_service_id'],
            'service_name': serviceDisplay,
            'delivery_date': dateStr,
            'billable_quantity': isPausedDate ? 0 : qty,
            'unit_price': unitPrice,
            'price_unit': pricing['priceUnit'],
            'applicable_charge': 0,
            'projected_charge': isPausedDate ? 0 : double.parse((qty * unitPrice).toStringAsFixed(2)),
            'attendance_status': isPausedDate ? 'Paused' : AttendanceStatuses.scheduled,
            'attendance_counted': false,
            'is_billable': false,
            'pause_id': isPausedDate && tempPause != null ? tempPause['pause_id'] : null,
            'pause_source': isPausedDate && tempPause != null ? tempPause['pause_source'] : null,
            'confirmation_mode': null,
            'provider_confirmed': false,
            'provider_confirmed_at': null,
            'resident_confirmed': null,
            'resident_confirmed_at': null,
            'confirmation_deadline': null,
            'seconds_remaining': null,
            'auto_confirmed_at': null,
            'dispute_reason': null,
            'payment_id': null,
            'payment_status': 'Not Billable',
            'payment_type': paymentType,
            'provider_name': srRow['provider_name'],
            'provider_image': srRow['provider_image'],
            'resident_name': srRow['resident_name'],
            'resident_image': srRow['resident_image'],
          };
        }

        final altCalInfo = AlternateAssignmentHelper.resolveAlternateAssignmentForDate(
          parsed,
          dateStr,
          srRow['resident_id'] as int?,
          srRow['provider_user_id'] as int?,
        );
        entry['is_alternative_handled'] = altCalInfo.hasAlternateRecipient ||
            altCalInfo.isResidentSharedAway ||
            altCalInfo.isProviderSubstituted;
        entry['handled_by_user_id'] =
            altCalInfo.alternateRecipientUserId ?? altCalInfo.alternateProviderUserId;
        entry['handled_by_name'] =
            altCalInfo.alternateRecipientName ?? altCalInfo.alternateProviderName;
        entry['handled_by_role'] = altCalInfo.alternateUserRole ??
            (altCalInfo.hasAlternateRecipient ? 'RESIDENT' : null);

        calendarDates.putIfAbsent(dateStr, () => []).add(entry);
        flatAttendances.add(entry);

        final st = entry['attendance_status'];
        if (st == AttendanceStatuses.confirmed) {
          summary['confirmed_count'] = (summary['confirmed_count'] as int) + 1;
          summary['total_billable_amount'] = double.parse(
            (((summary['total_billable_amount'] as double) +
                    ((entry['applicable_charge'] as num).toDouble())))
                .toStringAsFixed(2),
          );
        } else if (st == AttendanceStatuses.autoConfirmed) {
          summary['auto_confirmed_count'] = (summary['auto_confirmed_count'] as int) + 1;
          summary['total_billable_amount'] = double.parse(
            (((summary['total_billable_amount'] as double) +
                    ((entry['applicable_charge'] as num).toDouble())))
                .toStringAsFixed(2),
          );
        } else if (st == AttendanceStatuses.awaitingResident) {
          summary['awaiting_resident_count'] =
              (summary['awaiting_resident_count'] as int) + 1;
        } else if (st == AttendanceStatuses.disputed) {
          summary['disputed_count'] = (summary['disputed_count'] as int) + 1;
        } else if (st == 'Paused') {
          summary['paused_count'] = (summary['paused_count'] as int) + 1;
        } else {
          summary['scheduled_count'] = (summary['scheduled_count'] as int) + 1;
        }
      }
    }

    return {
      'month': targetMonth,
      'summary': summary,
      'dates': calendarDates,
      'attendances': flatAttendances,
    };
  }

  static LocalResponse providerComplete(
    Database db, {
    required Map<String, dynamic> body,
    required Map<String, String> headers,
  }) {
    final effectiveProviderId = body['provider_user_id'] ?? headers['x-user-id'];
    final deadlineRaw = body['deadline_seconds'];
    final deadlineSec = deadlineRaw != null
        ? int.tryParse(deadlineRaw.toString())
        : AttendanceService.defaultConfirmationTtlSeconds;

    final result = AttendanceService.markProviderCompleted(
      db,
      requestId: body['request_id'],
      deliveryDate: body['delivery_date'] ?? AppClockHelper.getAppTodayDateString(db),
      providerUserId: effectiveProviderId,
      reason: body['reason']?.toString(),
      deadlineSeconds: deadlineSec,
      deliverAsAlternative: body['deliver_as_alternative'] == true,
      alternativeSuggestionId: int.tryParse(
        (body['alternative_suggestion_id'] ?? '').toString(),
      ),
      deliveredProductName: body['delivered_product_name']?.toString(),
    );

    return LocalResponse(result['statusCode'] as int, {
      'success': result['ok'],
      'message': result['message'],
      'idempotent': result['idempotent'] == true,
      'attendance': result['attendance'],
    });
  }

  static LocalResponse residentConfirm(
    Database db, {
    required Map<String, dynamic> body,
    required Map<String, String> headers,
  }) {
    final effectiveResidentId = body['resident_user_id'] ?? headers['x-user-id'];
    final result = AttendanceService.confirmResidentDelivery(
      db,
      requestId: body['request_id'],
      deliveryDate: body['delivery_date'],
      residentUserId: effectiveResidentId,
      delivered: body['delivered'],
      reason: body['reason']?.toString(),
    );

    return LocalResponse(result['statusCode'] as int, {
      'success': result['ok'],
      'message': result['message'],
      'already_finalized': result['already_finalized'] == true,
      'attendance': result['attendance'],
      'payment_id': result['payment_id'],
    });
  }

  static LocalResponse runAutoConfirm(Database db) {
    final processed = AttendanceService.processExpiredConfirmations(db);
    return LocalResponse(200, {
      'success': true,
      'auto_confirmed_count': processed.length,
      'records': processed,
    });
  }

  static LocalResponse getResidentAttendances(Database db, int userId) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid resident user ID is required.',
      });
    }
    AttendanceService.processExpiredConfirmations(db);

    final result = db.select(
      '''
      SELECT
        da.*,
        u_prov.user_name AS provider_name,
        u_prov.user_image AS provider_image,
        p.status AS payment_status,
        dr.rating_id AS my_rating_id,
        dr.stars AS my_rating_stars,
        dr.comment AS my_rating_comment,
        dr.created_at AS my_rating_created_at,
        dr.updated_at AS my_rating_updated_at
      FROM DeliveryAttendances da
      INNER JOIN Users u_prov ON da.provider_user_id = u_prov.user_id
      LEFT JOIN Payments p ON da.payment_id = p.payment_id
      LEFT JOIN DeliveryRatings dr ON da.attendance_id = dr.attendance_id AND dr.rater_user_id = ?
      WHERE da.resident_id = ?
      ORDER BY
        CASE WHEN da.attendance_status = 'Awaiting Resident' THEN 0 ELSE 1 END,
        da.delivery_date DESC,
        da.updated_at DESC;
      ''',
      [userId, userId],
    );

    final attendances = result.map((row) {
      final m = Map<String, dynamic>.from(row);
      final formatted = AttendanceService.formatAttendanceRow(m)!;
      formatted['provider_name'] = m['provider_name'] ?? 'Provider';
      formatted['provider_image'] = m['provider_image'];
      formatted['my_rating'] = m['my_rating_id'] != null
          ? RatingsService.formatRatingRow({
              'rating_id': m['my_rating_id'],
              'attendance_id': m['attendance_id'],
              'request_id': m['request_id'],
              'rater_user_id': userId,
              'ratee_user_id': m['provider_user_id'],
              'rater_role': 'RESIDENT',
              'service_name': m['service_name'],
              'delivery_date': m['delivery_date'],
              'stars': m['my_rating_stars'],
              'comment': m['my_rating_comment'],
              'created_at': m['my_rating_created_at'],
              'updated_at': m['my_rating_updated_at'],
            })
          : null;
      return formatted;
    }).toList();

    final pendingConfirmations = attendances
        .where((a) => a['attendance_status'] == AttendanceStatuses.awaitingResident)
        .toList();

    return LocalResponse(200, {
      'success': true,
      'pending_count': pendingConfirmations.length,
      'pending_confirmations': pendingConfirmations,
      'attendances': attendances,
    });
  }

  static LocalResponse getProviderAttendances(
    Database db, {
    required int providerUserId,
    required Map<String, String> query,
  }) {
    if (providerUserId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid provider user ID is required.',
      });
    }
    final targetDate = JsonScheduleHelper.formatSqlDate(query['date']) ??
        AppClockHelper.getAppTodayDateString(db);
    AttendanceService.processExpiredConfirmations(db);

    final srRes = db.select(
      '''
      SELECT
        sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
        sr.start_date, sr.selected_days, sr.service_price, sr.price_unit,
        sr.status AS request_status,
        s.name AS subservice_name, s.service_name AS parent_service_name, s.unit AS subservice_unit,
        sp.unit_price, sp.user_id AS provider_user_id,
        u_res.user_name AS resident_name, u_res.user_image AS resident_image,
        da.attendance_id, da.attendance_status, da.provider_confirmed, da.provider_confirmed_at,
        da.resident_confirmed, da.resident_confirmed_at, da.confirmation_deadline,
        da.auto_confirmed_at, da.dispute_reason,
        da.billable_quantity AS saved_qty, da.unit_price AS saved_unit_price, da.payment_id,
        p.status AS payment_status
      FROM ServiceRequests sr
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN DeliveryAttendances da ON da.request_id = sr.request_id AND da.delivery_date = ?
      LEFT JOIN Payments p ON da.payment_id = p.payment_id
      WHERE (sp.user_id = ? OR sr.provider_id = ?)
        AND UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE')
      ORDER BY u_res.user_name ASC, s.name ASC;
      ''',
      [targetDate, providerUserId, providerUserId],
    );

    final items = <Map<String, dynamic>>[];
    final seenReq = <int>{};

    for (final raw in srRes) {
      final row = Map<String, dynamic>.from(raw);
      final reqId = row['request_id'] as int;
      if (seenReq.contains(reqId)) continue;
      seenReq.add(reqId);

      final hasRecord = row['attendance_id'] != null;
      if (!hasRecord &&
          !TemporaryPauseService.isDateScheduledForRequest(row, targetDate)) {
        continue;
      }

      final pricing = AttendanceService.extractDeliveryQuantityAndRate(row, targetDate);
      final status = (row['attendance_status'] ?? AttendanceStatuses.scheduled).toString();
      final serviceDisplay =
          (row['subservice_name'] ?? row['parent_service_name'] ?? 'Service').toString();

      final formatted = hasRecord
          ? AttendanceService.formatAttendanceRow({
              ...row,
              'delivery_date': targetDate,
              'service_name': serviceDisplay,
              'billable_quantity': row['saved_qty'] ?? pricing['quantity'],
              'unit_price': row['saved_unit_price'] ?? pricing['unitPrice'],
            })!
          : <String, dynamic>{
              'attendance_id': null,
              'request_id': reqId,
              'resident_id': row['resident_id'],
              'provider_user_id': row['provider_user_id'],
              'sub_service_id': row['sub_service_id'],
              'service_name': serviceDisplay,
              'delivery_date': targetDate,
              'billable_quantity': pricing['quantity'],
              'unit_price': pricing['unitPrice'],
              'price_unit': pricing['priceUnit'],
              'applicable_charge': 0,
              'projected_charge': double.parse(
                (((pricing['quantity'] as double) * (pricing['unitPrice'] as double)))
                    .toStringAsFixed(2),
              ),
              'attendance_status': AttendanceStatuses.scheduled,
              'attendance_counted': false,
              'is_billable': false,
              'confirmation_mode': null,
              'provider_confirmed': false,
              'resident_confirmed': null,
              'confirmation_deadline': null,
              'seconds_remaining': null,
              'dispute_reason': null,
              'payment_id': null,
              'payment_status': 'Not Billable',
            };

      items.add({
        ...formatted,
        'resident_name': row['resident_name'] ?? 'Resident',
        'resident_image': row['resident_image'],
        'can_mark_complete': status == AttendanceStatuses.scheduled,
      });
    }

    final completedIds = items
        .map((it) => it['attendance_id'])
        .whereType<int>()
        .where((id) => id > 0)
        .toList();
    if (completedIds.isNotEmpty) {
      final ph = List.filled(completedIds.length, '?').join(',');
      final myRatingsRes = db.select(
        'SELECT * FROM DeliveryRatings WHERE rater_user_id = ? AND attendance_id IN ($ph);',
        [providerUserId, ...completedIds],
      );
      final myRatingMap = <int, Map<String, dynamic>>{};
      for (final r in myRatingsRes) {
        myRatingMap[r['attendance_id'] as int] =
            RatingsService.formatRatingRow(Map<String, dynamic>.from(r))!;
      }
      for (final item in items) {
        final aid = item['attendance_id'] as int?;
        if (aid != null) {
          item['my_rating'] = myRatingMap[aid];
        }
      }
    }

    return LocalResponse(200, {
      'success': true,
      'delivery_date': targetDate,
      'items': items,
    });
  }

  static LocalResponse getRequestAttendances(
    Database db, {
    required int requestId,
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    final viewerId = int.tryParse((headers['x-user-id'] ?? query['user_id'] ?? '').toString());
    if (requestId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId is required.',
      });
    }
    if (viewerId == null || viewerId <= 0) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authenticated user ID is required.',
      });
    }

    AttendanceService.processExpiredConfirmations(db);

    final result = db.select(
      '''
      SELECT
        da.*,
        u_res.user_name AS resident_name,
        u_prov.user_name AS provider_name,
        dr.rating_id AS my_rating_id,
        dr.stars AS my_rating_stars,
        dr.comment AS my_rating_comment,
        dr.created_at AS my_rating_created_at,
        dr.updated_at AS my_rating_updated_at
      FROM DeliveryAttendances da
      INNER JOIN Users u_res ON da.resident_id = u_res.user_id
      INNER JOIN Users u_prov ON da.provider_user_id = u_prov.user_id
      LEFT JOIN DeliveryRatings dr ON da.attendance_id = dr.attendance_id AND dr.rater_user_id = ?
      WHERE da.request_id = ? AND (da.resident_id = ? OR da.provider_user_id = ?)
      ORDER BY da.delivery_date DESC, da.attendance_id DESC;
      ''',
      [viewerId, requestId, viewerId, viewerId],
    );

    final attendances = result.map((raw) {
      final row = Map<String, dynamic>.from(raw);
      final formatted = AttendanceService.formatAttendanceRow(row)!;
      formatted['resident_name'] = row['resident_name'] ?? 'Resident';
      formatted['provider_name'] = row['provider_name'] ?? 'Provider';
      formatted['my_rating'] = row['my_rating_id'] != null
          ? RatingsService.formatRatingRow({
              'rating_id': row['my_rating_id'],
              'attendance_id': row['attendance_id'],
              'request_id': row['request_id'],
              'rater_user_id': viewerId,
              'ratee_user_id': row['resident_id'] == viewerId
                  ? row['provider_user_id']
                  : row['resident_id'],
              'rater_role': row['resident_id'] == viewerId ? 'RESIDENT' : 'PROVIDER',
              'service_name': row['service_name'],
              'delivery_date': row['delivery_date'],
              'stars': row['my_rating_stars'],
              'comment': row['my_rating_comment'],
              'created_at': row['my_rating_created_at'],
              'updated_at': row['my_rating_updated_at'],
            })
          : null;
      return formatted;
    }).toList();

    return LocalResponse(200, {
      'success': true,
      'request_id': requestId,
      'attendances': attendances,
    });
  }

  static LocalResponse getCalendar(
    Database db, {
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    final userId = int.tryParse((query['user_id'] ?? headers['x-user-id'] ?? '').toString());
    if (userId == null || userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid user_id query parameter is required.',
      });
    }
    final role = query['role'] ?? 'RESIDENT';
    final month = query['month'];
    final calendar = buildMonthlyAttendanceCalendar(
      db,
      userId: userId,
      role: role,
      month: month,
    );
    return LocalResponse(200, {'success': true, ...calendar});
  }
}
