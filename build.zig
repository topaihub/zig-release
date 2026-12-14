const std = @import("std");

pub fn build(b: *std.Build) void {
    const optimize = b.standardOptimizeOption(.{});
    const zig_release_module = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = b.graph.host,
    });

    const release_exe = b.addExecutable(.{
        .name = "zig-release",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .optimize = optimize,
            .target = b.graph.host,
        }),
    });

    const options = b.addOptions();
    options.addOption([]const u8, "version", @import("build.zig.zon").version);
    release_exe.root_module.addOptions("cli_options", options);
    b.installArtifact(release_exe);

    const run = b.addRunArtifact(release_exe);
    // Zig 0.17.1: `Build.args` 已移除；透传参数改用 addPassthruArgs()，
    // 对应 `zig build run -- <args>`。
    run.addPassthruArgs();
    const run_step = b.step("run", "Run release tool");
    run_step.dependOn(&run.step);

    const self_release = b.addRunArtifact(release_exe);
    self_release.setCwd(b.path("."));
    self_release.addPassthruArgs();
    const release_step = b.step("release", "Prepare a local release (-- patch|minor|major)");
    release_step.dependOn(&self_release.step);

    const test_step = b.step("test", "Run unit tests");
    // Imported modules do not register their own tests with consumer test roots.
    const unit_tests = b.addTest(.{ .root_module = zig_release_module });
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);
    const test_files = [_][]const u8{
        "tests/cli_test.zig",
        "tests/git_test.zig",
        "tests/version_test.zig",
        "tests/app_test.zig",
    };
    inline for (test_files) |test_file| {
        const tests = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(test_file),
                .target = b.graph.host,
            }),
        });
        tests.root_module.addImport("zig-release", zig_release_module);
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }
}

/// Add a `zig build release -- patch|minor|major` step to the consuming project.
/// Repo URL is auto-detected from `git remote get-url origin` if not specified.
pub fn addReleaseStep(
    b: *std.Build,
    dep: *std.Build.Dependency,
    options: struct {
        repo_url: ?[]const u8 = null,
        config_path: ?[]const u8 = null,
        wiki: ?*std.Build.Dependency = null,
        publish: ?*std.Build.Dependency = null,
    },
) void {
    const release_step = b.step("release", "Prepare a local release (-- patch|minor|major)");
    const release_exe = dep.artifact("zig-release");
    const run = b.addRunArtifact(release_exe);
    run.setCwd(b.path("."));
    if (options.wiki) |wiki| {
        run.addArg("--wiki-exe");
        run.addArtifactArg2(wiki.artifact("zig-wiki"), .{ .make_absolute = true });
    }
    if (options.publish) |publish| {
        run.addArg("--publish-exe");
        run.addArtifactArg2(publish.artifact("zig-publish"), .{ .make_absolute = true });
    }
    if (options.repo_url) |url| {
        run.addArg("--repo");
        run.addArg(url);
    }
    if (options.config_path) |path| {
        run.addArg("--config");
        run.addArg(path);
    }
    run.addPassthruArgs();
    release_step.dependOn(&run.step);
}
