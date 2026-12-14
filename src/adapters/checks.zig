//! External release checks are independent CLIs; success is an exit code.
const std = @import("std");

pub fn gate(io: std.Io, a: std.mem.Allocator, args: []const []const u8) !void {
    const result = try std.process.run(a, io, .{
        .argv = args,
        .stdout_limit = .limited(4 * 1024 * 1024),
        .stderr_limit = .limited(1024 * 1024),
    });
    defer a.free(result.stdout);
    defer a.free(result.stderr);
    if (result.term == .exited and result.term.exited == 0) return;
    try std.Io.File.stderr().writeStreamingAll(io, result.stdout);
    try std.Io.File.stderr().writeStreamingAll(io, result.stderr);
    return error.ReleaseCheckFailed;
}
