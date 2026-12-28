// Transport response wrapper (mirrors go core/response.go). The `json` entry
// stays a function thunk so bodies can be re-read repeatedly.

const h = @import("helpers.zig");
const err = @import("error.zig");
const Value = h.Value;

pub const Response = struct {
    status: i64 = -1,
    status_text: []const u8 = "",
    headers: Value = .{ .null = {} },
    json: Value = .{ .null = {} },
    body: Value = .{ .null = {} },
    // An answer that names no body is read by its json alone.
    json_only: bool = false,
    err: ?*err.ProjectNameError = null,
    // Set by a transport that could not read a non-blank body as JSON.
    unreadable: bool = false,
    // The body unread, as the transport contract's `stream`: a function
    // answering the next chunk, and an empty one at the end.
    stream: Value = .{ .null = {} },
    // A supplied fetch's optional release of the body it holds.
    cancel: Value = .{ .null = {} },

    pub fn make(resmap: Value) *Response {
        const r = h.A().create(Response) catch unreachable;
        const status: i64 = switch (h.getp(resmap, "status")) {
            .null => -1,
            else => |s| h.to_int(s),
        };
        r.* = .{
            .status = status,
            .status_text = h.get_str(resmap, "statusText") orelse "",
            .headers = h.getp(resmap, "headers"),
            .json = h.getp(resmap, "json"),
            .body = h.getp(resmap, "body"),
            .json_only = h.is_noval(h.getp(resmap, "body")) and @import("utility.zig").has_body(resmap),
            .err = null,
            .unreadable = h.get_bool(resmap, "unreadable") orelse false,
            .stream = h.getp(resmap, "stream"),
            .cancel = h.getp(resmap, "cancel"),
        };
        return r;
    }
};
