const std = @import("std");
const noaa = @import("noaa.zig");
const localtime = @import("localtime.zig");
const geoip = @import("geoip.zig");

pub fn main(init: std.process.Init) !void {
    _ = init;
}

test {
    std.testing.refAllDecls(@This());
    _ = noaa;
    _ = localtime;
    _ = geoip;
}
