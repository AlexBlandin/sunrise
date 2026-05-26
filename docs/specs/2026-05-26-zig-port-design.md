# Zig Port of Sunrise -- NOAA Almanac Calculator

Zig 0.16.0 port of the Python sunrise/sunset calculator. Ports the NOAA almanac
algorithm, GeoIP location lookup, system timezone handling, and CLI interface.
Does not port Skyfield ephemeris, test rig comparison, or day-length analysis.

## Scope

**In scope:**

- NOAA Almanac for Computers (1990) sunrise/sunset algorithm
- GeoIP location via HTTP (ip-api.com), with fallback to CLI coordinates
- System timezone detection (Windows + POSIX)
- DMS coordinate parsing ("51d30'26"N 0d7'39"W" -> decimal lat/lon)
- CLI with `--where`, `--lat`/`--lon`, `--when`, `--simple` flags
- Output matching the Python format (emoji default, plain with --simple)

**Out of scope:**

- Skyfield ephemeris (`correct.py`)
- Day-length analysis (`daylen.py`)
- Test rig cross-comparison (`test_rig.py`)
- `whenever` library equivalent (use system APIs directly)

## Module Structure

```
build.zig
build.zig.zon
src/
  main.zig       -- CLI entry point, arg parsing, DMS parsing, output formatting
  noaa.zig       -- NOAA almanac algorithm (pure math, no I/O, no allocations)
  geoip.zig      -- HTTP GeoIP lookup via std.http.Client
  localtime.zig  -- System timezone, UTC-to-local conversion, date helpers
```

## noaa.zig -- NOAA Almanac Algorithm

Pure math module. No I/O, no allocations.

### Types

```zig
pub const SunEvent = union(enum) {
    time: f64,       // UTC fractional hours since midnight (0.0--24.0)
    never_rises,
    never_sets,
};
```

### Functions

```zig
pub fn sunrise(lat: f64, lon: f64, day_of_year: u16, rising: bool) SunEvent
```

Implements the USNO Nautical Almanac algorithm (Almanac for Computers, 1990).
Reference: https://www.edwilliams.org/sunrise_sunset_algorithm.htm

**Algorithm steps:**

1. Convert longitude to hour value, compute approximate time:
   `lng_hour = lon / 15`, `t = doy + ((6 or 18) - lng_hour) / 24`

2. Sun's mean anomaly: `M = 0.9856 * t - 3.289`

3. Sun's true longitude:
   `L = M + 1.916 * sin(M) + 0.020 * sin(2M) + 282.634`, mod 360

4. Sun's right ascension:
   `RA = atan(0.91764 * tan(L))`, mod 360, quadrant-corrected to match L

5. Convert RA to hours: `RA /= 15`

6. Sun's declination: `sin_dec = 0.39782 * sin(L)`, `cos_dec = cos(asin(sin_dec))`

7. Local hour angle:
   `cos_H = (cos(zenith) - sin_dec * sin(lat)) / (cos_dec * cos(lat))`
   - If `cos_H > 1`: sun never rises (return `never_rises`)
   - If `cos_H < -1`: sun never sets (return `never_sets`)

8. Convert H to hours: `H = acos(cos_H)` in degrees.
   Rising: `H = 360 - H`. Then `H /= 15`.

9. Local mean time: `T = H + RA - 0.06571 * t - 6.622`

10. UTC: `UT = T - lng_hour`, mod 24

**Constants:**

- Zenith: 90 degrees 50 minutes = `90 + 50/60` degrees (upper limb tangent to horizon)

### Tests

Known-value tests against the Python implementation for:

- London (51.5074 N, 0.1278 W), summer solstice 2024
- London, winter solstice 2024
- Tromso Norway (69.65 N, 18.96 E), polar day (never sets)
- Tromso Norway, polar night (never rises)
- Equator (0, 0), equinox (roughly equal day/night)

Tolerance: within 1 minute of the Python `approx()` output (they should be identical since it's the same algorithm).

## geoip.zig -- GeoIP Location Lookup

### Types

```zig
pub const LatLon = struct {
    lat: f64,
    lon: f64,
};
```

### Functions

```zig
pub fn lookup(allocator: Allocator, io: Io) !LatLon
```

Hits `http://ip-api.com/json/?fields=lat,lon` via `std.http.Client.fetch`.
Parses the JSON response to extract `lat` and `lon` float fields using `std.json`.

Error cases:

- Network unreachable / connection refused -> returns error
- Non-200 HTTP status -> returns error
- Malformed JSON / missing fields -> returns error

The caller (main.zig) handles fallback: if GeoIP fails and no `--where`/`--lat`/`--lon`
was provided, print a diagnostic and exit.

### Tests

Mock-style: test the JSON parsing logic with known JSON strings.
The actual HTTP call is not unit-tested (requires network).

## localtime.zig -- Timezone and Date Helpers

### UTC Offset

```zig
pub fn utcOffsetSeconds(allocator: Allocator, io: Io) !i32
```

Returns the current system UTC offset in seconds (e.g., +3600 for UTC+1, -18000 for UTC-5).
Takes `allocator` and `io` because the POSIX path may need to read `/etc/localtime`.

**Windows implementation:** Calls `GetTimeZoneInformation` from kernel32.dll.
Uses the `Bias` + `DaylightBias` or `StandardBias` fields depending on whether
DST is active. The Windows API returns bias in minutes (UTC = local + bias),
so we negate and multiply by 60 to get offset-from-UTC in seconds.

**POSIX implementation:** Reads the `TZ` environment variable. If set, parses
the offset from the POSIX TZ string. Otherwise, reads `/etc/localtime` as
a TZif file via `std.tz.Tz.parse` and finds the applicable transition for
the current timestamp.

### UTC-to-Local Conversion

```zig
pub fn utcHoursToLocal(utc_hours: f64, offset_seconds: i32) struct { hours: u8, minutes: u8 }
```

Converts fractional UTC hours (from the NOAA algorithm) to local HH:MM.
Applies the UTC offset, rounds to nearest minute, handles day wraparound.

### Date Helpers

```zig
pub fn dayOfYear(year: u16, month: u4, day: u5) u16
pub fn dayOfWeek(year: u16, month: u4, day: u5) u3  // 0=Monday..6=Sunday
pub fn dayOrdinal(day: u5) []const u8                // "st", "nd", "rd", "th"

pub const month_names = [12][]const u8{ "January", "February", ... };
pub const weekday_names = [7][]const u8{ "Monday", "Tuesday", ... };
```

`dayOfYear`: standard formula using cumulative month lengths, with leap year handling.

`dayOfWeek`: Tomohiko Sakamoto's algorithm (or Zeller's congruence).

`dayOrdinal`: pattern-match on day number for English ordinal suffix.

### Current Date/Time

```zig
pub const Date = struct {
    year: u16,
    month: u4,  // 1..12
    day: u5,    // 1..31
};

pub const DateTime = struct {
    date: Date,
    hours: u8,
    minutes: u8,
    seconds: u8,
    utc_offset_seconds: i32,
};

pub fn now(io: Io) !DateTime
```

Gets the current local date and time. On all platforms, uses
`Io.Clock.real.now(io)` to get the current UNIX timestamp, then applies
`utcOffsetSeconds()` to convert to local time, then breaks into
year/month/day/hour/minute/second.

### Parse Date String

```zig
pub fn parseDate(s: []const u8) !Date
```

Parses `YYYY-MM-DD` format. Returns error on invalid format or out-of-range values.

### Tests

- `dayOfYear`: known values (Jan 1 = 1, Dec 31 = 365/366)
- `dayOfWeek`: known dates (e.g., 2026-05-26 = Monday)
- `dayOrdinal`: 1st, 2nd, 3rd, 4th, 11th, 12th, 13th, 21st, 22nd, 23rd
- `utcHoursToLocal`: various offsets, including negative, wrapping past midnight
- `parseDate`: valid and invalid strings

## main.zig -- CLI Entry Point

Uses Juicy Main (`pub fn main(init: std.process.Init) !void`).

### Argument Parsing

Manual parsing of `init.minimal.args` (skip argv[0]):

| Flag | Type | Default | Description |
|------|------|---------|-------------|
| `--where` | string | (GeoIP) | DMS coordinates, e.g. `"51d30'26"N 0d7'39"W"` |
| `--lat` | float | (GeoIP) | Decimal latitude |
| `--lon` | float | (GeoIP) | Decimal longitude |
| `--when` | string | (today) | Date as YYYY-MM-DD |
| `--simple` | flag | false | Plain output without emoji |

`--where` and `--lat`/`--lon` are mutually exclusive. If neither is provided,
GeoIP is attempted. If GeoIP fails, exit with an error message suggesting
`--lat`/`--lon`.

### DMS Parsing

```zig
fn parseDms(coord: []const u8) !LatLon
```

Parses a DMS coordinate string. The string contains two space-separated
components (lat and lon). Each component has degrees, optional minutes,
optional seconds, and an optional cardinal direction (N/S/E/W).

Supported formats:

- `51d30'26"N 0d7'39"W` (DMS with Unicode or ASCII degree/minute/second marks)
- `51.5074N 0.1278W` (decimal degrees with cardinal)
- `51.5074 -0.1278` (decimal degrees, sign indicates hemisphere)

### Output

```zig
fn formatOutput(
    writer: anytype,
    rise: noaa.SunEvent,
    set: noaa.SunEvent,
    date: localtime.Date,
    timestamp: i64,
    utc_offset: i32,
    simple: bool,
) !void
```

Formats and writes the output line:

```
sunrise-emoji HH:MM | sunset-emoji HH:MM | Weekday the DDth of Month | YYYY-MM-DD | UNIX: ~TIMESTAMP
```

With `--simple`:

```
HH:MM HH:MM | Weekday the DDth of Month | YYYY-MM-DD | UNIX: ~TIMESTAMP
```

Handles `never_rises` / `never_sets` for polar regions.

### Flow

1. Parse CLI arguments
2. Resolve location: `--lat`/`--lon` > `--where` (parsed) > GeoIP
3. Resolve date: `--when` (parsed) > system date
4. Get UTC offset from system
5. Compute day-of-year from date
6. Call `noaa.sunrise(lat, lon, doy, true)` and `noaa.sunrise(lat, lon, doy, false)`
7. Convert results to local time
8. Format and print

## build.zig

Standard executable build:

```zig
const exe = b.addExecutable(.{
    .name = "sunrise",
    .root_source_file = b.path("src/main.zig"),
    .target = target,
    .optimize = optimize,
});
b.installArtifact(exe);
```

Plus a `test` step that runs tests from all source files.

## build.zig.zon

```zig
.{
    .name = .{ "sunrise" },
    .version = "2.0.1",
    .fingerprint = ...,
    .minimum_zig_version = "0.16.0",
    .paths = .{ "build.zig", "build.zig.zon", "src" },
}
```

No external dependencies. Version matches the Python project.

## Style: TigerStyle

All Zig code follows TigerStyle conventions:

- **Assertions**: minimum two per non-trivial function. Assert function arguments,
  return values, pre/postconditions. Assert both positive and negative space.
- **Function size**: hard limit of 70 lines per function.
- **Naming**: units/qualifiers last, sorted by descending significance
  (e.g. `offset_seconds_utc` not `utc_offset_seconds`). Do not abbreviate.
  Equal-length related names where possible. Infuse names with meaning
  (e.g. `gpa` and `arena` not `allocator`).
- **Explicitly-sized types**: `u16` for year, `u4` for month, `u5` for day,
  `f64` for lat/lon and trig, `i32` for UTC offset seconds.
- **Comments**: sentences with full stops. Say why, not what.
- **Control flow**: simple, explicit. No recursion. Split compound booleans
  into nested `if/else`. State invariants positively.
- **Style**: `zig fmt`, 4-space indent, 100-column hard limit.
- **Dependencies**: zero external. Everything uses `std`.
