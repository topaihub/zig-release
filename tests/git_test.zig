const std = @import("std");
const git = @import("zig-release").git;

test "git runRaw returns stdout for success" {
    const result = try git.runRaw(std.testing.io, std.testing.allocator, &.{ "--version" });
    defer std.testing.allocator.free(result.stdout);
    defer std.testing.allocator.free(result.stderr);

    try std.testing.expectEqual(@as(u8, 0), result.exit_code);
    try std.testing.expect(result.stdout.len > 0);
}

test "git runRaw preserves stderr and exit code on failure" {
    const result = try git.runRaw(std.testing.io, std.testing.allocator, &.{ "not-a-real-subcommand" });
    defer std.testing.allocator.free(result.stdout);
    defer std.testing.allocator.free(result.stderr);

    try std.testing.expect(result.exit_code != 0);
    try std.testing.expect(result.stderr.len > 0);
}
