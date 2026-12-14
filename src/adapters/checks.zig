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
    @import("../diagnostics.zig").child(if (std.mem.eql(u8, args[1], "verify")) "zig-publish" else "zig-wiki", if (result.term == .exited) result.term.exited else 128, null, result.stderr);
    const stderr = std.Io.File.stderr();
    stderr.writeStreamingAll(io, result.stdout) catch {};
    stderr.writeStreamingAll(io, result.stderr) catch {};
    return error.ReleaseCheckFailed;
}

fn brokenStderr(userdata: ?*anyopaque, op: std.Io.Operation) std.Io.Cancelable!std.Io.Operation.Result {
    if (op == .file_write_streaming and op.file_write_streaming.file.handle == std.Io.File.stderr().handle) {
        return .{ .file_write_streaming = error.BrokenPipe };
    }
    return std.testing.io.vtable.operate(userdata, op);
}

test "failed check remains the primary error when stderr is broken" {
    const io = std.testing.io;
    var vtable = io.vtable.*;
    vtable.operate = brokenStderr;
    try std.testing.expectError(error.ReleaseCheckFailed, gate(
        .{ .userdata = io.userdata, .vtable = &vtable },
        std.testing.allocator,
        &.{ "git", "not-a-real-subcommand" },
    ));
}
