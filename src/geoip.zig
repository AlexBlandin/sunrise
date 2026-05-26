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

pub fn parseResponse(gpa: std.mem.Allocator, body: []const u8) !LatLon {
    const parsed = try std.json.parseFromSlice(
        LatLonRaw,
        gpa,
        body,
        .{ .ignore_unknown_fields = true },
    );
    defer parsed.deinit();

    const raw = parsed.value;

    if (math.isNan(raw.lat) or math.isNan(raw.lon)) return error.MissingField;

    // Validate coordinate ranges. Runtime check, not assert, because data
    // comes from an untrusted HTTP response.
    if (raw.lat < -90.0 or raw.lat > 90.0) return error.MissingField;
    if (raw.lon < -180.0 or raw.lon > 180.0) return error.MissingField;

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
    return parseResponse(gpa, body);
}

// --- Tests ---

test "parseResponse: valid JSON" {
    const ll = try parseResponse(std.testing.allocator,
        \\{"lat":51.5074,"lon":-0.1278}
    );
    try std.testing.expectApproxEqAbs(@as(f64, 51.5074), ll.lat, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -0.1278), ll.lon, 1e-9);
}

test "parseResponse: extra fields ignored" {
    const ll = try parseResponse(std.testing.allocator,
        \\{"status":"success","lat":40.7128,"lon":-74.0060,"city":"New York"}
    );
    try std.testing.expectApproxEqAbs(@as(f64, 40.7128), ll.lat, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -74.0060), ll.lon, 1e-9);
}

test "parseResponse: missing lat" {
    try std.testing.expectError(error.MissingField, parseResponse(std.testing.allocator,
        \\{"lon":1.0}
    ));
}

test "parseResponse: empty object" {
    try std.testing.expectError(error.MissingField, parseResponse(std.testing.allocator,
        \\{}
    ));
}

test "parseResponse: invalid JSON" {
    try std.testing.expectError(error.UnexpectedToken, parseResponse(std.testing.allocator,
        \\"not json"
    ));
}

test {
    std.testing.refAllDecls(@This());
}
