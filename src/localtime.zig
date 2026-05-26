const std = @import("std");
const builtin = @import("builtin");

// --- Types ---

pub const Date = struct {
    year: u16,
    month: u4, // 1..12
    day: u5, // 1..31
};

pub const LocalTime = struct {
    hours: u8,
    minutes: u8,
};

pub const DateTime = struct {
    date: Date,
    hours: u8,
    minutes: u8,
    seconds: u8,
    offset_seconds_utc: i32,
    timestamp_unix: i64,
};

// --- Constants ---

pub const weekday_names = [7][]const u8{
    "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday",
};

pub const month_names = [12][]const u8{
    "January",   "February", "March",    "April",
    "May",       "June",     "July",     "August",
    "September", "October",  "November", "December",
};

// Cumulative days before each month (index 0 = before Jan, 1 = before Feb, ...).
// Non-leap year.
const days_before_month = [13]u16{
    0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334, 365,
};

// --- Task 3: Date Helpers ---

pub fn isLeapYear(year: u16) bool {
    if (year % 400 == 0) return true;
    if (year % 100 == 0) return false;
    return year % 4 == 0;
}

pub fn dayOfYear(date: Date) u16 {
    const m: usize = date.month - 1;
    var doy: u16 = days_before_month[m] + date.day;
    if (date.month > 2 and isLeapYear(date.year)) doy += 1;
    return doy;
}

/// Tomohiko Sakamoto's algorithm. Returns 0=Monday..6=Sunday.
pub fn dayOfWeek(date: Date) u3 {
    const t = [_]u8{ 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4 };
    var y: u32 = date.year;
    if (date.month < 3) y -= 1;
    const raw: u32 = (y + y / 4 - y / 100 + y / 400 + t[date.month - 1] + date.day) % 7;
    // Sakamoto: 0=Sunday. Rotate to 0=Monday.
    return @intCast(@mod(@as(i32, @intCast(raw)) + 6, 7));
}

/// English ordinal suffix for a day number.
pub fn dayOrdinal(day: u5) []const u8 {
    // 11, 12, 13 are always "th"
    const d: u8 = day;
    if (d >= 11 and d <= 13) return "th";
    return switch (d % 10) {
        1 => "st",
        2 => "nd",
        3 => "rd",
        else => "th",
    };
}

/// Parse "YYYY-MM-DD" exactly.
pub fn parseDate(s: []const u8) !Date {
    if (s.len != 10) return error.InvalidCharacter;
    if (s[4] != '-' or s[7] != '-') return error.InvalidCharacter;
    const year = try std.fmt.parseInt(u16, s[0..4], 10);
    const month = try std.fmt.parseInt(u4, s[5..7], 10);
    const day = try std.fmt.parseInt(u5, s[8..10], 10);
    if (month < 1 or month > 12) return error.Overflow;
    if (day < 1 or day > 31) return error.Overflow;
    return .{ .year = year, .month = month, .day = day };
}

// --- Task 4: UTC-to-Local Conversion and System Time ---

pub fn utcHoursToLocal(hours_utc: f64, offset_seconds: i32) LocalTime {
    std.debug.assert(hours_utc >= 0.0 and hours_utc < 24.0);
    const offset_hours: f64 = @as(f64, @floatFromInt(offset_seconds)) / 3600.0;
    const total_hours = hours_utc + offset_hours;
    // Convert to total seconds and round to nearest minute.
    const total_secs = total_hours * 3600.0;
    const total_mins: i64 = @intFromFloat(@round(total_secs / 60.0));
    // Wrap into 0..1440 minutes.
    const mins_in_day: i64 = @mod(total_mins, 1440);
    return .{
        .hours = @intCast(@divTrunc(mins_in_day, 60)),
        .minutes = @intCast(@mod(mins_in_day, 60)),
    };
}

