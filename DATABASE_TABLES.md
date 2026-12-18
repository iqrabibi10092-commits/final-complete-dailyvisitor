# Daily Visitor – SQL Server to SQLite Database Schema (`DATABASE_TABLES.md`)

> **Status**: Audit & Preparation Phase (No SQLite database created yet; Node.js & SQL Server untouched).
> **Total Tables Discovered**: 23

---

## 1. SQL Server to SQLite Type & Feature Conversion Rules

| SQL Server Feature | SQLite Equivalent | Notes |
| :--- | :--- | :--- |
| `INT IDENTITY(1,1) PRIMARY KEY` | `INTEGER PRIMARY KEY AUTOINCREMENT` | Preserves auto-incrementing row IDs. |
| `INT` / `TINYINT` / `BIGINT` | `INTEGER` | 64-bit signed integer in SQLite. |
| `BIT` | `INTEGER` (`0` / `1`, `CHECK (col IN (0,1))`) | Convert `true`/`false` to `1`/`0` in Dart and back to `bool` in JSON responses. |
| `DECIMAL(10,2)` / `DECIMAL(10,7)` / `FLOAT` | `REAL` | Round monetary amounts to 2 decimal places in Dart (`double.parse(val.toStringAsFixed(2))`). |
| `NVARCHAR(N)` / `VARCHAR(N)` / `NVARCHAR(MAX)` | `TEXT` | Store JSON strings (`ServiceRequests.selected_days`) as `TEXT`. |
| `DATE` | `TEXT` (`YYYY-MM-DD`) | Use Asia/Karachi (UTC+5) date formatting consistently. |
| `TIME` | `TEXT` (`HH:mm` or `HH:mm:ss`) | Store normalized `HH:mm` (24-hour) strings. |
| `DATETIME2` | `TEXT` (ISO-8601 UTC string) | Store UTC ISO-8601 (`DateTime.now().toUtc().toIso8601String()`). |
| `SYSUTCDATETIME()` / `CURRENT_TIMESTAMP` / `SYSDATETIME()` | `datetime('now')` or Dart UTC/PKT ISO string | Prefer explicit Dart timestamps for deterministic clock/timezone parity. |
| `WITH (UPDLOCK, HOLDLOCK)` | `db.execute('BEGIN IMMEDIATE')` | SQLite serializes writes inside `IMMEDIATE` transactions. |
| `OUTPUT INSERTED.*` | `INSERT ... RETURNING *` (SQLite 3.35+) | `sqlite3: ^3.5.2` supports `RETURNING *`. |
| `MERGE ... WHEN MATCHED / NOT MATCHED` | `INSERT ... ON CONFLICT(...) DO UPDATE SET ...` | Requires `UNIQUE` constraint/index on conflict key. |
| Foreign Keys | `PRAGMA foreign_keys = ON;` | Must be enabled on every SQLite connection. |

---

## 2. Complete Table Inventory (23 Tables)

