const { sql } = require("../db");
const { getCachedClockSnapshot } = require("./app_clock_service");
const { getLifecycleInfo } = require("../routes/subscription_termination");
const { isDateScheduledForRequest, parseSelectedDaysSafe } = require("./attendance_service");

function formatSqlDate(val) {
    if (!val) return null;
    if (typeof val === "string") return val.substring(0, 10);
    return new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Karachi" }).format(new Date(val));
}

const TERMINAL_DELIVERY_ATTENDANCE_STATUSES = new Set([
    "Confirmed",
    "Auto-confirmed",
    "Awaiting Resident",
    "Disputed",
]);

const PROTECTED_VISIT_STATUSES = new Set([
    "Completed",
    "Confirmed",
    "Auto-confirmed",
    "Awaiting Resident",
    "Disputed",
    "Arrived",
    "In Progress",
    "Unable",
    "Cancelled",
    "Alternative Assigned",
    "Alternative Accepted",
]);

const MAX_PAUSE_RANGE_DAYS = 365;
const MAX_MATERIALIZED_DATE_EXPANSION = 180;

let schemaPromise = null;

function getAppTodayDateString() {
    return getCachedClockSnapshot().app_date;
}

function isValidYmd(str) {
    if (!str || typeof str !== "string") return false;
    const trimmed = str.trim();
    if (!/^\d{4}-\d{2}-\d{2}$/.test(trimmed)) return false;
    const [y, m, d] = trimmed.split("-").map(Number);
    const dt = new Date(Date.UTC(y, m - 1, d));
    return (
        dt.getUTCFullYear() === y &&
        dt.getUTCMonth() === m - 1 &&
        dt.getUTCDate() === d
    );
}

function addDaysYmd(ymd, deltaDays) {
    const [y, m, d] = ymd.split("-").map(Number);
    const dt = new Date(Date.UTC(y, m - 1, d + deltaDays));
    return dt.toISOString().slice(0, 10);
}

function countDaysInclusive(fromYmd, toYmd) {
    const a = Date.parse(`${fromYmd}T00:00:00Z`);
    const b = Date.parse(`${toYmd}T00:00:00Z`);
    return Math.floor((b - a) / 86400000) + 1;
}

async function ensureTemporaryPauseSchema(pool) {
    if (schemaPromise) return schemaPromise;

    schemaPromise = (async () => {
        await pool.request().query(`
            IF OBJECT_ID('dbo.TemporaryServicePauses', 'U') IS NULL
            BEGIN
                CREATE TABLE dbo.TemporaryServicePauses (
                    pause_id INT IDENTITY(1,1) PRIMARY KEY,
                    request_id INT NOT NULL,
                    resident_id INT NOT NULL,
                    provider_user_id INT NOT NULL,
                    provider_offering_id INT NULL,
                    pause_source NVARCHAR(20) NOT NULL,
                    from_date DATE NOT NULL,
                    to_date DATE NOT NULL,
                    status NVARCHAR(20) NOT NULL CONSTRAINT DF_TemporaryServicePauses_Status DEFAULT N'Active',
                    reason NVARCHAR(300) NULL,
                    created_by_user_id INT NOT NULL,
                    created_at DATETIME2 NOT NULL CONSTRAINT DF_TemporaryServicePauses_CreatedAt DEFAULT SYSUTCDATETIME(),
                    resumed_by_user_id INT NULL,
                    resumed_at DATETIME2 NULL,
                    actual_resume_date DATE NULL,
                    updated_at DATETIME2 NOT NULL CONSTRAINT DF_TemporaryServicePauses_UpdatedAt DEFAULT SYSUTCDATETIME(),
                    CONSTRAINT FK_TemporaryServicePauses_Request FOREIGN KEY (request_id) REFERENCES dbo.ServiceRequests(request_id),
                    CONSTRAINT CK_TemporaryServicePauses_Dates CHECK (to_date >= from_date),
                    CONSTRAINT CK_TemporaryServicePauses_Source CHECK (pause_source IN (N'Resident', N'Provider')),
                    CONSTRAINT CK_TemporaryServicePauses_Status CHECK (status IN (N'Active', N'Resumed', N'Completed', N'Cancelled'))
                );
            END

            IF NOT EXISTS (
                SELECT 1 FROM sys.indexes
                WHERE name = 'IX_TemporaryServicePauses_Req_Status'
                  AND object_id = OBJECT_ID('dbo.TemporaryServicePauses')
            )
            BEGIN
                CREATE INDEX IX_TemporaryServicePauses_Req_Status
                    ON dbo.TemporaryServicePauses (request_id, status, from_date, to_date);
            END

            IF NOT EXISTS (
                SELECT 1 FROM sys.indexes
                WHERE name = 'IX_TemporaryServicePauses_Provider_Status'
                  AND object_id = OBJECT_ID('dbo.TemporaryServicePauses')
            )
            BEGIN
                CREATE INDEX IX_TemporaryServicePauses_Provider_Status
                    ON dbo.TemporaryServicePauses (provider_user_id, status, from_date, to_date);
            END
        `);

        // Ensure Notifications CHECK constraint allows ServicePaused & ServiceResumed cleanly
        const ckCheck = await pool.request().query(`
            SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.CK_Notifications_Type')) AS def_text
        `);
        const defText = (ckCheck.recordset[0] && ckCheck.recordset[0].def_text) || "";
        if (!defText.includes("ServicePaused") || !defText.includes("ServiceResumed")) {
            await pool.request().query(`
                IF OBJECT_ID('dbo.CK_Notifications_Type', 'C') IS NOT NULL
                    ALTER TABLE dbo.Notifications DROP CONSTRAINT CK_Notifications_Type;

                ALTER TABLE dbo.Notifications WITH NOCHECK ADD CONSTRAINT CK_Notifications_Type CHECK (
                    notification_type IN (
                        'FriendAccepted', 'FriendRequest',
                        'RequestPending', 'RequestAccepted', 'RequestRejected',
                        'ExtraServiceDateCancelled',
                        'ServiceStarted', 'ServiceArrived', 'ServiceCompleted', 'ServiceUnable',
                        'ServicePaused', 'ServiceResumed',
                        'AlternativeCancelled', 'AlternativeRejected', 'AlternativeAccepted',
                        'AlternativeAssigned', 'AlternativeProposed',
                        'ResidentMessage', 'ResidentMessageSent',
                        'ProviderNear', 'ProviderLeft',
                        'TerminationRequested', 'TerminationApproved', 'TerminationRejected',
                        'AttendanceConfirmed', 'AttendanceDisputed', 'AttendanceAutoConfirmed'
                    )
                );
            `);
        }
    })().catch((err) => {
        schemaPromise = null;
        throw err;
    });

    return schemaPromise;
}

