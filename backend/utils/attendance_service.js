const { sql } = require("../db");
const { getAppNow, getCachedClockSnapshot } = require("./app_clock_service");
const { resolveAlternateAssignmentForDate } = require("./alternate_assignment_helper");
const { getOneTimeScheduledDate, isOneTimeSubscription } = require("./one_time_subscription_helper");
const { isExtraDateAccepted } = require("./extra_dates_helper");

const DEFAULT_CONFIRMATION_TTL_SECONDS = 24 * 60 * 60; // 24 hours

const ATTENDANCE_STATUSES = Object.freeze({
    SCHEDULED: "Scheduled",
    AWAITING_RESIDENT: "Awaiting Resident",
    CONFIRMED: "Confirmed",
    AUTO_CONFIRMED: "Auto-confirmed",
    DISPUTED: "Disputed",
});

let schemaPromise = null;
let autoConfirmRunning = false;

function getAppTodayDateString() {
    return getCachedClockSnapshot().app_date;
}

function getDayNameFromDate(dateStr) {
    try {
        const dt = new Date(`${dateStr}T12:00:00Z`);
        return dt.toLocaleDateString("en-US", { weekday: "long", timeZone: "UTC" });
    } catch (_) {
        return "";
    }
}

function formatDateYmd(val) {
    if (!val) return null;
    if (typeof val === "string") return val.trim().substring(0, 10);
    try {
        return new Date(val).toISOString().substring(0, 10);
    } catch (_) {
        return null;
    }
}

function parseSelectedDaysSafe(raw) {
    if (!raw) return {};
    if (typeof raw === "object") return raw;
    if (typeof raw !== "string") return {};
    const trimmed = raw.trim();
    if (!trimmed.startsWith("{") && !trimmed.startsWith("[")) {
        return { raw_days: trimmed };
    }
    try {
        const parsed = JSON.parse(trimmed);
        return Array.isArray(parsed) ? { days: parsed } : (parsed || {});
    } catch (_) {
        return {};
    }
}

function determinePaymentType(srRow, parsed) {
    const requestKind = (parsed?.request_kind || "Regular").toString();
    const serviceType = (parsed?.service_type || (requestKind === "Extra" ? "One-Time" : "Regular")).toString();
    if (requestKind === "Extra") return "Extra";
    if (serviceType === "One-Time" || serviceType === "One Time" || serviceType === "OneTime") {
        return "OneTime";
    }
    return "Monthly";
}

function extractDeliveryQuantityAndRate(srRow, deliveryDateStr) {
    const parsed = parseSelectedDaysSafe(srRow.selected_days);
    const paymentType = determinePaymentType(srRow, parsed);
    const unitPrice = Math.max(0, parseFloat(srRow.service_price ?? srRow.unit_price ?? 0) || 0);
    const priceUnit = (srRow.price_unit || srRow.subservice_unit || "unit").toString().trim();

    let qty = 1;
    if (paymentType === "Extra" && Array.isArray(parsed.selected_dates)) {
        const match = parsed.selected_dates.find(
            (d) => typeof d === "object" && d !== null && formatDateYmd(d.date) === deliveryDateStr
        );
        if (match && match.quantity != null) {
            qty = parseFloat(match.quantity) || 1;
        }
    } else if (Array.isArray(parsed.days) && parsed.days.length > 0) {
        const dayName = getDayNameFromDate(deliveryDateStr).toLowerCase();
        const matchingDay = parsed.days.find(
            (d) =>
                d &&
                typeof d === "object" &&
                (d.day_title || d.day || "").toString().trim().toLowerCase() === dayName
        );
        const dayObj = matchingDay || (typeof parsed.days[0] === "object" ? parsed.days[0] : null);
        if (dayObj && dayObj.quantity != null) {
            qty = parseFloat(dayObj.quantity) || 1;
        }
    }

    if (!Number.isFinite(qty) || qty <= 0) qty = 1;

    return {
        parsed,
        paymentType,
        quantity: Number(qty.toFixed(2)),
        unitPrice: Number(unitPrice.toFixed(2)),
        priceUnit,
    };
}

function isDateScheduledForRequest(srRow, dateStr) {
    const parsed = parseSelectedDaysSafe(srRow.selected_days);
    const startDate = formatDateYmd(srRow.start_date);
    if (startDate && dateStr < startDate) return false;

    const lc = parsed.subscription_lifecycle || {};
    if (lc.state === "Ended" || lc.state === "Paused") {
        const pausedFrom = formatDateYmd(lc.paused_from_date);
        if (pausedFrom && dateStr >= pausedFrom) return false;
        if (!pausedFrom) return false;
    }

    const vEntry = parsed.visit_statuses && typeof parsed.visit_statuses === "object"
        ? parsed.visit_statuses[dateStr]
        : null;
    if (vEntry && vEntry.status === "Paused") {
        return false;
    }
    const tp = parsed.temporary_pause;
    if (tp && tp.status === "Active" && tp.from_date && tp.to_date && dateStr >= tp.from_date && dateStr <= tp.to_date) {
        return false;
    }

    const requestKind = (parsed.request_kind || "Regular").toString();
    if (requestKind === "Extra") {
        const cancelledSet = new Set(
            Array.isArray(parsed.cancelled_dates)
                ? parsed.cancelled_dates.map((d) => formatDateYmd(d)).filter(Boolean)
                : []
        );
        if (cancelledSet.has(dateStr)) return false;
        const dates = Array.isArray(parsed.selected_dates)
            ? parsed.selected_dates
                .filter((d) => isExtraDateAccepted(d, srRow.status))
                .map((d) => formatDateYmd(typeof d === "object" && d !== null ? d.date : d))
                .filter(Boolean)
            : [];
        return dates.includes(dateStr);
    }

    if (isOneTimeSubscription(parsed)) {
        const oneTimeDate = getOneTimeScheduledDate(parsed, srRow.start_date);
        return Boolean(oneTimeDate && dateStr === oneTimeDate);
    }

    const repeatType = (parsed.repeat_type || "").toString().toLowerCase();
    if (repeatType === "daily") return true;

    const dayName = getDayNameFromDate(dateStr).toLowerCase();
    if (Array.isArray(parsed.days) && parsed.days.length > 0) {
        return parsed.days.some((d) => {
            const label = typeof d === "string" ? d : (d?.day_title || d?.day || d?.name || "");
            return label.toString().trim().toLowerCase() === dayName;
        });
    }

    if (typeof parsed.raw_days === "string" && parsed.raw_days.trim()) {
        return parsed.raw_days
            .split(",")
            .map((x) => x.trim().toLowerCase())
            .includes(dayName);
    }

    return true;
}

