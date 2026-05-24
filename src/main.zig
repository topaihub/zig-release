const std = @import("std");
const cli_mod = @import("cli.zig");
const app_mod = @import("app.zig");

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const cli = cli_mod.parseArgs(init, alloc);
    try app_mod.run(init.io, alloc, cli);
}
