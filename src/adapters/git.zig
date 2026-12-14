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
        @import("../diagnostics.zig").child("git", result.exit_code, null, result.stderr);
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
    try full.appendSlice(alloc, &.{ "git", "--no-optional-locks", "--no-lazy-fetch", "--no-replace-objects" });
    try full.appendSlice(alloc, argv);
    const result = try std.process.run(alloc, io, .{
        .argv = full.items,
        .stdout_limit = .limited(8 * 1024 * 1024),
        .stderr_limit = .limited(1024 * 1024),
    });
    return .{
        .stdout = trimOutput(alloc, result.stdout),
        .stderr = trimOutput(alloc, result.stderr),
        .exit_code = switch (result.term) {
            .exited => |code| code,
            else => 128,
        },
    };
}

fn trimOutput(alloc: std.mem.Allocator, bytes: []u8) []u8 {
    const len = std.mem.trimEnd(u8, bytes, " \n\r").len;
    if (len == bytes.len) return bytes;
    if (alloc.resize(bytes, len)) return bytes[0..len];
    const trimmed = alloc.dupe(u8, bytes[0..len]) catch return bytes;
    alloc.free(bytes);
    return trimmed;
}

/// Only a reviewed release can exempt its exact untracked plan path.
pub fn requireClean(io: std.Io, a: std.mem.Allocator, plan: ?[]const u8) !void {
    const status = try run(io, a, &.{ "status", "--porcelain=v1", "-z", "--untracked-files=all", "--ignore-submodules=none" });
    var entries = std.mem.tokenizeScalar(u8, status, 0);
    while (entries.next()) |entry| {
        if (plan) |path| {
            if (std.mem.startsWith(u8, entry, "?? ") and std.mem.eql(u8, entry[3..], path)) continue;
        }
        return error.DirtyWorkTree;
    }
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
