// The bounded raw reader (the zig port of tm/ts/src/utility/codec/RawCodec.ts).
// The SDK ships no transport: the bound applies to what system.fetch returns.

const std = @import("std");
const h = @import("../../core/helpers.zig");
const err = @import("../../core/error.zig");
const ctxmod = @import("../../core/context.zig");
const binary = @import("../../core/binary.zig");
const response_mod = @import("../../core/response.zig");
const transfer = @import("../../core/transfer.zig");
const option = @import("../option.zig");

const Value = h.Value;
const Context = ctxmod.Context;
const Response = response_mod.Response;

fn header(headers: Value, name: []const u8) []const u8 {
    if (headers != .object) return "";
    var it = headers.object.iterator();
    while (it.next()) |kv| {
        if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name)) {
            return if (kv.value_ptr.* == .string) kv.value_ptr.*.string else h.scalar_str(kv.value_ptr.*);
        }
    }
    return "";
}

fn too_large(ctx: *Context, code: []const u8, max: usize, declared: ?usize) err.E {
    const at = option.path("limit.buffer");
    const msg = if (declared) |n|
        std.fmt.allocPrint(h.A(), "response: body of {d} bytes exceeds {s} ({d} bytes)", .{ n, at, max })
    else
        std.fmt.allocPrint(h.A(), "response: body is longer than {s} ({d} bytes)", .{ at, max });
    return ctx.fail(code, msg catch "response: body exceeds its limit");
}

// A body in chunks, as one slice: each chunk's bytes, in order.
fn joined(chunks: []const Value) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (chunks) |chunk| {
        out.appendSlice(h.A(), if (chunk == .string) chunk.string else h.stringify(chunk)) catch {};
    }
    return out.toOwnedSlice(h.A()) catch "";
}

// The whole body, refused past the bound: by its declared length before a
// byte is taken, else by the count. A file is also held to its declared
// length, and a read that fails is a truncated transfer.
pub fn read_bounded(ctx: *Context, response: *Response, max: usize, code: []const u8, file: bool) err.E![]const u8 {
    const stated: ?u64 = switch (transfer.headerInteger(response.headers, "content-length")) {
        .unfit => return too_large(ctx, code, max, null),
        .value => |n| n,
        .absent => null,
    };
    if (stated) |n| {
        if (max < n) return too_large(ctx, code, max, @intCast(@min(n, std.math.maxInt(usize))));
    }
    // A body handed over as a stream is read no further than the bound.
    const body: []const u8 = if (response.stream == .function) blk: {
        var out: std.ArrayList(u8) = .empty;
        while (out.items.len <= max) {
            const chunk = h.call_vfn(response.stream, h.vnull());
            if (chunk != .string) {
                const lapse: ?*err.ProjectNameError = if (ctx.transfer()) |t| t.lapse else null;
                if (response.cancel == .function) _ = h.call_vfn(response.cancel, h.vnull());
                if (file) return ctx.fail_err(transfer.bodyFailure(lapse, out.items.len, stated));
                if (lapse) |l| return ctx.fail_err(l);
                return ctx.fail("response_body_read", "response: body could not be read");
            }
            if (0 == chunk.string.len) break;
            out.appendSlice(h.A(), chunk.string) catch {};
            if (file) {
                if (transfer.lengthFailure(out.items.len, stated, false)) |e| return ctx.fail_err(e);
            }
        }
        break :blk out.items;
    } else switch (response.body) {
        .null => "",
        .string => |s| s,
        .array => |chunks| joined(chunks.data.items),
        else => |v| h.stringify(v),
    };
    if (max < body.len) return too_large(ctx, code, max, null);
    if (file) {
        if (transfer.lengthFailure(body.len, stated, true)) |e| return ctx.fail_err(e);
    }
    return body;
}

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

    const max = binary.max_buffer(ctx);
    const rs = h.getp(ctx.point, "response");

    if (h.getp(rs, "binary") == .bool and h.getp(rs, "binary").bool) {
        result.body = h.vnull();
        if (ctx.ctrl.transfer) |t| {
            if (std.mem.eql(u8, t.direction, "read")) {
                // A file is a 200's body, uncoded and of a declared type.
                if (200 != response.status) {
                    if (response.cancel == .function) _ = h.call_vfn(response.cancel, h.vnull());
                    const e = err.ProjectNameError.make("request_status", std.fmt.allocPrint(h.A(), "request: {d}: {s}", .{ response.status, response.status_text }) catch "");
                    e.status = response.status;
                    return ctx.fail_err(e);
                }
                switch (transfer.answeredFile(ctx.point, response.headers, true)) {
                    .err => |e| {
                        if (response.cancel == .function) _ = h.call_vfn(response.cancel, h.vnull());
                        return ctx.fail_err(e);
                    },
                    .ok => {},
                }
                t.bytes = try read_bounded(ctx, response, max, "binary_too_large", true);
            }
        }
        return;
    }

    const bytes = try read_bounded(ctx, response, max, "response_too_large", false);
    result.body = h.jo(&.{.{ binary.RAW_BODY, h.vstr(bytes) }});
    result.text = h.vstr(bytes);
}
