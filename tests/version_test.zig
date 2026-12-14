const std = @import("std");
const version = @import("zig-release").version;

test "a tagged release cannot fall back to zero after a malformed tag" {
    try std.testing.expectError(error.InvalidVersion, version.parseVersion("v1.two.3", "v"));
    const current = try version.parseVersion("release-1.9.9", "release-");
    try std.testing.expectEqual([3]u32{ 1, 10, 0 }, try version.bumpVersion(current, "1.10.0"));
}
