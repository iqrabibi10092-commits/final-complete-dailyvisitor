import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../db_manager.dart';
import '../helpers/app_helpers.dart';
import '../helpers/schedule_helpers.dart';

class SubscriptionTerminationHandler {
  static LocalResponse createTerminationRequest(
    Database db, {
    required int requestId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final rawUserId = headers['x-user-id'] ??
        body['user_id'] ??
        body['resident_id'] ??
        body['provider_user_id'];
    final currentUserId = int.tryParse((rawUserId ?? '').toString());
    final cleanReason = (body['reason'] ?? '').toString().trim();
    final rawComment = body['comment'] != null ? body['comment'].toString().trim() : '';
    final cleanComment = rawComment.isNotEmpty ? rawComment : null;
    final rawIsPublic = body['is_public'];
    final isPublicInt = (rawIsPublic == false ||
            rawIsPublic == 0 ||
            rawIsPublic?.toString().trim().toLowerCase() == 'false' ||
            rawIsPublic?.toString().trim() == '0' ||
            rawIsPublic?.toString().trim().toLowerCase() == 'private')
        ? 0
        : 1;

    if (requestId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid subscription request_id is required.',
      });
    }
    if (currentUserId == null || currentUserId <= 0) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid authenticated user ID is required.',
      });
    }
    if (cleanReason.length < 3) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Please provide a clear termination reason (at least 3 characters).',
      });
    }
    if (cleanReason.length > 500) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Termination reason cannot exceed 500 characters.',
      });
    }
    if (cleanComment != null && cleanComment.length > 1000) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Termination comment cannot exceed 1000 characters.',
      });
    }

    try {
      return LocalDatabaseManager.instance.runInTransaction((txDb) {
        final userCheck = txDb.select(
          'SELECT user_id, user_name, role FROM Users WHERE user_id = ?;',
          [currentUserId],
        );
        if (userCheck.isEmpty) {
          return const LocalResponse(404, {
            'success': false,
            'message': 'Authenticated user not found.',
          });
        }
        final initiatorUser = userCheck.first;
        final initiatorRole = (initiatorUser['role'] ?? '').toString().trim().toUpperCase();

        final srQuery = txDb.select(
          '''
          SELECT
            sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
            sr.selected_days, sr.status,
            s.name AS subservice_name, s.service_name AS parent_service_name,
            sp.user_id AS provider_user_id,
            u_res.user_name AS resident_name, u_prov.user_name AS provider_name
          FROM ServiceRequests sr
          INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
          INNER JOIN SubService s ON sr.sub_service_id = s.Id
          INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
          INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
          WHERE sr.request_id = ?
          LIMIT 1;
          ''',
          [requestId],
        );
        if (srQuery.isEmpty) {
          return const LocalResponse(404, {
            'success': false,
            'message': 'Subscription not found.',
          });
        }

        final sr = srQuery.first;
        final parsed = JsonScheduleHelper.parseSelectedDaysSafe(sr['selected_days']);

        if ((parsed['request_kind'] ?? '').toString().toLowerCase() == 'extra') {
          return const LocalResponse(400, {
            'success': false,
            'message':
                'Extra service requests cannot be unsubscribed; cancel individual dates instead.',
          });
        }

        final dbStatus = (sr['status'] ?? '').toString().trim().toUpperCase();
        if (dbStatus != 'ACCEPTED' && dbStatus != 'ACTIVE') {
          return const LocalResponse(400, {
            'success': false,
            'message': 'Only active subscriptions can be requested for termination.',
          });
        }

        late int recipientUserId;
        late String recipientRole;
        if (initiatorRole == 'RESIDENT' && sr['resident_id'] == currentUserId) {
          recipientUserId = sr['provider_user_id'] as int;
          recipientRole = 'PROVIDER';
        } else if (initiatorRole == 'PROVIDER' &&
            (sr['provider_user_id'] == currentUserId || sr['provider_id'] == currentUserId)) {
          recipientUserId = sr['resident_id'] as int;
          recipientRole = 'RESIDENT';
        } else {
          return const LocalResponse(403, {
            'success': false,
            'message': 'Unauthorized: You can only request termination for your own subscription.',
          });
        }

        final currentLifecycle = JsonScheduleHelper.getLifecycleInfo(parsed);
        if (currentLifecycle.isEnded) {
          return const LocalResponse(400, {
            'success': false,
            'message': 'This subscription has already ended.',
          });
        }

        final existingPending = txDb.select(
          "SELECT termination_id FROM SubscriptionTerminationRequests WHERE request_id = ? AND status = 'Pending' LIMIT 1;",
          [requestId],
        );
        if (existingPending.isNotEmpty || currentLifecycle.isPaused) {
          return const LocalResponse(409, {
            'success': false,
            'message': 'An unsubscribe request is already pending for this subscription.',
          });
        }

        final pausedFromDate = AppClockHelper.getAppTodayDateString(txDb);
        final nowIso = DateTime.now().toUtc().toIso8601String();
        final insRes = txDb.select(
          '''
          INSERT INTO SubscriptionTerminationRequests (
            request_id, initiator_user_id, initiator_role,
            recipient_user_id, recipient_role, reason, comment, is_public,
            status, paused_from_date, created_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'Pending', ?, ?)
          RETURNING *;
          ''',
          [
            requestId,
            currentUserId,
            initiatorRole,
            recipientUserId,
            recipientRole,
            cleanReason,
            cleanComment,
            isPublicInt,
            pausedFromDate,
            nowIso,
          ],
        );
        final termRow = Map<String, dynamic>.from(insRes.first);

        parsed['subscription_lifecycle'] = {
          'state': 'Paused',
          'termination_id': termRow['termination_id'],
          'paused_from_date': pausedFromDate,
          'initiator_user_id': currentUserId,
          'initiator_role': initiatorRole,
          'initiator_name': initiatorUser['user_name'] ??
              (initiatorRole == 'RESIDENT' ? 'Resident' : 'Provider'),
          'recipient_user_id': recipientUserId,
          'recipient_role': recipientRole,
          'reason': cleanReason,
          'status': 'Pending',
          'requested_at': nowIso,
        };

        txDb.execute(
          'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
          [jsonEncode(parsed), requestId],
        );

        final serviceDisplayName =
            (sr['subservice_name'] ?? sr['parent_service_name'] ?? 'Service').toString();
        final initiatorLabel =
            initiatorRole == 'RESIDENT' ? 'Resident' : 'Service Provider';
        final notifTitle = 'Unsubscribe Request: $serviceDisplayName';
        final notifMsgRaw =
            '${initiatorUser['user_name']} ($initiatorLabel) requested to end $serviceDisplayName. Reason: $cleanReason';
        final notifMsg = notifMsgRaw.length > 495 ? notifMsgRaw.substring(0, 495) : notifMsgRaw;

        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message,
            is_read, created_at, service_date, sender_user_id, related_notification_id
          ) VALUES (?, ?, 'TerminationRequested', ?, ?, 0, ?, ?, ?, ?);
          ''',
          [
            recipientUserId,
            requestId,
            notifTitle.length > 100 ? notifTitle.substring(0, 100) : notifTitle,
            notifMsg,
            nowIso,
            pausedFromDate,
            currentUserId,
            termRow['termination_id'],
          ],
        );

        return LocalResponse(201, {
          'success': true,
          'message':
              'Unsubscribe request submitted. Future deliveries for this subscription are now paused pending approval.',
          'subscription_state': 'Paused',
          'termination_request': JsonScheduleHelper.formatTerminationRecord({
            ...termRow,
            'initiator_name': initiatorUser['user_name'],
            'recipient_name':
                recipientRole == 'PROVIDER' ? sr['provider_name'] : sr['resident_name'],
          }),
        });
      });
    } catch (e) {
      return LocalResponse(500, {
        'success': false,
        'message': 'Server error submitting unsubscribe request.',
        'error': e.toString(),
      });
    }
  }

  static LocalResponse respondTerminationRequest(
    Database db, {
    required int terminationId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final rawUserId = headers['x-user-id'] ?? body['user_id'];
    final currentUserId = int.tryParse((rawUserId ?? '').toString());
    final rawAction = (body['action'] ?? '').toString().trim().toLowerCase();
    final isApprove =
        rawAction == 'approve' || rawAction == 'approved' || rawAction == 'accept';
    final isReject =
        rawAction == 'reject' || rawAction == 'rejected' || rawAction == 'decline';

    if (terminationId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid termination_id is required.',
      });
    }
    if (currentUserId == null || currentUserId <= 0) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid authenticated user ID is required.',
      });
    }
    if (!isApprove && !isReject) {
      return const LocalResponse(400, {
        'success': false,
        'message': "Action must be 'approve' or 'reject'.",
      });
    }

    return LocalDatabaseManager.instance.runInTransaction((txDb) {
      final termRes = txDb.select(
        '''
        SELECT
          tr.*, sr.selected_days, sr.resident_id, sr.provider_id,
          s.name AS subservice_name, s.service_name AS parent_service_name,
          u_init.user_name AS initiator_name, u_rec.user_name AS recipient_name
        FROM SubscriptionTerminationRequests tr
        INNER JOIN ServiceRequests sr ON tr.request_id = sr.request_id
        INNER JOIN SubService s ON sr.sub_service_id = s.Id
        INNER JOIN Users u_init ON tr.initiator_user_id = u_init.user_id
        INNER JOIN Users u_rec ON tr.recipient_user_id = u_rec.user_id
        WHERE tr.termination_id = ?
        LIMIT 1;
        ''',
        [terminationId],
      );
      if (termRes.isEmpty) {
        return const LocalResponse(404, {
          'success': false,
          'message': 'Termination request not found.',
        });
      }

      final termRow = Map<String, dynamic>.from(termRes.first);
      if (termRow['recipient_user_id'] != currentUserId) {
        return const LocalResponse(403, {
          'success': false,
          'message':
              'Unauthorized: Only the intended recipient can approve or reject this termination request.',
        });
      }
      if (termRow['status'] != 'Pending') {
        return LocalResponse(409, {
          'success': false,
          'message':
              'This termination request has already been ${termRow['status'].toString().toLowerCase()}.',
        });
      }

      final newTermStatus = isApprove ? 'Approved' : 'Rejected';
      final newSubscriptionState = isApprove ? 'Ended' : 'Active';
      final todayStr = AppClockHelper.getAppTodayDateString(txDb);
      final nowIso = DateTime.now().toUtc().toIso8601String();

      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(termRow['selected_days']);
      final existingLc = parsed['subscription_lifecycle'] is Map
          ? Map<String, dynamic>.from(parsed['subscription_lifecycle'] as Map)
          : <String, dynamic>{};
      final existingSrStatus =
          (termRow['request_status'] ?? '').toString().trim().toUpperCase();
      if (existingSrStatus == 'TERMINATED' ||
          existingSrStatus == 'CANCELLED' ||
          existingSrStatus == 'CANCELED' ||
          existingSrStatus == 'REJECTED' ||
          (existingLc['state'] ?? '').toString() == 'Ended') {
        return const LocalResponse(409, {
          'success': false,
          'message':
              'This subscription has already ended and cannot be altered by an older termination request.',
        });
      }

      txDb.execute(
        '''
        UPDATE SubscriptionTerminationRequests
        SET status = ?, responded_at = ?, responded_by_user_id = ?
        WHERE termination_id = ?;
        ''',
        [newTermStatus, nowIso, currentUserId, terminationId],
      );

      if (isApprove) {
        parsed['subscription_lifecycle'] = {
          ...existingLc,
          'state': 'Ended',
          'termination_id': terminationId,
          'paused_from_date': JsonScheduleHelper.formatSqlDate(termRow['paused_from_date']) ??
              existingLc['paused_from_date'] ??
              todayStr,
          'ended_from_date': todayStr,
          'reason': termRow['reason'],
          'initiator_user_id': termRow['initiator_user_id'],
          'initiator_role': termRow['initiator_role'],
          'initiator_name': termRow['initiator_name'],
          'recipient_user_id': termRow['recipient_user_id'],
          'recipient_role': termRow['recipient_role'],
          'recipient_name': termRow['recipient_name'],
          'status': 'Approved',
          'responded_at': nowIso,
          'responded_by_user_id': currentUserId,
        };
      } else {
        parsed['subscription_lifecycle'] = {
          'state': 'Active',
          'resumed_at': nowIso,
          'last_termination_id': terminationId,
          'last_termination_status': 'Rejected',
          'last_termination_reason': termRow['reason'],
          'initiator_user_id': termRow['initiator_user_id'],
          'initiator_role': termRow['initiator_role'],
          'initiator_name': termRow['initiator_name'],
          'recipient_user_id': termRow['recipient_user_id'],
          'recipient_role': termRow['recipient_role'],
          'recipient_name': termRow['recipient_name'],
          'responded_at': nowIso,
          'responded_by_user_id': currentUserId,
        };
      }

      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsed), termRow['request_id']],
      );

      txDb.execute(
        '''
        UPDATE Notifications
        SET is_read = 1
        WHERE related_notification_id = ?
          AND notification_type = 'TerminationRequested'
          AND user_id = ?;
        ''',
        [terminationId, termRow['recipient_user_id']],
      );

      final serviceDisplayName =
          (termRow['subservice_name'] ?? termRow['parent_service_name'] ?? 'Service')
              .toString();
      final responderName = (termRow['recipient_name'] ??
              (termRow['recipient_role'] == 'PROVIDER' ? 'Provider' : 'Resident'))
          .toString();
      final notifType = isApprove ? 'TerminationApproved' : 'TerminationRejected';

      final initiatorNotifTitle = isApprove
          ? 'Unsubscribe Approved: $serviceDisplayName'
          : 'Unsubscribe Rejected: $serviceDisplayName';
      final initiatorNotifMsg = isApprove
          ? '$responderName approved your unsubscribe request for $serviceDisplayName. The subscription has now ended.'
          : '$responderName rejected your unsubscribe request for $serviceDisplayName. Your subscription schedule has resumed.';

      final recipientNotifTitle = isApprove
          ? 'Subscription Ended: $serviceDisplayName'
          : 'Subscription Resumed: $serviceDisplayName';
      final recipientNotifMsg = isApprove
          ? 'You approved the termination request for $serviceDisplayName. The subscription is now ended.'
          : 'You rejected the termination request for $serviceDisplayName. Regular delivery schedule has resumed.';

      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message,
          is_read, created_at, service_date, sender_user_id, related_notification_id
        ) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?);
        ''',
        [
          termRow['initiator_user_id'],
          termRow['request_id'],
          notifType,
          initiatorNotifTitle.length > 100
              ? initiatorNotifTitle.substring(0, 100)
              : initiatorNotifTitle,
          initiatorNotifMsg.length > 495
              ? initiatorNotifMsg.substring(0, 495)
              : initiatorNotifMsg,
          nowIso,
          todayStr,
          currentUserId,
          terminationId,
        ],
      );

      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message,
          is_read, created_at, service_date, sender_user_id, related_notification_id
        ) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?);
        ''',
        [
          termRow['recipient_user_id'],
          termRow['request_id'],
          notifType,
          recipientNotifTitle.length > 100
              ? recipientNotifTitle.substring(0, 100)
              : recipientNotifTitle,
          recipientNotifMsg.length > 495
              ? recipientNotifMsg.substring(0, 495)
              : recipientNotifMsg,
          nowIso,
          todayStr,
          currentUserId,
          terminationId,
        ],
      );

      return LocalResponse(200, {
        'success': true,
        'message': isApprove
            ? 'Unsubscribe approved. $serviceDisplayName has ended.'
            : 'Unsubscribe rejected. $serviceDisplayName has resumed with its original schedule.',
        'status': newTermStatus,
        'subscription_state': newSubscriptionState,
        'termination_request': JsonScheduleHelper.formatTerminationRecord({
          ...termRow,
          'status': newTermStatus,
          'responded_at': nowIso,
          'responded_by_user_id': currentUserId,
        }),
      });
    });
  }

  static LocalResponse getTerminationStatus(
    Database db, {
    required int requestId,
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    if (requestId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId is required.',
      });
    }
    final rawUserId = headers['x-user-id'] ?? query['user_id'];
    final currentUserId = int.tryParse((rawUserId ?? '').toString());

    final srRes = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.provider_id, sr.selected_days, sr.status, sp.user_id AS provider_user_id
      FROM ServiceRequests sr
      LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (srRes.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Subscription not found.',
      });
    }
    final sr = srRes.first;
    if (currentUserId != null && currentUserId > 0) {
      final authorized = sr['resident_id'] == currentUserId ||
          sr['provider_user_id'] == currentUserId ||
          sr['provider_id'] == currentUserId;
      if (!authorized) {
        return const LocalResponse(403, {
          'success': false,
          'message': 'Unauthorized access to this subscription.',
        });
      }
    }

    final histRes = db.select(
      '''
      SELECT tr.*, u_init.user_name AS initiator_name, u_rec.user_name AS recipient_name
      FROM SubscriptionTerminationRequests tr
      INNER JOIN Users u_init ON tr.initiator_user_id = u_init.user_id
      INNER JOIN Users u_rec ON tr.recipient_user_id = u_rec.user_id
      WHERE tr.request_id = ?
      ORDER BY tr.created_at DESC, tr.termination_id DESC;
      ''',
      [requestId],
    );

    final history = histRes
        .map((r) => JsonScheduleHelper.formatTerminationRecord(Map<String, dynamic>.from(r))!)
        .toList();
    final latestRow = histRes.isNotEmpty ? Map<String, dynamic>.from(histRes.first) : null;
    final lifecycle = JsonScheduleHelper.getLifecycleInfo(sr['selected_days'], latestRow);

    return LocalResponse(200, {
      'success': true,
      'request_id': requestId,
      'subscription_state': lifecycle.state,
      'latest_request': history.isNotEmpty ? history.first : null,
      'history': history,
    });
  }

  static Map<String, dynamic> buildMonthlyDeliveryHistory(
    Database db,
    Map<String, dynamic> srRow,
    String? requestedMonth,
  ) {
    final todayStr = AppClockHelper.getAppTodayDateString(db);
    final defaultMonth = todayStr.substring(0, 7);
    final targetMonth =
        (requestedMonth != null && RegExp(r'^\d{4}-\d{2}$').hasMatch(requestedMonth.trim()))
            ? requestedMonth.trim()
            : defaultMonth;

    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(srRow['selected_days']);
    final visitStatuses = parsed['visit_statuses'] is Map
        ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
        : <String, dynamic>{};

    final availableMonthsSet = <String>{defaultMonth, targetMonth};
    final startDateStr = JsonScheduleHelper.formatSqlDate(srRow['start_date']);
    final startMonth =
        (startDateStr != null && startDateStr.length >= 7) ? startDateStr.substring(0, 7) : null;
    if (startMonth != null && RegExp(r'^\d{4}-\d{2}$').hasMatch(startMonth)) {
      availableMonthsSet.add(startMonth);
    }

    final seenDates = <String>{};
    final records = <Map<String, dynamic>>[];
    var totalCompleted = 0;
    var totalUnable = 0;
    var totalPending = 0;

    for (final entry in visitStatuses.entries) {
      if (entry.value is! Map) continue;
      final rawVisit = entry.value as Map;
      final rawDate = entry.key.trim();
      if (rawDate.length < 10) continue;
      final dateStr = rawDate.substring(0, 10);
      if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dateStr)) continue;

      availableMonthsSet.add(dateStr.substring(0, 7));
      if (!dateStr.startsWith('$targetMonth-')) continue;
      if (seenDates.contains(dateStr)) continue;
      seenDates.add(dateStr);

      final rawStatus = (rawVisit['status'] ?? '').toString().trim();
      if (rawStatus.isEmpty) continue;

      final lowerStatus = rawStatus.toLowerCase();
      var canonicalStatus = rawStatus;
      if (lowerStatus == 'completed') {
        canonicalStatus = 'Completed';
        totalCompleted++;
      } else if (lowerStatus == 'unable') {
        canonicalStatus = 'Unable';
        totalUnable++;
      } else if (lowerStatus == 'pending') {
        canonicalStatus = 'Pending';
        totalPending++;
      }

      records.add({
        'date': dateStr,
        'status': canonicalStatus,
        'reason': rawVisit['reason'],
        'started_at': rawVisit['started_at'],
        'arrived_at': rawVisit['arrived_at'],
        'completed_at': rawVisit['completed_at'],
      });
    }

    records.sort((a, b) => (b['date'] as String).compareTo(a['date'] as String));
    final availableMonths = availableMonthsSet.toList()..sort((a, b) => b.compareTo(a));

    return {
      'month': targetMonth,
      'available_months': availableMonths,
      'summary': {
        'month': targetMonth,
        'total_completed': totalCompleted,
        'total_unable': totalUnable,
        'total_pending': totalPending,
        'total_records': records.length,
      },
      'records': records,
    };
  }

  static LocalResponse getMonthlyHistory(
    Database db, {
    required int requestId,
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    if (requestId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId is required.',
      });
    }
    final rawUserId = headers['x-user-id'] ?? query['user_id'];
    final currentUserId = int.tryParse((rawUserId ?? '').toString());
    final rawMonth = (query['month'] ?? '').trim();
    if (rawMonth.isNotEmpty && !RegExp(r'^\d{4}-\d{2}$').hasMatch(rawMonth)) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Month must use YYYY-MM format.',
      });
    }

    final srRes = db.select(
      '''
      SELECT
        sr.request_id, sr.resident_id, sr.provider_id, sr.start_date, sr.selected_days, sr.status,
        sp.user_id AS provider_user_id,
        term.termination_id, term.status AS term_status, term.reason AS term_reason,
        term.initiator_user_id AS term_initiator_user_id, term.initiator_role AS term_initiator_role,
        term.recipient_user_id AS term_recipient_user_id, term.recipient_role AS term_recipient_role,
        term.paused_from_date AS term_paused_from_date
      FROM ServiceRequests sr
      LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      LEFT JOIN SubscriptionTerminationRequests term ON term.termination_id = (
        SELECT tr.termination_id FROM SubscriptionTerminationRequests tr
        WHERE tr.request_id = sr.request_id ORDER BY tr.created_at DESC, tr.termination_id DESC LIMIT 1
      )
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );

    if (srRes.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Subscription not found.',
      });
    }
    final sr = Map<String, dynamic>.from(srRes.first);
    if (currentUserId != null && currentUserId > 0) {
      final authorized = sr['resident_id'] == currentUserId ||
          sr['provider_user_id'] == currentUserId ||
          sr['provider_id'] == currentUserId;
      if (!authorized) {
        return const LocalResponse(403, {
          'success': false,
          'message': 'Unauthorized access to this subscription history.',
        });
      }
    }

    final latestTermRow = sr['termination_id'] != null
        ? {
            'termination_id': sr['termination_id'],
            'status': sr['term_status'],
            'reason': sr['term_reason'],
            'initiator_user_id': sr['term_initiator_user_id'],
            'initiator_role': sr['term_initiator_role'],
            'recipient_user_id': sr['term_recipient_user_id'],
            'recipient_role': sr['term_recipient_role'],
            'paused_from_date': sr['term_paused_from_date'],
          }
        : null;
    final lifecycle = JsonScheduleHelper.getLifecycleInfo(sr['selected_days'], latestTermRow);
    final historyData =
        buildMonthlyDeliveryHistory(db, sr, rawMonth.isNotEmpty ? rawMonth : null);

    return LocalResponse(200, {
      'success': true,
      'request_id': requestId,
      'subscription_state': lifecycle.state,
      'month': historyData['month'],
      'available_months': historyData['available_months'],
      'summary': historyData['summary'],
      'records': historyData['records'],
    });
  }
}
