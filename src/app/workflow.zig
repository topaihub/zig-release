//! Apply reviewed plans only after rechecking Git and installed artifacts.
const std = @import("std");
const app = @import("release.zig");
const git = @import("../adapters/git.zig");
const files = @import("../adapters/files.zig");
const gate = @import("../adapters/checks.zig").gate;
const plans = @import("plan.zig");
const protocol = @import("../core/protocol.zig");
const Text = []const u8;
const eq = std.mem.eql;

fn requireRoot(io: std.Io, a: std.mem.Allocator) !void {
    const prefix = try git.run(io, a, &.{ "rev-parse", "--show-prefix" });
    if (prefix.len != 0) return error.RunFromRepositoryRoot;
    const shallow = try git.run(io, a, &.{ "rev-parse", "--is-shallow-repository" });
    if (!eq(u8, shallow, "false")) return error.ShallowRepository;
}

const requireClean = git.requireClean;

fn requireCurrent(io: std.Io, a: std.mem.Allocator, code_head: Text, current: Text) !void {
    if (eq(u8, code_head, current)) return;
    _ = git.run(io, a, &.{ "merge-base", "--is-ancestor", code_head, current }) catch return error.StalePlan;
    // A release can include follow-up documentation commits, while the code scope stays pinned.
    const scope = try std.fmt.allocPrint(a, "{s}..{s}", .{ code_head, current });
    const bytes = try git.run(io, a, &.{ "log", "--format=", "--name-only", "-z", "--no-renames", "--diff-merges=first-parent", scope, "--" });
    var paths = std.mem.tokenizeScalar(u8, bytes, 0);
    while (paths.next()) |path| {
        if (!std.mem.startsWith(u8, path, "wiki/") and !std.mem.startsWith(u8, path, "docs/")) return error.StalePlan;
    }
}

pub const CliConfig = struct {
    command: enum { help, init, legacy, plan, finalize } = .legacy,
    dry_run: bool = false,
    verbose: bool = false,
    wiki_exe: ?Text = null,
    publish_exe: ?Text = null,
    repo_url: Text = "",
    bump: Text = "patch",
    config_path: Text = "zig-release.json",
    plan_path: ?Text = null,
    push: bool = false,
    yes: bool = false,
};

pub fn run(io: std.Io, a: std.mem.Allocator, cli: CliConfig) !void {
    if (cli.command == .help) return;
    try requireRoot(io, a);
    if (cli.command == .init) return @import("initialize.zig").run(io, a, cli.config_path, cli.dry_run);
    const cfg = try files.loadReleaseConfig(io, a, cli.config_path);
    if (cfg.reviewed_only and cli.command == .legacy) return error.ReviewedOnly;
    const repo_url = if (cli.repo_url.len != 0) cli.repo_url else git.detectRepoUrl(io, a);
    const current = try plans.head(io, a);
    if (cli.command == .legacy) return app.run(io, a, cfg, repo_url, current, cli.bump, cli.push);
    if (cli.command == .plan) {
        const proposal = try plans.generate(io, a, cfg, repo_url, current, cli.bump);
        const path = cli.plan_path orelse plans.default_path;
        if (!protocol.validPath(path)) return error.InvalidPlanPath;
        try files.writePlan(io, path, plans.default_path, try plans.encode(a, proposal.plan));
        try std.Io.File.stdout().writeStreamingAll(io, try std.fmt.allocPrint(a, "Wrote release plan: {s}\n", .{path}));
        for (proposal.plan.commits) |commit| if (!commit.complete) {
            try std.Io.File.stderr().writeStreamingAll(io, try std.fmt.allocPrint(a, "Incomplete commit: {s}\n", .{commit.hash}));
        };
        return;
    }

    const path = cli.plan_path orelse plans.default_path;
    if (!protocol.validPath(path)) return error.InvalidPlanPath;
    const bytes = try files.readPlan(io, a, path, plans.size_limit);
    const saved = try std.json.parseFromSliceLeaky(plans.Plan, a, bytes, .{ .allocate = .alloc_if_needed });
    if (saved.schema != 1 or !plans.fullHash(saved.code_head)) return error.InvalidPlan;
    try requireCurrent(io, a, saved.code_head, current);
    const expected = try plans.generate(io, a, cfg, repo_url, saved.code_head, saved.bump);
    if (!eq(u8, try plans.encode(a, saved), try plans.encode(a, expected.plan))) return error.PlanChanged;
    if (expected.plan.commits.len == 0) return error.EmptyRelease;
    for (expected.plan.commits) |commit| if (!commit.complete) return error.IncompleteCommit;
    if (!cli.yes) return error.ConfirmationRequired;
    try requireClean(io, a, path);
    const wiki = cli.wiki_exe orelse "zig-wiki";
    try gate(io, a, &.{ wiki, "check" });
    if (cfg.reviewed_only) try gate(io, a, &.{ wiki, "report", "--release-plan", path });
    try gate(io, a, &.{ cli.publish_exe orelse "zig-publish", "verify", "--release-plan", path });
    if (!eq(u8, bytes, try files.readPlan(io, a, path, plans.size_limit))) return error.PlanChanged;
    try requireClean(io, a, path);
    if (!eq(u8, current, try plans.head(io, a))) return error.StalePlan;
    // Use the same release tag selection on both sides of the documentation review.
    const latest = try plans.latestTag(io, a, cfg.tag_prefix, current);
    if (!eq(u8, latest, expected.previous_tag)) return error.StalePlan;
    try app.apply(io, a, cfg, expected.previous_tag, saved.proposed_tag, saved.proposed_version, expected.plan.changelog_preview, cli.push);
}
