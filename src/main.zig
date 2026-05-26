const std = @import("std");
const Io = std.Io;
const noaa = @import("noaa.zig");
const localtime = @import("localtime.zig");
const geoip = @import("geoip.zig");

// --- Task 6: DMS Coordinate Parsing ---

/// Parse a single DMS component string into decimal degrees.
/// Input has already been stripped of cardinal letter and leading/trailing spaces.
/// Degree/minute/second markers (°, ', ") have been replaced with spaces.
/// Handles:
///   "51.5074"          -> 51.5074
///   "51 30 26"         -> 51 + 30/60 + 26/3600
///   "51 30"            -> 51 + 30/60
pub fn parseDmsComponent(s: []const u8) !f64 {
    // First try direct float parse.
    if (std.fmt.parseFloat(f64, s)) |v| return v else |_| {}

    // Fall back to splitting on spaces: degrees [minutes [seconds]].
    var it = std.mem.tokenizeScalar(u8, s, ' ');

    const deg_str = it.next() orelse return error.InvalidCharacter;
    const deg = try std.fmt.parseFloat(f64, deg_str);

    const min_str = it.next() orelse return error.InvalidCharacter;
    const min = try std.fmt.parseFloat(f64, min_str);

    var sec: f64 = 0.0;
    if (it.next()) |sec_str| {
        sec = try std.fmt.parseFloat(f64, sec_str);
    }

    return deg + min / 60.0 + sec / 3600.0;
}

/// Replace degree/minute/second Unicode and ASCII markers with spaces for parsing.
/// Modifies buf in place and returns the resulting slice length.
fn normalizeDmsMarkers(src: []const u8, buf: []u8) usize {
    var out: usize = 0;
    var i: usize = 0;
    while (i < src.len) {
        // UTF-8 encoding of U+00B0 DEGREE SIGN: 0xC2 0xB0
        if (i + 1 < src.len and src[i] == 0xC2 and src[i + 1] == 0xB0) {
            buf[out] = ' ';
            out += 1;
            i += 2;
            continue;
        }
        // ASCII degree (rare, but handle it)
        const c = src[i];
        if (c == '\'' or c == '"') {
            buf[out] = ' ';
        } else {
            buf[out] = c;
        }
        out += 1;
        i += 1;
    }
    return out;
}

/// Strip whitespace from both ends.
fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

/// Parse one half of a DMS string (after splitting on the separator).
/// Strips cardinal letter and normalizes markers before parsing.
/// Returns (value, cardinal_or_0).
fn parseHalf(raw: []const u8) !struct { value: f64, cardinal: u8 } {
    var s = trim(raw);

    // Detect and strip trailing cardinal letter.
    var cardinal: u8 = 0;
    if (s.len > 0) {
        const last = s[s.len - 1];
        if (last == 'N' or last == 'S' or last == 'E' or last == 'W') {
            cardinal = last;
            s = trim(s[0 .. s.len - 1]);
        }
    }

    // Also check if the sign is provided as a leading '-'.
    // (decimal-with-sign case: "-0.1278")

    // Normalize DMS markers.
    var buf: [128]u8 = undefined;
    const norm_len = normalizeDmsMarkers(s, &buf);
    const norm = trim(buf[0..norm_len]);

    const value = try parseDmsComponent(norm);
    return .{ .value = value, .cardinal = cardinal };
}

