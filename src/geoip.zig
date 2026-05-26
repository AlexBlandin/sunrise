const std = @import("std");
const math = std.math;

// --- Types ---

pub const LatLon = struct {
    lat: f64,
    lon: f64,
};

// Internal struct for JSON parsing: NaN defaults detect missing fields.
const LatLonRaw = struct {
    lat: f64 = math.nan(f64),
    lon: f64 = math.nan(f64),
};

// --- Functions ---

pub fn parseResponse(body: []const u8) !LatLon {
    const parsed = try std.json.parseFromSlice(
        LatLonRaw,
        std.heap.page_allocator,
        body,
        .{ .ignore_unknown_fields = true },
    );
    defer parsed.deinit();

    const raw = parsed.value;

    if (math.isNan(raw.lat) or math.isNan(raw.lon)) return error.MissingField;

    std.debug.assert(raw.lat >= -90.0 and raw.lat <= 90.0);
    std.debug.assert(raw.lon >= -180.0 and raw.lon <= 180.0);

    return .{ .lat = raw.lat, .lon = raw.lon };
}

pub fn lookup(gpa: std.mem.Allocator, io: std.Io) !LatLon {
    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();

    const result = try client.fetch(.{
        .location = .{ .url = "http://ip-api.com/json/?fields=lat,lon" },
        .response_writer = &aw.writer,
    });

    if (result.status != .ok) return error.HttpRequestFailed;

    const body = aw.written();
    return parseResponse(body);
}

// --- Tests ---

test "parseResponse: valid JSON" {
    const ll = try parseResponse(
        \\{"lat":51.5074,"lon":-0.1278}
    );
    try std.testing.expectApproxEqAbs(@as(f64, 51.5074), ll.lat, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -0.1278), ll.lon, 1e-9);
}

test "parseResponse: extra fields ignored" {
    const ll = try parseResponse(
        \\{"status":"success","lat":40.7128,"lon":-74.0060,"city":"New York"}
    );
    try std.testing.expectApproxEqAbs(@as(f64, 40.7128), ll.lat, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -74.0060), ll.lon, 1e-9);
}

test "parseResponse: missing lat" {
    try std.testing.expectError(error.MissingField, parseResponse(
        \\{"lon":1.0}
    ));
}

test "parseResponse: empty object" {
    try std.testing.expectError(error.MissingField, parseResponse(
        \\{}
    ));
}

test "parseResponse: invalid JSON" {
    try std.testing.expectError(error.UnexpectedToken, parseResponse(
        \\"not json"
    ));
}

test {
    std.testing.refAllDecls(@This());
}
