const { sql } = require("../db");

const ELIGIBLE_ATTENDANCE_STATUSES = new Set(["Confirmed", "Auto-confirmed"]);
const BLOCKED_REQUEST_STATUSES = new Set(["PENDING", "REJECTED", "CANCELLED", "CANCELED"]);

let ratingsSchemaPromise = null;

async function ensureRatingsSchema(pool) {
    if (ratingsSchemaPromise) return ratingsSchemaPromise;

    ratingsSchemaPromise = (async () => {
        await pool.request().query(`
            IF OBJECT_ID('dbo.DeliveryRatings', 'U') IS NULL
            BEGIN
                CREATE TABLE dbo.DeliveryRatings (
                    rating_id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
                    attendance_id INT NOT NULL,
                    request_id INT NOT NULL,
                    rater_user_id INT NOT NULL,
                    ratee_user_id INT NOT NULL,
                    rater_role NVARCHAR(20) NOT NULL,
                    stars TINYINT NOT NULL,
                    comment NVARCHAR(500) NULL,
                    created_at DATETIME2 NOT NULL CONSTRAINT DF_DeliveryRatings_CreatedAt DEFAULT SYSUTCDATETIME(),
                    updated_at DATETIME2 NOT NULL CONSTRAINT DF_DeliveryRatings_UpdatedAt DEFAULT SYSUTCDATETIME(),
                    CONSTRAINT CK_DeliveryRatings_Stars CHECK (stars BETWEEN 1 AND 5),
                    CONSTRAINT CK_DeliveryRatings_NotSelf CHECK (rater_user_id <> ratee_user_id),
                    CONSTRAINT CK_DeliveryRatings_Role CHECK (rater_role IN (N'RESIDENT', N'PROVIDER')),
                    CONSTRAINT UQ_DeliveryRatings_AttendanceRater UNIQUE (attendance_id, rater_user_id),
                    CONSTRAINT FK_DeliveryRatings_Attendance FOREIGN KEY (attendance_id) REFERENCES dbo.DeliveryAttendances(attendance_id),
                    CONSTRAINT FK_DeliveryRatings_Request FOREIGN KEY (request_id) REFERENCES dbo.ServiceRequests(request_id),
                    CONSTRAINT FK_DeliveryRatings_Rater FOREIGN KEY (rater_user_id) REFERENCES dbo.Users(user_id),
                    CONSTRAINT FK_DeliveryRatings_Ratee FOREIGN KEY (ratee_user_id) REFERENCES dbo.Users(user_id)
                );
            END

            IF NOT EXISTS (
                SELECT 1 FROM sys.indexes
                WHERE name = 'IX_DeliveryRatings_Ratee'
                  AND object_id = OBJECT_ID('dbo.DeliveryRatings')
            )
            BEGIN
                CREATE INDEX IX_DeliveryRatings_Ratee
                ON dbo.DeliveryRatings (ratee_user_id, created_at DESC);
            END

            IF OBJECT_ID('dbo.SubscriptionTerminationRequests', 'U') IS NOT NULL
               AND COL_LENGTH('dbo.SubscriptionTerminationRequests', 'comment') IS NULL
            BEGIN
                ALTER TABLE dbo.SubscriptionTerminationRequests
                ADD comment NVARCHAR(1000) NULL;
            END
        `);
    })().catch((err) => {
        ratingsSchemaPromise = null;
        throw err;
    });

    return ratingsSchemaPromise;
}

function normalizeOptionalComment(rawComment) {
    if (rawComment === undefined || rawComment === null) return null;
    const trimmed = rawComment.toString().trim();
    return trimmed.length > 0 ? trimmed : null;
}

function parseStars(rawStars) {
    const n = Number(rawStars);
    if (!Number.isInteger(n) || n < 1 || n > 5) return null;
    return n;
}

function formatRatingRow(row) {
    if (!row) return null;
    return {
        rating_id: row.rating_id,
        attendance_id: row.attendance_id,
        request_id: row.request_id,
        rater_user_id: row.rater_user_id,
        ratee_user_id: row.ratee_user_id,
        rater_role: row.rater_role,
        rater_name: row.rater_name || null,
        rater_image: row.rater_image || null,
        service_name: row.service_name || null,
        delivery_date: row.delivery_date
            ? (typeof row.delivery_date === "string"
                ? row.delivery_date.substring(0, 10)
                : new Date(row.delivery_date).toISOString().substring(0, 10))
            : null,
        stars: Number(row.stars),
        comment: row.comment || null,
        created_at: row.created_at ? new Date(row.created_at).toISOString() : null,
        updated_at: row.updated_at ? new Date(row.updated_at).toISOString() : null,
    };
}

