const std = @import("std");

pub const Commit = struct {
    hash: []const u8,
    type: []const u8,
    scope: []const u8,
    subject: []const u8,
    trailers: Trailers,
    complete: bool,
};

pub const Trailers = struct {
    @"Change-Class": ?[]const u8 = null,
    @"Docs-Impact": ?[]const u8 = null,
    @"Release-Note": ?[]const u8 = null,
    Affected: []const []const u8 = &.{},
    Verification: []const []const u8 = &.{},
    @"BREAKING CHANGE": ?[]const u8 = null,
};

pub const CommitType = enum { feat, fix, docs, refactor, perf, build, @"test", ci, chore, revert };
const ChangeClass = enum { api, behavior, internal, build, docs, security, @"test" };
const DocsImpact = enum { none, review, update };
const ReleaseNote = enum { yes, no };
const TrailerTag = std.meta.FieldEnum(Trailers);
const BodyTag = enum { why, what, contract };
const eql = std.mem.eql;
const startsWith = std.mem.startsWith;

/// Use an arena for the plan lifetime. Strings borrow the inputs except for a
/// folded migration recovered from the raw message. The allocator also backs
/// the Affected and Verification arrays. Invalid declarations set complete=false.
/// Affected uses the release diff, while update evidence is local to this commit.
pub fn parse(a: std.mem.Allocator, hash: []const u8, message: []const u8, git_trailers: []const u8, changed_paths: []const []const u8, active_doc: bool) !Commit {
    var lines = std.mem.splitScalar(u8, message, '\n');
    const header = parseHeader(std.mem.trimEnd(u8, lines.first(), "\r"));
    var complete = header.valid;

    var body: [3]?[]const u8 = @splat(null);
    while (lines.next()) |line| {
        const pair = field(line) orelse continue;
        const tag = std.meta.stringToEnum(BodyTag, pair.key) orelse continue;
        if (pair.value.len == 0 or body[@backingInt(tag)] != null) complete = false;
        body[@backingInt(tag)] = pair.value;
    }
    for (body) |value| {
        if (value == null) complete = false;
    }

    var trailers: Trailers = .{};
    var seen: std.EnumSet(TrailerTag) = .empty;
    var affected: std.ArrayList([]const u8) = .empty;
    defer affected.deinit(a);
    var verification: std.ArrayList([]const u8) = .empty;
    defer verification.deinit(a);

    var trailer_lines = std.mem.splitScalar(u8, git_trailers, '\n');
    while (trailer_lines.next()) |line| {
        if (trim(line).len == 0) continue;
        const pair = field(line) orelse {
            complete = false;
            continue;
        };
        const tag = std.meta.stringToEnum(TrailerTag, pair.key) orelse {
            complete = false;
            continue;
        };
        switch (tag) {
            .Affected => {
                if (!affectedInDiff(pair.value, changed_paths)) complete = false;
                if (pair.value.len != 0) try affected.append(a, pair.value);
            },
            .Verification => {
                // A trailer declares a command. Its execution is independent evidence.
                if (pair.value.len == 0) complete = false else try verification.append(a, pair.value);
            },
            inline else => |single| {
                if (seen.contains(single)) {
                    complete = false;
                    continue;
                }
                seen.insert(single);
                const valid = switch (single) {
                    .@"Change-Class" => std.meta.stringToEnum(ChangeClass, pair.value) != null,
                    .@"Docs-Impact" => std.meta.stringToEnum(DocsImpact, pair.value) != null,
                    .@"Release-Note" => std.meta.stringToEnum(ReleaseNote, pair.value) != null,
                    .@"BREAKING CHANGE" => pair.value.len != 0,
                    else => unreachable,
                };
                if (valid) @field(trailers, @tagName(single)) = pair.value else complete = false;
            },
        }
    }
    // Git's trailer keys cannot contain spaces, so it omits the Conventional
    // Commits migration key. Look for it in the raw terminal trailer block.
    const migration = if (seen.contains(.@"BREAKING CHANGE")) Migration{} else try rawMigration(a, message);
    errdefer if (migration.owned) a.free(migration.value.?);
    if (!seen.contains(.@"BREAKING CHANGE")) trailers.@"BREAKING CHANGE" = migration.value;
    if (!migration.valid) complete = false;
    if (trailers.@"Change-Class" == null or trailers.@"Docs-Impact" == null or
        trailers.@"Release-Note" == null or affected.items.len == 0 or verification.items.len == 0 or
        header.breaking != (trailers.@"BREAKING CHANGE" != null)) complete = false;

    if (trailers.@"Docs-Impact") |impact| {
        if (eql(u8, impact, "update")) {
            if (!active_doc) complete = false;
        } else if (eql(u8, impact, "none")) {
            // The shared schema has only complete. Require review or update when
            // the commit declares a public API change, migration or contract change.
            const contract = body[@backingInt(BodyTag.contract)] orelse "";
            if (eql(u8, trailers.@"Change-Class" orelse "", "api") or header.breaking or
                (contract.len != 0 and !eql(u8, contract, "none"))) complete = false;
        }
    }

    trailers.Affected = try affected.toOwnedSlice(a);
    errdefer a.free(trailers.Affected);
    trailers.Verification = try verification.toOwnedSlice(a);
    return .{
        .hash = hash,
        .type = header.type,
        .scope = header.scope,
        .subject = header.subject,
        .trailers = trailers,
        .complete = complete,
    };
}

