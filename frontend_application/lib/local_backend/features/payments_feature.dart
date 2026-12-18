import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../features/attendance_history_feature.dart';
import '../features/attendance_tracking_feature.dart';
import '../helpers/app_helpers.dart';

class PaymentsHandler {
  static LocalResponse getResidentPayments(
    Database db, {
    required int userId,
    required Map<String, String> query,
  }) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid user ID is required.',
      });
    }

    AttendanceService.syncAllFinalizedPayments(db);

    final monthParam = query['month'];
    final hasMonth = monthParam != null && monthParam.length == 7;
    final monthClause = hasMonth
        ? '''
          AND (
            substr(p.billing_period_start, 1, 7) = ?
            OR substr(p.service_date, 1, 7) = ?
            OR (p.billing_period_start IS NULL AND p.service_date IS NULL AND substr(p.created_at, 1, 7) = ?)
          )
          '''
        : '';

    final rows = db.select(
      '''
      SELECT
        p.payment_id, p.request_id, p.payment_type,
        substr(p.billing_period_start, 1, 10) AS billing_period_start,
        substr(p.service_date, 1, 10) AS service_date,
        p.quantity, p.unit_price, p.amount, p.amount_paid, p.status, p.payment_method,
        p.created_at, p.updated_at,
        s.name AS subservice_name, s.service_name AS service_name, s.unit AS unit,
        u_prov.user_name AS provider_name, u_prov.user_image AS provider_image, u_prov.user_image AS user_image
      FROM Payments p
      INNER JOIN ServiceRequests sr ON p.request_id = sr.request_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE sr.resident_id = ?
      $monthClause
      ORDER BY p.created_at DESC;
      ''',
      hasMonth ? [userId, monthParam, monthParam, monthParam] : [userId],
    );

    final targetMonth = (monthParam != null && RegExp(r'^\d{4}-\d{2}$').hasMatch(monthParam))
        ? monthParam
        : AppClockHelper.getAppTodayDateString(db).substring(0, 7);

    final calendar = AttendanceHandler.buildMonthlyAttendanceCalendar(
      db,
      userId: userId,
      role: 'RESIDENT',
      month: targetMonth,
    );

    final payments = rows.map((r) => Map<String, dynamic>.from(r)).toList();
    return LocalResponse(200, {
      'success': true,
      'count': payments.length,
      'payments': payments,
      'calendar': calendar,
    });
  }

  static LocalResponse getProviderPayments(
    Database db, {
    required int userId,
    required Map<String, String> query,
  }) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid provider user ID is required.',
      });
    }

    AttendanceService.syncAllFinalizedPayments(db);

    final monthParam = query['month'];
    final hasMonth = monthParam != null && monthParam.length == 7;
    final monthClause = hasMonth
        ? '''
          AND (
            substr(p.billing_period_start, 1, 7) = ?
            OR substr(p.service_date, 1, 7) = ?
            OR (p.billing_period_start IS NULL AND p.service_date IS NULL AND substr(p.created_at, 1, 7) = ?)
          )
          '''
        : '';

    final rows = db.select(
      '''
      SELECT
        p.payment_id, p.request_id, p.payment_type,
        substr(p.billing_period_start, 1, 10) AS billing_period_start,
        substr(p.service_date, 1, 10) AS service_date,
        p.quantity, p.unit_price, p.amount, p.amount_paid, p.status, p.payment_method,
        p.created_at, p.updated_at,
        s.name AS subservice_name, s.service_name AS service_name, s.unit AS unit,
        u_res.user_name AS resident_name, u_res.user_name AS client_name,
        u_res.user_image AS resident_image, u_res.user_image AS user_image
      FROM Payments p
      INNER JOIN ServiceRequests sr ON p.request_id = sr.request_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      WHERE sp.user_id = ?
      $monthClause
      ORDER BY p.created_at DESC;
      ''',
      hasMonth ? [userId, monthParam, monthParam, monthParam] : [userId],
    );

    final targetMonth = (monthParam != null && RegExp(r'^\d{4}-\d{2}$').hasMatch(monthParam))
        ? monthParam
        : AppClockHelper.getAppTodayDateString(db).substring(0, 7);

    final calendar = AttendanceHandler.buildMonthlyAttendanceCalendar(
      db,
      userId: userId,
      role: 'PROVIDER',
      month: targetMonth,
    );

    final payments = rows.map((r) => Map<String, dynamic>.from(r)).toList();
    return LocalResponse(200, {
      'success': true,
      'count': payments.length,
      'payments': payments,
      'calendar': calendar,
    });
  }

  static LocalResponse updatePaymentStatus(
    Database db, {
    required int paymentId,
    required Map<String, dynamic> body,
  }) {
    if (paymentId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid payment ID is required.',
      });
    }
    final status = body['status']?.toString() ?? '';
    const validStatuses = ['Pending', 'Paid', 'Cancelled'];
    if (!validStatuses.contains(status)) {
      return LocalResponse(400, {
        'success': false,
        'message': 'Status must be one of: ${validStatuses.join(', ')}',
      });
    }

    final pQuery = db.select(
      'SELECT * FROM Payments WHERE payment_id = ?;',
      [paymentId],
    );
    if (pQuery.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Payment record not found.',
      });
    }
    final payment = pQuery.first;
    final amountPaid = status == 'Paid' ? payment['amount'] : 0;
    final nowIso = DateTime.now().toUtc().toIso8601String();

    db.execute(
      'UPDATE Payments SET status = ?, amount_paid = ?, updated_at = ? WHERE payment_id = ?;',
      [status, amountPaid, nowIso, paymentId],
    );

    return LocalResponse(200, {
      'success': true,
      'message': 'Payment status updated to $status.',
      'payment_id': paymentId,
      'status': status,
    });
  }
}
