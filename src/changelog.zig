const std = @import("std");
const template = @import("template.zig");
const config_mod = @import("config.zig");

const ReleaseConfig = config_mod.ReleaseConfig;
const TemplateValues = template.TemplateValues;
const renderTemplate = template.renderTemplate;

/// Matches "type:", "type(scope):", but not "typewriter" or "fixture".
pub fn matchesType(msg: []const u8, prefix: []const u8) bool {
    if (!std.mem.startsWith(u8, msg, prefix)) return false;
    if (msg.len <= prefix.len) return false;
    const next = msg[prefix.len];
    return next == ':' or next == '(';
}

fn defaultCommitUrl(alloc: std.mem.Allocator, repo_url: []const u8, hash: []const u8) ![]const u8 {
    return std.fmt.allocPrint(alloc, "{s}/commit/{s}", .{ repo_url, hash });
}

fn defaultReleaseUrl(alloc: std.mem.Allocator, repo_url: []const u8, current_tag: []const u8) ![]const u8 {
    return std.fmt.allocPrint(alloc, "{s}/releases/tag/{s}", .{ repo_url, current_tag });
}

fn defaultCompareUrl(alloc: std.mem.Allocator, repo_url: []const u8, previous_tag: []const u8, current_tag: []const u8) ![]const u8 {
    return std.fmt.allocPrint(alloc, "{s}/compare/{s}...{s}", .{ repo_url, previous_tag, current_tag });
}

fn isUserChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '_';
}

fn matchIssueAt(message: []const u8, index: usize, prefixes: []const []const u8) ?struct {
    matched_len: usize,
    id: []const u8,
    display: []const u8,
} {
    for (prefixes) |prefix| {
        if (!std.mem.startsWith(u8, message[index..], prefix)) continue;
        var cursor = index + prefix.len;
        const start = cursor;
        while (cursor < message.len and std.ascii.isDigit(message[cursor])) : (cursor += 1) {}
        if (cursor == start) continue;
        return .{
            .matched_len = cursor - index,
            .id = message[start..cursor],
            .display = message[index..cursor],
        };
    }
    return null;
}

fn matchUserAt(message: []const u8, index: usize) ?struct {
    matched_len: usize,
    user: []const u8,
    display: []const u8,
} {
    if (message[index] != '@') return null;
    if (index > 0 and isUserChar(message[index - 1])) return null;

    var cursor = index + 1;
    const start = cursor;
    while (cursor < message.len and isUserChar(message[cursor])) : (cursor += 1) {}
    if (cursor == start) return null;
    return .{
        .matched_len = cursor - index,
        .user = message[start..cursor],
        .display = message[index..cursor],
    };
}

/// Linkify issue references and user mentions in a commit message.
pub fn linkifyMessage(alloc: std.mem.Allocator, message: []const u8, cfg: ReleaseConfig) ![]const u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(alloc);

    var i: usize = 0;
    while (i < message.len) {
        if (cfg.issue_url_format.len > 0) {
            if (matchIssueAt(message, i, cfg.issue_prefixes)) |issue| {
                const url = try renderTemplate(alloc, cfg.issue_url_format, .{ .id = issue.id });
                defer alloc.free(url);
                try buf.appendSlice(alloc, "[");
                try buf.appendSlice(alloc, issue.display);
                try buf.appendSlice(alloc, "](");
                try buf.appendSlice(alloc, url);
                try buf.appendSlice(alloc, ")");
                i += issue.matched_len;
                continue;
            }
        }

        if (cfg.user_url_format.len > 0) {
            if (matchUserAt(message, i)) |user| {
                const url = try renderTemplate(alloc, cfg.user_url_format, .{ .user = user.user });
                defer alloc.free(url);
                try buf.appendSlice(alloc, "[");
                try buf.appendSlice(alloc, user.display);
                try buf.appendSlice(alloc, "](");
                try buf.appendSlice(alloc, url);
                try buf.appendSlice(alloc, ")");
                i += user.matched_len;
                continue;
            }
        }

        try buf.append(alloc, message[i]);
        i += 1;
    }

    const out = try alloc.dupe(u8, buf.items);
    buf.deinit(alloc);
    return out;
}

