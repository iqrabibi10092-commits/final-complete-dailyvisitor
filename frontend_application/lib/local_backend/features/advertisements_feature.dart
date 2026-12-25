import 'package:sqlite3/sqlite3.dart';

import '../../services/ad_feature_config.dart';
import '../api_router.dart';
import '../db_manager.dart';
import '../helpers/app_helpers.dart';

class AdvertisementsHandler {
  static const String statusPendingReview = 'Pending Admin Review';
  static const String statusWaitingPayment = 'Waiting for Demo Payment';
  static const String statusPaymentSubmitted =
      'Payment Submitted — Waiting for Admin Approval';
  static const String statusActive = 'Active';
  static const String statusRejected = 'Rejected';
  static const String statusPaymentRejected = 'Payment Rejected';
  static const String statusExpired = 'Expired';

  static const LocalResponse _disabledResponse = LocalResponse(403, {
    'success': false,
    'feature_enabled': false,
    'message': 'Admin and Advertisement features are currently disabled.',
  });

  static int? _extractUserId(
    Map<String, String> headers,
    Map<String, dynamic> body, [
    Map<String, String>? query,
  ]) {
    final raw = headers['x-user-id'] ??
        body['admin_user_id'] ??
        body['user_id'] ??
        body['provider_user_id'] ??
        body['resident_user_id'] ??
        query?['user_id'] ??
        query?['resident_id'];
    final id = int.tryParse((raw ?? '').toString().trim());
    return (id != null && id > 0) ? id : null;
  }

  static bool _isAdmin(Database db, int? userId) {
    if (userId == null || userId <= 0) return false;
    final rows = db.select(
      'SELECT role FROM Users WHERE user_id = ? LIMIT 1;',
      [userId],
    );
    if (rows.isEmpty) return false;
    return (rows.first['role'] ?? '').toString().trim().toUpperCase() == 'ADMIN';
  }

  static int? _findAdminUserId(Database db) {
    final rows = db.select(
      "SELECT user_id FROM Users WHERE UPPER(role) = 'ADMIN' ORDER BY user_id ASC LIMIT 1;",
    );
    if (rows.isEmpty) return null;
    return rows.first['user_id'] as int;
  }

  static void _notifyUser(
    Database txDb, {
    required int userId,
    required String type,
    required String title,
    required String message,
    required String nowIso,
    int? senderUserId,
    int? relatedId,
  }) {
    txDb.execute(
      '''
      INSERT INTO Notifications (
        user_id, notification_type, title, message, is_read, created_at,
        sender_user_id, related_notification_id
      ) VALUES (?, ?, ?, ?, 0, ?, ?, ?);
      ''',
      [userId, type, title, message, nowIso, senderUserId, relatedId],
    );
  }

  /// Lazily marks elapsed active campaigns as Expired without deleting history
  /// or altering original Provider services / Resident subscriptions.
  static void expireElapsedCampaigns(Database db) {
    final nowIso = AppClockHelper.getAppNowIso(db);
    final nowDt = DateTime.tryParse(nowIso)?.toUtc() ?? DateTime.now().toUtc();
    final activeRows = db.select(
      "SELECT ad_request_id, expires_at FROM AdvertisementRequests WHERE status = ? AND expires_at IS NOT NULL;",
      [statusActive],
    );
    for (final row in activeRows) {
      final exp = DateTime.tryParse(row['expires_at'].toString())?.toUtc();
      if (exp != null && !exp.isAfter(nowDt)) {
        db.execute(
          'UPDATE AdvertisementRequests SET status = ?, updated_at = ? WHERE ad_request_id = ?;',
          [statusExpired, nowIso, row['ad_request_id']],
        );
      }
    }
  }

  // ============================================================
  // SETTINGS (GET /api/ads/settings, PUT /api/ads/settings)
  // ============================================================
  static LocalResponse getSettings(Database db) {
    expireElapsedCampaigns(db);
    if (!isAdsFeatureEnabled) {
      return const LocalResponse(200, {
        'success': true,
        'feature_enabled': false,
        'settings': {
          'price_per_day': null,
          'daily_display_limit': 2,
          'pricing_available': false,
        },
      });
    }
    final rows = db.select(
      'SELECT settings_id, price_per_day, daily_display_limit, updated_at, updated_by_admin_id FROM AdSettings WHERE settings_id = 1 LIMIT 1;',
    );
    if (rows.isEmpty) {
      return const LocalResponse(200, {
        'success': true,
        'settings': {
          'price_per_day': null,
          'daily_display_limit': 2,
          'pricing_available': false,
        },
        'feature_enabled': true,
      });
    }
    final r = rows.first;
    final price = (r['price_per_day'] as num?)?.toDouble();
    final limit = (r['daily_display_limit'] as num?)?.toInt() ?? 2;
    return LocalResponse(200, {
      'success': true,
      'settings': {
        'price_per_day': price,
        'daily_display_limit': limit,
        'pricing_available': price != null && price > 0,
        'updated_at': r['updated_at'],
        'updated_by_admin_id': r['updated_by_admin_id'],
      },
      'feature_enabled': isAdsFeatureEnabled,
    });
  }

