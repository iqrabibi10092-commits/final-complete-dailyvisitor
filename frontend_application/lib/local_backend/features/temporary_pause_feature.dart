import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../features/temporary_pause_rules.dart';
import '../helpers/app_helpers.dart';
import '../helpers/schedule_helpers.dart';

class TemporaryPauseHandler {
  static int? _resolveAuthUserId({
    required Map<String, String> headers,
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) {
    final raw = headers['x-user-id'] ??
        body?['user_id'] ??
        body?['resident_id'] ??
        body?['provider_user_id'] ??
        query?['user_id'] ??
        query?['resident_id'] ??
        query?['provider_user_id'];
    final parsed = int.tryParse((raw ?? '').toString());
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  static String _buildDisplayService(dynamic parentName, dynamic subName) {
    final p = (parentName ?? '').toString().trim();
    final s = (subName ?? '').toString().trim();
    if (p.isNotEmpty && s.isNotEmpty && p.toLowerCase() != s.toLowerCase()) {
      return '$p - $s';
    }
    return s.isNotEmpty ? s : (p.isNotEmpty ? p : 'Service');
  }

  static Map<String, dynamic> _extractDaysAndShiftSummary(
    dynamic rawSelectedDays,
    dynamic fromTime,
    dynamic toTime,
  ) {
    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(rawSelectedDays);
    final daysList = parsed['days'] is List ? parsed['days'] as List : const [];
    final deliveryDays = <String>[];
    final shiftSet = <String>{};
    var qty = '';

    for (final d in daysList) {
      if (d is String) {
        if (!deliveryDays.contains(d)) deliveryDays.add(d);
      } else if (d is Map) {
        final dt = d['day_title']?.toString();
        if (dt != null && dt.isNotEmpty && !deliveryDays.contains(dt)) {
          deliveryDays.add(dt);
        }
        if (d['quantity'] != null && qty.isEmpty) {
          qty = d['quantity'].toString();
        }
        if (d['shifts'] is List) {
          for (final sh in d['shifts'] as List) {
            final t = (sh is Map ? sh['title'] : sh)?.toString().trim() ?? '';
            if (t.isNotEmpty) shiftSet.add(t);
          }
        }
      }
    }

    final repeatType = (parsed['repeat_type'] ?? 'Weekly').toString();
    if (deliveryDays.isEmpty && repeatType.toLowerCase() == 'daily') {
      deliveryDays.add('Every day');
    }

    return {
      'delivery_days': deliveryDays,
      'shifts': shiftSet.toList(),
      'quantity': qty,
      'from_time': fromTime,
      'to_time': toTime,
    };
  }

  static LocalResponse getResidentServices(
    Database db, {
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    final residentId = _resolveAuthUserId(headers: headers, query: query);
    if (residentId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid resident user ID is required.',
      });
    }

    TemporaryPauseService.reconcileExpiredTemporaryPauses(db);
    final today = AppClockHelper.getAppTodayDateString(db);

    final result = db.select(
      '''
      SELECT
        sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
        substr(sr.start_date, 1, 10) AS start_date, sr.selected_days,
        substr(sr.from_time, 1, 5) AS from_time, substr(sr.to_time, 1, 5) AS to_time,
        sr.status, sr.service_price, sr.price_unit,
        s.name AS subservice_name, s.service_name AS parent_service_name, s.unit AS subservice_unit,
        sp.provider_id AS resolved_sp_provider_id,
        COALESCE(sp.user_id, sr.provider_id) AS provider_user_id,
        u_prov.user_name AS provider_name, u_prov.user_image AS provider_image,
        term.termination_id AS term_id, term.status AS term_status, term.paused_from_date AS term_paused_from_date
      FROM ServiceRequests sr
      LEFT JOIN SubService s ON sr.sub_service_id = s.Id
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
      LEFT JOIN SubscriptionTerminationRequests term ON term.termination_id = (
        SELECT tr.termination_id FROM SubscriptionTerminationRequests tr
        WHERE tr.request_id = sr.request_id ORDER BY tr.termination_id DESC LIMIT 1
      )
      WHERE sr.resident_id = ?
        AND UPPER(sr.status) IN ('ACCEPTED', 'IN PROGRESS', 'ACTIVE')
      ORDER BY sr.request_id DESC;
      ''',
      [residentId],
    );

    final activePausesRes = db.select(
      '''
      SELECT
        tp.*, sr.status AS request_status, sr.selected_days, sr.sub_service_id,
        s.name AS subservice_name, s.service_name AS parent_service_name,
        u_res.user_name AS resident_name, u_prov.user_name AS provider_name, u_prov.user_image AS provider_image
      FROM TemporaryServicePauses tp
      INNER JOIN ServiceRequests sr ON tp.request_id = sr.request_id
      LEFT JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN Users u_res ON tp.resident_id = u_res.user_id
      INNER JOIN Users u_prov ON tp.provider_user_id = u_prov.user_id
      WHERE tp.resident_id = ? AND tp.status = 'Active'
      ORDER BY tp.from_date ASC, tp.pause_id DESC;
      ''',
      [residentId],
    );

    final activePausesByRequest = <int, List<Map<String, dynamic>>>{};
    final activePauses = <Map<String, dynamic>>[];
    for (final raw in activePausesRes) {
      final pRow = Map<String, dynamic>.from(raw);
      final lc = JsonScheduleHelper.getLifecycleInfo(pRow['selected_days']);
      final reqStatusUpper = (pRow['request_status'] ?? '').toString().toUpperCase();
      final eligible =
          (reqStatusUpper == 'ACCEPTED' ||
                  reqStatusUpper == 'IN PROGRESS' ||
                  reqStatusUpper == 'ACTIVE') &&
              !lc.isEnded &&
              !lc.isPaused;
      final formatted = TemporaryPauseService.formatTemporaryPauseRow(
        {...pRow, 'subscription_eligible': eligible},
        today,
      )!;
      activePauses.add(formatted);
      activePausesByRequest
          .putIfAbsent(pRow['request_id'] as int, () => [])
          .add(formatted);
    }

    final services = <Map<String, dynamic>>[];
    for (final raw in result) {
      final row = Map<String, dynamic>.from(raw);
      final termRow = row['term_id'] != null
          ? {
              'termination_id': row['term_id'],
              'status': row['term_status'],
              'paused_from_date': row['term_paused_from_date'],
            }
          : null;
      if (TemporaryPauseService.getEligibleSubscriptionBlockReason(row, termRow) != null) {
        continue;
      }
      final summary =
          _extractDaysAndShiftSummary(row['selected_days'], row['from_time'], row['to_time']);
      final reqPauses = activePausesByRequest[row['request_id']] ?? const [];
      services.add({
        'request_id': row['request_id'],
        'resident_id': row['resident_id'],
        'provider_id': row['provider_id'],
        'provider_user_id': row['provider_user_id'],
        'provider_name': row['provider_name'] ?? 'Provider',
        'provider_image': row['provider_image'],
        'sub_service_id': row['sub_service_id'],
        'service_name': row['subservice_name'] ?? row['parent_service_name'] ?? 'Service',
        'parent_service': row['parent_service_name'] ?? '',
        'display_service':
            _buildDisplayService(row['parent_service_name'], row['subservice_name']),
        'start_date': JsonScheduleHelper.formatSqlDate(row['start_date']),
        'delivery_days': summary['delivery_days'],
        'shifts': summary['shifts'],
        'quantity': summary['quantity'],
        'from_time': summary['from_time'],
        'to_time': summary['to_time'],
        'active_pauses': reqPauses,
        'active_temporary_pause': reqPauses.isNotEmpty ? reqPauses.first : null,
      });
    }

    return LocalResponse(200, {
      'success': true,
      'today_date': today,
      'services': services,
      'active_pauses': activePauses,
    });
  }

  static LocalResponse getResidentPauses(
    Database db, {
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    final residentId = _resolveAuthUserId(headers: headers, query: query);
    if (residentId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid resident user ID is required.',
      });
    }

    TemporaryPauseService.reconcileExpiredTemporaryPauses(db);
    final today = AppClockHelper.getAppTodayDateString(db);
    final includeHistory = (query['include_history'] ?? '').toLowerCase() == 'true';

    final result = db.select(
      '''
      SELECT
        tp.*, sr.status AS request_status, sr.selected_days, sr.sub_service_id,
        s.name AS subservice_name, s.service_name AS parent_service_name,
        u_res.user_name AS resident_name, u_prov.user_name AS provider_name, u_prov.user_image AS provider_image
      FROM TemporaryServicePauses tp
      INNER JOIN ServiceRequests sr ON tp.request_id = sr.request_id
      LEFT JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN Users u_res ON tp.resident_id = u_res.user_id
      INNER JOIN Users u_prov ON tp.provider_user_id = u_prov.user_id
      WHERE tp.resident_id = ?
        ${includeHistory ? '' : "AND tp.status = 'Active'"}
      ORDER BY CASE WHEN tp.status = 'Active' THEN 0 ELSE 1 END, tp.from_date ASC, tp.pause_id DESC;
      ''',
      [residentId],
    );

    final pauses = result.map((raw) {
      final r = Map<String, dynamic>.from(raw);
      final lc = JsonScheduleHelper.getLifecycleInfo(r['selected_days']);
      final st = (r['request_status'] ?? '').toString().toUpperCase();
      final eligible =
          (st == 'ACCEPTED' || st == 'IN PROGRESS' || st == 'ACTIVE') &&
              !lc.isEnded &&
              !lc.isPaused;
      return TemporaryPauseService.formatTemporaryPauseRow(
        {...r, 'subscription_eligible': eligible},
        today,
      )!;
    }).toList();

    return LocalResponse(200, {
      'success': true,
      'today_date': today,
      'pauses': pauses,
    });
  }

