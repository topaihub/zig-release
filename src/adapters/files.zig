const std = @import("std");
const config_mod = @import("../core/config.zig");

const ReleaseConfig = config_mod.ReleaseConfig;

pub const Errors = error{
    MissingVersionPlaceholder,
    MultipleVersionPlaceholders,
    VersionPatternNotFound,
    AmbiguousVersionPattern,
};

const Text = []const u8;

pub fn packageVersion(io: std.Io, a: std.mem.Allocator) !Text {
    const dir = std.Io.Dir.cwd();
    const file = "build.zig.zon";
    if ((try dir.statFile(io, file, .{ .follow_symlinks = false })).kind != .file) return error.UnsafeProjectPath;
    const bytes = try dir.readFileAllocOptions(io, file, a, .limited(1024 * 1024), .of(u8), 0);
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const manifest = std.zon.parse.fromSlice(struct { version: Text }, .{
        .gpa = a,
        .arena = a,
        .source = bytes,
        .diagnostics = &diagnostics,
        .ignore_unknown_fields = true,
    }) catch return error.InvalidBuildZon;
    _ = try std.SemanticVersion.parse(manifest.version);
    const unchanged = try replaceVersionByPattern(a, bytes, ".version = \"{{version}}\"", manifest.version);
    if (!std.mem.eql(u8, bytes, unchanged)) return error.InvalidBuildZon;
    return manifest.version;
}

pub fn loadReleaseConfig(io: std.Io, alloc: std.mem.Allocator, path: Text) !ReleaseConfig {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return config_mod.defaultReleaseConfig(),
        else => return err,
    };
    defer alloc.free(bytes);
    return config_mod.parseReleaseConfig(alloc, bytes);
}

pub fn readPlan(io: std.Io, a: std.mem.Allocator, path: Text, size_limit: usize) !Text {
    return std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(size_limit));
}

