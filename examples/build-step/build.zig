const std = @import("std");
const release = @import("zig-release");

pub fn build(b: *std.Build) void {
    release.addReleaseStep(b, b.dependency("zig-release", .{}), .{});
}