  static LocalResponse updateSettings(
    Database db, {
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    if (!isAdsFeatureEnabled) return _disabledResponse;
    final adminId = _extractUserId(headers, body);
    if (!_isAdmin(db, adminId)) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: Only Admin can update advertisement settings.',
      });
    }

    final price = double.tryParse((body['price_per_day'] ?? '').toString());
    final limit = int.tryParse((body['daily_display_limit'] ?? '').toString());
    if (price == null || price <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Advertisement price per day must be greater than 0.',
      });
    }
    if (limit == null || limit < 1 || limit > 50) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Daily ad display limit must be between 1 and 50.',
      });
    }

    final nowIso = AppClockHelper.getAppNowIso(db);
    db.execute(
      '''
      INSERT INTO AdSettings (settings_id, price_per_day, daily_display_limit, updated_at, updated_by_admin_id)
      VALUES (1, ?, ?, ?, ?)
      ON CONFLICT(settings_id) DO UPDATE SET
        price_per_day = excluded.price_per_day,
        daily_display_limit = excluded.daily_display_limit,
        updated_at = excluded.updated_at,
        updated_by_admin_id = excluded.updated_by_admin_id;
      ''',
      [price, limit, nowIso, adminId],
    );

    return getSettings(db);
  }

  // ============================================================
  // PROVIDER REQUESTS AN ADVERTISEMENT
  // ============================================================
  static LocalResponse createAdRequest(
    Database db, {
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    expireElapsedCampaigns(db);
    if (!isAdsFeatureEnabled) return _disabledResponse;
    final providerUserId = _extractUserId(headers, body);
    final offeringId = int.tryParse(
      (body['provider_offering_id'] ?? body['provider_id'] ?? '').toString(),
    );
    final durationDays = int.tryParse((body['duration_days'] ?? '').toString());

    if (providerUserId == null || offeringId == null || offeringId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid provider user ID and service ID are required.',
      });
    }
    if (durationDays == null || durationDays < 1 || durationDays > 365) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Duration must be between 1 and 365 days.',
      });
    }

    // Check pricing availability
    final settingsRes = db.select(
      'SELECT price_per_day FROM AdSettings WHERE settings_id = 1 LIMIT 1;',
    );
    final ratePerDay = settingsRes.isNotEmpty
        ? (settingsRes.first['price_per_day'] as num?)?.toDouble()
        : null;
    if (ratePerDay == null || ratePerDay <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Advertisement pricing is not available yet.',
      });
    }

    // Verify offering belongs to provider and is active
    final spRows = db.select(
      '''
      SELECT sp.provider_id, sp.user_id, sp.subservice_id, sp.is_active,
             s.name AS subservice_name, s.service_name,
             u.user_name AS provider_name
      FROM ServiceProviders sp
      INNER JOIN SubService s ON sp.subservice_id = s.Id
      INNER JOIN Users u ON sp.user_id = u.user_id
      WHERE sp.provider_id = ? AND sp.user_id = ?
      LIMIT 1;
      ''',
      [offeringId, providerUserId],
    );
    if (spRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service offering not found for this provider.',
      });
    }
    final sp = spRows.first;
    if (sp['is_active'] != 1 && sp['is_active'] != true) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Only active services can request an advertisement.',
      });
    }

    // Prevent duplicate active/pending requests for the exact same offering
    final dup = db.select(
      '''
      SELECT ad_request_id, status
      FROM AdvertisementRequests
      WHERE provider_offering_id = ?
        AND status IN (?, ?, ?, ?, ?)
      LIMIT 1;
      ''',
      [
        offeringId,
        statusPendingReview,
        statusWaitingPayment,
        statusPaymentSubmitted,
        statusPaymentRejected,
        statusActive,
      ],
    );
    if (dup.isNotEmpty) {
      return LocalResponse(409, {
        'success': false,
        'message':
            'An advertisement request for this service is already in status: ${dup.first['status']}.',
      });
    }

    final calculatedAmount =
        double.parse((ratePerDay * durationDays).toStringAsFixed(2));
    final nowIso = AppClockHelper.getAppNowIso(db);
    final svcLabel =
        (sp['subservice_name'] ?? sp['service_name'] ?? 'Service').toString();
    final provName = (sp['provider_name'] ?? 'Provider').toString();

    final createdId = LocalDatabaseManager.instance.runInTransaction((txDb) {
      final ins = txDb.select(
        '''
        INSERT INTO AdvertisementRequests (
          provider_user_id, provider_offering_id, subservice_id,
          duration_days, rate_per_day_snapshot, calculated_amount,
          final_amount, status, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        RETURNING ad_request_id;
        ''',
        [
          providerUserId,
          offeringId,
          sp['subservice_id'],
          durationDays,
          ratePerDay,
          calculatedAmount,
          calculatedAmount,
          statusPendingReview,
          nowIso,
          nowIso,
        ],
      );
      final reqId = ins.first['ad_request_id'] as int;

      final adminId = _findAdminUserId(txDb);
      if (adminId != null) {
        _notifyUser(
          txDb,
          userId: adminId,
          type: 'AdRequestSubmitted',
          title: 'New Advertisement Request',
          message:
              '$provName requested a $durationDays-day advertisement for $svcLabel (Amount: Rs. ${_fmtAmount(calculatedAmount)}).',
          nowIso: nowIso,
          senderUserId: providerUserId,
          relatedId: reqId,
        );
      }
      return reqId;
    });

    return LocalResponse(201, {
      'success': true,
      'ad_request_id': createdId,
      'status': statusPendingReview,
      'duration_days': durationDays,
      'rate_per_day': ratePerDay,
      'calculated_amount': calculatedAmount,
      'message':
          'Advertisement request sent for Admin review. No money is transferred through this app.',
    });
  }

  // ============================================================
  // LIST REQUESTS (Admin sees all; Provider sees own)
  // ============================================================
  static LocalResponse listRequests(
    Database db, {
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    expireElapsedCampaigns(db);
    if (!isAdsFeatureEnabled) return _disabledResponse;
    final userId = _extractUserId(headers, const {}, query);
    if (userId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authenticated user ID is required.',
      });
    }
    final isAdminUser = _isAdmin(db, userId);

    final rows = db.select(
      '''
      SELECT
        ar.*,
        u.user_name AS provider_name,
        u.user_image AS provider_image,
        s.name AS subservice_name,
        s.service_name,
        sp.service_radius_km,
        sp.unit_price,
        sp.is_active AS service_is_active,
        (
          SELECT ap.ad_payment_id FROM AdvertisementPayments ap
          WHERE ap.ad_request_id = ar.ad_request_id
          ORDER BY ap.ad_payment_id DESC LIMIT 1
        ) AS latest_payment_id,
        (
          SELECT ap.status FROM AdvertisementPayments ap
          WHERE ap.ad_request_id = ar.ad_request_id
          ORDER BY ap.ad_payment_id DESC LIMIT 1
        ) AS latest_payment_status,
        (
          SELECT ap.admin_note FROM AdvertisementPayments ap
          WHERE ap.ad_request_id = ar.ad_request_id
          ORDER BY ap.ad_payment_id DESC LIMIT 1
        ) AS latest_payment_note
      FROM AdvertisementRequests ar
      INNER JOIN Users u ON ar.provider_user_id = u.user_id
      INNER JOIN SubService s ON ar.subservice_id = s.Id
      INNER JOIN ServiceProviders sp ON ar.provider_offering_id = sp.provider_id
      ${isAdminUser ? '' : 'WHERE ar.provider_user_id = ?'}
      ORDER BY ar.ad_request_id DESC;
      ''',
      isAdminUser ? const [] : [userId],
    );

    final list = rows.map((r) => Map<String, dynamic>.from(r)).toList();
    return LocalResponse(200, {
      'success': true,
      'requests': list,
      'count': list.length,
    });
  }

  // ============================================================
  // ADMIN REVIEWS REQUEST (Request Demo Payment / Reject)
  // ============================================================
  static LocalResponse adminReviewRequest(
    Database db, {
    required int adRequestId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    expireElapsedCampaigns(db);
    if (!isAdsFeatureEnabled) return _disabledResponse;
    final adminId = _extractUserId(headers, body);
    if (!_isAdmin(db, adminId)) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: Only Admin can review advertisement requests.',
      });
    }

    final action = (body['action'] ?? '').toString().trim().toLowerCase();
    final adminMsg = (body['message'] ?? body['admin_message'] ?? '').toString().trim();

    final rows = db.select(
      '''
      SELECT ar.*, s.name AS subservice_name, s.service_name
      FROM AdvertisementRequests ar
      INNER JOIN SubService s ON ar.subservice_id = s.Id
      WHERE ar.ad_request_id = ?
      LIMIT 1;
      ''',
      [adRequestId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Advertisement request not found.',
      });
    }
    final req = rows.first;
    if (req['status'] != statusPendingReview) {
      return LocalResponse(409, {
        'success': false,
        'message':
            'This request is already in status: ${req['status']}.',
      });
    }

    final nowIso = AppClockHelper.getAppNowIso(db);
    final svcLabel =
        (req['subservice_name'] ?? req['service_name'] ?? 'Service').toString();
    // Rule 1: Final demo amount remains FIXED at rate_per_day_snapshot * duration_days.
    final fixedAmount = (req['calculated_amount'] as num).toDouble();

    if (action == 'reject') {
      LocalDatabaseManager.instance.runInTransaction((txDb) {
        txDb.execute(
          '''
          UPDATE AdvertisementRequests
          SET status = ?, admin_message = ?, updated_at = ?
          WHERE ad_request_id = ?;
          ''',
          [
            statusRejected,
            adminMsg.isNotEmpty ? adminMsg : null,
            nowIso,
            adRequestId,
          ],
        );
        _notifyUser(
          txDb,
          userId: req['provider_user_id'] as int,
          type: 'AdRejected',
          title: 'Advertisement Request Rejected',
          message:
              'Admin rejected your advertisement request for $svcLabel.${adminMsg.isNotEmpty ? ' Reason: $adminMsg' : ''}',
          nowIso: nowIso,
          senderUserId: adminId,
          relatedId: adRequestId,
        );
      });
      return const LocalResponse(200, {
        'success': true,
        'status': statusRejected,
        'message': 'Advertisement request rejected.',
      });
    }

    if (action == 'accept' || action == 'request_payment') {
      LocalDatabaseManager.instance.runInTransaction((txDb) {
        txDb.execute(
          '''
          UPDATE AdvertisementRequests
          SET status = ?, final_amount = ?, admin_message = ?, updated_at = ?
          WHERE ad_request_id = ?;
          ''',
          [
            statusWaitingPayment,
            fixedAmount,
            adminMsg.isNotEmpty ? adminMsg : null,
            nowIso,
            adRequestId,
          ],
        );
        final detailLines = <String>[
          'Your advertisement request for $svcLabel has been accepted. Please submit your payment confirmation.',
          'Service: $svcLabel',
          'Duration: ${req['duration_days']} days',
          'Amount: Rs. ${_fmtAmount(fixedAmount)}',
          if (adminMsg.isNotEmpty) 'Admin Note: $adminMsg',
        ];
        _notifyUser(
          txDb,
          userId: req['provider_user_id'] as int,
          type: 'AdPaymentRequested',
          title: 'Payment Required',
          message: detailLines.join('\n'),
          nowIso: nowIso,
          senderUserId: adminId,
          relatedId: adRequestId,
        );
      });
      return LocalResponse(200, {
        'success': true,
        'status': statusWaitingPayment,
        'final_amount': fixedAmount,
        'message': 'Payment request sent to provider.',
      });
    }

    return const LocalResponse(400, {
      'success': false,
      'message': "Action must be 'accept' or 'reject'.",
    });
  }

  // ============================================================
  // VIRTUAL WALLET (OFFLINE, PROVIDER-ISOLATED, NO REAL MONEY)
  // ============================================================
  static double _ensureAndReadWalletBalance(Database db, int userId, String nowIso) {
    db.execute(
      '''
      INSERT OR IGNORE INTO VirtualWallets (user_id, balance, updated_at)
      VALUES (?, 0, ?);
      ''',
      [userId, nowIso],
    );
    final rows = db.select(
      'SELECT balance FROM VirtualWallets WHERE user_id = ? LIMIT 1;',
      [userId],
    );
    return rows.isNotEmpty
        ? ((rows.first['balance'] as num?)?.toDouble() ?? 0.0)
        : 0.0;
  }

  static LocalResponse getWallet(
    Database db, {
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    if (!isAdsFeatureEnabled) return _disabledResponse;
    final userId = _extractUserId(headers, const {}, query);
    if (userId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authenticated user ID is required.',
      });
    }
    final nowIso = AppClockHelper.getAppNowIso(db);
    final balance = _ensureAndReadWalletBalance(db, userId, nowIso);
    final txns = db
        .select(
          '''
          SELECT txn_id, ad_request_id, ad_payment_id, txn_type, amount, balance_after, note, created_at
          FROM VirtualWalletTransactions
          WHERE user_id = ?
          ORDER BY txn_id DESC
          LIMIT 25;
          ''',
          [userId],
        )
        .map((r) => Map<String, dynamic>.from(r))
        .toList();
    return LocalResponse(200, {
      'success': true,
      'user_id': userId,
      'balance': balance,
      'transactions': txns,
    });
  }

  static LocalResponse addWalletBalance(
    Database db, {
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    if (!isAdsFeatureEnabled) return _disabledResponse;
    final userId = _extractUserId(headers, body);
    if (userId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authenticated user ID is required.',
      });
    }
    final userRows = db.select(
      'SELECT user_id, role FROM Users WHERE user_id = ? LIMIT 1;',
      [userId],
    );
    if (userRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found.',
      });
    }

    final amount = double.tryParse((body['amount'] ?? '').toString().trim());
    if (amount == null || amount.isNaN || amount.isInfinite || amount <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Please enter a valid positive amount.',
      });
    }
    final roundedAmount = double.parse(amount.toStringAsFixed(2));
    final nowIso = AppClockHelper.getAppNowIso(db);

    final newBalance = LocalDatabaseManager.instance.runInTransaction((txDb) {
      final cur = _ensureAndReadWalletBalance(txDb, userId, nowIso);
      final updated = double.parse((cur + roundedAmount).toStringAsFixed(2));
      txDb.execute(
        '''
        UPDATE VirtualWallets
        SET balance = ?, updated_at = ?
        WHERE user_id = ?;
        ''',
        [updated, nowIso, userId],
      );
      txDb.execute(
        '''
        INSERT INTO VirtualWalletTransactions (
          user_id, txn_type, amount, balance_after, note, created_at
        ) VALUES (?, 'TOP_UP', ?, ?, 'Virtual funds added locally', ?);
        ''',
        [userId, roundedAmount, updated, nowIso],
      );
      return updated;
    });

    return LocalResponse(200, {
      'success': true,
      'user_id': userId,
      'added_amount': roundedAmount,
      'balance': newBalance,
      'message':
          'Added Rs. ${_fmtAmount(roundedAmount)} to your virtual wallet. No real money is transferred.',
    });
  }

  static LocalResponse getPaymentSummary(
    Database db, {
    required int adRequestId,
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    expireElapsedCampaigns(db);
    if (!isAdsFeatureEnabled) return _disabledResponse;
    final providerUserId = _extractUserId(headers, const {}, query);
    if (providerUserId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authenticated user ID is required.',
      });
    }
    final rows = db.select(
      '''
      SELECT ar.*, s.name AS subservice_name, s.service_name
      FROM AdvertisementRequests ar
      INNER JOIN SubService s ON ar.subservice_id = s.Id
      WHERE ar.ad_request_id = ?
      LIMIT 1;
      ''',
      [adRequestId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Advertisement request not found.',
      });
    }
    final req = rows.first;
    if (req['provider_user_id'] != providerUserId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You do not own this advertisement request.',
      });
    }
    final amount =
        ((req['final_amount'] ?? req['calculated_amount']) as num).toDouble();
    final durationDays = (req['duration_days'] as num).toInt();
    final serviceName =
        (req['subservice_name'] ?? req['service_name'] ?? 'Service').toString();
    final nowIso = AppClockHelper.getAppNowIso(db);
    final balance = _ensureAndReadWalletBalance(db, providerUserId, nowIso);
    final remaining = double.parse((balance - amount).toStringAsFixed(2));
    final currentStatus = (req['status'] ?? '').toString();
    final canPay = currentStatus == statusWaitingPayment ||
        currentStatus == statusPaymentRejected;

    return LocalResponse(200, {
      'success': true,
      'ad_request_id': adRequestId,
      'service_name': serviceName,
      'duration_days': durationDays,
      'amount': amount,
      'status': currentStatus,
      'admin_message': req['admin_message'],
      'wallet_balance': balance,
      'remaining_balance': remaining,
      'can_pay': canPay,
      'sufficient_balance': balance >= amount,
    });
  }

  // ============================================================
  // PROVIDER PAYS FOR ADVERTISEMENT FROM OFFLINE VIRTUAL WALLET
  // ============================================================
  static LocalResponse submitDemoPayment(
    Database db, {
    required int adRequestId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    expireElapsedCampaigns(db);
    if (!isAdsFeatureEnabled) return _disabledResponse;
    final providerUserId = _extractUserId(headers, body);
    if (providerUserId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authenticated user ID is required.',
      });
    }

    final nowIso = AppClockHelper.getAppNowIso(db);
    Map<String, dynamic>? earlyError;
    int earlyStatus = 400;

    final txResult = LocalDatabaseManager.instance.runInTransaction<Map<String, dynamic>?>((txDb) {
      final rows = txDb.select(
        '''
        SELECT ar.*, s.name AS subservice_name, s.service_name, u.user_name AS provider_name
        FROM AdvertisementRequests ar
        INNER JOIN SubService s ON ar.subservice_id = s.Id
        INNER JOIN Users u ON ar.provider_user_id = u.user_id
        WHERE ar.ad_request_id = ?
        LIMIT 1;
        ''',
        [adRequestId],
      );
      if (rows.isEmpty) {
        earlyStatus = 404;
        earlyError = {
          'success': false,
          'message': 'Advertisement request not found.',
        };
        return null;
      }
      final req = rows.first;
      if (req['provider_user_id'] != providerUserId) {
        earlyStatus = 403;
        earlyError = {
          'success': false,
          'message': 'Unauthorized: You do not own this advertisement request.',
        };
        return null;
      }

      // Allowed only when Waiting for Payment OR after Payment Rejected (resubmit).
      final currentStatus = (req['status'] ?? '').toString();
      if (currentStatus != statusWaitingPayment &&
          currentStatus != statusPaymentRejected) {
        earlyStatus = 409;
        earlyError = {
          'success': false,
          'message':
              'Payment cannot be submitted when status is: $currentStatus.',
        };
        return null;
      }

      final amount =
          ((req['final_amount'] ?? req['calculated_amount']) as num).toDouble();
      final svcLabel =
          (req['subservice_name'] ?? req['service_name'] ?? 'Service')
              .toString();
      final provName = (req['provider_name'] ?? 'Provider').toString();

      final curBalance =
          _ensureAndReadWalletBalance(txDb, providerUserId, nowIso);
      if (curBalance < amount) {
        earlyStatus = 400;
        earlyError = {
          'success': false,
          'insufficient_balance': true,
          'wallet_balance': curBalance,
          'required_amount': amount,
          'message':
              'Insufficient virtual wallet balance (Rs. ${_fmtAmount(curBalance)} available, Rs. ${_fmtAmount(amount)} required). Add virtual balance to continue.',
        };
        return null;
      }

      final newBalance = double.parse((curBalance - amount).toStringAsFixed(2));
      txDb.execute(
        '''
        UPDATE VirtualWallets
        SET balance = ?, updated_at = ?
        WHERE user_id = ? AND balance >= ?;
        ''',
        [newBalance, nowIso, providerUserId, amount],
      );
      if (txDb.updatedRows != 1) {
        earlyStatus = 400;
        earlyError = {
          'success': false,
          'insufficient_balance': true,
          'wallet_balance': curBalance,
          'required_amount': amount,
          'message': 'Insufficient virtual wallet balance.',
        };
        return null;
      }

      final ins = txDb.select(
        '''
        INSERT INTO AdvertisementPayments (
          ad_request_id, provider_user_id, amount, payment_mode, status, submitted_at
        ) VALUES (?, ?, ?, 'SIMULATED', 'Submitted', ?)
        RETURNING ad_payment_id;
        ''',
        [adRequestId, providerUserId, amount, nowIso],
      );
      final paymentId = ins.first['ad_payment_id'] as int;

      txDb.execute(
        '''
        INSERT INTO VirtualWalletTransactions (
          user_id, ad_request_id, ad_payment_id, txn_type, amount, balance_after, note, created_at
        ) VALUES (?, ?, ?, 'AD_PAYMENT_HOLD', ?, ?, ?, ?);
        ''',
        [
          providerUserId,
          adRequestId,
          paymentId,
          amount,
          newBalance,
          'Held for $svcLabel advertisement (#$adRequestId)',
          nowIso,
        ],
      );

      txDb.execute(
        '''
        UPDATE AdvertisementRequests
        SET status = ?, updated_at = ?
        WHERE ad_request_id = ?;
        ''',
        [statusPaymentSubmitted, nowIso, adRequestId],
      );

      final adminId = _findAdminUserId(txDb);
      if (adminId != null) {
        _notifyUser(
          txDb,
          userId: adminId,
          type: 'AdPaymentSubmitted',
          title: 'Payment Confirmation Submitted',
          message:
              '$provName submitted a virtual wallet payment of Rs. ${_fmtAmount(amount)} for $svcLabel advertisement. Ready for approval.',
          nowIso: nowIso,
          senderUserId: providerUserId,
          relatedId: adRequestId,
        );
      }

      return {
        'ad_payment_id': paymentId,
        'amount': amount,
        'wallet_balance': newBalance,
      };
    });

    if (txResult == null) {
      return LocalResponse(earlyStatus, earlyError!);
    }

    return LocalResponse(201, {
      'success': true,
      'ad_payment_id': txResult['ad_payment_id'],
      'status': statusPaymentSubmitted,
      'amount': txResult['amount'],
      'wallet_balance': txResult['wallet_balance'],
      'payment_mode': 'SIMULATED',
      'message': 'Payment submitted — waiting for Admin approval.',
    });
  }

  // ============================================================
  // ADMIN APPROVES OR REJECTS DEMO PAYMENT
  // ============================================================
  static LocalResponse adminReviewPayment(
    Database db, {
    required int adRequestId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    expireElapsedCampaigns(db);
    if (!isAdsFeatureEnabled) return _disabledResponse;
    final adminId = _extractUserId(headers, body);
    if (!_isAdmin(db, adminId)) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: Only Admin can review advertisement payments.',
      });
    }

    final action = (body['action'] ?? '').toString().trim().toLowerCase();
    final reason = (body['reason'] ?? body['admin_note'] ?? body['message'] ?? '')
        .toString()
        .trim();

    final rows = db.select(
      '''
      SELECT ar.*, s.name AS subservice_name, s.service_name
      FROM AdvertisementRequests ar
      INNER JOIN SubService s ON ar.subservice_id = s.Id
      WHERE ar.ad_request_id = ?
      LIMIT 1;
      ''',
      [adRequestId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Advertisement request not found.',
      });
    }
    final req = rows.first;
    if (req['status'] != statusPaymentSubmitted) {
      return LocalResponse(409, {
        'success': false,
        'message':
            'Cannot review payment when request status is: ${req['status']}.',
      });
    }

    final latestPay = db.select(
      '''
      SELECT ad_payment_id FROM AdvertisementPayments
      WHERE ad_request_id = ?
      ORDER BY ad_payment_id DESC
      LIMIT 1;
      ''',
      [adRequestId],
    );
    if (latestPay.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'No submitted payment confirmation found for this request.',
      });
    }
    final paymentId = latestPay.first['ad_payment_id'] as int;
    final nowIso = AppClockHelper.getAppNowIso(db);
    final nowDt = DateTime.tryParse(nowIso)?.toUtc() ?? DateTime.now().toUtc();
    final svcLabel =
        (req['subservice_name'] ?? req['service_name'] ?? 'Service').toString();

    if (action == 'approve') {
      final durationDays = (req['duration_days'] as num).toInt();
      final expiresIso =
          nowDt.add(Duration(days: durationDays)).toIso8601String();

      LocalDatabaseManager.instance.runInTransaction((txDb) {
        txDb.execute(
          '''
          UPDATE AdvertisementPayments
          SET status = 'Approved', admin_note = ?, reviewed_at = ?
          WHERE ad_payment_id = ?;
          ''',
          [reason.isNotEmpty ? reason : null, nowIso, paymentId],
        );
        txDb.execute(
          '''
          UPDATE AdvertisementRequests
          SET status = ?, activated_at = ?, expires_at = ?, updated_at = ?
          WHERE ad_request_id = ?;
          ''',
          [statusActive, nowIso, expiresIso, nowIso, adRequestId],
        );
        _notifyUser(
          txDb,
          userId: req['provider_user_id'] as int,
          type: 'AdActivated',
          title: 'Your advertisement is active.',
          message:
              'Your payment confirmation was approved. Your $svcLabel advertisement is now active for $durationDays days.',
          nowIso: nowIso,
          senderUserId: adminId,
          relatedId: adRequestId,
        );
      });

      return LocalResponse(200, {
        'success': true,
        'status': statusActive,
        'activated_at': nowIso,
        'expires_at': expiresIso,
        'message': 'Your advertisement is active.',
      });
    }

    if (action == 'reject') {
      final provUserId = req['provider_user_id'] as int;
      double? refundedAmount;
      double? balanceAfterRefund;

      LocalDatabaseManager.instance.runInTransaction((txDb) {
        txDb.execute(
          '''
          UPDATE AdvertisementPayments
          SET status = 'Rejected', admin_note = ?, reviewed_at = ?
          WHERE ad_payment_id = ?;
          ''',
          [reason.isNotEmpty ? reason : null, nowIso, paymentId],
        );
        txDb.execute(
          '''
          UPDATE AdvertisementRequests
          SET status = ?, admin_message = ?, updated_at = ?
          WHERE ad_request_id = ?;
          ''',
          [
            statusPaymentRejected,
            reason.isNotEmpty ? reason : null,
            nowIso,
            adRequestId,
          ],
        );

        // Idempotent refund ONLY for payments that actually deducted from VirtualWallet.
        // Older pre-wallet simulated payment records have no AD_PAYMENT_HOLD row and
        // are intentionally never charged or refunded silently.
        final holdRows = txDb.select(
          '''
          SELECT amount FROM VirtualWalletTransactions
          WHERE ad_payment_id = ? AND txn_type = 'AD_PAYMENT_HOLD'
          LIMIT 1;
          ''',
          [paymentId],
        );
        final alreadyRefunded = txDb.select(
          '''
          SELECT txn_id FROM VirtualWalletTransactions
          WHERE ad_payment_id = ? AND txn_type = 'AD_PAYMENT_REFUND'
          LIMIT 1;
          ''',
          [paymentId],
        );
        if (holdRows.isNotEmpty && alreadyRefunded.isEmpty) {
          final holdAmount = (holdRows.first['amount'] as num).toDouble();
          final curBal =
              _ensureAndReadWalletBalance(txDb, provUserId, nowIso);
          final nextBal =
              double.parse((curBal + holdAmount).toStringAsFixed(2));
          txDb.execute(
            '''
            UPDATE VirtualWallets
            SET balance = ?, updated_at = ?
            WHERE user_id = ?;
            ''',
            [nextBal, nowIso, provUserId],
          );
          txDb.execute(
            '''
            INSERT INTO VirtualWalletTransactions (
              user_id, ad_request_id, ad_payment_id, txn_type, amount, balance_after, note, created_at
            ) VALUES (?, ?, ?, 'AD_PAYMENT_REFUND', ?, ?, ?, ?);
            ''',
            [
              provUserId,
              adRequestId,
              paymentId,
              holdAmount,
              nextBal,
              'Refund for rejected $svcLabel advertisement (#$adRequestId)',
              nowIso,
            ],
          );
          refundedAmount = holdAmount;
          balanceAfterRefund = nextBal;
        }

        final refundSuffix = refundedAmount != null
            ? ' Rs. ${_fmtAmount(refundedAmount!)} has been refunded to your virtual wallet.'
            : '';
        _notifyUser(
          txDb,
          userId: provUserId,
          type: 'AdPaymentRejected',
          title: 'Payment Rejected',
          message:
              'Admin rejected your payment for $svcLabel advertisement.${reason.isNotEmpty ? ' Reason: $reason.' : ''}$refundSuffix You can submit payment again on the same request.',
          nowIso: nowIso,
          senderUserId: adminId,
          relatedId: adRequestId,
        );
      });
      return LocalResponse(200, {
        'success': true,
        'status': statusPaymentRejected,
        'refunded': refundedAmount != null,
        if (refundedAmount != null) 'refunded_amount': refundedAmount,
        if (balanceAfterRefund != null) 'wallet_balance': balanceAfterRefund,
        'message': refundedAmount != null
            ? 'Payment rejected and Rs. ${_fmtAmount(refundedAmount!)} refunded to virtual wallet.'
            : 'Payment rejected. Provider may resubmit payment confirmation.',
      });
    }

    return const LocalResponse(400, {
      'success': false,
      'message': "Action must be 'approve' or 'reject'.",
    });
  }

  // ============================================================
  // RESIDENT ELIGIBLE PROMOTED ADS & DAILY VIEW COUNT
  // ============================================================
  static LocalResponse getEligibleAdsForResident(
    Database db, {
    required int residentUserId,
    int? subserviceId,
  }) {
    expireElapsedCampaigns(db);
    if (!isAdsFeatureEnabled) {
      return const LocalResponse(200, {
        'success': true,
        'feature_enabled': false,
        'ads': <Map<String, dynamic>>[],
      });
    }
    if (residentUserId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid resident_user_id is required.',
      });
    }

    final resAddrRows = db.select(
      '''
      SELECT latitude, longitude
      FROM Addresses
      WHERE user_id = ? AND latitude IS NOT NULL AND longitude IS NOT NULL
      ORDER BY address_id DESC
      LIMIT 1;
      ''',
      [residentUserId],
    );
    if (resAddrRows.isEmpty) {
      // Missing resident coordinates -> do not guess eligibility.
      return const LocalResponse(200, {
        'success': true,
        'ads': <Map<String, dynamic>>[],
      });
    }
    final resLat = (resAddrRows.first['latitude'] as num).toDouble();
    final resLon = (resAddrRows.first['longitude'] as num).toDouble();

    final settingsRes = db.select(
      'SELECT daily_display_limit FROM AdSettings WHERE settings_id = 1 LIMIT 1;',
    );
    final dailyLimit = settingsRes.isNotEmpty
        ? ((settingsRes.first['daily_display_limit'] as num?)?.toInt() ?? 2)
        : 2;
    final todayStr = AppClockHelper.getAppTodayDateString(db);

    final adRows = db.select(
      '''
      SELECT
        ar.ad_request_id, ar.provider_user_id, ar.provider_offering_id,
        ar.subservice_id, ar.duration_days, ar.activated_at, ar.expires_at,
        u.user_name AS provider_name, u.user_image AS provider_image,
        s.name AS subservice_name, s.service_name, s.unit,
        sp.service_radius_km, sp.unit_price,
        a_prov.latitude AS prov_lat, a_prov.longitude AS prov_lon,
        COALESCE(dv.view_count, 0) AS today_view_count
      FROM AdvertisementRequests ar
      INNER JOIN ServiceProviders sp ON ar.provider_offering_id = sp.provider_id
      INNER JOIN SubService s ON ar.subservice_id = s.Id
      INNER JOIN Users u ON ar.provider_user_id = u.user_id
      LEFT JOIN Addresses a_prov ON a_prov.address_id = (
        SELECT a2.address_id FROM Addresses a2
        WHERE a2.user_id = ar.provider_user_id
          AND a2.latitude IS NOT NULL AND a2.longitude IS NOT NULL
        ORDER BY a2.address_id DESC LIMIT 1
      )
      LEFT JOIN AdvertisementDailyViews dv
        ON dv.ad_request_id = ar.ad_request_id
       AND dv.resident_user_id = ?
       AND dv.view_date = ?
      WHERE ar.status = ?
        AND sp.is_active = 1
        ${subserviceId != null && subserviceId > 0 ? 'AND ar.subservice_id = ?' : ''}
      ORDER BY ar.activated_at DESC, ar.ad_request_id DESC;
      ''',
      [
        residentUserId,
        todayStr,
        statusActive,
        if (subserviceId != null && subserviceId > 0) subserviceId,
      ],
    );

    final eligible = <Map<String, dynamic>>[];
    for (final r in adRows) {
      final pLat = (r['prov_lat'] as num?)?.toDouble();
      final pLon = (r['prov_lon'] as num?)?.toDouble();
      final radiusKm = (r['service_radius_km'] as num?)?.toDouble();
      if (pLat == null || pLon == null || radiusKm == null || radiusKm <= 0) {
        continue; // Missing coordinates -> do not guess.
      }
      final distKm = GeoHelper.calculateDistanceKm(resLat, resLon, pLat, pLon);
      if (distKm == null || distKm > radiusKm) continue;

      final viewCount = (r['today_view_count'] as num?)?.toInt() ?? 0;
      if (viewCount >= dailyLimit) continue;

      final shiftRows = db.select(
        '''
        SELECT DISTINCT ps.title, substr(ps.from_time, 1, 5) AS from_time, substr(ps.to_time, 1, 5) AS to_time, spd.day_title
        FROM ServiceProviderDetail spd
        INNER JOIN ProviderShift ps ON spd.shift_id = ps.shift_id
        WHERE spd.provider_id = ?
        ORDER BY ps.from_time ASC;
        ''',
        [r['provider_offering_id']],
      );
      final shiftsSummary = shiftRows
          .map((sh) => (sh['title'] ?? '').toString().trim())
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList();

      eligible.add({
        'ad_request_id': r['ad_request_id'],
        'provider_user_id': r['provider_user_id'],
        'provider_offering_id': r['provider_offering_id'],
        'provider_id': r['provider_offering_id'],
        'subservice_id': r['subservice_id'],
        'provider_name': r['provider_name'],
        'provider_image': r['provider_image'],
        'service_name': r['service_name'],
        'subservice_name': r['subservice_name'],
        'unit': r['unit'],
        'unit_price': r['unit_price'],
        'service_radius_km': radiusKm,
        'distance_km': distKm,
        'shifts': shiftsSummary,
        'today_view_count': viewCount,
        'daily_display_limit': dailyLimit,
        'activated_at': r['activated_at'],
        'expires_at': r['expires_at'],
      });
    }

    return LocalResponse(200, {
      'success': true,
      'daily_display_limit': dailyLimit,
      'ads': eligible,
    });
  }

  static LocalResponse recordAdView(
    Database db, {
    required int adRequestId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    expireElapsedCampaigns(db);
    if (!isAdsFeatureEnabled) return _disabledResponse;
    final residentId = _extractUserId(headers, body);
    if (adRequestId <= 0 || residentId == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid ad_request_id and resident_user_id are required.',
      });
    }
    final todayStr = AppClockHelper.getAppTodayDateString(db);
    final nowIso = AppClockHelper.getAppNowIso(db);

    db.execute(
      '''
      INSERT INTO AdvertisementDailyViews (ad_request_id, resident_user_id, view_date, view_count, updated_at)
      VALUES (?, ?, ?, 1, ?)
      ON CONFLICT(ad_request_id, resident_user_id, view_date)
      DO UPDATE SET view_count = view_count + 1, updated_at = excluded.updated_at;
      ''',
      [adRequestId, residentId, todayStr, nowIso],
    );

    final cntRow = db.select(
      '''
      SELECT view_count FROM AdvertisementDailyViews
      WHERE ad_request_id = ? AND resident_user_id = ? AND view_date = ?
      LIMIT 1;
      ''',
      [adRequestId, residentId, todayStr],
    );
    final viewCount = cntRow.isNotEmpty
        ? ((cntRow.first['view_count'] as num?)?.toInt() ?? 1)
        : 1;

    return LocalResponse(200, {
      'success': true,
      'counted': true,
      'view_count': viewCount,
      'view_date': todayStr,
    });
  }

  static String _fmtAmount(double val) {
    if (val == val.roundToDouble()) {
      return val.round().toString();
    }
    return val.toStringAsFixed(2);
  }
}
