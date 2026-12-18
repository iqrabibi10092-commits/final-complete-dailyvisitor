const assert = require("assert");
const {
    NEAR_RADIUS_METERS,
    EXIT_RADIUS_METERS,
    calculateDistanceMeters,
    getPakistanDateString,
    getPakistanTimeString,
    getDayNameFromDateString,
    evaluateProximityAndNotify
} = require("./utils/proximity_helper");

/**
 * Computes destination lat/lon `distanceMeters` north of (lat, lon)
 */
function offsetNorthMeters(lat, lon, distanceMeters) {
    const earthRadius = 6371000;
    const dLat = (distanceMeters / earthRadius) * (180 / Math.PI);
    return {
        latitude: parseFloat((lat + dLat).toFixed(7)),
        longitude: lon
    };
}

/**
 * In-memory mock SQL pool simulating SQL Server queries used by evaluateProximityAndNotify
 */
function createMockPool({
    providerUserId = 10,
    providerSpIds = [100],
    offeredShiftsBySp = new Map(),
    serviceRequests = [],
    outOfStation = [],
    garbageSkips = [],
    geofenceStates = [],
    notifications = []
}) {
    let nextNotifId = 1;

    function buildRequest() {
        const params = {};
        return {
            input(name, _type, val) {
                params[name] = val;
                return this;
            },
            async query(sqlText) {
                const q = sqlText.trim();

                if (q.includes("FROM ServiceProviders") && q.includes("WHERE user_id = @provider_user_id")) {
                    return {
                        recordset: providerSpIds.map((id) => ({ provider_id: id }))
                    };
                }

                if (q.includes("FROM ServiceProviderDetail spd")) {
                    const rows = [];
                    for (const [spId, dayMap] of offeredShiftsBySp.entries()) {
                        for (const [dayTitle, shifts] of dayMap.entries()) {
                            for (const sh of shifts) {
                                rows.push({
                                    provider_id: spId,
                                    day_title: dayTitle,
                                    shift_id: sh.shift_id || 1,
                                    title: sh.title,
                                    from_time: sh.from_time,
                                    to_time: sh.to_time
                                });
                            }
                        }
                    }
                    return { recordset: rows };
                }

                if (q.includes("FROM ServiceRequests sr")) {
                    const matched = serviceRequests.filter(
                        (r) => ["ACCEPTED", "IN PROGRESS"].includes((r.status || "").toUpperCase())
                    );
                    return { recordset: matched };
                }

                if (q.includes("FROM ResidentOutOfStation")) {
                    const found = outOfStation.filter(
                        (o) =>
                            o.resident_id === params.resident_id &&
                            params.target_date >= o.start_date &&
                            params.target_date <= o.end_date
                    );
                    return { recordset: found };
                }

                if (q.includes("FROM ResidentGarbageSkipRequests")) {
                    const found = garbageSkips.filter(
                        (g) =>
                            g.resident_id === params.resident_id &&
                            g.service_request_id === params.request_id &&
                            g.service_date === params.target_date
                    );
                    return { recordset: found };
                }

                if (q.includes("SELECT is_inside, last_distance_meters, last_transition_time") && q.includes("FROM ProviderGeofenceState")) {
                    const found = geofenceStates.filter(
                        (s) =>
                            s.provider_user_id === params.provider_user_id &&
                            s.resident_user_id === params.resident_id &&
                            s.request_id === params.request_id &&
                            s.service_date === params.pakistan_date
                    );
                    return { recordset: found };
                }

                if (q.includes("MERGE ProviderGeofenceState")) {
                    const idx = geofenceStates.findIndex(
                        (s) =>
                            s.provider_user_id === params.provider_user_id &&
                            s.resident_user_id === params.resident_id &&
                            s.request_id === params.request_id &&
                            s.service_date === params.pakistan_date
                    );
                    if (idx >= 0) {
                        geofenceStates[idx].is_inside = 1;
                        geofenceStates[idx].last_distance_meters = params.dist_meters;
                    } else {
                        geofenceStates.push({
                            provider_user_id: params.provider_user_id,
                            resident_user_id: params.resident_id,
                            request_id: params.request_id,
                            service_date: params.pakistan_date,
                            is_inside: 1,
                            last_distance_meters: params.dist_meters,
                            last_transition_time: new Date()
                        });
                    }
                    return { recordset: [] };
                }

                if (q.includes("UPDATE ProviderGeofenceState")) {
                    const idx = geofenceStates.findIndex(
                        (s) =>
                            s.provider_user_id === params.provider_user_id &&
                            s.resident_user_id === params.resident_id &&
                            s.request_id === params.request_id &&
                            s.service_date === params.pakistan_date
                    );
                    if (idx >= 0) {
                        if (q.includes("is_inside = 0")) geofenceStates[idx].is_inside = 0;
                        geofenceStates[idx].last_distance_meters = params.dist_meters;
                    }
                    return { recordset: [] };
                }

                if (q.includes("INSERT INTO ProviderGeofenceState")) {
                    geofenceStates.push({
                        provider_user_id: params.provider_user_id,
                        resident_user_id: params.resident_id,
                        request_id: params.request_id,
                        service_date: params.pakistan_date,
                        is_inside: 0,
                        last_distance_meters: params.dist_meters
                    });
                    return { recordset: [] };
                }

                if (q.includes("FROM Notifications") && q.includes("SELECT TOP 1 notification_id")) {
                    const wantsNear = q.includes("IN ('ProviderNear', 'ServiceNear')");
                    const found = notifications.filter((n) => {
                        const typeMatch = wantsNear
                            ? (n.notification_type === "ProviderNear" || n.notification_type === "ServiceNear")
                            : n.notification_type === params.notification_type;
                        return (
                            n.user_id === params.user_id &&
                            n.sender_user_id === params.sender_user_id &&
                            n.request_id === params.request_id &&
                            n.service_date === params.service_date &&
                            typeMatch
                        );
                    });
                    return { recordset: found };
                }

                if (q.includes("INSERT INTO Notifications")) {
                    notifications.push({
                        notification_id: nextNotifId++,
                        user_id: params.user_id,
                        request_id: params.request_id,
                        notification_type: params.notification_type,
                        title: params.title,
                        message: params.message,
                        is_read: params.is_read,
                        service_date: params.service_date,
                        sender_user_id: params.sender_user_id
                    });
                    return { recordset: [] };
                }

                throw new Error("Unhandled mock SQL query: " + q);
            }
        };
    }

    return {
        request: buildRequest,
        notifications,
        geofenceStates
    };
}

