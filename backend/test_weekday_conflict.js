const assert = require('assert');

// 1. Test extraction of scheduled delivery weekdays from various customer subscription formats
function extractCustomerScheduledDays(srSelectedDays) {
    let parsedDays = null;
    let scheduledDays = [];

    if (srSelectedDays) {
        if (typeof srSelectedDays === 'string' && (srSelectedDays.startsWith('{') || srSelectedDays.startsWith('['))) {
            try {
                parsedDays = JSON.parse(srSelectedDays);
            } catch (_) {
                parsedDays = null;
            }
        } else if (typeof srSelectedDays === 'object' && srSelectedDays !== null) {
            parsedDays = srSelectedDays;
        }

        try {
            if (parsedDays && typeof parsedDays === 'object') {
                if (parsedDays.repeat_type && parsedDays.repeat_type.toLowerCase() === 'daily') {
                    scheduledDays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
                } else if (Array.isArray(parsedDays.days) && parsedDays.days.length > 0) {
                    scheduledDays = parsedDays.days.map((d) => {
                        if (typeof d === 'string') return d.trim();
                        if (d && typeof d === 'object') return (d.day_title || d.day || d.name || '').toString().trim();
                        return '';
                    }).filter(Boolean);
                } else if (Array.isArray(parsedDays) && parsedDays.length > 0) {
                    scheduledDays = parsedDays.map((d) => {
                        if (typeof d === 'string') return d.trim();
                        if (d && typeof d === 'object') return (d.day_title || d.day || d.name || '').toString().trim();
                        return '';
                    }).filter(Boolean);
                } else if (Array.isArray(parsedDays.selected_dates) && parsedDays.selected_dates.length > 0) {
                    scheduledDays = parsedDays.selected_dates.map(dateStr => {
                        try {
                            return new Date(dateStr + 'T00:00:00').toLocaleDateString('en-US', { weekday: 'long' });
                        } catch (_) { return dateStr; }
                    }).filter(Boolean);
                }
            } else if (typeof srSelectedDays === 'string' && !srSelectedDays.startsWith('{') && !srSelectedDays.startsWith('[')) {
                scheduledDays = srSelectedDays.split(',').map(d => d.trim()).filter(Boolean);
            }
        } catch (_) {}
    }
    return scheduledDays;
}

// Test Case 1: Standard Regular Subscription with day_title objects
const regularSub = JSON.stringify({
    request_kind: "Regular",
    days: [
        { day_title: "Monday", shifts: [{ title: "Morning" }], quantity: "2" },
        { day_title: "Wednesday", shifts: [{ title: "Morning" }], quantity: "2" },
        { day_title: "Friday", shifts: [{ title: "Morning" }], quantity: "2" }
    ]
});
const days1 = extractCustomerScheduledDays(regularSub);
assert.deepStrictEqual(days1, ['Monday', 'Wednesday', 'Friday'], 'Failed to extract days from regular subscription');
console.log('Test 1 Passed: Regular subscription days extracted ->', days1);

// Test Case 2: Daily Subscription
const dailySub = JSON.stringify({
    request_kind: "Regular",
    repeat_type: "Daily",
    days: []
});
const days2 = extractCustomerScheduledDays(dailySub);
assert.strictEqual(days2.length, 7, 'Daily subscription must contain all 7 days');
console.log('Test 2 Passed: Daily subscription contains 7 days');

// Test Case 3: Comma separated string
const strSub = "Tuesday, Thursday, Saturday";
const days3 = extractCustomerScheduledDays(strSub);
assert.deepStrictEqual(days3, ['Tuesday', 'Thursday', 'Saturday']);
console.log('Test 3 Passed: Comma-separated days string ->', days3);

// 2. Test validation logic for share-service
function validateSharingDays(srSelectedDays, selectedDaysFromUser, targetDate) {
    const parsedDays = typeof srSelectedDays === 'string' ? JSON.parse(srSelectedDays) : srSelectedDays;
    let scheduledWeekdays = [];

    if (parsedDays && typeof parsedDays === 'object') {
        if (parsedDays.repeat_type && parsedDays.repeat_type.toLowerCase() === 'daily') {
            scheduledWeekdays = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];
        } else if (Array.isArray(parsedDays.days) && parsedDays.days.length > 0) {
            scheduledWeekdays = parsedDays.days.map(d => {
                if (typeof d === 'string') return d.trim().toLowerCase();
                if (d && typeof d === 'object') {
                    return (d.day_title || d.day || d.name || '').toString().trim().toLowerCase();
                }
                return '';
            }).filter(Boolean);
        } else if (Array.isArray(parsedDays) && parsedDays.length > 0) {
            scheduledWeekdays = parsedDays.map(d => {
                if (typeof d === 'string') return d.trim().toLowerCase();
                if (d && typeof d === 'object') {
                    return (d.day_title || d.day || d.name || '').toString().trim().toLowerCase();
                }
                return '';
            }).filter(Boolean);
        }

        if (Array.isArray(parsedDays.selected_dates) && parsedDays.selected_dates.length > 0) {
            const dateWeekdays = parsedDays.selected_dates.map(dateStr => {
                try {
                    return new Date(dateStr + 'T00:00:00').toLocaleDateString('en-US', { weekday: 'long' }).toLowerCase();
                } catch (_) { return ''; }
            }).filter(Boolean);
            scheduledWeekdays = Array.from(new Set([...scheduledWeekdays, ...dateWeekdays]));
        }
    } else if (typeof srSelectedDays === 'string' && !srSelectedDays.startsWith('{') && !srSelectedDays.startsWith('[')) {
        scheduledWeekdays = srSelectedDays.split(',').map(d => d.trim().toLowerCase()).filter(Boolean);
    }

    const normalizedSelectedDays = (Array.isArray(selectedDaysFromUser) ? selectedDaysFromUser : [selectedDaysFromUser]).map(d => d.trim());

    if (normalizedSelectedDays.length > 0 && scheduledWeekdays.length > 0) {
        const invalidDays = normalizedSelectedDays.filter(
            d => !scheduledWeekdays.includes(d.toLowerCase())
        );
        if (invalidDays.length > 0) {
            return { valid: false, error: `Invalid days: ${invalidDays.join(', ')}` };
        }
    }

    if (scheduledWeekdays.length > 0 && targetDate) {
        const targetDayOfWeek = new Date(targetDate + 'T00:00:00').toLocaleDateString('en-US', { weekday: 'long' });
        const allowedDays = normalizedSelectedDays.length > 0
            ? normalizedSelectedDays.map(d => d.toLowerCase())
            : scheduledWeekdays;

        if (!allowedDays.includes(targetDayOfWeek.toLowerCase())) {
            return { valid: false, error: `Target date ${targetDate} falls on ${targetDayOfWeek}, not in allowed days` };
        }
    }

    return { valid: true };
}

// Valid customer delivery days: Monday, Wednesday, Friday
// Sharing Monday & Wednesday for 2026-11-30 (which is a Monday)
const val1 = validateSharingDays(regularSub, ['Monday', 'Wednesday'], '2026-11-30');
assert.strictEqual(val1.valid, true, 'Valid days should pass');
console.log('Test 4 Passed: Eligible customer days pass validation');

// Attempting to share Sunday (not a customer delivery day)
const val2 = validateSharingDays(regularSub, ['Sunday'], '2026-11-29');
assert.strictEqual(val2.valid, false, 'Invalid day should fail');
console.log('Test 5 Passed: Non-customer days rejected correctly');

console.log('\nAll Weekday Conflict Unit Tests Passed Successfully!');
