const std = @import("std");

pub fn build(b: *std.Build) void {
    b.installFile("message.txt", "message.txt");
}
