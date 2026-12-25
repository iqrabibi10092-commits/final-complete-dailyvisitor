import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../db_manager.dart';
import '../helpers/app_helpers.dart';
import '../helpers/date_and_sharing_helpers.dart';
import '../helpers/schedule_helpers.dart';
import 'alternative_products_feature.dart';
import 'price_revisions_feature.dart';

class AttendanceStatuses {
  static const String scheduled = 'Scheduled';
  static const String awaitingResident = 'Awaiting Resident';
  static const String confirmed = 'Confirmed';
  static const String autoConfirmed = 'Auto-confirmed';
  static const String disputed = 'Disputed';
}

class AttendanceService {
  static const int defaultConfirmationTtlSeconds = 24 * 60 * 60;
  static bool _autoConfirmRunning = false;

  static String determinePaymentType(Map<String, dynamic> parsed) {
    final requestKind = (parsed['request_kind'] ?? 'Regular').toString();
    final serviceType =
        (parsed['service_type'] ?? (requestKind == 'Extra' ? 'One-Time' : 'Regular'))
            .toString();
    if (requestKind == 'Extra') return 'Extra';
    if (serviceType == 'One-Time' ||
        serviceType == 'One Time' ||
        serviceType == 'OneTime') {
      return 'OneTime';
    }
    return 'Monthly';
  }

  static Map<String, dynamic> extractDeliveryQuantityAndRate(
    Map<String, dynamic> srRow,
    String deliveryDateStr,
  ) {
    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(srRow['selected_days']);
    final paymentType = determinePaymentType(parsed);
    final srPrice = double.tryParse((srRow['service_price'] ?? 0).toString()) ?? 0.0;
    final spPrice = double.tryParse((srRow['unit_price'] ?? 0).toString()) ?? 0.0;
    final rawPrice = srPrice > 0 ? srPrice : spPrice;
    final unitPrice = rawPrice < 0 ? 0.0 : rawPrice;
    final priceUnit =
        (srRow['price_unit'] ?? srRow['subservice_unit'] ?? 'unit').toString().trim();

    var qty = 1.0;
    if (paymentType == 'Extra' && parsed['selected_dates'] is List) {
      for (final d in parsed['selected_dates'] as List) {
        if (d is Map &&
            JsonScheduleHelper.formatSqlDate(d['date']) == deliveryDateStr &&
            d['quantity'] != null) {
          qty = double.tryParse(d['quantity'].toString()) ?? 1.0;
          break;
        }
      }
    } else if (parsed['days'] is List && (parsed['days'] as List).isNotEmpty) {
      final days = parsed['days'] as List;
      final dayName = ExtraDatesHelper.getDayNameFromYmd(deliveryDateStr).toLowerCase();
      Map? matchingDay;
      for (final d in days) {
        if (d is Map &&
            (d['day_title'] ?? d['day'] ?? '').toString().trim().toLowerCase() ==
                dayName) {
          matchingDay = d;
          break;
        }
      }
      final dayObj = matchingDay ?? (days.first is Map ? days.first as Map : null);
      if (dayObj != null && dayObj['quantity'] != null) {
        qty = double.tryParse(dayObj['quantity'].toString()) ?? 1.0;
      }
    }

    if (!qty.isFinite || qty <= 0) qty = 1.0;

    return {
      'parsed': parsed,
      'paymentType': paymentType,
      'quantity': double.parse(qty.toStringAsFixed(2)),
      'unitPrice': double.parse(unitPrice.toStringAsFixed(2)),
      'priceUnit': priceUnit,
    };
  }

  static Map<String, dynamic>? formatAttendanceRow(Map<String, dynamic>? row) {
    if (row == null) return null;
    final deadlineIso = row['confirmation_deadline']?.toString();
    int? secondsRemaining;
    if (row['attendance_status'] == AttendanceStatuses.awaitingResident &&
        deadlineIso != null &&
        deadlineIso.isNotEmpty) {
      if (row['seconds_remaining'] != null) {
        final sr = int.tryParse(row['seconds_remaining'].toString()) ?? 0;
        secondsRemaining = sr < 0 ? 0 : sr;
      } else {
        final dlDt = DateTime.tryParse(deadlineIso)?.toUtc();
        if (dlDt != null) {
          final appNowMs =
              AppClockHelper.getCachedClockSnapshot()['effective_app_utc_ms'] as int;
          final diffSec = ((dlDt.millisecondsSinceEpoch - appNowMs) / 1000).floor();
          secondsRemaining = diffSec < 0 ? 0 : diffSec;
        }
      }
    }

    final qty = double.tryParse((row['billable_quantity'] ?? 1).toString()) ?? 1.0;
    final unitPrice = double.tryParse((row['unit_price'] ?? 0).toString()) ?? 0.0;
    final status = (row['attendance_status'] ?? '').toString();
    final isBillable =
        status == AttendanceStatuses.confirmed || status == AttendanceStatuses.autoConfirmed;

    final provConf = row['provider_confirmed'] == 1 || row['provider_confirmed'] == true;
    final resConfRaw = row['resident_confirmed'];
    final bool? resConf = resConfRaw == null
        ? null
        : (resConfRaw == 1 || resConfRaw == true);

    return {
      'attendance_id': row['attendance_id'],
      'request_id': row['request_id'],
      'resident_id': row['resident_id'],
      'provider_user_id': row['provider_user_id'],
      'sub_service_id': row['sub_service_id'],
      'service_name': row['service_name'] ?? 'Service',
      'delivery_date': JsonScheduleHelper.formatSqlDate(row['delivery_date']),
      'billable_quantity': qty,
      'unit_price': unitPrice,
      'price_unit': row['price_unit'] ?? 'unit',
      'applicable_charge':
          isBillable ? double.parse((qty * unitPrice).toStringAsFixed(2)) : 0,
      'projected_charge': double.parse((qty * unitPrice).toStringAsFixed(2)),
      'attendance_status': status,
      'attendance_counted': isBillable,
      'is_billable': isBillable,
      'confirmation_mode': status == AttendanceStatuses.confirmed
          ? 'Manual'
          : (status == AttendanceStatuses.autoConfirmed ? 'Automatic' : null),
      'provider_confirmed': provConf,
      'provider_confirmed_at': row['provider_confirmed_at']?.toString(),
      'resident_confirmed': resConf,
      'resident_confirmed_at': row['resident_confirmed_at']?.toString(),
      'confirmation_deadline': deadlineIso,
      'seconds_remaining': secondsRemaining,
      'auto_confirmed_at': row['auto_confirmed_at']?.toString(),
      'dispute_reason': row['dispute_reason'],
      'payment_id': row['payment_id'],
      'payment_status': row['payment_status'] ?? (isBillable ? 'Pending' : 'Not Billable'),
    };
  }

