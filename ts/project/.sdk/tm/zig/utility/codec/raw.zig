// The raw codec (the zig port of tm/ts/src/utility/codec/RawCodec.ts).

const std = @import("std");
const h = @import("../../core/helpers.zig");
const err = @import("../../core/error.zig");
const ctxmod = @import("../../core/context.zig");
const binary = @import("../../core/binary.zig");
const transfer = @import("../../core/transfer.zig");
const utility = @import("../../core/utility.zig");

const Context = ctxmod.Context;

// A raw success body: text into the record under `$body`, and as the result's
// text; bytes only into a binary handle's read, never into the record.
pub fn read_raw(ctx: *Context) err.E!void {
    const response = ctx.response orelse return;
    const result = ctx.result orelse return;
    // The binary feature's copy, when it moves this transfer.
    if (ctx.transfer()) |t| {
        if (t.receive) |recv| {
            result.body = h.vnull();
            return recv.call(recv.ptr, ctx, response);
        }
    }

    const rs = h.getp(ctx.point, "response");

    if (h.getp(rs, "binary") == .bool and h.getp(rs, "binary").bool) {
        result.body = h.vnull();
        if (ctx.ctrl.transfer) |t| {
            if (std.mem.eql(u8, t.direction, "read")) {
                // A file is a 200's body, uncoded and of a declared type.
                if (200 != response.status) {
                    utility.release_body(response);
                    const e = err.ProjectNameError.make("request_status", std.fmt.allocPrint(h.A(), "request: {d}: {s}", .{ response.status, response.status_text }) catch "");
                    e.status = response.status;
                    return ctx.fail_err(e);
                }
                switch (transfer.answeredFile(ctx.point, response.headers, true)) {
                    .err => |e| {
                        utility.release_body(response);
                        return ctx.fail_err(e);
                    },
                    .ok => {},
                }
                t.bytes = try utility.read_bounded(ctx, response, binary.max_buffer(ctx), "binary_too_large", true);
            }
        }
        return;
    }

    const text = try utility.read_text(ctx, response);
    result.body = utility.text_record(text);
    result.text = text;
}
