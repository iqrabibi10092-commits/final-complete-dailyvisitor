const { sql } = require("../db");

const APP_TIMEZONE = "Asia/Karachi";
const PKT_OFFSET_MS = 5 * 60 * 60 * 1000;

let _cachedState = null;
let _schemaReady = false;
let _schemaPromise = null;

function toPktIsoString(utcMs) {
    const pkt = new Date(utcMs + PKT_OFFSET_MS);
    const y = pkt.getUTCFullYear();
    const m = String(pkt.getUTCMonth() + 1).padStart(2, "0");
    const d = String(pkt.getUTCDate()).padStart(2, "0");
    const hh = String(pkt.getUTCHours()).padStart(2, "0");
    const mm = String(pkt.getUTCMinutes()).padStart(2, "0");
    const ss = String(pkt.getUTCSeconds()).padStart(2, "0");
    return `${y}-${m}-${d}T${hh}:${mm}:${ss}+05:00`;
}

function toPktDateString(utcMs) {
    const pkt = new Date(utcMs + PKT_OFFSET_MS);
    const y = pkt.getUTCFullYear();
    const m = String(pkt.getUTCMonth() + 1).padStart(2, "0");
    const d = String(pkt.getUTCDate()).padStart(2, "0");
    return `${y}-${m}-${d}`;
}

function toPktTimeString(utcMs) {
    const pkt = new Date(utcMs + PKT_OFFSET_MS);
    const hh = String(pkt.getUTCHours()).padStart(2, "0");
    const mm = String(pkt.getUTCMinutes()).padStart(2, "0");
    return `${hh}:${mm}`;
}

/**
 * Parses an incoming date/time string or { date, time } into a UTC epoch ms
 * interpreting naive strings (without timezone offset) as Asia/Karachi (UTC+5).
 */
function parseAppDateTimeToUtcMs(input) {
    if (input instanceof Date) {
        return Number.isNaN(input.getTime()) ? null : input.getTime();
    }
    if (typeof input === "number" && Number.isFinite(input)) {
        return input;
    }
    if (typeof input !== "string") return null;
    const raw = input.trim();
    if (!raw) return null;

    // If explicit timezone offset or Z is present, parse directly
    if (/[zZ]$|[+-]\d{2}:?\d{2}$/.test(raw)) {
        const dt = new Date(raw);
        return Number.isNaN(dt.getTime()) ? null : dt.getTime();
    }

    // Match YYYY-MM-DD or YYYY-MM-DDTHH:mm(:ss) or YYYY-MM-DD HH:mm(:ss)
    const m = raw.match(
        /^(\d{4})-(\d{2})-(\d{2})(?:[T\s](\d{2}):(\d{2})(?::(\d{2}))?)?$/
    );
    if (!m) {
        const dt = new Date(raw);
        return Number.isNaN(dt.getTime()) ? null : dt.getTime();
    }
    const year = parseInt(m[1], 10);
    const month = parseInt(m[2], 10);
    const day = parseInt(m[3], 10);
    const hour = m[4] !== undefined ? parseInt(m[4], 10) : 0;
    const minute = m[5] !== undefined ? parseInt(m[5], 10) : 0;
    const second = m[6] !== undefined ? parseInt(m[6], 10) : 0;

    if (
        month < 1 || month > 12 ||
        day < 1 || day > 31 ||
        hour < 0 || hour > 23 ||
        minute < 0 || minute > 59 ||
        second < 0 || second > 59
    ) {
        return null;
    }

    const utcFromPktFields = Date.UTC(year, month - 1, day, hour, minute, second);
    const check = new Date(utcFromPktFields);
    if (
        check.getUTCFullYear() !== year ||
        check.getUTCMonth() !== month - 1 ||
        check.getUTCDate() !== day
    ) {
        return null;
    }
    // Convert Asia/Karachi wall-clock time to UTC ms
    return utcFromPktFields - PKT_OFFSET_MS;
}