const Header = struct {
    type: []const u8 = "",
    scope: []const u8 = "",
    subject: []const u8,
    breaking: bool = false,
    valid: bool = false,
};

fn parseHeader(line: []const u8) Header {
    var header: Header = .{ .subject = line };
    const colon = std.mem.indexOfScalar(u8, line, ':') orelse return header;
    const prefix = line[0..colon];
    header.breaking = std.mem.endsWith(u8, prefix, "!");
    const label = prefix[0 .. prefix.len - @intFromBool(header.breaking)];
    header.subject = trim(line[colon + 1 ..]);
    const open = std.mem.indexOfScalar(u8, label, '(') orelse {
        header.type = label;
        return header;
    };
    header.type = label[0..open];
    if (label[label.len - 1] != ')') return header;
    header.scope = label[open + 1 .. label.len - 1];
    if (std.meta.stringToEnum(CommitType, header.type) == null or !validScope(header.scope)) return header;
    header.valid = header.subject.len != 0 and line[colon + 1] == ' ' and
        !std.mem.endsWith(u8, header.subject, ".");
    return header;
}

const Migration = struct {
    value: ?[]const u8 = null,
    valid: bool = true,
    owned: bool = false,
};

fn rawMigration(a: std.mem.Allocator, message: []const u8) !Migration {
    const text = std.mem.trimEnd(u8, message, " \t\r\n");
    var lines = std.mem.splitScalar(u8, text, '\n');
    _ = lines.first();
    var terminal: []const u8 = "";
    while (lines.next()) |line| {
        if (trim(line).len == 0) terminal = lines.rest();
    }
    lines = std.mem.splitScalar(u8, terminal, '\n');
    var value: ?[]const u8 = null;
    var unfolded: std.ArrayList(u8) = .empty;
    defer unfolded.deinit(a);
    while (lines.next()) |line| {
        const prefix = "BREAKING CHANGE:";
        if (!startsWith(u8, line, prefix)) continue;
        if (value != null) return .{ .valid = false };
        value = trim(line[prefix.len..]);
        while (lines.peek()) |next| {
            if (next.len == 0 or (next[0] != ' ' and next[0] != '\t')) break;
            _ = lines.next();
            const continuation = trim(next);
            if (continuation.len == 0) continue;
            if (value.?.len == 0) {
                value = continuation;
                continue;
            }
            if (unfolded.items.len == 0) try unfolded.appendSlice(a, value.?);
            try unfolded.append(a, ' ');
            try unfolded.appendSlice(a, continuation);
        }
        if (value.?.len == 0) return .{ .valid = false };
    }
    if (unfolded.items.len != 0) return .{ .value = try unfolded.toOwnedSlice(a), .owned = true };
    return .{ .value = value };
}

