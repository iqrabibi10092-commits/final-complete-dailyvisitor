import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/models/provider_visit_model.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/services/app_clock_service.dart';
import 'package:frontend_application/services/global.dart';
import 'package:frontend_application/services/provider_visit_grouper.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  ProviderVisitModel makeVisit({
    required int requestId,
    required int residentId,
    String clientName = 'Ali',
    String service = 'Fresh Milk',
    String quantity = '2',
    String date = '2026-12-21',
    String time = '06:00',
    String toTime = '09:00',
    String shift = 'Morning',
    String address = 'House 1, Gulberg, Lahore',
    double lat = 31.5204,
    double lon = 74.3587,
    String requestKind = 'Regular',
    String status = 'Pending',
    bool isCompleted = false,
    bool isShared = false,
    int? deliverToUserId,
    String? deliverToName,
    String? attendanceStatus,
  }) {
    return ProviderVisitModel(
      requestId: requestId,
      residentId: residentId,
      clientName: clientName,
      houseName: address,
      destinationAddress: address,
      destinationLat: lat,
      destinationLon: lon,
      service: service,
      quantity: quantity,
      date: date,
      time: time,
      toTime: toTime,
      shift: shift,
      status: status,
      isCompleted: isCompleted,
      requestKind: requestKind,
      isSharedDelivery: isShared,
      deliverToUserId: deliverToUserId,
      deliverToName: deliverToName,
      attendanceStatus: attendanceStatus,
    );
  }

  group('ProviderVisitGrouper & Customer Counting', () {
    test('One resident with Regular + Extra counts as 1 Customer and groups into 1 card', () {
      final reg = makeVisit(requestId: 1, residentId: 10, requestKind: 'Regular', quantity: '2');
      final ext = makeVisit(requestId: 2, residentId: 10, requestKind: 'Extra', quantity: '3', time: '07:00', toTime: '08:30');

      expect(ProviderVisitGrouper.countUniqueCustomers([reg, ext]), 1);
      final groups = ProviderVisitGrouper.groupCompatibleVisits([ext, reg]);
      expect(groups.length, 1);
      expect(groups.first.isGrouped, isTrue);
      // Regular sorted before Extra
      expect(groups.first.visits.first.requestId, 1);
      expect(groups.first.visits.last.requestId, 2);
      expect(groups.first.visits.first.isExtra, isFalse);
      expect(groups.first.visits.last.isExtra, isTrue);
    });

    test('Two different residents with the SAME displayed name count as 2 Customers and stay separate', () {
      final r1 = makeVisit(requestId: 1, residentId: 10, clientName: 'Ali');
      final r2 = makeVisit(requestId: 2, residentId: 11, clientName: 'Ali');

      expect(ProviderVisitGrouper.countUniqueCustomers([r1, r2]), 2);
      final groups = ProviderVisitGrouper.groupCompatibleVisits([r1, r2]);
      expect(groups.length, 2);
    });

    test('Different addresses or non-overlapping time windows are NOT merged', () {
      final a = makeVisit(requestId: 1, residentId: 10, address: 'Gulberg, Lahore', lat: 31.5204, lon: 74.3587);
      final diffAddr = makeVisit(requestId: 2, residentId: 10, address: 'DHA Phase 5, Lahore', lat: 31.4697, lon: 74.4070);
      final diffTime = makeVisit(requestId: 3, residentId: 10, time: '17:00', toTime: '20:00');

      expect(ProviderVisitGrouper.groupCompatibleVisits([a, diffAddr]).length, 2);
      expect(ProviderVisitGrouper.groupCompatibleVisits([a, diffTime]).length, 2);
    });

    test('Already-completed delivery is excluded from unfinishedVisits so it is never reset', () {
      final doneReg = makeVisit(
        requestId: 1,
        residentId: 10,
        requestKind: 'Regular',
        status: 'Completed',
        isCompleted: true,
        attendanceStatus: 'Confirmed',
      );
      final pendingExt = makeVisit(requestId: 2, residentId: 10, requestKind: 'Extra', status: 'Pending');

      final groups = ProviderVisitGrouper.groupCompatibleVisits([doneReg, pendingExt]);
      expect(groups.length, 1);
      expect(groups.first.unfinishedVisits.length, 1);
      expect(groups.first.unfinishedVisits.first.requestId, 2);
    });

    test('Shared delivery resolves actual recipient ID before counting/grouping', () {
      final r1Own = makeVisit(requestId: 1, residentId: 10, clientName: 'R1');
      final r1SharedToR2 = makeVisit(
        requestId: 2,
        residentId: 10,
        clientName: 'R1',
        isShared: true,
        deliverToUserId: 11,
        deliverToName: 'R2',
      );

      expect(ProviderVisitGrouper.countUniqueCustomers([r1Own, r1SharedToR2]), 2);
      expect(ProviderVisitGrouper.groupCompatibleVisits([r1Own, r1SharedToR2]).length, 2);
    });

    test('Completing Regular + Extra creates separate attendance rows with exact quantities and blocks duplicates', () async {
      final Database db = LocalDatabaseManager.instance.openInMemory();
      addTearDown(db.close);
      final router = LocalBackendRouter.instance;

      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(10, 'P1', 'p1@g.local', 'pass', 'PROVIDER'),"
        "(20, 'R1', 'r1@g.local', 'pass', 'RESIDENT');",
      );
      final subId = db.select('SELECT Id FROM SubService LIMIT 1;').first['Id'] as int;
      final offeringId = db
          .select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (10, ?, 10, 200, 1) RETURNING provider_id;",
            [subId],
          )
          .first['provider_id'] as int;

      final regId = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
            "VALUES (20, ?, ?, 'Accepted', ?) RETURNING request_id;",
            [
              offeringId,
              subId,
              '{"days":[{"day":"Monday","shift":"Morning","from_time":"06:00","to_time":"09:00","quantity":2}]}',
            ],
          )
          .first['request_id'] as int;
      final extId = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
            "VALUES (20, ?, ?, 'Accepted', ?) RETURNING request_id;",
            [
              offeringId,
              subId,
              '{"request_kind":"Extra","selected_dates":[{"date":"2026-12-21","status":"Accepted","quantity":3,"shifts":[{"shift":"Morning","from_time":"06:00","to_time":"09:00"}]}]}',
            ],
          )
          .first['request_id'] as int;

      // Complete both separately via existing endpoint
      final c1 = await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/requests/$regId/dates/2026-12-21/status',
        body: {'provider_user_id': 10, 'status': 'Completed'},
      );
      final c2 = await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/requests/$extId/dates/2026-12-21/status',
        body: {'provider_user_id': 10, 'status': 'Completed'},
      );
      expect(c1.statusCode, 200);
      expect(c2.statusCode, 200);

      // Repeat completion does NOT duplicate attendance rows
      await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/requests/$regId/dates/2026-12-21/status',
        body: {'provider_user_id': 10, 'status': 'Completed'},
      );

      final atts = db.select(
        'SELECT request_id, billable_quantity, attendance_status FROM DeliveryAttendances ORDER BY request_id ASC;',
      );
      expect(atts.length, 2);
      expect(atts[0]['request_id'], regId);
      expect(atts[0]['billable_quantity'], 2.0);
      expect(atts[0]['attendance_status'], 'Awaiting Resident');
      expect(atts[1]['request_id'], extId);
      expect(atts[1]['billable_quantity'], 3.0);
      expect(atts[1]['attendance_status'], 'Awaiting Resident');
    });

    testWidgets('ProviderDashboard shows 1 Customer · 2 Deliveries and single grouped Start Visit button', (tester) async {
      AppClockService.instance.setSimulatedNowForTest(
        DateTime(2026, 12, 21, 7, 0),
        version: 15,
      );
      final prevUser = currentUser;
      currentUser = UserModel(
        userId: 10,
        userName: 'P1 Milk',
        userEmail: 'p1@g.local',
        userPassword: '',
        gender: 'Male',
        contactNo: '0300',
        role: 'PROVIDER',
        serviceName: 'Milkman',
      );
      addTearDown(() => currentUser = prevUser);

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderDashboard(
            providerName: 'P1 Milk',
            serviceType: 'Milkman',
            visitsApiGet: (endpoint, {queryParameters}) async => {
              'success': true,
              'visits': [
                {
                  'request_id': 1,
                  'resident_id': 20,
                  'resident_name': 'Ali Resident',
                  'service_name': 'Fresh Milk',
                  'quantity': '2 liter',
                  'date': '2026-12-21',
                  'time': '06:00',
                  'to_time': '09:00',
                  'shift': 'Morning',
                  'status': 'Pending',
                  'request_kind': 'Regular',
                  'destination_address': 'House 1, Gulberg',
                },
                {
                  'request_id': 2,
                  'resident_id': 20,
                  'resident_name': 'Ali Resident',
                  'service_name': 'Fresh Milk',
                  'quantity': '3 liter',
                  'date': '2026-12-21',
                  'time': '06:30',
                  'to_time': '08:30',
                  'shift': 'Morning',
                  'status': 'Pending',
                  'request_kind': 'Extra',
                  'destination_address': 'House 1, Gulberg',
                },
              ],
            },
            notificationsApiGet: (endpoint, {queryParameters}) async => {
              'success': true,
              'unread_count': 0,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Morning Deliveries — 1 Customer · 2 Deliveries'),
        findsOneWidget,
      );
      expect(find.text('Regular'), findsOneWidget);
      expect(find.text('Extra'), findsOneWidget);
      expect(find.text('Start Visit'), findsOneWidget);
      expect(find.text('Unable'), findsOneWidget);
    });

    testWidgets('Grouped card shows full original flow buttons for In Progress, Stopped, Arrived and handles mixed statuses safely', (tester) async {
      AppClockService.instance.setSimulatedNowForTest(
        DateTime(2026, 12, 21, 7, 0),
        version: 16,
      );
      final prevUser = currentUser;
      currentUser = UserModel(
        userId: 10,
        userName: 'P1 Milk',
        userEmail: 'p1@g.local',
        userPassword: '',
        gender: 'Male',
        contactNo: '0300',
        role: 'PROVIDER',
        serviceName: 'Milkman',
      );
      addTearDown(() => currentUser = prevUser);

      Future<void> pumpWithStatuses(String s1, String s2, {String? msg}) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ProviderDashboard(
              key: ValueKey('${s1}_${s2}_$msg'),
              providerName: 'P1 Milk',
              serviceType: 'Milkman',
              visitsApiGet: (endpoint, {queryParameters}) async => {
                'success': true,
                'visits': [
                  {
                    'request_id': 1,
                    'resident_id': 20,
                    'resident_name': 'Ali Resident',
                    'service_name': 'Fresh Milk',
                    'quantity': '2 liter',
                    'date': '2026-12-21',
                    'time': '06:00',
                    'to_time': '09:00',
                    'shift': 'Morning',
                    'status': s1,
                    'request_kind': 'Regular',
                    'destination_address': 'House 1, Gulberg',
                    if (msg != null) 'resident_message': msg,
                  },
                  {
                    'request_id': 2,
                    'resident_id': 20,
                    'resident_name': 'Ali Resident',
                    'service_name': 'Fresh Milk',
                    'quantity': '3 liter',
                    'date': '2026-12-21',
                    'time': '06:30',
                    'to_time': '08:30',
                    'shift': 'Morning',
                    'status': s2,
                    'request_kind': 'Extra',
                    'destination_address': 'House 1, Gulberg',
                  },
                ],
              },
              notificationsApiGet: (endpoint, {queryParameters}) async => {
                'success': true,
                'unread_count': 0,
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      // In Progress -> I Am Arrived + Stop + Unable
      await pumpWithStatuses('In Progress', 'In Progress');
      expect(find.text('I Am Arrived'), findsOneWidget);
      expect(find.text('Stop'), findsOneWidget);
      expect(find.text('Unable'), findsOneWidget);

      // Stopped -> Resume Delivery + Unable
      await pumpWithStatuses('Stopped', 'Stopped');
      expect(find.text('Resume Delivery'), findsOneWidget);
      expect(find.text('Unable'), findsOneWidget);

      // Arrived -> Complete Delivery + Unable + resident message
      await pumpWithStatuses('Arrived', 'Arrived', msg: 'Please leave at gate');
      expect(find.text('Complete Delivery'), findsOneWidget);
      expect(find.text('Unable'), findsOneWidget);
      expect(find.textContaining('Please leave at gate'), findsOneWidget);

      // Mixed statuses -> clear warning, managed individually
      await pumpWithStatuses('In Progress', 'Pending');
      expect(
        find.text('Deliveries have different statuses — manage individually below.'),
        findsOneWidget,
      );
      expect(find.text('Start Visit'), findsOneWidget);
      expect(find.text('I Am Arrived'), findsOneWidget);
    });
  });
}