/// Generate a changelog section from git log output.
pub fn generateChangelog(
    alloc: std.mem.Allocator,
    cfg: ReleaseConfig,
    repo_url: []const u8,
    previous_tag: []const u8,
    current_tag: []const u8,
    version: []const u8,
    date: []const u8,
    log: []const u8,
) ![]const u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(alloc);

    try buf.appendSlice(alloc, "## [");
    try buf.appendSlice(alloc, current_tag);
    if (cfg.compare_url_format.len > 0) {
        const compare_url = try renderTemplate(alloc, cfg.compare_url_format, .{
            .previousTag = previous_tag,
            .currentTag = current_tag,
            .version = version,
        });
        defer alloc.free(compare_url);
        try buf.appendSlice(alloc, "](");
        try buf.appendSlice(alloc, compare_url);
        try buf.appendSlice(alloc, ")");
    } else if (repo_url.len > 0) {
        const release_url = try defaultReleaseUrl(alloc, repo_url, current_tag);
        defer alloc.free(release_url);
        try buf.appendSlice(alloc, "](");
        try buf.appendSlice(alloc, release_url);
        try buf.appendSlice(alloc, ")");
    } else {
        try buf.appendSlice(alloc, "]");
    }
    try buf.appendSlice(alloc, " (");
    try buf.appendSlice(alloc, date);
    try buf.appendSlice(alloc, ")\n");

    for (cfg.types) |section| {
        var found = false;
        var lines = std.mem.splitScalar(u8, log, '\n');
        while (lines.next()) |line| {
            if (line.len < 42) continue;
            const hash = line[0..40];
            const msg = line[41..];
            if (!matchesType(msg, section.type_name)) continue;

            if (!found) {
                try buf.appendSlice(alloc, "\n### ");
                try buf.appendSlice(alloc, section.section);
                try buf.appendSlice(alloc, "\n\n");
                found = true;
            }

            const linked_message = try linkifyMessage(alloc, msg, cfg);
            defer alloc.free(linked_message);
            try buf.appendSlice(alloc, "- ");
            try buf.appendSlice(alloc, linked_message);

            if (cfg.commit_url_format.len > 0) {
                const commit_url = try renderTemplate(alloc, cfg.commit_url_format, .{ .hash = hash });
                defer alloc.free(commit_url);
                try buf.appendSlice(alloc, " ([");
                try buf.appendSlice(alloc, hash[0..7]);
                try buf.appendSlice(alloc, "](");
                try buf.appendSlice(alloc, commit_url);
                try buf.appendSlice(alloc, "))");
            } else if (repo_url.len > 0) {
                const commit_url = try defaultCommitUrl(alloc, repo_url, hash);
                defer alloc.free(commit_url);
                try buf.appendSlice(alloc, " ([");
                try buf.appendSlice(alloc, hash[0..7]);
                try buf.appendSlice(alloc, "](");
                try buf.appendSlice(alloc, commit_url);
                try buf.appendSlice(alloc, "))");
            }

            try buf.append(alloc, '\n');
        }
    }

    const out = try alloc.dupe(u8, buf.items);
    buf.deinit(alloc);
    return out;
}

// --- Tests ---

test "matchesType" {
    try std.testing.expect(matchesType("feat: add feature", "feat"));
    try std.testing.expect(matchesType("feat(scope): add feature", "feat"));
    try std.testing.expect(matchesType("fix: bug", "fix"));
    try std.testing.expect(!matchesType("feature: not a match", "feat"));
    try std.testing.expect(!matchesType("fixture: not a match", "fix"));
    try std.testing.expect(!matchesType("fe", "feat"));
}

test "generateChangelog uses config-driven links and sections" {
    const cfg = ReleaseConfig{
        .types = &.{.{ .type_name = "feat", .section = "新功能" }},
        .header = "",
        .tag_prefix = "v",
        .changelog_file = "CHANGELOG.md",
        .commit_url_format = "https://example.com/commit/{{hash}}",
        .compare_url_format = "https://example.com/compare/{{previousTag}}...{{currentTag}}",
        .issue_url_format = "https://example.com/issues/{{id}}",
        .user_url_format = "https://example.com/{{user}}",
        .release_commit_message_format = "chore(release): {{currentTag}}",
        .issue_prefixes = &[_][]const u8{"#"},
        .version_files = &.{},
        .skip = .{},
    };

    const log =
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa feat: add thing for #12 by @sol\n" ++
        "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb fix: ignored";

    const result = try generateChangelog(
        std.testing.allocator,
        cfg,
        "https://example.com/repo",
        "v1.0.0",
        "v1.1.0",
        "1.1.0",
        "2026-04-29",
        log,
    );
    defer std.testing.allocator.free(result);

    try std.testing.expect(std.mem.indexOf(u8, result, "### 新功能") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "compare/v1.0.0...v1.1.0") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "issues/12") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "example.com/sol") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "commit/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "fix: ignored") == null);
}

test "generateChangelog fallback to repo_url links" {
    const cfg = ReleaseConfig{
        .types = &.{.{ .type_name = "feat", .section = "Features" }},
        .header = "",
        .tag_prefix = "v",
        .changelog_file = "CHANGELOG.md",
        .commit_url_format = "",
        .compare_url_format = "",
        .issue_url_format = "",
        .user_url_format = "",
        .release_commit_message_format = "",
        .issue_prefixes = &[_][]const u8{"#"},
        .version_files = &.{},
        .skip = .{},
    };

    const log = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa feat: something new";

    const result = try generateChangelog(
        std.testing.allocator,
        cfg,
        "https://github.com/user/repo",
        "v1.0.0",
        "v1.1.0",
        "1.1.0",
        "2026-05-01",
        log,
    );
    defer std.testing.allocator.free(result);

    try std.testing.expect(std.mem.indexOf(u8, result, "releases/tag/v1.1.0") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "commit/aaaaaaa") != null);
}
