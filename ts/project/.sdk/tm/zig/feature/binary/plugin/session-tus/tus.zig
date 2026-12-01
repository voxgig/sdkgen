// tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
// request, appends with Upload-Offset, and reads the offset back from the
// answer. No extension is asked for.

const std = @import("std");
const h = @import("../../../../core/helpers.zig");
const transfer = @import("../../../../core/transfer.zig");
const feature = @import("../../../binary.zig");

const Value = h.Value;

const TUS_VERSION = "1.0.0";

const APPEND_TYPE = "application/offset+octet-stream";

fn offsetHeaders() []const [2][]const u8 {
    return &.{.{ "tus-resumable", TUS_VERSION }};
}

fn appendHeaders(offset: u64, _: u64, _: bool) []const [2][]const u8 {
    const out = h.A().alloc([2][]const u8, 3) catch unreachable;
    out[0] = .{ "tus-resumable", TUS_VERSION };
    out[1] = .{ "upload-offset", std.fmt.allocPrint(h.A(), "{d}", .{offset}) catch "" };
    out[2] = .{ "content-type", APPEND_TYPE };
    return out;
}

// Digits only; unfit when the value does not fit.
fn offsetOf(headers: Value) transfer.HeaderInt {
    return transfer.headerInteger(headers, "upload-offset");
}

fn sizeOf(headers: Value) transfer.HeaderInt {
    return transfer.headerInteger(headers, "upload-length");
}

pub fn plugin() feature.SessionPlugin {
    return .{
        .name = "session-tus",
        .dialect = "tus",
        .revision = "tus 1.0.0",
        .offsetHeaders = offsetHeaders,
        .appendHeaders = appendHeaders,
        .offsetOf = offsetOf,
        .sizeOf = sizeOf,
    };
}