async function submitRating(pool, { attendanceId, raterUserId, stars, comment }) {
    await ensureRatingsSchema(pool);

    const parsedStars = parseStars(stars);
    if (parsedStars === null) {
        return { ok: false, statusCode: 400, message: "Stars rating must be an integer between 1 and 5." };
    }

    const cleanComment = normalizeOptionalComment(comment);
    if (cleanComment && cleanComment.length > 500) {
        return { ok: false, statusCode: 400, message: "Comment cannot exceed 500 characters." };
    }

    const userRes = await pool.request()
        .input("uid", sql.Int, raterUserId)
        .query("SELECT TOP 1 user_id, role FROM Users WHERE user_id = @uid");

    if (userRes.recordset.length === 0) {
        return { ok: false, statusCode: 404, message: "Authenticated user not found." };
    }

    const attRes = await pool.request()
        .input("aid", sql.Int, attendanceId)
        .query(`
            SELECT
                da.attendance_id,
                da.request_id,
                da.resident_id,
                da.provider_user_id,
                da.service_name,
                CONVERT(varchar(10), da.delivery_date, 120) AS delivery_date,
                da.attendance_status,
                sr.status AS request_status
            FROM DeliveryAttendances da
            INNER JOIN ServiceRequests sr ON da.request_id = sr.request_id
            WHERE da.attendance_id = @aid
        `);

    if (attRes.recordset.length === 0) {
        return { ok: false, statusCode: 404, message: "Delivery attendance record not found." };
    }

    const att = attRes.recordset[0];
    const reqStatusUpper = (att.request_status || "").toString().trim().toUpperCase();
    if (BLOCKED_REQUEST_STATUSES.has(reqStatusUpper)) {
        return {
            ok: false,
            statusCode: 400,
            message: "Cannot rate a pending, rejected, or cancelled service request.",
        };
    }

    if (!ELIGIBLE_ATTENDANCE_STATUSES.has(att.attendance_status)) {
        return {
            ok: false,
            statusCode: 400,
            message: `Ratings are only allowed after delivery completion (Confirmed or Auto-confirmed). Current status: ${att.attendance_status}.`,
        };
    }

    let raterRole = null;
    let rateeUserId = null;
    if (Number(att.resident_id) === Number(raterUserId)) {
        raterRole = "RESIDENT";
        rateeUserId = Number(att.provider_user_id);
    } else if (Number(att.provider_user_id) === Number(raterUserId)) {
        raterRole = "PROVIDER";
        rateeUserId = Number(att.resident_id);
    } else {
        return {
            ok: false,
            statusCode: 403,
            message: "Unauthorized: You are not a participant in this delivery.",
        };
    }

    if (rateeUserId === Number(raterUserId)) {
        return { ok: false, statusCode: 400, message: "You cannot rate yourself." };
    }

    const dupRes = await pool.request()
        .input("aid", sql.Int, attendanceId)
        .input("rater", sql.Int, raterUserId)
        .query("SELECT TOP 1 * FROM DeliveryRatings WHERE attendance_id = @aid AND rater_user_id = @rater");

    if (dupRes.recordset.length > 0) {
        return {
            ok: false,
            statusCode: 409,
            message: "You have already rated this completed delivery. Please edit your existing rating instead.",
            rating: formatRatingRow(dupRes.recordset[0]),
        };
    }

    const insRes = await pool.request()
        .input("aid", sql.Int, attendanceId)
        .input("req_id", sql.Int, att.request_id)
        .input("rater", sql.Int, raterUserId)
        .input("ratee", sql.Int, rateeUserId)
        .input("role", sql.NVarChar(20), raterRole)
        .input("stars", sql.TinyInt, parsedStars)
        .input("comment", sql.NVarChar(500), cleanComment)
        .query(`
            INSERT INTO DeliveryRatings (
                attendance_id, request_id, rater_user_id, ratee_user_id, rater_role, stars, comment
            )
            OUTPUT INSERTED.*
            VALUES (@aid, @req_id, @rater, @ratee, @role, @stars, @comment)
        `);

    const saved = formatRatingRow({
        ...insRes.recordset[0],
        service_name: att.service_name,
        delivery_date: att.delivery_date,
    });

    const summary = await getUserReputation(pool, rateeUserId);
    return {
        ok: true,
        statusCode: 201,
        message: "Rating submitted successfully.",
        rating: saved,
        ratee_reputation: summary.ok ? summary.reputation : null,
    };
}