### 2.1 `Users`
Stores Resident and Provider accounts.
- **PK**: `user_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **Columns** (observed in `auth.js`, `provider.js`, `friends.js`, `ratings_service.js`, `app_settings.js`):
  - `user_id` (`INT IDENTITY` -> `INTEGER PRIMARY KEY AUTOINCREMENT`)
  - `user_name` (`NVARCHAR(100)` -> `TEXT NOT NULL`)
  - `user_email` (`NVARCHAR(150)` -> `TEXT NOT NULL UNIQUE`)
  - `user_password` (`NVARCHAR(255)` -> `TEXT NOT NULL`)
  - `gender` (`NVARCHAR(10)` -> `TEXT`)
  - `contact_no` (`NVARCHAR(20)` -> `TEXT`)
  - `role` (`NVARCHAR(20)` -> `TEXT NOT NULL`, `'RESIDENT'` | `'PROVIDER'`)
  - `service_name` (`NVARCHAR(50)` -> `TEXT NULL`)
  - `user_image` (`NVARCHAR(255)` -> `TEXT NULL`)
- **Constraints**: Unique `user_email`; `role` check (`RESIDENT`, `PROVIDER`).

### 2.2 `Addresses`
Stores saved Resident and Provider locations (history-append or latest-update per user).
- **PK**: `address_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FK**: `user_id` -> `Users(user_id)`
- **Columns** (observed in `resident_provider_search.js`, `provider.js`, `friends.js`):
  - `address_id` (`INT IDENTITY` -> `INTEGER PRIMARY KEY AUTOINCREMENT`)
  - `user_id` (`INT` -> `INTEGER NOT NULL`)
  - `latitude` (`DECIMAL(10,7)` -> `REAL`)
  - `longitude` (`DECIMAL(10,7)` -> `REAL`)
  - `country` (`NVARCHAR(100)` -> `TEXT DEFAULT 'Pakistan'`)
  - `province` (`NVARCHAR(100)` -> `TEXT DEFAULT 'Punjab'`)
  - `city` (`NVARCHAR(100)` -> `TEXT DEFAULT 'Rawalpindi'`)
  - `area` (`NVARCHAR(100)` -> `TEXT`)
  - `location_type` (`NVARCHAR(50)` -> `TEXT`) (`'Home'`, `'Business'`, etc.)
  - `title` (`NVARCHAR(50)` -> `TEXT`)
  - `created_at` (`DATETIME2` -> `TEXT`)

### 2.3 `Services`
Top-level service categories lookup table.
- **PK**: `service_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **Columns** (observed in `provider.js`):
  - `service_id` (`INT` -> `INTEGER PRIMARY KEY AUTOINCREMENT`)
  - `service_name` (`NVARCHAR(100)` -> `TEXT NOT NULL UNIQUE`)
- **Seed Data** (observed in `provider.js`, `resident_service_list.js`, `friends.js`):
  - `'Milkman'`, `'Garbage Collector'`, `'Newspaper'` *(exact IDs/additional rows unverified — see Section 4)*.

### 2.4 `SubService`
Specific deliverable items under each service category.
- **PK**: `Id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **Columns** (observed in `resident_service_list.js`, `provider.js`, `resident_provider_search.js`):
  - `Id` (`INT` -> `INTEGER PRIMARY KEY AUTOINCREMENT`)
  - `name` (`NVARCHAR(100)` -> `TEXT NOT NULL`)
  - `service_name` (`NVARCHAR(100)` -> `TEXT NOT NULL`)
  - `unit` (`NVARCHAR(30)` -> `TEXT`)
- **Seed Data**: Contains items under `Milkman` (e.g., `'Milk'`), `Garbage Collector`, `Newspaper` *(exact full seed list unverified — see Section 4)*.

### 2.5 `ServiceProviders`
Provider service offerings (links a Provider user to a `SubService` with price & radius).
- **PK**: `provider_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FKs**: `user_id` -> `Users(user_id)`, `subservice_id` -> `SubService(Id)`
- **Columns** (observed in `provider.js`, `resident_provider_search.js`):
  - `provider_id` (`INT IDENTITY` -> `INTEGER PRIMARY KEY AUTOINCREMENT`)
  - `user_id` (`INT` -> `INTEGER NOT NULL`)
  - `subservice_id` (`INT` -> `INTEGER NOT NULL`)
  - `service_radius_km` (`INT` -> `INTEGER NOT NULL`)
  - `unit_price` (`DECIMAL(10,2)` -> `REAL NOT NULL`)
  - `is_active` (`BIT` -> `INTEGER NOT NULL DEFAULT 1`)
- **Constraints / Indexes**: Filtered unique index on `(user_id, subservice_id) WHERE is_active = 1` (referenced via SQL error `2601`/`2627` in `provider.js`).

### 2.6 `ProviderShift`
Provider's configured daily shift windows (Morning, Afternoon, Evening).
- **PK**: `shift_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FK**: `provider_id` -> `Users(user_id)`
- **Columns** (observed in `auth.js`, `provider.js`, `shift_validation.js`):
  - `shift_id` (`INT IDENTITY` -> `INTEGER PRIMARY KEY AUTOINCREMENT`)
  - `title` (`NVARCHAR(50)` -> `TEXT NOT NULL`)
  - `from_time` (`TIME` -> `TEXT NOT NULL`)
  - `to_time` (`TIME` -> `TEXT NOT NULL`)
  - `provider_id` (`INT` -> `INTEGER NOT NULL`)
