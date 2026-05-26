const std = @import("std");
const Io = std.Io;
const noaa = @import("noaa.zig");
const localtime = @import("localtime.zig");
const geoip = @import("geoip.zig");

// --- DMS Coordinate Parsing ---

/// Convert a DMS string like "51°30'26\"N" or "51.5074" into a decimal value.
/// Any byte that is not a digit (0-9), dot (.), or minus (-) is replaced with a space,
/// then tokens are parsed as degrees [minutes [seconds]].
pub fn dmsToDecimal(s: []const u8) !f64 {
    var buf: [256]u8 = undefined;
    if (s.len > buf.len) return error.InvalidCharacter;

    // Replace non-numeric, non-dot, non-minus bytes with spaces.
    for (s, 0..) |c, i| {
        buf[i] = if (std.ascii.isDigit(c) or c == '.' or c == '-') c else ' ';
    }
    const norm = std.mem.trim(u8, buf[0..s.len], " ");

    var it = std.mem.tokenizeScalar(u8, norm, ' ');
    const deg_str = it.next() orelse return error.InvalidCharacter;
    const deg = try std.fmt.parseFloat(f64, deg_str);

    const min_str = it.next() orelse return deg;
    const min = try std.fmt.parseFloat(f64, min_str);

    const sec_str = it.next() orelse return deg + min / 60.0;
    const sec = try std.fmt.parseFloat(f64, sec_str);

    return deg + min / 60.0 + sec / 3600.0;
}

/// Parse a DMS coordinate string into LatLon.
/// Supported formats:
///   "51°30'26\"N 0°7'39\"W"   (DMS with Unicode degree sign)
///   "51.5074N 0.1278W"         (decimal with cardinal)
///   "51.5074 -0.1278"          (decimal with sign)
pub fn parseDms(coord: []const u8) !geoip.LatLon {
    // Split on whitespace; expect exactly 2 parts.
    var it = std.mem.tokenizeAny(u8, coord, " \t\r\n");
    const first = it.next() orelse return error.InvalidCharacter;
    const second = it.next() orelse return error.InvalidCharacter;
    if (it.next() != null) return error.InvalidCharacter;

    // Detect cardinal letters to determine which part is lat vs lon and sign.
    var ns_part: []const u8 = first;
    var ew_part: []const u8 = second;

    var north: f64 = 1.0;
    var east: f64 = 1.0;

    const has_cardinal = blk: {
        for (coord) |c| {
            const u = std.ascii.toUpper(c);
            if (u == 'N' or u == 'S' or u == 'E' or u == 'W') break :blk true;
        }
        break :blk false;
    };

    if (has_cardinal) {
        // Detect N/S in first part to determine order.
        const first_upper = blk: {
            var tmp: [256]u8 = undefined;
            const len = @min(first.len, tmp.len);
            for (first[0..len], 0..) |c, i| tmp[i] = std.ascii.toUpper(c);
            break :blk tmp[0..len];
        };

        const first_has_ns = std.mem.indexOfAny(u8, first_upper, "NS") != null;
        if (!first_has_ns) {
            // First part is EW, second is NS -- swap.
            ns_part = second;
            ew_part = first;
        }

        // Determine sign from the full coordinate string.
        for (coord) |c| {
            if (std.ascii.toUpper(c) == 'S') north = -1.0;
            if (std.ascii.toUpper(c) == 'W') east = -1.0;
        }
    }

    const lat = north * try dmsToDecimal(ns_part);
    const lon = east * try dmsToDecimal(ew_part);
    return .{ .lat = lat, .lon = lon };
}

// --- CLI Argument Parsing and Output Formatting ---

const Args = struct {
    simple: bool = false,
    help: bool = false,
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
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            result.help = true;
        } else if (std.mem.eql(u8, arg, "--simple")) {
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

const help_text =
    \\usage: sunrise [--where WHERE] [--when WHEN] [--lat LAT --lon LON] [--simple] [--help]
    \\
    \\options:
    \\  -h, --help     show this help message and exit
    \\  --where WHERE  Where are we? e.g. London: --where "51°30'26"N 0°7'39"W"
    \\  --when WHEN    What day is it? e.g. --when "1999-12-31"
    \\  --lat LAT      Decimal latitude (use with --lon)
    \\  --lon LON      Decimal longitude (use with --lat)
    \\
++ "  --simple       Simpler output, \"08:11 16:04\" vs \"\xf0\x9f\x8c\x85 08:11 \xf0\x9f\x8c\x87 16:04\"\n";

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

    // Handle --help.
    if (args.help) {
        try stdout.writeAll(help_text);
        try stdout.flush();
        std.process.exit(0);
    }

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

test "dmsToDecimal: decimal" {
    const v = try dmsToDecimal("51.5074");
    try std.testing.expectApproxEqAbs(@as(f64, 51.5074), v, 1e-9);
}

test "dmsToDecimal: degrees minutes seconds" {
    const v = try dmsToDecimal("51 30 26");
    // 51 + 30/60 + 26/3600 = 51.507222...
    try std.testing.expectApproxEqAbs(@as(f64, 51.5072222222), v, 1e-6);
}

test "dmsToDecimal: degrees minutes" {
    const v = try dmsToDecimal("0 7");
    // 0 + 7/60 = 0.1166...
    try std.testing.expectApproxEqAbs(@as(f64, 0.11666666), v, 1e-6);
}

test "dmsToDecimal: DMS with Unicode degree sign" {
    // "51°30'26" -- degree sign is 0xC2 0xB0
    const v = try dmsToDecimal("51\xc2\xb030'26");
    try std.testing.expectApproxEqAbs(@as(f64, 51.5072222222), v, 1e-6);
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
