import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('VirtualWallets SQLite v4 Migration Safety', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('dv_wallet_mig_');
    });

    tearDown(() {
      LocalDatabaseManager.instance.close();
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test('currentSchemaVersion matches migration target (4)', () {
      expect(LocalDatabaseManager.currentSchemaVersion, greaterThanOrEqualTo(4));
    });

    test('Upgrading existing v3 DB preserves all records, creates wallet schema, and passes integrity checks', () async {
      final dbPath = p.join(tmpDir.path, 'legacy_v3.db');

      // Seed a full DB then simulate v3 state (before VirtualWallets existed)
      final seedDb = LocalDatabaseManager.instance.openAtPath(dbPath);
      seedDb.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(100, 'Tariq Provider', 'tp@test.local', 'pass', 'PROVIDER'),"
        "(101, 'Nadia Resident', 'nr@test.local', 'pass', 'RESIDENT');",
      );
      final subId = seedDb.select('SELECT Id FROM SubService LIMIT 1;').first['Id'] as int;
      final offeringId = seedDb
          .select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (100, ?, 10, 200, 1) RETURNING provider_id;",
            [subId],
          )
          .first['provider_id'] as int;
      final adReqId = seedDb
          .select(
            "INSERT INTO AdvertisementRequests ("
            "provider_user_id, provider_offering_id, subservice_id, duration_days, "
            "rate_per_day_snapshot, calculated_amount, final_amount, status"
            ") VALUES (100, ?, ?, 10, 100, 1000, 1000, 'Waiting for Demo Payment') RETURNING ad_request_id;",
            [offeringId, subId],
          )
          .first['ad_request_id'] as int;
      seedDb.execute(
        "INSERT INTO AdvertisementPayments (ad_request_id, provider_user_id, amount, payment_mode, status, submitted_at) "
        "VALUES (?, 100, 1000, 'SIMULATED', 'Submitted', '2026-12-10T00:00:00.000Z');",
        [adReqId],
      );
      seedDb.execute('DROP TABLE IF EXISTS VirtualWalletTransactions;');
      seedDb.execute('DROP TABLE IF EXISTS VirtualWallets;');
      seedDb.execute('PRAGMA user_version = 3;');
      LocalDatabaseManager.instance.close();

      // Reopen via manager -> must migrate v3 -> v4 safely
      final migrated = LocalDatabaseManager.instance.openAtPath(dbPath);
      expect(migrated.select('PRAGMA user_version;').first['user_version'], greaterThanOrEqualTo(4));
      expect(
        migrated.select("SELECT name FROM sqlite_master WHERE type='table' AND name='VirtualWallets';").length,
        1,
      );
      expect(
        migrated.select("SELECT name FROM sqlite_master WHERE type='table' AND name='VirtualWalletTransactions';").length,
        1,
      );
      expect(
        migrated.select("SELECT name FROM sqlite_master WHERE type='index' AND name='idx_wallet_txn_unique_payment_type';").length,
        1,
      );

      // Existing records preserved untouched
      expect(migrated.select('SELECT COUNT(*) AS c FROM Users WHERE user_id IN (100, 101);').first['c'], 2);
      expect(migrated.select('SELECT COUNT(*) AS c FROM AdvertisementRequests WHERE ad_request_id = ?;', [adReqId]).first['c'], 1);
      expect(migrated.select('SELECT COUNT(*) AS c FROM AdvertisementPayments WHERE ad_request_id = ?;', [adReqId]).first['c'], 1);

      // Integrity checks
      expect(migrated.select('PRAGMA foreign_key_check;'), isEmpty);
      expect(migrated.select('PRAGMA integrity_check;').first.values.first, 'ok');

      // Backup export records schema_version 4
      final backupJson = jsonDecode(LocalDatabaseManager.instance.exportBackupJson()) as Map<String, dynamic>;
      expect(backupJson['schema_version'], greaterThanOrEqualTo(4));

      // Wallet works immediately after migration
      final addRes = await LocalBackendRouter.instance.dispatchWithDb(
        migrated,
        'POST',
        '/api/ads/wallet/add',
        headers: {'x-user-id': '100'},
        body: {'user_id': 100, 'amount': 2000},
      );
      expect(addRes.statusCode, 200);
      expect(addRes.body['balance'], 2000.0);

      final payRes = await LocalBackendRouter.instance.dispatchWithDb(
        migrated,
        'POST',
        '/api/ads/requests/$adReqId/pay',
        headers: {'x-user-id': '100'},
        body: {'provider_user_id': 100},
      );
      expect(payRes.statusCode, 201);
      expect(payRes.body['wallet_balance'], 1000.0);
    });

    test('Self-heals DB where user_version is already 4 but VirtualWallets table is missing (and reopen is idempotent)', () {
      final dbPath = p.join(tmpDir.path, 'partial_v4.db');

      final db = LocalDatabaseManager.instance.openAtPath(dbPath);
      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(200, 'Existing User', 'eu@test.local', 'pass', 'PROVIDER');",
      );
      // Simulate broken state: user_version says 4, but wallet tables/index missing
      db.execute('DROP TABLE IF EXISTS VirtualWalletTransactions;');
      db.execute('DROP TABLE IF EXISTS VirtualWallets;');
      expect(db.select('PRAGMA user_version;').first['user_version'], greaterThanOrEqualTo(4));
      LocalDatabaseManager.instance.close();

      // Reopen -> self-heals non-destructively
      final healed = LocalDatabaseManager.instance.openAtPath(dbPath);
      expect(healed.select('PRAGMA user_version;').first['user_version'], greaterThanOrEqualTo(4));
      expect(
        healed.select("SELECT name FROM sqlite_master WHERE type='table' AND name='VirtualWallets';").length,
        1,
      );
      expect(
        healed.select("SELECT name FROM sqlite_master WHERE type='table' AND name='VirtualWalletTransactions';").length,
        1,
      );
      expect(
        healed.select("SELECT name FROM sqlite_master WHERE type='index' AND name='idx_wallet_txn_unique_payment_type';").length,
        1,
      );
      expect(healed.select('SELECT user_name FROM Users WHERE user_id = 200;').first['user_name'], 'Existing User');
      expect(healed.select('PRAGMA foreign_key_check;'), isEmpty);
      expect(healed.select('PRAGMA integrity_check;').first.values.first, 'ok');
      LocalDatabaseManager.instance.close();

      // Second reopen is cleanly idempotent
      final reopened = LocalDatabaseManager.instance.openAtPath(dbPath);
      expect(reopened.select('SELECT user_name FROM Users WHERE user_id = 200;').first['user_name'], 'Existing User');
      expect(reopened.select('PRAGMA foreign_key_check;'), isEmpty);
      expect(reopened.select('PRAGMA integrity_check;').first.values.first, 'ok');
    });

    test('Direct v2 -> v4 upgrade preserves existing user data', () {
      final dbPath = p.join(tmpDir.path, 'legacy_v2.db');
      final raw = sqlite3.open(dbPath);
      // Create minimal v2-like state by using manager first, then resetting to v2 without ad/wallet tables
      raw.close();

      final seed = LocalDatabaseManager.instance.openAtPath(dbPath);
      seed.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(300, 'Old V2 Resident', 'v2@test.local', 'pass', 'RESIDENT');",
      );
      seed.execute('DROP TABLE IF EXISTS VirtualWalletTransactions;');
      seed.execute('DROP TABLE IF EXISTS VirtualWallets;');
      seed.execute('DROP TABLE IF EXISTS AdvertisementDailyViews;');
      seed.execute('DROP TABLE IF EXISTS AdvertisementPayments;');
      seed.execute('DROP TABLE IF EXISTS AdvertisementRequests;');
      seed.execute('DROP TABLE IF EXISTS AdSettings;');
      seed.execute('PRAGMA user_version = 2;');
      LocalDatabaseManager.instance.close();

      final upgraded = LocalDatabaseManager.instance.openAtPath(dbPath);
      expect(upgraded.select('PRAGMA user_version;').first['user_version'], greaterThanOrEqualTo(4));
      expect(upgraded.select('SELECT user_name FROM Users WHERE user_id = 300;').first['user_name'], 'Old V2 Resident');
      expect(upgraded.select("SELECT name FROM sqlite_master WHERE type='table' AND name='VirtualWallets';").length, 1);
      expect(upgraded.select("SELECT name FROM sqlite_master WHERE type='table' AND name='VirtualWalletTransactions';").length, 1);
      expect(upgraded.select('PRAGMA foreign_key_check;'), isEmpty);
      expect(upgraded.select('PRAGMA integrity_check;').first.values.first, 'ok');
    });
  });
}
