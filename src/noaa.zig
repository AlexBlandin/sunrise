const std = @import("std");
const math = std.math;

pub const SunEvent = union(enum) {
    /// UTC fractional hours since midnight (0.0 to 24.0).
    time: f64,
    never_rises,
    never_sets,
};

/// Zenith: upper limb of the Sun is tangent to the horizon (90 degrees 50').
const zenith_deg: f64 = 90.0 + 50.0 / 60.0;

/// Implement the USNO Nautical Almanac algorithm (Almanac for Computers, 1990).
/// latitude and longitude in degrees. day_of_year in 1..=366.
/// Returns UTC fractional hours (0.0..24.0), never_rises, or never_sets.
pub fn calculate(latitude: f64, longitude: f64, day_of_year: u16, rising: bool) SunEvent {
    std.debug.assert(day_of_year >= 1 and day_of_year <= 366);

    const doy: f64 = @floatFromInt(day_of_year);

    // Step 1: longitude hour, approximate time
    const lng_hour = longitude / 15.0;
    const t_offset: f64 = if (rising) 6.0 else 18.0;
    const t = doy + (t_offset - lng_hour) / 24.0;

    // Step 2: Sun's mean anomaly
    const m_deg = 0.9856 * t - 3.289;

    // Step 3: Sun's true longitude, mod 360
    const m_rad = math.degreesToRadians(m_deg);
    const l_deg = @mod(m_deg + 1.916 * @sin(m_rad) + 0.020 * @sin(2.0 * m_rad) + 282.634, 360.0);

    // Step 4a: Right ascension
    const l_rad = math.degreesToRadians(l_deg);
    var ra_deg = @mod(math.radiansToDegrees(math.atan(0.91764 * @tan(l_rad))), 360.0);

    // Step 4b: RA must be in the same quadrant as L
    const l_quad = 90.0 * @floor(l_deg / 90.0);
    const ra_quad = 90.0 * @floor(ra_deg / 90.0);
    ra_deg += l_quad - ra_quad;

    // Step 4c: RA in hours
    const ra_hours = ra_deg / 15.0;

    // Step 5: Declination
    const sin_dec = 0.39782 * @sin(l_rad);
    const cos_dec = @cos(math.asin(sin_dec));

    // Step 6: Local hour angle
    const zenith_rad = math.degreesToRadians(zenith_deg);
    const lat_rad = math.degreesToRadians(latitude);
    const cos_h = (@cos(zenith_rad) - sin_dec * @sin(lat_rad)) / (cos_dec * @cos(lat_rad));

    if (cos_h > 1.0) return .never_rises;
    if (cos_h < -1.0) return .never_sets;

    // Step 7: H in degrees, convert to hours
    var h_deg = math.radiansToDegrees(math.acos(cos_h));
    if (rising) h_deg = 360.0 - h_deg;
    const h_hours = h_deg / 15.0;

    // Step 8: Local mean time
    const local_t = h_hours + ra_hours - 0.06571 * t - 6.622;

    // Step 9: UTC, mod 24
    const ut = @mod(local_t - lng_hour, 24.0);

    std.debug.assert(ut >= 0.0 and ut < 24.0);
    return .{ .time = ut };
}

// --- Tests ---

fn expectTime(event: SunEvent, expected: f64) !void {
    const tolerance = 0.0003;
    switch (event) {
        .time => |t| try std.testing.expectApproxEqAbs(expected, t, tolerance),
        .never_rises => return error.UnexpectedNeverRises,
        .never_sets => return error.UnexpectedNeverSets,
    }
}

test "London summer rise" {
    try expectTime(calculate(51.5074, -0.1278, 172, true), 3.7155257211);
}

test "London summer set" {
    try expectTime(calculate(51.5074, -0.1278, 172, false), 20.3574295259);
}

test "London winter rise" {
    try expectTime(calculate(51.5074, -0.1278, 356, true), 8.0690804854);
}

test "London winter set" {
    try expectTime(calculate(51.5074, -0.1278, 356, false), 15.8975510955);
}

test "Equator equinox rise" {
    try expectTime(calculate(0.0, 0.0, 80, true), 6.0679618308);
}

test "Equator equinox set" {
    try expectTime(calculate(0.0, 0.0, 80, false), 18.1765913503);
}

test "NYC summer rise" {
    try expectTime(calculate(40.7128, -74.0060, 172, true), 9.4144090396);
}

test "NYC summer set" {
    try expectTime(calculate(40.7128, -74.0060, 172, false), 0.5103649089);
}

test "Tromso polar day never sets" {
    const result = calculate(69.65, 18.96, 172, false);
    try std.testing.expect(result == .never_sets);
}

test "Tromso polar day never rises (rising=true gives never_sets too)" {
    // During polar day, both rising and setting queries hit the never_sets branch
    const result = calculate(69.65, 18.96, 172, true);
    try std.testing.expect(result == .never_sets);
}

test "Tromso polar night never rises" {
    const result = calculate(69.65, 18.96, 356, true);
    try std.testing.expect(result == .never_rises);
}

test "Tromso polar night never rises (setting=false also never_rises)" {
    const result = calculate(69.65, 18.96, 356, false);
    try std.testing.expect(result == .never_rises);
}
