const std = @import("std");

pub const Errors = error{
    UnknownTemplateToken,
    MissingTemplateValue,
};

pub const TemplateValues = struct {
    hash: ?[]const u8 = null,
    previousTag: ?[]const u8 = null,
    currentTag: ?[]const u8 = null,
    version: ?[]const u8 = null,
    user: ?[]const u8 = null,
    id: ?[]const u8 = null,
};

fn templateValue(values: TemplateValues, token: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, token, "hash")) return values.hash;
    if (std.mem.eql(u8, token, "previousTag")) return values.previousTag;
    if (std.mem.eql(u8, token, "currentTag")) return values.currentTag;
    if (std.mem.eql(u8, token, "version")) return values.version;
    if (std.mem.eql(u8, token, "user")) return values.user;
    if (std.mem.eql(u8, token, "id")) return values.id;
    return null;
}

/// Render a template string by substituting `{{token}}` placeholders with values.
pub fn renderTemplate(alloc: std.mem.Allocator, template: []const u8, values: TemplateValues) ![]const u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(alloc);

    var i: usize = 0;
    while (i < template.len) {
        if (i + 1 < template.len and template[i] == '{' and template[i + 1] == '{') {
            const end_rel = std.mem.indexOf(u8, template[i + 2 ..], "}}") orelse return Errors.UnknownTemplateToken;
            const end = i + 2 + end_rel;
            const token = template[i + 2 .. end];
            const value = templateValue(values, token) orelse return Errors.MissingTemplateValue;
            try buf.appendSlice(alloc, value);
            i = end + 2;
            continue;
        }
        try buf.append(alloc, template[i]);
        i += 1;
    }

    const out = try alloc.dupe(u8, buf.items);
    buf.deinit(alloc);
    return out;
}

// --- Tests ---

test "renderTemplate substitutes known tokens" {
    const output = try renderTemplate(std.testing.allocator, "compare/{{previousTag}}...{{currentTag}}", .{
        .previousTag = "v1.0.0",
        .currentTag = "v1.1.0",
    });
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualStrings("compare/v1.0.0...v1.1.0", output);
}

test "renderTemplate multiple tokens" {
    const output = try renderTemplate(std.testing.allocator, "{{hash}} by {{user}}", .{
        .hash = "abc123",
        .user = "dev",
    });
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualStrings("abc123 by dev", output);
}

test "renderTemplate missing value returns error" {
    try std.testing.expectError(
        Errors.MissingTemplateValue,
        renderTemplate(std.testing.allocator, "{{currentTag}}", .{}),
    );
}

test "renderTemplate unknown token returns error" {
    try std.testing.expectError(
        Errors.UnknownTemplateToken,
        renderTemplate(std.testing.allocator, "{{unknown", .{}),
    );
}
