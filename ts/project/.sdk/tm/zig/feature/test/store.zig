// The test feature's byte store: a slot's bytes per (entity, record id,
// slot), kept beside the records and never inside one. A read answers the
// bytes as the transport contract's response stream, a chunk per call.

const std = @import("std");
const h = @import("../../core/helpers.zig");
const err = @import("../../core/error.zig");
const ctxmod = @import("../../core/context.zig");
const transfer = @import("../../core/transfer.zig");
const utilmod = @import("../../core/utility.zig");

const Value = h.Value;
const Context = ctxmod.Context;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Sha512 = std.crypto.hash.sha2.Sha512;

const OCTET = "application/octet-stream";

const CHUNK: usize = 65536;

pub const StoredSlot = struct {
    data: []const u8,
    ty: []const u8,
    etag: ?[]const u8 = null,
    digest: ?[]const u8 = null,
    // Seeded with no type: a read answers the operation's declared media.
    untyped: bool = false,
};

pub const SlotKind = enum { read, write, parts };

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}

fn isTrue(v: Value) bool {
    return v == .bool and v.bool;
}

fn kindOf(v: Value) []const u8 {
    return h.get_str(v, "kind") orelse "";
}

pub fn binaryFields(point: Value) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const fields = h.getp(h.getp(point, "body"), "fields");
    if (fields == .array) {
        for (fields.array.data.items) |f| {
            if (!isTrue(h.getp(f, "binary"))) continue;
            if (h.get_str(f, "name")) |n| out.append(h.A(), n) catch {};
        }
    }
    return out.items;
}

// Whether the entity answers its own bytes: an unnamed load point whose
// response is raw and binary.
fn unnamedRead(config: Value, entname: []const u8) bool {
    const points = h.getpath(&.{ "entity", entname, "op", "load", "points" }, config);
    if (points != .array) return false;
    for (points.array.data.items) |p| {
        const res = h.getp(p, "response");
        if (eql(kindOf(res), "raw") and isTrue(h.getp(res, "binary")) and
            h.get_str(h.getp(p, "select"), "$action") == null) return true;
    }
    return false;
}

// What a point moves: bytes out of a slot, bytes into one, or a multipart
// body whose binary fields each fill a slot. A raw binary body is a slot
// write only when the slot is named, or is the entity's own bytes; any other
// is the plain operation's body, not kept.
pub fn slotKind(config: Value, entname: []const u8, point: Value, opname: []const u8) ?SlotKind {
    const writes = eql(opname, "create") or eql(opname, "update") or eql(opname, "patch");
    const res = h.getp(point, "response");
    const body = h.getp(point, "body");
    if (eql(opname, "load") and eql(kindOf(res), "raw") and isTrue(h.getp(res, "binary"))) return .read;
    if (writes and eql(kindOf(body), "raw") and isTrue(h.getp(body, "binary")) and
        (h.get_str(h.getp(point, "select"), "$action") != null or unnamedRead(config, entname))) return .write;
    if (writes and eql(kindOf(body), "multipart") and 0 < binaryFields(point).len) return .parts;
    return null;
}

pub fn pathParams(point: Value) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const parts = h.getp(point, "parts");
    if (parts == .array) {
        for (parts.array.data.items) |p| {
            if (p == .string) out.appendSlice(h.A(), utilmod.path_names(p.string)) catch {};
        }
    }
    return out.items;
}

// The parameter each part of a path starts with, where it starts with one.
pub fn leadParams(point: Value) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const parts = h.getp(point, "parts");
    if (parts == .array) {
        for (parts.array.data.items) |p| {
            if (p != .string or !std.mem.startsWith(u8, p.string, "{")) continue;
            const names = utilmod.path_names(p.string);
            if (0 < names.len) out.append(h.A(), names[0]) catch {};
        }
    }
    return out.items;
}

fn base64(raw: []const u8) []const u8 {
    const enc = std.base64.standard.Encoder;
    const out = h.A().alloc(u8, enc.calcSize(raw.len)) catch return "";
    return enc.encode(out, raw);
}

