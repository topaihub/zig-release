const std = @import("std");
const config_mod = @import("../core/config.zig");
const git_mod = @import("../adapters/git.zig");
const plans = @import("plan.zig");
const template_mod = @import("../core/template.zig");
const files_mod = @import("../adapters/files.zig");
const ReleaseConfig = config_mod.ReleaseConfig;

/// Legacy releases use the nearest tag, regardless of its name. Only an
/// explicitly empty tag list permits the 0.0.0 first-release baseline.
pub fn detectReleaseBase(io: std.Io, alloc: std.mem.Allocator, head: []const u8) ![]const u8 {
    const tags = try git_mod.run(io, alloc, &.{ "tag", "--list" });
    if (tags.len == 0) return "";
    const tag = try git_mod.run(io, alloc, &.{ "describe", "--tags", "--abbrev=0", head });
    if (tag.len == 0) return error.InvalidTag;
    return tag;
}

fn printErr(io: std.Io, alloc: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.allocPrint(alloc, fmt, args) catch return;
    std.Io.File.stderr().writeStreamingAll(io, s) catch {};
}

fn requireGitSuccess(io: std.Io, alloc: std.mem.Allocator, argv: []const []const u8) !git_mod.GitResult {
    const result = try git_mod.runRaw(io, alloc, argv);
    if (result.exit_code == 0) return result;
    @import("../diagnostics.zig").child("git", result.exit_code, null, result.stderr);

    printErr(io, alloc, "git command failed (exit {d})\nstdout:\n{s}\nstderr:\n{s}\n", .{
        result.exit_code,
        result.stdout,
        result.stderr,
    });
    alloc.free(result.stdout);
    alloc.free(result.stderr);
    return error.GitFailed;
}

fn print(io: std.Io, alloc: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.allocPrint(alloc, fmt, args) catch return;
    std.Io.File.stdout().writeStreamingAll(io, s) catch {};
}

fn readLine(io: std.Io) ?u8 {
    var buf: [8]u8 = undefined;
    const slice: []u8 = &buf;
    const n = std.Io.File.stdin().readStreaming(io, &.{slice}) catch return null;
    if (n == 0) return null;
    return buf[0];
}

/// Preview an interactive legacy release without requiring complete trailers.
pub fn run(io: std.Io, alloc: std.mem.Allocator, cfg: ReleaseConfig, repo_url: []const u8, head: []const u8, bump: []const u8, push: bool) !void {
    const latest_tag = try detectReleaseBase(io, alloc, head);
    const proposal = try plans.fromTag(io, alloc, cfg, repo_url, head, bump, latest_tag, null);
    const version = proposal.plan.proposed_version;
    const current_tag = proposal.plan.proposed_tag;
    const changelog = proposal.plan.changelog_preview;
    if (latest_tag.len == 0) {
        print(io, alloc, "\n首次发布: {s}\n\n", .{current_tag});
    } else {
        print(io, alloc, "\n当前版本: {s}\n新版本:   {s}\n\n", .{ latest_tag, current_tag });
    }

    print(io, alloc, "--- CHANGELOG 预览 ---\n{s}\n----------------------\n\n确认发布 {s}? (y/N) ", .{ changelog, current_tag });

    const ch = readLine(io) orelse return;
    if (ch != 'y' and ch != 'Y') {
        print(io, alloc, "已取消\n", .{});
        return;
    }

    try git_mod.requireClean(io, alloc, null);
    if (!std.mem.eql(u8, head, try plans.head(io, alloc))) return error.StalePlan;
    const latest = try detectReleaseBase(io, alloc, head);
    if (!std.mem.eql(u8, latest_tag, latest)) return error.StalePlan;
    if (latest.len != 0) {
        const ref = try std.fmt.allocPrint(alloc, "refs/tags/{s}^{{commit}}", .{latest});
        const base = try git_mod.run(io, alloc, &.{ "rev-parse", "--verify", "--end-of-options", ref });
        if (!std.mem.eql(u8, base, proposal.plan.base_ref.?)) return error.StalePlan;
    }
    try apply(io, alloc, cfg, latest_tag, current_tag, version, changelog, push);
}

/// Apply a release whose version, scope and preview have already been determined.
pub fn apply(
    io: std.Io,
    alloc: std.mem.Allocator,
    cfg: ReleaseConfig,
    latest_tag: []const u8,
    current_tag: []const u8,
    version: []const u8,
    changelog: []const u8,
    push: bool,
) !void {
    const existing = try git_mod.run(io, alloc, &.{ "tag", "--list", current_tag });
    if (existing.len != 0) return error.TagAlreadyExists;
    const commit_message = try template_mod.renderTemplate(alloc, cfg.release_commit_message_format, .{
        .currentTag = current_tag,
        .previousTag = latest_tag,
        .version = version,
    });
    const add_paths = try files_mod.updateReleaseFiles(std.Io.Dir.cwd(), io, alloc, cfg, version, changelog);
    var add_args: std.ArrayListUnmanaged([]const u8) = .empty;
    defer add_args.deinit(alloc);
    try add_args.appendSlice(alloc, &.{ "--literal-pathspecs", "add" });
    try add_args.append(alloc, "--");
    try add_args.appendSlice(alloc, add_paths);
    _ = try requireGitSuccess(io, alloc, add_args.items);

    // Commit only the selected release files, then tag the resulting commit.
    var commit_args: std.ArrayListUnmanaged([]const u8) = .empty;
    defer commit_args.deinit(alloc);
    try commit_args.appendSlice(alloc, &.{ "--literal-pathspecs", "commit", "--only", "-m", commit_message, "--" });
    try commit_args.appendSlice(alloc, add_paths);
    _ = try requireGitSuccess(io, alloc, commit_args.items);
    _ = try requireGitSuccess(io, alloc, &.{ "tag", "--", current_tag });
    if (push) _ = try requireGitSuccess(io, alloc, &.{ "push", "--atomic", "origin", "HEAD", current_tag });
    print(io, alloc, "\nTagged {s}{s}\n", .{ current_tag, if (push) " and pushed to origin" else " locally" });
}