pub fn writePlan(io: std.Io, path: Text, default_path: Text, bytes: Text) !void {
    const dir = std.Io.Dir.cwd();
    if (std.mem.eql(u8, path, default_path)) {
        dir.createDir(io, ".zig-release", .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
        const stat = try dir.statFile(io, ".zig-release", .{ .follow_symlinks = false });
        if (stat.kind != .directory) return error.UnsafePlanDirectory;
    }
    var pending = try dir.createFileAtomic(io, path, .{});
    defer pending.deinit(io);
    try pending.file.writeStreamingAll(io, bytes);
    try pending.file.writeStreamingAll(io, "\n");
    try pending.link(io);
}

/// Read each target once. Stage all writes before installing any of them;
/// each rename is atomic, not a transaction across files or Git operations.
/// The release arena owns the returned paths and intermediate buffers.
pub fn updateReleaseFiles(dir: std.Io.Dir, io: std.Io, alloc: std.mem.Allocator, cfg: ReleaseConfig, version: Text, changelog: Text) ![]const Text {
    var paths: std.ArrayList(Text) = .empty;
    try paths.append(alloc, "build.zig.zon");
    for (cfg.version_files) |rule| try appendUnique(alloc, &paths, rule.path);
    if (!cfg.skip.changelog) {
        for (paths.items) |path| if (std.mem.eql(u8, path, cfg.changelog_file)) return error.ConflictingReleasePaths;
        try paths.append(alloc, cfg.changelog_file);
    }

    const staged = try alloc.alloc(std.Io.File.Atomic, paths.items.len);
    defer alloc.free(staged);
    var count: usize = 0;
    defer for (staged[0..count]) |*pending| pending.deinit(io);
    var new_changelog: ?usize = null;
    for (paths.items, 0..) |path, i| {
        const is_changelog = !cfg.skip.changelog and std.mem.eql(u8, path, cfg.changelog_file);
        const stat: ?std.Io.File.Stat = dir.statFile(io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => if (is_changelog) null else return err,
            else => return err,
        };
        if (stat) |s| {
            if (s.kind != .file) return error.NotRegularFile;
        } else new_changelog = i;
        // Only ENOENT at stat permits creation. A failed read must never erase history.
        const old: Text = if (stat != null) try dir.readFileAlloc(io, path, alloc, .limited(1024 * 1024)) else "";
        var content = old;
        if (is_changelog) {
            content = try prependChangelog(alloc, cfg, changelog, old);
        } else {
            if (i == 0) content = try replaceVersionByPattern(alloc, content, ".version = \"{{version}}\"", version);
            for (cfg.version_files) |rule| {
                if (std.mem.eql(u8, path, rule.path)) content = try replaceVersionByPattern(alloc, content, rule.pattern, version);
            }
        }
        staged[i] = try dir.createFileAtomic(io, path, .{
            .replace = stat != null,
            .permissions = if (stat) |s| s.permissions else .default_file,
        });
        count += 1;
        try staged[i].file.writeStreamingAll(io, content);
    }
    if (new_changelog) |i| try staged[i].link(io);
    for (staged, 0..) |*pending, i| {
        if (new_changelog != i) try pending.replace(io);
    }
    return paths.items;
}

/// Split a pattern string on the `{{version}}` placeholder.
pub fn splitPattern(pattern: []const u8) !struct { prefix: []const u8, suffix: []const u8 } {
    const placeholder = "{{version}}";
    const first = std.mem.indexOf(u8, pattern, placeholder) orelse return Errors.MissingVersionPlaceholder;
    if (std.mem.indexOfPos(u8, pattern, first + placeholder.len, placeholder) != null) {
        return Errors.MultipleVersionPlaceholders;
    }
    return .{
        .prefix = pattern[0..first],
        .suffix = pattern[first + placeholder.len ..],
    };
}

/// Replace the version matched by a pattern in content with a new version string.
/// The pattern must contain exactly one `{{version}}` placeholder.
/// Returns error if no match or multiple matches are found.
pub fn replaceVersionByPattern(alloc: std.mem.Allocator, content: []const u8, pattern: []const u8, version: []const u8) ![]const u8 {
    const parts = try splitPattern(pattern);

    var match_start: ?usize = null;
    var match_end: ?usize = null;
    var search_from: usize = 0;

    while (std.mem.indexOfPos(u8, content, search_from, parts.prefix)) |prefix_start| {
        const value_start = prefix_start + parts.prefix.len;
        const suffix_rel = std.mem.indexOfPos(u8, content, value_start, parts.suffix) orelse {
            search_from = prefix_start + 1;
            continue;
        };

        if (match_start != null) return Errors.AmbiguousVersionPattern;

        match_start = value_start;
        match_end = suffix_rel;
        search_from = prefix_start + 1;
    }

    if (match_start == null or match_end == null) return Errors.VersionPatternNotFound;

    return std.fmt.allocPrint(alloc, "{s}{s}{s}", .{
        content[0..match_start.?],
        version,
        content[match_end.?..],
    });
}

fn prependChangelog(alloc: std.mem.Allocator, cfg: ReleaseConfig, changelog: Text, old: Text) !Text {
    const header = if (old.len == 0 or std.mem.startsWith(u8, old, cfg.header)) cfg.header else "";
    const rest = if (header.len != 0 and old.len != 0) std.mem.trimStart(u8, old[header.len..], "\r\n") else old;
    if (rest.len == 0) return std.fmt.allocPrint(alloc, "{s}{s}\n", .{ header, changelog });
    return std.fmt.allocPrint(alloc, "{s}{s}\n\n{s}\n", .{ header, changelog, rest });
}

/// Append a value to the list only if it's not already present.
pub fn appendUnique(alloc: std.mem.Allocator, items: *std.ArrayListUnmanaged([]const u8), value: []const u8) !void {
    for (items.items) |existing| {
        if (std.mem.eql(u8, existing, value)) return;
    }
    try items.append(alloc, value);
}

// --- Tests ---

test "preflight preserves all release files on oversized or nonregular changelog" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cfg = config_mod.defaultReleaseConfig();
    const zon = ".version = \"0.1.0\"";
    try tmp.dir.writeFile(io, .{ .sub_path = "build.zig.zon", .data = zon });
    const large = try a.alloc(u8, 1024 * 1024 + 1);
    @memset(large, 'x');
    try tmp.dir.writeFile(io, .{ .sub_path = cfg.changelog_file, .data = large });
    try std.testing.expectError(error.StreamTooLong, updateReleaseFiles(tmp.dir, io, a, cfg, "0.2.0", "entry"));
    try std.testing.expectEqualSlices(u8, large, try tmp.dir.readFileAlloc(io, cfg.changelog_file, a, .limited(large.len + 1)));
    cfg.changelog_file = "history";
    try tmp.dir.createDir(io, cfg.changelog_file, .default_dir);
    try std.testing.expectError(error.NotRegularFile, updateReleaseFiles(tmp.dir, io, a, cfg, "0.2.0", "entry"));
    try std.testing.expectEqualStrings(zon, try tmp.dir.readFileAlloc(io, "build.zig.zon", a, .limited(100)));
}

