import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../helpers/app_helpers.dart';
import '../helpers/schedule_helpers.dart';

/// Reusable Service Price Revision handler for ALL service categories.
///
/// Strictly limited to two roles:
/// - **Service Provider**: announce/update future revised prices for their own
///   service offerings and view their revision history.
/// - **Resident**: view upcoming and applied price revisions for their own
///   active subscriptions and receive advance notifications.
///
/// Admin has NO involvement or access.
class PriceRevisionsHandler {
  static const List<String> _months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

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

  static String formatRs(num amount) {
    final isWhole = (amount - amount.roundToDouble()).abs() < 0.0001;
    final raw = isWhole
        ? amount.round().toString()
        : amount.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
    final parts = raw.split('.');
    final intPart = parts[0].replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
      (m) => '${m[1]},',
    );
    return parts.length > 1 ? 'Rs. $intPart.${parts[1]}' : 'Rs. $intPart';
  }

  static String formatReadableDate(String isoDate) {
    final clean = isoDate.length >= 10 ? isoDate.substring(0, 10) : isoDate;
    final dt = DateTime.tryParse(clean);
    if (dt == null) return clean;
    return '${dt.day} ${_months[dt.month - 1]} ${dt.year}';
  }

  /// Resolves the exact `ServiceProviders.provider_id` (offering ID) from a
  /// `ServiceRequests.provider_id` value (which may store either the offering ID
  /// or the provider's `Users.user_id`) and its `sub_service_id`.
  static int? resolveOfferingId(
    Database db, {
    required dynamic providerIdOrUserId,
    required dynamic subServiceId,
  }) {
    final pId = int.tryParse((providerIdOrUserId ?? '').toString());
    final sId = int.tryParse((subServiceId ?? '').toString());
    if (pId == null || pId <= 0) return null;
    try {
      final rows = db.select(
        '''
        SELECT provider_id
        FROM ServiceProviders
        WHERE provider_id = ?
           OR (user_id = ? AND subservice_id = ?)
           OR user_id = ?
        ORDER BY CASE
          WHEN provider_id = ? THEN 0
          WHEN user_id = ? AND subservice_id = ? THEN 1
          ELSE 2 END, is_active DESC, provider_id DESC
        LIMIT 1;
        ''',
        [pId, pId, sId ?? -1, pId, pId, pId, sId ?? -1],
      );
      if (rows.isEmpty) return null;
      return (rows.first['provider_id'] as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// Returns the earliest upcoming `Scheduled` revision for [providerOfferingId]
  /// whose `effective_date` is strictly after today, or `null`.
  static Map<String, dynamic>? getUpcomingRevisionForOffering(
    Database db,
    int providerOfferingId, {
    String? todayStr,
  }) {
    if (providerOfferingId <= 0) return null;
    final today =
        JsonScheduleHelper.formatSqlDate(todayStr) ??
        AppClockHelper.getAppTodayDateString(db);
    try {
      final rows = db.select(
        '''
        SELECT revision_id, provider_offering_id, subservice_id,
               previous_price, new_price,
               substr(effective_date, 1, 10) AS effective_date,
               status, note
        FROM ServicePriceRevisions
        WHERE provider_offering_id = ?
          AND status = 'Scheduled'
          AND substr(effective_date, 1, 10) > ?
        ORDER BY substr(effective_date, 1, 10) ASC, revision_id DESC
        LIMIT 1;
        ''',
        [providerOfferingId, today],
      );
      if (rows.isEmpty) return null;
      return Map<String, dynamic>.from(rows.first);
    } catch (_) {
      return null;
    }
  }

  /// Returns the most recent `Applied` revision for [providerOfferingId], or `null`.
  static Map<String, dynamic>? getLatestAppliedRevisionForOffering(
    Database db,
    int providerOfferingId,
  ) {
    if (providerOfferingId <= 0) return null;
    try {
      final rows = db.select(
        '''
        SELECT revision_id, provider_offering_id, subservice_id,
               previous_price, new_price,
               substr(effective_date, 1, 10) AS effective_date,
               status, note
        FROM ServicePriceRevisions
        WHERE provider_offering_id = ?
          AND status = 'Applied'
        ORDER BY substr(effective_date, 1, 10) DESC, revision_id DESC
        LIMIT 1;
        ''',
        [providerOfferingId],
      );
      if (rows.isEmpty) return null;
      return Map<String, dynamic>.from(rows.first);
    } catch (_) {
      return null;
    }
  }

  /// Resolves the price applicable for [providerOfferingId] on [dateStr]
  /// (`YYYY-MM-DD`). Returns `null` when no revision applies on or before
  /// [dateStr] so callers fall back to the existing stored service price.
  static double? resolveEffectivePriceForDate(
    Database db, {
    required int providerOfferingId,
    required String? dateStr,
  }) {
    if (providerOfferingId <= 0) return null;
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    if (cleanDate == null) return null;
    try {
      final rows = db.select(
        '''
        SELECT new_price
        FROM ServicePriceRevisions
        WHERE provider_offering_id = ?
          AND status IN ('Scheduled', 'Applied')
          AND substr(effective_date, 1, 10) <= ?
        ORDER BY substr(effective_date, 1, 10) DESC, revision_id DESC
        LIMIT 1;
        ''',
        [providerOfferingId, cleanDate],
      );
      if (rows.isEmpty) return null;
      return (rows.first['new_price'] as num?)?.toDouble();
    } catch (_) {
      return null;
    }
  }

  /// Lazily applies all due scheduled price revisions whose `effective_date`
  /// is on or before the shared App Clock date. Safe to call repeatedly and
  /// ensures price transitions work even after the app is closed and reopened.
  /// Never modifies historical `Payments` or completed `DeliveryAttendances`.
  static int applyDuePriceRevisions(Database db, {String? asOfDate}) {
    try {
      final today =
          JsonScheduleHelper.formatSqlDate(asOfDate) ??
          AppClockHelper.getAppTodayDateString(db);
      final dueRows = db.select(
        '''
        SELECT revision_id, provider_offering_id, new_price, effective_date
        FROM ServicePriceRevisions
        WHERE status = 'Scheduled'
          AND substr(effective_date, 1, 10) <= ?
        ORDER BY substr(effective_date, 1, 10) ASC, revision_id ASC;
        ''',
        [today],
      );
      if (dueRows.isEmpty) return 0;

      final nowIso = AppClockHelper.getAppNowIso(db);
      // Group latest due price per offering so multiple due revisions apply in order.
      final latestByOffering = <int, double>{};
      final revIds = <int>[];
      for (final row in dueRows) {
        revIds.add(row['revision_id'] as int);
        latestByOffering[row['provider_offering_id'] as int] =
            (row['new_price'] as num).toDouble();
      }

      _runInTx(db, (txDb) {
        for (final rid in revIds) {
          txDb.execute(
            "UPDATE ServicePriceRevisions SET status = 'Applied', updated_at = ? WHERE revision_id = ?;",
            [nowIso, rid],
          );
        }
        latestByOffering.forEach((offeringId, newPrice) {
          txDb.execute(
            'UPDATE ServiceProviders SET unit_price = ? WHERE provider_id = ?;',
            [newPrice, offeringId],
          );
        });
      });
      return revIds.length;
    } catch (_) {
      return 0;
    }
  }

  /// Provider-only: returns all active service offerings belonging to the
  /// authenticated Provider with their current effective prices.
  static LocalResponse getProviderOfferings(
    Database db, {
    required Map<String, String> headers,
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
        'message': 'Only service providers can manage service prices.',
      });
    }

    applyDuePriceRevisions(db);

    final rows = db.select(
      '''
      SELECT sp.provider_id AS provider_offering_id,
             sp.subservice_id,
             sp.unit_price,
             s.name AS service_name,
             s.service_name AS category_name,
             s.unit AS price_unit
      FROM ServiceProviders sp
      INNER JOIN SubService s ON sp.subservice_id = s.Id
      WHERE sp.user_id = ? AND sp.is_active = 1
      ORDER BY s.service_name ASC, s.name ASC;
      ''',
      [authUid],
    );

    return LocalResponse(200, {
      'success': true,
      'offerings': rows.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }

  /// Provider-only: announces a future revised price (or safely updates an
  /// already scheduled future revision) for one of their own services, and
  /// notifies all affected active subscribed Residents.
  static LocalResponse announcePriceRevision(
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
        'message': 'Only service providers can announce revised prices.',
      });
    }

    applyDuePriceRevisions(db);

    final offeringId = int.tryParse(
      (body['provider_offering_id'] ?? body['offering_id'] ?? '').toString(),
    );
    final newPrice = double.tryParse((body['new_price'] ?? '').toString());
    final effectiveDate = JsonScheduleHelper.formatSqlDate(
      body['effective_date'],
    );
    final note = (body['note'] ?? '').toString().trim();
    final replaceExisting = body['replace_existing'] == true;

    if (offeringId == null || offeringId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Please select a valid service offering.',
      });
    }
    if (newPrice == null || newPrice <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'New revised price must be greater than zero.',
      });
    }
    if (effectiveDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Please select a valid effective date (YYYY-MM-DD).',
      });
    }

    final today = AppClockHelper.getAppTodayDateString(db);
    if (effectiveDate.compareTo(today) <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Effective date must be in the future.',
      });
    }

    // Verify ownership of the service offering.
    final offRows = db.select(
      '''
      SELECT sp.provider_id, sp.user_id, sp.subservice_id, sp.unit_price,
             s.name AS service_name, s.service_name AS category_name, s.unit AS price_unit
      FROM ServiceProviders sp
      INNER JOIN SubService s ON sp.subservice_id = s.Id
      WHERE sp.provider_id = ? AND sp.is_active = 1
      LIMIT 1;
      ''',
      [offeringId],
    );
    if (offRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service offering not found.',
      });
    }
    final offering = offRows.first;
    if (offering['user_id'] != authUid) {
      return const LocalResponse(403, {
        'success': false,
        'message':
            'Unauthorized: You can only revise prices for your own services.',
      });
    }

    // Check duplicate/conflicting active Scheduled revision on the same effective date.
    final conflictRows = db.select(
      '''
      SELECT revision_id, new_price
      FROM ServicePriceRevisions
      WHERE provider_offering_id = ?
        AND status = 'Scheduled'
        AND substr(effective_date, 1, 10) = ?
      LIMIT 1;
      ''',
      [offeringId, effectiveDate],
    );
    if (conflictRows.isNotEmpty && !replaceExisting) {
      return LocalResponse(409, {
        'success': false,
        'message':
            'A price revision is already scheduled for ${formatReadableDate(effectiveDate)}. Enable update to revise it.',
      });
    }

    final previousPrice = (offering['unit_price'] as num).toDouble();
    final subserviceId = offering['subservice_id'] as int;
    final serviceName = (offering['service_name'] ?? 'Service')
        .toString()
        .trim();
    final providerName = (user['user_name'] ?? 'Provider').toString().trim();
    final nowIso = AppClockHelper.getAppNowIso(db);
    final readableDate = formatReadableDate(effectiveDate);
    final isUpdate = conflictRows.isNotEmpty && replaceExisting;
    final notifTitle = isUpdate
        ? 'Updated Service Price Revision'
        : 'Service Price Revision';
    final notifMessage = isUpdate
        ? '$providerName updated the upcoming $serviceName price revision from ${formatRs(previousPrice)} to ${formatRs(newPrice)}. The new price will apply from $readableDate.'
        : 'Your $serviceName price has been revised from ${formatRs(previousPrice)} to ${formatRs(newPrice)}. The new price will apply from $readableDate.';

    final txOut = _runInTx(db, (txDb) {
      if (isUpdate) {
        for (final cr in conflictRows) {
          txDb.execute(
            "UPDATE ServicePriceRevisions SET status = 'Superseded', updated_at = ? WHERE revision_id = ?;",
            [nowIso, cr['revision_id']],
          );
        }
      }

      final ins = txDb.select(
        '''
        INSERT INTO ServicePriceRevisions (
          provider_user_id, provider_offering_id, subservice_id,
          previous_price, new_price, effective_date, status, note,
          created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, 'Scheduled', ?, ?, ?)
        RETURNING revision_id;
        ''',
        [
          authUid,
          offeringId,
          subserviceId,
          previousPrice,
          newPrice,
          effectiveDate,
          note.isNotEmpty ? note : null,
          nowIso,
          nowIso,
        ],
      );
      final revisionId = ins.first['revision_id'] as int;

      // Identify ALL active affected Resident subscriptions for THIS provider's offering.
      final subRows = txDb.select(
        '''
        SELECT DISTINCT sr.request_id, sr.resident_id, sr.selected_days
        FROM ServiceRequests sr
        WHERE (sr.provider_id = ? OR (sr.provider_id = ? AND sr.sub_service_id = ?))
          AND sr.sub_service_id = ?
          AND LOWER(sr.status) IN ('accepted', 'active');
        ''',
        [offeringId, authUid, subserviceId, subserviceId],
      );

      final notifiedResidentIds = <int>{};
      for (final sr in subRows) {
        final parsed = JsonScheduleHelper.parseSelectedDaysSafe(
          sr['selected_days'],
        );
        final reqKind = (parsed['request_kind'] ?? 'Regular')
            .toString()
            .trim()
            .toLowerCase();
        if (reqKind == 'extra') continue;
        final lc = parsed['subscription_lifecycle'];
        if (lc is Map &&
            (lc['state'] ?? '').toString().toLowerCase() == 'ended') {
          continue;
        }
        final resId = sr['resident_id'] as int;
        if (!notifiedResidentIds.add(resId)) continue;

        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message,
            is_read, created_at, service_date, sender_user_id, related_notification_id
          ) VALUES (?, ?, 'RequestPending', ?, ?, 0, ?, ?, ?, ?);
          ''',
          [
            resId,
            sr['request_id'],
            notifTitle,
            note.isNotEmpty ? '$notifMessage Note: $note' : notifMessage,
            nowIso,
            effectiveDate,
            authUid,
            revisionId,
          ],
        );
      }

      return {
        'revision_id': revisionId,
        'notified_count': notifiedResidentIds.length,
      };
    });

    final saved = db.select(
      '''
      SELECT r.*, s.name AS service_name, s.service_name AS category_name, s.unit AS price_unit
      FROM ServicePriceRevisions r
      INNER JOIN SubService s ON r.subservice_id = s.Id
      WHERE r.revision_id = ?
      LIMIT 1;
      ''',
      [txOut['revision_id']],
    );

    return LocalResponse(201, {
      'success': true,
      'message':
          'Price revision announced for $serviceName (${txOut['notified_count']} resident(s) notified).',
      'notified_count': txOut['notified_count'],
      'revision': Map<String, dynamic>.from(saved.first),
    });
  }

  /// Provider-only: lists all announced price revisions for the authenticated Provider.
  static LocalResponse getProviderRevisions(
    Database db, {
    required Map<String, String> headers,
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
        'message': 'Only service providers can view their price revisions.',
      });
    }

    applyDuePriceRevisions(db);

    final rows = db.select(
      '''
      SELECT r.*, s.name AS service_name, s.service_name AS category_name, s.unit AS price_unit
      FROM ServicePriceRevisions r
      INNER JOIN SubService s ON r.subservice_id = s.Id
      WHERE r.provider_user_id = ?
      ORDER BY r.effective_date DESC, r.revision_id DESC;
      ''',
      [authUid],
    );
    return LocalResponse(200, {
      'success': true,
      'revisions': rows.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }

  /// Resident-only: lists upcoming and applied price revisions for the
  /// authenticated Resident's own active subscriptions.
  static LocalResponse getResidentRevisions(
    Database db, {
    required Map<String, String> headers,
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
        'message':
            'Only residents can view price revisions for their subscriptions.',
      });
    }

    applyDuePriceRevisions(db);

    final rows = db.select(
      '''
      SELECT DISTINCT r.*,
             s.name AS service_name,
             s.service_name AS category_name,
             s.unit AS price_unit,
             u_prov.user_name AS provider_name
      FROM ServicePriceRevisions r
      INNER JOIN SubService s ON r.subservice_id = s.Id
      INNER JOIN Users u_prov ON r.provider_user_id = u_prov.user_id
      INNER JOIN ServiceRequests sr ON (
        sr.resident_id = ?
        AND sr.sub_service_id = r.subservice_id
        AND (sr.provider_id = r.provider_offering_id OR sr.provider_id = r.provider_user_id)
        AND LOWER(sr.status) IN ('accepted', 'active')
      )
      WHERE r.status IN ('Scheduled', 'Applied')
      ORDER BY r.effective_date DESC, r.revision_id DESC;
      ''',
      [authUid],
    );

    return LocalResponse(200, {
      'success': true,
      'revisions': rows.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }
}
