import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../db_manager.dart';
import '../helpers/app_helpers.dart';
import '../helpers/date_and_sharing_helpers.dart';
import '../helpers/schedule_helpers.dart';

class TemporaryPauseService {
  static const Set<String> terminalDeliveryAttendanceStatuses = {
    'Confirmed',
    'Auto-confirmed',
    'Awaiting Resident',
    'Disputed',
  };

  static const Set<String> protectedVisitStatuses = {
    'Completed',
    'Confirmed',
    'Auto-confirmed',
    'Awaiting Resident',
    'Disputed',
    'Arrived',
    'In Progress',
    'Unable',
    'Cancelled',
    'Alternative Assigned',
    'Alternative Accepted',
  };

  static const int maxPauseRangeDays = 365;
  static const int maxMaterializedDateExpansion = 180;

  static bool isValidYmd(String? str) {
    if (str == null) return false;
    final trimmed = str.trim();
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(trimmed)) return false;
    final parts = trimmed.split('-').map(int.parse).toList();
    final dt = DateTime.utc(parts[0], parts[1], parts[2]);
    return dt.year == parts[0] && dt.month == parts[1] && dt.day == parts[2];
  }

  static String addDaysYmd(String ymd, int deltaDays) {
    final parts = ymd.split('-').map(int.parse).toList();
    final dt = DateTime.utc(parts[0], parts[1], parts[2] + deltaDays);
    return '${dt.year.toString().padLeft(4, '0')}-'
        '${dt.month.toString().padLeft(2, '0')}-'
        '${dt.day.toString().padLeft(2, '0')}';
  }

  static int countDaysInclusive(String fromYmd, String toYmd) {
    final a = DateTime.parse('${fromYmd}T00:00:00Z');
    final b = DateTime.parse('${toYmd}T00:00:00Z');
    return b.difference(a).inDays + 1;
  }

  static int reconcileExpiredTemporaryPauses(Database db) {
    final today = AppClockHelper.getAppTodayDateString(db);
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final expired = db.select(
      '''
      UPDATE TemporaryServicePauses
      SET status = 'Completed', updated_at = ?
      WHERE status = 'Active' AND to_date < ?
      RETURNING pause_id, request_id;
      ''',
      [nowIso, today],
    );

    for (final r in expired) {
      final srRes = db.select(
        'SELECT selected_days FROM ServiceRequests WHERE request_id = ?;',
        [r['request_id']],
      );
      if (srRes.isNotEmpty) {
        final parsed = JsonScheduleHelper.parseSelectedDaysSafe(srRes.first['selected_days']);
        if (parsed['temporary_pause'] is Map &&
            parsed['temporary_pause']['pause_id'] == r['pause_id']) {
          parsed['temporary_pause'] = {
            ...Map<String, dynamic>.from(parsed['temporary_pause'] as Map),
            'status': 'Completed',
          };
          db.execute(
            'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
            [jsonEncode(parsed), r['request_id']],
          );
        }
      }
    }
    return expired.length;
  }

  static Map<String, dynamic>? formatTemporaryPauseRow(
    Map<String, dynamic>? row, [
    String? todayStr,
  ]) {
    if (row == null) return null;
    final today = todayStr ?? AppClockHelper.getAppTodayDateString();
    final fromDate = JsonScheduleHelper.formatSqlDate(row['from_date']);
    final toDate = JsonScheduleHelper.formatSqlDate(row['to_date']);
    final actualResumeDate = JsonScheduleHelper.formatSqlDate(row['actual_resume_date']);
    final isPausedToday = row['status'] == 'Active' &&
        fromDate != null &&
        toDate != null &&
        today.compareTo(fromDate) >= 0 &&
        today.compareTo(toDate) <= 0;
    final isUpcoming =
        row['status'] == 'Active' && fromDate != null && fromDate.compareTo(today) > 0;

    final parent = (row['parent_service_name'] ?? '').toString();
    final sub = (row['subservice_name'] ?? '').toString();
    final displayService = (parent.isNotEmpty &&
            sub.isNotEmpty &&
            parent.toLowerCase() != sub.toLowerCase())
        ? '$parent - $sub'
        : (sub.isNotEmpty ? sub : (parent.isNotEmpty ? parent : 'Service'));

    return {
      'pause_id': row['pause_id'],
      'request_id': row['request_id'],
      'resident_id': row['resident_id'],
      'resident_name': row['resident_name'],
      'resident_image': row['resident_image'],
      'resident_area': row['resident_area'],
      'resident_city': row['resident_city'],
      'provider_user_id': row['provider_user_id'],
      'provider_offering_id': row['provider_offering_id'],
      'provider_name': row['provider_name'],
      'provider_image': row['provider_image'],
      'sub_service_id': row['sub_service_id'],
      'service_name': sub.isNotEmpty
          ? sub
          : (parent.isNotEmpty
              ? parent
              : (row['service_name']?.toString() ?? 'Service')),
      'parent_service': parent,
      'subservice_name': sub,
      'display_service': displayService,
      'pause_source': row['pause_source'],
      'from_date': fromDate,
      'to_date': toDate,
      'duration_days': (fromDate != null && toDate != null)
          ? countDaysInclusive(fromDate, toDate)
          : 0,
      'status': row['status'],
      'reason': row['reason'],
      'is_paused_today': isPausedToday,
      'is_upcoming': isUpcoming,
      'can_resume': row['status'] == 'Active' && row['subscription_eligible'] != false,
      'actual_resume_date': actualResumeDate,
      'created_by_user_id': row['created_by_user_id'],
      'created_at': row['created_at']?.toString(),
      'resumed_at': row['resumed_at']?.toString(),
    };
  }

  static Map<String, dynamic>? getTemporaryPauseStatusForDate(
    dynamic rawSelectedDays,
    String? dateStr, [
    List<Map<String, dynamic>>? activePauseRowsForRequest,
  ]) {
    if (dateStr == null || dateStr.isEmpty) return null;

    if (activePauseRowsForRequest != null && activePauseRowsForRequest.isNotEmpty) {
      for (final p in activePauseRowsForRequest) {
        if (p['status'] != 'Active') continue;
        final fromD = JsonScheduleHelper.formatSqlDate(p['from_date']);
        final toD = JsonScheduleHelper.formatSqlDate(p['to_date']);
        if (fromD != null &&
            toD != null &&
            dateStr.compareTo(fromD) >= 0 &&
            dateStr.compareTo(toD) <= 0) {
          return {
            'pause_id': p['pause_id'],
            'pause_source': p['pause_source'],
            'from_date': fromD,
            'to_date': toD,
            'status': p['status'],
            'reason': p['reason'],
          };
        }
      }
    }

    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(rawSelectedDays);
    final visitStatuses = parsed['visit_statuses'];
    if (visitStatuses is Map && visitStatuses[dateStr] is Map) {
      final v = visitStatuses[dateStr] as Map;
      if (v['status'] == 'Paused') {
        return {
          'pause_id': v['pause_id'],
          'pause_source': v['pause_source'],
          'status': 'Paused',
        };
      }
    }

    final tp = parsed['temporary_pause'];
    if (tp is Map &&
        tp['status'] == 'Active' &&
        tp['from_date'] != null &&
        tp['to_date'] != null) {
      final f = tp['from_date'].toString();
      final t = tp['to_date'].toString();
      if (dateStr.compareTo(f) >= 0 && dateStr.compareTo(t) <= 0) {
        return Map<String, dynamic>.from(tp);
      }
    }
    return null;
  }

  static Map<int, List<Map<String, dynamic>>> fetchActivePausesMapByRequestIds(
    Database db,
    List<int> requestIds,
  ) {
    reconcileExpiredTemporaryPauses(db);
    final map = <int, List<Map<String, dynamic>>>{};
    final cleanIds = requestIds.where((id) => id > 0).toSet().toList();
    if (cleanIds.isEmpty) return map;

    final ph = List.filled(cleanIds.length, '?').join(',');
    final rows = db.select(
      '''
      SELECT * FROM TemporaryServicePauses
      WHERE request_id IN ($ph) AND status = 'Active'
      ORDER BY from_date ASC, pause_id DESC;
      ''',
      cleanIds,
    );
    for (final row in rows) {
      final rid = row['request_id'] as int;
      map.putIfAbsent(rid, () => []).add(Map<String, dynamic>.from(row));
    }
    return map;
  }

  static String? getEligibleSubscriptionBlockReason(
    Map<String, dynamic> srRow, [
    Map<String, dynamic>? latestTermRow,
  ]) {
    final rawStatus = (srRow['status'] ?? '').toString().trim().toUpperCase();
    if (rawStatus != 'ACCEPTED' &&
        rawStatus != 'IN PROGRESS' &&
        rawStatus != 'ACTIVE') {
      return 'Subscription #${srRow['request_id']} is ${srRow['status'] ?? 'inactive'} and cannot be paused or resumed.';
    }
    final lc = JsonScheduleHelper.getLifecycleInfo(srRow['selected_days'], latestTermRow);
    if (lc.isEnded) {
      return 'Subscription #${srRow['request_id']} has already ended permanently.';
    }
    if (lc.isPaused) {
      return 'Subscription #${srRow['request_id']} already has a pending termination request.';
    }
    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(srRow['selected_days']);
    if ((parsed['request_kind'] ?? '').toString().toLowerCase() == 'extra') {
      return 'Extra request #${srRow['request_id']} is not a regular recurring subscription.';
    }
    return null;
  }

  static bool isDateScheduledForRequest(Map<String, dynamic> srRow, String dateStr) {
    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(srRow['selected_days']);
    final startDate = JsonScheduleHelper.formatSqlDate(srRow['start_date']);
    if (startDate != null && dateStr.compareTo(startDate) < 0) return false;

    final lc = parsed['subscription_lifecycle'];
    if (lc is Map && (lc['state'] == 'Ended' || lc['state'] == 'Paused')) {
      final pausedFrom = JsonScheduleHelper.formatSqlDate(lc['paused_from_date']);
      if (pausedFrom != null && dateStr.compareTo(pausedFrom) >= 0) return false;
      if (pausedFrom == null) return false;
    }

    final visitStatuses = parsed['visit_statuses'];
    if (visitStatuses is Map && visitStatuses[dateStr] is Map) {
      if (visitStatuses[dateStr]['status'] == 'Paused') return false;
    }
    final tp = parsed['temporary_pause'];
    if (tp is Map &&
        tp['status'] == 'Active' &&
        tp['from_date'] != null &&
        tp['to_date'] != null) {
      if (dateStr.compareTo(tp['from_date'].toString()) >= 0 &&
          dateStr.compareTo(tp['to_date'].toString()) <= 0) {
        return false;
      }
    }

    final requestKind = (parsed['request_kind'] ?? 'Regular').toString();
    if (requestKind == 'Extra') {
      final cancelledSet = <String>{};
      if (parsed['cancelled_dates'] is List) {
        for (final d in parsed['cancelled_dates'] as List) {
          final f = JsonScheduleHelper.formatSqlDate(d);
          if (f != null) cancelledSet.add(f);
        }
      }
      if (cancelledSet.contains(dateStr)) return false;
      final selectedDates = parsed['selected_dates'];
      if (selectedDates is List) {
        for (final d in selectedDates) {
          if (!ExtraDatesHelper.isExtraDateAccepted(d, srRow['status']?.toString() ?? 'Pending')) {
            continue;
          }
          final f = JsonScheduleHelper.formatSqlDate(d is Map ? d['date'] : d);
          if (f == dateStr) return true;
        }
      }
      return false;
    }

    if (OneTimeSubscriptionHelper.isOneTimeSubscription(parsed)) {
      final oneTimeDate =
          OneTimeSubscriptionHelper.getOneTimeScheduledDate(parsed, srRow['start_date']);
      return oneTimeDate != null && dateStr == oneTimeDate;
    }

    final repeatType = (parsed['repeat_type'] ?? '').toString().toLowerCase();
    if (repeatType == 'daily') return true;

    final dayName = ExtraDatesHelper.getDayNameFromYmd(dateStr).toLowerCase();
    if (parsed['days'] is List && (parsed['days'] as List).isNotEmpty) {
      return (parsed['days'] as List).any((d) {
        final label = d is String
            ? d
            : (d is Map ? (d['day_title'] ?? d['day'] ?? d['name'] ?? '') : '');
        return label.toString().trim().toLowerCase() == dayName;
      });
    }

    if (parsed['raw_days'] is String && parsed['raw_days'].toString().trim().isNotEmpty) {
      return parsed['raw_days']
          .toString()
          .split(',')
          .map((x) => x.trim().toLowerCase())
          .contains(dayName);
    }

    return true;
  }

  static List<String> _collectScheduledDatesInRange(
    Map<String, dynamic> srRow,
    String fromYmd,
    String toYmd,
  ) {
    final total = countDaysInclusive(fromYmd, toYmd);
    final limit = total < maxMaterializedDateExpansion ? total : maxMaterializedDateExpansion;
    final dates = <String>[];
    for (var i = 0; i < limit; i++) {
      final d = addDaysYmd(fromYmd, i);
      if (isDateScheduledForRequest(srRow, d)) {
        dates.add(d);
      }
    }
    return dates;
  }

  static void _insertNotificationIfUnique(
    Database db, {
    required int userId,
    int? senderUserId,
    int? requestId,
    required String notificationType,
    required String title,
    required String message,
    String? serviceDate,
    int? relatedId,
  }) {
    final dup = db.select(
      '''
      SELECT notification_id FROM Notifications
      WHERE user_id = ? AND request_id = ? AND notification_type = ? AND related_notification_id = ?
      LIMIT 1;
      ''',
      [userId, requestId, notificationType, relatedId],
    );
    if (dup.isNotEmpty) return;

    final nowIso = AppClockHelper.getAppNowIso(db);
    db.execute(
      '''
      INSERT INTO Notifications (
        user_id, sender_user_id, request_id, notification_type,
        title, message, is_read, created_at, service_date, related_notification_id
      ) VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?, ?);
      ''',
      [
        userId,
        senderUserId,
        requestId,
        notificationType,
        title,
        message,
        nowIso,
        serviceDate,
        relatedId,
      ],
    );
  }

  static List<Map<String, dynamic>> createTemporaryPauses(
    Database db, {
    required int userId,
    required String role,
    required List<int> requestIds,
    required String fromDate,
    required String toDate,
    dynamic reason,
  }) {
    reconcileExpiredTemporaryPauses(db);
    final today = AppClockHelper.getAppTodayDateString(db);
    final upperRole = role.trim().toUpperCase();
    final pauseSource = upperRole == 'PROVIDER' ? 'Provider' : 'Resident';
    final rawReason = (reason ?? '').toString().trim();
    final cleanReason = rawReason.isEmpty
        ? null
        : (rawReason.length > 300 ? rawReason.substring(0, 300) : rawReason);

    if (!isValidYmd(fromDate) || !isValidYmd(toDate)) {
      throw const LocalRouteException(400, 'Valid From Date and To Date (YYYY-MM-DD) are required.');
    }
    if (fromDate.compareTo(today) < 0) {
      throw LocalRouteException(400, 'From Date cannot be in the past (today is $today).');
    }
    if (toDate.compareTo(fromDate) < 0) {
      throw const LocalRouteException(400, 'To Date must be on or after From Date.');
    }
    if (countDaysInclusive(fromDate, toDate) > maxPauseRangeDays) {
      throw const LocalRouteException(400, 'Temporary pause cannot exceed $maxPauseRangeDays days.');
    }

    final cleanIds = requestIds.where((id) => id > 0).toSet().toList();
    if (cleanIds.isEmpty) {
      throw const LocalRouteException(400, 'At least one eligible subscription must be selected.');
    }

    final createdPauses = <Map<String, dynamic>>[];
    final pendingNotifications = <Map<String, dynamic>>[];

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      final userCheck = txDb.select(
        'SELECT user_id, user_name, role FROM Users WHERE user_id = ?;',
        [userId],
      );
      if (userCheck.isEmpty) {
        throw const LocalRouteException(404, 'Authenticated user not found.');
      }
      final actorUser = userCheck.first;
      if ((actorUser['role'] ?? '').toString().trim().toUpperCase() != upperRole) {
        throw const LocalRouteException(403, 'User role does not match pause action.');
      }

      for (final reqId in cleanIds) {
        final srRes = txDb.select(
          '''
          SELECT
            sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
            sr.start_date, sr.selected_days, sr.status,
            s.name AS subservice_name, s.service_name AS parent_service_name,
            sp.provider_id AS resolved_sp_provider_id,
            COALESCE(sp.user_id, sr.provider_id) AS provider_user_id,
            u_res.user_name AS resident_name, u_prov.user_name AS provider_name,
            term.termination_id AS term_id, term.status AS term_status, term.paused_from_date AS term_paused_from_date
          FROM ServiceRequests sr
          LEFT JOIN ServiceProviders sp ON (
            sp.provider_id = sr.provider_id
            OR (sp.user_id = sr.provider_id AND sp.subservice_id = sr.sub_service_id)
          )
          LEFT JOIN SubService s ON sr.sub_service_id = s.Id
          INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
          LEFT JOIN Users u_prov ON COALESCE(sp.user_id, sr.provider_id) = u_prov.user_id
          LEFT JOIN SubscriptionTerminationRequests term ON term.termination_id = (
            SELECT tr.termination_id FROM SubscriptionTerminationRequests tr
            WHERE tr.request_id = sr.request_id ORDER BY tr.termination_id DESC LIMIT 1
          )
          WHERE sr.request_id = ?
          LIMIT 1;
          ''',
          [reqId],
        );

        if (srRes.isEmpty) {
          throw LocalRouteException(404, 'Subscription #$reqId not found.');
        }
        final srRow = Map<String, dynamic>.from(srRes.first);

        if (upperRole == 'RESIDENT' && srRow['resident_id'] != userId) {
          throw const LocalRouteException(403, 'You do not own this resident service subscription.');
        }
        if (upperRole == 'PROVIDER' &&
            srRow['provider_user_id'] != userId &&
            srRow['provider_id'] != userId) {
          throw const LocalRouteException(403, 'You do not own this customer subscription.');
        }

        final termRow = srRow['term_id'] != null
            ? {
                'termination_id': srRow['term_id'],
                'status': srRow['term_status'],
                'paused_from_date': srRow['term_paused_from_date'],
              }
            : null;
        final blockReason = getEligibleSubscriptionBlockReason(srRow, termRow);
        if (blockReason != null) {
          throw LocalRouteException(409, blockReason);
        }

        final overlapRes = txDb.select(
          '''
          SELECT pause_id, substr(from_date, 1, 10) AS from_date, substr(to_date, 1, 10) AS to_date, pause_source
          FROM TemporaryServicePauses
          WHERE request_id = ? AND status = 'Active' AND from_date <= ? AND to_date >= ?
          LIMIT 1;
          ''',
          [reqId, toDate, fromDate],
        );
        if (overlapRes.isNotEmpty) {
          final ov = overlapRes.first;
          throw LocalRouteException(
            409,
            'Subscription #$reqId is already paused from ${ov['from_date']} to ${ov['to_date']} (${ov['pause_source']}).',
          );
        }

        final nowIso = DateTime.now().toUtc().toIso8601String();
        final insRes = txDb.select(
          '''
          INSERT INTO TemporaryServicePauses (
            request_id, resident_id, provider_user_id, provider_offering_id,
            pause_source, from_date, to_date, status, reason, created_by_user_id, created_at, updated_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, 'Active', ?, ?, ?, ?)
          RETURNING *;
          ''',
          [
            reqId,
            srRow['resident_id'],
            srRow['provider_user_id'],
            srRow['resolved_sp_provider_id'],
            pauseSource,
            fromDate,
            toDate,
            cleanReason,
            userId,
            nowIso,
            nowIso,
          ],
        );
        final inserted = Map<String, dynamic>.from(insRes.first);

        final attRes = txDb.select(
          '''
          SELECT substr(delivery_date, 1, 10) AS delivery_date, attendance_status
          FROM DeliveryAttendances
          WHERE request_id = ? AND delivery_date BETWEEN ? AND ?;
          ''',
          [reqId, fromDate, toDate],
        );
        final recordedAttendanceDates = attRes
            .where((a) => terminalDeliveryAttendanceStatuses.contains(a['attendance_status']))
            .map((a) => a['delivery_date'].toString())
            .toSet();

        final scheduledDates = _collectScheduledDatesInRange(srRow, fromDate, toDate);
        final parsed = JsonScheduleHelper.parseSelectedDaysSafe(srRow['selected_days']);
        if (parsed['visit_statuses'] is! Map) {
          parsed['visit_statuses'] = <String, dynamic>{};
        }
        final visitStatuses = Map<String, dynamic>.from(parsed['visit_statuses'] as Map);
        final pausedDatesApplied = <String>[];
        final skippedCompletedDates = <String>[];

        for (final dateStr in scheduledDates) {
          final existingEntry = visitStatuses[dateStr];
          final existingStatus = existingEntry is Map ? (existingEntry['status'] ?? '').toString() : '';
          if (recordedAttendanceDates.contains(dateStr) ||
              protectedVisitStatuses.contains(existingStatus)) {
            skippedCompletedDates.add(dateStr);
            continue;
          }
          visitStatuses[dateStr] = {
            'status': 'Paused',
            'pause_id': inserted['pause_id'],
            'pause_source': pauseSource,
            'paused_at': nowIso,
            if (cleanReason != null) 'reason': cleanReason,
          };
          pausedDatesApplied.add(dateStr);
        }
        parsed['visit_statuses'] = visitStatuses;
        parsed['temporary_pause'] = {
          'pause_id': inserted['pause_id'],
          'pause_source': pauseSource,
          'from_date': fromDate,
          'to_date': toDate,
          'status': 'Active',
          'reason': cleanReason,
          'created_at': nowIso,
        };

        txDb.execute(
          'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
          [jsonEncode(parsed), reqId],
        );

        final formatted = formatTemporaryPauseRow({
          ...inserted,
          'subservice_name': srRow['subservice_name'],
          'parent_service_name': srRow['parent_service_name'],
          'resident_name': srRow['resident_name'],
          'provider_name': srRow['provider_name'],
        }, today)!;
        formatted['paused_dates_count'] = pausedDatesApplied.length;
        formatted['preserved_completed_dates'] = skippedCompletedDates;
        createdPauses.add(formatted);

        final displayService = formatted['display_service'];
        if (upperRole == 'RESIDENT') {
          final resName =
              (srRow['resident_name'] ?? actorUser['user_name'] ?? 'Resident')
                  .toString()
                  .trim();
          pendingNotifications.add({
            'userId': srRow['provider_user_id'],
            'senderUserId': userId,
            'requestId': reqId,
            'notificationType': 'ServicePaused',
            'title': 'Resident Out of Station',
            'message': '$resName will be out of station from $fromDate to $toDate.',
            'serviceDate': fromDate,
            'relatedId': inserted['pause_id'],
          });
        } else {
          pendingNotifications.add({
            'userId': srRow['resident_id'],
            'senderUserId': userId,
            'requestId': reqId,
            'notificationType': 'ServicePaused',
            'title': 'Deliveries Temporarily Paused',
            'message':
                '${srRow['provider_name'] ?? actorUser['user_name']} temporarily paused $displayService deliveries from $fromDate to $toDate. Your subscription remains active.',
            'serviceDate': fromDate,
            'relatedId': inserted['pause_id'],
          });
        }
      }
    });

    for (final n in pendingNotifications) {
      _insertNotificationIfUnique(
        db,
        userId: n['userId'] as int,
        senderUserId: n['senderUserId'] as int?,
        requestId: n['requestId'] as int?,
        notificationType: n['notificationType'] as String,
        title: n['title'] as String,
        message: n['message'] as String,
        serviceDate: n['serviceDate'] as String?,
        relatedId: n['relatedId'] as int?,
      );
    }

    return createdPauses;
  }

  static List<Map<String, dynamic>> resumeTemporaryPauses(
    Database db, {
    required int userId,
    required String role,
    required List<int> pauseIds,
  }) {
    reconcileExpiredTemporaryPauses(db);
    final today = AppClockHelper.getAppTodayDateString(db);
    final upperRole = role.trim().toUpperCase();
    final cleanIds = pauseIds.where((id) => id > 0).toSet().toList();
    if (cleanIds.isEmpty) {
      throw const LocalRouteException(400, 'At least one paused service must be selected to resume.');
    }

    final resumedPauses = <Map<String, dynamic>>[];
    final pendingNotifications = <Map<String, dynamic>>[];

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      final userCheck = txDb.select(
        'SELECT user_id, user_name, role FROM Users WHERE user_id = ?;',
        [userId],
      );
      if (userCheck.isEmpty) {
        throw const LocalRouteException(404, 'Authenticated user not found.');
      }
      final actorUser = userCheck.first;
      if ((actorUser['role'] ?? '').toString().trim().toUpperCase() != upperRole) {
        throw const LocalRouteException(403, 'User role does not match resume action.');
      }

      for (final pauseId in cleanIds) {
        final pRes = txDb.select(
          '''
          SELECT
            tp.*, sr.status AS request_status, sr.selected_days, sr.provider_id, sr.sub_service_id,
            s.name AS subservice_name, s.service_name AS parent_service_name,
            u_res.user_name AS resident_name, u_prov.user_name AS provider_name,
            term.termination_id AS term_id, term.status AS term_status, term.paused_from_date AS term_paused_from_date
          FROM TemporaryServicePauses tp
          INNER JOIN ServiceRequests sr ON tp.request_id = sr.request_id
          LEFT JOIN SubService s ON sr.sub_service_id = s.Id
          INNER JOIN Users u_res ON tp.resident_id = u_res.user_id
          INNER JOIN Users u_prov ON tp.provider_user_id = u_prov.user_id
          LEFT JOIN SubscriptionTerminationRequests term ON term.termination_id = (
            SELECT tr.termination_id FROM SubscriptionTerminationRequests tr
            WHERE tr.request_id = sr.request_id ORDER BY tr.termination_id DESC LIMIT 1
          )
          WHERE tp.pause_id = ?
          LIMIT 1;
          ''',
          [pauseId],
        );

        if (pRes.isEmpty) {
          throw LocalRouteException(404, 'Pause record #$pauseId not found.');
        }
        final pRow = Map<String, dynamic>.from(pRes.first);

        if (upperRole == 'RESIDENT' && pRow['resident_id'] != userId) {
          throw const LocalRouteException(403, 'You do not own this paused service.');
        }
        if (upperRole == 'PROVIDER' && pRow['provider_user_id'] != userId) {
          throw const LocalRouteException(403, 'You do not own this paused customer delivery.');
        }
        if (pRow['status'] != 'Active') {
          throw LocalRouteException(409, 'Pause #$pauseId is already ${pRow['status']}.');
        }

        final termRow = pRow['term_id'] != null
            ? {
                'termination_id': pRow['term_id'],
                'status': pRow['term_status'],
                'paused_from_date': pRow['term_paused_from_date'],
              }
            : null;
        final blockReason = getEligibleSubscriptionBlockReason(
          {
            'request_id': pRow['request_id'],
            'status': pRow['request_status'],
            'selected_days': pRow['selected_days'],
          },
          termRow,
        );
        if (blockReason != null) {
          throw LocalRouteException(409, blockReason);
        }

        final fromDate = JsonScheduleHelper.formatSqlDate(pRow['from_date'])!;
        final toDate = JsonScheduleHelper.formatSqlDate(pRow['to_date'])!;
        final effectiveResumeDate = fromDate.compareTo(today) > 0 ? fromDate : today;
        final nextStatus = today.compareTo(fromDate) < 0 ? 'Cancelled' : 'Resumed';
        final nowIso = DateTime.now().toUtc().toIso8601String();

        final updRes = txDb.select(
          '''
          UPDATE TemporaryServicePauses
          SET status = ?, resumed_by_user_id = ?, resumed_at = ?, actual_resume_date = ?, updated_at = ?
          WHERE pause_id = ?
          RETURNING *;
          ''',
          [nextStatus, userId, nowIso, today, nowIso, pauseId],
        );
        final updatedPause = Map<String, dynamic>.from(updRes.first);

        final parsed = JsonScheduleHelper.parseSelectedDaysSafe(pRow['selected_days']);
        if (parsed['visit_statuses'] is Map) {
          final vs = Map<String, dynamic>.from(parsed['visit_statuses'] as Map);
          final keysToRemove = <String>[];
          for (final entry in vs.entries) {
            final v = entry.value;
            if (v is Map &&
                v['status'] == 'Paused' &&
                (v['pause_id'] == pauseId || v['pause_id'] == null) &&
                entry.key.compareTo(effectiveResumeDate) >= 0) {
              keysToRemove.add(entry.key);
            }
          }
          for (final k in keysToRemove) {
            vs.remove(k);
          }
          parsed['visit_statuses'] = vs;
        }

        final otherActiveRes = txDb.select(
          '''
          SELECT * FROM TemporaryServicePauses
          WHERE request_id = ? AND status = 'Active' AND pause_id <> ?
          ORDER BY from_date ASC LIMIT 1;
          ''',
          [pRow['request_id'], pauseId],
        );
        if (otherActiveRes.isNotEmpty) {
          final nxt = otherActiveRes.first;
          parsed['temporary_pause'] = {
            'pause_id': nxt['pause_id'],
            'pause_source': nxt['pause_source'],
            'from_date': JsonScheduleHelper.formatSqlDate(nxt['from_date']),
            'to_date': JsonScheduleHelper.formatSqlDate(nxt['to_date']),
            'status': 'Active',
            'reason': nxt['reason'],
          };
        } else {
          parsed.remove('temporary_pause');
        }

        txDb.execute(
          'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
          [jsonEncode(parsed), pRow['request_id']],
        );

        final formatted = formatTemporaryPauseRow({
          ...updatedPause,
          'subservice_name': pRow['subservice_name'],
          'parent_service_name': pRow['parent_service_name'],
          'resident_name': pRow['resident_name'],
          'provider_name': pRow['provider_name'],
        }, today)!;
        formatted['effective_resume_date'] = effectiveResumeDate;
        resumedPauses.add(formatted);

        final displayService = formatted['display_service'];
        final dateNote = today.compareTo(fromDate) < 0
            ? 'scheduled pause ($fromDate to $toDate) was cancelled before starting'
            : 'service resumed early from $effectiveResumeDate (previously paused $fromDate to $toDate)';

        if (upperRole == 'RESIDENT') {
          pendingNotifications.add({
            'userId': pRow['provider_user_id'],
            'senderUserId': userId,
            'requestId': pRow['request_id'],
            'notificationType': 'ServiceResumed',
            'title': 'Service Resumed Early',
            'message': '${pRow['resident_name'] ?? actorUser['user_name']} resumed $displayService: $dateNote.',
            'serviceDate': effectiveResumeDate,
            'relatedId': pauseId,
          });
        } else {
          pendingNotifications.add({
            'userId': pRow['resident_id'],
            'senderUserId': userId,
            'requestId': pRow['request_id'],
            'notificationType': 'ServiceResumed',
            'title': 'Deliveries Resumed Early',
            'message': '${pRow['provider_name'] ?? actorUser['user_name']} resumed $displayService: $dateNote.',
            'serviceDate': effectiveResumeDate,
            'relatedId': pauseId,
          });
        }
      }
    });

    for (final n in pendingNotifications) {
      _insertNotificationIfUnique(
        db,
        userId: n['userId'] as int,
        senderUserId: n['senderUserId'] as int?,
        requestId: n['requestId'] as int?,
        notificationType: n['notificationType'] as String,
        title: n['title'] as String,
        message: n['message'] as String,
        serviceDate: n['serviceDate'] as String?,
        relatedId: n['relatedId'] as int?,
      );
    }

    return resumedPauses;
  }
}
