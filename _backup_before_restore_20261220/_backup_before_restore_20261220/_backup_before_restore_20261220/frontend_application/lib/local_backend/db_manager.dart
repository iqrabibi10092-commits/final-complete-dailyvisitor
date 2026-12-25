import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../services/ad_feature_config.dart';
import 'helpers/app_helpers.dart';

/// Centralized SQLite database manager for Daily Visitor's local Dart backend.
///
/// Enforces foreign keys, manages version-controlled non-destructive migrations,
/// seeds required lookup data, and provides atomic transactions plus full
/// local backup/restore support.
class LocalDatabaseManager {
  LocalDatabaseManager._();

  static final LocalDatabaseManager instance = LocalDatabaseManager._();

  static const int currentSchemaVersion = 4;
  static const String dbFileName = 'daily_visitor.db';

  Database? _db;
  String? _dbPath;

  bool get isOpen => _db != null;
  String? get dbPath => _dbPath;

  /// Returns the active [Database] instance, opening the default persistent
  /// SQLite file if not yet opened.
  ///
  /// Production callers should leave [allowInMemoryFallback] as `false` so
  /// storage/permission errors surface to the UI instead of silently creating
  /// an ephemeral in-memory database.
  Future<Database> getDatabase({bool allowInMemoryFallback = false}) async {
    if (_db != null) {
      // Ensure pending migrations or missing wallet tables are applied even if
      // the app was hot-reloaded while an older DB connection remained open.
      _ensureLatestMigrations(_db!);
      return _db!;
    }
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      LocalMediaHelper.setCachedDocsDir(docsDir.path);
      final fullPath = p.join(docsDir.path, dbFileName);
      return openAtPath(fullPath);
    } catch (_) {
      if (allowInMemoryFallback) {
        return openInMemory();
      }
      rethrow;
    }
  }

  /// Synchronous accessor when database is already opened (e.g. in tests or
  /// after initialization).
  Database get database {
    final db = _db;
    if (db == null) {
      throw StateError('LocalDatabaseManager has not been opened yet.');
    }
    return db;
  }

  /// Opens (or creates) the SQLite database at [path], enabling foreign keys
  /// and applying any pending schema migrations.
  Database openAtPath(String path) {
    close();
    final file = File(path);
    if (!file.parent.existsSync()) {
      file.parent.createSync(recursive: true);
    }
    final db = sqlite3.open(path);
    _configureAndMigrate(db, isInMemory: false);
    _db = db;
    _dbPath = path;
    return db;
  }

  /// Opens an isolated in-memory SQLite database (for automated tests).
  Database openInMemory() {
    close();
    final db = sqlite3.openInMemory();
    _configureAndMigrate(db, isInMemory: true);
    _db = db;
    _dbPath = ':memory:';
    return db;
  }

  /// Closes the active database connection.
  void close() {
    _db?.close();
    _db = null;
    _dbPath = null;
  }

  bool _tableExists(Database db, String tableName) {
    final rows = db.select(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1;",
      [tableName],
    );
    return rows.isNotEmpty;
  }

  bool _indexExists(Database db, String indexName) {
    final rows = db.select(
      "SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = ? LIMIT 1;",
      [indexName],
    );
    return rows.isNotEmpty;
  }

  void _configureAndMigrate(Database db, {bool isInMemory = false}) {
    db.execute('PRAGMA foreign_keys = ON;');
    db.execute('PRAGMA busy_timeout = 5000;');
    if (!isInMemory) {
      try {
        db.execute('PRAGMA journal_mode = WAL;');
      } catch (_) {
        // Ignore if WAL is unsupported in memory or restricted FS
      }
    }
    _ensureLatestMigrations(db);
  }

  void _ensureLatestMigrations(Database db) {
    final versionRes = db.select('PRAGMA user_version;');
    final currentVersion = (versionRes.first['user_version'] as int?) ?? 0;

    if (currentVersion < 1) {
      _migrateV1(db);
      db.execute('PRAGMA user_version = 1;');
    }
    if (currentVersion < 2) {
      _migrateV2HashExistingPasswords(db);
      db.execute('PRAGMA user_version = 2;');
    }
    if (currentVersion < 3) {
      _migrateV3AdvertisementsAndAdmin(db);
      db.execute('PRAGMA user_version = 3;');
    }
    final walletSchemaMissing = !_tableExists(db, 'VirtualWallets') ||
        !_tableExists(db, 'VirtualWalletTransactions') ||
        !_indexExists(db, 'idx_wallet_txn_unique_payment_type');
    if (currentVersion < 4 || walletSchemaMissing) {
      _migrateV4VirtualWallet(db);
      if (currentVersion < 4) {
        db.execute('PRAGMA user_version = 4;');
      }
    }
  }

  /// Non-destructive v4 migration: adds local offline Virtual Wallet tables
  /// for Provider advertisement payments. Does NOT alter or charge any existing
  /// users, service billing, advertisement requests, or older payment records.
  void _migrateV4VirtualWallet(Database db) {
    db.execute('PRAGMA foreign_keys = OFF;');
    db.execute('BEGIN IMMEDIATE;');
    try {
      db.execute('''
        CREATE TABLE IF NOT EXISTS VirtualWallets (
          wallet_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL UNIQUE,
          balance REAL NOT NULL DEFAULT 0 CHECK (balance >= 0),
          updated_at TEXT NOT NULL,
          FOREIGN KEY (user_id) REFERENCES Users(user_id)
        );
      ''');

      db.execute('''
        CREATE TABLE IF NOT EXISTS VirtualWalletTransactions (
          txn_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL,
          ad_request_id INTEGER,
          ad_payment_id INTEGER,
          txn_type TEXT NOT NULL CHECK (txn_type IN ('TOP_UP', 'AD_PAYMENT_HOLD', 'AD_PAYMENT_REFUND')),
          amount REAL NOT NULL CHECK (amount > 0),
          balance_after REAL NOT NULL CHECK (balance_after >= 0),
          note TEXT,
          created_at TEXT NOT NULL,
          FOREIGN KEY (user_id) REFERENCES Users(user_id),
          FOREIGN KEY (ad_request_id) REFERENCES AdvertisementRequests(ad_request_id),
          FOREIGN KEY (ad_payment_id) REFERENCES AdvertisementPayments(ad_payment_id)
        );
      ''');

      db.execute('''
        CREATE UNIQUE INDEX IF NOT EXISTS idx_wallet_txn_unique_payment_type
        ON VirtualWalletTransactions (ad_payment_id, txn_type)
        WHERE ad_payment_id IS NOT NULL;
      ''');

      final fkErrors = db.select('PRAGMA foreign_key_check;');
      if (fkErrors.isNotEmpty) {
        throw StateError('Foreign key violation during v4 migration: $fkErrors');
      }
      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    } finally {
      db.execute('PRAGMA foreign_keys = ON;');
    }
  }

  /// Non-destructive migration v3:
  /// 1. Expands Users.role CHECK constraint to allow 'ADMIN' (preserving all rows).
  /// 2. Expands Notifications.notification_type CHECK constraint for ad events (preserving all rows).
  /// 3. Creates AdSettings, AdvertisementRequests, AdvertisementPayments, AdvertisementDailyViews.
  /// 4. Seeds the single local FYP demo Admin account (idempotent).
  void _migrateV3AdvertisementsAndAdmin(Database db) {
    db.execute('PRAGMA foreign_keys = OFF;');
    db.execute('BEGIN IMMEDIATE;');
    try {
      // 1. Rebuild Users table to allow ADMIN role without losing any existing users.
      db.execute('''
        CREATE TABLE Users_v3 (
          user_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_name TEXT NOT NULL,
          user_email TEXT NOT NULL UNIQUE,
          user_password TEXT NOT NULL,
          gender TEXT,
          contact_no TEXT,
          role TEXT NOT NULL CHECK (UPPER(role) IN ('RESIDENT', 'PROVIDER', 'ADMIN')),
          service_name TEXT,
          user_image TEXT
        );
      ''');
      db.execute('''
        INSERT INTO Users_v3 (
          user_id, user_name, user_email, user_password, gender, contact_no, role, service_name, user_image
        )
        SELECT user_id, user_name, user_email, user_password, gender, contact_no, role, service_name, user_image
        FROM Users;
      ''');
      db.execute('DROP TABLE Users;');
      db.execute('ALTER TABLE Users_v3 RENAME TO Users;');

      // 2. Rebuild Notifications table to allow Advertisement notification types.
      db.execute('''
        CREATE TABLE Notifications_v3 (
          notification_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL,
          request_id INTEGER,
          friend_request_id INTEGER,
          notification_type TEXT NOT NULL CHECK (
            notification_type IN (
              'FriendAccepted', 'FriendRequest',
              'RequestPending', 'RequestAccepted', 'RequestRejected',
              'ExtraServiceDateCancelled', 'ExtraCancelled',
              'ServiceStarted', 'ServiceArrived', 'ServiceCompleted', 'ServiceUnable',
              'ServicePaused', 'ServiceResumed',
              'AlternativeCancelled', 'AlternativeRejected', 'AlternativeAccepted',
              'AlternativeAssigned', 'AlternativeProposed', 'AlternativeExpired',
              'ResidentMessage', 'ResidentMessageSent',
              'ProviderNear', 'ProviderLeft',
              'TerminationRequested', 'TerminationApproved', 'TerminationRejected',
              'AttendanceConfirmed', 'AttendanceDisputed', 'AttendanceAutoConfirmed',
              'AdRequestSubmitted', 'AdPaymentRequested', 'AdPaymentSubmitted',
              'AdActivated', 'AdRejected', 'AdPaymentRejected'
            )
          ),
          title TEXT NOT NULL,
          message TEXT NOT NULL,
          is_read INTEGER NOT NULL DEFAULT 0 CHECK (is_read IN (0, 1)),
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          service_date TEXT,
          sender_user_id INTEGER,
          related_notification_id INTEGER,
          FOREIGN KEY (user_id) REFERENCES Users(user_id)
        );
      ''');
      db.execute('''
        INSERT INTO Notifications_v3 (
          notification_id, user_id, request_id, friend_request_id, notification_type,
          title, message, is_read, created_at, service_date, sender_user_id, related_notification_id
        )
        SELECT
          notification_id, user_id, request_id, friend_request_id, notification_type,
          title, message, is_read, created_at, service_date, sender_user_id, related_notification_id
        FROM Notifications;
      ''');
      db.execute('DROP TABLE Notifications;');
      db.execute('ALTER TABLE Notifications_v3 RENAME TO Notifications;');

      // 3. New advertisement tables (kept strictly separate from normal Payments/billing).
      db.execute('''
        CREATE TABLE IF NOT EXISTS AdSettings (
          settings_id INTEGER PRIMARY KEY CHECK (settings_id = 1),
          price_per_day REAL,
          daily_display_limit INTEGER NOT NULL DEFAULT 2 CHECK (daily_display_limit >= 1),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_by_admin_id INTEGER,
          FOREIGN KEY (updated_by_admin_id) REFERENCES Users(user_id)
        );
      ''');
      db.execute('''
        INSERT OR IGNORE INTO AdSettings (settings_id, price_per_day, daily_display_limit)
        VALUES (1, NULL, 2);
      ''');

      db.execute('''
        CREATE TABLE IF NOT EXISTS AdvertisementRequests (
          ad_request_id INTEGER PRIMARY KEY AUTOINCREMENT,
          provider_user_id INTEGER NOT NULL,
          provider_offering_id INTEGER NOT NULL,
          subservice_id INTEGER NOT NULL,
          duration_days INTEGER NOT NULL CHECK (duration_days >= 1),
          rate_per_day_snapshot REAL NOT NULL CHECK (rate_per_day_snapshot > 0),
          calculated_amount REAL NOT NULL CHECK (calculated_amount > 0),
          final_amount REAL,
          admin_message TEXT,
          status TEXT NOT NULL DEFAULT 'Pending Admin Review',
          activated_at TEXT,
          expires_at TEXT,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          FOREIGN KEY (provider_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (provider_offering_id) REFERENCES ServiceProviders(provider_id),
          FOREIGN KEY (subservice_id) REFERENCES SubService(Id)
        );
      ''');

      db.execute('''
        CREATE TABLE IF NOT EXISTS AdvertisementPayments (
          ad_payment_id INTEGER PRIMARY KEY AUTOINCREMENT,
          ad_request_id INTEGER NOT NULL,
          provider_user_id INTEGER NOT NULL,
          amount REAL NOT NULL CHECK (amount > 0),
          payment_mode TEXT NOT NULL DEFAULT 'SIMULATED',
          status TEXT NOT NULL DEFAULT 'Submitted',
          admin_note TEXT,
          submitted_at TEXT NOT NULL DEFAULT (datetime('now')),
          reviewed_at TEXT,
          FOREIGN KEY (ad_request_id) REFERENCES AdvertisementRequests(ad_request_id),
          FOREIGN KEY (provider_user_id) REFERENCES Users(user_id)
        );
      ''');

      db.execute('''
        CREATE TABLE IF NOT EXISTS AdvertisementDailyViews (
          view_id INTEGER PRIMARY KEY AUTOINCREMENT,
          ad_request_id INTEGER NOT NULL,
          resident_user_id INTEGER NOT NULL,
          view_date TEXT NOT NULL,
          view_count INTEGER NOT NULL DEFAULT 0 CHECK (view_count >= 0),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          UNIQUE (ad_request_id, resident_user_id, view_date),
          FOREIGN KEY (ad_request_id) REFERENCES AdvertisementRequests(ad_request_id),
          FOREIGN KEY (resident_user_id) REFERENCES Users(user_id)
        );
      ''');

      // 4. Seed the fixed local FYP demo Admin account if not already present.
      final existingAdmin = db.select(
        'SELECT user_id FROM Users WHERE LOWER(user_email) = LOWER(?) LIMIT 1;',
        [kFypDemoAdminEmail],
      );
      if (existingAdmin.isEmpty) {
        final adminHash = PasswordHashHelper.hashPassword(kFypDemoAdminPassword);
        db.execute(
          '''
          INSERT INTO Users (user_name, user_email, user_password, gender, contact_no, role)
          VALUES ('Demo Admin', ?, ?, 'Other', '0000000000', 'ADMIN');
          ''',
          [kFypDemoAdminEmail, adminHash],
        );
      }

      // Verify foreign keys after table rebuilds before committing.
      final fkViolations = db.select('PRAGMA foreign_key_check;');
      if (fkViolations.isNotEmpty) {
        throw StateError('Foreign key check failed during v3 migration: $fkViolations');
      }

      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    } finally {
      db.execute('PRAGMA foreign_keys = ON;');
    }
  }

  void _migrateV2HashExistingPasswordsInTx(Database db) {
    final users = db.select('SELECT user_id, user_password FROM Users;');
    for (final row in users) {
      final uid = row['user_id'] as int;
      final rawPw = (row['user_password'] ?? '').toString();
      if (rawPw.isNotEmpty && !PasswordHashHelper.isHashed(rawPw)) {
        final hashed = PasswordHashHelper.hashPassword(rawPw);
        db.execute(
          'UPDATE Users SET user_password = ? WHERE user_id = ?;',
          [hashed, uid],
        );
      }
    }
  }

  void _migrateV2HashExistingPasswords(Database db) {
    final users = db.select('SELECT user_id, user_password FROM Users;');
    if (users.isEmpty) return;
    db.execute('BEGIN IMMEDIATE;');
    try {
      _migrateV2HashExistingPasswordsInTx(db);
      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    }
  }

  /// Executes [action] inside an atomic `BEGIN IMMEDIATE` transaction.
  T runInTransaction<T>(T Function(Database db) action) {
    final db = database;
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

  void _migrateV1(Database db) {
    db.execute('BEGIN IMMEDIATE;');
    try {
      // 1. Users
      db.execute('''
        CREATE TABLE IF NOT EXISTS Users (
          user_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_name TEXT NOT NULL,
          user_email TEXT NOT NULL UNIQUE,
          user_password TEXT NOT NULL,
          gender TEXT,
          contact_no TEXT,
          role TEXT NOT NULL CHECK (UPPER(role) IN ('RESIDENT', 'PROVIDER')),
          service_name TEXT,
          user_image TEXT
        );
      ''');

      // 2. Addresses
      db.execute('''
        CREATE TABLE IF NOT EXISTS Addresses (
          address_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL,
          latitude REAL,
          longitude REAL,
          country TEXT DEFAULT 'Pakistan',
          province TEXT DEFAULT 'Punjab',
          city TEXT DEFAULT 'Rawalpindi',
          area TEXT,
          location_type TEXT,
          title TEXT,
          created_at TEXT DEFAULT (datetime('now')),
          FOREIGN KEY (user_id) REFERENCES Users(user_id)
        );
      ''');

      // 3. Services
      db.execute('''
        CREATE TABLE IF NOT EXISTS Services (
          service_id INTEGER PRIMARY KEY AUTOINCREMENT,
          service_name TEXT NOT NULL UNIQUE
        );
      ''');

      // 4. SubService
      db.execute('''
        CREATE TABLE IF NOT EXISTS SubService (
          Id INTEGER PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL,
          service_name TEXT NOT NULL,
          unit TEXT
        );
      ''');

      // 5. ServiceProviders
      db.execute('''
        CREATE TABLE IF NOT EXISTS ServiceProviders (
          provider_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL,
          subservice_id INTEGER NOT NULL,
          service_radius_km INTEGER NOT NULL,
          unit_price REAL NOT NULL,
          is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
          FOREIGN KEY (user_id) REFERENCES Users(user_id),
          FOREIGN KEY (subservice_id) REFERENCES SubService(Id)
        );
      ''');
      db.execute('''
        CREATE UNIQUE INDEX IF NOT EXISTS UQ_ServiceProviders_ActiveOffering
        ON ServiceProviders(user_id, subservice_id)
        WHERE is_active = 1;
      ''');

      // 6. ProviderShift
      db.execute('''
        CREATE TABLE IF NOT EXISTS ProviderShift (
          shift_id INTEGER PRIMARY KEY AUTOINCREMENT,
          title TEXT NOT NULL,
          from_time TEXT NOT NULL,
          to_time TEXT NOT NULL,
          provider_id INTEGER NOT NULL,
          FOREIGN KEY (provider_id) REFERENCES Users(user_id)
        );
      ''');

      // 7. ServiceProviderDetail
      db.execute('''
        CREATE TABLE IF NOT EXISTS ServiceProviderDetail (
          detail_id INTEGER PRIMARY KEY AUTOINCREMENT,
          provider_id INTEGER NOT NULL,
          day_title TEXT NOT NULL,
          shift_id INTEGER NOT NULL,
          FOREIGN KEY (provider_id) REFERENCES ServiceProviders(provider_id),
          FOREIGN KEY (shift_id) REFERENCES ProviderShift(shift_id)
        );
      ''');

      // 8. ServiceRequests
      db.execute('''
        CREATE TABLE IF NOT EXISTS ServiceRequests (
          request_id INTEGER PRIMARY KEY AUTOINCREMENT,
          resident_id INTEGER NOT NULL,
          provider_id INTEGER NOT NULL,
          sub_service_id INTEGER NOT NULL,
          start_date TEXT,
          selected_days TEXT,
          from_time TEXT,
          to_time TEXT,
          status TEXT NOT NULL DEFAULT 'Pending',
          created_at TEXT DEFAULT (datetime('now')),
          service_price REAL,
          price_unit TEXT,
          FOREIGN KEY (resident_id) REFERENCES Users(user_id),
          FOREIGN KEY (sub_service_id) REFERENCES SubService(Id)
        );
      ''');

      // 9. Notifications
      db.execute('''
        CREATE TABLE IF NOT EXISTS Notifications (
          notification_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL,
          request_id INTEGER,
          friend_request_id INTEGER,
          notification_type TEXT NOT NULL CHECK (
            notification_type IN (
              'FriendAccepted', 'FriendRequest',
              'RequestPending', 'RequestAccepted', 'RequestRejected',
              'ExtraServiceDateCancelled', 'ExtraCancelled',
              'ServiceStarted', 'ServiceArrived', 'ServiceCompleted', 'ServiceUnable',
              'ServicePaused', 'ServiceResumed',
              'AlternativeCancelled', 'AlternativeRejected', 'AlternativeAccepted',
              'AlternativeAssigned', 'AlternativeProposed', 'AlternativeExpired',
              'ResidentMessage', 'ResidentMessageSent',
              'ProviderNear', 'ProviderLeft',
              'TerminationRequested', 'TerminationApproved', 'TerminationRejected',
              'AttendanceConfirmed', 'AttendanceDisputed', 'AttendanceAutoConfirmed'
            )
          ),
          title TEXT NOT NULL,
          message TEXT NOT NULL,
          is_read INTEGER NOT NULL DEFAULT 0 CHECK (is_read IN (0, 1)),
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          service_date TEXT,
          sender_user_id INTEGER,
          related_notification_id INTEGER,
          FOREIGN KEY (user_id) REFERENCES Users(user_id)
        );
      ''');

      // 10. DeliveryAttendances
      db.execute('''
        CREATE TABLE IF NOT EXISTS DeliveryAttendances (
          attendance_id INTEGER PRIMARY KEY AUTOINCREMENT,
          request_id INTEGER NOT NULL,
          resident_id INTEGER NOT NULL,
          provider_user_id INTEGER NOT NULL,
          sub_service_id INTEGER,
          service_name TEXT NOT NULL,
          delivery_date TEXT NOT NULL,
          billable_quantity REAL NOT NULL,
          unit_price REAL NOT NULL,
          price_unit TEXT,
          attendance_status TEXT NOT NULL CHECK (
            attendance_status IN (
              'Scheduled', 'Awaiting Resident', 'Confirmed', 'Auto-confirmed', 'Disputed'
            )
          ),
          provider_confirmed INTEGER NOT NULL DEFAULT 0 CHECK (provider_confirmed IN (0, 1)),
          provider_confirmed_at TEXT,
          resident_confirmed INTEGER CHECK (resident_confirmed IS NULL OR resident_confirmed IN (0, 1)),
          resident_confirmed_at TEXT,
          confirmation_deadline TEXT,
          auto_confirmed_at TEXT,
          dispute_reason TEXT,
          payment_id INTEGER,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          UNIQUE (request_id, delivery_date),
          CHECK (billable_quantity > 0 AND unit_price >= 0),
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id)
        );
      ''');
      db.execute('''
        CREATE INDEX IF NOT EXISTS IX_DeliveryAttendances_Deadline
        ON DeliveryAttendances (attendance_status, confirmation_deadline);
      ''');

      // 11. Payments
      db.execute('''
        CREATE TABLE IF NOT EXISTS Payments (
          payment_id INTEGER PRIMARY KEY AUTOINCREMENT,
          request_id INTEGER NOT NULL,
          payment_type TEXT NOT NULL,
          billing_period_start TEXT,
          service_date TEXT,
          quantity REAL NOT NULL,
          unit_price REAL NOT NULL,
          amount REAL NOT NULL,
          amount_paid REAL NOT NULL DEFAULT 0,
          status TEXT NOT NULL DEFAULT 'Pending',
          payment_method TEXT DEFAULT 'Manual',
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id)
        );
      ''');

      // 12. DeliveryRatings
      db.execute('''
        CREATE TABLE IF NOT EXISTS DeliveryRatings (
          rating_id INTEGER PRIMARY KEY AUTOINCREMENT,
          attendance_id INTEGER NOT NULL,
          request_id INTEGER NOT NULL,
          rater_user_id INTEGER NOT NULL,
          ratee_user_id INTEGER NOT NULL,
          rater_role TEXT NOT NULL CHECK (rater_role IN ('RESIDENT', 'PROVIDER')),
          stars INTEGER NOT NULL CHECK (stars BETWEEN 1 AND 5),
          comment TEXT,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          CHECK (rater_user_id <> ratee_user_id),
          UNIQUE (attendance_id, rater_user_id),
          FOREIGN KEY (attendance_id) REFERENCES DeliveryAttendances(attendance_id),
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id),
          FOREIGN KEY (rater_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (ratee_user_id) REFERENCES Users(user_id)
        );
      ''');
      db.execute('''
        CREATE INDEX IF NOT EXISTS IX_DeliveryRatings_Ratee
        ON DeliveryRatings (ratee_user_id, created_at DESC);
      ''');

      // 13. SubscriptionTerminationRequests
      db.execute('''
        CREATE TABLE IF NOT EXISTS SubscriptionTerminationRequests (
          termination_id INTEGER PRIMARY KEY AUTOINCREMENT,
          request_id INTEGER NOT NULL,
          initiator_user_id INTEGER NOT NULL,
          initiator_role TEXT NOT NULL,
          recipient_user_id INTEGER NOT NULL,
          recipient_role TEXT NOT NULL,
          reason TEXT NOT NULL,
          comment TEXT,
          status TEXT NOT NULL DEFAULT 'Pending',
          paused_from_date TEXT NOT NULL,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          responded_at TEXT,
          responded_by_user_id INTEGER,
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id),
          FOREIGN KEY (initiator_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (recipient_user_id) REFERENCES Users(user_id)
        );
      ''');

      // 14. TemporaryServicePauses
      db.execute('''
        CREATE TABLE IF NOT EXISTS TemporaryServicePauses (
          pause_id INTEGER PRIMARY KEY AUTOINCREMENT,
          request_id INTEGER NOT NULL,
          resident_id INTEGER NOT NULL,
          provider_user_id INTEGER NOT NULL,
          provider_offering_id INTEGER,
          pause_source TEXT NOT NULL CHECK (pause_source IN ('Resident', 'Provider')),
          from_date TEXT NOT NULL,
          to_date TEXT NOT NULL,
          status TEXT NOT NULL DEFAULT 'Active' CHECK (status IN ('Active', 'Resumed', 'Completed', 'Cancelled')),
          reason TEXT,
          created_by_user_id INTEGER NOT NULL,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          resumed_by_user_id INTEGER,
          resumed_at TEXT,
          actual_resume_date TEXT,
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          CHECK (to_date >= from_date),
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id)
        );
      ''');
      db.execute('''
        CREATE INDEX IF NOT EXISTS IX_TemporaryServicePauses_Req_Status
        ON TemporaryServicePauses (request_id, status, from_date, to_date);
      ''');
      db.execute('''
        CREATE INDEX IF NOT EXISTS IX_TemporaryServicePauses_Provider_Status
        ON TemporaryServicePauses (provider_user_id, status, from_date, to_date);
      ''');

      // 15. ResidentFriendRequests
      db.execute('''
        CREATE TABLE IF NOT EXISTS ResidentFriendRequests (
          friend_request_id INTEGER PRIMARY KEY AUTOINCREMENT,
          requester_user_id INTEGER NOT NULL,
          recipient_user_id INTEGER NOT NULL,
          status TEXT NOT NULL DEFAULT 'Pending',
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          responded_at TEXT,
          FOREIGN KEY (requester_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (recipient_user_id) REFERENCES Users(user_id)
        );
      ''');

      // 16. ResidentNeighbourArrangements
      db.execute('''
        CREATE TABLE IF NOT EXISTS ResidentNeighbourArrangements (
          arrangement_id INTEGER PRIMARY KEY AUTOINCREMENT,
          requester_user_id INTEGER NOT NULL,
          recipient_user_id INTEGER NOT NULL,
          service_request_id INTEGER NOT NULL,
          service_date TEXT NOT NULL,
          shift_title TEXT,
          status TEXT NOT NULL DEFAULT 'Pending',
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          responded_at TEXT,
          FOREIGN KEY (requester_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (recipient_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (service_request_id) REFERENCES ServiceRequests(request_id)
        );
      ''');

      // 17. VisitMessages
      db.execute('''
        CREATE TABLE IF NOT EXISTS VisitMessages (
          message_id INTEGER PRIMARY KEY AUTOINCREMENT,
          request_id INTEGER NOT NULL,
          service_date TEXT NOT NULL,
          sender_id INTEGER NOT NULL,
          receiver_id INTEGER NOT NULL,
          message_text TEXT NOT NULL,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id),
          FOREIGN KEY (sender_id) REFERENCES Users(user_id),
          FOREIGN KEY (receiver_id) REFERENCES Users(user_id)
        );
      ''');

      // 18. CurrentLocation
      db.execute('''
        CREATE TABLE IF NOT EXISTS CurrentLocation (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          provider_user_id INTEGER NOT NULL,
          latitude REAL NOT NULL,
          longitude REAL NOT NULL,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          FOREIGN KEY (provider_user_id) REFERENCES Users(user_id)
        );
      ''');

      // 19. ProviderLiveLocation
      db.execute('''
        CREATE TABLE IF NOT EXISTS ProviderLiveLocation (
          provider_user_id INTEGER PRIMARY KEY,
          latitude REAL NOT NULL,
          longitude REAL NOT NULL,
          accuracy REAL,
          heading REAL,
          speed REAL,
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          FOREIGN KEY (provider_user_id) REFERENCES Users(user_id)
        );
      ''');

      // 20. ProviderGeofenceState
      db.execute('''
        CREATE TABLE IF NOT EXISTS ProviderGeofenceState (
          provider_user_id INTEGER NOT NULL,
          resident_user_id INTEGER NOT NULL,
          request_id INTEGER NOT NULL,
          service_date TEXT NOT NULL,
          is_inside INTEGER NOT NULL DEFAULT 0 CHECK (is_inside IN (0, 1)),
          last_distance_meters INTEGER,
          last_transition_time TEXT,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          PRIMARY KEY (provider_user_id, resident_user_id, request_id, service_date)
        );
      ''');

      // 21. AppSettings
      db.execute('''
        CREATE TABLE IF NOT EXISTS AppSettings (
          setting_id INTEGER PRIMARY KEY CHECK (setting_id = 1),
          reference_app_datetime_utc TEXT NOT NULL,
          server_updated_at_utc TEXT NOT NULL,
          timezone TEXT NOT NULL DEFAULT 'Asia/Karachi',
          version INTEGER NOT NULL DEFAULT 1,
          updated_by_user_id INTEGER,
          updated_by_role TEXT,
          updated_at TEXT NOT NULL DEFAULT (datetime('now'))
        );
      ''');

      // 22. ResidentOutOfStation
      db.execute('''
        CREATE TABLE IF NOT EXISTS ResidentOutOfStation (
          availability_id INTEGER PRIMARY KEY AUTOINCREMENT,
          resident_id INTEGER NOT NULL,
          start_date TEXT NOT NULL,
          end_date TEXT NOT NULL,
          status TEXT NOT NULL DEFAULT 'Active',
          FOREIGN KEY (resident_id) REFERENCES Users(user_id)
        );
      ''');

      // 23. ResidentGarbageSkipRequests
      db.execute('''
        CREATE TABLE IF NOT EXISTS ResidentGarbageSkipRequests (
          skip_request_id INTEGER PRIMARY KEY AUTOINCREMENT,
          resident_id INTEGER NOT NULL,
          service_request_id INTEGER NOT NULL,
          service_date TEXT NOT NULL,
          status TEXT NOT NULL DEFAULT 'Active',
          FOREIGN KEY (resident_id) REFERENCES Users(user_id),
          FOREIGN KEY (service_request_id) REFERENCES ServiceRequests(request_id)
        );
      ''');

      _seedInitialData(db);
      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    }
  }

  void _seedInitialData(Database db) {
    final svcCount = (db.select('SELECT COUNT(*) AS cnt FROM Services;').first['cnt'] as int?) ?? 0;
    if (svcCount == 0) {
      db.execute("INSERT INTO Services (service_name) VALUES ('Milkman'), ('Garbage Collector'), ('Newspaper');");
    }

    final subCount = (db.select('SELECT COUNT(*) AS cnt FROM SubService;').first['cnt'] as int?) ?? 0;
    if (subCount == 0) {
      db.execute('''
        INSERT INTO SubService (name, service_name, unit) VALUES
        ('Milk', 'Milkman', 'liter'),
        ('Yogurt', 'Milkman', 'kg'),
        ('Butter', 'Milkman', 'pack'),
        ('Cheese', 'Milkman', 'pack'),
        ('Eggs', 'Milkman', 'dozen'),
        ('Bread', 'Milkman', 'loaf'),
        ('Daily Waste Collection', 'Garbage Collector', 'bag'),
        ('Recyclable Waste', 'Garbage Collector', 'bag'),
        ('Bulk Waste', 'Garbage Collector', 'visit'),
        ('Daily Newspaper', 'Newspaper', 'copy'),
        ('Weekly Magazine', 'Newspaper', 'copy'),
        ('Sunday Edition', 'Newspaper', 'copy');
      ''');
    }

    final appSetCount = (db.select('SELECT COUNT(*) AS cnt FROM AppSettings WHERE setting_id = 1;').first['cnt'] as int?) ?? 0;
    if (appSetCount == 0) {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      db.execute(
        '''
        INSERT INTO AppSettings (
          setting_id, reference_app_datetime_utc, server_updated_at_utc,
          timezone, version, updated_by_user_id, updated_by_role, updated_at
        ) VALUES (1, ?, ?, 'Asia/Karachi', 1, NULL, 'SYSTEM', ?);
        ''',
        [nowIso, nowIso, nowIso],
      );
    }
  }

  /// Table order for foreign-key-safe full backup export & restore.
  static const List<String> backupTableOrder = [
    'Users',
    'Addresses',
    'Services',
    'SubService',
    'ServiceProviders',
    'ProviderShift',
    'ServiceProviderDetail',
    'ServiceRequests',
    'Notifications',
    'Payments',
    'DeliveryAttendances',
    'DeliveryRatings',
    'SubscriptionTerminationRequests',
    'TemporaryServicePauses',
    'ResidentFriendRequests',
    'ResidentNeighbourArrangements',
    'VisitMessages',
    'CurrentLocation',
    'ProviderLiveLocation',
    'ProviderGeofenceState',
    'AppSettings',
    'ResidentOutOfStation',
    'ResidentGarbageSkipRequests',
    'AdSettings',
    'AdvertisementRequests',
    'AdvertisementPayments',
    'AdvertisementDailyViews',
    'VirtualWallets',
    'VirtualWalletTransactions',
  ];

  /// Exports the entire SQLite database as a JSON string for external backup
  /// (survives app uninstall/reinstall when saved by user to external storage).
  String exportBackupJson() {
    final db = database;
    if (_dbPath != ':memory:') {
      try {
        db.execute('PRAGMA wal_checkpoint(PASSIVE);');
      } catch (_) {}
    }
    final tables = <String, List<Map<String, dynamic>>>{};
    final recordCounts = <String, int>{};
    for (final table in backupTableOrder) {
      final res = db.select('SELECT * FROM $table;');
      final list = res.map((r) => Map<String, dynamic>.from(r)).toList();
      tables[table] = list;
      recordCounts[table] = list.length;
    }
    final mediaFiles = <String, String>{};
    final usersList = tables['Users'] ?? const [];
    for (final u in usersList) {
      final imgPath = u['user_image']?.toString();
      if (imgPath == null || imgPath.trim().isEmpty) continue;
      final localPath = LocalMediaHelper.resolveLocalPathSync(imgPath);
      if (localPath == null) continue;
      final f = File(localPath);
      if (f.existsSync()) {
        try {
          mediaFiles[p.basename(localPath)] = base64Encode(f.readAsBytesSync());
        } catch (_) {}
      }
    }
    return jsonEncode({
      'format': 'daily_visitor_sqlite_backup',
      'schema_version': currentSchemaVersion,
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'record_counts': recordCounts,
      'tables': tables,
      if (mediaFiles.isNotEmpty) 'media_files': mediaFiles,
    });
  }

  /// Restores a full database backup from [backupJson] atomically, preserving
  /// foreign-key integrity and verifying `PRAGMA foreign_key_check`.
  void restoreBackupJson(String backupJson) {
    final decoded = jsonDecode(backupJson);
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'daily_visitor_sqlite_backup' ||
        decoded['tables'] is! Map) {
      throw const FormatException('Invalid Daily Visitor backup file.');
    }
    final tablesMap = Map<String, dynamic>.from(decoded['tables'] as Map);
    final db = database;

    db.execute('PRAGMA foreign_keys = OFF;');
    db.execute('BEGIN IMMEDIATE;');
    try {
      for (final table in backupTableOrder.reversed) {
        db.execute('DELETE FROM $table;');
      }
      for (final table in backupTableOrder) {
        final rows = tablesMap[table];
        if (rows is! List || rows.isEmpty) continue;
        for (final rawRow in rows) {
          if (rawRow is! Map) continue;
          final row = Map<String, dynamic>.from(rawRow);
          if (row.isEmpty) continue;
          final cols = row.keys.toList();
          final placeholders = List.filled(cols.length, '?').join(', ');
          final values = cols.map((c) => row[c]).toList();
          db.execute(
            'INSERT INTO $table (${cols.join(', ')}) VALUES ($placeholders);',
            values,
          );
        }
      }
      final fkViolations = db.select('PRAGMA foreign_key_check;');
      if (fkViolations.isNotEmpty) {
        throw StateError('Foreign key violation detected during backup restore.');
      }
      _migrateV2HashExistingPasswordsInTx(db);
      db.execute('COMMIT;');
      if (decoded['media_files'] is Map) {
        final mediaMap = Map<String, dynamic>.from(decoded['media_files'] as Map);
        for (final entry in mediaMap.entries) {
          final targetPath = LocalMediaHelper.resolveLocalPathSync(entry.key);
          if (targetPath == null) continue;
          try {
            final f = File(targetPath);
            if (!f.parent.existsSync()) f.parent.createSync(recursive: true);
            f.writeAsBytesSync(base64Decode(entry.value.toString()), flush: true);
          } catch (_) {}
        }
      }
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    } finally {
      db.execute('PRAGMA foreign_keys = ON;');
    }
  }
}