fn tagged(stored: StoredSlot) StoredSlot {
    if (stored.etag != null) return stored;
    var out = stored;
    var sum: [32]u8 = undefined;
    Sha256.hash(stored.data, &sum, .{});
    if (out.digest == null) out.digest = fmt("sha-256=:{s}:", .{base64(&sum)});
    const hex = std.fmt.bytesToHex(sum[0..16].*, .lower);
    out.etag = fmt("\"{s}\"", .{&hex});
    return out;
}

fn describe(stored: StoredSlot) Value {
    const out = h.jo(&.{
        .{ "size", h.vnum(@intCast(stored.data.len)) },
        .{ "type", h.vstr(stored.ty) },
    });
    if (stored.etag) |e| h.setp(out, "etag", h.vstr(e));
    return out;
}

fn header(headers: Value, name: []const u8) []const u8 {
    if (headers != .object) return "";
    var it = headers.object.iterator();
    while (it.next()) |kv| {
        if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name) and kv.value_ptr.* == .string) return kv.value_ptr.*.string;
    }
    return "";
}

fn weakEql(a: []const u8, b: []const u8) bool {
    const x = if (std.mem.startsWith(u8, a, "W/")) a[2..] else a;
    const y = if (std.mem.startsWith(u8, b, "W/")) b[2..] else b;
    return eql(x, y);
}

fn listed(list: []const u8, etag: []const u8, weak: bool) bool {
    var it = std.mem.splitScalar(u8, list, ',');
    while (it.next()) |raw| {
        const tag = std.mem.trim(u8, raw, " \t");
        if (0 == tag.len) continue;
        if (if (weak) weakEql(tag, etag) else eql(tag, etag)) return true;
    }
    return false;
}

// The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), if any.
fn precondition(stored: ?StoredSlot, headers: Value, read: bool) ?i64 {
    const if_match = std.mem.trim(u8, header(headers, "if-match"), " \t");
    if (0 < if_match.len) {
        const s = stored orelse return 412;
        if (!eql(if_match, "*") and !listed(if_match, s.etag orelse "", false)) return 412;
    }
    const if_none = std.mem.trim(u8, header(headers, "if-none-match"), " \t");
    if (stored) |s| {
        if (0 < if_none.len and (eql(if_none, "*") or listed(if_none, s.etag orelse "", true))) {
            return if (read) 304 else 412;
        }
    }
    return null;
}

const Range = union(enum) { span: [2]usize, none };

fn digits(s: []const u8) bool {
    for (s) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return true;
}

// One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`. Anything else is
// ignored, as a server may: the whole answers.
fn rangeOf(text: []const u8, size: usize) ?Range {
    const lower = std.ascii.allocLowerString(h.A(), std.mem.trim(u8, text, " \t")) catch return null;
    if (!std.mem.startsWith(u8, lower, "bytes")) return null;
    const rest = std.mem.trimStart(u8, lower[5..], " \t");
    if (0 == rest.len or rest[0] != '=') return null;
    const spec = std.mem.trim(u8, rest[1..], " \t");
    const dash = std.mem.indexOfScalar(u8, spec, '-') orelse return null;
    const a = std.mem.trim(u8, spec[0..dash], " \t");
    const b = std.mem.trim(u8, spec[dash + 1 ..], " \t");
    if (!digits(a) or !digits(b) or (0 == a.len and 0 == b.len)) return null;
    if (0 == a.len) {
        const last = std.fmt.parseInt(usize, b, 10) catch return null;
        if (0 == last or 0 == size) return .none;
        return .{ .span = .{ size -| last, size - 1 } };
    }
    const start = std.fmt.parseInt(usize, a, 10) catch return null;
    const end = if (0 == b.len) size -| 1 else std.fmt.parseInt(usize, b, 10) catch return null;
    if (size <= start) return .none;
    if (end < start) return null;
    return .{ .span = .{ start, @min(end, size - 1) } };
}