function normalizeRowToState(row) {
    const refUtcMs = new Date(row.reference_app_datetime_utc).getTime();
    const serverUpdatedUtcMs = new Date(row.server_updated_at_utc).getTime();
    return {
        settingId: row.setting_id || 1,
        referenceAppUtcMs: refUtcMs,
        serverUpdatedAtUtcMs: serverUpdatedUtcMs,
        timezone: row.timezone || APP_TIMEZONE,
        version: Number(row.version || 1),
        updatedByUserId: row.updated_by_user_id != null ? Number(row.updated_by_user_id) : null,
        updatedByRole: row.updated_by_role || null,
        updatedAtIso: row.updated_at ? new Date(row.updated_at).toISOString() : null,
    };
}

function computeEffectiveSnapshot(state) {
    const serverNowUtcMs = Date.now();
    const activeState = state || {
        settingId: 1,
        referenceAppUtcMs: serverNowUtcMs,
        serverUpdatedAtUtcMs: serverNowUtcMs,
        timezone: APP_TIMEZONE,
        version: 0,
        updatedByUserId: null,
        updatedByRole: null,
        updatedAtIso: new Date(serverNowUtcMs).toISOString(),
    };

    const elapsedMs = Math.max(0, serverNowUtcMs - activeState.serverUpdatedAtUtcMs);
    const effectiveAppUtcMs = activeState.referenceAppUtcMs + elapsedMs;

    return {
        setting_id: activeState.settingId,
        timezone: activeState.timezone,
        version: activeState.version,
        reference_app_utc_ms: activeState.referenceAppUtcMs,
        reference_app_datetime: toPktIsoString(activeState.referenceAppUtcMs),
        server_updated_at_utc_ms: activeState.serverUpdatedAtUtcMs,
        server_now_utc_ms: serverNowUtcMs,
        effective_app_utc_ms: effectiveAppUtcMs,
        effective_app_datetime: toPktIsoString(effectiveAppUtcMs),
        app_date: toPktDateString(effectiveAppUtcMs),
        app_time: toPktTimeString(effectiveAppUtcMs),
        updated_by_user_id: activeState.updatedByUserId,
        updated_by_role: activeState.updatedByRole,
        updated_at: activeState.updatedAtIso,
    };
}

async function ensureAppSettingsSchema(pool) {
    if (_schemaReady) return;
    if (_schemaPromise) return _schemaPromise;

    _schemaPromise = (async () => {
        try {
            await pool.request().query(`
                IF OBJECT_ID('dbo.AppSettings', 'U') IS NULL
                BEGIN
                    CREATE TABLE dbo.AppSettings (
                        setting_id INT NOT NULL PRIMARY KEY,
                        reference_app_datetime_utc DATETIME2 NOT NULL,
                        server_updated_at_utc DATETIME2 NOT NULL,
                        timezone NVARCHAR(64) NOT NULL CONSTRAINT DF_AppSettings_Timezone DEFAULT 'Asia/Karachi',
                        version BIGINT NOT NULL CONSTRAINT DF_AppSettings_Version DEFAULT 1,
                        updated_by_user_id INT NULL,
                        updated_by_role NVARCHAR(20) NULL,
                        updated_at DATETIME2 NOT NULL CONSTRAINT DF_AppSettings_UpdatedAt DEFAULT CURRENT_TIMESTAMP,
                        CONSTRAINT CK_AppSettings_SingleRow CHECK (setting_id = 1)
                    );
                END
            `);

            const existing = await pool.request().query(`
                SELECT TOP 1
                    setting_id,
                    reference_app_datetime_utc,
                    server_updated_at_utc,
                    timezone,
                    version,
                    updated_by_user_id,
                    updated_by_role,
                    updated_at
                FROM dbo.AppSettings
                WHERE setting_id = 1
            `);

            if (existing.recordset.length === 0) {
                const nowUtc = new Date();
                const inserted = await pool.request()
                    .input("ref_utc", sql.DateTime2, nowUtc)
                    .input("srv_utc", sql.DateTime2, nowUtc)
                    .input("tz", sql.NVarChar(64), APP_TIMEZONE)
                    .query(`
                        INSERT INTO dbo.AppSettings (
                            setting_id,
                            reference_app_datetime_utc,
                            server_updated_at_utc,
                            timezone,
                            version,
                            updated_by_user_id,
                            updated_by_role,
                            updated_at
                        )
                        OUTPUT INSERTED.*
                        VALUES (1, @ref_utc, @srv_utc, @tz, 1, NULL, 'SYSTEM', CURRENT_TIMESTAMP)
                    `);
                if (inserted.recordset.length > 0) {
                    _cachedState = normalizeRowToState(inserted.recordset[0]);
                }
            } else {
                _cachedState = normalizeRowToState(existing.recordset[0]);
            }

            _schemaReady = true;
        } finally {
            _schemaPromise = null;
        }
    })();

    return _schemaPromise;
}

