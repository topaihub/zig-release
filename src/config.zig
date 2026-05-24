const std = @import("std");

pub const ChangelogType = struct {
    type_name: []const u8,
    section: []const u8,
};

pub const VersionFileRule = struct {
    path: []const u8,
    pattern: []const u8,
};

pub const SkipConfig = struct {
    changelog: bool = false,
};

pub const ReleaseConfig = struct {
    types: []const ChangelogType,
    header: []const u8,
    tag_prefix: []const u8,
    changelog_file: []const u8,
    commit_url_format: []const u8,
    compare_url_format: []const u8,
    issue_url_format: []const u8,
    user_url_format: []const u8,
    release_commit_message_format: []const u8,
    issue_prefixes: []const []const u8,
    version_files: []const VersionFileRule,
    skip: SkipConfig,
};

pub const Errors = error{
    InvalidConfig,
};

const default_types = [_]ChangelogType{
    .{ .type_name = "feat", .section = "✨ 新功能" },
    .{ .type_name = "fix", .section = "🐛 Bug 修复" },
    .{ .type_name = "docs", .section = "📝 文档" },
    .{ .type_name = "refactor", .section = "♻️ 重构" },
    .{ .type_name = "perf", .section = "⚡ 性能优化" },
    .{ .type_name = "ci", .section = "👷 CI/CD" },
    .{ .type_name = "chore", .section = "🔧 其他" },
};

const default_issue_prefixes = [_][]const u8{"#"};
const empty_version_files = [_]VersionFileRule{};

pub fn defaultReleaseConfig() ReleaseConfig {
    return .{
        .types = default_types[0..],
        .header = "# Changelog\n\nAll notable changes to this project will be documented in this file.\n\n",
        .tag_prefix = "v",
        .changelog_file = "CHANGELOG.md",
        .commit_url_format = "",
        .compare_url_format = "",
        .issue_url_format = "",
        .user_url_format = "",
        .release_commit_message_format = "chore(release): {{currentTag}}",
        .issue_prefixes = default_issue_prefixes[0..],
        .version_files = empty_version_files[0..],
        .skip = .{},
    };
}

// --- JSON helpers ---

fn parseJsonObject(value: std.json.Value) !std.json.ObjectMap {
    return switch (value) {
        .object => |obj| obj,
        else => Errors.InvalidConfig,
    };
}

fn parseJsonArray(value: std.json.Value) !std.json.Array {
    return switch (value) {
        .array => |items| items,
        else => Errors.InvalidConfig,
    };
}

fn parseJsonString(value: std.json.Value) ![]const u8 {
    return switch (value) {
        .string => |text| text,
        else => Errors.InvalidConfig,
    };
}

fn parseJsonBool(value: std.json.Value) !bool {
    return switch (value) {
        .bool => |flag| flag,
        else => Errors.InvalidConfig,
    };
}

fn dupString(alloc: std.mem.Allocator, text: []const u8) ![]const u8 {
    return try alloc.dupe(u8, text);
}

fn parseTypes(alloc: std.mem.Allocator, value: std.json.Value) ![]const ChangelogType {
    const array = try parseJsonArray(value);
    const items = try alloc.alloc(ChangelogType, array.items.len);
    for (array.items, 0..) |entry, i| {
        const object = try parseJsonObject(entry);
        const type_name = try parseJsonString(object.get("type") orelse return Errors.InvalidConfig);
        const section = try parseJsonString(object.get("section") orelse return Errors.InvalidConfig);
        items[i] = .{
            .type_name = try dupString(alloc, type_name),
            .section = try dupString(alloc, section),
        };
    }
    return items;
}

fn parseIssuePrefixes(alloc: std.mem.Allocator, value: std.json.Value) ![]const []const u8 {
    const array = try parseJsonArray(value);
    const items = try alloc.alloc([]const u8, array.items.len);
    for (array.items, 0..) |entry, i| {
        items[i] = try dupString(alloc, try parseJsonString(entry));
    }
    return items;
}

fn parseVersionFiles(alloc: std.mem.Allocator, value: std.json.Value) ![]const VersionFileRule {
    const array = try parseJsonArray(value);
    const items = try alloc.alloc(VersionFileRule, array.items.len);
    for (array.items, 0..) |entry, i| {
        const object = try parseJsonObject(entry);
        const path = try parseJsonString(object.get("path") orelse return Errors.InvalidConfig);
        const pattern = try parseJsonString(object.get("pattern") orelse return Errors.InvalidConfig);
        items[i] = .{
            .path = try dupString(alloc, path),
            .pattern = try dupString(alloc, pattern),
        };
    }
    return items;
}

