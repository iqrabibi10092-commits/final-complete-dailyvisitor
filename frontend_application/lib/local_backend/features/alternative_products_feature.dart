import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../helpers/app_helpers.dart';
import '../helpers/schedule_helpers.dart';
import 'attendance_tracking_feature.dart';
import 'price_revisions_feature.dart';
import 'temporary_pause_rules.dart';

/// Generic Alternative Product Approval handler for ALL service categories.
///
/// Allows a Service Provider to suggest a same-category replacement product for
/// one specific scheduled `(request_id, delivery_date)` occurrence and obtain
/// the Resident's explicit Approve / Reject decision BEFORE delivering the
/// replacement. Strictly Provider & Resident only (zero Admin involvement).
///
/// Never modifies `ServiceRequests`, `ServiceProviders.unit_price`, or
/// `ServicePriceRevisions`.
class AlternativeProductsHandler {
  static int? _parseAuthUserId(Map<String, String> headers) {
    final raw = (headers['x-user-id'] ?? headers['user-id'] ?? '').trim();
    final id = int.tryParse(raw);
    return (id != null && id > 0) ? id : null;
  }

  static Map<String, dynamic>? _loadUser(Database db, int userId) {
    final rows = db.select(
      'SELECT user_id, user_name, role FROM Users WHERE user_id = ? LIMIT 1;',
      [userId],
    );
    if (rows.isEmpty) return null;
    return Map<String, dynamic>.from(rows.first);
  }

  static String _roleOf(Map<String, dynamic> user) =>
      (user['role'] ?? '').toString().trim().toUpperCase();

  static T _runInTx<T>(Database db, T Function(Database txDb) action) {
    db.execute('BEGIN IMMEDIATE;');
    try {
      final result = action(db);
      db.execute('COMMIT;');
      return result;
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    }
  }

  static Map<String, dynamic>? _loadSubscriptionForCheck(
    Database db,
    int requestId,
  ) {
    final rows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
             sr.selected_days, sr.service_price, sr.price_unit, sr.status,
             s.name AS product_name, s.service_name AS service_category, s.unit AS subservice_unit,
             sp.provider_id AS offering_id, sp.user_id AS provider_user_id, sp.unit_price AS sp_unit_price,
             u_prov.user_name AS provider_name,
             u_res.user_name AS resident_name
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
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
      LEFT JOIN Users u_prov ON COALESCE(sp.user_id, sr.provider_id) = u_prov.user_id
      LEFT JOIN Users u_res ON sr.resident_id = u_res.user_id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (rows.isEmpty) return null;
    return Map<String, dynamic>.from(rows.first);
  }

  static double _resolveAuthoritativeOriginalPrice(
    Database db,
    Map<String, dynamic> sr,
    String deliveryDate,
  ) {
    final offeringId =
        PriceRevisionsHandler.resolveOfferingId(
          db,
          providerIdOrUserId: sr['offering_id'] ?? sr['provider_id'],
          subServiceId: sr['sub_service_id'],
        ) ??
        0;
    if (offeringId > 0) {
      final rev = PriceRevisionsHandler.resolveEffectivePriceForDate(
        db,
        providerOfferingId: offeringId,
        dateStr: deliveryDate,
      );
      if (rev != null && rev > 0) return rev;
    }
    final spPrice = (sr['sp_unit_price'] as num?)?.toDouble() ?? 0.0;
    final srPrice = (sr['service_price'] as num?)?.toDouble() ?? 0.0;
    if (srPrice > 0) return srPrice;
    return spPrice > 0 ? spPrice : 0.0;
  }

  static Map<String, dynamic>? formatRow(Map<String, dynamic>? row) {
    if (row == null) return null;
    return {
      'suggestion_id': row['suggestion_id'],
      'request_id': row['request_id'],
      'delivery_date': row['delivery_date']?.toString(),
      'provider_user_id': row['provider_user_id'],
      'resident_id': row['resident_id'],
      'service_category': row['service_category'],
      'original_sub_service_id': row['original_sub_service_id'],
      'original_product_name': row['original_product_name'],
      'alternative_sub_service_id': row['alternative_sub_service_id'],
      'alternative_product_name': row['alternative_product_name'],
      'quantity': (row['quantity'] as num?)?.toDouble() ?? 1.0,
      'price_unit': row['price_unit'] ?? '',
      'original_price': (row['original_price'] as num?)?.toDouble() ?? 0.0,
      'alternative_price': (row['alternative_price'] as num?)?.toDouble() ?? 0.0,
      'price_difference': (row['price_difference'] as num?)?.toDouble() ?? 0.0,
      'explanation': row['explanation'],
      'status': row['status']?.toString() ?? 'Pending',
      'created_at': row['created_at']?.toString(),
      'responded_at': row['responded_at']?.toString(),
    };
  }

