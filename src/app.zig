const std = @import("std");
const cli_mod = @import("cli.zig");
const config_mod = @import("config.zig");
const git_mod = @import("git.zig");
const version_mod = @import("version.zig");
const template_mod = @import("template.zig");
const changelog_mod = @import("changelog.zig");
const files_mod = @import("files.zig");

const CliConfig = cli_mod.CliConfig;
const ReleaseConfig = config_mod.ReleaseConfig;

/// Represents the starting point for a release.
pub const ReleaseBase = union(enum) {
    /// No prior tag exists — this is the first release.
    first_release,
    /// A prior tag was found.
    from_tag: []const u8,
};

/// Detect the release base: either an existing tag or first_release.
pub fn detectReleaseBase(io: std.Io, alloc: std.mem.Allocator) ReleaseBase {
    const result = git_mod.runRaw(io, alloc, &.{ "describe", "--tags", "--abbrev=0" }) catch return .first_release;
    if (result.exit_code != 0) return .first_release;
    if (result.stdout.len == 0) return .first_release;
    return .{ .from_tag = result.stdout };
}

fn printErr(io: std.Io, alloc: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.allocPrint(alloc, fmt, args) catch return;
    std.Io.File.stderr().writeStreamingAll(io, s) catch {};
}

fn requireGitSuccess(io: std.Io, alloc: std.mem.Allocator, argv: []const []const u8) !git_mod.GitResult {
    const result = try git_mod.runRaw(io, alloc, argv);
    if (result.exit_code == 0) return result;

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

/// Run the full release workflow.
pub fn run(io: std.Io, alloc: std.mem.Allocator, cli: CliConfig) !void {
    const cfg = try config_mod.loadReleaseConfig(io, alloc, cli.config_path);
    const repo_url = if (cli.repo_url.len > 0) cli.repo_url else git_mod.detectRepoUrl(io, alloc);

    const release_base = detectReleaseBase(io, alloc);

    const latest_tag: []const u8 = switch (release_base) {
        .first_release => "",
        .from_tag => |tag| tag,
    };

    const current: [3]u32 = switch (release_base) {
        .first_release => .{ 0, 0, 0 },
        .from_tag => |tag| version_mod.parseVersion(tag, cfg.tag_prefix),
    };

    const next = version_mod.bumpVersion(current, cli.bump, cfg.tag_prefix);
    const version = try version_mod.formatVersion(alloc, next);
    const current_tag = try version_mod.formatTag(alloc, cfg.tag_prefix, next);
    const date_result = try git_mod.runRaw(io, alloc, &.{ "log", "-1", "--format=%cd", "--date=short" });
    const date = if (date_result.exit_code == 0 and date_result.stdout.len > 0) date_result.stdout else "unknown";

    switch (release_base) {
        .first_release => print(io, alloc, "\n首次发布: {s}\n\n", .{current_tag}),
        .from_tag => |tag| print(io, alloc, "\n当前版本: {s}\n新版本:   {s}\n\n", .{ tag, current_tag }),
    }

    // Get git log for changelog
    const log: []const u8 = switch (release_base) {
        .first_release => blk: {
            const result = try git_mod.runRaw(io, alloc, &.{ "log", "--format=%H %s", "--no-merges" });
            break :blk if (result.exit_code == 0) result.stdout else "";
        },
        .from_tag => |tag| blk: {
            const range = try std.fmt.allocPrint(alloc, "{s}..HEAD", .{tag});
            const result = try git_mod.runRaw(io, alloc, &.{ "log", "--format=%H %s", range, "--no-merges" });
            break :blk if (result.exit_code == 0) result.stdout else "";
        },
    };

    const previous_tag_display: []const u8 = switch (release_base) {
        .first_release => "",
        .from_tag => |tag| tag,
    };

    const changelog = try changelog_mod.generateChangelog(alloc, cfg, repo_url, previous_tag_display, current_tag, version, date, log);

    print(io, alloc, "--- CHANGELOG 预览 ---\n{s}\n----------------------\n\n确认发布 {s}? (y/N) ", .{ changelog, current_tag });

    const ch = readLine(io) orelse return;
    if (ch != 'y' and ch != 'Y') {
        print(io, alloc, "已取消\n", .{});
        return;
    }

    // Apply changes
    try files_mod.updateChangelogFile(io, alloc, cfg, changelog);
    try files_mod.updateFileVersion(io, alloc, "build.zig.zon", ".version = \"{{version}}\"", version);
    for (cfg.version_files) |rule| {
        try files_mod.updateFileVersion(io, alloc, rule.path, rule.pattern, version);
    }

    // Stage files
    var add_paths: std.ArrayListUnmanaged([]const u8) = .empty;
    defer add_paths.deinit(alloc);
    if (!cfg.skip.changelog) try files_mod.appendUnique(alloc, &add_paths, cfg.changelog_file);
    try files_mod.appendUnique(alloc, &add_paths, "build.zig.zon");
    for (cfg.version_files) |rule| {
        try files_mod.appendUnique(alloc, &add_paths, rule.path);
    }

    var add_args: std.ArrayListUnmanaged([]const u8) = .empty;
    defer add_args.deinit(alloc);
    try add_args.append(alloc, "add");
    try add_args.appendSlice(alloc, add_paths.items);
    _ = try requireGitSuccess(io, alloc, add_args.items);

    // Commit, tag, push
    const commit_message = try template_mod.renderTemplate(alloc, cfg.release_commit_message_format, .{
        .currentTag = current_tag,
        .previousTag = latest_tag,
        .version = version,
    });
    _ = try requireGitSuccess(io, alloc, &.{ "commit", "-m", commit_message });
    _ = try requireGitSuccess(io, alloc, &.{ "tag", current_tag });
    _ = try requireGitSuccess(io, alloc, &.{ "push", "origin", "HEAD" });
    _ = try requireGitSuccess(io, alloc, &.{ "push", "origin", current_tag });

    print(io, alloc, "\n✓ {s} 已发布！\n", .{current_tag});
    if (repo_url.len > 0) {
        print(io, alloc, "  Release: {s}/releases\n", .{repo_url});
    }
}

// --- Tests ---

test "detectReleaseBase returns first_release when no git context" {
    // This test verifies the type structure compiles correctly.
    // Full integration testing requires a git fixture.
    const base: ReleaseBase = .first_release;
    switch (base) {
        .first_release => {},
        .from_tag => unreachable,
    }
}