- **Default Seed per Provider**: `Morning (06:00-10:00)`, `Afternoon (12:00-16:00)`, `Evening (18:00-22:00)`.

### 2.7 `ServiceProviderDetail`
Maps each `ServiceProviders` offering to available weekdays and `ProviderShift` IDs.
- **PK**: `detail_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FKs**: `provider_id` -> `ServiceProviders(provider_id)`, `shift_id` -> `ProviderShift(shift_id)`
- **Columns** (observed in `provider.js`, `shift_validation.js`):
  - `detail_id` (`INT IDENTITY` -> `INTEGER PRIMARY KEY AUTOINCREMENT`)
  - `provider_id` (`INT` -> `INTEGER NOT NULL`)
  - `day_title` (`NVARCHAR(50)` -> `TEXT NOT NULL`)
  - `shift_id` (`INT` -> `INTEGER NOT NULL`)

### 2.8 `ServiceRequests`
Core subscription, one-time, and extra service request table.
- **PK**: `request_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FKs**: `resident_id` -> `Users(user_id)`, `sub_service_id` -> `SubService(Id)` *(note: `provider_id` usually references `ServiceProviders(provider_id)` or legacy `Users(user_id)`)*
- **Columns** (observed in `resident_service_request.js`, `resident_my_services.js`, `provider_visits.js`):
  - `request_id` (`INT IDENTITY` -> `INTEGER PRIMARY KEY AUTOINCREMENT`)
  - `resident_id` (`INT` -> `INTEGER NOT NULL`)
  - `provider_id` (`INT` -> `INTEGER NOT NULL`)
  - `sub_service_id` (`INT` -> `INTEGER NOT NULL`)
  - `start_date` (`DATE` -> `TEXT`)
  - `selected_days` (`NVARCHAR(MAX)` -> `TEXT`) *(JSON payload storing `request_kind`, `service_type`, `repeat_type`, `days`, `selected_dates`, `cancelled_dates`, `visit_statuses`, `shared_arrangements`, `subscription_lifecycle`, `temporary_pause`, `availability_start_time`, `availability_end_time`, `extra_details`, `parent_request_id`)*
  - `from_time` (`TIME` -> `TEXT`)
  - `to_time` (`TIME` -> `TEXT`)
  - `status` (`NVARCHAR(20)` -> `TEXT NOT NULL`, e.g. `'Pending'`, `'Accepted'`, `'Rejected'`, `'In Progress'`, `'Completed'`, `'Cancelled'`, `'Active'`)
  - `created_at` (`DATETIME2` -> `TEXT`)
  - `service_price` (`DECIMAL(10,2)` -> `REAL`)
  - `price_unit` (`VARCHAR(30)` -> `TEXT`)

