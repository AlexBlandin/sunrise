# GeoIP Multi-Service + CLI Polish

Improvements to the Zig sunrise port: multi-service GeoIP with median
triangulation, --help flag, and Python-compatible DMS parsing.

## 1. GeoIP Multi-Service Median

Hit 6 services in parallel using `io.async`, take median lat/lon.

| Service | URL | Lat field | Lon field | Notes |
|---------|-----|-----------|-----------|-------|
| ip-api.com | `http://ip-api.com/json/?fields=lat,lon` | `lat` | `lon` | |
| ipinfo.io | `http://ipinfo.io/json` | `loc` (split) | `loc` (split) | `"loc": "51.5,-0.1"` |
| ipwho.is | `http://ipwho.is/` | `latitude` | `longitude` | |
| ipapi.co | `https://ipapi.co/json/` | `latitude` | `longitude` | |
| geojs.io | `https://get.geojs.io/v1/ip/geo.json` | `latitude` | `longitude` | String values |
| reallyfreegeoip.org | `https://reallyfreegeoip.org/json/` | `latitude` | `longitude` | |

Strategy:

- Fire all 6 requests in parallel via `io.async` + defer cancel pattern.
- Each request has its own parse function handling the service's JSON shape.
- Collect successful results into an array.
- If 0 results: return error.
- If 1: use it directly.
- If 2: average.
- If 3+: sort and take median (middle value, or average of two middle values).
- Median is computed independently for lat and lon.

The `lookup` signature stays: `pub fn lookup(gpa: Allocator, io: Io) !LatLon`.

Each service parse function lives in geoip.zig. A single `fetchService` helper
handles the HTTP fetch + parse dispatch.

## 2. CLI: --help Flag

Print usage matching the Python format and exit with code 0:

```
usage: sunrise [--where WHERE] [--when WHEN] [--lat LAT --lon LON] [--simple] [--help]

options:
  --help         Show this help message and exit
  --where WHERE  Where are we? e.g. --where "51d30'26"N 0d7'39"W"
  --when WHEN    What day is it? e.g. --when "1999-12-31"
  --lat LAT      Decimal latitude (use with --lon)
  --lon LON      Decimal longitude (use with --lat)
  --simple       Simpler output, "08:11 16:04" vs "sunrise-emoji 08:11 sunset-emoji 16:04"
```

Triggered by `--help` or `-h`.

## 3. DMS Parser: Match Python Behavior

The Python parser is simpler and handles more separators. Replace the
current Zig DMS parser with the Python's approach:

1. The full `--where` string is split on whitespace into exactly 2 parts.
2. Each part: replace any character that is not a digit, dot, or minus sign
   with a space. This handles degree, prime, double-prime, Unicode variants,
   and any other separator uniformly.
3. Strip leading/trailing spaces, split on whitespace into numeric tokens.
4. If 1 token: decimal degrees.
5. If 2 tokens: degrees + minutes/60.
6. If 3 tokens: degrees + minutes/60 + seconds/3600.
7. After parsing both parts: detect cardinal letters (N/S/E/W) in the
   original strings. If first part has N/S, it's latitude. If first part
   has E/W, swap. S and W negate. No cardinal: assume NE (matching Python
   default `assume_northeast=True`).

This replaces `parseDms`, `parseDmsComponent`, `parseHalf`, and
`normalizeDmsMarkers` with a single simpler implementation.
