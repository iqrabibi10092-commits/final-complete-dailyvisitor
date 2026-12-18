import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../helpers/app_helpers.dart';

class AppSettingsHandler {
  static LocalResponse getAppDateTime(Database db) {
    final snapshot = AppClockHelper.getAppClockSnapshot(db);
    return LocalResponse(200, {'success': true, ...snapshot});
  }

  static LocalResponse updateAppDateTime(
    Database db, {
    required Map<String, dynamic> body,
    required Map<String, String> headers,
  }) {
    final rawUserId = headers['x-user-id'] ?? body['user_id'];
    final userId = int.tryParse((rawUserId ?? '').toString());
    if (userId == null || userId <= 0) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authenticated user ID is required to update App Date & Time.',
      });
    }

    final userRes = db.select(
      'SELECT user_id, role FROM Users WHERE user_id = ? LIMIT 1;',
      [userId],
    );
    if (userRes.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found.',
      });
    }

    final role = (userRes.first['role'] ?? '').toString().toUpperCase().trim();
    if (role != 'RESIDENT' && role != 'PROVIDER') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Only Resident or Provider users can update App Date & Time.',
      });
    }

    final appDatetime = body['app_datetime'];
    final date = body['date'];
    final time = body['time'];
    final resetToRealTime = body['reset_to_real_time'] == true;

    int? targetUtcMs;
    if (resetToRealTime) {
      targetUtcMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    } else if (appDatetime != null) {
      targetUtcMs = AppClockHelper.parseAppDateTimeToUtcMs(appDatetime.toString());
    } else if (date != null) {
      final combined = time != null
          ? '${date.toString().trim()}T${time.toString().trim()}'
          : date.toString().trim();
      targetUtcMs = AppClockHelper.parseAppDateTimeToUtcMs(combined);
    }

    if (targetUtcMs == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid app_datetime (ISO or YYYY-MM-DDTHH:mm) or date/time is required.',
      });
    }

    final snapshot = AppClockHelper.updateAppDateTime(
      db,
      targetUtcMs: targetUtcMs,
      userId: userId,
      role: role,
    );

    return LocalResponse(200, {
      'success': true,
      'message': 'Shared App Date & Time updated successfully.',
      ...snapshot,
    });
  }
}