async function reconcileExpiredTemporaryPauses(pool) {
    await ensureTemporaryPauseSchema(pool);
    const today = getAppTodayDateString();
    const expired = await pool.request()
        .input("today", sql.Date, today)
        .query(`
            UPDATE dbo.TemporaryServicePauses
            SET status = N'Completed',
                updated_at = SYSUTCDATETIME()
            OUTPUT inserted.pause_id, inserted.request_id
            WHERE status = N'Active'
              AND to_date < @today
        `);

    const rows = expired.recordset || [];
    if (rows.length > 0) {
        for (const r of rows) {
            const srRes = await pool.request()
                .input("request_id", sql.Int, r.request_id)
                .query("SELECT selected_days FROM dbo.ServiceRequests WHERE request_id = @request_id");
            if (srRes.recordset.length > 0) {
                const parsed = parseSelectedDaysSafe(srRes.recordset[0].selected_days);
                if (parsed.temporary_pause && parsed.temporary_pause.pause_id === r.pause_id) {
                    parsed.temporary_pause = {
                        ...parsed.temporary_pause,
                        status: "Completed",
                    };
                    await pool.request()
                        .input("request_id", sql.Int, r.request_id)
                        .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
                        .query("UPDATE dbo.ServiceRequests SET selected_days = @selected_days WHERE request_id = @request_id");
                }
            }
        }
    }
    return rows.length;
}

