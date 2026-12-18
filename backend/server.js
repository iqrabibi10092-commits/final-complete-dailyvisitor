const express = require("express");
const path = require("path");
const fs = require("fs");
const swaggerUi = require("swagger-ui-express");
const swaggerJsdoc = require("swagger-jsdoc");
const cors = require("cors");

// Adding the routes
const authRoutes = require("./routes/auth");
const providerRoutes = require("./routes/provider");
const residentServiceListRoutes = require("./routes/resident_service_list");
const residentMyServicesRoutes = require("./routes/resident_my_services");
const residentProviderSearchRoutes = require("./routes/resident_provider_search");
const residentServiceRequestRoutes = require("./routes/resident_service_request");
const providerRequestDecisionRoutes = require("./routes/provider_request_decision");
const notificationRoutes = require("./routes/notifications");
const providerVisitsRoutes = require("./routes/provider_visits");


const app = express();
const appSettingsRoutes = require("./routes/app_settings");
const { ensureAppSettingsSchema, getCachedClockSnapshot } = require("./utils/app_clock_service");
app.use(cors({
    exposedHeaders: ["x-app-datetime", "x-app-clock-version", "x-app-utc-ms"]
}));
app.use(express.json());
app.use(express.urlencoded({
    extended: true
}));
app.use((req, res, next) => {
    const snap = getCachedClockSnapshot();
    res.setHeader("x-app-datetime", snap.effective_app_datetime);
    res.setHeader("x-app-clock-version", String(snap.version));
    res.setHeader("x-app-utc-ms", String(snap.effective_app_utc_ms));
    next();
});

const uploadsDir = path.join(__dirname, "uploads");
fs.mkdirSync(uploadsDir, { recursive: true });
app.use("/uploads", express.static(uploadsDir));

app.use("/api/auth", authRoutes);
app.use("/api/provider", providerRoutes);
app.use("/api/provider/visits", providerVisitsRoutes);
app.use("/api/visits", providerVisitsRoutes);

// Resident routes (split by feature for easy maintenance)
app.use("/api/resident", residentServiceListRoutes);
app.use("/api/resident", residentMyServicesRoutes);
app.use("/api/resident", residentProviderSearchRoutes);
app.use("/api/resident", residentServiceRequestRoutes);
app.use("/api/resident", providerRequestDecisionRoutes);

// Notifications route (used by both Resident and Provider notification screens)
app.use("/api/notifications", notificationRoutes);

// Friend requests and alternative service discovery route
const friendRoutes = require("./routes/friends");
app.use("/api/friends", friendRoutes);

// Real place search and reverse geocoding route
const locationSearchRoutes = require("./routes/location_search");
app.use("/api/location", locationSearchRoutes);

// Payments route
const paymentRoutes = require("./routes/payments");
app.use("/api/payments", paymentRoutes);

// Dual-confirmation Attendance & 24-hour Auto-Confirmation routes
const { router: attendanceRoutes } = require("./routes/attendance");
const { processExpiredConfirmations, ensureAttendanceSchema } = require("./utils/attendance_service");
const { poolPromise } = require("./db");
app.use("/api/attendance", attendanceRoutes);

// Individual Subscription Termination / Pause / Mutual Approval route
const { router: subscriptionTerminationRoutes } = require("./routes/subscription_termination");
app.use("/api/subscriptions", subscriptionTerminationRoutes);

// Out of Station Temporary Service Pause / Early Resume route
const temporaryPauseRoutes = require("./routes/temporary_pause");
app.use("/api/pause", temporaryPauseRoutes);

// Central App Date & Time Settings route
app.use("/api/settings", appSettingsRoutes);

// Two-Way Delivery Ratings & Reputation route
const ratingsRoutes = require("./routes/ratings");
const { ensureRatingsSchema } = require("./utils/ratings_service");
app.use("/api/ratings", ratingsRoutes);

const PORT = 5000;


// Swagger
const swaggerOptions = {
    definition: {
        openapi: "3.0.0",

        info: {
            title: "Daily Visitor API",
            version: "1.0.0",
            description: "REST API for Daily Visitor Flutter App"
        },

        servers: [
            {
                url: `http://localhost:${PORT}`
            }
        ]
    },

    apis: [
        path.join(__dirname, "routes", "auth.js"),
        path.join(__dirname, "routes", "provider.js")
    ]
};

const swaggerSpec = swaggerJsdoc(swaggerOptions);
app.use(
    "/api-docs",
    swaggerUi.serve,
    swaggerUi.setup(swaggerSpec)
);

app.listen(PORT, () => {

    console.log("=================================");
    console.log("Daily Visitor Node.js API");
    console.log("=================================");

    console.log(`Server: http://localhost:${PORT}`);

    console.log(
        `Swagger: http://localhost:${PORT}/api-docs`
    );

    // Initialize DeliveryAttendances schema and start 24-hour auto-confirmation scheduler
    (async () => {
        try {
            const pool = await poolPromise;
            await ensureAppSettingsSchema(pool);
            await ensureAttendanceSchema(pool);
            await ensureRatingsSchema(pool);
            await processExpiredConfirmations(pool);
            setInterval(async () => {
                try {
                    const p = await poolPromise;
                    const updated = await processExpiredConfirmations(p);
                    if (updated.length > 0) {
                        console.log(`[AutoConfirm] Auto-confirmed ${updated.length} expired delivery(s).`);
                    }
                } catch (err) {
                    console.error("[AutoConfirm] Scheduler tick error:", err.message);
                }
            }, 30 * 1000);
        } catch (err) {
            console.error("[AttendanceInit] Failed initializing attendance schema:", err.message);
        }
    })();

});