fn validScope(scope: []const u8) bool {
    if (scope.len == 0 or !std.ascii.isAlphanumeric(scope[0])) return false;
    for (scope) |c| {
        if (std.ascii.isUpper(c) or !(std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.')) return false;
    }
    return true;
}

fn field(line: []const u8) ?struct { key: []const u8, value: []const u8 } {
    const colon = std.mem.indexOfScalar(u8, line, ':') orelse return null;
    return .{ .key = line[0..colon], .value = trim(line[colon + 1 ..]) };
}

fn trim(value: []const u8) []const u8 {
    return std.mem.trim(u8, value, " \t\r");
}

/// A normalized, repository-relative Git path using forward slashes.
pub fn validPath(path: []const u8) bool {
    for (path) |c| {
        if (c < 0x20 or c == 0x7f or c == '\\' or c == ':') return false;
    }
    var components = std.mem.splitScalar(u8, path, '/');
    while (components.next()) |component| {
        if (component.len == 0 or eql(u8, component, ".") or eql(u8, component, "..")) return false;
    }
    return true;
}

/// Only an update declaration needs an extra per-commit Git query.
pub fn requiresDocUpdate(git_trailers: []const u8) bool {
    var lines = std.mem.splitScalar(u8, git_trailers, '\n');
    while (lines.next()) |line| {
        const pair = field(line) orelse continue;
        if (eql(u8, pair.key, "Docs-Impact") and eql(u8, pair.value, "update")) return true;
    }
    return false;
}

pub fn hasActiveDoc(paths: []const u8) bool {
    var iter = std.mem.tokenizeScalar(u8, paths, 0);
    while (iter.next()) |path| {
        if (startsWith(u8, path, "wiki/active/") and std.mem.endsWith(u8, path, ".md")) return true;
    }
    return false;
}

fn affectedInDiff(value: []const u8, changed_paths: []const []const u8) bool {
    const directory = std.mem.endsWith(u8, value, "/");
    const path = value[0 .. value.len - @intFromBool(directory)];
    if (!validPath(path)) return false;
    for (changed_paths) |changed| {
        if (!directory and eql(u8, changed, path)) return true;
        if (changed.len > path.len and changed[path.len] == '/' and startsWith(u8, changed, path)) return true;
    }
    return false;
}

test "release protocol validates declarations against the fixed diff" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const message = "fix(router)!: reject duplicate routes\r\n\r\nwhy: ambiguity\r\nwhat: stable error\r\ncontract: route validation";
    const trailers = "Change-Class: api\r\nDocs-Impact: update\r\nRelease-Note: yes\r\nAffected: pkg/router/\r\nAffected: old.zig\r\nVerification: zig build test\r\nVerification: zig build check\r\n";
    const migration = "BREAKING CHANGE: rename duplicate routes\r\n";
    const paths: []const []const u8 = &.{ "pkg/router/src/root.zig", "old.zig", "wiki/active/contracts/router.md" };
    try std.testing.expect(requiresDocUpdate(trailers));
    try std.testing.expect(!hasActiveDoc("wiki/archive/old.md\x00wiki/active/pic.png\x00"));
    try std.testing.expect(hasActiveDoc("old.zig\x00wiki/active/contracts/router.md\x00"));
    try std.testing.expect(!(try parse(a, "hash", message, trailers ++ migration, paths, false)).complete);
    const commit = try parse(a, "hash", message, trailers ++ migration, paths, true);
    try std.testing.expect(commit.complete);
    try std.testing.expectEqualStrings("fix", commit.type);
    try std.testing.expectEqualStrings("router", commit.scope);
    try std.testing.expectEqualStrings("rename duplicate routes", commit.trailers.@"BREAKING CHANGE".?);
    try std.testing.expectEqualStrings("zig build check", commit.trailers.Verification[1]);

    const with_raw_migration = message ++ "\r\n\r\n" ++ trailers ++ migration ++ "  in config\r\n";
    const from_git = try parse(a, "hash", with_raw_migration, trailers, paths, true);
    try std.testing.expect(from_git.complete);
    try std.testing.expectEqualStrings("rename duplicate routes in config", from_git.trailers.@"BREAKING CHANGE".?);

    const cases = [_]struct { []const u8, []const u8, []const []const u8 }{
        .{ message, trailers, paths },
        .{ message, trailers ++ "BREAKING CHANGE: \n", paths },
        .{ with_raw_migration ++ migration, trailers, paths },
        .{ message ++ "\n\nBREAKING CHANGE: body example\n\n" ++ trailers, trailers, paths },
        .{ "fix(router): reject duplicate routes\n\nwhy: ambiguity\nwhat: stable error\ncontract: none", trailers ++ migration, paths },
        .{ "oops(router)!: change\n\nwhy: one\nwhat: two\ncontract: three", trailers ++ migration, paths },
        .{ "fix(bad scope)!: change\n\nwhy: one\nwhat: two\ncontract: three", trailers ++ migration, paths },
        .{ "fix!: change\n\nwhy: one\nwhat: two\ncontract: three", trailers ++ migration, paths },
        .{ "fix(router)!: change\n\nwhy: \nwhat: two\ncontract: three", trailers ++ migration, paths },
        .{ message, trailers ++ migration ++ "Release-Note: yes\n", paths },
        .{ message, trailers ++ migration ++ "release-note: yes\n", paths },
        .{ message, trailers ++ migration ++ "Affected: ../old.zig\n", paths },
        .{ message, trailers ++ migration ++ "Affected: /old.zig\n", paths },
        .{ message, trailers ++ migration ++ "Affected: C:\\old.zig\n", paths },
        .{ message, trailers ++ migration ++ "Verification: \n", paths },
        .{ message, trailers ++ migration, &.{ "pkg/router-extra/file.zig", "old.zig", "wiki/active/router.md" } },
    };
    for (cases) |case| {
        try std.testing.expect(!(try parse(a, "hash", case[0], case[1], case[2], true)).complete);
    }

    const no_docs = "Change-Class: api\nDocs-Impact: none\nRelease-Note: yes\nAffected: old.zig\nVerification: zig build test\n";
    const ordinary = "fix(router): report ambiguity\n\nwhy: ambiguity\nwhat: stable error\ncontract: none";
    try std.testing.expect(!(try parse(a, "hash", ordinary, no_docs, paths, false)).complete);
    const internal = "Change-Class: internal\nDocs-Impact: none\nRelease-Note: no\nAffected: old.zig\nVerification: zig build test\n";
    try std.testing.expect((try parse(a, "hash", ordinary, internal, paths, false)).complete);
}
