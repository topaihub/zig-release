const std = @import("std");

pub const CliConfig = struct {
    repo_url: []const u8 = "",
    bump: []const u8 = "patch",
    config_path: []const u8 = "zig-release.json",
};

/// Parse command-line arguments into a CliConfig.
/// Recognizes: `--repo <url>`, `--config <path>`, and a positional bump argument.
pub fn parseArgs(init: std.process.Init, alloc: std.mem.Allocator) CliConfig {
    var args_it = std.process.Args.Iterator.initAllocator(init.minimal.args, alloc) catch return .{};
    _ = args_it.next(); // skip executable name

    var cfg = CliConfig{};
    while (args_it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--repo")) {
            cfg.repo_url = args_it.next() orelse "";
        } else if (std.mem.eql(u8, arg, "--config")) {
            cfg.config_path = args_it.next() orelse cfg.config_path;
        } else if (!std.mem.startsWith(u8, arg, "-")) {
            cfg.bump = arg;
        }
    }
    return cfg;
}