// An upload's `Repr-Digest` in SHA-256 or SHA-512, where it sends one, must
// match what arrived.
fn digestHolds(field: []const u8, data: []const u8) bool {
    var it = std.mem.splitScalar(u8, field, ',');
    while (it.next()) |item| {
        const eq = std.mem.indexOfScalar(u8, item, '=') orelse continue;
        const label = std.ascii.allocLowerString(h.A(), std.mem.trim(u8, item[0..eq], " \t")) catch continue;
        const value = std.mem.trim(u8, item[eq + 1 ..], " \t");
        const inner = if (2 <= value.len and value[0] == ':' and value[value.len - 1] == ':') value[1 .. value.len - 1] else "";
        if (eql(label, "sha-256")) {
            var sum: [32]u8 = undefined;
            Sha256.hash(data, &sum, .{});
            return eql(inner, base64(&sum));
        }
        if (eql(label, "sha-512")) {
            var sum: [64]u8 = undefined;
            Sha512.hash(data, &sum, .{});
            return eql(inner, base64(&sum));
        }
    }
    return true;
}

// The whole wire body of a write: a function answering the next chunk ("" at
// the end), or the bytes the definition carries.
pub fn wireBody(fetchdef: Value) ?[]const u8 {
    const body = h.getp(fetchdef, "body");
    if (body == .string) return body.string;
    if (body != .function) return "";
    var out: std.ArrayList(u8) = .empty;
    while (true) {
        const chunk = h.call_vfn(body, h.vnull());
        if (chunk != .string) return null;
        if (0 == chunk.string.len) return out.items;
        out.appendSlice(h.A(), chunk.string) catch {};
    }
}

pub const Part = struct { name: []const u8, ty: ?[]const u8, data: []const u8 };

// The parts of a multipart body, by the boundary its content type names.
pub fn multipartParts(body: []const u8, content_type: []const u8) ?[]const Part {
    const at = std.mem.indexOf(u8, content_type, "boundary=") orelse return null;
    var boundary = content_type[at + 9 ..];
    if (std.mem.indexOfScalar(u8, boundary, ';')) |semi| boundary = boundary[0..semi];
    boundary = std.mem.trim(u8, boundary, " \t\"");
    const delim = fmt("--{s}", .{boundary});
    var out: std.ArrayList(Part) = .empty;
    var pos = std.mem.indexOf(u8, body, delim) orelse return null;
    while (true) {
        const start = pos + delim.len;
        if (std.mem.startsWith(u8, body[start..], "--")) return out.items;
        const next = std.mem.indexOfPos(u8, body, start, delim) orelse return null;
        if (next < start + 4) return null;
        const chunk = body[start + 2 .. next - 2];
        const split = std.mem.indexOf(u8, chunk, "\r\n\r\n") orelse return null;
        var name: ?[]const u8 = null;
        var ty: ?[]const u8 = null;
        var lines = std.mem.splitSequence(u8, chunk[0..split], "\r\n");
        while (lines.next()) |line| {
            const lower = std.ascii.allocLowerString(h.A(), line) catch line;
            if (std.mem.startsWith(u8, lower, "content-disposition:")) {
                var ps = std.mem.splitScalar(u8, line, ';');
                while (ps.next()) |raw| {
                    const p = std.mem.trim(u8, raw, " \t");
                    if (std.mem.startsWith(u8, p, "name=")) name = std.mem.trim(u8, p[5..], "\"");
                }
            } else if (std.mem.startsWith(u8, lower, "content-type:")) {
                ty = std.mem.trim(u8, line[13..], " \t");
            }
        }
        if (name) |n| out.append(h.A(), .{ .name = n, .ty = ty, .data = chunk[split + 4 ..] }) catch {};
        pos = next;
    }
}

const Chunks = struct {
    data: []const u8,
    at: usize = 0,

    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Chunks = @ptrCast(@alignCast(p));
        const end = @min(self.data.len, self.at + CHUNK);
        const chunk = self.data[self.at..end];
        self.at = end;
        return h.vstr(chunk);
    }
};

fn answer(status: i64, text: []const u8, pairs: []const [2][]const u8) Value {
    const headers = h.omap();
    for (pairs) |p| h.setp(headers, p[0], h.vstr(p[1]));
    return h.jo(&.{
        .{ "status", h.vnum(status) },
        .{ "statusText", h.vstr(text) },
        .{ "headers", headers },
        .{ "json", h.json_thunk(h.vnull()) },
        .{ "body", h.vstr("") },
    });
}