  static bool _insertNotificationIfMissing(
    Database db, {
    required int userId,
    int? senderUserId,
    required int requestId,
    required String deliveryDate,
    required String type,
    required String title,
    required String message,
  }) {
    final dup = db.select(
      '''
      SELECT notification_id FROM Notifications
      WHERE user_id = ? AND request_id = ? AND service_date = ? AND notification_type = ?
      LIMIT 1;
      ''',
      [userId, requestId, deliveryDate, type],
    );
    if (dup.isNotEmpty) return false;

    final nowIso = AppClockHelper.getAppNowIso(db);
    db.execute(
      '''
      INSERT INTO Notifications (
        user_id, sender_user_id, request_id, notification_type, title, message, is_read, created_at, service_date
      ) VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?);
      ''',
      [
        userId,
        senderUserId,
        requestId,
        type,
        title.length > 100 ? title.substring(0, 100) : title,
        message.length > 500 ? message.substring(0, 500) : message,
        nowIso,
        deliveryDate,
      ],
    );
    return true;
  }

  static int? syncBillablePaymentInTransaction(
    Database txDb,
    Map<String, dynamic> srRow,
    String deliveryDateStr,
  ) {
    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(srRow['selected_days']);
    final paymentType = determinePaymentType(parsed);
    final unitPrice = double.tryParse(
            (srRow['service_price'] ?? srRow['unit_price'] ?? 0).toString()) ??
        0.0;

    final attRes = txDb.select(
      '''
      SELECT attendance_id, billable_quantity, unit_price, attendance_status, payment_id
      FROM DeliveryAttendances
      WHERE request_id = ? AND delivery_date = ?;
      ''',
      [srRow['request_id'], deliveryDateStr],
    );
    if (attRes.isEmpty) return null;
    final att = attRes.first;
    final st = att['attendance_status']?.toString();
    if (st != AttendanceStatuses.confirmed && st != AttendanceStatuses.autoConfirmed) {
      return null;
    }

    final rawQty = double.tryParse(att['billable_quantity'].toString()) ?? 1.0;
    final qty = rawQty < 0.01 ? 0.01 : rawQty;
    final attRate = double.tryParse((att['unit_price'] ?? unitPrice).toString()) ?? 0.0;
    final singleAmount = double.parse((qty * attRate).toStringAsFixed(2));
    final nowIso = DateTime.now().toUtc().toIso8601String();
    int? paymentId;

    if (paymentType == 'Extra') {
      final existing = txDb.select(
        '''
        SELECT payment_id, status FROM Payments
        WHERE request_id = ? AND payment_type = 'Extra' AND service_date = ?;
        ''',
        [srRow['request_id'], deliveryDateStr],
      );
      if (existing.isNotEmpty) {
        paymentId = existing.first['payment_id'] as int;
      } else {
        final ins = txDb.select(
          '''
          INSERT INTO Payments (
            request_id, payment_type, billing_period_start, service_date,
            quantity, unit_price, amount, amount_paid, status, payment_method, created_at, updated_at
          ) VALUES (?, 'Extra', NULL, ?, ?, ?, ?, 0, 'Pending', 'Manual', ?, ?)
          RETURNING payment_id;
          ''',
          [srRow['request_id'], deliveryDateStr, qty, attRate, singleAmount, nowIso, nowIso],
        );
        paymentId = ins.first['payment_id'] as int;
      }
    } else if (paymentType == 'OneTime') {
      final existing = txDb.select(
        '''
        SELECT payment_id, status FROM Payments
        WHERE request_id = ? AND payment_type = 'OneTime';
        ''',
        [srRow['request_id']],
      );
      if (existing.isNotEmpty) {
        paymentId = existing.first['payment_id'] as int;
      } else {
        final ins = txDb.select(
          '''
          INSERT INTO Payments (
            request_id, payment_type, billing_period_start, service_date,
            quantity, unit_price, amount, amount_paid, status, payment_method, created_at, updated_at
          ) VALUES (?, 'OneTime', NULL, NULL, ?, ?, ?, 0, 'Pending', 'Manual', ?, ?)
          RETURNING payment_id;
          ''',
          [srRow['request_id'], qty, attRate, singleAmount, nowIso, nowIso],
        );
        paymentId = ins.first['payment_id'] as int;
      }
    } else {
      final monthPrefix = deliveryDateStr.substring(0, 7);
      final periodStart = '$monthPrefix-01';
      final sumRes = txDb.select(
        '''
        SELECT
          SUM(billable_quantity) AS total_qty,
          SUM(billable_quantity * unit_price) AS total_amt,
          COUNT(*) AS delivery_count
        FROM DeliveryAttendances
        WHERE request_id = ?
          AND substr(delivery_date, 1, 7) = ?
          AND attendance_status IN ('Confirmed', 'Auto-confirmed');
        ''',
        [srRow['request_id'], monthPrefix],
      );

      final totalQty = ((sumRes.first['total_qty'] as num?) ?? 0).toDouble();
      final totalAmt = double.parse(
        (((sumRes.first['total_amt'] as num?) ?? 0).toDouble()).toStringAsFixed(2),
      );
      if (totalQty > 0) {
        final effectiveUnitPrice =
            double.parse((totalAmt / totalQty).toStringAsFixed(2));
        final existingRows = txDb.select(
          '''
          SELECT payment_id, status, quantity, amount, amount_paid
          FROM Payments
          WHERE request_id = ? AND payment_type = 'Monthly' AND billing_period_start = ?
          ORDER BY payment_id ASC;
          ''',
          [srRow['request_id'], periodStart],
        );

        final pendingRow =
            existingRows.where((p) => p['status'] == 'Pending').firstOrNull;
        final settledQty = existingRows
            .where((p) => p['status'] == 'Paid')
            .fold<double>(0.0, (acc, p) => acc + ((p['quantity'] as num?)?.toDouble() ?? 0));
        final settledAmt = existingRows
            .where((p) => p['status'] == 'Paid')
            .fold<double>(0.0, (acc, p) => acc + ((p['amount'] as num?)?.toDouble() ?? 0));

        final remQty = double.parse(
          (totalQty - settledQty < 0 ? 0.0 : totalQty - settledQty).toStringAsFixed(2),
        );
        final remAmt = double.parse(
          (totalAmt - settledAmt < 0 ? 0.0 : totalAmt - settledAmt).toStringAsFixed(2),
        );

        if (pendingRow != null) {
          final updatedQty = remQty > 0 ? remQty : totalQty;
          final updatedAmt = remQty > 0 ? remAmt : totalAmt;
          final updatedUnit = updatedQty > 0
              ? double.parse((updatedAmt / updatedQty).toStringAsFixed(2))
              : effectiveUnitPrice;
          txDb.execute(
            '''
            UPDATE Payments
            SET quantity = ?, unit_price = ?, amount = ?, updated_at = ?
            WHERE payment_id = ?;
            ''',
            [updatedQty, updatedUnit, updatedAmt, nowIso, pendingRow['payment_id']],
          );
          paymentId = pendingRow['payment_id'] as int;
        } else if (existingRows.isEmpty || remQty > 0) {
          final insQty = existingRows.isEmpty ? totalQty : remQty;
          final insAmt = existingRows.isEmpty ? totalAmt : remAmt;
          final insUnit = insQty > 0
              ? double.parse((insAmt / insQty).toStringAsFixed(2))
              : effectiveUnitPrice;
          final ins = txDb.select(
            '''
            INSERT INTO Payments (
              request_id, payment_type, billing_period_start, service_date,
              quantity, unit_price, amount, amount_paid, status, payment_method, created_at, updated_at
            ) VALUES (?, 'Monthly', ?, NULL, ?, ?, ?, 0, 'Pending', 'Manual', ?, ?)
            RETURNING payment_id;
            ''',
            [srRow['request_id'], periodStart, insQty, insUnit, insAmt, nowIso, nowIso],
          );
          paymentId = ins.first['payment_id'] as int;
        } else {
          paymentId = existingRows.first['payment_id'] as int;
        }
      }
    }

    if (paymentId != null) {
      txDb.execute(
        'UPDATE DeliveryAttendances SET payment_id = ?, updated_at = ? WHERE attendance_id = ?;',
        [paymentId, nowIso, att['attendance_id']],
      );
    }
    return paymentId;
  }