/// Howard Hinnant's civil calendar algorithm.
pub fn timestampToDateTime(timestamp_unix: i64, offset_seconds: i32) DateTime {
    const local_ts = timestamp_unix + offset_seconds;

    const secs_per_day: i64 = 86400;
    var day_num: i64 = @divFloor(local_ts, secs_per_day);
    var time_rem: i64 = @mod(local_ts, secs_per_day);
    if (time_rem < 0) {
        time_rem += secs_per_day;
        day_num -= 1;
    }

    // Shift epoch from 1970-01-01 to 0000-03-01.
    const z = day_num + 719468;
    const era: i64 = @divFloor(z, 146097);
    const doe: u32 = @intCast(z - era * 146097); // day of era [0, 146096]
    const yoe: u32 = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365; // year of era [0, 399]
    const y: i64 = @as(i64, yoe) + era * 400;
    const doy2: u32 = doe - (365 * yoe + yoe / 4 - yoe / 100); // day of year [0, 365]
    const mp: u32 = (5 * doy2 + 2) / 153; // month [0, 11]
    const d: u32 = doy2 - (153 * mp + 2) / 5 + 1; // day [1, 31]
    const m: u32 = if (mp < 10) mp + 3 else mp - 9; // month [1, 12]
    const year_adj: i64 = if (m <= 2) y + 1 else y;

    const hours: u8 = @intCast(@divTrunc(time_rem, 3600));
    const mins: u8 = @intCast(@divTrunc(@mod(time_rem, 3600), 60));
    const secs: u8 = @intCast(@mod(time_rem, 60));

    return .{
        .date = .{
            .year = @intCast(year_adj),
            .month = @intCast(m),
            .day = @intCast(d),
        },
        .hours = hours,
        .minutes = mins,
        .seconds = secs,
        .offset_seconds_utc = offset_seconds,
        .timestamp_unix = timestamp_unix,
    };
}

pub fn offsetSecondsSystem() i32 {
    if (builtin.os.tag == .windows) {
        const windows = std.os.windows;
        const bias = windows.SharedUserData.TimeZoneBias;
        // Combine into 64-bit value (100ns units). Bias is subtracted from UTC to get local.
        const low: i64 = @intCast(bias.LowPart);
        const high: i64 = @intCast(bias.High1Time);
        const bias_100ns: i64 = (high << 32) | low;
        // bias_100ns = (UTC - local) in 100ns. We want offset = local - UTC in seconds.
        return @intCast(-@divTrunc(bias_100ns, 10_000_000));
    } else {
        return 0;
    }
}

pub fn now(io: std.Io) DateTime {
    const unix_seconds = std.Io.Timestamp.now(io, .real).toSeconds();
    const offset = offsetSecondsSystem();
    return timestampToDateTime(unix_seconds, offset);
}

// --- Tests ---

test "isLeapYear" {
    try std.testing.expect(isLeapYear(2024));
    try std.testing.expect(isLeapYear(2000));
    try std.testing.expect(!isLeapYear(1900));
    try std.testing.expect(!isLeapYear(2023));
    try std.testing.expect(!isLeapYear(2025));
}

test "dayOfYear" {
    try std.testing.expectEqual(@as(u16, 1), dayOfYear(.{ .year = 2023, .month = 1, .day = 1 }));
    try std.testing.expectEqual(@as(u16, 365), dayOfYear(.{ .year = 2023, .month = 12, .day = 31 }));
    try std.testing.expectEqual(@as(u16, 366), dayOfYear(.{ .year = 2024, .month = 12, .day = 31 }));
    try std.testing.expectEqual(@as(u16, 172), dayOfYear(.{ .year = 2024, .month = 6, .day = 20 }));
    try std.testing.expectEqual(@as(u16, 80), dayOfYear(.{ .year = 2024, .month = 3, .day = 20 }));
    try std.testing.expectEqual(@as(u16, 356), dayOfYear(.{ .year = 2024, .month = 12, .day = 21 }));
}

test "dayOfWeek" {
    // 2026-05-26 = Tuesday (1)
    try std.testing.expectEqual(@as(u3, 1), dayOfWeek(.{ .year = 2026, .month = 5, .day = 26 }));
    // 2024-01-01 = Monday (0)
    try std.testing.expectEqual(@as(u3, 0), dayOfWeek(.{ .year = 2024, .month = 1, .day = 1 }));
    // 2024-06-20 = Thursday (3)
    try std.testing.expectEqual(@as(u3, 3), dayOfWeek(.{ .year = 2024, .month = 6, .day = 20 }));
}

test "dayOrdinal" {
    try std.testing.expectEqualStrings("st", dayOrdinal(1));
    try std.testing.expectEqualStrings("nd", dayOrdinal(2));
    try std.testing.expectEqualStrings("rd", dayOrdinal(3));
    try std.testing.expectEqualStrings("th", dayOrdinal(4));
    try std.testing.expectEqualStrings("th", dayOrdinal(11));
    try std.testing.expectEqualStrings("th", dayOrdinal(12));
    try std.testing.expectEqualStrings("th", dayOrdinal(13));
    try std.testing.expectEqualStrings("st", dayOrdinal(21));
    try std.testing.expectEqualStrings("nd", dayOrdinal(22));
    try std.testing.expectEqualStrings("rd", dayOrdinal(23));
    try std.testing.expectEqualStrings("th", dayOrdinal(30));
    try std.testing.expectEqualStrings("st", dayOrdinal(31));
}

