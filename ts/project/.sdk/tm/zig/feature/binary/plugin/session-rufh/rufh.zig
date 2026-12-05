// "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-15
// (interop version 10): appends carry Upload-Offset and Upload-Complete, the
// last one true, and a server's Upload-Limit max-append-size bounds each.

const std = @import("std");
const h = @import("../../../../core/helpers.zig");
const transfer = @import("../../../../core/transfer.zig");
const feature = @import("../../../binary.zig");

const Value = h.Value;

const REVISION = "draft-ietf-httpbis-resumable-upload-15";

const INTEROP_VERSION = "10";

const APPEND_TYPE = "application/partial-upload";

fn offsetHeaders() []const [2][]const u8 {
    return &.{.{ "upload-draft-interop-version", INTEROP_VERSION }};
}

fn appendHeaders(offset: u64, _: u64, last: bool) []const [2][]const u8 {
    const out = h.A().alloc([2][]const u8, 4) catch unreachable;
    out[0] = .{ "upload-draft-interop-version", INTEROP_VERSION };
    out[1] = .{ "upload-offset", std.fmt.allocPrint(h.A(), "{d}", .{offset}) catch "" };
    out[2] = .{ "upload-complete", if (last) "?1" else "?0" };
    out[3] = .{ "content-type", APPEND_TYPE };
    return out;
}

// Digits only; unfit when the value does not fit.
fn offsetOf(headers: Value) transfer.HeaderInt {
    return transfer.headerInteger(headers, "upload-offset");
}

fn sizeOf(headers: Value) transfer.HeaderInt {
    return transfer.headerInteger(headers, "upload-length");
}

// Upload-Complete is a structured boolean; anything else says nothing.
fn completeOf(headers: Value) ?bool {
    const text = std.mem.trim(u8, transfer.header(headers, "upload-complete"), " \t");
    if (std.mem.eql(u8, text, "?1")) return true;
    if (std.mem.eql(u8, text, "?0")) return false;
    return null;
}

// Upload-Limit is a structured dictionary; only max-append-size bounds an append.
fn limitOf(headers: Value) ?u64 {
    var items = std.mem.splitScalar(u8, transfer.header(headers, "upload-limit"), ',');
    while (items.next()) |item| {
        const eq = std.mem.indexOfScalar(u8, item, '=') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, item[0..eq], " \t"), "max-append-size")) continue;
        const text = std.mem.trim(u8, item[eq + 1 ..], " \t");
        if (0 == text.len) continue;
        for (text) |c| {
            if (!std.ascii.isDigit(c)) break;
        } else {
            const n = std.fmt.parseInt(u64, text, 10) catch continue;
            if (0 < n and n <= transfer.SAFE_MAX) return n;
        }
    }
    return null;
}

pub fn plugin() feature.SessionPlugin {
    return .{
        .name = "session-rufh",
        .dialect = "ietf",
        .revision = REVISION,
        .offsetHeaders = offsetHeaders,
        .appendHeaders = appendHeaders,
        .offsetOf = offsetOf,
        .sizeOf = sizeOf,
        .limitOf = limitOf,
        .completeOf = completeOf,
    };
}
