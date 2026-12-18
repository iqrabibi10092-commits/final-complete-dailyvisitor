const express = require("express");
const { sql, poolPromise } = require("../db");

const router = express.Router();

// ============================================================
// API 1: GET RESIDENT SERVICE CATALOG
// ============================================================
// URL: GET /api/resident/catalog
// Calling Screen: resident_add_service.dart (ResidentAddService)
// Purpose: Fetches all available services and subservice options from
// the SubService table so the Resident can select a service category (Milkman,
// Garbage Collector, Newspaper) and its specific item (e.g. Milk, Bags, Daily News).
// Database Tables: SubService (Read)
const getResidentServiceCatalogHandler = async (req, res) => {
    try {
        // Step 1: Connect to the existing SQL Server pool
        const pool = await poolPromise;

        // Step 2: Query the SubService table to retrieve active subservice items
        // We alias 'Id' as 'id' so Flutter can easily read item['id']
        const result = await pool.request().query(`
            SELECT
                Id AS id,
                name,
                service_name,
                unit
            FROM SubService
            ORDER BY
                service_name,
                CASE
                    WHEN LOWER(name) = 'milk' THEN 0
                    ELSE 1
                END,
                name
        `);

        // Step 3: Return the list of services in a clear JSON structure
        return res.status(200).json({
            success: true,
            message: "Service catalog retrieved successfully",
            services: result.recordset
        });

    } catch (error) {
        // Log the error to console and return HTTP 500 status
        console.error("Error fetching service catalog:", error.message);
        return res.status(500).json({
            success: false,
            message: "Server error while fetching service catalog",
            error: error.message
        });
    }
};

// Register route
router.get("/catalog", getResidentServiceCatalogHandler);

module.exports = router;
