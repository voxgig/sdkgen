// The binary feature's digest plugin: SHA-256 and SHA-512, fed chunk by
// chunk and read once as base64. MD5 is not one.

const std = @import("std");
const h = @import("../../../../core/helpers.zig");
const feature = @import("../../../binary.zig");

const sha2 = std.crypto.hash.sha2;

const Sha = union(enum) {
    sha256: sha2.Sha256,
    sha512: sha2.Sha512,

    fn update(p: *anyopaque, chunk: []const u8) void {
        const self: *Sha = @ptrCast(@alignCast(p));
        switch (self.*) {
            .sha256 => |*s| s.update(chunk),
            .sha512 => |*s| s.update(chunk),
        }
    }

    fn digest(p: *anyopaque) []const u8 {
        const self: *Sha = @ptrCast(@alignCast(p));
        const enc = std.base64.standard.Encoder;
        switch (self.*) {
            .sha256 => |*s| {
                var out: [sha2.Sha256.digest_length]u8 = undefined;
                s.final(&out);
                const buf = h.A().alloc(u8, enc.calcSize(out.len)) catch return "";
                return enc.encode(buf, &out);
            },
            .sha512 => |*s| {
                var out: [sha2.Sha512.digest_length]u8 = undefined;
                s.final(&out);
                const buf = h.A().alloc(u8, enc.calcSize(out.len)) catch return "";
                return enc.encode(buf, &out);
            },
        }
    }
};

fn hasher(algorithm: []const u8) feature.Hasher {
    const sha = h.A().create(Sha) catch unreachable;
    sha.* = if (std.mem.eql(u8, algorithm, "sha-512")) .{ .sha512 = sha2.Sha512.init(.{}) } else .{ .sha256 = sha2.Sha256.init(.{}) };
    return .{ .ptr = @ptrCast(sha), .update = Sha.update, .digest = Sha.digest };
}

pub fn plugin() feature.DigestPlugin {
    return .{ .hasher = hasher };
}
