import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../features/attendance_tracking_feature.dart';
import '../features/price_revisions_feature.dart';
import '../features/provider_services_feature.dart';
import '../features/temporary_pause_rules.dart';
import '../helpers/app_helpers.dart';
import '../helpers/date_and_sharing_helpers.dart';
import '../helpers/schedule_helpers.dart';

class ResidentMyServicesHandler {
  static String _normalizeStatus(String? status) {
    if (status == null || status.trim().isEmpty) return 'Pending';
    final s = status.trim().toLowerCase();
    if (s == 'accepted') return 'Accepted';
    if (s == 'rejected') return 'Rejected';
    if (s == 'pending') return 'Pending';
    return status[0].toUpperCase() + status.substring(1).toLowerCase();
  }

  static LocalResponse getResidentServices(
    Database db, {
    int? paramResidentId,
    int? authUserId,
    required Map<String, String> query,
  }) {
    AttendanceService.processExpiredConfirmations(db);
    ProviderHandler.finalizeDueScheduledEndings(db);

    final residentId = paramResidentId ?? int.tryParse(query['resident_id'] ?? '');
    if (residentId == null || residentId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid resident_id is required.',
      });
    }
    if (authUserId != null && authUserId > 0 && authUserId != residentId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: cannot access another resident\'s services.',
      });
    }
    PriceRevisionsHandler.applyDuePriceRevisions(db);
    const hasResident = true;

    final rawRows = db.select(
      '''
      SELECT
        sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
        sr.start_date, sr.selected_days,
        substr(sr.from_time, 1, 5) AS from_time, substr(sr.to_time, 1, 5) AS to_time,
        sr.status, sr.created_at, sr.service_price, sr.price_unit,
        s.name AS subservice_name, s.service_name AS service_name, s.unit AS subservice_unit,
        sp.provider_id AS resolved_sp_provider_id, sp.user_id AS provider_user_id,
        sp.unit_price AS provider_unit_price, sp.is_active AS sp_is_active,
        u_prov.user_name AS provider_name, u_prov.contact_no AS provider_contact, u_prov.user_image AS provider_image,
        addr.area AS resident_area, addr.city AS resident_city, addr.province AS resident_province, addr.title AS resident_address_title,
        term.termination_id AS term_id, term.initiator_user_id AS term_initiator_user_id,
        term.initiator_role AS term_initiator_role, u_init.user_name AS term_initiator_name,
        term.recipient_user_id AS term_recipient_user_id, term.recipient_role AS term_recipient_role,
        u_rec.user_name AS term_recipient_name, term.reason AS term_reason, term.status AS term_status,
        term.paused_from_date AS term_paused_from_date, term.created_at AS term_created_at,
        term.responded_at AS term_responded_at, term.responded_by_user_id AS term_responded_by_user_id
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
      LEFT JOIN Addresses addr ON addr.address_id = (
        SELECT a2.address_id FROM Addresses a2 WHERE a2.user_id = sr.resident_id ORDER BY a2.address_id DESC LIMIT 1
      )
      LEFT JOIN SubscriptionTerminationRequests term ON term.termination_id = (
        SELECT tr.termination_id FROM SubscriptionTerminationRequests tr
        WHERE tr.request_id = sr.request_id ORDER BY tr.created_at DESC, tr.termination_id DESC LIMIT 1
      )
      LEFT JOIN Users u_init ON term.initiator_user_id = u_init.user_id
      LEFT JOIN Users u_rec ON term.recipient_user_id = u_rec.user_id
      WHERE sr.resident_id = ?
      ORDER BY sr.created_at ASC, sr.request_id ASC;
      ''',
      [residentId],
    );

    final seenReqIds = <int>{};
    final rows = <Map<String, dynamic>>[];
    for (final r in rawRows) {
      final rid = r['request_id'] as int;
      if (!seenReqIds.contains(rid)) {
        seenReqIds.add(rid);
        rows.add(Map<String, dynamic>.from(r));
      }
    }

    final spProviderIds = rows
        .map((r) => r['resolved_sp_provider_id'] as int?)
        .whereType<int>()
        .toList();
    final offeredShiftsMap =
        ShiftValidationHelper.fetchProviderOfferedShiftsMap(db, spProviderIds);
    final activePausesMap = TemporaryPauseService.fetchActivePausesMapByRequestIds(
      db,
      rows.map((r) => r['request_id'] as int).toList(),
    );
    final todayYmd = AppClockHelper.getAppTodayDateString(db);

    final parentMap = <int, Map<String, dynamic>>{};
    final parentServices = <Map<String, dynamic>>[];
    final extraRequestsList = <Map<String, dynamic>>[];

    for (final row in rows) {
      dynamic parsedDays;
      var requestKind = 'Regular';
      var serviceType = 'Regular';
      var repeatType = 'Weekly';
      var scheduleList = <dynamic>[];
      var extraDetails = '';
      int? parentRequestId;
      var selectedDates = <dynamic>[];
      var cancelledDates = <dynamic>[];
      var visitStatuses = <String, dynamic>{};

      final rawSel = row['selected_days']?.toString();
      if (rawSel != null && (rawSel.startsWith('{') || rawSel.startsWith('['))) {
        try {
          parsedDays = jsonDecode(rawSel);
        } catch (_) {
          parsedDays = null;
        }
      }

      if (parsedDays is Map) {
        requestKind = (parsedDays['request_kind'] ?? 'Regular').toString();
        serviceType = (parsedDays['service_type'] ?? 'Regular').toString();
        repeatType = (parsedDays['repeat_type'] ?? 'Weekly').toString();
        extraDetails = (parsedDays['extra_details'] ?? '').toString();
        parentRequestId = parsedDays['parent_request_id'] != null
            ? int.tryParse(parsedDays['parent_request_id'].toString())
            : null;
        if (parsedDays['selected_dates'] is List) {
          selectedDates = parsedDays['selected_dates'] as List;
        }
        if (parsedDays['cancelled_dates'] is List) {
          cancelledDates = parsedDays['cancelled_dates'] as List;
        }
        if (parsedDays['visit_statuses'] is Map) {
          visitStatuses = Map<String, dynamic>.from(parsedDays['visit_statuses'] as Map);
        }
        if (parsedDays['days'] is List) {
          scheduleList = List<dynamic>.from(parsedDays['days'] as List);
        }
      } else if (parsedDays is List) {
        scheduleList = List<dynamic>.from(parsedDays);
      } else if (rawSel != null && rawSel.trim().isNotEmpty) {
        scheduleList = rawSel
            .split(',')
            .map((d) => d.trim())
            .where((d) => d.isNotEmpty)
            .map((dayTitle) => {
                  'day_title': dayTitle,
                  'shifts': [
                    {
                      'title': 'General',
                      'from_time': row['from_time'] ?? '06:00',
                      'to_time': row['to_time'] ?? '10:00',
                    }
                  ],
                  'quantity': '',
                })
            .toList();
      }

      final visitsList = <Map<String, dynamic>>[];
      for (final entry in visitStatuses.entries) {
        if (entry.value is! Map) continue;
        final vInfo = entry.value as Map;
        visitsList.add({
          'service_date': entry.key,
          'status': _normalizeStatus(vInfo['status']?.toString()),
          'unable_reason': vInfo['reason'] ?? '',
          'alternative_provider_id':
              vInfo['alternative_provider_id'] ?? vInfo['alternative_user_id'] ?? '',
          'proposed_alternative_provider_name':
              vInfo['proposed_alternative_provider_name'] ??
                  vInfo['alternative_user_name'] ??
                  '',
          'alternative_provider_name':
              vInfo['alternative_user_name'] ??
                  vInfo['proposed_alternative_provider_name'] ??
                  '',
          'actual_provider_id':
              vInfo['actual_provider_id'] ?? vInfo['alternative_user_id'] ?? '',
        });
      }

      final normalizedStatus = _normalizeStatus(row['status']?.toString());
      final latestTermRow = row['term_id'] != null
          ? {
              'termination_id': row['term_id'],
              'request_id': row['request_id'],
              'initiator_user_id': row['term_initiator_user_id'],
              'initiator_role': row['term_initiator_role'],
              'initiator_name': row['term_initiator_name'],
              'recipient_user_id': row['term_recipient_user_id'],
              'recipient_role': row['term_recipient_role'],
              'recipient_name': row['term_recipient_name'],
              'reason': row['term_reason'],
              'status': row['term_status'],
              'paused_from_date': row['term_paused_from_date'],
              'created_at': row['term_created_at'],
              'responded_at': row['term_responded_at'],
              'responded_by_user_id': row['term_responded_by_user_id'],
            }
          : null;
      final lifecycle =
          JsonScheduleHelper.getLifecycleInfo(row['selected_days'], latestTermRow);
      final providerIsInactive =
          row['sp_is_active'] == false || row['sp_is_active'] == 0;
      final isSubscriptionEnded = lifecycle.isEnded || providerIsInactive;
      final oneTimeDate =
          OneTimeSubscriptionHelper.getOneTimeScheduledDate(parsedDays, row['start_date']);
      final rawExpiryDate = oneTimeDate ??
          ((parsedDays is Map &&
                  (parsedDays['end_date'] != null || parsedDays['expiry_date'] != null))
              ? JsonScheduleHelper.formatSqlDate(
                  parsedDays['end_date'] ?? parsedDays['expiry_date'])
              : null);
      final isExpiredSubscription =
          (rawExpiryDate != null && rawExpiryDate.compareTo(todayYmd) < 0) ||
              normalizedStatus == 'Expired';
      final effectiveStatus = isSubscriptionEnded
          ? 'Ended'
          : (lifecycle.isPaused
              ? 'Paused'
              : (isExpiredSubscription ? 'Expired' : normalizedStatus));

      final spProvId = row['resolved_sp_provider_id'] as int?;
      final providerDayMap = spProvId != null ? offeredShiftsMap[spProvId] : null;
      final providerHasConfig = providerDayMap != null && providerDayMap.isNotEmpty;

      if (requestKind != 'Extra' && scheduleList.isNotEmpty) {
        scheduleList = scheduleList.map((dayEntry) {
          if (dayEntry is Map && dayEntry['day_title'] != null) {
            final dayLower = dayEntry['day_title'].toString().trim().toLowerCase();
            final offeredForDay = providerHasConfig
                ? (providerDayMap[dayLower] ?? const <OfferedShiftEntry>[])
                : const <OfferedShiftEntry>[];
            final filteredShifts =
                ShiftValidationHelper.filterDayShiftsByProviderConfig(
              dayEntry['shifts'],
              offeredForDay,
              providerHasConfig,
              row['from_time']?.toString(),
              row['to_time']?.toString(),
            );
            return {...Map<String, dynamic>.from(dayEntry), 'shifts': filteredShifts};
          }
          return dayEntry;
        }).toList();
      }

      final deliveryDays = <String>[];
      final shiftTitles = <String>[];
      final seenShiftKeys = <String>{};
      var quantityVal = '';

      if (scheduleList.isNotEmpty) {
        for (final d in scheduleList) {
          if (d is String) {
            if (!deliveryDays.contains(d)) deliveryDays.add(d);
          } else if (d is Map) {
            final dt = d['day_title']?.toString();
            if (dt != null && dt.isNotEmpty && !deliveryDays.contains(dt)) {
              deliveryDays.add(dt);
            }
            if (d['quantity'] != null &&
                d['quantity'].toString().isNotEmpty &&
                quantityVal.isEmpty) {
              quantityVal =
                  '${d['quantity']} ${row['subservice_unit'] ?? row['price_unit'] ?? ''}'
                      .trim();
            }
            if (d['shifts'] is List) {
              for (final sh in d['shifts'] as List) {
                final rawTitle = sh is Map ? sh['title'] : sh;
                final cleanTitle =
                    ShiftValidationHelper.canonicalShiftTitle(rawTitle);
                final key = ShiftValidationHelper.normalizeShiftKey(cleanTitle);
                if (key.isNotEmpty && !seenShiftKeys.contains(key)) {
                  seenShiftKeys.add(key);
                  shiftTitles.add(cleanTitle);
                }
              }
            }
          }
        }
      }

      final shiftTitle = shiftTitles.join(', ');
      if (deliveryDays.isEmpty) {
        deliveryDays.add(
          repeatType.toLowerCase() == 'daily' ? 'Every day' : 'Scheduled Days',
        );
      }

      final normalizedExtraDates = requestKind == 'Extra'
          ? ExtraDatesHelper.normalizeExtraDates(selectedDates, normalizedStatus)
          : <Map<String, dynamic>>[];
      final acceptedExtraDates = requestKind == 'Extra'
          ? selectedDates
              .where((d) => ExtraDatesHelper.isExtraDateAccepted(d, normalizedStatus))
              .toList()
          : selectedDates;
      final extraDays = <String>[];
      var extraQty = '1 ${row['subservice_unit'] ?? row['price_unit'] ?? 'Unit'}';
      for (final d in acceptedExtraDates) {
        final dateVal = d is String ? d : (d is Map ? d['date']?.toString() : null);
        if (dateVal != null) {
          final dayName = GeoHelper.getDayNameFromDateString(dateVal);
          if (dayName.isNotEmpty && !extraDays.contains(dayName)) {
            extraDays.add(dayName);
          }
        }
        if (d is Map && d['quantity'] != null) {
          extraQty =
              '${d['quantity']} ${row['subservice_unit'] ?? row['price_unit'] ?? ''}'
                  .trim();
        }
      }

      if (requestKind == 'Extra' && parentRequestId != null) {
        final extraEffectiveStatus =
            (selectedDates.isNotEmpty && acceptedExtraDates.isEmpty)
                ? (normalizedExtraDates.any((d) => d['status'] == 'Pending')
                    ? 'Pending'
                    : 'Rejected')
                : normalizedStatus;
        extraRequestsList.add({
          'request_id': row['request_id'],
          'parent_request_id': parentRequestId,
          'item_name': extraDetails.isNotEmpty
              ? extraDetails
              : (row['subservice_name'] ?? row['service_name'] ?? 'Extra Item'),
          'status': isSubscriptionEnded ? 'Ended' : extraEffectiveStatus,
          'provider_is_active': !providerIsInactive,
          'parent_is_ended': isSubscriptionEnded,
          'extra_details': extraDetails,
          'delivery_days': extraDays,
          'quantity': extraQty,
          'selected_dates': acceptedExtraDates,
          'all_selected_dates': normalizedExtraDates,
          'cancelled_dates': cancelledDates,
          'visits': visitsList,
        });
      } else {
        final rawParts = [
          row['resident_address_title'],
          row['resident_area'],
          row['resident_city'],
          row['resident_province'],
        ];
        final seenAddr = <String>{};
        final cleanAddr = <String>[];
        for (final p in rawParts) {
          final s = (p ?? '').toString().trim();
          if (s.isEmpty || s.toLowerCase() == 'not available') continue;
          if (seenAddr.add(s.toLowerCase())) cleanAddr.add(s);
        }

        final reqActivePauses = (activePausesMap[row['request_id'] as int] ?? const [])
            .map((p) => TemporaryPauseService.formatTemporaryPauseRow(p, todayYmd)!)
            .toList();

        final unitStr =
            (row['price_unit'] ?? row['subservice_unit'] ?? 'unit').toString();
        final serviceItem = <String, dynamic>{
          'request_id': row['request_id'],
          'resident_id': row['resident_id'],
          'provider_id': row['provider_id'],
          'service_provider_id': row['provider_id'],
          'provider_user_id': row['provider_user_id'] ?? row['provider_id'],
          'provider_name': row['provider_name'] ?? 'Provider',
          'provider_contact': row['provider_contact'] ?? '',
          'provider_image': row['provider_image'],
          'user_image': row['provider_image'],
          'subservice_id': row['sub_service_id'],
          'sub_service_id': row['sub_service_id'],
          'subservice_name': row['subservice_name'] ?? '',
          'service_name': row['service_name'] ?? '',
          'unit': row['subservice_unit'] ?? '',
          'request_kind': requestKind,
          'service_type': serviceType,
          'repeat_type': repeatType,
          'status': effectiveStatus,
          'raw_status': normalizedStatus,
          'subscription_state': isSubscriptionEnded ? 'Ended' : lifecycle.state,
          'is_paused': lifecycle.isPaused && !isSubscriptionEnded,
          'is_ended': isSubscriptionEnded,
          'provider_is_active': !providerIsInactive,
          'is_temporarily_paused_today':
              reqActivePauses.any((p) => p['is_paused_today'] == true),
          'active_temporary_pause': reqActivePauses
                  .where((p) => p['is_paused_today'] == true)
                  .firstOrNull ??
              reqActivePauses.firstOrNull,
          'temporary_pauses': reqActivePauses,
          'termination_request':
              JsonScheduleHelper.formatTerminationRecord(latestTermRow),
          'start_date': JsonScheduleHelper.formatSqlDate(row['start_date']),
          'one_time_date': oneTimeDate,
          'expiry_date': rawExpiryDate,
          'is_one_time': OneTimeSubscriptionHelper.isOneTimeSubscription(parsedDays),
          'is_expired': isExpiredSubscription,
          'from_time': row['from_time'],
          'to_time': row['to_time'],
          'availability_start_time':
              parsedDays is Map ? parsedDays['availability_start_time'] : null,
          'availability_end_time':
              parsedDays is Map ? parsedDays['availability_end_time'] : null,
          'service_price': () {
            final offId = (row['resolved_sp_provider_id'] as num?)?.toInt() ?? 0;
            final revPrice = offId > 0
                ? PriceRevisionsHandler.resolveEffectivePriceForDate(
                    db,
                    providerOfferingId: offId,
                    dateStr: todayYmd,
                  )
                : null;
            if (revPrice != null && revPrice > 0) return revPrice;
            final provP = (row['provider_unit_price'] as num?)?.toDouble() ?? 0.0;
            final subP = (row['service_price'] as num?)?.toDouble() ?? 0.0;
            if (provP > 0) return provP;
            return subP;
          }(),
          'unit_price': () {
            final offId = (row['resolved_sp_provider_id'] as num?)?.toInt() ?? 0;
            final revPrice = offId > 0
                ? PriceRevisionsHandler.resolveEffectivePriceForDate(
                    db,
                    providerOfferingId: offId,
                    dateStr: todayYmd,
                  )
                : null;
            if (revPrice != null && revPrice > 0) return revPrice;
            final provP = (row['provider_unit_price'] as num?)?.toDouble() ?? 0.0;
            final subP = (row['service_price'] as num?)?.toDouble() ?? 0.0;
            if (provP > 0) return provP;
            return subP;
          }(),
          'provider_current_price':
              (row['provider_unit_price'] as num?)?.toDouble() ?? 0.0,
          'subscribed_price': (() {
            final subP = (row['service_price'] as num?)?.toDouble() ?? 0.0;
            if (subP > 0) return subP;
            return (row['provider_unit_price'] as num?)?.toDouble() ?? 0.0;
          })(),
          'upcoming_price_revision': (() {
            final offId = (row['resolved_sp_provider_id'] as num?)?.toInt() ?? 0;
            return offId > 0
                ? PriceRevisionsHandler.getUpcomingRevisionForOffering(
                    db,
                    offId,
                    todayStr: todayYmd,
                  )
                : null;
          })(),
          'latest_applied_revision': (() {
            final offId = (row['resolved_sp_provider_id'] as num?)?.toInt() ?? 0;
            return offId > 0
                ? PriceRevisionsHandler.getLatestAppliedRevisionForOffering(
                    db,
                    offId,
                  )
                : null;
          })(),
          'price_unit': unitStr,
          'address': cleanAddr.join(', '),
          'area': row['resident_area'] ?? '',
          'city': row['resident_city'] ?? '',
          'selected_days': row['selected_days'],
          'delivery_days': deliveryDays,
          'shift': shiftTitle.isNotEmpty
              ? shiftTitle
              : (row['from_time'] != null
                  ? '${row['from_time']} - ${row['to_time']}'
                  : 'Morning'),
          'quantity': quantityVal.isNotEmpty ? quantityVal : '1 $unitStr',
          'schedule': scheduleList,
          'visits': visitsList,
          'today_visit_status': (parsedDays is Map &&
                  parsedDays['visit_statuses'] is Map &&
                  (parsedDays['visit_statuses'] as Map)[todayYmd] is Map)
              ? ((parsedDays['visit_statuses'] as Map)[todayYmd] as Map)['status']
                  ?.toString()
              : null,
          'today_visit_reason': (parsedDays is Map &&
                  parsedDays['visit_statuses'] is Map &&
                  (parsedDays['visit_statuses'] as Map)[todayYmd] is Map)
              ? ((parsedDays['visit_statuses'] as Map)[todayYmd] as Map)['reason']
                  ?.toString()
              : null,
          'today_is_delayed': (parsedDays is Map &&
                  parsedDays['visit_statuses'] is Map &&
                  (parsedDays['visit_statuses'] as Map)[todayYmd] is Map)
              ? ((parsedDays['visit_statuses'] as Map)[todayYmd] as Map)['is_delayed'] ==
                  true
              : false,
          'today_delay_minutes': (parsedDays is Map &&
                  parsedDays['visit_statuses'] is Map &&
                  (parsedDays['visit_statuses'] as Map)[todayYmd] is Map)
              ? (((parsedDays['visit_statuses'] as Map)[todayYmd]
                      as Map)['delay_minutes'] as num?)
                  ?.toInt()
              : null,
          'shared_away_dates':
              AlternateAssignmentHelper.getSharedAwayDatesForResident(
            parsedDays,
            row['resident_id'] as int?,
          ),
          'extra_requests': <Map<String, dynamic>>[],
        };

        parentMap[row['request_id'] as int] = serviceItem;
        parentServices.add(serviceItem);
      }
    }

    for (final extra in extraRequestsList) {
      final pid = extra['parent_request_id'] as int?;
      if (pid != null && parentMap.containsKey(pid)) {
        final parent = parentMap[pid]!;
        if (parent['is_ended'] == true ||
            parent['status'] == 'Ended' ||
            parent['provider_is_active'] == false) {
          extra['status'] = 'Ended';
        }
        final eDays = extra['delivery_days'] as List<String>;
        final pDays = parent['delivery_days'] as List<String>;
        if (eDays.isEmpty && pDays.isNotEmpty) {
          extra['delivery_days'] = List<String>.from(pDays);
        }
        (parent['extra_requests'] as List<Map<String, dynamic>>).add(extra);
      } else {
        parentServices.add({
          'request_id': extra['request_id'],
          'request_kind': 'Extra',
          'status': extra['status'],
          'item_name': extra['item_name'],
          'extra_details': extra['extra_details'],
          'delivery_days': extra['delivery_days'],
          'quantity': extra['quantity'],
          'selected_dates': extra['selected_dates'],
          'cancelled_dates': extra['cancelled_dates'],
          'visits': extra['visits'],
          'extra_requests': <Map<String, dynamic>>[],
        });
      }
    }

    if (hasResident) {
      final sharedRes = db.select(
        '''
        SELECT
          rna.arrangement_id, rna.requester_user_id, rna.recipient_user_id,
          rna.service_request_id, substr(rna.service_date, 1, 10) AS shared_service_date,
          rna.shift_title AS arrangement_shift, rna.status AS arrangement_status,
          rna.created_at AS arrangement_created_at,
          sr.provider_id, sr.sub_service_id, sr.start_date, sr.selected_days,
          substr(sr.from_time, 1, 5) AS from_time, substr(sr.to_time, 1, 5) AS to_time,
          sr.service_price, sr.price_unit,
          s.name AS subservice_name, s.service_name AS service_name, s.unit AS subservice_unit,
          sp.user_id AS provider_user_id, sp.unit_price AS provider_unit_price, sp.is_active AS sp_is_active,
          u_prov.user_name AS provider_name, u_prov.contact_no AS provider_contact, u_prov.user_image AS provider_image,
          u_req.user_name AS requester_name, u_req.user_image AS requester_image,
          addr_rec.title AS rec_house_name, addr_rec.area AS rec_area, addr_rec.city AS rec_city, addr_rec.province AS rec_province
        FROM ResidentNeighbourArrangements rna
        INNER JOIN ServiceRequests sr ON rna.service_request_id = sr.request_id
        INNER JOIN SubService s ON sr.sub_service_id = s.Id
        INNER JOIN Users u_req ON rna.requester_user_id = u_req.user_id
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
        LEFT JOIN Addresses addr_rec ON addr_rec.address_id = (
          SELECT a2.address_id FROM Addresses a2 WHERE a2.user_id = rna.recipient_user_id ORDER BY a2.address_id DESC LIMIT 1
        )
        WHERE rna.recipient_user_id = ?
          AND rna.status = 'Accepted'
          AND UPPER(u_req.role) = 'RESIDENT'
        ORDER BY rna.arrangement_id DESC;
        ''',
        [residentId],
      );

      final seenArrIds = <int>{};
      for (final raw in sharedRes) {
        final sRow = Map<String, dynamic>.from(raw);
        final arrId = sRow['arrangement_id'] as int;
        if (seenArrIds.contains(arrId)) continue;
        seenArrIds.add(arrId);

        final parsedJson =
            JsonScheduleHelper.parseSelectedDaysSafe(sRow['selected_days']);
        final sourceLc = JsonScheduleHelper.getLifecycleInfo(sRow['selected_days']);
        if (sourceLc.isPaused ||
            sourceLc.isEnded ||
            sRow['sp_is_active'] == false ||
            sRow['sp_is_active'] == 0) {
          continue;
        }

        final sharedArr = parsedJson['shared_arrangements'];
        final arrEntry = (sharedArr is Map && sharedArr[arrId.toString()] is Map)
            ? Map<String, dynamic>.from(sharedArr[arrId.toString()] as Map)
            : <String, dynamic>{};

        final explicitSelectedDates = (arrEntry['selected_dates'] is List)
            ? (arrEntry['selected_dates'] as List)
                .map((d) => JsonScheduleHelper.formatSqlDate(d))
                .whereType<String>()
                .toSet()
                .toList()
            : <String>[];
        final explicitSelectedDays = (arrEntry['selected_days'] is List)
            ? (arrEntry['selected_days'] as List)
                .map((d) => d.toString().trim())
                .where((d) => d.isNotEmpty)
                .toList()
            : <String>[];
        final sharedDateStr = sRow['shared_service_date']?.toString();
        final exactSharedDates = explicitSelectedDates.isNotEmpty
            ? (explicitSelectedDates..sort())
            : <String>[
                if (sharedDateStr != null && sharedDateStr.isNotEmpty)
                  sharedDateStr,
              ];
        final maxSharedDate =
            exactSharedDates.isNotEmpty ? exactSharedDates.last : sharedDateStr;

        var sharedDays = List<String>.from(explicitSelectedDays);
        if (sharedDays.isEmpty) {
          for (final dStr in exactSharedDates) {
            final dn = GeoHelper.getDayNameFromDateString(dStr);
            if (dn.isNotEmpty && !sharedDays.contains(dn)) {
              sharedDays.add(dn);
            }
          }
        }
        if (sharedDays.isEmpty) sharedDays = ['Scheduled Days'];

        final isExpiredShared = exactSharedDates.isNotEmpty &&
            exactSharedDates.every((d) => d.compareTo(todayYmd) < 0);
        final todayCoversShared = exactSharedDates.contains(todayYmd);

        final visitStatusesObj = parsedJson['visit_statuses'] is Map
            ? Map<String, dynamic>.from(parsedJson['visit_statuses'] as Map)
            : <String, dynamic>{};
        final todayVisitInfo = (todayCoversShared && visitStatusesObj[todayYmd] is Map)
            ? Map<String, dynamic>.from(visitStatusesObj[todayYmd] as Map)
            : null;

        final effectiveShift = ShiftValidationHelper.canonicalShiftTitle(
            arrEntry['shift_title'] ?? sRow['arrangement_shift'] ?? 'Morning');
        final unitStr =
            (sRow['price_unit'] ?? sRow['subservice_unit'] ?? 'unit').toString().trim();
        final rawQty = (arrEntry['quantity'] ?? '1').toString().trim();
        final quantityDisplay = rawQty.toLowerCase().contains(unitStr.toLowerCase())
            ? rawQty
            : '$rawQty $unitStr'.trim();

        final recAddrParts = [
          sRow['rec_house_name'],
          sRow['rec_area'],
          sRow['rec_city'],
          sRow['rec_province'],
        ]
            .map((v) => (v ?? '').toString().trim())
            .where((v) => v.isNotEmpty && v != 'Not available')
            .toList();
        final recipientAddress =
            (arrEntry['delivery_address']?.toString().isNotEmpty == true)
                ? arrEntry['delivery_address'].toString()
                : recAddrParts.join(', ');

        final sharedSchedule = sharedDays
            .map((dayTitle) => {
                  'day_title': dayTitle,
                  'shifts': [
                    {
                      'title': effectiveShift,
                      'from_time': sRow['from_time'] ?? '06:00',
                      'to_time': sRow['to_time'] ?? '10:00',
                    }
                  ],
                  'quantity': rawQty,
                })
            .toList();

        parentServices.add({
          'request_id': sRow['service_request_id'],
          'source_request_id': sRow['service_request_id'],
          'arrangement_id': arrId,
          'is_shared_service': true,
          'shared_by_user_id': sRow['requester_user_id'],
          'shared_by_name': sRow['requester_name'] ?? 'Friend',
          'shared_by_image': sRow['requester_image'],
          'resident_id': sRow['recipient_user_id'],
          'provider_id': sRow['provider_id'],
          'service_provider_id': sRow['provider_id'],
          'provider_user_id': sRow['provider_user_id'] ?? sRow['provider_id'],
          'provider_name': sRow['provider_name'] ?? 'Provider',
          'provider_contact': sRow['provider_contact'] ?? '',
          'provider_image': sRow['provider_image'],
          'user_image': sRow['provider_image'],
          'subservice_id': sRow['sub_service_id'],
          'sub_service_id': sRow['sub_service_id'],
          'subservice_name': sRow['subservice_name'] ?? '',
          'service_name': sRow['service_name'] ?? sRow['subservice_name'] ?? '',
          'unit': sRow['subservice_unit'] ?? '',
          'request_kind': 'Shared',
          'service_type': 'Shared',
          'repeat_type': exactSharedDates.length <= 1 ? 'One-Time' : 'Custom',
          'status': isExpiredShared ? 'Expired' : 'Accepted',
          'is_expired': isExpiredShared,
          'is_date_scoped_share': true,
          'selected_dates': exactSharedDates,
          'end_date': maxSharedDate,
          'expiry_date': maxSharedDate,
          'today_covered': todayCoversShared,
          'arrangement_status': sRow['arrangement_status'],
          'shared_service_date': sRow['shared_service_date'],
          'start_date': sRow['shared_service_date'] ?? sRow['start_date'],
          'today_visit_status': todayVisitInfo?['status']?.toString(),
          'today_visit_reason': todayVisitInfo?['reason']?.toString(),
          'from_time': sRow['from_time'] ?? '06:00',
          'to_time': sRow['to_time'] ?? '10:00',
          'service_price': sRow['service_price'] ?? sRow['provider_unit_price'] ?? 0,
          'unit_price': sRow['service_price'] ?? sRow['provider_unit_price'] ?? 0,
          'price_unit': unitStr,
          'address': recipientAddress,
          'area': sRow['rec_area'] ?? '',
          'city': sRow['rec_city'] ?? '',
          'selected_days': jsonEncode({'days': sharedSchedule}),
          'delivery_days': sharedDays,
          'shift': effectiveShift,
          'quantity': quantityDisplay,
          'instructions': arrEntry['instructions'] ?? '',
          'schedule': sharedSchedule,
          'visits': const [],
          'extra_requests': const [],
        });
      }
    }

    final shiftFilter = ShiftValidationHelper.normalizeShiftKey(query['shift']);
    var returnedServices = parentServices;
    if (shiftFilter.isNotEmpty && shiftFilter != 'all') {
      returnedServices = parentServices.where((s) {
        final sched = s['schedule'];
        if (sched is! List) return false;
        return sched.any((day) {
          if (day is! Map || day['shifts'] is! List) return false;
          return (day['shifts'] as List).any((sh) {
            final titleKey = ShiftValidationHelper.normalizeShiftKey(
                sh is Map ? sh['title'] : sh);
            return titleKey == shiftFilter;
          });
        });
      }).toList();
    }

    final acceptedServices =
        returnedServices.where((s) => s['status'] == 'Accepted').toList();
    final pausedServices =
        returnedServices.where((s) => s['status'] == 'Paused').toList();
    final endedServices =
        returnedServices.where((s) => s['status'] == 'Ended').toList();
    final expiredServices =
        returnedServices.where((s) => s['status'] == 'Expired').toList();
    final pendingServices =
        returnedServices.where((s) => s['status'] == 'Pending').toList();
    final rejectedServices =
        returnedServices.where((s) => s['status'] == 'Rejected').toList();

    final reqIds = returnedServices
        .map((s) => s['request_id'] as int?)
        .whereType<int>()
        .toSet()
        .toList();
    final todayAttMap = <int, Map<String, dynamic>>{};
    final rnaByRequestMap = <int, List<Map<String, dynamic>>>{};

    if (reqIds.isNotEmpty) {
      final ph = List.filled(reqIds.length, '?').join(',');
      final attRes = db.select(
        'SELECT * FROM DeliveryAttendances WHERE delivery_date = ? AND request_id IN ($ph);',
        [todayYmd, ...reqIds],
      );
      for (final a in attRes) {
        todayAttMap[a['request_id'] as int] =
            AttendanceService.formatAttendanceRow(Map<String, dynamic>.from(a))!;
      }

      final rnaRes = db.select(
        '''
        SELECT
          rna.arrangement_id, rna.service_request_id, rna.requester_user_id, rna.recipient_user_id,
          substr(rna.service_date, 1, 10) AS service_date, rna.status,
          u_rec.user_name AS recipient_name
        FROM ResidentNeighbourArrangements rna
        LEFT JOIN Users u_rec ON rna.recipient_user_id = u_rec.user_id
        WHERE rna.service_request_id IN ($ph) AND rna.status IN ('Pending', 'Accepted')
        ORDER BY rna.arrangement_id DESC;
        ''',
        reqIds,
      );
      for (final rna in rnaRes) {
        final rid = rna['service_request_id'] as int;
        rnaByRequestMap.putIfAbsent(rid, () => []).add(Map<String, dynamic>.from(rna));
      }
    }

    for (final s in returnedServices) {
      final isSharedItem = s['is_shared_service'] == true;
      final allowTodayAtt = !isSharedItem || s['today_covered'] == true;
      final att = allowTodayAtt ? todayAttMap[s['request_id']] : null;
      s['today_date'] = todayYmd;
      s['today_attendance'] = att;
      s['today_attendance_id'] = att?['attendance_id'];
      s['today_attendance_status'] = att?['attendance_status'] ?? 'Scheduled';
      final attId = att?['attendance_id'];
      // Determine whether this resident is the actual recipient for today's
      // occurrence (R2 for accepted shared deliveries; R1 for normal dates).
      final todayArrs = (rnaByRequestMap[s['request_id']] ?? const [])
          .where((rna) =>
              (rna['status'] ?? '').toString() == 'Accepted' &&
              (rna['service_date'] ?? '').toString() == todayYmd)
          .toList();
      final acceptedRecipientId = todayArrs.isNotEmpty
          ? (todayArrs.first['recipient_user_id'] as num?)?.toInt()
          : null;
      final isActualRecipientToday = acceptedRecipientId != null
          ? acceptedRecipientId == residentId
          : !isSharedItem;
      s['today_can_rate'] = isActualRecipientToday;
      if (attId != null) {
        final myR = db.select(
          '''
          SELECT rating_id, attendance_id, request_id, rater_user_id, ratee_user_id,
                 rater_role, stars, comment, created_at, updated_at
          FROM DeliveryRatings
          WHERE attendance_id = ? AND rater_user_id = ?
          LIMIT 1;
          ''',
          [attId, residentId],
        );
        s['today_my_rating'] =
            myR.isNotEmpty ? Map<String, dynamic>.from(myR.first) : null;
      }

      if (s['is_shared_service'] != true) {
        final altDeliveryStatuses = <String, dynamic>{};
        final parsedSel = JsonScheduleHelper.parseSelectedDaysSafe(s['selected_days']);
        final visitStatusesObj = parsedSel['visit_statuses'] is Map
            ? Map<String, dynamic>.from(parsedSel['visit_statuses'] as Map)
            : <String, dynamic>{};
        final sharedArrObj = parsedSel['shared_arrangements'] is Map
            ? Map<String, dynamic>.from(parsedSel['shared_arrangements'] as Map)
            : <String, dynamic>{};
        final rnaList = rnaByRequestMap[s['request_id']] ?? const [];

        final candidateDates = <String>{...visitStatusesObj.keys};
        for (final entry in sharedArrObj.values) {
          if (entry is Map && entry['service_date'] != null) {
            candidateDates.add(JsonScheduleHelper.formatSqlDate(entry['service_date'])!);
          }
        }
        for (final rna in rnaList) {
          if (rna['service_date'] != null) {
            candidateDates.add(JsonScheduleHelper.formatSqlDate(rna['service_date'])!);
          }
        }

        for (final dStr in candidateDates) {
          final vInfo = visitStatusesObj[dStr] is Map
              ? visitStatusesObj[dStr] as Map
              : null;
          Map? sharedEntry;
          for (final e in sharedArrObj.values) {
            if (e is Map &&
                JsonScheduleHelper.formatSqlDate(e['service_date']) == dStr) {
              final st = (e['status'] ?? '').toString().toLowerCase();
              if (st == 'pending' || st == 'accepted') {
                sharedEntry = e;
                break;
              }
            }
          }
          final rnaRow = rnaList.where((r) => r['service_date'] == dStr).firstOrNull;

          final hasAlt = rnaRow != null ||
              sharedEntry != null ||
              (vInfo != null &&
                  (vInfo['alternative_user_id'] != null ||
                      vInfo['arrangement_id'] != null ||
                      vInfo['status'] == 'Alternative Assigned' ||
                      vInfo['status'] == 'Alternative Accepted'));
          if (!hasAlt) continue;

          final vStatusLower = (vInfo?['status'] ?? '').toString().trim().toLowerCase();
          final isCompletedOnDate = vStatusLower == 'completed' ||
              (dStr == todayYmd &&
                  att != null &&
                  (att['attendance_status'] == 'Awaiting Resident' ||
                      att['attendance_status'] == 'Confirmed' ||
                      att['attendance_status'] == 'Auto-confirmed'));
          final isReceivedOnDate = vStatusLower == 'received' ||
              vInfo?['received_at'] != null ||
              (sharedEntry != null &&
                  (sharedEntry['delivery_status'] ?? '').toString().toLowerCase() ==
                      'received');
          final isAcceptedOnDate =
              (rnaRow != null &&
                      (rnaRow['status'] ?? '').toString().toLowerCase() == 'accepted') ||
                  (sharedEntry != null &&
                      (sharedEntry['status'] ?? '').toString().toLowerCase() ==
                          'accepted') ||
                  vStatusLower == 'alternative assigned' ||
                  vStatusLower == 'alternative accepted';

          var state = 'Pending';
          var label = 'Shared - Awaiting Acceptance';
          if (isCompletedOnDate) {
            state = 'Completed';
            label = 'Completed';
          } else if (isReceivedOnDate) {
            state = 'Received';
            label = 'Received by Alternate Provider';
          } else if (isAcceptedOnDate) {
            state = 'Accepted';
            label = 'Accepted by Alternate Provider';
          }

          altDeliveryStatuses[dStr] = {
            'state': state,
            'label': label,
            'arrangement_id': rnaRow?['arrangement_id'] ??
                sharedEntry?['arrangement_id'] ??
                vInfo?['arrangement_id'],
            'alternate_user_id': rnaRow?['recipient_user_id'] ??
                sharedEntry?['recipient_user_id'] ??
                vInfo?['alternative_user_id'] ??
                vInfo?['actual_provider_id'],
            'alternate_user_name': rnaRow?['recipient_name'] ??
                sharedEntry?['recipient_name'] ??
                vInfo?['alternative_user_name'],
          };
        }

        s['alternate_delivery_statuses'] = altDeliveryStatuses;
      }
    }

    return LocalResponse(200, {
      'success': true,
      'message': 'Resident services retrieved successfully',
      'services': returnedServices,
      'accepted': acceptedServices,
      'paused': pausedServices,
      'ended': endedServices,
      'expired': expiredServices,
      'pending': pendingServices,
      'rejected': rejectedServices,
    });
  }
}