class LocalBackupService {
  LocalBackupService._();
  static final LocalBackupService instance = LocalBackupService._();

  Future<Directory> getDefaultBackupDirectory() async {
    try {
      final downloads = await getDownloadsDirectory();
      if (downloads != null && downloads.existsSync()) {
        final dir = Directory(p.join(downloads.path, 'DailyVisitorBackups'));
        if (!dir.existsSync()) dir.createSync(recursive: true);
        return dir;
      }
    } catch (_) {}

    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'DailyVisitorBackups'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Exports all SQLite tables to an external JSON backup file and returns its path.
  Future<String> exportBackup({String? customFilePath}) async {
    await LocalDatabaseManager.instance.getDatabase();
    final jsonString = LocalDatabaseManager.instance.exportBackupJson();

    final String targetPath;
    if (customFilePath != null && customFilePath.trim().isNotEmpty) {
      targetPath = customFilePath.trim();
    } else {
      final dir = await getDefaultBackupDirectory();
      final ts = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .split('.')
          .first;
      targetPath = p.join(dir.path, 'daily_visitor_backup_$ts.json');
    }

    final file = File(targetPath);
    if (!file.parent.existsSync()) {
      file.parent.createSync(recursive: true);
    }
    await file.writeAsString(jsonString, flush: true);
    return file.path;
  }

  /// Lists available `.json` backup files in the default backup directory,
  /// newest first.
  Future<List<File>> listAvailableBackups() async {
    final dir = await getDefaultBackupDirectory();
    if (!dir.existsSync()) return const [];
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.json'))
        .toList();
    files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return files;
  }

  /// Restores all tables from a local JSON backup file into the active SQLite
  /// database atomically, preserving foreign keys.
  Future<Map<String, int>> restoreBackup(String sourceFilePath) async {
    final file = File(sourceFilePath);
    if (!file.existsSync()) {
      throw FileSystemException('Backup file not found', sourceFilePath);
    }
    final raw = await file.readAsString();
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic> || decoded['tables'] is! Map) {
      throw const FormatException('Invalid backup JSON format');
    }
    await LocalDatabaseManager.instance.getDatabase();
    LocalDatabaseManager.instance.restoreBackupJson(raw);
    final counts = <String, int>{};
    final tables = decoded['tables'] as Map;
    tables.forEach((k, v) {
      if (v is List) {
        counts[k.toString()] = v.length;
      }
    });
    return counts;
  }
}