  static Map<String, dynamic> markProviderCompleted(
    Database db, {
    required dynamic requestId,
    required dynamic deliveryDate,
    required dynamic providerUserId,
    String? reason,
    int? deadlineSeconds,
    bool deliverAsAlternative = false,
    int? alternativeSuggestionId,
    String? deliveredProductName,
  }) {
    final reqId = int.tryParse(requestId?.toString() ?? '');
    final provUserId = int.tryParse(providerUserId?.toString() ?? '');
    final dateStr = JsonScheduleHelper.formatSqlDate(deliveryDate);
    final ttl = (deadlineSeconds != null && deadlineSeconds > 0)
        ? deadlineSeconds
        : defaultConfirmationTtlSeconds;

    if (reqId == null ||
        reqId <= 0 ||
        provUserId == null ||
        provUserId <= 0 ||
        dateStr == null ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dateStr)) {
      return {
        'ok': false,
        'statusCode': 400,
        'message': 'Valid request_id, provider_user_id, and YYYY-MM-DD delivery_date are required.',
      };
    }

    return LocalDatabaseManager.instance.runInTransaction((txDb) {
      final reqRes = txDb.select(
        '''
        SELECT
          sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
          sr.start_date, sr.selected_days, sr.service_price, sr.price_unit,
          sr.status AS request_status,
          substr(sr.from_time, 1, 5) AS sr_from_time,
          substr(sr.to_time, 1, 5) AS sr_to_time,
          s.name AS subservice_name, s.service_name AS parent_service_name, s.unit AS subservice_unit,
          sp.unit_price, sp.user_id AS provider_user_id,
          u_prov.user_name AS provider_name, u_res.user_name AS resident_name
        FROM ServiceRequests sr
        INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
        INNER JOIN SubService s ON sr.sub_service_id = s.Id
        INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
        INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
        WHERE sr.request_id = ?
        LIMIT 1;
        ''',
        [reqId],
      );

      if (reqRes.isEmpty) {
        return {'ok': false, 'statusCode': 404, 'message': 'Service request not found.'};
      }

      final srRow = Map<String, dynamic>.from(reqRes.first);
      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(srRow['selected_days']);
      if (parsed['visit_statuses'] is! Map) {
        parsed['visit_statuses'] = <String, dynamic>{};
      }
      final visitStatuses = Map<String, dynamic>.from(parsed['visit_statuses'] as Map);
      final existingVisitEntry = visitStatuses[dateStr] is Map
          ? Map<String, dynamic>.from(visitStatuses[dateStr] as Map)
          : null;

      final isAssigned = srRow['provider_user_id'] == provUserId;
      final isAltAssigned = existingVisitEntry != null &&
          (existingVisitEntry['actual_provider_id'] == provUserId ||
              existingVisitEntry['proposed_provider_id'] == provUserId ||
              existingVisitEntry['alternative_provider_id'] == provUserId);

      if (!isAssigned && !isAltAssigned) {
        return {
          'ok': false,
          'statusCode': 403,
          'message': 'Unauthorized: you are not assigned to this service delivery.',
        };
      }

      final lc = parsed['subscription_lifecycle'];
      final lcState = lc is Map ? lc['state']?.toString() : null;
      if ((lcState == 'Paused' || lcState == 'Ended') &&
          (existingVisitEntry?['status'] == null)) {
        return {
          'ok': false,
          'statusCode': 400,
          'message': lcState == 'Ended'
              ? 'Cannot mark delivery complete: subscription has ended.'
              : 'Cannot mark delivery complete: subscription is paused.',
        };
      }

      final tpPauseRes = txDb.select(
        '''
        SELECT pause_id FROM TemporaryServicePauses
        WHERE request_id = ? AND status = 'Active' AND ? BETWEEN from_date AND to_date
        LIMIT 1;
        ''',
        [reqId, dateStr],
      );
      if ((existingVisitEntry != null && existingVisitEntry['status'] == 'Paused') ||
          tpPauseRes.isNotEmpty) {
        return {
          'ok': false,
          'statusCode': 400,
          'message': 'Cannot mark delivery complete: service is temporarily paused on this date.',
        };
      }

      final existingAttRes = txDb.select(
        'SELECT * FROM DeliveryAttendances WHERE request_id = ? AND delivery_date = ? LIMIT 1;',
        [reqId, dateStr],
      );

      final serviceDisplay =
          (srRow['subservice_name'] ?? srRow['parent_service_name'] ?? 'Service').toString();

      if (existingAttRes.isNotEmpty) {
        final existingAtt = Map<String, dynamic>.from(existingAttRes.first);
        final st = existingAtt['attendance_status']?.toString();
        if (st == AttendanceStatuses.awaitingResident) {
          return {
            'ok': true,
            'idempotent': true,
            'statusCode': 200,
            'message': 'Delivery already marked complete and awaiting resident confirmation.',
            'attendance': formatAttendanceRow(existingAtt),
          };
        }
        if (st == AttendanceStatuses.confirmed ||
            st == AttendanceStatuses.autoConfirmed ||
            st == AttendanceStatuses.disputed) {
          return {
            'ok': false,
            'statusCode': 409,
            'message': 'Delivery attendance is already finalized as $st.',
            'attendance': formatAttendanceRow(existingAtt),
          };
        }
      }

      final pricing = extractDeliveryQuantityAndRate(srRow, dateStr);
      final offeringIdForRate = PriceRevisionsHandler.resolveOfferingId(
            txDb,
            providerIdOrUserId: srRow['provider_id'],
            subServiceId: srRow['sub_service_id'],
          ) ??
          0;
      final revisedRate = offeringIdForRate > 0
          ? PriceRevisionsHandler.resolveEffectivePriceForDate(
              txDb,
              providerOfferingId: offeringIdForRate,
              dateStr: dateStr,
            )
          : null;
      var effectiveProductName = serviceDisplay;
      var effectiveUnitPrice = revisedRate ?? (pricing['unitPrice'] as double);

      // Enforce Alternative Product Approval gate inside the transaction.
      final altSuggestion = AlternativeProductsHandler.getSuggestionForDelivery(
        txDb,
        reqId,
        dateStr,
      );
      final altStatus = altSuggestion?['status']?.toString();
      final altName = (altSuggestion?['alternative_product_name'] ?? '')
          .toString()
          .trim();
      final requestedName = (deliveredProductName ?? '').toString().trim();
      final wantsAlternative = deliverAsAlternative ||
          alternativeSuggestionId != null ||
          (requestedName.isNotEmpty &&
              requestedName.toLowerCase() != serviceDisplay.toLowerCase());

      if (wantsAlternative) {
        if (altSuggestion == null) {
          return {
            'ok': false,
            'statusCode': 409,
            'message':
                'No approved alternative product exists for this delivery date.',
          };
        }
        if (altStatus == 'Pending') {
          return {
            'ok': false,
            'statusCode': 409,
            'message':
                'Resident approval is still pending for alternative product "$altName". Do not deliver the replacement yet.',
          };
        }
        if (altStatus == 'Rejected') {
          return {
            'ok': false,
            'statusCode': 409,
            'message':
                'Resident rejected alternative product "$altName". Deliver the original product or mark Unable.',
          };
        }
        if (alternativeSuggestionId != null &&
            (altSuggestion['suggestion_id'] as num?)?.toInt() !=
                alternativeSuggestionId) {
          return {
            'ok': false,
            'statusCode': 409,
            'message':
                'Alternative suggestion ID does not match the approved suggestion for this delivery.',
          };
        }
        if (requestedName.isNotEmpty &&
            requestedName.toLowerCase() != altName.toLowerCase()) {
          return {
            'ok': false,
            'statusCode': 409,
            'message':
                'Only the approved alternative "$altName" may be delivered for this date.',
          };
        }
        // Lock the APPROVED alternative's name and price for THIS delivery only.
        effectiveProductName = altName;
        effectiveUnitPrice =
            (altSuggestion['alternative_price'] as num).toDouble();
      } else if (altStatus == 'Approved' && altName.isNotEmpty) {
        // Guard: if client didn't explicitly flag original product, still allow
        // explicit original delivery; otherwise leave original name/price intact.
      }

      final appNow = AppClockHelper.getAppNow(txDb);
      final deadlineDt = appNow.add(Duration(seconds: ttl));
      final nowUtcIso = DateTime.now().toUtc().toIso8601String();
      final deadlineIso = deadlineDt.toIso8601String();

      late Map<String, dynamic> savedRow;
      if (existingAttRes.isEmpty) {
        final insRes = txDb.select(
          '''
          INSERT INTO DeliveryAttendances (
            request_id, resident_id, provider_user_id, sub_service_id, service_name,
            delivery_date, billable_quantity, unit_price, price_unit,
            attendance_status, provider_confirmed, provider_confirmed_at,
            confirmation_deadline, created_at, updated_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'Awaiting Resident', 1, ?, ?, ?, ?)
          RETURNING *;
          ''',
          [
            reqId,
            srRow['resident_id'],
            provUserId,
            srRow['sub_service_id'],
            effectiveProductName,
            dateStr,
            pricing['quantity'],
            effectiveUnitPrice,
            pricing['priceUnit'],
            nowUtcIso,
            deadlineIso,
            nowUtcIso,
            nowUtcIso,
          ],
        );
        savedRow = Map<String, dynamic>.from(insRes.first);
      } else {
        final updRes = txDb.select(
          '''
          UPDATE DeliveryAttendances
          SET provider_user_id = ?, service_name = ?, billable_quantity = ?, unit_price = ?,
              attendance_status = 'Awaiting Resident', provider_confirmed = 1,
              provider_confirmed_at = ?, confirmation_deadline = ?, updated_at = ?
          WHERE attendance_id = ?
          RETURNING *;
          ''',
          [
            provUserId,
            effectiveProductName,
            pricing['quantity'],
            effectiveUnitPrice,
            nowUtcIso,
            deadlineIso,
            nowUtcIso,
            existingAttRes.first['attendance_id'],
          ],
        );
        savedRow = Map<String, dynamic>.from(updRes.first);
      }

      savedRow['seconds_remaining'] = ttl;

      int? parseHhMmMin(dynamic raw) {
        final s = (raw ?? '').toString().trim();
        if (s.isEmpty) return null;
        final parts = s.split(':');
        if (parts.length < 2) return null;
        final h = int.tryParse(parts[0]);
        final m = int.tryParse(parts[1]);
        if (h == null || m == null) return null;
        return h * 60 + m;
      }

      final todayPktStr = AppClockHelper.getAppDateStr(txDb);
      final appTimePkt = AppClockHelper.getAppTimeString(txDb);
      final windowEndMin = parseHhMmMin(
        parsed['availability_end_time'] ?? srRow['sr_to_time'] ?? parsed['availability_start_time'] ?? srRow['sr_from_time'],
      );
      var delayMinutes = 0;
      if (dateStr.compareTo(todayPktStr) < 0) {
        delayMinutes = 1440;
      } else if (dateStr == todayPktStr && windowEndMin != null) {
        final nowMin = parseHhMmMin(appTimePkt);
        if (nowMin != null && nowMin > windowEndMin) {
          delayMinutes = nowMin - windowEndMin;
        }
      }
      final isDelayed = delayMinutes > 0;
      savedRow['is_delayed'] = isDelayed;
      savedRow['delay_minutes'] = delayMinutes;

      final holdPenaltyCount = (parsed['pending_hold_penalty_count'] as num?)?.toInt();
      if (holdPenaltyCount != null && holdPenaltyCount >= 2) {
        parsed.remove('pending_hold_penalty_count');
      }

      visitStatuses[dateStr] = {
        ...(existingVisitEntry ?? {}),
        'status': 'Completed',
        'attendance_status': AttendanceStatuses.awaitingResident,
        'provider_confirmed': true,
        'provider_confirmed_at': nowUtcIso,
        'confirmation_deadline': deadlineIso,
        'is_delayed': isDelayed,
        'delay_minutes': delayMinutes,
        'reason': reason,
        'actual_provider_id': provUserId,
        'updated_at': nowUtcIso,
        'completed_at': existingVisitEntry?['completed_at'] ?? nowUtcIso,
      };
      parsed['visit_statuses'] = visitStatuses;

      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsed), reqId],
      );

      if (isDelayed) {
        final existingProvAuto = txDb.select(
          '''
          SELECT rating_id FROM DeliveryRatings
          WHERE attendance_id = ? AND rater_user_id = ?
          LIMIT 1;
          ''',
          [savedRow['attendance_id'], srRow['resident_id']],
        );
        if (existingProvAuto.isEmpty &&
            srRow['resident_id'] != savedRow['provider_user_id']) {
          final autoStars = delayMinutes > 60 ? 2 : 3;
          final autoComment =
              'Auto-feedback: Delivery was delayed by $delayMinutes min(s).';
          txDb.execute(
            '''
            INSERT INTO DeliveryRatings (
              attendance_id, request_id, rater_user_id, ratee_user_id,
              rater_role, stars, comment, created_at, updated_at
            ) VALUES (?, ?, ?, ?, 'RESIDENT', ?, ?, ?, ?);
            ''',
            [
              savedRow['attendance_id'],
              reqId,
              srRow['resident_id'],
              savedRow['provider_user_id'],
              autoStars,
              autoComment,
              nowUtcIso,
              nowUtcIso,
            ],
          );
        }
      }

      if (holdPenaltyCount != null && holdPenaltyCount >= 2) {
        final existingResAuto = txDb.select(
          '''
          SELECT rating_id FROM DeliveryRatings
          WHERE attendance_id = ? AND rater_user_id = ?
          LIMIT 1;
          ''',
          [savedRow['attendance_id'], savedRow['provider_user_id']],
        );
        if (existingResAuto.isEmpty &&
            savedRow['provider_user_id'] != srRow['resident_id']) {
          final holdStars = holdPenaltyCount >= 4 ? 1 : 2;
          final holdComment =
              'Auto-feedback: Resident frequently held/stopped deliveries ($holdPenaltyCount time(s)).';
          txDb.execute(
            '''
            INSERT INTO DeliveryRatings (
              attendance_id, request_id, rater_user_id, ratee_user_id,
              rater_role, stars, comment, created_at, updated_at
            ) VALUES (?, ?, ?, ?, 'PROVIDER', ?, ?, ?, ?);
            ''',
            [
              savedRow['attendance_id'],
              reqId,
              savedRow['provider_user_id'],
              srRow['resident_id'],
              holdStars,
              holdComment,
              nowUtcIso,
              nowUtcIso,
            ],
          );
        }
      }

      final altCompInfo = AlternateAssignmentHelper.resolveAlternateAssignmentForDate(
        parsed,
        dateStr,
        srRow['resident_id'] as int?,
        srRow['provider_user_id'] as int?,
      );
      final splitRecipients =
          AlternateAssignmentHelper.resolveAllSplitRecipientsForDate(
        parsed,
        dateStr,
      );
      if (splitRecipients.isNotEmpty) {
        // Split Service rule: notify ONLY the split Alternates, each with
        // their OWN allocated quantity. Original Resident must NOT receive
        // delivery completion notifications.
        for (final splitEntry in splitRecipients) {
          final targetUid = int.tryParse(
            (splitEntry['recipient_user_id'] ?? '').toString(),
          );
          if (targetUid == null || targetUid <= 0) continue;
          final allocQty = (splitEntry['quantity'] ?? '').toString().trim();
          final qtyLabel = allocQty.isNotEmpty
              ? allocQty
              : '${pricing['quantity']} ${pricing['priceUnit']}';
          _insertNotificationIfMissing(
            txDb,
            userId: targetUid,
            senderUserId: provUserId,
            requestId: reqId,
            deliveryDate: dateStr,
            type: 'ServiceCompleted',
            title: 'Confirm Delivery Received',
            message:
                '${srRow['provider_name']} marked $serviceDisplay ($qtyLabel) complete for $dateStr. Please confirm Delivered or Not Delivered within 24 hours.',
          );
        }
      } else {
        final targets = <int>{srRow['resident_id'] as int};
        if (altCompInfo.hasAlternateRecipient &&
            altCompInfo.alternateRecipientUserId != null) {
          targets.add(altCompInfo.alternateRecipientUserId!);
        }

        for (final targetUid in targets) {
          _insertNotificationIfMissing(
            txDb,
            userId: targetUid,
            senderUserId: provUserId,
            requestId: reqId,
            deliveryDate: dateStr,
            type: 'ServiceCompleted',
            title: 'Confirm Delivery Received',
            message:
                '${srRow['provider_name']} marked $serviceDisplay (${pricing['quantity']} ${pricing['priceUnit']}) complete for $dateStr. Please confirm Delivered or Not Delivered within 24 hours.',
          );
        }
      }

      return {
        'ok': true,
        'statusCode': 200,
        'message': 'Delivery marked complete. Awaiting resident confirmation (24h window started).',
        'attendance': formatAttendanceRow(savedRow),
      };
    });
  }

  static Map<String, dynamic> confirmResidentDelivery(
    Database db, {
    required dynamic requestId,
    required dynamic deliveryDate,
    required dynamic residentUserId,
    required dynamic delivered,
    String? reason,
  }) {
    processExpiredConfirmations(db);

    final reqId = int.tryParse(requestId?.toString() ?? '');
    final resUserId = int.tryParse(residentUserId?.toString() ?? '');
    final dateStr = JsonScheduleHelper.formatSqlDate(deliveryDate);

    if (reqId == null ||
        reqId <= 0 ||
        resUserId == null ||
        resUserId <= 0 ||
        dateStr == null ||
        delivered is! bool) {
      return {
        'ok': false,
        'statusCode': 400,
        'message': 'Valid request_id, resident_user_id, delivery_date, and boolean delivered are required.',
      };
    }

    return LocalDatabaseManager.instance.runInTransaction((txDb) {
      final reqRes = txDb.select(
        '''
        SELECT
          sr.*, s.name AS subservice_name, s.service_name AS parent_service_name, s.unit AS subservice_unit,
          sp.unit_price, sp.user_id AS provider_user_id,
          u_res.user_name AS resident_name, u_prov.user_name AS provider_name
        FROM ServiceRequests sr
        INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
        INNER JOIN SubService s ON sr.sub_service_id = s.Id
        INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
        INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
        WHERE sr.request_id = ?
        LIMIT 1;
        ''',
        [reqId],
      );

      if (reqRes.isEmpty) {
        return {'ok': false, 'statusCode': 404, 'message': 'Service request not found.'};
      }
      final srRow = Map<String, dynamic>.from(reqRes.first);
      if (srRow['resident_id'] != resUserId) {
        return {
          'ok': false,
          'statusCode': 403,
          'message': 'Unauthorized: only the assigned resident can confirm this delivery.',
        };
      }

      final attRes = txDb.select(
        'SELECT * FROM DeliveryAttendances WHERE request_id = ? AND delivery_date = ? LIMIT 1;',
        [reqId, dateStr],
      );
      if (attRes.isEmpty ||
          (attRes.first['provider_confirmed'] != 1 &&
              attRes.first['provider_confirmed'] != true)) {
        return {
          'ok': false,
          'statusCode': 400,
          'message': 'Delivery cannot be confirmed before the provider marks it complete.',
        };
      }

      final currentAtt = Map<String, dynamic>.from(attRes.first);
      if (currentAtt['attendance_status'] != AttendanceStatuses.awaitingResident) {
        return {
          'ok': false,
          'statusCode': 409,
          'already_finalized': true,
          'message':
              'Delivery confirmation is already finalized as ${currentAtt['attendance_status']}.',
          'attendance': formatAttendanceRow(currentAtt),
        };
      }

      final targetStatus =
          delivered ? AttendanceStatuses.confirmed : AttendanceStatuses.disputed;
      final cleanReason = delivered
          ? null
          : ((reason ?? '').toString().trim().isNotEmpty
              ? reason.toString().trim()
              : 'Resident reported Not Delivered');
      final nowIso = DateTime.now().toUtc().toIso8601String();

      final updRes = txDb.select(
        '''
        UPDATE DeliveryAttendances
        SET attendance_status = ?, resident_confirmed = ?, resident_confirmed_at = ?,
            dispute_reason = ?, updated_at = ?
        WHERE attendance_id = ?
        RETURNING *;
        ''',
        [
          targetStatus,
          delivered ? 1 : 0,
          nowIso,
          cleanReason,
          nowIso,
          currentAtt['attendance_id'],
        ],
      );
      final updatedAtt = Map<String, dynamic>.from(updRes.first);

      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(srRow['selected_days']);
      if (parsed['visit_statuses'] is! Map) {
        parsed['visit_statuses'] = <String, dynamic>{};
      }
      final visitStatuses = Map<String, dynamic>.from(parsed['visit_statuses'] as Map);
      final prevV = visitStatuses[dateStr] is Map
          ? Map<String, dynamic>.from(visitStatuses[dateStr] as Map)
          : <String, dynamic>{};
      visitStatuses[dateStr] = {
        ...prevV,
        'status': delivered ? 'Completed' : 'Disputed',
        'attendance_status': targetStatus,
        'resident_confirmed': delivered,
        'resident_confirmed_at': nowIso,
        'dispute_reason': cleanReason,
        'updated_at': nowIso,
      };
      parsed['visit_statuses'] = visitStatuses;

      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsed), reqId],
      );

      int? paymentId;
      if (delivered) {
        paymentId = syncBillablePaymentInTransaction(txDb, srRow, dateStr);
        final wasDelayed = prevV['is_delayed'] == true;
        final delayMins = (prevV['delay_minutes'] as num?)?.toInt() ?? 0;
        if (wasDelayed) {
          final existingRating = txDb.select(
            '''
            SELECT rating_id FROM DeliveryRatings
            WHERE attendance_id = ? AND rater_user_id = ?
            LIMIT 1;
            ''',
            [currentAtt['attendance_id'], srRow['resident_id']],
          );
          if (existingRating.isEmpty) {
            final autoStars = delayMins > 60 ? 2 : 3;
            final autoComment =
                'Auto-feedback: Delivery was delayed${delayMins > 0 ? ' by $delayMins min(s)' : ''}.';
            txDb.execute(
              '''
              INSERT INTO DeliveryRatings (
                attendance_id, request_id, rater_user_id, ratee_user_id,
                rater_role, stars, comment, created_at, updated_at
              ) VALUES (?, ?, ?, ?, 'RESIDENT', ?, ?, ?, ?);
              ''',
              [
                currentAtt['attendance_id'],
                reqId,
                srRow['resident_id'],
                currentAtt['provider_user_id'],
                autoStars,
                autoComment,
                nowIso,
                nowIso,
              ],
            );
          }
        }
      }

      final serviceDisplay =
          (srRow['subservice_name'] ?? srRow['parent_service_name'] ?? 'Service').toString();
      final targetProviderId =
          (currentAtt['provider_user_id'] ?? srRow['provider_user_id']) as int;

      if (delivered) {
        _insertNotificationIfMissing(
          txDb,
          userId: targetProviderId,
          senderUserId: resUserId,
          requestId: reqId,
          deliveryDate: dateStr,
          type: 'AttendanceConfirmed',
          title: 'Delivery Confirmed by Resident',
          message:
              '${srRow['resident_name']} confirmed $serviceDisplay delivery on $dateStr as Received.',
        );
      } else {
        _insertNotificationIfMissing(
          txDb,
          userId: targetProviderId,
          senderUserId: resUserId,
          requestId: reqId,
          deliveryDate: dateStr,
          type: 'AttendanceDisputed',
          title: 'Delivery Disputed (Not Delivered)',
          message:
              '${srRow['resident_name']} reported $serviceDisplay on $dateStr as Not Delivered. Reason: $cleanReason',
        );
      }

      final finalAtt = formatAttendanceRow({...updatedAtt, 'payment_id': paymentId});
      return {
        'ok': true,
        'statusCode': 200,
        'message': delivered
            ? 'Delivery confirmed as Received. Attendance and charge finalized.'
            : 'Delivery marked as Not Delivered (Disputed). No charge applied.',
        'attendance': finalAtt,
        'payment_id': paymentId,
      };
    });
  }

  static List<Map<String, dynamic>> processExpiredConfirmations(Database db) {
    if (_autoConfirmRunning) return [];
    _autoConfirmRunning = true;
    final processed = <Map<String, dynamic>>[];

    try {
      final appNowIso = AppClockHelper.getAppNow(db).toIso8601String();
      final candidates = db.select(
        '''
        SELECT attendance_id, request_id, substr(delivery_date, 1, 10) AS delivery_date
        FROM DeliveryAttendances
        WHERE attendance_status = 'Awaiting Resident'
          AND provider_confirmed = 1
          AND confirmation_deadline IS NOT NULL
          AND confirmation_deadline <= ?
        ORDER BY confirmation_deadline ASC;
        ''',
        [appNowIso],
      );

      for (final cand in candidates) {
        try {
          LocalDatabaseManager.instance.runInTransaction((txDb) {
            final locked = txDb.select(
              '''
              SELECT
                da.*, sr.provider_id, sr.selected_days, sr.service_price,
                s.name AS subservice_name, s.service_name AS parent_service_name, s.unit AS subservice_unit,
                sp.unit_price AS sp_unit_price, sp.user_id AS sp_provider_user_id,
                u_res.user_name AS resident_name, u_prov.user_name AS provider_name
              FROM DeliveryAttendances da
              INNER JOIN ServiceRequests sr ON da.request_id = sr.request_id
              INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
              INNER JOIN SubService s ON sr.sub_service_id = s.Id
              INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
              INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
              WHERE da.attendance_id = ?
                AND da.attendance_status = 'Awaiting Resident'
                AND da.provider_confirmed = 1
                AND da.confirmation_deadline <= ?
              LIMIT 1;
              ''',
              [cand['attendance_id'], appNowIso],
            );

            if (locked.isEmpty) return;
            final row = Map<String, dynamic>.from(locked.first);
            final dateStr = JsonScheduleHelper.formatSqlDate(row['delivery_date'])!;
            final nowIso = DateTime.now().toUtc().toIso8601String();

            final upd = txDb.select(
              '''
              UPDATE DeliveryAttendances
              SET attendance_status = 'Auto-confirmed', auto_confirmed_at = ?, updated_at = ?
              WHERE attendance_id = ?
              RETURNING *;
              ''',
              [nowIso, nowIso, row['attendance_id']],
            );
            final updatedAtt = Map<String, dynamic>.from(upd.first);

            final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
            if (parsed['visit_statuses'] is! Map) {
              parsed['visit_statuses'] = <String, dynamic>{};
            }
            final visitStatuses = Map<String, dynamic>.from(parsed['visit_statuses'] as Map);
            final prevV = visitStatuses[dateStr] is Map
                ? Map<String, dynamic>.from(visitStatuses[dateStr] as Map)
                : <String, dynamic>{};
            visitStatuses[dateStr] = {
              ...prevV,
              'status': 'Completed',
              'attendance_status': AttendanceStatuses.autoConfirmed,
              'auto_confirmed_at': nowIso,
              'updated_at': nowIso,
            };
            parsed['visit_statuses'] = visitStatuses;

            txDb.execute(
              'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
              [jsonEncode(parsed), row['request_id']],
            );

            final srLike = {
              'request_id': row['request_id'],
              'selected_days': jsonEncode(parsed),
              'service_price': row['service_price'],
              'unit_price': row['sp_unit_price'],
              'price_unit': row['price_unit'],
              'subservice_unit': row['subservice_unit'],
            };
            final paymentId = syncBillablePaymentInTransaction(txDb, srLike, dateStr);
            final serviceDisplay =
                (row['subservice_name'] ?? row['parent_service_name'] ?? 'Service').toString();
            final providerUserId =
                (row['provider_user_id'] ?? row['sp_provider_user_id']) as int;

            _insertNotificationIfMissing(
              txDb,
              userId: row['resident_id'] as int,
              senderUserId: providerUserId,
              requestId: row['request_id'] as int,
              deliveryDate: dateStr,
              type: 'AttendanceAutoConfirmed',
              title: 'Delivery Auto-Confirmed',
              message:
                  '$serviceDisplay delivery on $dateStr was automatically confirmed as delivered after the 24-hour confirmation window.',
            );

            _insertNotificationIfMissing(
              txDb,
              userId: providerUserId,
              senderUserId: row['resident_id'] as int,
              requestId: row['request_id'] as int,
              deliveryDate: dateStr,
              type: 'AttendanceAutoConfirmed',
              title: 'Delivery Auto-Confirmed',
              message:
                  '$serviceDisplay delivery for ${row['resident_name']} on $dateStr was automatically confirmed after 24 hours.',
            );

            processed.add(formatAttendanceRow({...updatedAtt, 'payment_id': paymentId})!);
          });
        } catch (_) {}
      }
    } finally {
      _autoConfirmRunning = false;
    }

    return processed;
  }

  static void syncAllFinalizedPayments(Database db) {
    processExpiredConfirmations(db);
    final finalizedRes = db.select(
      '''
      SELECT DISTINCT da.request_id, substr(da.delivery_date, 1, 10) AS delivery_date,
             sr.selected_days, sr.service_price, sr.price_unit,
             sp.unit_price, s.unit AS subservice_unit
      FROM DeliveryAttendances da
      INNER JOIN ServiceRequests sr ON da.request_id = sr.request_id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      WHERE da.attendance_status IN ('Confirmed', 'Auto-confirmed')
        AND UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE');
      ''',
    );

    for (final row in finalizedRes) {
      try {
        LocalDatabaseManager.instance.runInTransaction((txDb) {
          syncBillablePaymentInTransaction(
            txDb,
            Map<String, dynamic>.from(row),
            row['delivery_date'].toString(),
          );
        });
      } catch (_) {}
    }
  }
}
