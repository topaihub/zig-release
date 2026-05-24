const std = @import("std");

/// Parse a version string like "v1.2.3" or "release-1.2.3" into [3]u32.
/// Strips the tag_prefix (or a leading "v" if no prefix matches).
pub fn parseVersion(s: []const u8, tag_prefix: []const u8) [3]u32 {
    var trimmed = std.mem.trim(u8, s, " \n\r");
    if (tag_prefix.len > 0 and std.mem.startsWith(u8, trimmed, tag_prefix)) {
        trimmed = trimmed[tag_prefix.len..];
    } else if (std.mem.startsWith(u8, trimmed, "v")) {
        trimmed = trimmed[1..];
    }
    var it = std.mem.splitScalar(u8, trimmed, '.');
    return .{
        std.fmt.parseInt(u32, it.next() orelse "0", 10) catch 0,
        std.fmt.parseInt(u32, it.next() orelse "0", 10) catch 0,
        std.fmt.parseInt(u32, it.next() orelse "0", 10) catch 0,
    };
}

/// Bump a version by the given strategy: "major", "minor", "patch",
/// or an explicit version string like "5.0.0".
pub fn bumpVersion(v: [3]u32, bump: []const u8, tag_prefix: []const u8) [3]u32 {
    if (std.mem.eql(u8, bump, "major")) return .{ v[0] + 1, 0, 0 };
    if (std.mem.eql(u8, bump, "minor")) return .{ v[0], v[1] + 1, 0 };
    if (std.mem.eql(u8, bump, "patch")) return .{ v[0], v[1], v[2] + 1 };
    return parseVersion(bump, tag_prefix);
}

/// Format a [3]u32 version as "major.minor.patch".
pub fn formatVersion(alloc: std.mem.Allocator, v: [3]u32) ![]const u8 {
    return std.fmt.allocPrint(alloc, "{d}.{d}.{d}", .{ v[0], v[1], v[2] });
}

/// Format a tag string like "v1.2.3" from prefix + version.
pub fn formatTag(alloc: std.mem.Allocator, tag_prefix: []const u8, v: [3]u32) ![]const u8 {
    return std.fmt.allocPrint(alloc, "{s}{d}.{d}.{d}", .{ tag_prefix, v[0], v[1], v[2] });
}

// --- Tests ---

test "parseVersion trims prefix" {
    try std.testing.expectEqual([3]u32{ 1, 2, 3 }, parseVersion("v1.2.3", "v"));
    try std.testing.expectEqual([3]u32{ 1, 2, 3 }, parseVersion("release-1.2.3", "release-"));
    try std.testing.expectEqual([3]u32{ 0, 0, 0 }, parseVersion("", "v"));
}

test "bumpVersion" {
    try std.testing.expectEqual([3]u32{ 1, 2, 4 }, bumpVersion(.{ 1, 2, 3 }, "patch", "v"));
    try std.testing.expectEqual([3]u32{ 1, 3, 0 }, bumpVersion(.{ 1, 2, 3 }, "minor", "v"));
    try std.testing.expectEqual([3]u32{ 2, 0, 0 }, bumpVersion(.{ 1, 2, 3 }, "major", "v"));
    try std.testing.expectEqual([3]u32{ 5, 0, 0 }, bumpVersion(.{ 1, 2, 3 }, "5.0.0", "v"));
}

test "formatTag" {
    const tag = try formatTag(std.testing.allocator, "v", .{ 2, 1, 0 });
    defer std.testing.allocator.free(tag);
    try std.testing.expectEqualStrings("v2.1.0", tag);
}

test "formatVersion" {
    const ver = try formatVersion(std.testing.allocator, .{ 1, 0, 3 });
    defer std.testing.allocator.free(ver);
    try std.testing.expectEqualStrings("1.0.3", ver);
}