/// Parse a DMS coordinate string into LatLon.
/// Supported formats:
///   "51°30'26\"N 0°7'39\"W"   (DMS with Unicode degree sign)
///   "51.5074N 0.1278W"         (decimal with cardinal)
///   "51.5074 -0.1278"          (decimal with sign)
pub fn parseDms(coord: []const u8) !geoip.LatLon {
    const s = trim(coord);

    // Find the split between lat and lon.
    // Strategy: scan for a cardinal letter followed by a space, that's the split point.
    // Otherwise, find the last space before a digit or sign.
    var split: ?usize = null;

    // Look for cardinal + space pattern.
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c == 'N' or c == 'S' or c == 'E' or c == 'W') {
            // Check if followed by a space (with possible gap).
            var j = i + 1;
            while (j < s.len and s[j] == ' ') j += 1;
            if (j > i + 1 or (j < s.len and j == i + 1 and s[j] != 'N' and s[j] != 'S' and s[j] != 'E' and s[j] != 'W')) {
                // Split after the cardinal letter.
                split = i + 1;
                break;
            }
        }
        i += 1;
    }

    if (split == null) {
        // No cardinal found. Find last space before a digit or sign.
        var j: usize = s.len;
        while (j > 0) {
            j -= 1;
            if (s[j] == ' ') {
                // Check if what follows is a digit or '-' or '+'.
                const after = trim(s[j + 1 ..]);
                if (after.len > 0 and (std.ascii.isDigit(after[0]) or after[0] == '-' or after[0] == '+')) {
                    split = j;
                    break;
                }
            }
        }
    }

    const sp = split orelse return error.InvalidCharacter;

    const lat_str = s[0..sp];
    const lon_str = s[sp..];

    const lat_half = try parseHalf(lat_str);
    const lon_half = try parseHalf(lon_str);

    var lat = lat_half.value;
    var lon = lon_half.value;

    // Apply cardinal signs.
    if (lat_half.cardinal == 'S') lat = -lat;
    if (lon_half.cardinal == 'W') lon = -lon;

    // If first component has E/W, it was actually longitude; swap.
    if (lat_half.cardinal == 'E' or lat_half.cardinal == 'W') {
        const tmp = lat;
        lat = lon;
        lon = tmp;
    }

    return .{ .lat = lat, .lon = lon };
}

// --- Task 7: CLI Argument Parsing and Output Formatting ---

const Args = struct {
    simple: bool = false,
    lat: ?f64 = null,
    lon: ?f64 = null,
    where: ?geoip.LatLon = null,
    when: ?localtime.Date = null,
};

fn parseArgs(argv: []const [:0]const u8) !Args {
    var result: Args = .{};
    var i: usize = 1; // skip argv[0]
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.eql(u8, arg, "--simple")) {
            result.simple = true;
        } else if (std.mem.eql(u8, arg, "--lat")) {
            i += 1;
            if (i >= argv.len) return error.MissingArgValue;
            result.lat = try std.fmt.parseFloat(f64, argv[i]);
        } else if (std.mem.eql(u8, arg, "--lon")) {
            i += 1;
            if (i >= argv.len) return error.MissingArgValue;
            result.lon = try std.fmt.parseFloat(f64, argv[i]);
        } else if (std.mem.eql(u8, arg, "--where")) {
            i += 1;
            if (i >= argv.len) return error.MissingArgValue;
            result.where = try parseDms(argv[i]);
        } else if (std.mem.eql(u8, arg, "--when")) {
            i += 1;
            if (i >= argv.len) return error.MissingArgValue;
            result.when = try localtime.parseDate(argv[i]);
        } else {
            return error.UnknownArg;
        }
    }
    return result;
}