test "parseDate" {
    const d = try parseDate("2024-06-20");
    try std.testing.expectEqual(@as(u16, 2024), d.year);
    try std.testing.expectEqual(@as(u4, 6), d.month);
    try std.testing.expectEqual(@as(u5, 20), d.day);

    try std.testing.expectError(error.InvalidCharacter, parseDate("2024/06/20"));
    try std.testing.expectError(error.Overflow, parseDate("2024-13-01"));
    try std.testing.expectError(error.Overflow, parseDate("2024-01-00"));
}

test "utcHoursToLocal" {
    // No offset: 8:30 UTC = 8:30
    const lt1 = utcHoursToLocal(8.5, 0);
    try std.testing.expectEqual(@as(u8, 8), lt1.hours);
    try std.testing.expectEqual(@as(u8, 30), lt1.minutes);

    // UTC+1: 8:30 + 1h = 9:30
    const lt2 = utcHoursToLocal(8.5, 3600);
    try std.testing.expectEqual(@as(u8, 9), lt2.hours);
    try std.testing.expectEqual(@as(u8, 30), lt2.minutes);

    // UTC-5: 8:30 - 5h = 3:30
    const lt3 = utcHoursToLocal(8.5, -18000);
    try std.testing.expectEqual(@as(u8, 3), lt3.hours);
    try std.testing.expectEqual(@as(u8, 30), lt3.minutes);

    // Wrap forward: 23:30 + 1h = 0:30
    const lt4 = utcHoursToLocal(23.5, 3600);
    try std.testing.expectEqual(@as(u8, 0), lt4.hours);
    try std.testing.expectEqual(@as(u8, 30), lt4.minutes);

    // Wrap backward: 0:30 - 1h = 23:30
    const lt5 = utcHoursToLocal(0.5, -3600);
    try std.testing.expectEqual(@as(u8, 23), lt5.hours);
    try std.testing.expectEqual(@as(u8, 30), lt5.minutes);

    // Rounding: 8:00:30 -> 8:01 (0.5/60 hour = 0.008333... -> rounds to 1 min)
    const lt6 = utcHoursToLocal(8.0 + 0.5 / 60.0, 0);
    try std.testing.expectEqual(@as(u8, 8), lt6.hours);
    try std.testing.expectEqual(@as(u8, 1), lt6.minutes);
}

test "timestampToDateTime" {
    // Unix epoch (0,0) = 1970-01-01 0:00:00
    const dt1 = timestampToDateTime(0, 0);
    try std.testing.expectEqual(@as(u16, 1970), dt1.date.year);
    try std.testing.expectEqual(@as(u4, 1), dt1.date.month);
    try std.testing.expectEqual(@as(u5, 1), dt1.date.day);
    try std.testing.expectEqual(@as(u8, 0), dt1.hours);
    try std.testing.expectEqual(@as(u8, 0), dt1.minutes);

    // 2024-06-20 12:00:00 UTC = timestamp 1718884800
    const dt2 = timestampToDateTime(1718884800, 0);
    try std.testing.expectEqual(@as(u16, 2024), dt2.date.year);
    try std.testing.expectEqual(@as(u4, 6), dt2.date.month);
    try std.testing.expectEqual(@as(u5, 20), dt2.date.day);
    try std.testing.expectEqual(@as(u8, 12), dt2.hours);
    try std.testing.expectEqual(@as(u8, 0), dt2.minutes);

    // With offset UTC+1: 1718926200 + 3600 = 2024-06-21 0:30
    const dt3 = timestampToDateTime(1718926200, 3600);
    try std.testing.expectEqual(@as(u16, 2024), dt3.date.year);
    try std.testing.expectEqual(@as(u4, 6), dt3.date.month);
    try std.testing.expectEqual(@as(u5, 21), dt3.date.day);
    try std.testing.expectEqual(@as(u8, 0), dt3.hours);
    try std.testing.expectEqual(@as(u8, 30), dt3.minutes);
}

test {
    std.testing.refAllDecls(@This());
}