  /// Helper used by attendance completion, visits, and notifications.
  /// Returns the active (`Pending` or `Approved`) suggestion first, or the most
  /// recent `Rejected` suggestion if no active one exists.
  static Map<String, dynamic>? getSuggestionForDelivery(
    Database db,
    int requestId,
    String deliveryDate,
  ) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(deliveryDate);
    if (cleanDate == null || requestId <= 0) return null;
    try {
      final rows = db.select(
        '''
        SELECT *
        FROM AlternativeProductSuggestions
        WHERE request_id = ? AND substr(delivery_date, 1, 10) = ?
        ORDER BY CASE
          WHEN status = 'Approved' THEN 0
          WHEN status = 'Pending' THEN 1
          ELSE 2 END, suggestion_id DESC
        LIMIT 1;
        ''',
        [requestId, cleanDate],
      );
      if (rows.isEmpty) return null;
      return formatRow(Map<String, dynamic>.from(rows.first));
    } catch (_) {
      return null;
    }
  }

  /// GET `/api/alternative-products/options?request_id=...&delivery_date=...`
  static LocalResponse getOptions(
    Database db, {
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null || _roleOf(user) != 'PROVIDER') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Only service providers can suggest alternative products.',
      });
    }

    final reqId = int.tryParse((query['request_id'] ?? '').trim());
    if (reqId == null || reqId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid request_id is required.',
      });
    }

    final sr = _loadSubscriptionForCheck(db, reqId);
    if (sr == null) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service subscription not found.',
      });
    }
    final provUid = (sr['provider_user_id'] as num?)?.toInt();
    if (provUid != authUid) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You do not own this subscription.',
      });
    }

    final deliveryDate =
        JsonScheduleHelper.formatSqlDate(query['delivery_date']) ??
        AppClockHelper.getAppTodayDateString(db);
    final category = (sr['service_category'] ?? '').toString().trim();
    final origSubId = (sr['sub_service_id'] as num).toInt();

    final optionsRows = db.select(
      '''
      SELECT s.Id AS sub_service_id, s.name AS product_name,
             s.service_name AS service_category, s.unit AS price_unit,
             MAX(sp.unit_price) AS provider_price,
             MAX(sp.is_active) AS is_active
      FROM ServiceProviders sp
      INNER JOIN SubService s ON sp.subservice_id = s.Id
      WHERE sp.user_id = ?
        AND LOWER(TRIM(s.service_name)) = LOWER(TRIM(?))
        AND s.Id <> ?
      GROUP BY s.Id, s.name, s.service_name, s.unit
      ORDER BY s.name ASC;
      ''',
      [authUid, category, origSubId],
    );

    final pricing = AttendanceService.extractDeliveryQuantityAndRate(
      sr,
      deliveryDate,
    );
    final originalPrice = _resolveAuthoritativeOriginalPrice(
      db,
      sr,
      deliveryDate,
    );

    return LocalResponse(200, {
      'success': true,
      'request_id': reqId,
      'delivery_date': deliveryDate,
      'service_category': category,
      'original_product': {
        'sub_service_id': origSubId,
        'product_name': sr['product_name'],
        'quantity': pricing['quantity'],
        'price_unit': sr['price_unit'] ?? sr['subservice_unit'] ?? 'unit',
        'original_price': originalPrice,
      },
      'options': optionsRows.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }

  /// POST `/api/alternative-products`
  static LocalResponse createSuggestion(
    Database db, {
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null || _roleOf(user) != 'PROVIDER') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Only service providers can suggest alternative products.',
      });
    }

    final reqId = int.tryParse((body['request_id'] ?? '').toString());
    final rawFrom = body['from_date'] ?? body['delivery_date'];
    final rawTo = body['to_date'] ?? rawFrom;
    final fromDate = JsonScheduleHelper.formatSqlDate(rawFrom);
    final toDate = JsonScheduleHelper.formatSqlDate(rawTo);
    final altSubIdRaw = body['alternative_sub_service_id'];
    final altSubId =
        altSubIdRaw != null ? int.tryParse(altSubIdRaw.toString()) : null;
    final altNameRaw = (body['alternative_product_name'] ?? '').toString().trim();
    final altPrice = double.tryParse(
      (body['alternative_price'] ?? '').toString(),
    );
    final explanation = (body['explanation'] ?? '').toString().trim();

    if (reqId == null || reqId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid request_id is required.',
      });
    }
    if (fromDate == null || toDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid delivery date range (YYYY-MM-DD) is required.',
      });
    }
    if (toDate.compareTo(fromDate) < 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'To Date cannot be before From Date.',
      });
    }
    final today = AppClockHelper.getAppTodayDateString(db);
    if (fromDate.compareTo(today) < 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Delivery dates cannot be in the past.',
      });
    }
    if (altPrice == null || altPrice < 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid alternative_price (>= 0) is required.',
      });
    }

    final sr = _loadSubscriptionForCheck(db, reqId);
    if (sr == null) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service subscription not found.',
      });
    }
    final provUid = (sr['provider_user_id'] as num?)?.toInt();
    if (provUid != authUid) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You do not own this subscription.',
      });
    }
    final srStatus = (sr['status'] ?? '').toString().trim().toUpperCase();
    if (srStatus != 'ACCEPTED' && srStatus != 'ACTIVE') {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Alternatives can only be suggested for active subscriptions.',
      });
    }

    final isSingleDay = fromDate == toDate;
    final fromDt = DateTime.parse(fromDate);
    final toDt = DateTime.parse(toDate);
    final candidateDates = <String>[];
    for (var d = fromDt;
        !d.isAfter(toDt) && candidateDates.length < 90;
        d = d.add(const Duration(days: 1))) {
      final ymd =
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      if (isSingleDay || TemporaryPauseService.isDateScheduledForRequest(sr, ymd)) {
        candidateDates.add(ymd);
      }
    }
    if (candidateDates.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message':
            'No scheduled delivery days fall within the selected date range.',
      });
    }

    // Enforce same-category + provider ownership restriction on server!
    final origCategory = (sr['service_category'] ?? '').toString().trim();
    final origSubId = (sr['sub_service_id'] as num).toInt();
    final origProductName = (sr['product_name'] ?? 'Service').toString().trim();
    String finalAltName = altNameRaw;

    if (altSubId != null && altSubId > 0) {
      final altRows = db.select(
        '''
        SELECT s.Id, s.name, s.service_name, sp.provider_id
        FROM SubService s
        INNER JOIN ServiceProviders sp
          ON sp.subservice_id = s.Id AND sp.user_id = ?
        WHERE s.Id = ?
        LIMIT 1;
        ''',
        [authUid, altSubId],
      );
      if (altRows.isEmpty) {
        return const LocalResponse(403, {
          'success': false,
          'message':
              'Alternative product must be one of your own registered service offerings.',
        });
      }
      final altCat = (altRows.first['service_name'] ?? '').toString().trim();
      if (altCat.toLowerCase() != origCategory.toLowerCase()) {
        return LocalResponse(400, {
          'success': false,
          'message':
              'Alternative product must belong to the same service category ($origCategory), not $altCat.',
        });
      }
      if (finalAltName.isEmpty) {
        finalAltName = (altRows.first['name'] ?? '').toString().trim();
      }
    }

    if (finalAltName.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Alternative product name/brand/edition is required.',
      });
    }

    final eligibleDates = <String>[];
    final skippedDates = <String>[];
    String? singleDayConflictMsg;
    for (final d in candidateDates) {
      final attCheck = db.select(
        '''
        SELECT attendance_status
        FROM DeliveryAttendances
        WHERE request_id = ? AND substr(delivery_date, 1, 10) = ?
        LIMIT 1;
        ''',
        [reqId, d],
      );
      if (attCheck.isNotEmpty) {
        final st = (attCheck.first['attendance_status'] ?? '').toString();
        if (st == 'Awaiting Resident' ||
            st == 'Confirmed' ||
            st == 'Auto-confirmed' ||
            st == 'Disputed') {
          skippedDates.add(d);
          if (isSingleDay) {
            singleDayConflictMsg =
                'Cannot suggest an alternative: delivery is already $st.';
          }
          continue;
        }
      }
      final activeConflict = db.select(
        '''
        SELECT status
        FROM AlternativeProductSuggestions
        WHERE request_id = ?
          AND substr(delivery_date, 1, 10) = ?
          AND status IN ('Pending', 'Approved')
        LIMIT 1;
        ''',
        [reqId, d],
      );
      if (activeConflict.isNotEmpty) {
        skippedDates.add(d);
        if (isSingleDay) {
          singleDayConflictMsg =
              'An active alternative product suggestion (${activeConflict.first['status']}) already exists for $d.';
        }
        continue;
      }
      eligibleDates.add(d);
    }

    if (eligibleDates.isEmpty) {
      return LocalResponse(409, {
        'success': false,
        'message': singleDayConflictMsg ??
            'All scheduled dates in the selected range already have an active suggestion or completed delivery.',
        'skipped_dates': skippedDates,
      });
    }

    final priceUnit =
        (sr['price_unit'] ?? sr['subservice_unit'] ?? 'unit').toString().trim();
    final residentId = (sr['resident_id'] as num).toInt();
    final providerName = (user['user_name'] ?? 'Provider').toString().trim();
    final nowIso = AppClockHelper.getAppNowIso(db);

    final createdList = _runInTx(db, (txDb) {
      final results = <Map<String, dynamic>>[];
      for (final d in eligibleDates) {
        final pricing = AttendanceService.extractDeliveryQuantityAndRate(sr, d);
        final qty = (pricing['quantity'] as num?)?.toDouble() ?? 1.0;
        final originalPrice = _resolveAuthoritativeOriginalPrice(txDb, sr, d);
        final priceDifference = double.parse(
          (altPrice - originalPrice).toStringAsFixed(2),
        );
        final diffSign = priceDifference >= 0 ? '+' : '';
        final notifTitle = 'Alternative Product Suggested';
        final notifMsgRaw =
            '$providerName suggested "$finalAltName" instead of "$origProductName" for $d '
            '(Qty: $qty $priceUnit, Original: Rs. ${originalPrice.toStringAsFixed(0)}, '
            'Alternative: Rs. ${altPrice.toStringAsFixed(0)}, Diff: ${diffSign}Rs. ${priceDifference.toStringAsFixed(0)}).'
            '${explanation.isNotEmpty ? ' Note: $explanation' : ''}';
        final notifMsg = notifMsgRaw.length > 495
            ? notifMsgRaw.substring(0, 495)
            : notifMsgRaw;

        final ins = txDb.select(
          '''
          INSERT INTO AlternativeProductSuggestions (
            request_id, delivery_date, provider_user_id, resident_id,
            service_category, original_sub_service_id, original_product_name,
            alternative_sub_service_id, alternative_product_name,
            quantity, price_unit, original_price, alternative_price, price_difference,
            explanation, status, created_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'Pending', ?)
          RETURNING *;
          ''',
          [
            reqId,
            d,
            authUid,
            residentId,
            origCategory,
            origSubId,
            origProductName,
            (altSubId != null && altSubId > 0) ? altSubId : null,
            finalAltName,
            qty,
            priceUnit,
            originalPrice,
            altPrice,
            priceDifference,
            explanation.isNotEmpty ? explanation : null,
            nowIso,
          ],
        );
        final created = Map<String, dynamic>.from(ins.first);
        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message,
            is_read, created_at, service_date, sender_user_id, related_notification_id
          ) VALUES (?, ?, 'AlternativeProposed', ?, ?, 0, ?, ?, ?, ?);
          ''',
          [
            residentId,
            reqId,
            notifTitle,
            notifMsg,
            nowIso,
            d,
            authUid,
            created['suggestion_id'],
          ],
        );
        results.add(created);
      }
      return results;
    });

    final formattedList =
        createdList.map((r) => formatRow(r)!).toList();
    return LocalResponse(201, {
      'success': true,
      'message': formattedList.length == 1
          ? 'Alternative product suggestion sent to resident for approval.'
          : 'Alternative product suggestions sent for ${formattedList.length} scheduled delivery date(s).',
      'suggestion': formattedList.first,
      'suggestions': formattedList,
      'created_dates': eligibleDates,
      'skipped_dates': skippedDates,
    });
  }

  /// POST `/api/alternative-products/:suggestionId/respond`
  static LocalResponse respondToSuggestion(
    Database db, {
    required int suggestionId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null || _roleOf(user) != 'RESIDENT') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Only the resident can approve or reject an alternative product.',
      });
    }

    final actionRaw = (body['action'] ?? '').toString().trim().toLowerCase();
    final isApprove = actionRaw == 'approve' || actionRaw == 'approved';
    final isReject = actionRaw == 'reject' || actionRaw == 'rejected';
    if (!isApprove && !isReject) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Action must be "approve" or "reject".',
      });
    }

    final rows = db.select(
      'SELECT * FROM AlternativeProductSuggestions WHERE suggestion_id = ? LIMIT 1;',
      [suggestionId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Alternative product suggestion not found.',
      });
    }
    final sugg = Map<String, dynamic>.from(rows.first);
    if ((sugg['resident_id'] as num).toInt() != authUid) {
      return const LocalResponse(403, {
        'success': false,
        'message':
            'Unauthorized: You can only respond to your own delivery suggestions.',
      });
    }
    if ((sugg['status'] ?? '').toString() != 'Pending') {
      return LocalResponse(409, {
        'success': false,
        'message':
            'This suggestion has already been ${sugg['status']}.',
      });
    }

    final newStatus = isApprove ? 'Approved' : 'Rejected';
    final notifType = isApprove ? 'AlternativeAccepted' : 'AlternativeRejected';
    final notifTitle = isApprove
        ? 'Alternative Product Approved'
        : 'Alternative Product Rejected';
    final residentName = (user['user_name'] ?? 'Resident').toString().trim();
    final altName = (sugg['alternative_product_name'] ?? 'alternative')
        .toString()
        .trim();
    final origName = (sugg['original_product_name'] ?? 'original')
        .toString()
        .trim();
    final dDate = (sugg['delivery_date'] ?? '').toString();
    final notifMsg = isApprove
        ? '$residentName approved "$altName" instead of "$origName" for $dDate.'
        : '$residentName rejected "$altName" for $dDate. Do not deliver the replacement.';
    final nowIso = AppClockHelper.getAppNowIso(db);

    final updated = _runInTx(db, (txDb) {
      final upd = txDb.select(
        '''
        UPDATE AlternativeProductSuggestions
        SET status = ?, responded_at = ?
        WHERE suggestion_id = ?
        RETURNING *;
        ''',
        [newStatus, nowIso, suggestionId],
      );
      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message,
          is_read, created_at, service_date, sender_user_id, related_notification_id
        ) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?);
        ''',
        [
          sugg['provider_user_id'],
          sugg['request_id'],
          notifType,
          notifTitle,
          notifMsg,
          nowIso,
          dDate,
          authUid,
          suggestionId,
        ],
      );
      return Map<String, dynamic>.from(upd.first);
    });

    return LocalResponse(200, {
      'success': true,
      'message': isApprove
          ? 'Alternative product approved for $dDate.'
          : 'Alternative product rejected for $dDate.',
      'suggestion': formatRow(updated),
    });
  }

  /// GET `/api/alternative-products/for-delivery?request_id=...&delivery_date=...`
  static LocalResponse getForDelivery(
    Database db, {
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final reqId = int.tryParse((query['request_id'] ?? '').trim());
    final cleanDate = JsonScheduleHelper.formatSqlDate(query['delivery_date']);
    if (reqId == null || reqId <= 0 || cleanDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid request_id and delivery_date are required.',
      });
    }

    final sr = _loadSubscriptionForCheck(db, reqId);
    if (sr == null) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service subscription not found.',
      });
    }
    final resUid = (sr['resident_id'] as num?)?.toInt();
    final provUid = (sr['provider_user_id'] as num?)?.toInt();
    if (authUid != resUid && authUid != provUid) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized to view suggestions for this delivery.',
      });
    }

    final sugg = getSuggestionForDelivery(db, reqId, cleanDate);
    return LocalResponse(200, {
      'success': true,
      'suggestion': sugg,
    });
  }
}
