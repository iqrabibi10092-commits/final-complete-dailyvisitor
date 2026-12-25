import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../../services/ad_feature_config.dart';
import '../api_router.dart';
import '../db_manager.dart';
import '../helpers/app_helpers.dart';

class AuthHandler {
  static int? _extractAuthenticatedUserId({
    required Map<String, String> headers,
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) {
    final raw = headers['x-user-id'] ??
        body?['auth_user_id'] ??
        body?['user_id'] ??
        query?['auth_user_id'];
    if (raw == null || raw.toString().trim().isEmpty) return null;
    final parsed = int.tryParse(raw.toString().trim());
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  static Future<LocalResponse> signup(
    Database db, {
    required Map<String, dynamic> body,
    Uint8List? imageBytes,
    String? imageFilename,
  }) async {
    final userName = (body['user_name'] ?? body['name'] ?? '').toString();
    final userEmail = (body['user_email'] ?? body['email'] ?? '').toString();
    final userPassword = (body['user_password'] ?? body['password'] ?? '').toString();
    final confirmPassword = (body['confirm_password'] ??
            body['user_password'] ??
            body['password'] ??
            '')
        .toString();
    final gender = (body['gender'] ?? 'Other').toString();
    final contactNo = (body['contact_no'] ?? body['phone'] ?? '0000000000').toString();
    final role = (body['role'] ?? '').toString();
    final serviceName = body['service_name'] ?? body['service_type'];

    String? uploadedImagePath;
    if (imageBytes != null) {
      try {
        uploadedImagePath = await LocalMediaHelper.saveProfileImage(
          tag: 'new',
          bytes: imageBytes,
          originalFilename: imageFilename,
        );
      } on FormatException catch (e) {
        return LocalResponse(400, {'success': false, 'message': e.message});
      }
    }

    if (userPassword != confirmPassword) {
      await LocalMediaHelper.safeDeleteProfileImage(uploadedImagePath);
      return const LocalResponse(400, {'message': 'Passwords do not match'});
    }

    try {
      final existing = db.select(
        'SELECT user_id FROM Users WHERE user_email = ?;',
        [userEmail],
      );
      if (existing.isNotEmpty) {
        await LocalMediaHelper.safeDeleteProfileImage(uploadedImagePath);
        return const LocalResponse(400, {'message': 'Email already exists'});
      }

      final normalizedRole = role.trim().toUpperCase();
      if (normalizedRole == 'ADMIN') {
        await LocalMediaHelper.safeDeleteProfileImage(uploadedImagePath);
        return const LocalResponse(403, {
          'success': false,
          'message': 'Admin accounts cannot be created via public signup.',
        });
      }
      if (normalizedRole != 'RESIDENT' && normalizedRole != 'PROVIDER') {
        await LocalMediaHelper.safeDeleteProfileImage(uploadedImagePath);
        return const LocalResponse(400, {
          'success': false,
          'message': 'Role must be Resident or Provider.',
        });
      }
      final providerServiceName = normalizedRole == 'PROVIDER'
          ? ((serviceName?.toString().trim().isNotEmpty ?? false)
              ? serviceName.toString().trim()
              : null)
          : null;

      final hashedPassword = PasswordHashHelper.hashPassword(userPassword);
      late Map<String, dynamic> createdUser;
      LocalDatabaseManager.instance.runInTransaction((txDb) {
        final res = txDb.select(
          '''
          INSERT INTO Users (
            user_name, user_email, user_password, gender, contact_no, role, service_name, user_image
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
          RETURNING user_id, user_name, user_email, gender, contact_no, role, service_name, user_image;
          ''',
          [
            userName,
            userEmail,
            hashedPassword,
            gender,
            contactNo,
            normalizedRole,
            providerServiceName,
            uploadedImagePath,
          ],
        );
        createdUser = Map<String, dynamic>.from(res.first);
        final userId = createdUser['user_id'] as int;

        if (normalizedRole == 'PROVIDER') {
          txDb.execute(
            '''
            INSERT INTO ProviderShift (title, from_time, to_time, provider_id)
            VALUES
              ('Morning', '06:00', '10:00', ?),
              ('Afternoon', '12:00', '16:00', ?),
              ('Evening', '18:00', '22:00', ?);
            ''',
            [userId, userId, userId],
          );
        }
      });

      final userId = createdUser['user_id'] as int;
      return LocalResponse(201, {
        'message': 'Signup successful',
        'user_id': userId,
        'role': normalizedRole,
        'service_name': providerServiceName,
        'user_image': createdUser['user_image'],
        'user': {
          'user_id': createdUser['user_id'],
          'user_name': createdUser['user_name'],
          'user_email': createdUser['user_email'],
          'gender': createdUser['gender'],
          'contact_no': createdUser['contact_no'],
          'role': createdUser['role'],
          'service_name': createdUser['service_name'],
          'user_image': createdUser['user_image'],
          'has_saved_location': false,
        },
      });
    } catch (e) {
      await LocalMediaHelper.safeDeleteProfileImage(uploadedImagePath);
      return LocalResponse(500, {'message': e.toString()});
    }
  }

  static LocalResponse loginUser(
    Database db, {
    required Map<String, String> query,
  }) {
    final userEmail = query['user_email'] ?? query['email'] ?? '';
    final userPassword = query['user_password'] ?? query['password'] ?? '';

    final result = db.select(
      '''
      SELECT user_id, user_name, user_email, user_password, gender, contact_no, role, user_image, service_name
      FROM Users
      WHERE user_email = ?
      LIMIT 1;
      ''',
      [userEmail],
    );

    if (result.isEmpty) {
      return const LocalResponse(401, {
        'message': 'Invalid email and/or password',
      });
    }

    final user = Map<String, dynamic>.from(result.first);
    final storedPassword = (user.remove('user_password') ?? '').toString();
    if (!PasswordHashHelper.verifyPassword(userPassword, storedPassword)) {
      return const LocalResponse(401, {
        'message': 'Invalid email and/or password',
      });
    }

    final userId = user['user_id'] as int;
    final roleUpper = (user['role'] ?? '').toString().trim().toUpperCase();
    if (roleUpper == 'ADMIN' && !isAdsFeatureEnabled) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Admin and Advertisement features are currently disabled.',
      });
    }
    // Migrate legacy plaintext or older sha256_iter hash to PBKDF2-HMAC-SHA256 on login.
    if (!PasswordHashHelper.isCurrentStandard(storedPassword)) {
      final upgradedHash = PasswordHashHelper.hashPassword(userPassword);
      db.execute(
        'UPDATE Users SET user_password = ? WHERE user_id = ?;',
        [upgradedHash, userId],
      );
    }

