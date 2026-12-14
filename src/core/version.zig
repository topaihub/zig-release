const std = @import("std");

/// A release tag must start with its configured prefix. Explicit versions use "".
pub fn parseVersion(s: []const u8, tag_prefix: []const u8) ![3]u32 {
    if (!std.mem.startsWith(u8, s, tag_prefix)) return error.InvalidVersion;
    var it = std.mem.splitScalar(u8, s[tag_prefix.len..], '.');
    var out: [3]u32 = undefined;
    for (&out) |*part| {
        const field = it.next() orelse return error.InvalidVersion;
        if (field.len == 0 or (field.len > 1 and field[0] == '0')) return error.InvalidVersion;
        for (field) |c| if (!std.ascii.isDigit(c)) return error.InvalidVersion;
        part.* = std.fmt.parseInt(u32, field, 10) catch return error.InvalidVersion;
    }
    if (it.next() != null) return error.InvalidVersion;
    return out;
}

/// Bump a version by the given strategy: "major", "minor", "patch",
/// or an explicit version string like "5.0.0".
pub fn bumpVersion(v: [3]u32, bump: []const u8) ![3]u32 {
    const names = [_][]const u8{ "major", "minor", "patch" };
    for (names, 0..) |name, i| {
        if (!std.mem.eql(u8, bump, name)) continue;
        var out = v;
        out[i] = try std.math.add(u32, v[i], 1);
        @memset(out[i + 1 ..], 0);
        return out;
    }
    const out = try parseVersion(bump, "");
    if (std.mem.order(u32, &out, &v) != .gt) return error.VersionMustIncrease;
    return out;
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
    try std.testing.expectEqual([3]u32{ 1, 2, 3 }, try parseVersion("v1.2.3", "v"));
    try std.testing.expectEqual([3]u32{ 1, 2, 3 }, try parseVersion("release-1.2.3", "release-"));
    try std.testing.expectError(error.InvalidVersion, parseVersion("", "v"));
}

test "bumpVersion" {
    const current = [3]u32{ 1, 2, 3 };
    try std.testing.expectEqual([3]u32{ 1, 2, 4 }, try bumpVersion(current, "patch"));
    try std.testing.expectEqual([3]u32{ 1, 3, 0 }, try bumpVersion(current, "minor"));
    try std.testing.expectEqual([3]u32{ 2, 0, 0 }, try bumpVersion(current, "major"));
    try std.testing.expectEqual([3]u32{ 5, 0, 0 }, try bumpVersion(current, "5.0.0"));
    for ([_][]const u8{ "", "junk", "1.2", "2.0.0.1", "3..1", "v2.0.0", " 2.0.0", "+2.0.0", "2.0.0-rc", "02.1.0", "2.1_0.0", "4294967296.0.0" }) |bad| {
        try std.testing.expectError(error.InvalidVersion, bumpVersion(current, bad));
    }
    for ([_][]const u8{ "1.2.3", "1.2.2", "1.1.99", "0.9.9" }) |bad| {
        try std.testing.expectError(error.VersionMustIncrease, bumpVersion(current, bad));
    }
    for ([_][]const u8{ "patch", "minor", "major" }) |kind| {
        try std.testing.expectError(error.Overflow, bumpVersion(@splat(std.math.maxInt(u32)), kind));
    }
    try std.testing.expectError(error.InvalidVersion, parseVersion("v1.2.3", "release-"));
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