async function runTests() {
    const dummySql = { Int: "Int", Date: "Date", NVarChar: () => "NVarChar", Bit: "Bit" };
    const baseLat = 33.6844;
    const baseLon = 73.0479;

    // 2026-12-04 in Asia/Karachi (UTC+5):
    // 07:30 PKT = 02:30 UTC on 2026-12-04 (Friday)
    const morningNow = new Date("2026-12-04T02:30:00Z");
    const eveningNow = new Date("2026-12-04T14:00:00Z"); // 19:00 PKT Friday
    const nextFridayMorning = new Date("2026-12-11T02:30:00Z"); // 07:30 PKT next Friday

    assert.strictEqual(getPakistanDateString(morningNow), "2026-12-04");
    assert.strictEqual(getPakistanTimeString(morningNow), "07:30");
    assert.strictEqual(getDayNameFromDateString("2026-12-04"), "Friday");
    assert.strictEqual(NEAR_RADIUS_METERS, 500);
    assert.strictEqual(EXIT_RADIUS_METERS, 530);

    const offeredShifts = new Map([
        [
            100,
            new Map([
                [
                    "Friday",
                    [
                        { shift_id: 1, title: "Morning", from_time: "06:00", to_time: "10:00" },
                        { shift_id: 2, title: "Evening", from_time: "18:00", to_time: "22:00" }
                    ]
                ]
            ])
        ]
    ]);

    // 1. Distance test: 700m -> NO notification; 500m & 250m -> notified with exact meters
    {
        const p700 = offsetNorthMeters(baseLat, baseLon, 700);
        const p495 = offsetNorthMeters(baseLat, baseLon, 495);
        const p250 = offsetNorthMeters(baseLat, baseLon, 250);

        const pool = createMockPool({
            offeredShiftsBySp: offeredShifts,
            serviceRequests: [
                {
                    request_id: 1,
                    resident_id: 201,
                    sr_provider_id: 100,
                    resolved_sp_provider_id: 100,
                    provider_user_id: 10,
                    status: "Accepted",
                    start_date: "2026-11-01",
                    from_time: "06:00",
                    to_time: "10:00",
                    resident_name: "Ali",
                    provider_name: "Bilal Milkman",
                    service_name: "Milk",
                    res_latitude: baseLat,
                    res_longitude: baseLon,
                    selected_days: JSON.stringify({
                        days: [{ day_title: "Friday", shifts: [{ title: "Morning" }] }]
                    })
                }
            ]
        });

        await evaluateProximityAndNotify({
            pool,
            sql: dummySql,
            providerUserId: 10,
            lat: p700.latitude,
            lon: p700.longitude,
            trackGeofenceState: true,
            now: morningNow
        });
        assert.strictEqual(pool.notifications.length, 0, "700m must NOT trigger notification");

        await evaluateProximityAndNotify({
            pool,
            sql: dummySql,
            providerUserId: 10,
            lat: p495.latitude,
            lon: p495.longitude,
            trackGeofenceState: true,
            now: morningNow
        });
        assert.strictEqual(pool.notifications.length, 1, "<=500m MUST trigger Service Is Near");
        assert.strictEqual(pool.notifications[0].title, "Service Is Near");
        assert.ok(pool.notifications[0].message.includes("Your service provider is near your location."));
        const expectedDist495 = calculateDistanceMeters(p495.latitude, p495.longitude, baseLat, baseLon);
        assert.ok(pool.notifications[0].message.includes(`${expectedDist495} meters away`));

        // Separate fresh resident at 250m
        const pool250 = createMockPool({
            offeredShiftsBySp: offeredShifts,
            serviceRequests: [
                {
                    request_id: 2,
                    resident_id: 202,
                    sr_provider_id: 100,
                    resolved_sp_provider_id: 100,
                    provider_user_id: 10,
                    status: "Accepted",
                    start_date: "2026-11-01",
                    resident_name: "Sara",
                    provider_name: "Bilal Milkman",
                    service_name: "Milk",
                    res_latitude: baseLat,
                    res_longitude: baseLon,
                    selected_days: JSON.stringify({
                        days: [{ day_title: "Friday", shifts: [{ title: "Morning" }] }]
                    })
                }
            ]
        });
        await evaluateProximityAndNotify({
            pool: pool250,
            sql: dummySql,
            providerUserId: 10,
            lat: p250.latitude,
            lon: p250.longitude,
            trackGeofenceState: false, // manual I Am Here flow
            now: morningNow
        });
        assert.strictEqual(pool250.notifications.length, 1, "I Am Here at 250m MUST trigger Service Is Near");
        const expectedDist250 = calculateDistanceMeters(p250.latitude, p250.longitude, baseLat, baseLon);
        assert.ok(pool250.notifications[0].message.includes(`${expectedDist250} meters away`));
    }

    // 2. Multiple customers in same area + Shift/Day/Completed/Unable filtering
    {
        const resAliCoord = offsetNorthMeters(baseLat, baseLon, 200);
        const resAhmedCoord = offsetNorthMeters(baseLat, baseLon, 350);
        const resSaraCoord = offsetNorthMeters(baseLat, baseLon, 450);
        const resWrongDayCoord = offsetNorthMeters(baseLat, baseLon, 100);
        const resCompletedCoord = offsetNorthMeters(baseLat, baseLon, 120);
        const resPausedCoord = offsetNorthMeters(baseLat, baseLon, 150);

        const pool = createMockPool({
            offeredShiftsBySp: offeredShifts,
            serviceRequests: [
                {
                    request_id: 11,
                    resident_id: 301,
                    sr_provider_id: 100,
                    resolved_sp_provider_id: 100,
                    provider_user_id: 10,
                    status: "Accepted",
                    resident_name: "Ali",
                    provider_name: "Bilal",
                    service_name: "Milk",
                    res_latitude: resAliCoord.latitude,
                    res_longitude: resAliCoord.longitude,
                    selected_days: JSON.stringify({
                        days: [{ day_title: "Friday", shifts: [{ title: "Morning" }] }]
                    })
                },
                {
                    request_id: 12,
                    resident_id: 302,
                    sr_provider_id: 100,
                    resolved_sp_provider_id: 100,
                    provider_user_id: 10,
                    status: "Accepted",
                    resident_name: "Ahmed",
                    provider_name: "Bilal",
                    service_name: "Milk",
                    res_latitude: resAhmedCoord.latitude,
                    res_longitude: resAhmedCoord.longitude,
                    selected_days: JSON.stringify({
                        days: [{ day_title: "Friday", shifts: [{ title: "Evening" }] }]
                    })
                },
                {
                    request_id: 13,
                    resident_id: 303,
                    sr_provider_id: 100,
                    resolved_sp_provider_id: 100,
                    provider_user_id: 10,
                    status: "Accepted",
                    resident_name: "Sara",
                    provider_name: "Bilal",
                    service_name: "Milk",
                    res_latitude: resSaraCoord.latitude,
                    res_longitude: resSaraCoord.longitude,
                    selected_days: JSON.stringify({
                        days: [{ day_title: "Friday", shifts: [{ title: "Morning" }] }]
                    })
                },
                {
                    request_id: 14,
                    resident_id: 304,
                    sr_provider_id: 100,
                    resolved_sp_provider_id: 100,
                    provider_user_id: 10,
                    status: "Accepted",
                    resident_name: "WrongDay",
                    provider_name: "Bilal",
                    service_name: "Milk",
                    res_latitude: resWrongDayCoord.latitude,
                    res_longitude: resWrongDayCoord.longitude,
                    selected_days: JSON.stringify({
                        days: [{ day_title: "Monday", shifts: [{ title: "Morning" }] }]
                    })
                },
                {
                    request_id: 15,
                    resident_id: 305,
                    sr_provider_id: 100,
                    resolved_sp_provider_id: 100,
                    provider_user_id: 10,
                    status: "Accepted",
                    resident_name: "CompletedUser",
                    provider_name: "Bilal",
                    service_name: "Milk",
                    res_latitude: resCompletedCoord.latitude,
                    res_longitude: resCompletedCoord.longitude,
                    selected_days: JSON.stringify({
                        days: [{ day_title: "Friday", shifts: [{ title: "Morning" }] }],
                        visit_statuses: { "2026-12-04": { status: "Completed" } }
                    })
                },
                {
                    request_id: 16,
                    resident_id: 306,
                    sr_provider_id: 100,
                    resolved_sp_provider_id: 100,
                    provider_user_id: 10,
                    status: "Accepted",
                    resident_name: "PausedUser",
                    provider_name: "Bilal",
                    service_name: "Milk",
                    res_latitude: resPausedCoord.latitude,
                    res_longitude: resPausedCoord.longitude,
                    selected_days: JSON.stringify({
                        days: [{ day_title: "Friday", shifts: [{ title: "Morning" }] }],
                        subscription_lifecycle: { state: "Paused", paused_from_date: "2026-12-04" }
                    })
                }
            ]
        });

        // Morning ping at baseLat/baseLon
        await evaluateProximityAndNotify({
            pool,
            sql: dummySql,
            providerUserId: 10,
            lat: baseLat,
            lon: baseLon,
            trackGeofenceState: true,
            now: morningNow
        });

        const morningNotifiedUsers = pool.notifications.map((n) => n.user_id).sort();
        assert.deepStrictEqual(
            morningNotifiedUsers,
            [301, 303],
            "Morning ping must notify ONLY Ali (301) and Sara (303); NOT Ahmed (Evening), WrongDay, Completed, or Paused"
        );

        // Leave radius (>530m) and re-enter during Morning -> NO duplicate for Ali/Sara!
        const farPoint = offsetNorthMeters(baseLat, baseLon, 650);
        await evaluateProximityAndNotify({
            pool,
            sql: dummySql,
            providerUserId: 10,
            lat: farPoint.latitude,
            lon: farPoint.longitude,
            trackGeofenceState: true,
            now: morningNow
        });
        await evaluateProximityAndNotify({
            pool,
            sql: dummySql,
            providerUserId: 10,
            lat: baseLat,
            lon: baseLon,
            trackGeofenceState: true,
            now: morningNow
        });
        assert.strictEqual(
            pool.notifications.filter((n) => n.notification_type === "ProviderNear").length,
            2,
            "Leave & re-enter during same delivery must NOT send duplicate Service Is Near"
        );

        // Evening ping -> Now Ahmed (302) gets notified, Ali/Sara do NOT!
        await evaluateProximityAndNotify({
            pool,
            sql: dummySql,
            providerUserId: 10,
            lat: baseLat,
            lon: baseLon,
            trackGeofenceState: true,
            now: eveningNow
        });
        const allNearUsers = pool.notifications
            .filter((n) => n.notification_type === "ProviderNear")
            .map((n) => n.user_id)
            .sort();
        assert.deepStrictEqual(
            allNearUsers,
            [301, 302, 303],
            "Evening ping must notify Ahmed (302) without re-notifying Ali or Sara"
        );

        // New scheduled Friday (2026-12-11) -> Morning customers CAN get notified again!
        await evaluateProximityAndNotify({
            pool,
            sql: dummySql,
            providerUserId: 10,
            lat: baseLat,
            lon: baseLon,
            trackGeofenceState: true,
            now: nextFridayMorning
        });
        const nextWeekNear = pool.notifications.filter(
            (n) => n.notification_type === "ProviderNear" && n.service_date === "2026-12-11"
        );
        assert.deepStrictEqual(
            nextWeekNear.map((n) => n.user_id).sort(),
            [301, 303, 305],
            "New delivery date must generate new Service Is Near notifications (including user 305 whose completion was only for 2026-12-04)"
        );
    }

    console.log("ALL SERVICE IS NEAR 500M BACKEND TESTS PASSED!");
}

runTests().catch((err) => {
    console.error("TEST FAILURE:", err);
    process.exit(1);
});