async function updateRating(pool, { ratingId, raterUserId, stars, comment }) {
    await ensureRatingsSchema(pool);

    const parsedStars = parseStars(stars);
    if (parsedStars === null) {
        return { ok: false, statusCode: 400, message: "Stars rating must be an integer between 1 and 5." };
    }

    const cleanComment = normalizeOptionalComment(comment);
    if (cleanComment && cleanComment.length > 500) {
        return { ok: false, statusCode: 400, message: "Comment cannot exceed 500 characters." };
    }

    const existingRes = await pool.request()
        .input("rid", sql.Int, ratingId)
        .query("SELECT TOP 1 * FROM DeliveryRatings WHERE rating_id = @rid");

    if (existingRes.recordset.length === 0) {
        return { ok: false, statusCode: 404, message: "Rating not found." };
    }

    const existing = existingRes.recordset[0];
    if (Number(existing.rater_user_id) !== Number(raterUserId)) {
        return {
            ok: false,
            statusCode: 403,
            message: "Unauthorized: You can only edit your own submitted rating.",
        };
    }

    const updRes = await pool.request()
        .input("rid", sql.Int, ratingId)
        .input("stars", sql.TinyInt, parsedStars)
        .input("comment", sql.NVarChar(500), cleanComment)
        .query(`
            UPDATE DeliveryRatings
            SET stars = @stars,
                comment = @comment,
                updated_at = SYSUTCDATETIME()
            OUTPUT INSERTED.*
            WHERE rating_id = @rid
        `);

    const updated = formatRatingRow(updRes.recordset[0]);
    const summary = await getUserReputation(pool, existing.ratee_user_id);

    return {
        ok: true,
        statusCode: 200,
        message: "Rating updated successfully.",
        rating: updated,
        ratee_reputation: summary.ok ? summary.reputation : null,
    };
}

async function getAttendanceRatings(pool, { attendanceId, viewerUserId }) {
    await ensureRatingsSchema(pool);

    const attRes = await pool.request()
        .input("aid", sql.Int, attendanceId)
        .query(`
            SELECT
                da.attendance_id,
                da.request_id,
                da.resident_id,
                da.provider_user_id,
                da.service_name,
                CONVERT(varchar(10), da.delivery_date, 120) AS delivery_date,
                da.attendance_status
            FROM DeliveryAttendances da
            WHERE da.attendance_id = @aid
        `);

    if (attRes.recordset.length === 0) {
        return { ok: false, statusCode: 404, message: "Attendance record not found." };
    }

    const att = attRes.recordset[0];
    if (
        viewerUserId &&
        Number(att.resident_id) !== Number(viewerUserId) &&
        Number(att.provider_user_id) !== Number(viewerUserId)
    ) {
        return { ok: false, statusCode: 403, message: "Unauthorized to view ratings for this attendance." };
    }

    const ratingsRes = await pool.request()
        .input("aid", sql.Int, attendanceId)
        .query(`
            SELECT
                dr.*,
                u.user_name AS rater_name,
                u.user_image AS rater_image
            FROM DeliveryRatings dr
            INNER JOIN Users u ON dr.rater_user_id = u.user_id
            WHERE dr.attendance_id = @aid
        `);

    const formatted = ratingsRes.recordset.map((r) => formatRatingRow({
        ...r,
        service_name: att.service_name,
        delivery_date: att.delivery_date,
    }));

    const residentRating = formatted.find((r) => r.rater_role === "RESIDENT") || null;
    const providerRating = formatted.find((r) => r.rater_role === "PROVIDER") || null;
    const myRating = viewerUserId
        ? (formatted.find((r) => Number(r.rater_user_id) === Number(viewerUserId)) || null)
        : null;

    return {
        ok: true,
        statusCode: 200,
        attendance_id: att.attendance_id,
        attendance_status: att.attendance_status,
        can_rate: ELIGIBLE_ATTENDANCE_STATUSES.has(att.attendance_status),
        resident_rating: residentRating,
        provider_rating: providerRating,
        my_rating: myRating,
    };
}

