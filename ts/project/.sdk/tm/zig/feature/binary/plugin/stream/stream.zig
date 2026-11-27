// The binary feature's stream plugin: content read as it is sent, once, from
// a caller's reader. It is never buffered to be sent again.

const std = @import("std");
const h = @import("../../../../core/helpers.zig");
const errmod = @import("../../../../core/error.zig");
const binary = @import("../../../../core/binary.zig");
const feature = @import("../../../binary.zig");

const SdkError = errmod.ProjectNameError;

const StreamContent = struct {
    reader: binary.Reader,
    size: ?u64,
    spent: bool = false,
    count: u64 = 0,

    fn spentOf(p: *anyopaque) bool {
        const self: *StreamContent = @ptrCast(@alignCast(p));
        return self.spent;
    }

    fn open(p: *anyopaque) binary.OpenResult {
        const self: *StreamContent = @ptrCast(@alignCast(p));
        if (self.spent) {
            return .{ .err = SdkError.make("binary_source_spent", "A stream source is read once, and this one has been: " ++
                "build a new one to send it again.") };
        }
        self.spent = true;
        return .{ .ok = .{ .ptr = p, .readFn = read } };
    }

    // The caller's reader, held to the size its source declared.
    fn read(p: *anyopaque, buf: []u8) binary.ReadResult {
        const self: *StreamContent = @ptrCast(@alignCast(p));
        const n = switch (self.reader.read(buf)) {
            .err => |e| return .{ .err = e },
            .n => |n| n,
        };
        self.count += n;
        if (self.size) |size| {
            if (size < self.count) {
                return .{ .err = SdkError.make("binary_source_refused", std.fmt.allocPrint(h.A(),
                    "A stream source gave more than the {d} bytes it declared.", .{size}) catch "") };
            }
            if (0 == n and self.count != size) {
                return .{ .err = SdkError.make("binary_source_refused", std.fmt.allocPrint(h.A(),
                    "A stream source gave {d} of the {d} bytes it declared.", .{ self.count, size }) catch "") };
            }
        }
        return .{ .n = n };
    }
};

fn source(reader: binary.Reader, size: ?u64, name: ?[]const u8, ty: ?[]const u8) binary.Res(binary.BinarySource) {
    const content = h.A().create(StreamContent) catch unreachable;
    content.* = .{ .reader = reader, .size = size };
    var src = binary.BinarySource.bytes("", name, ty);
    src.content = .{
        .ptr = @ptrCast(content),
        .kind = "stream",
        .size = size,
        .replayable = false,
        .spentFn = StreamContent.spentOf,
        .openFn = StreamContent.open,
    };
    return .{ .ok = src };
}

pub fn plugin() feature.StreamPlugin {
    return .{ .source = source };
}
