const std = @import("std");
const math = std.math;
const Allocator = std.mem.Allocator;

// --- Types ---

pub const LatLon = struct {
    lat: f64,
    lon: f64,
};

// --- Service definitions ---

const Service = enum {
    ip_api,
    ipinfo,
    ipwho,
    ipapi_co,
    geojs,
    reallyfreegeoip,
};

const service_urls = std.EnumArray(Service, []const u8).init(.{
    .ip_api = "http://ip-api.com/json/?fields=lat,lon",
    .ipinfo = "http://ipinfo.io/json",
    .ipwho = "http://ipwho.is/",
    .ipapi_co = "https://ipapi.co/json/",
    .geojs = "https://get.geojs.io/v1/ip/geo.json",
    .reallyfreegeoip = "https://reallyfreegeoip.org/json/",
});

// --- Per-service JSON parse structs ---

// ip-api.com: {"lat": f64, "lon": f64}
const IpApiRaw = struct {
    lat: f64 = math.nan(f64),
    lon: f64 = math.nan(f64),
};

// ipwho.is, ipapi.co, reallyfreegeoip.org: {"latitude": f64, "longitude": f64}
const LatLonRaw = struct {
    latitude: f64 = math.nan(f64),
    longitude: f64 = math.nan(f64),
};

// geojs.io: {"latitude": "51.5", "longitude": "0.6"} -- strings
const GeoJsRaw = struct {
    latitude: []const u8 = "",
    longitude: []const u8 = "",
};

// --- Per-service parsers ---