async function getUserReputation(pool, targetUserId) {
    await ensureRatingsSchema(pool);

    const userRes = await pool.request()
        .input("uid", sql.Int, targetUserId)
        .query("SELECT TOP 1 user_id, user_name, role, user_image FROM Users WHERE user_id = @uid");

    if (userRes.recordset.length === 0) {
        return { ok: false, statusCode: 404, message: "User not found." };
    }

    const targetUser = userRes.recordset[0];

    const aggRes = await pool.request()
        .input("uid", sql.Int, targetUserId)
        .query(`
            SELECT
                COUNT(*) AS total_ratings,
                ROUND(AVG(CAST(stars AS DECIMAL(4,2))), 1) AS average_rating,
                SUM(CASE WHEN stars = 5 THEN 1 ELSE 0 END) AS star_5,
                SUM(CASE WHEN stars = 4 THEN 1 ELSE 0 END) AS star_4,
                SUM(CASE WHEN stars = 3 THEN 1 ELSE 0 END) AS star_3,
                SUM(CASE WHEN stars = 2 THEN 1 ELSE 0 END) AS star_2,
                SUM(CASE WHEN stars = 1 THEN 1 ELSE 0 END) AS star_1
            FROM DeliveryRatings
            WHERE ratee_user_id = @uid
        `);

    const agg = aggRes.recordset[0] || {};
    const totalRatings = Number(agg.total_ratings || 0);
    const avgRating = totalRatings > 0 && agg.average_rating != null
        ? Number(agg.average_rating)
        : 0.0;

    const reviewsRes = await pool.request()
        .input("uid", sql.Int, targetUserId)
        .query(`
            SELECT
                dr.*,
                u.user_name AS rater_name,
                u.user_image AS rater_image,
                da.service_name,
                CONVERT(varchar(10), da.delivery_date, 120) AS delivery_date
            FROM DeliveryRatings dr
            INNER JOIN Users u ON dr.rater_user_id = u.user_id
            INNER JOIN DeliveryAttendances da ON dr.attendance_id = da.attendance_id
            WHERE dr.ratee_user_id = @uid
            ORDER BY dr.updated_at DESC, dr.rating_id DESC
        `);

    // Discontinuation feedback strictly separate (Approved terminations only)
    const termRes = await pool.request()
        .input("uid", sql.Int, targetUserId)
        .query(`
            SELECT
                t.termination_id,
                t.request_id,
                t.initiator_user_id,
                t.initiator_role,
                t.reason,
                t.comment,
                t.status,
                CONVERT(varchar(10), t.paused_from_date, 120) AS paused_from_date,
                t.created_at,
                t.responded_at,
                u_init.user_name AS initiator_name,
                u_init.user_image AS initiator_image,
                COALESCE(sub.name, sub.service_name, N'Service') AS service_name
            FROM SubscriptionTerminationRequests t
            INNER JOIN Users u_init ON t.initiator_user_id = u_init.user_id
            INNER JOIN ServiceRequests sr ON t.request_id = sr.request_id
            LEFT JOIN SubService sub ON sr.sub_service_id = sub.Id
            WHERE t.recipient_user_id = @uid
              AND t.status = N'Approved'
            ORDER BY t.responded_at DESC, t.created_at DESC
        `);

    return {
        ok: true,
        statusCode: 200,
        user: {
            user_id: targetUser.user_id,
            user_name: targetUser.user_name,
            role: targetUser.role,
            user_image: targetUser.user_image || null,
        },
        reputation: {
            average_rating: avgRating,
            total_ratings: totalRatings,
            distribution: {
                "5": Number(agg.star_5 || 0),
                "4": Number(agg.star_4 || 0),
                "3": Number(agg.star_3 || 0),
                "2": Number(agg.star_2 || 0),
                "1": Number(agg.star_1 || 0),
            },
        },
        reviews: reviewsRes.recordset.map(formatRatingRow),
        discontinuation_feedback: termRes.recordset.map((t) => ({
            termination_id: t.termination_id,
            request_id: t.request_id,
            initiator_user_id: t.initiator_user_id,
            initiator_role: t.initiator_role,
            initiator_name: t.initiator_name,
            initiator_image: t.initiator_image || null,
            service_name: t.service_name,
            reason: t.reason,
            comment: t.comment || null,
            status: t.status,
            paused_from_date: t.paused_from_date,
            created_at: t.created_at ? new Date(t.created_at).toISOString() : null,
            responded_at: t.responded_at ? new Date(t.responded_at).toISOString() : null,
        })),
    };
}

module.exports = {
    ELIGIBLE_ATTENDANCE_STATUSES,
    ensureRatingsSchema,
    submitRating,
    updateRating,
    getAttendanceRatings,
    getUserReputation,
    formatRatingRow,
};