test "missing version target aborts before creation; successful updates retain older notes" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cfg = config_mod.defaultReleaseConfig();
    cfg.version_files = &.{.{ .path = "extra", .pattern = "[{{version}}]" }};
    cfg.header = "History\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "build.zig.zon", .data = ".version = \"0.0.0\"" });
    try std.testing.expectError(error.FileNotFound, updateReleaseFiles(tmp.dir, io, a, cfg, "0.1.0", "first"));
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, cfg.changelog_file, .{}));
    try tmp.dir.writeFile(io, .{ .sub_path = "extra", .data = "[0.0.0]" });
    _ = try updateReleaseFiles(tmp.dir, io, a, cfg, "0.1.0", "first");
    _ = try updateReleaseFiles(tmp.dir, io, a, cfg, "0.2.0", "second");
    try std.testing.expectEqualStrings("[0.2.0]", try tmp.dir.readFileAlloc(io, "extra", a, .limited(100)));
    try std.testing.expectEqualStrings(".version = \"0.2.0\"", try tmp.dir.readFileAlloc(io, "build.zig.zon", a, .limited(100)));
    try std.testing.expectEqualStrings("History\nsecond\n\nfirst\n\n", try tmp.dir.readFileAlloc(io, cfg.changelog_file, a, .limited(100)));
}

test "replaceVersionByPattern updates one span" {
    const updated = try replaceVersionByPattern(
        std.testing.allocator,
        "pub const version = \"0.1.0\";\n",
        "pub const version = \"{{version}}\";",
        "0.2.0",
    );
    defer std.testing.allocator.free(updated);
    try std.testing.expectEqualStrings("pub const version = \"0.2.0\";\n", updated);
}

test "replaceVersionByPattern rejects ambiguous matches" {
    try std.testing.expectError(
        Errors.AmbiguousVersionPattern,
        replaceVersionByPattern(
            std.testing.allocator,
            "version = \"0.1.0\"\nversion = \"0.1.0\"\n",
            "version = \"{{version}}\"",
            "0.2.0",
        ),
    );
}

test "replaceVersionByPattern rejects missing placeholder" {
    try std.testing.expectError(
        Errors.MissingVersionPlaceholder,
        replaceVersionByPattern(
            std.testing.allocator,
            "version = \"0.1.0\"\n",
            "version = \"no_placeholder\"",
            "0.2.0",
        ),
    );
}

test "replaceVersionByPattern rejects pattern not found in content" {
    try std.testing.expectError(
        Errors.VersionPatternNotFound,
        replaceVersionByPattern(
            std.testing.allocator,
            "something else entirely\n",
            "version = \"{{version}}\"",
            "0.2.0",
        ),
    );
}

test "appendUnique deduplicates" {
    var list: std.ArrayListUnmanaged([]const u8) = .empty;
    defer list.deinit(std.testing.allocator);

    try appendUnique(std.testing.allocator, &list, "a");
    try appendUnique(std.testing.allocator, &list, "b");
    try appendUnique(std.testing.allocator, &list, "a");
    try std.testing.expectEqual(@as(usize, 2), list.items.len);
}