### 2.9 `Notifications`
Stores in-app notifications for both Residents and Providers.
- **PK**: `notification_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FKs**: `user_id` -> `Users(user_id)`, `request_id` -> `ServiceRequests(request_id)` (nullable), `sender_user_id` -> `Users(user_id)` (nullable)
- **Columns** (observed in `notifications.js`, `attendance_service.js`, `temporary_pause_service.js`, `friends.js`):
  - `notification_id` (`INT IDENTITY` -> `INTEGER PRIMARY KEY AUTOINCREMENT`)
  - `user_id` (`INT` -> `INTEGER NOT NULL`)
  - `request_id` (`INT` -> `INTEGER NULL`)
  - `friend_request_id` (`INT` -> `INTEGER NULL`)
  - `notification_type` (`NVARCHAR(30/50)` -> `TEXT NOT NULL`)
  - `title` (`NVARCHAR(100/200)` -> `TEXT NOT NULL`)
  - `message` (`NVARCHAR(500/MAX)` -> `TEXT NOT NULL`)
  - `is_read` (`BIT` -> `INTEGER NOT NULL DEFAULT 0`)
  - `created_at` (`DATETIME2` -> `TEXT NOT NULL`)
  - `service_date` (`DATE` -> `TEXT NULL`)
  - `sender_user_id` (`INT` -> `INTEGER NULL`)
  - `related_notification_id` (`INT` -> `INTEGER NULL`)
- **Check Constraint** (`CK_Notifications_Type` from `attendance_service.js` & `temporary_pause_service.js`):
  Allows `'FriendAccepted'`, `'FriendRequest'`, `'RequestPending'`, `'RequestAccepted'`, `'RequestRejected'`, `'ExtraServiceDateCancelled'`, `'ServiceStarted'`, `'ServiceArrived'`, `'ServiceCompleted'`, `'ServiceUnable'`, `'ServicePaused'`, `'ServiceResumed'`, `'AlternativeCancelled'`, `'AlternativeRejected'`, `'AlternativeAccepted'`, `'AlternativeAssigned'`, `'AlternativeProposed'`, `'ResidentMessage'`, `'ResidentMessageSent'`, `'ProviderNear'`, `'ProviderLeft'`, `'TerminationRequested'`, `'TerminationApproved'`, `'TerminationRejected'`, `'AttendanceConfirmed'`, `'AttendanceDisputed'`, `'AttendanceAutoConfirmed'`.

### 2.10 `DeliveryAttendances` *(Exact DDL verified in `attendance_service.js`)*
- **PK**: `attendance_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FK**: `request_id` -> `ServiceRequests(request_id)`
- **Unique**: `(request_id, delivery_date)`
- **Index**: `IX_DeliveryAttendances_Deadline` on `(attendance_status, confirmation_deadline)`
- **Check**: `attendance_status IN ('Scheduled','Awaiting Resident','Confirmed','Auto-confirmed','Disputed')`; `billable_quantity > 0 AND unit_price >= 0`
- **Columns**: `attendance_id`, `request_id`, `resident_id`, `provider_user_id`, `sub_service_id`, `service_name`, `delivery_date`, `billable_quantity`, `unit_price`, `price_unit`, `attendance_status`, `provider_confirmed` (DEFAULT 0), `provider_confirmed_at`, `resident_confirmed`, `resident_confirmed_at`, `confirmation_deadline`, `auto_confirmed_at`, `dispute_reason`, `payment_id`, `created_at`, `updated_at`.

### 2.11 `Payments`
Stores billable payment records generated from finalized `DeliveryAttendances`.
- **PK**: `payment_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FK**: `request_id` -> `ServiceRequests(request_id)`
- **Columns** (observed in `payments.js`, `attendance_service.js`):
  - `payment_id` (`INT IDENTITY` -> `INTEGER PRIMARY KEY AUTOINCREMENT`)
  - `request_id` (`INT` -> `INTEGER NOT NULL`)
  - `payment_type` (`NVARCHAR(20)` -> `TEXT NOT NULL`: `'Monthly'`, `'OneTime'`, `'Extra'`)
  - `billing_period_start` (`DATE` -> `TEXT NULL`)
  - `service_date` (`DATE` -> `TEXT NULL`)
  - `quantity` (`DECIMAL(10,2)` -> `REAL NOT NULL`)
  - `unit_price` (`DECIMAL(10,2)` -> `REAL NOT NULL`)
  - `amount` (`DECIMAL(10,2)` -> `REAL NOT NULL`)
  - `amount_paid` (`DECIMAL(10,2)` -> `REAL NOT NULL DEFAULT 0`)
  - `status` (`NVARCHAR(20)` -> `TEXT NOT NULL`: `'Pending'`, `'Paid'`, `'Cancelled'`)
  - `payment_method` (`NVARCHAR(30)` -> `TEXT DEFAULT 'Manual'`)
  - `created_at` (`DATETIME2` -> `TEXT`)
  - `updated_at` (`DATETIME2` -> `TEXT`)

### 2.12 `DeliveryRatings` *(Exact DDL verified in `ratings_service.js`)*
- **PK**: `rating_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FKs**: `attendance_id` -> `DeliveryAttendances(attendance_id)`, `request_id` -> `ServiceRequests(request_id)`, `rater_user_id` -> `Users(user_id)`, `ratee_user_id` -> `Users(user_id)`
- **Unique**: `(attendance_id, rater_user_id)`
- **Check**: `stars BETWEEN 1 AND 5`, `rater_user_id <> ratee_user_id`, `rater_role IN ('RESIDENT', 'PROVIDER')`
- **Index**: `IX_DeliveryRatings_Ratee` on `(ratee_user_id, created_at DESC)`
- **Columns**: `rating_id`, `attendance_id`, `request_id`, `rater_user_id`, `ratee_user_id`, `rater_role`, `stars`, `comment`, `created_at`, `updated_at`.

