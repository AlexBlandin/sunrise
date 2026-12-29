# Build modes: use the Zig 0.17 names and default releases to safe

## Convention

Filed from `C:/code/Claude` on 2026-12-18; the rule is in `rules/zig.md` there (Build section).

- Build modes are `debug` and `safe` only. A release is `safe`. `fast` and `small` are not used under normal circumstances; a step that needs one (a benchmark, a size budget, a probe of unchecked behaviour) pins it on that step alone and says why in a comment.
- Zig 0.17 names the modes `debug`, `safe`, `fast`, `small` (`std.lang.Optimize`; flags `--release=safe`, `-Doptimize=safe`). `Debug`, `ReleaseSafe`, `ReleaseFast`, `ReleaseSmall` and `OptimizeMode` are deprecated, to be removed after 0.18.0 (`lib/std/lang.zig` in 0.17.1). `builtin.mode` and `std.debug.runtime_safety` are deprecated too (`zig:migrate`).
- `build.zig` defaults a release to `safe`: `b.standardOptimizeOption(.{ .preferred_optimize_mode = .safe })` gives `debug` for plain `zig build` and `safe` for any `--release`; with `.{}` a bare `--release` exits with "the project does not declare a preferred optimization mode" (`lib/std/Build.zig`, `standardOptimizeOption`, 0.17.1). With a preferred mode std registers `-Drelease` and not `-Doptimize`, so a project that wants `safe` for every step, or wants `-Doptimize` kept, reads the option itself: `b.option(std.lang.Optimize, "optimize", "...") orelse .safe`.
- `@tagName` of a mode now gives `"safe"`, not `"ReleaseSafe"`; where the string is recorded or compared (benchmark headers, baselines), decide which spelling the record keeps.

Line numbers are from the working tree on 2026-12-18. Vendored and reference code (`references/`, `vendor/`, `deps/`) is out of scope.

## Findings in this repository
- `build.zig.zon` pins `minimum_zig_version = "0.16.0"`, below the 0.17 floor, so the new names are not available here until the project is migrated (`zig:migrate`).
- `build.zig:5`: `b.standardOptimizeOption(.{})` declares no preferred mode. On 0.16 the value is `.ReleaseSafe`; after the migration, `.safe`.
- No other mode name, and no use of `fast` or `small`, found in first-party code. The working tree had 7 uncommitted paths when this was filed.