    if (user['role'] == 'PROVIDER' &&
        (user['service_name'] == null || user['service_name'].toString().trim().isEmpty)) {
      final spCheck = db.select(
        '''
        SELECT ss.service_name
        FROM ServiceProviders sp
        INNER JOIN SubService ss ON sp.subservice_id = ss.Id
        WHERE sp.user_id = ?
        LIMIT 1;
        ''',
        [userId],
      );
      if (spCheck.isNotEmpty) {
        user['service_name'] = spCheck.first['service_name'];
      }
    }

    final locationCheck = db.select(
      '''
      SELECT address_id
      FROM Addresses
      WHERE user_id = ? AND latitude IS NOT NULL AND longitude IS NOT NULL
      ORDER BY address_id DESC
      LIMIT 1;
      ''',
      [userId],
    );
    final hasSavedLocation = locationCheck.isNotEmpty;
    user['has_saved_location'] = hasSavedLocation;

    return LocalResponse(200, {
      'message': 'Login successful',
      'has_saved_location': hasSavedLocation,
      'user': user,
    });
  }

  static LocalResponse getProfile(Database db, int userId) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Invalid user_id parameter.',
      });
    }
    final res = db.select(
      '''
      SELECT user_id, user_name, user_email, gender, contact_no, role, user_image, service_name
      FROM Users
      WHERE user_id = ?;
      ''',
      [userId],
    );
    if (res.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found.',
      });
    }
    final user = Map<String, dynamic>.from(res.first);
    return LocalResponse(200, {
      'success': true,
      'user_image': user['user_image'],
      'user': user,
    });
  }

  static Future<LocalResponse> updateProfileImage(
    Database db, {
    required int targetUserId,
    required Map<String, String> headers,
    Map<String, dynamic>? body,
    Uint8List? imageBytes,
    String? imageFilename,
  }) async {
    if (targetUserId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Invalid user_id parameter.',
      });
    }
    if (imageBytes == null || imageBytes.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Please select a JPG or PNG image to upload.',
      });
    }

    final authUserId = _extractAuthenticatedUserId(headers: headers, body: body);
    if (authUserId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required to update profile picture.',
      });
    }
    if (authUserId != targetUserId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You can only update your own profile picture.',
      });
    }

    String? uploadedPath;
    try {
      uploadedPath = await LocalMediaHelper.saveProfileImage(
        tag: targetUserId.toString(),
        bytes: imageBytes,
        originalFilename: imageFilename,
      );
    } on FormatException catch (e) {
      return LocalResponse(400, {'success': false, 'message': e.message});
    }

    final existing = db.select(
      'SELECT user_id, user_image FROM Users WHERE user_id = ?;',
      [targetUserId],
    );
    if (existing.isEmpty) {
      await LocalMediaHelper.safeDeleteProfileImage(uploadedPath);
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found.',
      });
    }

    final oldImagePath = existing.first['user_image']?.toString();
    final updatedRes = db.select(
      '''
      UPDATE Users
      SET user_image = ?
      WHERE user_id = ?
      RETURNING user_id, user_name, user_email, gender, contact_no, role, user_image, service_name;
      ''',
      [uploadedPath, targetUserId],
    );

    if (oldImagePath != null && oldImagePath != uploadedPath) {
      await LocalMediaHelper.safeDeleteProfileImage(oldImagePath);
    }

    final updatedUser = Map<String, dynamic>.from(updatedRes.first);
    return LocalResponse(200, {
      'success': true,
      'message': 'Profile picture updated successfully.',
      'user_image': updatedUser['user_image'],
      'user': updatedUser,
    });
  }

  static Future<LocalResponse> deleteProfileImage(
    Database db, {
    required int targetUserId,
    required Map<String, String> headers,
    Map<String, String>? query,
  }) async {
    if (targetUserId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Invalid user_id parameter.',
      });
    }

    final authUserId = _extractAuthenticatedUserId(headers: headers, query: query);
    if (authUserId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required to remove profile picture.',
      });
    }
    if (authUserId != targetUserId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You can only remove your own profile picture.',
      });
    }

    final existing = db.select(
      'SELECT user_id, user_image FROM Users WHERE user_id = ?;',
      [targetUserId],
    );
    if (existing.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found.',
      });
    }

    final oldImagePath = existing.first['user_image']?.toString();
    final updatedRes = db.select(
      '''
      UPDATE Users
      SET user_image = NULL
      WHERE user_id = ?
      RETURNING user_id, user_name, user_email, gender, contact_no, role, user_image, service_name;
      ''',
      [targetUserId],
    );

    if (oldImagePath != null && oldImagePath.isNotEmpty) {
      await LocalMediaHelper.safeDeleteProfileImage(oldImagePath);
    }

    return LocalResponse(200, {
      'success': true,
      'message': 'Profile picture removed.',
      'user_image': null,
      'user': Map<String, dynamic>.from(updatedRes.first),
    });
  }
}