/**
 * Ensures the DeliveryAttendances table and expanded notification check constraint exist.
 */
async function ensureAttendanceSchema(pool) {
    if (schemaPromise) return schemaPromise;

    schemaPromise = (async () => {
        await pool.request().query(`
            IF OBJECT_ID('dbo.DeliveryAttendances', 'U') IS NULL
            BEGIN
                CREATE TABLE dbo.DeliveryAttendances (
                    attendance_id INT IDENTITY(1,1) PRIMARY KEY,
                    request_id INT NOT NULL,
                    resident_id INT NOT NULL,
                    provider_user_id INT NOT NULL,
                    sub_service_id INT NULL,
                    service_name NVARCHAR(100) NOT NULL,
                    delivery_date DATE NOT NULL,
                    billable_quantity DECIMAL(10, 2) NOT NULL,
                    unit_price DECIMAL(10, 2) NOT NULL,
                    price_unit NVARCHAR(30) NULL,
                    attendance_status NVARCHAR(30) NOT NULL,
                    provider_confirmed BIT NOT NULL CONSTRAINT DF_DeliveryAttendances_ProvConf DEFAULT 0,
                    provider_confirmed_at DATETIME2 NULL,
                    resident_confirmed BIT NULL,
                    resident_confirmed_at DATETIME2 NULL,
                    confirmation_deadline DATETIME2 NULL,
                    auto_confirmed_at DATETIME2 NULL,
                    dispute_reason NVARCHAR(500) NULL,
                    payment_id INT NULL,
                    created_at DATETIME2 NOT NULL CONSTRAINT DF_DeliveryAttendances_Created DEFAULT SYSUTCDATETIME(),
                    updated_at DATETIME2 NOT NULL CONSTRAINT DF_DeliveryAttendances_Updated DEFAULT SYSUTCDATETIME(),
                    CONSTRAINT UQ_DeliveryAttendances_ReqDate UNIQUE (request_id, delivery_date),
                    CONSTRAINT CK_DeliveryAttendances_Status CHECK (
                        attendance_status IN (
                            N'Scheduled',
                            N'Awaiting Resident',
                            N'Confirmed',
                            N'Auto-confirmed',
                            N'Disputed'
                        )
                    ),
                    CONSTRAINT CK_DeliveryAttendances_Qty CHECK (billable_quantity > 0 AND unit_price >= 0),
                    CONSTRAINT FK_DeliveryAttendances_Request FOREIGN KEY (request_id)
                        REFERENCES ServiceRequests(request_id)
                );

                CREATE INDEX IX_DeliveryAttendances_Deadline
                    ON dbo.DeliveryAttendances (attendance_status, confirmation_deadline);
            END
        `);

        // Ensure Notifications CHECK constraint allows AttendanceConfirmed, AttendanceDisputed, AttendanceAutoConfirmed
        const ckRes = await pool.request().query(`
            SELECT name, definition
            FROM sys.check_constraints
            WHERE OBJECT_NAME(parent_object_id) = 'Notifications'
              AND name = 'CK_Notifications_Type'
        `);

        const needsUpdate =
            ckRes.recordset.length > 0 &&
            (!ckRes.recordset[0].definition.includes("AttendanceConfirmed") ||
                !ckRes.recordset[0].definition.includes("AttendanceDisputed") ||
                !ckRes.recordset[0].definition.includes("AttendanceAutoConfirmed"));

        if (needsUpdate) {
            await pool.request().query(`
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

function formatAttendanceRow(row) {
    if (!row) return null;
    const deadlineIso = row.confirmation_deadline ? new Date(row.confirmation_deadline).toISOString() : null;
    let secondsRemaining = null;
    if (row.attendance_status === ATTENDANCE_STATUSES.AWAITING_RESIDENT && row.confirmation_deadline) {
        if (row.seconds_remaining !== undefined && row.seconds_remaining !== null) {
            secondsRemaining = Math.max(0, parseInt(row.seconds_remaining, 10) || 0);
        } else {
            const diffMs = new Date(row.confirmation_deadline).getTime() - getCachedClockSnapshot().effective_app_utc_ms;
            secondsRemaining = Math.max(0, Math.floor(diffMs / 1000));
        }
    }

    const qty = parseFloat(row.billable_quantity ?? 1) || 1;
    const unitPrice = parseFloat(row.unit_price ?? 0) || 0;
    const isBillable =
        row.attendance_status === ATTENDANCE_STATUSES.CONFIRMED ||
        row.attendance_status === ATTENDANCE_STATUSES.AUTO_CONFIRMED;

    return {
        attendance_id: row.attendance_id || null,
        request_id: row.request_id,
        resident_id: row.resident_id,
        provider_user_id: row.provider_user_id,
        sub_service_id: row.sub_service_id || null,
        service_name: row.service_name || "Service",
        delivery_date: formatDateYmd(row.delivery_date),
        billable_quantity: qty,
        unit_price: unitPrice,
        price_unit: row.price_unit || "unit",
        applicable_charge: isBillable ? Number((qty * unitPrice).toFixed(2)) : 0,
        projected_charge: Number((qty * unitPrice).toFixed(2)),
        attendance_status: row.attendance_status,
        attendance_counted: isBillable,
        is_billable: isBillable,
        confirmation_mode:
            row.attendance_status === ATTENDANCE_STATUSES.CONFIRMED
                ? "Manual"
                : row.attendance_status === ATTENDANCE_STATUSES.AUTO_CONFIRMED
                ? "Automatic"
                : null,
        provider_confirmed: Boolean(row.provider_confirmed),
        provider_confirmed_at: row.provider_confirmed_at ? new Date(row.provider_confirmed_at).toISOString() : null,
        resident_confirmed:
            row.resident_confirmed === null || row.resident_confirmed === undefined
                ? null
                : Boolean(row.resident_confirmed),
        resident_confirmed_at: row.resident_confirmed_at ? new Date(row.resident_confirmed_at).toISOString() : null,
        confirmation_deadline: deadlineIso,
        seconds_remaining: secondsRemaining,
        auto_confirmed_at: row.auto_confirmed_at ? new Date(row.auto_confirmed_at).toISOString() : null,
        dispute_reason: row.dispute_reason || null,
        payment_id: row.payment_id || null,
        payment_status: row.payment_status || (isBillable ? "Pending" : "Not Billable"),
    };
}

async function insertNotificationIfMissing(reqOrTx, { userId, senderUserId, requestId, deliveryDate, type, title, message }) {
    const dup = await new sql.Request(reqOrTx)
        .input("user_id", sql.Int, userId)
        .input("request_id", sql.Int, requestId)
        .input("service_date", sql.Date, deliveryDate)
        .input("notification_type", sql.NVarChar(30), type)
        .query(`
            SELECT TOP 1 notification_id
            FROM Notifications
            WHERE user_id = @user_id
              AND request_id = @request_id
              AND service_date = @service_date
              AND notification_type = @notification_type
        `);

    if (dup.recordset.length > 0) return false;

    await new sql.Request(reqOrTx)
        .input("user_id", sql.Int, userId)
        .input("sender_user_id", sql.Int, senderUserId || null)
        .input("request_id", sql.Int, requestId)
        .input("notification_type", sql.NVarChar(30), type)
        .input("title", sql.NVarChar(100), title.substring(0, 100))
        .input("message", sql.NVarChar(500), message.substring(0, 500))
        .input("service_date", sql.Date, deliveryDate)
        .query(`
            INSERT INTO Notifications (
                user_id, sender_user_id, request_id, notification_type, title, message, is_read, created_at, service_date
            )
            VALUES (
                @user_id, @sender_user_id, @request_id, @notification_type, @title, @message, 0, SYSDATETIME(), @service_date
            )
        `);
    return true;
}

/**
 * Atomically creates/updates the billable Payment record for a finalized (Confirmed or Auto-confirmed) delivery
 * inside an active transaction, strictly avoiding duplicates.
 */
async function syncBillablePaymentInTransaction(transaction, srRow, deliveryDateStr) {
    const parsed = parseSelectedDaysSafe(srRow.selected_days);
    const paymentType = determinePaymentType(srRow, parsed);
    const unitPrice = Math.max(0, parseFloat(srRow.service_price ?? srRow.unit_price ?? 0) || 0);

    // Fetch current attendance row under transaction
    const attRes = await new sql.Request(transaction)
        .input("req_id", sql.Int, srRow.request_id)
        .input("ddate", sql.Date, deliveryDateStr)
        .query(`
            SELECT attendance_id, billable_quantity, unit_price, attendance_status, payment_id
            FROM DeliveryAttendances WITH (UPDLOCK, HOLDLOCK)
            WHERE request_id = @req_id AND delivery_date = @ddate
        `);

    if (attRes.recordset.length === 0) return null;
    const att = attRes.recordset[0];
    if (
        att.attendance_status !== ATTENDANCE_STATUSES.CONFIRMED &&
        att.attendance_status !== ATTENDANCE_STATUSES.AUTO_CONFIRMED
    ) {
        return null;
    }

    const qty = Math.max(0.01, parseFloat(att.billable_quantity) || 1);
    const attRate = parseFloat(att.unit_price ?? unitPrice) || 0;
    const singleAmount = Number((qty * attRate).toFixed(2));
    let paymentId = null;

    if (paymentType === "Extra") {
        const existing = await new sql.Request(transaction)
            .input("req_id", sql.Int, srRow.request_id)
            .input("sdate", sql.Date, deliveryDateStr)
            .query(`
                SELECT payment_id, status
                FROM Payments WITH (UPDLOCK, HOLDLOCK)
                WHERE request_id = @req_id AND payment_type = 'Extra' AND service_date = @sdate
            `);

        if (existing.recordset.length > 0) {
            paymentId = existing.recordset[0].payment_id;
        } else {
            const ins = await new sql.Request(transaction)
                .input("req_id", sql.Int, srRow.request_id)
                .input("sdate", sql.Date, deliveryDateStr)
                .input("qty", sql.Decimal(10, 2), qty)
                .input("uprice", sql.Decimal(10, 2), attRate)
                .input("amt", sql.Decimal(10, 2), singleAmount)
                .query(`
                    INSERT INTO Payments (
                        request_id, payment_type, billing_period_start, service_date,
                        quantity, unit_price, amount, amount_paid, status, payment_method,
                        created_at, updated_at
                    )
                    OUTPUT INSERTED.payment_id
                    VALUES (
                        @req_id, 'Extra', NULL, @sdate,
                        @qty, @uprice, @amt, 0, 'Pending', 'Manual',
                        SYSDATETIME(), SYSDATETIME()
                    )
                `);
            paymentId = ins.recordset[0].payment_id;
        }
    } else if (paymentType === "OneTime") {
        const existing = await new sql.Request(transaction)
            .input("req_id", sql.Int, srRow.request_id)
            .query(`
                SELECT payment_id, status
                FROM Payments WITH (UPDLOCK, HOLDLOCK)
                WHERE request_id = @req_id AND payment_type = 'OneTime'
            `);

        if (existing.recordset.length > 0) {
            paymentId = existing.recordset[0].payment_id;
        } else {
            const ins = await new sql.Request(transaction)
                .input("req_id", sql.Int, srRow.request_id)
                .input("qty", sql.Decimal(10, 2), qty)
                .input("uprice", sql.Decimal(10, 2), attRate)
                .input("amt", sql.Decimal(10, 2), singleAmount)
                .query(`
                    INSERT INTO Payments (
                        request_id, payment_type, billing_period_start, service_date,
                        quantity, unit_price, amount, amount_paid, status, payment_method,
                        created_at, updated_at
                    )
                    OUTPUT INSERTED.payment_id
                    VALUES (
                        @req_id, 'OneTime', NULL, NULL,
                        @qty, @uprice, @amt, 0, 'Pending', 'Manual',
                        SYSDATETIME(), SYSDATETIME()
                    )
                `);
            paymentId = ins.recordset[0].payment_id;
        }
    } else {
        // Monthly: sum finalized attendances (Confirmed + Auto-confirmed) in this month
        const monthPrefix = deliveryDateStr.substring(0, 7);
        const periodStart = `${monthPrefix}-01`;

        const sumRes = await new sql.Request(transaction)
            .input("req_id", sql.Int, srRow.request_id)
            .input("month_like", sql.VarChar(20), `${monthPrefix}-%`)
            .query(`
                SELECT
                    SUM(billable_quantity) AS total_qty,
                    SUM(billable_quantity * unit_price) AS total_amt,
                    COUNT(*) AS delivery_count
                FROM DeliveryAttendances WITH (UPDLOCK, HOLDLOCK)
                WHERE request_id = @req_id
                  AND CONVERT(varchar(10), delivery_date, 120) LIKE @month_like
                  AND attendance_status IN (N'Confirmed', N'Auto-confirmed')
            `);

        const totalQty = parseFloat(sumRes.recordset[0]?.total_qty || 0);
        const totalAmt = Number(parseFloat(sumRes.recordset[0]?.total_amt || 0).toFixed(2));
        if (totalQty > 0) {
            const effectiveUnitPrice = Number((totalAmt / totalQty).toFixed(2));
            const existingRows = await new sql.Request(transaction)
                .input("req_id", sql.Int, srRow.request_id)
                .input("period", sql.Date, periodStart)
                .query(`
                    SELECT payment_id, status, quantity, amount, amount_paid
                    FROM Payments WITH (UPDLOCK, HOLDLOCK)
                    WHERE request_id = @req_id
                      AND payment_type = 'Monthly'
                      AND billing_period_start = @period
                    ORDER BY payment_id ASC
                `);

            const pendingRow = existingRows.recordset.find((p) => p.status === "Pending");
            const settledQty = existingRows.recordset
                .filter((p) => p.status === "Paid")
                .reduce((acc, p) => acc + (parseFloat(p.quantity) || 0), 0);
            const settledAmt = existingRows.recordset
                .filter((p) => p.status === "Paid")
                .reduce((acc, p) => acc + (parseFloat(p.amount) || 0), 0);

            const remQty = Number(Math.max(0, totalQty - settledQty).toFixed(2));
            const remAmt = Number(Math.max(0, totalAmt - settledAmt).toFixed(2));

            if (pendingRow) {
                const updatedQty = remQty > 0 ? remQty : totalQty;
                const updatedAmt = remQty > 0 ? remAmt : totalAmt;
                const updatedUnit = updatedQty > 0 ? Number((updatedAmt / updatedQty).toFixed(2)) : effectiveUnitPrice;
                await new sql.Request(transaction)
                    .input("pid", sql.Int, pendingRow.payment_id)
                    .input("qty", sql.Decimal(10, 2), updatedQty)
                    .input("uprice", sql.Decimal(10, 2), updatedUnit)
                    .input("amt", sql.Decimal(10, 2), updatedAmt)
                    .query(`
                        UPDATE Payments
                        SET quantity = @qty,
                            unit_price = @uprice,
                            amount = @amt,
                            updated_at = SYSDATETIME()
                        WHERE payment_id = @pid
                    `);
                paymentId = pendingRow.payment_id;
            } else if (existingRows.recordset.length === 0 || remQty > 0) {
                const insQty = existingRows.recordset.length === 0 ? totalQty : remQty;
                const insAmt = existingRows.recordset.length === 0 ? totalAmt : remAmt;
                const insUnit = insQty > 0 ? Number((insAmt / insQty).toFixed(2)) : effectiveUnitPrice;

                const ins = await new sql.Request(transaction)
                    .input("req_id", sql.Int, srRow.request_id)
                    .input("period", sql.Date, periodStart)
                    .input("qty", sql.Decimal(10, 2), insQty)
                    .input("uprice", sql.Decimal(10, 2), insUnit)
                    .input("amt", sql.Decimal(10, 2), insAmt)
                    .query(`
                        INSERT INTO Payments (
                            request_id, payment_type, billing_period_start, service_date,
                            quantity, unit_price, amount, amount_paid, status, payment_method,
                            created_at, updated_at
                        )
                        OUTPUT INSERTED.payment_id
                        VALUES (
                            @req_id, 'Monthly', @period, NULL,
                            @qty, @uprice, @amt, 0, 'Pending', 'Manual',
                            SYSDATETIME(), SYSDATETIME()
                        )
                    `);
                paymentId = ins.recordset[0].payment_id;
            } else {
                paymentId = existingRows.recordset[0].payment_id;
            }
        }
    }

    if (paymentId) {
        await new sql.Request(transaction)
            .input("pid", sql.Int, paymentId)
            .input("aid", sql.Int, att.attendance_id)
            .query(`
                UPDATE DeliveryAttendances
                SET payment_id = @pid,
                    updated_at = SYSUTCDATETIME()
                WHERE attendance_id = @aid
            `);
    }

    return paymentId;
}

/**
 * Step 1: Provider marks a scheduled service delivery as Complete -> moves to 'Awaiting Resident'
 * with a server-side 24-hour (or test-overridden) deadline and notifies Resident.
 * Does NOT count attendance or generate payments yet.
 */
async function markProviderCompleted(pool, { requestId, deliveryDate, providerUserId, reason = null, deadlineSeconds = DEFAULT_CONFIRMATION_TTL_SECONDS }) {
    await ensureAttendanceSchema(pool);

    const reqId = parseInt(requestId, 10);
    const provUserId = parseInt(providerUserId, 10);
    const dateStr = formatDateYmd(deliveryDate);
    const ttl = Math.max(1, parseInt(deadlineSeconds, 10) || DEFAULT_CONFIRMATION_TTL_SECONDS);

    if (!reqId || !provUserId || !dateStr || !/^\d{4}-\d{2}-\d{2}$/.test(dateStr)) {
        return { ok: false, statusCode: 400, message: "Valid request_id, provider_user_id, and YYYY-MM-DD delivery_date are required." };
    }

    const transaction = new sql.Transaction(pool);
    try {
        await transaction.begin();

        const reqResult = await new sql.Request(transaction)
            .input("request_id", sql.Int, reqId)
            .query(`
                SELECT
                    sr.request_id,
                    sr.resident_id,
                    sr.provider_id,
                    sr.sub_service_id,
                    sr.start_date,
                    sr.selected_days,
                    sr.service_price,
                    sr.price_unit,
                    sr.status AS request_status,
                    s.name AS subservice_name,
                    s.service_name AS parent_service_name,
                    s.unit AS subservice_unit,
                    sp.unit_price,
                    sp.user_id AS provider_user_id,
                    u_prov.user_name AS provider_name,
                    u_res.user_name AS resident_name
                FROM ServiceRequests sr WITH (UPDLOCK, HOLDLOCK)
                INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
                INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
                WHERE sr.request_id = @request_id
            `);

        if (reqResult.recordset.length === 0) {
            await transaction.rollback();
            return { ok: false, statusCode: 404, message: "Service request not found." };
        }

        const srRow = reqResult.recordset[0];
        const parsed = parseSelectedDaysSafe(srRow.selected_days);
        if (!parsed.visit_statuses || typeof parsed.visit_statuses !== "object") {
            parsed.visit_statuses = {};
        }

        const existingVisitEntry = parsed.visit_statuses[dateStr];
        const isAssigned = srRow.provider_user_id === provUserId;
        const isAltAssigned =
            existingVisitEntry &&
            (existingVisitEntry.actual_provider_id === provUserId ||
                existingVisitEntry.proposed_provider_id === provUserId ||
                existingVisitEntry.alternative_provider_id === provUserId);

        if (!isAssigned && !isAltAssigned) {
            await transaction.rollback();
            return { ok: false, statusCode: 403, message: "Unauthorized: you are not assigned to this service delivery." };
        }

        const lcState = parsed.subscription_lifecycle?.state;
        if ((lcState === "Paused" || lcState === "Ended") && !existingVisitEntry?.status) {
            await transaction.rollback();
            return {
                ok: false,
                statusCode: 400,
                message:
                    lcState === "Ended"
                        ? "Cannot mark delivery complete: subscription has ended."
                        : "Cannot mark delivery complete: subscription is paused.",
            };
        }

        const tpPauseRes = await new sql.Request(transaction)
            .input("req_id", sql.Int, reqId)
            .input("ddate", sql.Date, dateStr)
            .query(`
                IF OBJECT_ID('dbo.TemporaryServicePauses', 'U') IS NOT NULL
                    SELECT TOP 1 pause_id FROM dbo.TemporaryServicePauses
                    WHERE request_id = @req_id AND status = N'Active' AND @ddate BETWEEN from_date AND to_date
                ELSE
                    SELECT CAST(NULL AS INT) AS pause_id WHERE 1 = 0
            `);
        if ((existingVisitEntry && existingVisitEntry.status === "Paused") || tpPauseRes.recordset.length > 0) {
            await transaction.rollback();
            return {
                ok: false,
                statusCode: 400,
                message: "Cannot mark delivery complete: service is temporarily paused on this date.",
            };
        }

        // Check existing DeliveryAttendances row under lock
        const existingAttRes = await new sql.Request(transaction)
            .input("req_id", sql.Int, reqId)
            .input("ddate", sql.Date, dateStr)
            .query(`
                SELECT *, DATEDIFF(second, SYSUTCDATETIME(), confirmation_deadline) AS seconds_remaining
                FROM DeliveryAttendances WITH (UPDLOCK, HOLDLOCK)
                WHERE request_id = @req_id AND delivery_date = @ddate
            `);

        const serviceDisplay = srRow.subservice_name || srRow.parent_service_name || "Service";

        if (existingAttRes.recordset.length > 0) {
            const existingAtt = existingAttRes.recordset[0];
            if (existingAtt.attendance_status === ATTENDANCE_STATUSES.AWAITING_RESIDENT) {
                await transaction.commit();
                return {
                    ok: true,
                    idempotent: true,
                    statusCode: 200,
                    message: "Delivery already marked complete and awaiting resident confirmation.",
                    attendance: formatAttendanceRow(existingAtt),
                };
            }
            if (
                existingAtt.attendance_status === ATTENDANCE_STATUSES.CONFIRMED ||
                existingAtt.attendance_status === ATTENDANCE_STATUSES.AUTO_CONFIRMED ||
                existingAtt.attendance_status === ATTENDANCE_STATUSES.DISPUTED
            ) {
                await transaction.rollback();
                return {
                    ok: false,
                    statusCode: 409,
                    message: `Delivery attendance is already finalized as ${existingAtt.attendance_status}.`,
                    attendance: formatAttendanceRow(existingAtt),
                };
            }
        }

        const pricing = extractDeliveryQuantityAndRate(srRow, dateStr);
        const appNow = await getAppNow(pool);
        let savedRow;

        if (existingAttRes.recordset.length === 0) {
            const insRes = await new sql.Request(transaction)
                .input("req_id", sql.Int, reqId)
                .input("res_id", sql.Int, srRow.resident_id)
                .input("prov_uid", sql.Int, provUserId)
                .input("sub_id", sql.Int, srRow.sub_service_id)
                .input("svc_name", sql.NVarChar(100), serviceDisplay)
                .input("ddate", sql.Date, dateStr)
                .input("qty", sql.Decimal(10, 2), pricing.quantity)
                .input("uprice", sql.Decimal(10, 2), pricing.unitPrice)
                .input("punit", sql.NVarChar(30), pricing.priceUnit)
                .input("ttl", sql.Int, ttl)
                .input("app_now", sql.DateTime2, appNow)
                .query(`
                    INSERT INTO DeliveryAttendances (
                        request_id, resident_id, provider_user_id, sub_service_id, service_name,
                        delivery_date, billable_quantity, unit_price, price_unit,
                        attendance_status, provider_confirmed, provider_confirmed_at,
                        confirmation_deadline, updated_at
                    )
                    OUTPUT
                        INSERTED.*,
                        DATEDIFF(second, @app_now, INSERTED.confirmation_deadline) AS seconds_remaining
                    VALUES (
                        @req_id, @res_id, @prov_uid, @sub_id, @svc_name,
                        @ddate, @qty, @uprice, @punit,
                        N'Awaiting Resident', 1, SYSUTCDATETIME(),
                        DATEADD(second, @ttl, @app_now), SYSUTCDATETIME()
                    )
                `);
            savedRow = insRes.recordset[0];
        } else {
            const updRes = await new sql.Request(transaction)
                .input("aid", sql.Int, existingAttRes.recordset[0].attendance_id)
                .input("prov_uid", sql.Int, provUserId)
                .input("qty", sql.Decimal(10, 2), pricing.quantity)
                .input("uprice", sql.Decimal(10, 2), pricing.unitPrice)
                .input("ttl", sql.Int, ttl)
                .input("app_now", sql.DateTime2, appNow)
                .query(`
                    UPDATE DeliveryAttendances
                    SET provider_user_id = @prov_uid,
                        billable_quantity = @qty,
                        unit_price = @uprice,
                        attendance_status = N'Awaiting Resident',
                        provider_confirmed = 1,
                        provider_confirmed_at = SYSUTCDATETIME(),
                        confirmation_deadline = DATEADD(second, @ttl, @app_now),
                        updated_at = SYSUTCDATETIME()
                    OUTPUT
                        INSERTED.*,
                        DATEDIFF(second, @app_now, INSERTED.confirmation_deadline) AS seconds_remaining
                    WHERE attendance_id = @aid
                `);
            savedRow = updRes.recordset[0];
        }

        // Mirror status into ServiceRequests.selected_days.visit_statuses (compatible with existing screens)
        const confirmedAtIso = new Date(savedRow.provider_confirmed_at).toISOString();
        const deadlineIso = new Date(savedRow.confirmation_deadline).toISOString();
        parsed.visit_statuses[dateStr] = {
            ...(parsed.visit_statuses[dateStr] || {}),
            status: "Completed",
            attendance_status: ATTENDANCE_STATUSES.AWAITING_RESIDENT,
            provider_confirmed: true,
            provider_confirmed_at: confirmedAtIso,
            confirmation_deadline: deadlineIso,
            reason: reason || null,
            actual_provider_id: provUserId,
            updated_at: confirmedAtIso,
            completed_at: parsed.visit_statuses[dateStr]?.completed_at || confirmedAtIso,
        };

        await new sql.Request(transaction)
            .input("req_id", sql.Int, reqId)
            .input("sd", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
            .query("UPDATE ServiceRequests SET selected_days = @sd WHERE request_id = @req_id");

        // Notify Original Resident (and Alternate Recipient if a separate friend received it)
        const altCompInfo = resolveAlternateAssignmentForDate(
            parsed,
            dateStr,
            srRow.resident_id,
            srRow.provider_user_id
        );
        const compNotifTargets = new Set([srRow.resident_id]);
        if (altCompInfo.has_alternate_recipient && altCompInfo.alternate_recipient_user_id) {
            compNotifTargets.add(altCompInfo.alternate_recipient_user_id);
        }

        for (const targetUid of compNotifTargets) {
            await insertNotificationIfMissing(transaction, {
                userId: targetUid,
                senderUserId: provUserId,
                requestId: reqId,
                deliveryDate: dateStr,
                type: "ServiceCompleted",
                title: "Confirm Delivery Received",
                message: `${srRow.provider_name} marked ${serviceDisplay} (${pricing.quantity} ${pricing.priceUnit}) complete for ${dateStr}. Please confirm Delivered or Not Delivered within 24 hours.`,
            });
        }

        await transaction.commit();
        return {
            ok: true,
            statusCode: 200,
            message: "Delivery marked complete. Awaiting resident confirmation (24h window started).",
            attendance: formatAttendanceRow(savedRow),
        };
    } catch (error) {
        try { await transaction.rollback(); } catch (_) {}
        console.error("markProviderCompleted error:", error);
        return { ok: false, statusCode: 500, message: "Server error marking delivery complete.", error: error.message };
    }
}

/**
 * Step 2: Resident confirms 'Delivered' -> Confirmed & billable, OR 'Not Delivered' -> Disputed & non-billable.
 */
async function confirmResidentDelivery(pool, { requestId, deliveryDate, residentUserId, delivered, reason = null }) {
    await ensureAttendanceSchema(pool);
    // Process any already-expired confirmations first so a past-deadline delivery is strictly Auto-confirmed
    await processExpiredConfirmations(pool);

    const reqId = parseInt(requestId, 10);
    const resUserId = parseInt(residentUserId, 10);
    const dateStr = formatDateYmd(deliveryDate);

    if (!reqId || !resUserId || !dateStr || typeof delivered !== "boolean") {
        return { ok: false, statusCode: 400, message: "Valid request_id, resident_user_id, delivery_date, and boolean delivered are required." };
    }

    const transaction = new sql.Transaction(pool);
    try {
        await transaction.begin();

        const reqRes = await new sql.Request(transaction)
            .input("req_id", sql.Int, reqId)
            .query(`
                SELECT
                    sr.*,
                    s.name AS subservice_name,
                    s.service_name AS parent_service_name,
                    s.unit AS subservice_unit,
                    sp.unit_price,
                    sp.user_id AS provider_user_id,
                    u_res.user_name AS resident_name,
                    u_prov.user_name AS provider_name
                FROM ServiceRequests sr WITH (UPDLOCK, HOLDLOCK)
                INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
                INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
                WHERE sr.request_id = @req_id
            `);

        if (reqRes.recordset.length === 0) {
            await transaction.rollback();
            return { ok: false, statusCode: 404, message: "Service request not found." };
        }

        const srRow = reqRes.recordset[0];
        if (srRow.resident_id !== resUserId) {
            await transaction.rollback();
            return { ok: false, statusCode: 403, message: "Unauthorized: only the assigned resident can confirm this delivery." };
        }

        const attRes = await new sql.Request(transaction)
            .input("req_id", sql.Int, reqId)
            .input("ddate", sql.Date, dateStr)
            .query(`
                SELECT *, DATEDIFF(second, SYSUTCDATETIME(), confirmation_deadline) AS seconds_remaining
                FROM DeliveryAttendances WITH (UPDLOCK, HOLDLOCK)
                WHERE request_id = @req_id AND delivery_date = @ddate
            `);

        if (attRes.recordset.length === 0 || !attRes.recordset[0].provider_confirmed) {
            await transaction.rollback();
            return { ok: false, statusCode: 400, message: "Delivery cannot be confirmed before the provider marks it complete." };
        }

        const currentAtt = attRes.recordset[0];
        if (currentAtt.attendance_status !== ATTENDANCE_STATUSES.AWAITING_RESIDENT) {
            await transaction.rollback();
            return {
                ok: false,
                statusCode: 409,
                already_finalized: true,
                message: `Delivery confirmation is already finalized as ${currentAtt.attendance_status}.`,
                attendance: formatAttendanceRow(currentAtt),
            };
        }

        const targetStatus = delivered ? ATTENDANCE_STATUSES.CONFIRMED : ATTENDANCE_STATUSES.DISPUTED;
        const cleanReason = delivered ? null : ((reason || "").toString().trim() || "Resident reported Not Delivered");

        const updRes = await new sql.Request(transaction)
            .input("aid", sql.Int, currentAtt.attendance_id)
            .input("status", sql.NVarChar(30), targetStatus)
            .input("res_conf", sql.Bit, delivered ? 1 : 0)
            .input("reason", sql.NVarChar(500), cleanReason)
            .query(`
                UPDATE DeliveryAttendances
                SET attendance_status = @status,
                    resident_confirmed = @res_conf,
                    resident_confirmed_at = SYSUTCDATETIME(),
                    dispute_reason = @reason,
                    updated_at = SYSUTCDATETIME()
                OUTPUT INSERTED.*
                WHERE attendance_id = @aid
            `);
        const updatedAtt = updRes.recordset[0];

        // Mirror into ServiceRequests.selected_days.visit_statuses
        const parsed = parseSelectedDaysSafe(srRow.selected_days);
        if (!parsed.visit_statuses || typeof parsed.visit_statuses !== "object") {
            parsed.visit_statuses = {};
        }
        const confirmedIso = new Date(updatedAtt.resident_confirmed_at).toISOString();
        parsed.visit_statuses[dateStr] = {
            ...(parsed.visit_statuses[dateStr] || {}),
            status: delivered ? "Completed" : "Disputed",
            attendance_status: targetStatus,
            resident_confirmed: delivered,
            resident_confirmed_at: confirmedIso,
            dispute_reason: cleanReason,
            updated_at: confirmedIso,
        };

        await new sql.Request(transaction)
            .input("req_id", sql.Int, reqId)
            .input("sd", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
            .query("UPDATE ServiceRequests SET selected_days = @sd WHERE request_id = @req_id");

        let paymentId = null;
        if (delivered) {
            paymentId = await syncBillablePaymentInTransaction(transaction, srRow, dateStr);
        }

        const serviceDisplay = srRow.subservice_name || srRow.parent_service_name || "Service";
        const targetProviderId = currentAtt.provider_user_id || srRow.provider_user_id;

        if (delivered) {
            await insertNotificationIfMissing(transaction, {
                userId: targetProviderId,
                senderUserId: resUserId,
                requestId: reqId,
                deliveryDate: dateStr,
                type: "AttendanceConfirmed",
                title: "Delivery Confirmed by Resident",
                message: `${srRow.resident_name} confirmed ${serviceDisplay} delivery on ${dateStr} as Received.`,
            });
        } else {
            await insertNotificationIfMissing(transaction, {
                userId: targetProviderId,
                senderUserId: resUserId,
                requestId: reqId,
                deliveryDate: dateStr,
                type: "AttendanceDisputed",
                title: "Delivery Disputed (Not Delivered)",
                message: `${srRow.resident_name} reported ${serviceDisplay} on ${dateStr} as Not Delivered. Reason: ${cleanReason}`,
            });
        }

        await transaction.commit();

        const finalAtt = formatAttendanceRow({ ...updatedAtt, payment_id: paymentId });
        return {
            ok: true,
            statusCode: 200,
            message: delivered
                ? "Delivery confirmed as Received. Attendance and charge finalized."
                : "Delivery marked as Not Delivered (Disputed). No charge applied.",
            attendance: finalAtt,
            payment_id: paymentId,
        };
    } catch (error) {
        try { await transaction.rollback(); } catch (_) {}
        console.error("confirmResidentDelivery error:", error);
        return { ok: false, statusCode: 500, message: "Server error confirming delivery.", error: error.message };
    }
}

/**
 * 24-Hour Auto-Confirmation Scheduler Task:
 * Finds all Provider-confirmed deliveries still in 'Awaiting Resident' whose confirmation_deadline <= SYSUTCDATETIME().
 * Automatically marks them 'Auto-confirmed', generates/updates billable Payment records,
 * and notifies BOTH Resident and Provider without duplicates.
 */
async function processExpiredConfirmations(pool) {
    if (autoConfirmRunning) return [];
    autoConfirmRunning = true;
    const processed = [];

    try {
        await ensureAttendanceSchema(pool);
        const appNow = await getAppNow(pool);

        const expiredCandidates = await pool.request()
            .input("app_now", sql.DateTime2, appNow)
            .query(`
            SELECT attendance_id, request_id, CONVERT(varchar(10), delivery_date, 120) AS delivery_date
            FROM DeliveryAttendances
            WHERE attendance_status = N'Awaiting Resident'
              AND provider_confirmed = 1
              AND confirmation_deadline IS NOT NULL
              AND confirmation_deadline <= @app_now
            ORDER BY confirmation_deadline ASC
        `);

        for (const cand of expiredCandidates.recordset) {
            const tx = new sql.Transaction(pool);
            try {
                await tx.begin();

                const locked = await new sql.Request(tx)
                    .input("aid", sql.Int, cand.attendance_id)
                    .query(`
                        SELECT
                            da.attendance_id,
                            da.request_id,
                            da.resident_id,
                            da.provider_user_id,
                            da.sub_service_id,
                            da.service_name,
                            da.delivery_date,
                            da.billable_quantity,
                            da.unit_price,
                            da.price_unit,
                            da.attendance_status,
                            da.provider_confirmed,
                            da.confirmation_deadline,
                            sr.provider_id,
                            sr.selected_days,
                            sr.service_price,
                            s.name AS subservice_name,
                            s.service_name AS parent_service_name,
                            s.unit AS subservice_unit,
                            sp.unit_price AS sp_unit_price,
                            sp.user_id AS sp_provider_user_id,
                            u_res.user_name AS resident_name,
                            u_prov.user_name AS provider_name
                        FROM DeliveryAttendances da WITH (UPDLOCK, HOLDLOCK)
                        INNER JOIN ServiceRequests sr WITH (UPDLOCK, HOLDLOCK) ON da.request_id = sr.request_id
                        INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
                        INNER JOIN SubService s ON sr.sub_service_id = s.Id
                        INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
                        INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
                        WHERE da.attendance_id = @aid
                          AND da.attendance_status = N'Awaiting Resident'
                          AND da.provider_confirmed = 1
                          AND da.confirmation_deadline <= SYSUTCDATETIME()
                    `);

                if (locked.recordset.length === 0) {
                    await tx.rollback();
                    continue;
                }

                const row = locked.recordset[0];
                const dateStr = formatDateYmd(row.delivery_date);

                const upd = await new sql.Request(tx)
                    .input("aid", sql.Int, row.attendance_id)
                    .query(`
                        UPDATE DeliveryAttendances
                        SET attendance_status = N'Auto-confirmed',
                            auto_confirmed_at = SYSUTCDATETIME(),
                            updated_at = SYSUTCDATETIME()
                        OUTPUT INSERTED.*
                        WHERE attendance_id = @aid
                    `);
                const updatedAtt = upd.recordset[0];

                // Mirror to visit_statuses
                const parsed = parseSelectedDaysSafe(row.selected_days);
                if (!parsed.visit_statuses || typeof parsed.visit_statuses !== "object") {
                    parsed.visit_statuses = {};
                }
                const autoIso = new Date(updatedAtt.auto_confirmed_at).toISOString();
                parsed.visit_statuses[dateStr] = {
                    ...(parsed.visit_statuses[dateStr] || {}),
                    status: "Completed",
                    attendance_status: ATTENDANCE_STATUSES.AUTO_CONFIRMED,
                    auto_confirmed_at: autoIso,
                    updated_at: autoIso,
                };
                await new sql.Request(tx)
                    .input("req_id", sql.Int, row.request_id)
                    .input("sd", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
                    .query("UPDATE ServiceRequests SET selected_days = @sd WHERE request_id = @req_id");

                const srLike = {
                    request_id: row.request_id,
                    selected_days: JSON.stringify(parsed),
                    service_price: row.service_price,
                    unit_price: row.sp_unit_price,
                    price_unit: row.price_unit,
                    subservice_unit: row.subservice_unit,
                };
                const paymentId = await syncBillablePaymentInTransaction(tx, srLike, dateStr);

                const serviceDisplay = row.subservice_name || row.parent_service_name || "Service";
                const providerUserId = row.provider_user_id || row.sp_provider_user_id;

                // Notify Resident
                await insertNotificationIfMissing(tx, {
                    userId: row.resident_id,
                    senderUserId: providerUserId,
                    requestId: row.request_id,
                    deliveryDate: dateStr,
                    type: "AttendanceAutoConfirmed",
                    title: "Delivery Auto-Confirmed",
                    message: `${serviceDisplay} delivery on ${dateStr} was automatically confirmed as delivered after the 24-hour confirmation window.`,
                });

                // Notify Provider
                await insertNotificationIfMissing(tx, {
                    userId: providerUserId,
                    senderUserId: row.resident_id,
                    requestId: row.request_id,
                    deliveryDate: dateStr,
                    type: "AttendanceAutoConfirmed",
                    title: "Delivery Auto-Confirmed",
                    message: `${serviceDisplay} delivery for ${row.resident_name} on ${dateStr} was automatically confirmed after 24 hours.`,
                });

                await tx.commit();
                processed.push(formatAttendanceRow({ ...updatedAtt, payment_id: paymentId }));
            } catch (rowErr) {
                try { await tx.rollback(); } catch (_) {}
                console.error("processExpiredConfirmations row error:", rowErr);
            }
        }
    } catch (err) {
        console.error("processExpiredConfirmations error:", err);
    } finally {
        autoConfirmRunning = false;
    }

    return processed;
}

/**
 * Synchronizes all finalized (Confirmed / Auto-confirmed) DeliveryAttendances into Payments.
 */
async function syncAllFinalizedPayments(pool) {
    await ensureAttendanceSchema(pool);
    await processExpiredConfirmations(pool);

    const finalizedRes = await pool.request().query(`
        SELECT DISTINCT da.request_id, CONVERT(varchar(10), da.delivery_date, 120) AS delivery_date,
               sr.selected_days, sr.service_price, sr.price_unit,
               sp.unit_price, s.unit AS subservice_unit
        FROM DeliveryAttendances da
        INNER JOIN ServiceRequests sr ON da.request_id = sr.request_id
        INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
        INNER JOIN SubService s ON sr.sub_service_id = s.Id
        WHERE da.attendance_status IN (N'Confirmed', N'Auto-confirmed')
          AND UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE')
    `);

    for (const row of finalizedRes.recordset) {
        const tx = new sql.Transaction(pool);
        try {
            await tx.begin();
            await syncBillablePaymentInTransaction(tx, row, row.delivery_date);
            await tx.commit();
        } catch (err) {
            try { await tx.rollback(); } catch (_) {}
            console.error("syncAllFinalizedPayments row error:", err);
        }
    }
}

module.exports = {
    ATTENDANCE_STATUSES,
    DEFAULT_CONFIRMATION_TTL_SECONDS,
    getAppTodayDateString,
    getDayNameFromDate,
    formatDateYmd,
    parseSelectedDaysSafe,
    determinePaymentType,
    extractDeliveryQuantityAndRate,
    isDateScheduledForRequest,
    ensureAttendanceSchema,
    formatAttendanceRow,
    markProviderCompleted,
    confirmResidentDelivery,
    processExpiredConfirmations,
    syncBillablePaymentInTransaction,
    syncAllFinalizedPayments,
};
