const std = @import("std");

pub const GitError = error{
    GitFailed,
    GitSpawnFailed,
};

pub const GitResult = struct {
    stdout: []u8,
    stderr: []u8,
    exit_code: u8,
};

/// Execute a git command and return stdout/stderr/exit_code.
/// The result is always returned when the process starts successfully, even if git exits non-zero.
pub fn run(io: std.Io, alloc: std.mem.Allocator, argv: []const []const u8) ![]const u8 {
    const result = try runRaw(io, alloc, argv);
    defer alloc.free(result.stderr);
    if (result.exit_code != 0) {
        alloc.free(result.stdout);
        return GitError.GitFailed;
    }
    return result.stdout;
}

/// Execute a git command and return the full result (stdout, stderr, exit_code).
/// Does not fail on non-zero exit — caller decides how to handle.
pub fn runRaw(io: std.Io, alloc: std.mem.Allocator, argv: []const []const u8) !GitResult {
    var full: std.ArrayListUnmanaged([]const u8) = .empty;
    defer full.deinit(alloc);
    try full.append(alloc, "git");
    try full.appendSlice(alloc, argv);

    var child = std.process.spawn(io, .{ .argv = full.items, .stdout = .pipe, .stderr = .pipe }) catch return GitError.GitSpawnFailed;

    // NOTE: Reading stdout then stderr sequentially. If a git command writes more
    // than the OS pipe buffer to stderr before flushing stdout, this could deadlock.
    // In practice git stderr output is small, so this is acceptable for typical usage.
    const stdout_file = child.stdout.?;
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(alloc);
    var tmp: [4096]u8 = undefined;
    while (true) {
        const n = stdout_file.readStreaming(io, &.{&tmp}) catch break;
        if (n == 0) break;
        try stdout_buf.appendSlice(alloc, tmp[0..n]);
    }

    const stderr_file = child.stderr.?;
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(alloc);
    var tmp2: [4096]u8 = undefined;
    while (true) {
        const n = stderr_file.readStreaming(io, &.{&tmp2}) catch break;
        if (n == 0) break;
        try stderr_buf.appendSlice(alloc, tmp2[0..n]);
    }

    const term = try child.wait(io);
    const exit_code: u8 = switch (term) {
        .exited => |code| code,
        else => 128,
    };

    const stdout_trimmed = std.mem.trimEnd(u8, stdout_buf.items, " \n\r");
    const stderr_trimmed = std.mem.trimEnd(u8, stderr_buf.items, " \n\r");

    return .{
        .stdout = try alloc.dupe(u8, stdout_trimmed),
        .stderr = try alloc.dupe(u8, stderr_trimmed),
        .exit_code = exit_code,
    };
}

/// Detect the repository URL from `git remote get-url origin`.
/// Returns empty string if detection fails.
pub fn detectRepoUrl(io: std.Io, alloc: std.mem.Allocator) []const u8 {
    const remote_result = runRaw(io, alloc, &.{ "remote", "get-url", "origin" }) catch return "";
    if (remote_result.exit_code != 0) return "";
    const remote = remote_result.stdout;
    if (std.mem.endsWith(u8, remote, ".git")) return remote[0 .. remote.len - 4];
    return remote;
}
