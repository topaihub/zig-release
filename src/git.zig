const std = @import("std");

pub const GitError = error{
    GitFailed,
    GitSpawnFailed,
};

pub const GitResult = struct {
    stdout: []const u8,
    stderr: []const u8,
    exit_code: u8,
};

/// Execute a git command and return stdout/stderr/exit_code.
/// Returns a trimmed stdout on success (exit code 0).
/// On non-zero exit, returns GitFailed with diagnostic context available via runRaw.
pub fn run(io: std.Io, alloc: std.mem.Allocator, argv: []const []const u8) ![]const u8 {
    const result = try runRaw(io, alloc, argv);
    if (result.exit_code != 0) return GitError.GitFailed;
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

    // Read stdout
    const stdout_file = child.stdout.?;
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    var tmp: [4096]u8 = undefined;
    while (true) {
        const n = stdout_file.readStreaming(io, &.{&tmp}) catch break;
        if (n == 0) break;
        try stdout_buf.appendSlice(alloc, tmp[0..n]);
    }

    // Read stderr
    const stderr_file = child.stderr.?;
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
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

    return .{
        .stdout = std.mem.trim(u8, stdout_buf.items, " \n\r"),
        .stderr = std.mem.trim(u8, stderr_buf.items, " \n\r"),
        .exit_code = exit_code,
    };
}

/// Detect the repository URL from `git remote get-url origin`.
/// Returns empty string if detection fails.
pub fn detectRepoUrl(io: std.Io, alloc: std.mem.Allocator) []const u8 {
    const remote = run(io, alloc, &.{ "remote", "get-url", "origin" }) catch return "";
    if (std.mem.endsWith(u8, remote, ".git")) return remote[0 .. remote.len - 4];
    return remote;
}