  static LocalResponse createResidentPause(
    Database db, {
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final residentId = _resolveAuthUserId(headers: headers, body: body);
    if (residentId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid resident user ID is required.',
      });
    }
    final requestId = int.tryParse((body['request_id'] ?? '').toString()) ?? 0;
    final fromDate = (body['from_date'] ?? '').toString().trim();
    final toDate = (body['to_date'] ?? '').toString().trim();
    final reason = body['reason'];

    try {
      final created = TemporaryPauseService.createTemporaryPauses(
        db,
        userId: residentId,
        role: 'RESIDENT',
        requestIds: [requestId],
        fromDate: fromDate,
        toDate: toDate,
        reason: reason,
      );
      return LocalResponse(201, {
        'success': true,
        'message':
            'Service temporarily paused from $fromDate to $toDate. Provider has been notified.',
        'pause': created.first,
      });
    } on LocalRouteException catch (e) {
      return LocalResponse(e.statusCode, {'success': false, 'message': e.message});
    }
  }

  static LocalResponse resumeResidentPause(
    Database db, {
    required int pauseId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final residentId = _resolveAuthUserId(headers: headers, body: body);
    if (residentId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid resident user ID is required.',
      });
    }
    try {
      final resumed = TemporaryPauseService.resumeTemporaryPauses(
        db,
        userId: residentId,
        role: 'RESIDENT',
        pauseIds: [pauseId],
      );
      return LocalResponse(200, {
        'success': true,
        'message':
            'Service resumed from ${resumed.first['effective_resume_date']}. Provider has been notified.',
        'pause': resumed.first,
      });
    } on LocalRouteException catch (e) {
      return LocalResponse(e.statusCode, {'success': false, 'message': e.message});
    }
  }

  static LocalResponse getProviderServices(
    Database db, {
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    final providerUserId = _resolveAuthUserId(headers: headers, query: query);
    if (providerUserId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid provider user ID is required.',
      });
    }

    TemporaryPauseService.reconcileExpiredTemporaryPauses(db);
    final today = AppClockHelper.getAppTodayDateString(db);

    final result = db.select(
      '''
      SELECT
        sr.request_id, sr.sub_service_id, sr.status, sr.selected_days,
        s.name AS subservice_name, s.service_name AS parent_service_name,
        sp.provider_id AS provider_offering_id,
        term.termination_id AS term_id, term.status AS term_status, term.paused_from_date AS term_paused_from_date
      FROM ServiceRequests sr
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      LEFT JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN SubscriptionTerminationRequests term ON term.termination_id = (
        SELECT tr.termination_id FROM SubscriptionTerminationRequests tr
        WHERE tr.request_id = sr.request_id ORDER BY tr.termination_id DESC LIMIT 1
      )
      WHERE sp.user_id = ?
        AND (sr.provider_id = sp.provider_id OR (sr.provider_id = sp.user_id AND sp.subservice_id = sr.sub_service_id))
        AND UPPER(sr.status) IN ('ACCEPTED', 'IN PROGRESS', 'ACTIVE');
      ''',
      [providerUserId],
    );

    final grouped = <int, Map<String, dynamic>>{};
    final seenPerSub = <int, Set<int>>{};
    for (final raw in result) {
      final row = Map<String, dynamic>.from(raw);
      final termRow = row['term_id'] != null
          ? {
              'termination_id': row['term_id'],
              'status': row['term_status'],
              'paused_from_date': row['term_paused_from_date'],
            }
          : null;
      if (TemporaryPauseService.getEligibleSubscriptionBlockReason(row, termRow) != null) {
        continue;
      }
      final key = row['sub_service_id'] as int;
      grouped.putIfAbsent(key, () => {
            'sub_service_id': key,
            'provider_offering_id': row['provider_offering_id'],
            'service_name': row['subservice_name'] ?? row['parent_service_name'] ?? 'Service',
            'parent_service': row['parent_service_name'] ?? '',
            'display_service':
                _buildDisplayService(row['parent_service_name'], row['subservice_name']),
            'active_customer_count': 0,
          });
      final set = seenPerSub.putIfAbsent(key, () => <int>{});
      final reqId = row['request_id'] as int;
      if (!set.contains(reqId)) {
        set.add(reqId);
        grouped[key]!['active_customer_count'] =
            (grouped[key]!['active_customer_count'] as int) + 1;
      }
    }

    return LocalResponse(200, {
      'success': true,
      'today_date': today,
      'services': grouped.values.toList(),
    });
  }

  static LocalResponse getProviderServiceCustomers(
    Database db, {
    required int subServiceId,
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    final providerUserId = _resolveAuthUserId(headers: headers, query: query);
    if (providerUserId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid provider user ID is required.',
      });
    }
    if (subServiceId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid service ID is required.',
      });
    }

    TemporaryPauseService.reconcileExpiredTemporaryPauses(db);
    final today = AppClockHelper.getAppTodayDateString(db);

    final result = db.select(
      '''
      SELECT
        sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
        substr(sr.start_date, 1, 10) AS start_date, sr.selected_days,
        substr(sr.from_time, 1, 5) AS from_time, substr(sr.to_time, 1, 5) AS to_time,
        sr.status,
        s.name AS subservice_name, s.service_name AS parent_service_name,
        u_res.user_name AS resident_name, u_res.contact_no AS resident_contact, u_res.user_image AS resident_image,
        addr_res.title AS house_name, addr_res.area AS resident_area, addr_res.city AS resident_city,
        term.termination_id AS term_id, term.status AS term_status, term.paused_from_date AS term_paused_from_date
      FROM ServiceRequests sr
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      LEFT JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN Addresses addr_res ON addr_res.address_id = (
        SELECT a2.address_id FROM Addresses a2 WHERE a2.user_id = u_res.user_id ORDER BY a2.address_id DESC LIMIT 1
      )
      LEFT JOIN SubscriptionTerminationRequests term ON term.termination_id = (
        SELECT tr.termination_id FROM SubscriptionTerminationRequests tr
        WHERE tr.request_id = sr.request_id ORDER BY tr.termination_id DESC LIMIT 1
      )
      WHERE sp.user_id = ?
        AND sr.sub_service_id = ?
        AND (sr.provider_id = sp.provider_id OR (sr.provider_id = sp.user_id AND sp.subservice_id = sr.sub_service_id))
        AND UPPER(sr.status) IN ('ACCEPTED', 'IN PROGRESS', 'ACTIVE')
      ORDER BY u_res.user_name ASC, sr.request_id DESC;
      ''',
      [providerUserId, subServiceId],
    );

    final seenReqIds = <int>{};
    final eligibleRows = <Map<String, dynamic>>[];
    for (final raw in result) {
      final r = Map<String, dynamic>.from(raw);
      final reqId = r['request_id'] as int;
      if (seenReqIds.contains(reqId)) continue;
      seenReqIds.add(reqId);
      final termRow = r['term_id'] != null
          ? {
              'termination_id': r['term_id'],
              'status': r['term_status'],
              'paused_from_date': r['term_paused_from_date'],
            }
          : null;
      if (TemporaryPauseService.getEligibleSubscriptionBlockReason(r, termRow) != null) {
        continue;
      }
      eligibleRows.add(r);
    }

    final pauseMap = <int, List<Map<String, dynamic>>>{};
    if (eligibleRows.isNotEmpty) {
      final ids = eligibleRows.map((r) => r['request_id'] as int).toList();
      final ph = List.filled(ids.length, '?').join(',');
      final pRes = db.select(
        "SELECT * FROM TemporaryServicePauses WHERE request_id IN ($ph) AND status = 'Active' ORDER BY from_date ASC;",
        ids,
      );
      for (final raw in pRes) {
        final p = Map<String, dynamic>.from(raw);
        pauseMap
            .putIfAbsent(p['request_id'] as int, () => [])
            .add(TemporaryPauseService.formatTemporaryPauseRow(p, today)!);
      }
    }

    final customers = eligibleRows.map((row) {
      final summary =
          _extractDaysAndShiftSummary(row['selected_days'], row['from_time'], row['to_time']);
      final reqPauses = pauseMap[row['request_id']] ?? const [];
      return {
        'request_id': row['request_id'],
        'resident_id': row['resident_id'],
        'resident_name': row['resident_name'] ?? 'Resident #${row['resident_id']}',
        'resident_contact': row['resident_contact'] ?? '',
        'resident_image': row['resident_image'],
        'house_name': row['house_name'] ?? '',
        'area': row['resident_area'] ?? '',
        'city': row['resident_city'] ?? '',
        'sub_service_id': row['sub_service_id'],
        'service_name':
            _buildDisplayService(row['parent_service_name'], row['subservice_name']),
        'delivery_days': summary['delivery_days'],
        'shifts': summary['shifts'],
        'active_pauses': reqPauses,
        'active_temporary_pause': reqPauses.isNotEmpty ? reqPauses.first : null,
      };
    }).toList();

    return LocalResponse(200, {
      'success': true,
      'today_date': today,
      'customers': customers,
    });
  }

  static LocalResponse getProviderPauses(
    Database db, {
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    final providerUserId = _resolveAuthUserId(headers: headers, query: query);
    if (providerUserId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid provider user ID is required.',
      });
    }

    TemporaryPauseService.reconcileExpiredTemporaryPauses(db);
    final today = AppClockHelper.getAppTodayDateString(db);
    final includeHistory = (query['include_history'] ?? '').toLowerCase() == 'true';

    final result = db.select(
      '''
      SELECT
        tp.*, sr.status AS request_status, sr.selected_days, sr.sub_service_id,
        s.name AS subservice_name, s.service_name AS parent_service_name,
        u_res.user_name AS resident_name, u_res.user_image AS resident_image,
        addr_res.area AS resident_area, addr_res.city AS resident_city,
        u_prov.user_name AS provider_name
      FROM TemporaryServicePauses tp
      INNER JOIN ServiceRequests sr ON tp.request_id = sr.request_id
      LEFT JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN Users u_res ON tp.resident_id = u_res.user_id
      LEFT JOIN Addresses addr_res ON addr_res.address_id = (
        SELECT a2.address_id FROM Addresses a2 WHERE a2.user_id = u_res.user_id ORDER BY a2.address_id DESC LIMIT 1
      )
      INNER JOIN Users u_prov ON tp.provider_user_id = u_prov.user_id
      WHERE tp.provider_user_id = ?
        ${includeHistory ? '' : "AND tp.status = 'Active'"}
      ORDER BY CASE WHEN tp.status = 'Active' THEN 0 ELSE 1 END, tp.from_date ASC, tp.pause_id DESC;
      ''',
      [providerUserId],
    );

    final pauses = result.map((raw) {
      final r = Map<String, dynamic>.from(raw);
      final lc = JsonScheduleHelper.getLifecycleInfo(r['selected_days']);
      final st = (r['request_status'] ?? '').toString().toUpperCase();
      final eligible =
          (st == 'ACCEPTED' || st == 'IN PROGRESS' || st == 'ACTIVE') &&
              !lc.isEnded &&
              !lc.isPaused;
      return TemporaryPauseService.formatTemporaryPauseRow(
        {...r, 'subscription_eligible': eligible},
        today,
      )!;
    }).toList();

    return LocalResponse(200, {
      'success': true,
      'today_date': today,
      'pauses': pauses,
    });
  }

  static LocalResponse createProviderPause(
    Database db, {
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final providerUserId = _resolveAuthUserId(headers: headers, body: body);
    if (providerUserId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid provider user ID is required.',
      });
    }
    final rawIds = body['request_ids'] is List
        ? body['request_ids'] as List
        : (body['request_id'] != null ? [body['request_id']] : const []);
    final reqIds = rawIds
        .map((e) => int.tryParse(e.toString()))
        .whereType<int>()
        .toList();
    final fromDate = (body['from_date'] ?? '').toString().trim();
    final toDate = (body['to_date'] ?? '').toString().trim();
    final reason = body['reason'];

    try {
      final created = TemporaryPauseService.createTemporaryPauses(
        db,
        userId: providerUserId,
        role: 'PROVIDER',
        requestIds: reqIds,
        fromDate: fromDate,
        toDate: toDate,
        reason: reason,
      );
      return LocalResponse(201, {
        'success': true,
        'message':
            '${created.length} customer ${created.length == 1 ? 'delivery' : 'deliveries'} paused from $fromDate to $toDate. Affected customers have been notified.',
        'pauses': created,
      });
    } on LocalRouteException catch (e) {
      return LocalResponse(e.statusCode, {'success': false, 'message': e.message});
    }
  }

  static LocalResponse resumeProviderPause(
    Database db, {
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final providerUserId = _resolveAuthUserId(headers: headers, body: body);
    if (providerUserId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid provider user ID is required.',
      });
    }
    final rawPauseIds = body['pause_ids'] is List
        ? body['pause_ids'] as List
        : (body['pause_id'] != null ? [body['pause_id']] : const []);
    final pauseIds = rawPauseIds
        .map((e) => int.tryParse(e.toString()))
        .whereType<int>()
        .toList();

    try {
      final resumed = TemporaryPauseService.resumeTemporaryPauses(
        db,
        userId: providerUserId,
        role: 'PROVIDER',
        pauseIds: pauseIds,
      );
      return LocalResponse(200, {
        'success': true,
        'message':
            '${resumed.length} ${resumed.length == 1 ? 'delivery' : 'deliveries'} resumed. Affected residents have been notified.',
        'pauses': resumed,
      });
    } on LocalRouteException catch (e) {
      return LocalResponse(e.statusCode, {'success': false, 'message': e.message});
    }
  }
}
