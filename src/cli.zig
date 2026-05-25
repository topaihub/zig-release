const std = @import("std");

pub const CliConfig = struct {
    repo_url: []const u8 = "",
    bump: []const u8 = "patch",
    config_path: []const u8 = "zig-release.json",
};

fn parseArgsIter(it: anytype) CliConfig {
    var cfg = CliConfig{};
    _ = it.next(); // skip executable name
    while (it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--repo")) {
            cfg.repo_url = it.next() orelse "";
        } else if (std.mem.eql(u8, arg, "--config")) {
            cfg.config_path = it.next() orelse cfg.config_path;
        } else if (!std.mem.startsWith(u8, arg, "-")) {
            cfg.bump = arg;
        }
    }
    return cfg;
}

/// Parse a plain argv slice into a CliConfig.
/// Recognizes: `--repo <url>`, `--config <path>`, and a positional bump argument.
pub fn parseArgsSlice(args: []const []const u8) CliConfig {
    const Iterator = struct {
        args: []const []const u8,
        index: usize = 0,

        fn next(self: *@This()) ?[]const u8 {
            if (self.index >= self.args.len) return null;
            const arg = self.args[self.index];
            self.index += 1;
            return arg;
        }
    };

    var it = Iterator{ .args = args };
    return parseArgsIter(&it);
}

/// Parse command-line arguments into a CliConfig.
/// Recognizes: `--repo <url>`, `--config <path>`, and a positional bump argument.
pub fn parseArgs(init: std.process.Init, alloc: std.mem.Allocator) CliConfig {
    var args_it = std.process.Args.Iterator.initAllocator(init.minimal.args, alloc) catch return .{};
    defer args_it.deinit();
    return parseArgsIter(&args_it);
}
