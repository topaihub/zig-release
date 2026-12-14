const std = @import("std");

const eq = std.mem.eql;
const Text = []const u8;

const CliConfig = @import("../app/workflow.zig").CliConfig;

pub const usage =
    "usage: zig-release init [--dry-run]\n" ++
    "       zig-release patch|minor|major|VERSION [--push]  (interactive)\n" ++
    "       zig-release plan [--bump BUMP] [--output PATH]\n" ++
    "       zig-release finalize [--plan PATH] --yes [--push]\n" ++
    "       zig-release logs [--last | --open | --clean]\n" ++
    "       -h, --help   -V, --version   --verbose   --config PATH   --repo URL\n" ++
    "       plan only previews; finalize rechecks Wiki and installed artifacts before tagging.\n";

fn parseArgsIter(it: anytype) !CliConfig {
    var cfg = CliConfig{};
    _ = it.next();
    var positional: ?Text = null;
    var path_option: ?Text = null;
    var bump_option: ?Text = null;
    while (it.next()) |arg| {
        if (eq(u8, arg, "--verbose")) {
            cfg.verbose = true;
        } else if (eq(u8, arg, "--dry-run")) {
            cfg.dry_run = true;
        } else if (eq(u8, arg, "--wiki-exe") or eq(u8, arg, "--publish-exe")) {
            const slot = if (eq(u8, arg, "--wiki-exe")) &cfg.wiki_exe else &cfg.publish_exe;
            const path = try value(it);
            if (slot.* != null or !std.fs.path.isAbsolute(path)) return error.InvalidToolPath;
            slot.* = path;
        } else if (eq(u8, arg, "--repo")) {
            cfg.repo_url = try value(it);
        } else if (eq(u8, arg, "--config")) {
            cfg.config_path = try value(it);
        } else if (eq(u8, arg, "--output") or eq(u8, arg, "--plan")) {
            if (path_option != null) return error.InvalidArguments;
            path_option = arg;
            cfg.plan_path = try value(it);
        } else if (eq(u8, arg, "--bump")) {
            if (bump_option != null) return error.InvalidArguments;
            bump_option = try value(it);
        } else if (eq(u8, arg, "--push")) {
            cfg.push = true;
        } else if (eq(u8, arg, "--yes")) {
            cfg.yes = true;
        } else if (eq(u8, arg, "--help") or eq(u8, arg, "-h")) {
            return .{ .command = .help };
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return error.InvalidArguments;
        } else if (positional == null and cfg.command == .legacy and eq(u8, arg, "init")) {
            cfg.command = .init;
        } else if (positional == null and cfg.command == .legacy and eq(u8, arg, "plan")) {
            cfg.command = .plan;
        } else if (positional == null and cfg.command == .legacy and eq(u8, arg, "finalize")) {
            cfg.command = .finalize;
        } else {
            if (positional != null or arg.len == 0) return error.InvalidArguments;
            positional = arg;
        }
    }
    if (cfg.dry_run and cfg.command != .init) return error.InvalidArguments;
    switch (cfg.command) {
        .init => if (positional != null or cfg.push or cfg.yes or path_option != null or bump_option != null) return error.InvalidArguments,
        .legacy => {
            if (cfg.yes or path_option != null or bump_option != null) return error.InvalidArguments;
            if (positional == null) cfg.command = .help else cfg.bump = positional.?;
        },
        .plan => {
            if (cfg.yes or cfg.push or positional != null or
                (path_option != null and !eq(u8, path_option.?, "--output"))) return error.InvalidArguments;
            cfg.bump = bump_option orelse cfg.bump;
        },
        .help => return cfg,
        .finalize => {
            if (bump_option != null or (path_option != null and
                (!eq(u8, path_option.?, "--plan") or positional != null))) return error.InvalidArguments;
            cfg.plan_path = cfg.plan_path orelse positional;
        },
    }
    return cfg;
}

fn value(it: anytype) !Text {
    const arg = it.next() orelse return error.InvalidArguments;
    if (arg.len == 0 or std.mem.startsWith(u8, arg, "--")) return error.InvalidArguments;
    return arg;
}

pub fn parseArgsSlice(args: []const Text) !CliConfig {
    return parseSlice(args);
}

fn parseSlice(args: anytype) !CliConfig {
    const Iterator = struct {
        args: @TypeOf(args),
        index: usize = 0,

        fn next(self: *@This()) ?Text {
            if (self.index >= self.args.len) return null;
            const arg = self.args[self.index];
            self.index += 1;
            return arg;
        }
    };
    var it = Iterator{ .args = args };
    return parseArgsIter(&it);
}

pub fn parseArgs(init: std.process.Init, alloc: std.mem.Allocator) !CliConfig {
    return parseSlice(try init.minimal.args.toSlice(alloc));
}
