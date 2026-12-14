//! Internal test root. The public build integration lives in build.zig.
pub const cli = @import("cli/args.zig");
pub const git = @import("adapters/git.zig");
pub const app = @import("app/workflow.zig");
pub const version = @import("core/version.zig");

test {
    _ = cli;
    _ = git;
    _ = app;
    _ = version;
    _ = @import("app/release.zig");
    _ = @import("app/plan.zig");
    _ = @import("core/template.zig");
    _ = @import("core/config.zig");
    _ = @import("core/protocol.zig");
    _ = @import("core/changelog.zig");
    _ = @import("adapters/files.zig");
    _ = @import("adapters/checks.zig");
    _ = @import("diagnostics.zig");
}
