const std = @import("std");
const config_mod = @import("config.zig");

const ReleaseConfig = config_mod.ReleaseConfig;

pub const Errors = error{
    MissingVersionPlaceholder,
    MultipleVersionPlaceholders,
    VersionPatternNotFound,
    AmbiguousVersionPattern,
};

/// Write content to a file path using the provided IO.
pub fn writeFile(io: std.Io, path: []const u8, content: []const u8) !void {
    const file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, content);
}

/// Read a file's content. Returns null if the file cannot be read.
pub fn readFile(io: std.Io, alloc: std.mem.Allocator, path: []const u8) ?[]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, alloc, std.Io.Limit.limited(1024 * 1024)) catch null;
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

/// Update a file's version by applying a pattern replacement.
pub fn updateFileVersion(io: std.Io, alloc: std.mem.Allocator, path: []const u8, pattern: []const u8, version: []const u8) !void {
    const content = readFile(io, alloc, path) orelse return error.FileNotFound;
    const updated = try replaceVersionByPattern(alloc, content, pattern, version);
    try writeFile(io, path, updated);
}

fn trimLeadingNewlines(text: []const u8) []const u8 {
    var index: usize = 0;
    while (index < text.len and (text[index] == '\r' or text[index] == '\n')) : (index += 1) {}
    return text[index..];
}

/// Update the changelog file: insert new changelog after the header, or prepend if no header match.
pub fn updateChangelogFile(io: std.Io, alloc: std.mem.Allocator, cfg: ReleaseConfig, changelog: []const u8) !void {
    if (cfg.skip.changelog) return;

    if (readFile(io, alloc, cfg.changelog_file)) |old| {
        if (cfg.header.len > 0 and std.mem.startsWith(u8, old, cfg.header)) {
            const rest = trimLeadingNewlines(old[cfg.header.len..]);
            const content = if (rest.len > 0)
                try std.fmt.allocPrint(alloc, "{s}{s}\n\n{s}\n", .{ cfg.header, changelog, rest })
            else
                try std.fmt.allocPrint(alloc, "{s}{s}\n", .{ cfg.header, changelog });
            try writeFile(io, cfg.changelog_file, content);
            return;
        }

        const content = try std.fmt.allocPrint(alloc, "{s}\n\n{s}\n", .{ changelog, old });
        try writeFile(io, cfg.changelog_file, content);
        return;
    }

    const content = if (cfg.header.len > 0)
        try std.fmt.allocPrint(alloc, "{s}{s}\n", .{ cfg.header, changelog })
    else
        try std.fmt.allocPrint(alloc, "{s}\n", .{changelog});
    try writeFile(io, cfg.changelog_file, content);
}

/// Append a value to the list only if it's not already present.
pub fn appendUnique(alloc: std.mem.Allocator, items: *std.ArrayListUnmanaged([]const u8), value: []const u8) !void {
    for (items.items) |existing| {
        if (std.mem.eql(u8, existing, value)) return;
    }
    try items.append(alloc, value);
}

// --- Tests ---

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
