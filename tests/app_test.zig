const std = @import("std");
const cli = @import("zig-release").cli;

test "legacy confirmation cannot be bypassed with finalize flags" {
    try std.testing.expectError(error.InvalidArguments, cli.parseArgsSlice(&.{ "zig-release", "patch", "--yes" }));
    try std.testing.expectError(error.InvalidArguments, cli.parseArgsSlice(&.{ "zig-release", "patch", "--plan", "review.json" }));
}