/// Format a SunEvent as a time string into buf.
/// Returns the written slice.
fn formatSunEvent(event: noaa.SunEvent, offset_seconds: i32, buf: []u8) ![]u8 {
    switch (event) {
        .never_rises => {
            const s = "never_rises";
            @memcpy(buf[0..s.len], s);
            return buf[0..s.len];
        },
        .never_sets => {
            const s = "never_sets";
            @memcpy(buf[0..s.len], s);
            return buf[0..s.len];
        },
        .time => |utc_hours| {
            const lt = localtime.utcHoursToLocal(utc_hours, offset_seconds);
            return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}", .{ lt.hours, lt.minutes });
        },
    }
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const gpa = init.gpa;

    var stdout_buf: [4096]u8 = undefined;
    var stdout_fw = Io.File.stdout().writer(io, &stdout_buf);
    const stdout = &stdout_fw.interface;

    var stderr_buf: [1024]u8 = undefined;
    var stderr_fw = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_fw.interface;

    // Parse args.
    const raw_args = try init.minimal.args.toSlice(arena);
    const args = parseArgs(raw_args) catch |err| {
        try stderr.print("error: bad arguments: {s}\n", .{@errorName(err)});
        try stderr.flush();
        std.process.exit(1);
    };

    // Validate mutually exclusive options.
    if ((args.lat != null or args.lon != null) and args.where != null) {
        try stderr.print("error: --where and --lat/--lon are mutually exclusive\n", .{});
        try stderr.flush();
        std.process.exit(1);
    }

    // Resolve location.
    const location: geoip.LatLon = loc: {
        if (args.lat != null or args.lon != null) {
            const lat = args.lat orelse {
                try stderr.print("error: --lat requires --lon\n", .{});
                try stderr.flush();
                std.process.exit(1);
            };
            const lon = args.lon orelse {
                try stderr.print("error: --lon requires --lat\n", .{});
                try stderr.flush();
                std.process.exit(1);
            };
            break :loc .{ .lat = lat, .lon = lon };
        }
        if (args.where) |w| break :loc w;

        // Fall back to GeoIP.
        break :loc geoip.lookup(gpa, io) catch |err| {
            try stderr.print("error: GeoIP lookup failed: {s}\n", .{@errorName(err)});
            try stderr.flush();
            std.process.exit(1);
        };
    };

    // Resolve date and get UTC offset and timestamp.
    const dt = localtime.now(io);
    const offset_seconds = dt.offset_seconds_utc;
    const timestamp = dt.timestamp_unix;

    const date: localtime.Date = args.when orelse dt.date;

    // Compute day of year.
    const doy = localtime.dayOfYear(date);

    // Calculate sunrise and sunset.
    const sunrise = noaa.calculate(location.lat, location.lon, doy, true);
    const sunset = noaa.calculate(location.lat, location.lon, doy, false);

    // Format sun events.
    var rise_buf: [16]u8 = undefined;
    var set_buf: [16]u8 = undefined;
    const rise_str = try formatSunEvent(sunrise, offset_seconds, &rise_buf);
    const set_str = try formatSunEvent(sunset, offset_seconds, &set_buf);

    // Format date parts.
    const weekday = localtime.dayOfWeek(date);
    const weekday_name = localtime.weekday_names[weekday];
    const day_ord = localtime.dayOrdinal(date.day);
    const month_name = localtime.month_names[date.month - 1];

    // Output.
    if (args.simple) {
        try stdout.print("{s} {s} | {s} the {d}{s} of {s} | {d:0>4}-{d:0>2}-{d:0>2} | UNIX: ~{d}\n", .{
            rise_str,
            set_str,
            weekday_name,
            date.day,
            day_ord,
            month_name,
            date.year,
            @as(u8, date.month),
            @as(u8, date.day),
            timestamp,
        });
    } else {
        // Pretty: 🌅 HH:MM | 🌇 HH:MM | ...
        // 🌅 = \xf0\x9f\x8c\x85, 🌇 = \xf0\x9f\x8c\x87
        try stdout.print("\xf0\x9f\x8c\x85 {s} | \xf0\x9f\x8c\x87 {s} | {s} the {d}{s} of {s} | {d:0>4}-{d:0>2}-{d:0>2} | UNIX: ~{d}\n", .{
            rise_str,
            set_str,
            weekday_name,
            date.day,
            day_ord,
            month_name,
            date.year,
            @as(u8, date.month),
            @as(u8, date.day),
            timestamp,
        });
    }
    try stdout.flush();
}

// --- Tests ---

test "parseDmsComponent: decimal" {
    const v = try parseDmsComponent("51.5074");
    try std.testing.expectApproxEqAbs(@as(f64, 51.5074), v, 1e-9);
}

test "parseDmsComponent: degrees minutes seconds" {
    const v = try parseDmsComponent("51 30 26");
    // 51 + 30/60 + 26/3600 = 51.507222...
    try std.testing.expectApproxEqAbs(@as(f64, 51.5072222222), v, 1e-6);
}

test "parseDmsComponent: degrees minutes" {
    const v = try parseDmsComponent("0 7");
    // 0 + 7/60 = 0.1166...
    try std.testing.expectApproxEqAbs(@as(f64, 0.11666666), v, 1e-6);
}

test "parseDms: DMS with Unicode degree sign" {
    // "51°30'26\"N 0°7'39\"W"
    const coord = "51\xc2\xb030'26\"N 0\xc2\xb07'39\"W";
    const ll = try parseDms(coord);
    try std.testing.expectApproxEqAbs(@as(f64, 51.507222), ll.lat, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f64, -0.1275), ll.lon, 1e-3);
}

test "parseDms: decimal with cardinal" {
    const ll = try parseDms("51.5074N 0.1278W");
    try std.testing.expectApproxEqAbs(@as(f64, 51.5074), ll.lat, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -0.1278), ll.lon, 1e-9);
}

test "parseDms: decimal with sign" {
    const ll = try parseDms("51.5074 -0.1278");
    try std.testing.expectApproxEqAbs(@as(f64, 51.5074), ll.lat, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -0.1278), ll.lon, 1e-9);
}

test "parseDms: single component returns error" {
    try std.testing.expectError(error.InvalidCharacter, parseDms("51.5074"));
}

test {
    std.testing.refAllDecls(@This());
    _ = noaa;
    _ = localtime;
    _ = geoip;
}
