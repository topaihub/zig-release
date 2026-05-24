/// zig-release package root.
/// Re-exports modules for internal use and testing.
pub const cli = @import("cli.zig");
pub const config = @import("config.zig");
pub const git = @import("git.zig");
pub const version = @import("version.zig");
pub const template = @import("template.zig");
pub const changelog = @import("changelog.zig");
pub const files = @import("files.zig");
pub const app = @import("app.zig");

// Force test runner to discover all module tests
comptime {
    _ = @import("version.zig");
    _ = @import("template.zig");
    _ = @import("config.zig");
    _ = @import("changelog.zig");
    _ = @import("files.zig");
    _ = @import("app.zig");
}
