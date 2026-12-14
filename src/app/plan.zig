//! A release plan describes immutable Git commits, independently of the working tree.
const std = @import("std");
const config = @import("../core/config.zig");
const git = @import("../adapters/git.zig");
const version = @import("../core/version.zig");
const changelog = @import("../core/changelog.zig");
const protocol = @import("../core/protocol.zig");
const Text = []const u8;
const Allocator = std.mem.Allocator;
const eq = std.mem.eql;

pub const default_path = ".zig-release/plan.json";
pub const size_limit = 4 * 1024 * 1024;

pub const Plan = struct {
    schema: u32 = 1,
    repository: Text,
    base_ref: ?Text,
    code_head: Text,
    proposed_version: Text,
    proposed_tag: Text,
    bump: Text,
    changed_paths: []const Text,
    commits: []const protocol.Commit,
    changelog_preview: Text,
};

pub const Proposal = struct { plan: Plan, previous_tag: Text };

pub fn fullHash(value: Text) bool {
    if (value.len != 40 and value.len != 64) return false;
    for (value) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}

pub fn head(io: std.Io, a: Allocator) !Text {
    const result = try git.run(io, a, &.{ "rev-parse", "--verify", "HEAD^{commit}" });
    if (!fullHash(result)) return error.InvalidCommit;
    return result;
}

pub fn latestTag(io: std.Io, a: Allocator, prefix: Text, commit: Text) !Text {
    if (!fullHash(commit)) return error.InvalidCommit;
    const pattern = try std.fmt.allocPrint(a, "{s}[0-9]*", .{prefix});
    const tags = try git.run(io, a, &.{ "tag", "--merged", commit, "--list", "--", pattern });
    if (tags.len == 0) return "";
    return git.run(io, a, &.{ "describe", "--tags", "--abbrev=0", "--match", pattern, commit });
}

pub fn generate(io: std.Io, a: Allocator, cfg: config.ReleaseConfig, repo_url: Text, code_head: Text, bump: Text) !Proposal {
    const previous_tag = try latestTag(io, a, cfg.tag_prefix, code_head);
    return fromTag(io, a, cfg, repo_url, code_head, bump, previous_tag, cfg.initial_base);
}

fn initialBase(io: std.Io, a: Allocator, base: Text, code_head: Text) !Text {
    // Peeling alone would also accept an annotated tag's object ID or an abbreviated SHA-256.
    const ref = try std.fmt.allocPrint(a, "{s}^{{commit}}", .{base});
    const resolved = git.run(io, a, &.{ "rev-parse", "--verify", "--end-of-options", ref }) catch |err| switch (err) {
        error.GitFailed => return error.InvalidInitialBase,
        else => return err,
    };
    if (!eq(u8, resolved, base)) return error.InvalidInitialBase;
    _ = git.run(io, a, &.{ "merge-base", "--is-ancestor", base, code_head }) catch |err| switch (err) {
        error.GitFailed => return error.InvalidInitialBase,
        else => return err,
    };
    const warning = "Warning: initialBase {s} excludes this commit and its ancestors from release review and the changelog.\n";
    try std.Io.File.stderr().writeStreamingAll(io, try std.fmt.allocPrint(a, warning, .{base}));
    return base;
}