async function getAppClockSnapshot(pool = null) {
    if (!_cachedState && pool) {
        await ensureAppSettingsSchema(pool);
    }
    if (pool && !_cachedState) {
        const res = await pool.request().query(`
            SELECT TOP 1
                setting_id,
                reference_app_datetime_utc,
                server_updated_at_utc,
                timezone,
                version,
                updated_by_user_id,
                updated_by_role,
                updated_at
            FROM dbo.AppSettings
            WHERE setting_id = 1
        `);
        if (res.recordset.length > 0) {
            _cachedState = normalizeRowToState(res.recordset[0]);
        }
    }
    return computeEffectiveSnapshot(_cachedState);
}

function getCachedClockSnapshot() {
    return computeEffectiveSnapshot(_cachedState);
}

async function getAppNow(pool = null) {
    const snap = await getAppClockSnapshot(pool);
    return new Date(snap.effective_app_utc_ms);
}

async function getAppTodayDateString(pool = null) {
    const snap = await getAppClockSnapshot(pool);
    return snap.app_date;
}

async function getAppTimeString(pool = null) {
    const snap = await getAppClockSnapshot(pool);
    return snap.app_time;
}

async function updateAppDateTime(pool, { targetUtcMs, userId = null, role = null }) {
    await ensureAppSettingsSchema(pool);
    const serverNow = new Date();
    const refDate = new Date(targetUtcMs);

    const result = await pool.request()
        .input("ref_utc", sql.DateTime2, refDate)
        .input("srv_utc", sql.DateTime2, serverNow)
        .input("tz", sql.NVarChar(64), APP_TIMEZONE)
        .input("uid", sql.Int, userId != null ? userId : null)
        .input("urole", sql.NVarChar(20), role ? role.toString().toUpperCase().trim() : null)
        .query(`
            UPDATE dbo.AppSettings
            SET
                reference_app_datetime_utc = @ref_utc,
                server_updated_at_utc = @srv_utc,
                timezone = @tz,
                version = version + 1,
                updated_by_user_id = @uid,
                updated_by_role = @urole,
                updated_at = CURRENT_TIMESTAMP
            OUTPUT INSERTED.*
            WHERE setting_id = 1
        `);

    if (result.recordset.length > 0) {
        _cachedState = normalizeRowToState(result.recordset[0]);
    }
    return computeEffectiveSnapshot(_cachedState);
}

module.exports = {
    APP_TIMEZONE,
    PKT_OFFSET_MS,
    toPktIsoString,
    toPktDateString,
    toPktTimeString,
    parseAppDateTimeToUtcMs,
    ensureAppSettingsSchema,
    getAppClockSnapshot,
    getCachedClockSnapshot,
    getAppNow,
    getAppTodayDateString,
    getAppTimeString,
    updateAppDateTime,
};