/// Merge a parsed JSON object into an existing ReleaseConfig, overriding fields that are present.
pub fn mergeReleaseConfigObject(alloc: std.mem.Allocator, cfg: *ReleaseConfig, root: std.json.ObjectMap) !void {
    if (root.get("types")) |value| {
        cfg.types = try parseTypes(alloc, value);
    }
    if (root.get("header")) |value| {
        cfg.header = try dupString(alloc, try parseJsonString(value));
    }
    if (root.get("tagPrefix")) |value| {
        cfg.tag_prefix = try dupString(alloc, try parseJsonString(value));
    }
    if (root.get("changelogFile")) |value| {
        cfg.changelog_file = try dupString(alloc, try parseJsonString(value));
    }
    if (root.get("commitUrlFormat")) |value| {
        cfg.commit_url_format = try dupString(alloc, try parseJsonString(value));
    }
    if (root.get("compareUrlFormat")) |value| {
        cfg.compare_url_format = try dupString(alloc, try parseJsonString(value));
    }
    if (root.get("issueUrlFormat")) |value| {
        cfg.issue_url_format = try dupString(alloc, try parseJsonString(value));
    }
    if (root.get("userUrlFormat")) |value| {
        cfg.user_url_format = try dupString(alloc, try parseJsonString(value));
    }
    if (root.get("releaseCommitMessageFormat")) |value| {
        cfg.release_commit_message_format = try dupString(alloc, try parseJsonString(value));
    }
    if (root.get("issuePrefixes")) |value| {
        cfg.issue_prefixes = try parseIssuePrefixes(alloc, value);
    }
    if (root.get("versionFiles")) |value| {
        cfg.version_files = try parseVersionFiles(alloc, value);
    }
    if (root.get("skip")) |value| {
        const skip_object = try parseJsonObject(value);
        if (skip_object.get("changelog")) |skip_value| {
            cfg.skip.changelog = try parseJsonBool(skip_value);
        }
    }
}

/// Parse a JSON byte slice into a ReleaseConfig (pure, no IO).
pub fn parseReleaseConfig(alloc: std.mem.Allocator, bytes: []const u8) !ReleaseConfig {
    var cfg = defaultReleaseConfig();
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, bytes, .{});
    const root = try parseJsonObject(parsed.value);
    try mergeReleaseConfigObject(alloc, &cfg, root);
    return cfg;
}

/// Load release config from a file path. Returns defaults if file not found.
/// Requires `io` for filesystem access.
pub fn loadReleaseConfig(io: std.Io, alloc: std.mem.Allocator, config_path: []const u8) !ReleaseConfig {
    const bytes = std.Io.Dir.cwd().readFileAlloc(
        io,
        config_path,
        alloc,
        std.Io.Limit.limited(1024 * 1024),
    ) catch |err| switch (err) {
        error.FileNotFound => return defaultReleaseConfig(),
        else => return err,
    };
    return parseReleaseConfig(alloc, bytes);
}

// --- Tests ---

test "parseReleaseConfig parses custom sections" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const cfg = try parseReleaseConfig(arena.allocator(),
        \\{
        \\  "types": [
        \\    { "type": "feat", "section": "新功能" }
        \\  ],
        \\  "releaseCommitMessageFormat": "release: {{currentTag}}",
        \\  "versionFiles": [
        \\    { "path": "src/version.zig", "pattern": "pub const version = \"{{version}}\";" }
        \\  ]
        \\}
    );
    try std.testing.expectEqual(@as(usize, 1), cfg.types.len);
    try std.testing.expectEqualStrings("feat", cfg.types[0].type_name);
    try std.testing.expectEqualStrings("新功能", cfg.types[0].section);
    try std.testing.expectEqualStrings("release: {{currentTag}}", cfg.release_commit_message_format);
    try std.testing.expectEqual(@as(usize, 1), cfg.version_files.len);
}

test "parseReleaseConfig with skip.changelog" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const cfg = try parseReleaseConfig(arena.allocator(),
        \\{ "skip": { "changelog": true } }
    );
    try std.testing.expect(cfg.skip.changelog);
}

test "defaultReleaseConfig has sensible defaults" {
    const cfg = defaultReleaseConfig();
    try std.testing.expectEqualStrings("v", cfg.tag_prefix);
    try std.testing.expectEqualStrings("CHANGELOG.md", cfg.changelog_file);
    try std.testing.expectEqual(@as(usize, 7), cfg.types.len);
    try std.testing.expect(!cfg.skip.changelog);
}
