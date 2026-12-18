const path = require("path");
const sql = require("mssql");
require("dotenv").config({ path: path.join(__dirname, ".env") });

// Database settings
const config = {
    user: process.env.DB_USER,
    password: process.env.DB_PASSWORD,
    server: process.env.DB_SERVER,
    database: process.env.DB_DATABASE,

    options: {
        encrypt: false,
        trustServerCertificate: true
    }
};

// Connect to SQL Server
const poolPromise = sql.connect(config)
    .then(pool => {
        console.log("SQL Server connected successfully!");
        return pool;
    })
    .catch(error => {
        console.log("Database connection failed:");
        console.log(error.message);
    });

module.exports = {
    sql,
    poolPromise
};