function formatTemporaryPauseRow(row, todayStr = getAppTodayDateString()) {
    if (!row) return null;
    const fromDate = formatSqlDate(row.from_date);
    const toDate = formatSqlDate(row.to_date);
    const actualResumeDate = formatSqlDate(row.actual_resume_date);
    const isPausedToday =
        row.status === "Active" &&
        Boolean(fromDate && toDate && todayStr >= fromDate && todayStr <= toDate);
    const isUpcoming =
        row.status === "Active" && Boolean(fromDate && fromDate > todayStr);

    return {
        pause_id: row.pause_id,
        request_id: row.request_id,
        resident_id: row.resident_id,
        resident_name: row.resident_name || null,
        resident_image: row.resident_image || null,
        resident_area: row.resident_area || null,
        resident_city: row.resident_city || null,
        provider_user_id: row.provider_user_id,
        provider_offering_id: row.provider_offering_id || null,
        provider_name: row.provider_name || null,
        provider_image: row.provider_image || null,
        sub_service_id: row.sub_service_id || null,
        service_name: row.subservice_name || row.parent_service_name || row.service_name || "Service",
        parent_service: row.parent_service_name || "",
        subservice_name: row.subservice_name || "",
        display_service:
            row.parent_service_name &&
            row.subservice_name &&
            row.parent_service_name.toLowerCase() !== row.subservice_name.toLowerCase()
                ? `${row.parent_service_name} • ${row.subservice_name}`
                : (row.subservice_name || row.parent_service_name || "Service"),
        pause_source: row.pause_source,
        from_date: fromDate,
        to_date: toDate,
        duration_days: fromDate && toDate ? countDaysInclusive(fromDate, toDate) : 0,
        status: row.status,
        reason: row.reason || null,
        is_paused_today: isPausedToday,
        is_upcoming: isUpcoming,
        can_resume: row.status === "Active" && row.subscription_eligible !== false,
        actual_resume_date: actualResumeDate,
        created_by_user_id: row.created_by_user_id,
        created_at: row.created_at ? new Date(row.created_at).toISOString() : null,
        resumed_at: row.resumed_at ? new Date(row.resumed_at).toISOString() : null,
    };
}

function getTemporaryPauseStatusForDate(rawSelectedDays, dateStr, activePauseRowsForRequest = null) {
    if (!dateStr) return null;

    if (Array.isArray(activePauseRowsForRequest) && activePauseRowsForRequest.length > 0) {
        for (const p of activePauseRowsForRequest) {
            if (p.status !== "Active") continue;
            const fromD = formatSqlDate(p.from_date);
            const toD = formatSqlDate(p.to_date);
            if (fromD && toD && dateStr >= fromD && dateStr <= toD) {
                return {
                    pause_id: p.pause_id,
                    pause_source: p.pause_source,
                    from_date: fromD,
                    to_date: toD,
                    status: p.status,
                    reason: p.reason || null,
                };
            }
        }
    }

    const parsed = parseSelectedDaysSafe(rawSelectedDays);
    const visitStatuses = (parsed && parsed.visit_statuses && typeof parsed.visit_statuses === "object")
        ? parsed.visit_statuses
        : {};
    const v = visitStatuses[dateStr];
    if (v && v.status === "Paused") {
        return {
            pause_id: v.pause_id || null,
            pause_source: v.pause_source || null,
            status: "Paused",
        };
    }

    const tp = parsed && parsed.temporary_pause;
    if (tp && tp.status === "Active" && tp.from_date && tp.to_date) {
        if (dateStr >= tp.from_date && dateStr <= tp.to_date) {
            return tp;
        }
    }
    return null;
}

function isProtectedVisitEntry(v) {
    if (!v || typeof v !== "object") return false;
    const s = (v.status || "").toString().trim();
    return PROTECTED_VISIT_STATUSES.has(s);
}

function collectScheduledDatesInRange(srRow, fromYmd, toYmd) {
    const total = countDaysInclusive(fromYmd, toYmd);
    const limit = Math.min(total, MAX_MATERIALIZED_DATE_EXPANSION);
    const dates = [];
    for (let i = 0; i < limit; i++) {
        const d = addDaysYmd(fromYmd, i);
        if (isDateScheduledForRequest(srRow, d)) {
            dates.push(d);
        }
    }
    return dates;
}

async function fetchActivePausesMapByRequestIds(pool, requestIds) {
    await ensureTemporaryPauseSchema(pool);
    await reconcileExpiredTemporaryPauses(pool);
    const map = new Map();
    if (!Array.isArray(requestIds) || requestIds.length === 0) return map;

    const cleanIds = [...new Set(requestIds.map((x) => parseInt(x, 10)).filter((x) => Number.isInteger(x) && x > 0))];
    if (cleanIds.length === 0) return map;

    const res = await pool.request().query(`
        SELECT *
        FROM dbo.TemporaryServicePauses
        WHERE request_id IN (${cleanIds.join(",")})
          AND status = N'Active'
        ORDER BY from_date ASC, pause_id DESC
    `);

    for (const row of res.recordset) {
        if (!map.has(row.request_id)) map.set(row.request_id, []);
        map.get(row.request_id).push(row);
    }
    return map;
}