### 2.13 `SubscriptionTerminationRequests`
Stores mutual-approval subscription termination requests.
- **PK**: `termination_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FKs**: `request_id` -> `ServiceRequests(request_id)`, `initiator_user_id` -> `Users(user_id)`, `recipient_user_id` -> `Users(user_id)`
- **Columns** (observed in `subscription_termination.js`, `ratings_service.js`):
  - `termination_id`, `request_id`, `initiator_user_id`, `initiator_role`, `recipient_user_id`, `recipient_role`, `reason` (`NVARCHAR(500)`), `comment` (`NVARCHAR(1000) NULL`), `status` (`'Pending'`, `'Approved'`, `'Rejected'`), `paused_from_date` (`DATE`), `created_at`, `responded_at`, `responded_by_user_id`.

### 2.14 `TemporaryServicePauses` *(Exact DDL verified in `temporary_pause_service.js`)*
- **PK**: `pause_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FK**: `request_id` -> `ServiceRequests(request_id)`
- **Check**: `to_date >= from_date`, `pause_source IN ('Resident','Provider')`, `status IN ('Active','Resumed','Completed','Cancelled')`
- **Indexes**: `IX_TemporaryServicePauses_Req_Status`, `IX_TemporaryServicePauses_Provider_Status`
- **Columns**: `pause_id`, `request_id`, `resident_id`, `provider_user_id`, `provider_offering_id`, `pause_source`, `from_date`, `to_date`, `status` (DEFAULT `'Active'`), `reason`, `created_by_user_id`, `created_at`, `resumed_by_user_id`, `resumed_at`, `actual_resume_date`, `updated_at`.

### 2.15 `ResidentFriendRequests`
Stores Resident-to-Resident and Provider-to-Provider friend connections.
- **PK**: `friend_request_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FKs**: `requester_user_id` -> `Users(user_id)`, `recipient_user_id` -> `Users(user_id)`
- **Columns** (observed in `friends.js`): `friend_request_id`, `requester_user_id`, `recipient_user_id`, `status` (`'Pending'`, `'Accepted'`, `'Rejected'`), `created_at`, `responded_at`.

### 2.16 `ResidentNeighbourArrangements`
Stores shared service arrangements between accepted friends.
- **PK**: `arrangement_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FKs**: `requester_user_id` -> `Users(user_id)`, `recipient_user_id` -> `Users(user_id)`, `service_request_id` -> `ServiceRequests(request_id)`
- **Columns** (observed in `friends.js`): `arrangement_id`, `requester_user_id`, `recipient_user_id`, `service_request_id`, `service_date` (`DATE`), `shift_title` (`NVARCHAR(50)`), `status` (`'Pending'`, `'Accepted'`, `'Rejected'`, `'Expired'`, `'Cancelled'`), `created_at`, `responded_at`.

