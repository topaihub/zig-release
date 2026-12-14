const std = @import("std");
const cli_mod = @import("cli/args.zig");
const workflow = @import("app/workflow.zig");

pub fn main(init: std.process.Init) void {
    const alloc = init.arena.allocator();
    var log = @import("diagnostics.zig").Log.begin(init, "zig-release", @import("cli_options").version);
    const args = init.minimal.args.toSlice(alloc) catch |err| log.fail("usage", err, 2);
    // addReleaseStep prepends tool paths before the consumer's command.
    var offset: usize = 1;
    while (offset + 1 < args.len and (std.mem.eql(u8, args[offset], "--wiki-exe") or std.mem.eql(u8, args[offset], "--publish-exe") or
        std.mem.eql(u8, args[offset], "--repo") or std.mem.eql(u8, args[offset], "--config"))) offset += 2;
    if (offset < args.len and std.mem.eql(u8, args[offset], "logs")) return log.manage(args[offset + 1 ..]);
    const stdout = std.Io.File.stdout();
    if (args.len == 1 or std.mem.eql(u8, args[1], "--help") or std.mem.eql(u8, args[1], "-h"))
        return stdout.writeStreamingAll(init.io, cli_mod.usage) catch |err| log.fail("output", err, 1);
    if (std.mem.eql(u8, args[1], "--version") or std.mem.eql(u8, args[1], "-V"))
        return stdout.writeStreamingAll(init.io, "zig-release " ++ @import("cli_options").version ++ "\n") catch |err| log.fail("output", err, 1);
    const cli = cli_mod.parseArgsSlice(args) catch |err| {
        std.Io.File.stderr().writeStreamingAll(init.io, cli_mod.usage) catch {};
        log.fail("usage", err, 2);
    };
    if (cli.command == .help) return stdout.writeStreamingAll(init.io, cli_mod.usage) catch |err| log.fail("output", err, 1);
    log.command = if (cli.command != .legacy) @tagName(cli.command) else for ([_][]const u8{ "patch", "minor", "major" }) |name| {
        if (std.mem.eql(u8, cli.bump, name)) break name;
    } else "[version]";
    if (cli.verbose) std.debug.print("zig-release: {s}, config={s}\n", .{ @tagName(cli.command), cli.config_path });
    workflow.run(init.io, alloc, cli) catch |err| {
        const hint = switch (err) {
            error.ReviewedOnly => "use zig-release plan and review before finalize",
            error.DirtyWorkTree => "commit or move pending changes before finalizing",
            error.FirstReleaseDowngrade => "first release would lower build.zig.zon; choose an explicit version at least as high as the package version",
            error.PathAlreadyExists => "keep the previous plan; choose another --output path",
            error.ReleaseCheckFailed => "check zig-wiki and zig-publish verify with the selected plan",
            else => "check the Git project root and zig-release --help",
        };
        const message = std.fmt.allocPrint(alloc, "zig-release: {s}; {s}\n", .{ @errorName(err), hint }) catch "zig-release failed\n";
        std.Io.File.stderr().writeStreamingAll(init.io, message) catch {};
        log.fail(@tagName(cli.command), err, 1);
    };
}