function getEligibleSubscriptionBlockReason(srRow, latestTermRow = null) {
    const rawStatus = (srRow.status || "").toString().trim().toUpperCase();
    if (rawStatus !== "ACCEPTED" && rawStatus !== "IN PROGRESS" && rawStatus !== "ACTIVE") {
        return `Subscription #${srRow.request_id} is ${srRow.status || "inactive"} and cannot be paused or resumed.`;
    }
    const lc = getLifecycleInfo(srRow.selected_days, latestTermRow);
    if (lc.is_ended) {
        return `Subscription #${srRow.request_id} has already ended permanently.`;
    }
    if (lc.is_paused) {
        return `Subscription #${srRow.request_id} already has a pending termination request.`;
    }
    const parsed = parseSelectedDaysSafe(srRow.selected_days);
    if ((parsed.request_kind || "").toString().toLowerCase() === "extra") {
        return `Extra request #${srRow.request_id} is not a regular recurring subscription.`;
    }
    return null;
}

async function insertNotificationIfUnique(pool, {
    userId,
    senderUserId,
    requestId,
    notificationType,
    title,
    message,
    serviceDate,
    relatedId,
}) {
    await pool.request()
        .input("user_id", sql.Int, userId)
        .input("sender_user_id", sql.Int, senderUserId || null)
        .input("request_id", sql.Int, requestId || null)
        .input("notification_type", sql.NVarChar(30), notificationType)
        .input("title", sql.NVarChar(100), title)
        .input("message", sql.NVarChar(500), message)
        .input("service_date", sql.Date, serviceDate || null)
        .input("related_notification_id", sql.Int, relatedId || null)
        .query(`
            IF NOT EXISTS (
                SELECT 1
                FROM dbo.Notifications
                WHERE user_id = @user_id
                  AND request_id = @request_id
                  AND notification_type = @notification_type
                  AND related_notification_id = @related_notification_id
            )
            BEGIN
                INSERT INTO dbo.Notifications (
                    user_id, sender_user_id, request_id, notification_type,
                    title, message, is_read, created_at, service_date, related_notification_id
                )
                VALUES (
                    @user_id, @sender_user_id, @request_id, @notification_type,
                    @title, @message, 0, SYSUTCDATETIME(), @service_date, @related_notification_id
                );
            END
        `);
}