### 2.17 `VisitMessages`
Stores visit-date chat / gate instructions.
- **PK**: `message_id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FKs**: `request_id` -> `ServiceRequests(request_id)`, `sender_id` -> `Users(user_id)`, `receiver_id` -> `Users(user_id)`
- **Columns** (observed in `provider_visits.js`): `message_id`, `request_id`, `service_date` (`DATE`), `sender_id`, `receiver_id`, `message_text` (`TEXT`), `created_at`.

### 2.18 `CurrentLocation`
Append-only manual "I Am Here" provider location history.
- **PK**: `id` (`INTEGER PRIMARY KEY AUTOINCREMENT`)
- **FK**: `provider_user_id` -> `Users(user_id)`
- **Columns** (observed in `provider.js`, `notifications.js`): `id`, `provider_user_id`, `latitude` (`DECIMAL(10,7)`), `longitude` (`DECIMAL(10,7)`), `created_at`.

### 2.19 `ProviderLiveLocation`
Latest live GPS coordinates per provider (upserted via `MERGE`).
- **PK**: `provider_user_id` (`INTEGER PRIMARY KEY` -> `Users(user_id)`)
- **Columns** (observed in `provider.js`, `notifications.js`): `provider_user_id`, `latitude` (`DECIMAL(10,7)`), `longitude` (`DECIMAL(10,7)`), `accuracy`, `heading`, `speed`, `updated_at`.

### 2.20 `ProviderGeofenceState`
Tracks 500m enter / 530m exit geofence state per `(provider_user_id, resident_user_id, request_id, service_date)`.
- **Unique Key**: `(provider_user_id, resident_user_id, request_id, service_date)`
- **Columns** (observed in `proximity_helper.js`, `provider.js`): `provider_user_id`, `resident_user_id`, `request_id`, `service_date` (`DATE`), `is_inside` (`BIT` -> `INTEGER`), `last_distance_meters` (`INT`), `last_transition_time`, `created_at`, `updated_at`.

### 2.21 `AppSettings` *(Exact DDL verified in `app_clock_service.js`)*
- **PK**: `setting_id` (`INTEGER PRIMARY KEY CHECK (setting_id = 1)`)
- **Columns**: `setting_id`, `reference_app_datetime_utc`, `server_updated_at_utc`, `timezone` (DEFAULT `'Asia/Karachi'`), `version` (DEFAULT 1), `updated_by_user_id`, `updated_by_role`, `updated_at`.
- **Seed**: Single row `setting_id = 1`.

### 2.22 `ResidentOutOfStation` *(Read-only check in `proximity_helper.js`)*
- **Columns observed**: `availability_id`, `resident_id`, `start_date`, `end_date`, `status`.

### 2.23 `ResidentGarbageSkipRequests` *(Read-only check in `proximity_helper.js`)*
- **Columns observed**: `skip_request_id`, `resident_id`, `service_request_id`, `service_date`, `status`.

---

## 3. Triggers & Stored Procedures

- **Stored Procedures**: None referenced (`0` `.execute()` / `EXEC` calls in Node.js backend).
- **Database Triggers**: None referenced in Node.js code *(unverified on live SQL Server — see Section 4)*.

---

## 4. Database Details Unverified Due to Unavailable SQL Server

Because `localhost:1433` (`DailyVisitorFYP2`) could not be reached from inside the sandbox, the following details could not be directly queried and remain **unverified**:
1. Exact `Services` and `SubService` seed rows (IDs, names, units).
2. Exact pre-existing SQL Server `CHECK` constraints, `DEFAULT` constraints, and `INDEX` definitions on the 19 tables not created dynamically by Node.js (`Users`, `Addresses`, `Services`, `SubService`, `ServiceProviders`, `ProviderShift`, `ServiceProviderDetail`, `ServiceRequests`, `Notifications`, `Payments`, `ResidentFriendRequests`, `ResidentNeighbourArrangements`, `VisitMessages`, `CurrentLocation`, `ProviderLiveLocation`, `ProviderGeofenceState`, `SubscriptionTerminationRequests`, `ResidentOutOfStation`, `ResidentGarbageSkipRequests`).
3. Whether any SQL Server triggers or views exist in `DailyVisitorFYP2`.