fn parseIpApi(gpa: Allocator, body: []const u8) !LatLon {
    const parsed = try std.json.parseFromSlice(IpApiRaw, gpa, body, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    const raw = parsed.value;
    if (math.isNan(raw.lat) or math.isNan(raw.lon)) return error.MissingField;
    if (raw.lat < -90.0 or raw.lat > 90.0) return error.InvalidCoord;
    if (raw.lon < -180.0 or raw.lon > 180.0) return error.InvalidCoord;
    return .{ .lat = raw.lat, .lon = raw.lon };
}

fn parseIpInfo(gpa: Allocator, body: []const u8) !LatLon {
    // {"loc": "lat,lon"} -- string field, split on comma
    const LocRaw = struct { loc: []const u8 = "" };
    const parsed = try std.json.parseFromSlice(LocRaw, gpa, body, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    const loc = parsed.value.loc;
    const comma = std.mem.indexOfScalar(u8, loc, ',') orelse return error.MissingField;
    const lat = try std.fmt.parseFloat(f64, loc[0..comma]);
    const lon = try std.fmt.parseFloat(f64, loc[comma + 1 ..]);
    if (lat < -90.0 or lat > 90.0) return error.InvalidCoord;
    if (lon < -180.0 or lon > 180.0) return error.InvalidCoord;
    return .{ .lat = lat, .lon = lon };
}

fn parseLatLonFields(gpa: Allocator, body: []const u8) !LatLon {
    const parsed = try std.json.parseFromSlice(LatLonRaw, gpa, body, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    const raw = parsed.value;
    if (math.isNan(raw.latitude) or math.isNan(raw.longitude)) return error.MissingField;
    if (raw.latitude < -90.0 or raw.latitude > 90.0) return error.InvalidCoord;
    if (raw.longitude < -180.0 or raw.longitude > 180.0) return error.InvalidCoord;
    return .{ .lat = raw.latitude, .lon = raw.longitude };
}

fn parseGeoJs(gpa: Allocator, body: []const u8) !LatLon {
    const parsed = try std.json.parseFromSlice(GeoJsRaw, gpa, body, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    const raw = parsed.value;
    if (raw.latitude.len == 0 or raw.longitude.len == 0) return error.MissingField;
    const lat = try std.fmt.parseFloat(f64, raw.latitude);
    const lon = try std.fmt.parseFloat(f64, raw.longitude);
    if (lat < -90.0 or lat > 90.0) return error.InvalidCoord;
    if (lon < -180.0 or lon > 180.0) return error.InvalidCoord;
    return .{ .lat = lat, .lon = lon };
}

// --- Single-service fetch ---

fn fetchService(client: *std.http.Client, gpa: Allocator, service: Service) ?LatLon {
    const url = service_urls.get(service);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();

    const result = client.fetch(.{
        .location = .{ .url = url },
        .response_writer = &aw.writer,
    }) catch return null;

    if (result.status != .ok) return null;

    const body = aw.written();

    const ll: LatLon = switch (service) {
        .ip_api => parseIpApi(gpa, body),
        .ipinfo => parseIpInfo(gpa, body),
        .ipwho, .ipapi_co, .reallyfreegeoip => parseLatLonFields(gpa, body),
        .geojs => parseGeoJs(gpa, body),
    } catch return null;

    return ll;
}

// --- Median helper ---

fn median(values: []f64) f64 {
    std.sort.pdq(f64, values, {}, std.sort.asc(f64));
    const n = values.len;
    if (n % 2 == 1) return values[n / 2];
    return (values[n / 2 - 1] + values[n / 2]) / 2.0;
}

// --- Main lookup ---

pub fn lookup(gpa: Allocator, io: std.Io) !LatLon {
    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();

    // fetchService returns ?LatLon -- Future(?LatLon).await/.cancel return ?LatLon,
    // not an error union, so no catch is needed or valid.
    var t_ip_api = io.async(fetchService, .{ &client, gpa, .ip_api });
    defer _ = t_ip_api.cancel(io);
    var t_ipinfo = io.async(fetchService, .{ &client, gpa, .ipinfo });
    defer _ = t_ipinfo.cancel(io);
    var t_ipwho = io.async(fetchService, .{ &client, gpa, .ipwho });
    defer _ = t_ipwho.cancel(io);
    var t_ipapi_co = io.async(fetchService, .{ &client, gpa, .ipapi_co });
    defer _ = t_ipapi_co.cancel(io);
    var t_geojs = io.async(fetchService, .{ &client, gpa, .geojs });
    defer _ = t_geojs.cancel(io);
    var t_reallyfreegeoip = io.async(fetchService, .{ &client, gpa, .reallyfreegeoip });
    defer _ = t_reallyfreegeoip.cancel(io);

    const results = [_]?LatLon{
        t_ip_api.await(io),
        t_ipinfo.await(io),
        t_ipwho.await(io),
        t_ipapi_co.await(io),
        t_geojs.await(io),
        t_reallyfreegeoip.await(io),
    };

    var lats: [6]f64 = undefined;
    var lons: [6]f64 = undefined;
    var count: usize = 0;

    for (results) |maybe| {
        if (maybe) |ll| {
            lats[count] = ll.lat;
            lons[count] = ll.lon;
            count += 1;
        }
    }

    if (count == 0) return error.AllServicesFailed;

    return .{
        .lat = median(lats[0..count]),
        .lon = median(lons[0..count]),
    };
}

// --- Tests ---

test "parseIpApi: valid JSON" {
    const ll = try parseIpApi(std.testing.allocator,
        \\{"lat":51.5074,"lon":-0.1278}
    );
    try std.testing.expectApproxEqAbs(@as(f64, 51.5074), ll.lat, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -0.1278), ll.lon, 1e-9);
}

test "parseIpApi: extra fields ignored" {
    const ll = try parseIpApi(std.testing.allocator,
        \\{"status":"success","lat":40.7128,"lon":-74.0060,"city":"New York"}
    );
    try std.testing.expectApproxEqAbs(@as(f64, 40.7128), ll.lat, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -74.0060), ll.lon, 1e-9);
}

test "parseIpApi: missing lat" {
    try std.testing.expectError(error.MissingField, parseIpApi(std.testing.allocator,
        \\{"lon":1.0}
    ));
}

test "parseIpApi: empty object" {
    try std.testing.expectError(error.MissingField, parseIpApi(std.testing.allocator,
        \\{}
    ));
}

test "parseIpApi: invalid JSON" {
    try std.testing.expectError(error.UnexpectedToken, parseIpApi(std.testing.allocator,
        \\"not json"
    ));
}

test "parseIpInfo: valid loc string" {
    const ll = try parseIpInfo(std.testing.allocator,
        \\{"ip":"1.2.3.4","city":"London","loc":"51.5074,-0.1278"}
    );
    try std.testing.expectApproxEqAbs(@as(f64, 51.5074), ll.lat, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -0.1278), ll.lon, 1e-9);
}

test "parseIpInfo: missing loc" {
    try std.testing.expectError(error.MissingField, parseIpInfo(std.testing.allocator,
        \\{"ip":"1.2.3.4"}
    ));
}

test "parseIpInfo: loc without comma" {
    try std.testing.expectError(error.MissingField, parseIpInfo(std.testing.allocator,
        \\{"loc":"51.5074"}
    ));
}

test "parseGeoJs: string latitude and longitude" {
    const ll = try parseGeoJs(std.testing.allocator,
        \\{"ip":"1.2.3.4","latitude":"51.5074","longitude":"-0.1278"}
    );
    try std.testing.expectApproxEqAbs(@as(f64, 51.5074), ll.lat, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -0.1278), ll.lon, 1e-9);
}

test "parseGeoJs: missing fields" {
    try std.testing.expectError(error.MissingField, parseGeoJs(std.testing.allocator,
        \\{"ip":"1.2.3.4"}
    ));
}

test "median: odd count" {
    var vals = [_]f64{ 3.0, 1.0, 2.0 };
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), median(&vals), 1e-9);
}

test "median: even count" {
    var vals = [_]f64{ 4.0, 1.0, 3.0, 2.0 };
    try std.testing.expectApproxEqAbs(@as(f64, 2.5), median(&vals), 1e-9);
}

test "median: single value" {
    var vals = [_]f64{42.0};
    try std.testing.expectApproxEqAbs(@as(f64, 42.0), median(&vals), 1e-9);
}

test "median: six values" {
    var vals = [_]f64{ 10.0, 20.0, 30.0, 40.0, 50.0, 60.0 };
    try std.testing.expectApproxEqAbs(@as(f64, 35.0), median(&vals), 1e-9);
}

test {
    std.testing.refAllDecls(@This());
}