async function createTemporaryPauses(pool, { userId, role, requestIds, fromDate, toDate, reason }) {
    await ensureTemporaryPauseSchema(pool);
    await reconcileExpiredTemporaryPauses(pool);

    const today = getAppTodayDateString();
    const upperRole = (role || "").trim().toUpperCase();
    const pauseSource = upperRole === "PROVIDER" ? "Provider" : "Resident";
    const cleanReason = (reason || "").toString().trim().slice(0, 300) || null;

    if (!isValidYmd(fromDate) || !isValidYmd(toDate)) {
        const err = new Error("Valid From Date and To Date (YYYY-MM-DD) are required.");
        err.statusCode = 400;
        throw err;
    }
    if (fromDate < today) {
        const err = new Error(`From Date cannot be in the past (today is ${today}).`);
        err.statusCode = 400;
        throw err;
    }
    if (toDate < fromDate) {
        const err = new Error("To Date must be on or after From Date.");
        err.statusCode = 400;
        throw err;
    }
    if (countDaysInclusive(fromDate, toDate) > MAX_PAUSE_RANGE_DAYS) {
        const err = new Error(`Temporary pause cannot exceed ${MAX_PAUSE_RANGE_DAYS} days.`);
        err.statusCode = 400;
        throw err;
    }

    const cleanIds = [...new Set((requestIds || []).map((id) => parseInt(id, 10)).filter((id) => Number.isInteger(id) && id > 0))];
    if (cleanIds.length === 0) {
        const err = new Error("At least one eligible subscription must be selected.");
        err.statusCode = 400;
        throw err;
    }

    const transaction = new sql.Transaction(pool);
    const createdPauses = [];
    const pendingNotifications = [];

    try {
        await transaction.begin();

        const userCheck = await new sql.Request(transaction)
            .input("user_id", sql.Int, userId)
            .query("SELECT user_id, user_name, role FROM dbo.Users WHERE user_id = @user_id");
        if (userCheck.recordset.length === 0) {
            const err = new Error("Authenticated user not found.");
            err.statusCode = 404;
            throw err;
        }
        const actorUser = userCheck.recordset[0];
        if ((actorUser.role || "").trim().toUpperCase() !== upperRole) {
            const err = new Error("User role does not match pause action.");
            err.statusCode = 403;
            throw err;
        }

        for (const reqId of cleanIds) {
            const srRes = await new sql.Request(transaction)
                .input("request_id", sql.Int, reqId)
                .query(`
                    SELECT
                        sr.request_id,
                        sr.resident_id,
                        sr.provider_id,
                        sr.sub_service_id,
                        sr.start_date,
                        sr.selected_days,
                        sr.status,
                        s.name AS subservice_name,
                        s.service_name AS parent_service_name,
                        sp.provider_id AS resolved_sp_provider_id,
                        COALESCE(sp.user_id, sr.provider_id) AS provider_user_id,
                        u_res.user_name AS resident_name,
                        u_prov.user_name AS provider_name,
                        term.termination_id AS term_id,
                        term.status AS term_status,
                        term.paused_from_date AS term_paused_from_date
                    FROM dbo.ServiceRequests sr WITH (UPDLOCK, HOLDLOCK)
                    OUTER APPLY (
                        SELECT TOP 1 sp.provider_id, sp.user_id
                        FROM dbo.ServiceProviders sp
                        WHERE sp.provider_id = sr.provider_id
                           OR (sp.user_id = sr.provider_id AND sp.subservice_id = sr.sub_service_id)
                           OR sp.user_id = sr.provider_id
                        ORDER BY
                            CASE
                                WHEN sp.provider_id = sr.provider_id THEN 0
                                WHEN sp.user_id = sr.provider_id AND sp.subservice_id = sr.sub_service_id THEN 1
                                ELSE 2
                            END,
                            sp.is_active DESC,
                            sp.provider_id DESC
                    ) sp
                    LEFT JOIN dbo.SubService s ON sr.sub_service_id = s.Id
                    INNER JOIN dbo.Users u_res ON sr.resident_id = u_res.user_id
                    LEFT JOIN dbo.Users u_prov ON COALESCE(sp.user_id, sr.provider_id) = u_prov.user_id
                    OUTER APPLY (
                        SELECT TOP 1 tr.termination_id, tr.status, tr.paused_from_date
                        FROM dbo.SubscriptionTerminationRequests tr
                        WHERE tr.request_id = sr.request_id
                        ORDER BY tr.termination_id DESC
                    ) term
                    WHERE sr.request_id = @request_id
                `);

            if (srRes.recordset.length === 0) {
                const err = new Error(`Subscription #${reqId} not found.`);
                err.statusCode = 404;
                throw err;
            }
            const srRow = srRes.recordset[0];

            if (upperRole === "RESIDENT" && srRow.resident_id !== userId) {
                const err = new Error("You do not own this resident service subscription.");
                err.statusCode = 403;
                throw err;
            }
            if (upperRole === "PROVIDER" && srRow.provider_user_id !== userId && srRow.provider_id !== userId) {
                const err = new Error("You do not own this customer subscription.");
                err.statusCode = 403;
                throw err;
            }

            const termRow = srRow.term_id
                ? { termination_id: srRow.term_id, status: srRow.term_status, paused_from_date: srRow.term_paused_from_date }
                : null;
            const blockReason = getEligibleSubscriptionBlockReason(srRow, termRow);
            if (blockReason) {
                const err = new Error(blockReason);
                err.statusCode = 409;
                throw err;
            }

            // Check overlapping active pauses
            const overlapRes = await new sql.Request(transaction)
                .input("request_id", sql.Int, reqId)
                .input("from_date", sql.Date, fromDate)
                .input("to_date", sql.Date, toDate)
                .query(`
                    SELECT TOP 1 pause_id, CONVERT(varchar(10), from_date, 120) AS from_date, CONVERT(varchar(10), to_date, 120) AS to_date, pause_source
                    FROM dbo.TemporaryServicePauses WITH (UPDLOCK, HOLDLOCK)
                    WHERE request_id = @request_id
                      AND status = N'Active'
                      AND from_date <= @to_date
                      AND to_date >= @from_date
                `);
            if (overlapRes.recordset.length > 0) {
                const ov = overlapRes.recordset[0];
                const err = new Error(
                    `Subscription #${reqId} is already paused from ${ov.from_date} to ${ov.to_date} (${ov.pause_source}).`
                );
                err.statusCode = 409;
                throw err;
            }

            const insertRes = await new sql.Request(transaction)
                .input("request_id", sql.Int, reqId)
                .input("resident_id", sql.Int, srRow.resident_id)
                .input("provider_user_id", sql.Int, srRow.provider_user_id)
                .input("provider_offering_id", sql.Int, srRow.resolved_sp_provider_id || null)
                .input("pause_source", sql.NVarChar(20), pauseSource)
                .input("from_date", sql.Date, fromDate)
                .input("to_date", sql.Date, toDate)
                .input("reason", sql.NVarChar(300), cleanReason)
                .input("created_by_user_id", sql.Int, userId)
                .query(`
                    INSERT INTO dbo.TemporaryServicePauses (
                        request_id, resident_id, provider_user_id, provider_offering_id,
                        pause_source, from_date, to_date, status, reason, created_by_user_id
                    )
                    OUTPUT inserted.*
                    VALUES (
                        @request_id, @resident_id, @provider_user_id, @provider_offering_id,
                        @pause_source, @from_date, @to_date, N'Active', @reason, @created_by_user_id
                    )
                `);
            const inserted = insertRes.recordset[0];

            // Protect already recorded/completed DeliveryAttendances inside [fromDate, toDate]
            const attRes = await new sql.Request(transaction)
                .input("request_id", sql.Int, reqId)
                .input("from_date", sql.Date, fromDate)
                .input("to_date", sql.Date, toDate)
                .query(`
                    SELECT CONVERT(varchar(10), delivery_date, 120) AS delivery_date, attendance_status
                    FROM dbo.DeliveryAttendances
                    WHERE request_id = @request_id
                      AND delivery_date BETWEEN @from_date AND @to_date
                `);
            const recordedAttendanceDates = new Set(
                (attRes.recordset || [])
                    .filter((a) => TERMINAL_DELIVERY_ATTENDANCE_STATUSES.has(a.attendance_status))
                    .map((a) => a.delivery_date)
            );

            // Mark ONLY scheduled dates inside [fromDate, toDate] that are not already completed/arrived/recorded
            const scheduledDates = collectScheduledDatesInRange(srRow, fromDate, toDate);
            const parsed = parseSelectedDaysSafe(srRow.selected_days);
            if (!parsed.visit_statuses || typeof parsed.visit_statuses !== "object") {
                parsed.visit_statuses = {};
            }
            const pausedDatesApplied = [];
            const skippedCompletedDates = [];
            const nowIso = new Date().toISOString();

            for (const dateStr of scheduledDates) {
                const existingEntry = parsed.visit_statuses[dateStr];
                if (recordedAttendanceDates.has(dateStr) || isProtectedVisitEntry(existingEntry)) {
                    skippedCompletedDates.push(dateStr);
                    continue;
                }
                parsed.visit_statuses[dateStr] = {
                    status: "Paused",
                    pause_id: inserted.pause_id,
                    pause_source: pauseSource,
                    paused_at: nowIso,
                    ...(cleanReason ? { reason: cleanReason } : {}),
                };
                pausedDatesApplied.push(dateStr);
            }

            parsed.temporary_pause = {
                pause_id: inserted.pause_id,
                pause_source: pauseSource,
                from_date: fromDate,
                to_date: toDate,
                status: "Active",
                reason: cleanReason,
                created_at: nowIso,
            };

            await new sql.Request(transaction)
                .input("request_id", sql.Int, reqId)
                .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
                .query("UPDATE dbo.ServiceRequests SET selected_days = @selected_days WHERE request_id = @request_id");

            const formatted = formatTemporaryPauseRow({
                ...inserted,
                subservice_name: srRow.subservice_name,
                parent_service_name: srRow.parent_service_name,
                resident_name: srRow.resident_name,
                provider_name: srRow.provider_name,
            }, today);
            formatted.paused_dates_count = pausedDatesApplied.length;
            formatted.preserved_completed_dates = skippedCompletedDates;
            createdPauses.push(formatted);

            const displayService = formatted.display_service;
            if (upperRole === "RESIDENT") {
                pendingNotifications.push({
                    userId: srRow.provider_user_id,
                    senderUserId: userId,
                    requestId: reqId,
                    notificationType: "ServicePaused",
                    title: "Service Temporarily Paused",
                    message: `${srRow.resident_name || actorUser.user_name} temporarily paused ${displayService} from ${fromDate} to ${toDate}. Scheduled deliveries in this period are paused.`,
                    serviceDate: fromDate,
                    relatedId: inserted.pause_id,
                });
            } else {
                pendingNotifications.push({
                    userId: srRow.resident_id,
                    senderUserId: userId,
                    requestId: reqId,
                    notificationType: "ServicePaused",
                    title: "Deliveries Temporarily Paused",
                    message: `${srRow.provider_name || actorUser.user_name} temporarily paused ${displayService} deliveries from ${fromDate} to ${toDate}. Your subscription remains active.`,
                    serviceDate: fromDate,
                    relatedId: inserted.pause_id,
                });
            }
        }

        await transaction.commit();
    } catch (err) {
        try {
            await transaction.rollback();
        } catch (_) {}
        throw err;
    }

    // Send notifications strictly after transaction commit
    for (const notif of pendingNotifications) {
        try {
            await insertNotificationIfUnique(pool, notif);
        } catch (notifErr) {
            console.error("Failed post-commit temporary pause notification:", notifErr);
        }
    }

    return createdPauses;
}