fn bytesAnswer(status: i64, text: []const u8, headers: Value, data: []const u8) Value {
    const out = h.jo(&.{
        .{ "status", h.vnum(status) },
        .{ "statusText", h.vstr(text) },
        .{ "headers", headers },
        .{ "json", h.json_thunk(h.vnull()) },
    });
    const c = h.A().create(Chunks) catch unreachable;
    c.* = .{ .data = data };
    h.setp(out, "stream", h.callable(@ptrCast(c), Chunks.call));
    return out;
}

pub const ByteStore = struct {
    slots: std.StringHashMapUnmanaged(StoredSlot) = .empty,

    pub fn make() *ByteStore {
        const s = h.A().create(ByteStore) catch unreachable;
        s.* = .{};
        return s;
    }

    fn key(entity: []const u8, id: Value, slot: []const u8) []const u8 {
        const ids = if (id == .string) id.string else h.jsonify_compact(id);
        return fmt("{s}\x00{s}\x00{s}", .{ entity, ids, slot });
    }

    fn put(self: *ByteStore, k: []const u8, stored: StoredSlot) void {
        self.slots.put(h.A(), k, stored) catch {};
    }

    // `{ <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`,
    // where content is a string of bytes. The unnamed slot is seeded as
    // `$body`; a seeded digest is answered as given.
    pub fn seed(self: *ByteStore, seeds: Value) void {
        if (seeds != .object) return;
        var ei = seeds.object.iterator();
        while (ei.next()) |e| {
            if (e.value_ptr.* != .object) continue;
            var ii = e.value_ptr.*.object.iterator();
            while (ii.next()) |i| {
                if (i.value_ptr.* != .object) continue;
                var si = i.value_ptr.*.object.iterator();
                while (si.next()) |s| {
                    const v = s.value_ptr.*;
                    const plain = v == .object;
                    const data = h.get_str(if (plain) v else h.jo(&.{.{ "data", v }}), "data") orelse "";
                    const slot = if (eql(s.key_ptr.*, "$body")) "" else s.key_ptr.*;
                    self.put(key(e.key_ptr.*, h.vstr(i.key_ptr.*), slot), .{
                        .data = data,
                        .ty = (if (plain) h.get_str(v, "type") else null) orelse OCTET,
                        .untyped = (if (plain) h.get_str(v, "type") else null) == null,
                        .digest = if (plain) h.get_str(v, "digest") else null,
                    });
                }
            }
        }
    }

    fn lessThan(_: void, a: []const u8, b: []const u8) bool {
        return std.mem.lessThan(u8, a, b);
    }

    // Slots described, never their bytes: `{ entity: { id: { slot: { size, type, etag } } } }`.
    pub fn view(self: *ByteStore) Value {
        var keys: std.ArrayList([]const u8) = .empty;
        var it = self.slots.iterator();
        while (it.next()) |kv| keys.append(h.A(), kv.key_ptr.*) catch {};
        std.mem.sort([]const u8, keys.items, {}, lessThan);
        const out = h.omap();
        for (keys.items) |k| {
            const stored = tagged(self.slots.get(k).?);
            self.put(k, stored);
            var parts = std.mem.splitScalar(u8, k, 0);
            const entity = parts.next() orelse "";
            const id = parts.next() orelse "";
            const slot = parts.next() orelse "";
            if (h.getp(out, entity) != .object) h.setp(out, entity, h.omap());
            const ents = h.getp(out, entity);
            if (h.getp(ents, id) != .object) h.setp(ents, id, h.omap());
            const one = h.getp(ents, id);
            one.object.put(slot, describe(stored)) catch {};
        }
        return out;
    }

    fn explain(ctx: *Context, stored: StoredSlot) void {
        const c = ctx.ctrl;
        if (!c.has_explain()) return;
        const prior = h.getp(c.explain, "test");
        const t = if (prior == .object) prior else h.omap();
        h.setp(t, "slot", describe(stored));
        h.setp(c.explain, "test", t);
    }

    // A slot read or write, on the record `ent` the point's path names.
    pub fn answerSlot(self: *ByteStore, ctx: *Context, entity: []const u8, ent: Value, fetchdef: Value, kind: SlotKind) Value {
        const slot = h.get_str(h.getp(ctx.point, "select"), "$action") orelse "";
        const k = key(entity, h.getp(ent, "id"), slot);
        const headers = h.getp(fetchdef, "headers");
        var stored: ?StoredSlot = null;
        if (self.slots.get(k)) |s| {
            stored = tagged(s);
            self.put(k, stored.?);
        }

        if (kind == .write) {
            const data = wireBody(fetchdef) orelse return answer(400, "Bad Request", &.{});
            if (precondition(stored, headers, false) != null) return answer(412, "Precondition Failed", &.{});
            if (!digestHolds(header(headers, "repr-digest"), data)) return answer(400, "Digest Mismatch", &.{});
            const ty = std.mem.trim(u8, header(headers, "content-type"), " \t");
            const fresh = tagged(.{ .data = h.A().dupe(u8, data) catch data, .ty = if (0 == ty.len) OCTET else ty });
            self.put(k, fresh);
            explain(ctx, fresh);
            const out = answer(200, "OK", &.{ .{ "content-type", "application/json" }, .{ "etag", fresh.etag.? } });
            h.setp(out, "json", h.json_thunk(h.clone(ent)));
            return out;
        }

        const s = stored orelse return answer(404, "Not found", &.{});
        explain(ctx, s);
        const size = s.data.len;
        const etag = s.etag orelse "";

        if (precondition(s, headers, true)) |status| {
            if (412 == status) return answer(412, "Precondition Failed", &.{});
            return answer(304, "Not Modified", &.{.{ "etag", etag }});
        }

        // A type that the read does not declare gives way to the one that it does.
        const undeclared = s.untyped or !transfer.declaredType(ctx.point, transfer.essence(s.ty));
        const media = if (undeclared) h.get_str(h.getp(ctx.point, "response"), "media") else null;
        const tags = h.jo(&.{
            .{ "etag", h.vstr(etag) },
            .{ "accept-ranges", h.vstr("bytes") },
            .{ "repr-digest", h.vstr(s.digest orelse "") },
            .{ "content-type", h.vstr(media orelse s.ty) },
        });
        const if_range = std.mem.trim(u8, header(headers, "if-range"), " \t");
        const range = if (0 == if_range.len or eql(if_range, etag)) rangeOf(header(headers, "range"), size) else null;
        if (range) |r| switch (r) {
            .none => return answer(416, "Range Not Satisfiable", &.{.{ "content-range", fmt("bytes */{d}", .{size}) }}),
            .span => |sp| {
                h.setp(tags, "content-length", h.vstr(fmt("{d}", .{sp[1] - sp[0] + 1})));
                h.setp(tags, "content-range", h.vstr(fmt("bytes {d}-{d}/{d}", .{ sp[0], sp[1], size })));
                return bytesAnswer(206, "Partial Content", tags, s.data[sp[0] .. sp[1] + 1]);
            },
        };
        h.setp(tags, "content-length", h.vstr(fmt("{d}", .{size})));
        return bytesAnswer(200, "OK", tags, s.data);
    }

    // A multipart write fills a slot per binary field, named for the field.
    pub fn fillParts(self: *ByteStore, ctx: *Context, entity: []const u8, id: Value, fetchdef: Value) bool {
        const fields = binaryFields(ctx.point);
        const body = wireBody(fetchdef) orelse return false;
        const parts = multipartParts(body, header(h.getp(fetchdef, "headers"), "content-type")) orelse return false;
        for (parts) |part| {
            for (fields) |f| {
                if (!eql(f, part.name)) continue;
                self.put(key(entity, id, part.name), tagged(.{ .data = part.data, .ty = part.ty orelse OCTET }));
            }
        }
        return true;
    }
};

pub fn badRequest() Value {
    return answer(400, "Bad Request", &.{});
}
