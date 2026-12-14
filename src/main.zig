const std = @import("std");
const cli_mod = @import("cli/args.zig");
const workflow = @import("app/workflow.zig");

pub fn main(init: std.process.Init) void {
    const alloc = init.arena.allocator();
    const cli = cli_mod.parseArgs(init, alloc) catch {
        std.Io.File.stderr().writeStreamingAll(init.io, cli_mod.usage) catch {};
        std.process.exit(2);
    };
    workflow.run(init.io, alloc, cli) catch |err| {
        const message = std.fmt.allocPrint(alloc, "zig-release: {s}\n", .{@errorName(err)}) catch "zig-release failed\n";
        std.Io.File.stderr().writeStreamingAll(init.io, message) catch {};
        std.process.exit(1);
    };
}
