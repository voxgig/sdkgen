// JSON text -> voxgig struct Value, via std.json at the boundary then
// fromStdJson (keeps the SDK runtime free of a hand-rolled parser). Used by
// the default live transport; the offline test transport builds Values
// directly.

const std = @import("std");
const vs = @import("voxgig-struct");
const h = @import("../core/helpers.zig");

// A body's text as json_parse takes it, without a byte-order mark at its start.
pub fn json_text(text: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, text, "\u{FEFF}")) text[3..] else text;
}

pub fn json_parse(src: []const u8) !vs.JsonValue {
    const parsed = try std.json.parseFromSlice(std.json.Value, h.A(), src, .{});
    return vs.fromStdJson(h.A(), parsed.value);
}
