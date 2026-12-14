const std = @import("std");
const cli = @import("zig-release").cli;

test "cli defaults" {
    const cfg = try cli.parseArgsSlice(&.{"zig-release"});
    try std.testing.expectEqualStrings("", cfg.repo_url);
    try std.testing.expectEqualStrings("patch", cfg.bump);
    try std.testing.expectEqualStrings("zig-release.json", cfg.config_path);
}

test "init preview cannot be used for a release or push" {
    const preview = try cli.parseArgsSlice(&.{ "zig-release", "init", "--dry-run" });
    try std.testing.expect(preview.command == .init and preview.dry_run);
    try std.testing.expectError(error.InvalidArguments, cli.parseArgsSlice(&.{ "zig-release", "init", "--push" }));
    try std.testing.expectError(error.InvalidArguments, cli.parseArgsSlice(&.{ "zig-release", "patch", "--dry-run" }));
}

test "cli parses positional bump" {
    const cfg = try cli.parseArgsSlice(&.{ "zig-release", "minor" });
    try std.testing.expectEqualStrings("minor", cfg.bump);
}

test "cli parses repo and config flags" {
    const cfg = try cli.parseArgsSlice(&.{
        "zig-release",
        "--repo",
        "https://example.com/repo",
        "--config",
        "custom.json",
        "major",
    });
    try std.testing.expectEqualStrings("https://example.com/repo", cfg.repo_url);
    try std.testing.expectEqualStrings("custom.json", cfg.config_path);
    try std.testing.expectEqualStrings("major", cfg.bump);
}

test "cli preserves explicit version" {
    const cfg = try cli.parseArgsSlice(&.{ "zig-release", "2.5.0" });
    try std.testing.expectEqualStrings("2.5.0", cfg.bump);
}