async function resumeTemporaryPauses(pool, { userId, role, pauseIds }) {
    await ensureTemporaryPauseSchema(pool);
    await reconcileExpiredTemporaryPauses(pool);

    const today = getAppTodayDateString();
    const upperRole = (role || "").trim().toUpperCase();
    const cleanIds = [...new Set((pauseIds || []).map((id) => parseInt(id, 10)).filter((id) => Number.isInteger(id) && id > 0))];
    if (cleanIds.length === 0) {
        const err = new Error("At least one paused service must be selected to resume.");
        err.statusCode = 400;
        throw err;
    }

    const transaction = new sql.Transaction(pool);
    const resumedPauses = [];
    const pendingNotifications = [];

    try {
        await transaction.begin();

        const userCheck = await new sql.Request(transaction)
            .input("user_id", sql.Int, userId)
            .query("SELECT user_id, user_name, role FROM dbo.Users WHERE user_id = @user_id");
        if (userCheck.recordset.length === 0) {
            const err = new Error("Authenticated user not found.");
            err.statusCode = 404;
            throw err;
        }
        const actorUser = userCheck.recordset[0];
        if ((actorUser.role || "").trim().toUpperCase() !== upperRole) {
            const err = new Error("User role does not match resume action.");
            err.statusCode = 403;
            throw err;
        }

        for (const pauseId of cleanIds) {
            const pRes = await new sql.Request(transaction)
                .input("pause_id", sql.Int, pauseId)
                .query(`
                    SELECT
                        tp.*,
                        sr.status AS request_status,
                        sr.selected_days,
                        sr.provider_id,
                        sr.sub_service_id,
                        s.name AS subservice_name,
                        s.service_name AS parent_service_name,
                        u_res.user_name AS resident_name,
                        u_prov.user_name AS provider_name,
                        term.termination_id AS term_id,
                        term.status AS term_status,
                        term.paused_from_date AS term_paused_from_date
                    FROM dbo.TemporaryServicePauses tp WITH (UPDLOCK, HOLDLOCK)
                    INNER JOIN dbo.ServiceRequests sr WITH (UPDLOCK, HOLDLOCK) ON tp.request_id = sr.request_id
                    LEFT JOIN dbo.SubService s ON sr.sub_service_id = s.Id
                    INNER JOIN dbo.Users u_res ON tp.resident_id = u_res.user_id
                    INNER JOIN dbo.Users u_prov ON tp.provider_user_id = u_prov.user_id
                    OUTER APPLY (
                        SELECT TOP 1 tr.termination_id, tr.status, tr.paused_from_date
                        FROM dbo.SubscriptionTerminationRequests tr
                        WHERE tr.request_id = sr.request_id
                        ORDER BY tr.termination_id DESC
                    ) term
                    WHERE tp.pause_id = @pause_id
                `);

            if (pRes.recordset.length === 0) {
                const err = new Error(`Pause record #${pauseId} not found.`);
                err.statusCode = 404;
                throw err;
            }
            const pRow = pRes.recordset[0];

            if (upperRole === "RESIDENT" && pRow.resident_id !== userId) {
                const err = new Error("You do not own this paused service.");
                err.statusCode = 403;
                throw err;
            }
            if (upperRole === "PROVIDER" && pRow.provider_user_id !== userId) {
                const err = new Error("You do not own this paused customer delivery.");
                err.statusCode = 403;
                throw err;
            }
            if (pRow.status !== "Active") {
                const err = new Error(`Pause #${pauseId} is already ${pRow.status}.`);
                err.statusCode = 409;
                throw err;
            }

            const termRow = pRow.term_id
                ? { termination_id: pRow.term_id, status: pRow.term_status, paused_from_date: pRow.term_paused_from_date }
                : null;
            const blockReason = getEligibleSubscriptionBlockReason(
                { request_id: pRow.request_id, status: pRow.request_status, selected_days: pRow.selected_days },
                termRow
            );
            if (blockReason) {
                const err = new Error(blockReason);
                err.statusCode = 409;
                throw err;
            }

            const fromDate = formatSqlDate(pRow.from_date);
            const toDate = formatSqlDate(pRow.to_date);
            const effectiveResumeDate = fromDate > today ? fromDate : today;
            const nextStatus = today < fromDate ? "Cancelled" : "Resumed";

            const updRes = await new sql.Request(transaction)
                .input("pause_id", sql.Int, pauseId)
                .input("status", sql.NVarChar(20), nextStatus)
                .input("resumed_by_user_id", sql.Int, userId)
                .input("actual_resume_date", sql.Date, today)
                .query(`
                    UPDATE dbo.TemporaryServicePauses
                    SET status = @status,
                        resumed_by_user_id = @resumed_by_user_id,
                        resumed_at = SYSUTCDATETIME(),
                        actual_resume_date = @actual_resume_date,
                        updated_at = SYSUTCDATETIME()
                    OUTPUT inserted.*
                    WHERE pause_id = @pause_id
                `);
            const updatedPause = updRes.recordset[0];

            // Restore only future/effective dates >= effectiveResumeDate in visit_statuses
            // NEVER restore missed past paused dates (< today) and NEVER overwrite completed/recorded statuses
            const parsed = parseSelectedDaysSafe(pRow.selected_days);
            if (parsed.visit_statuses && typeof parsed.visit_statuses === "object") {
                for (const dateStr of Object.keys(parsed.visit_statuses)) {
                    const entry = parsed.visit_statuses[dateStr];
                    if (
                        entry &&
                        entry.status === "Paused" &&
                        (entry.pause_id === pauseId || entry.pause_id == null) &&
                        dateStr >= effectiveResumeDate
                    ) {
                        delete parsed.visit_statuses[dateStr];
                    }
                }
            }

            // Update cached temporary_pause metadata to reflect next active pause if another future pause exists
            const otherActiveRes = await new sql.Request(transaction)
                .input("request_id", sql.Int, pRow.request_id)
                .input("pause_id", sql.Int, pauseId)
                .query(`
                    SELECT TOP 1 *
                    FROM dbo.TemporaryServicePauses
                    WHERE request_id = @request_id
                      AND status = N'Active'
                      AND pause_id <> @pause_id
                    ORDER BY from_date ASC
                `);
            if (otherActiveRes.recordset.length > 0) {
                const nxt = otherActiveRes.recordset[0];
                parsed.temporary_pause = {
                    pause_id: nxt.pause_id,
                    pause_source: nxt.pause_source,
                    from_date: formatSqlDate(nxt.from_date),
                    to_date: formatSqlDate(nxt.to_date),
                    status: "Active",
                    reason: nxt.reason || null,
                };
            } else {
                delete parsed.temporary_pause;
            }

            await new sql.Request(transaction)
                .input("request_id", sql.Int, pRow.request_id)
                .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
                .query("UPDATE dbo.ServiceRequests SET selected_days = @selected_days WHERE request_id = @request_id");

            const formatted = formatTemporaryPauseRow({
                ...updatedPause,
                subservice_name: pRow.subservice_name,
                parent_service_name: pRow.parent_service_name,
                resident_name: pRow.resident_name,
                provider_name: pRow.provider_name,
            }, today);
            formatted.effective_resume_date = effectiveResumeDate;
            resumedPauses.push(formatted);

            const displayService = formatted.display_service;
            const dateNote = today < fromDate
                ? `scheduled pause (${fromDate} to ${toDate}) was cancelled before starting`
                : `service resumed early from ${effectiveResumeDate} (previously paused ${fromDate} to ${toDate})`;

            if (upperRole === "RESIDENT") {
                pendingNotifications.push({
                    userId: pRow.provider_user_id,
                    senderUserId: userId,
                    requestId: pRow.request_id,
                    notificationType: "ServiceResumed",
                    title: "Service Resumed Early",
                    message: `${pRow.resident_name || actorUser.user_name} resumed ${displayService}: ${dateNote}.`,
                    serviceDate: effectiveResumeDate,
                    relatedId: pauseId,
                });
            } else {
                pendingNotifications.push({
                    userId: pRow.resident_id,
                    senderUserId: userId,
                    requestId: pRow.request_id,
                    notificationType: "ServiceResumed",
                    title: "Deliveries Resumed Early",
                    message: `${pRow.provider_name || actorUser.user_name} resumed ${displayService}: ${dateNote}.`,
                    serviceDate: effectiveResumeDate,
                    relatedId: pauseId,
                });
            }
        }

        await transaction.commit();
    } catch (err) {
        try {
            await transaction.rollback();
        } catch (_) {}
        throw err;
    }

    for (const notif of pendingNotifications) {
        try {
            await insertNotificationIfUnique(pool, notif);
        } catch (notifErr) {
            console.error("Failed post-commit temporary resume notification:", notifErr);
        }
    }

    return resumedPauses;
}

module.exports = {
    getAppTodayDateString,
    formatSqlDate,
    isValidYmd,
    addDaysYmd,
    countDaysInclusive,
    ensureTemporaryPauseSchema,
    reconcileExpiredTemporaryPauses,
    formatTemporaryPauseRow,
    getTemporaryPauseStatusForDate,
    fetchActivePausesMapByRequestIds,
    getEligibleSubscriptionBlockReason,
    createTemporaryPauses,
    resumeTemporaryPauses,
};
