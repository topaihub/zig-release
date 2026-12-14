const std = @import("std");
const git = @import("../adapters/git.zig");
const files = @import("../adapters/files.zig");
const plans = @import("plan.zig");
const Text = []const u8;
const Io = std.Io;

fn exists(io: Io, path: Text, kind: Io.File.Kind) !bool {
    const stat = Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    if (stat.kind != kind) return error.UnsafeProjectPath;
    return true;
}

pub fn run(io: Io, a: std.mem.Allocator, path: Text, dry: bool) !void {
    if (!std.mem.eql(u8, path, "zig-release.json")) return error.InitRequiresDefaultConfig;
    const present = try exists(io, path, .file);
    const cfg = try files.loadReleaseConfig(io, a, path);
    const dir = Io.Dir.cwd();
    const package_version = try files.packageVersion(io, a);
    const head = try git.runRaw(io, a, &.{ "rev-parse", "--verify", "--quiet", "HEAD^{commit}" });
    const tag = switch (head.exit_code) {
        0 => try plans.latestTag(io, a, cfg.tag_prefix, head.stdout),
        1 => "",
        else => {
            @import("../diagnostics.zig").child("git", head.exit_code, null, head.stderr);
            return error.GitFailed;
        },
    };
    const branch = try git.run(io, a, &.{ "branch", "--show-current" });
    const project = std.fs.path.basename(try git.run(io, a, &.{ "rev-parse", "--show-toplevel" }));
    const remote = git.detectRepoUrl(io, a).len != 0;
    const wiki = try exists(io, "wiki", .directory);
    const publish = try exists(io, "zig-publish.json", .file);
    if (!present and !dry) {
        var f = try dir.createFileAtomic(io, path, .{});
        defer f.deinit(io);
        try f.file.writeStreamingAll(io, "{\n  \"tagPrefix\": \"v\",\n  \"reviewedOnly\": false\n}\n");
        try f.link(io);
    }
    try Io.File.stdout().writeStreamingAll(io, try std.fmt.allocPrint(a, "Project: {s} | branch: {s} | origin configured: {}\nPackage: {s} | latest matching tag: {s}\nWiki: {} | publish manifest: {} | reviewed only: {}\n{s} {s}\n{s}Next: commit project configuration, then zig-release plan\n", .{ project, if (branch.len == 0) "(detached)" else branch, remote, package_version, if (tag.len == 0) "(none)" else tag, wiki, publish, cfg.reviewed_only, if (present) "Kept" else if (dry) "Would create" else "Created", path, if (tag.len == 0) "No release tag: first bump starts at 0.0.0, not the package version. Review history first.\n" else "" }));
}