pub fn fromTag(io: std.Io, a: Allocator, cfg: config.ReleaseConfig, repo_url: Text, code_head: Text, bump: Text, previous_tag: Text, initial_base: ?Text) !Proposal {
    const current = if (previous_tag.len == 0) [3]u32{ 0, 0, 0 } else try version.parseVersion(previous_tag, cfg.tag_prefix);
    const next = try version.bumpVersion(current, bump);
    if (previous_tag.len == 0) {
        const declared = try std.SemanticVersion.parse(try @import("../adapters/files.zig").packageVersion(io, a));
        const proposal: std.SemanticVersion = .{ .major = next[0], .minor = next[1], .patch = next[2] };
        if (proposal.order(declared) == .lt) return error.FirstReleaseDowngrade;
    }
    const root = try git.run(io, a, &.{ "rev-parse", "--show-toplevel" });
    const base_ref: ?Text = if (previous_tag.len != 0) blk: {
        const ref = try std.fmt.allocPrint(a, "refs/tags/{s}^{{commit}}", .{previous_tag});
        const base = try git.run(io, a, &.{ "rev-parse", "--verify", "--end-of-options", ref });
        if (!fullHash(base)) return error.InvalidCommit;
        break :blk base;
    } else if (initial_base) |base| try initialBase(io, a, base, code_head) else null;
    const range = if (base_ref) |base| try std.fmt.allocPrint(a, "{s}..{s}", .{ base, code_head }) else code_head;
    const diff = if (base_ref != null)
        try git.run(io, a, &.{ "diff", "--name-only", "-z", "--no-relative", "--no-renames", "--ignore-submodules=none", "--no-ext-diff", "--no-textconv", range, "--" })
    else
        try git.run(io, a, &.{ "ls-tree", "--full-tree", "-r", "--name-only", "-z", code_head });
    var paths: std.ArrayList(Text) = .empty;
    var path_iter = std.mem.tokenizeScalar(u8, diff, 0);
    while (path_iter.next()) |path| {
        if (!protocol.validPath(path) or !std.unicode.utf8ValidateSlice(path)) return error.UnsupportedPath;
        try paths.append(a, path);
    }
    const raw = try git.run(io, a, &.{
        "-c",  "trailer.separators=:",                                       "-c",         "trailer.change-class.key=Change-Class",
        "log", "--no-show-signature",                                        "--no-notes", "--no-merges",
        "-z",  "--format=tformat:%H%x00%s%x00%B%x00%(trailers:only,unfold)", range,        "--",
    });
    if (!std.unicode.utf8ValidateSlice(raw)) return error.InvalidCommitEncoding;
    var fields = std.mem.splitScalar(u8, raw, 0);
    var commits: std.ArrayList(protocol.Commit) = .empty;
    var entries: std.ArrayList(changelog.Entry) = .empty;
    defer entries.deinit(a);
    while (fields.next()) |hash| {
        if (hash.len == 0 and fields.peek() == null) break;
        if (!fullHash(hash)) return error.InvalidCommit;
        const subject = fields.next() orelse return error.InvalidCommit;
        const message = fields.next() orelse return error.InvalidCommit;
        const trailers = fields.next() orelse return error.InvalidCommit;
        const active_doc = protocol.requiresDocUpdate(trailers) and protocol.hasActiveDoc(try git.run(io, a, &.{
            "diff-tree", "--root", "--no-renames", "--no-commit-id", "-r", "--name-only", "-z", "--diff-filter=AM", hash, "--", "wiki/active/",
        }));
        const commit = try protocol.parse(a, hash, message, trailers, paths.items, active_doc);
        try commits.append(a, commit);
        try entries.append(a, .{ .hash = hash, .message = subject, .note = commit.trailers.@"Release-Note" });
    }
    const proposed_version = try version.formatVersion(a, next);
    const tag = try version.formatTag(a, cfg.tag_prefix, next);
    const tag_ref = try std.fmt.allocPrint(a, "refs/tags/{s}", .{tag});
    _ = try git.run(io, a, &.{ "check-ref-format", tag_ref });
    if (tag[0] == '-') return error.InvalidTag;
    const date = try git.run(io, a, &.{ "show", "-s", "--no-show-signature", "--format=%cs", code_head, "--" });
    return .{
        .previous_tag = previous_tag,
        .plan = .{
            .repository = std.fs.path.basename(root),
            .base_ref = base_ref,
            .code_head = code_head,
            .proposed_version = proposed_version,
            .proposed_tag = tag,
            .bump = bump,
            .changed_paths = paths.items,
            .commits = commits.items,
            .changelog_preview = try changelog.generateChangelog(a, cfg, repo_url, previous_tag, tag, proposed_version, date, entries.items),
        },
    };
}

pub fn encode(a: Allocator, plan: Plan) !Text {
    const bytes = try std.json.Stringify.valueAlloc(a, plan, .{ .whitespace = .indent_2, .emit_null_optional_fields = true });
    if (bytes.len >= size_limit) return error.PlanTooLarge;
    return bytes;
}
