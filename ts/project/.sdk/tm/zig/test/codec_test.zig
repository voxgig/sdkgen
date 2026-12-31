// Every form, multipart and raw point this SDK has, driven through a real
// entity operation. This target ships no transport, so the request arrives
// at a system.fetch that decodes it, where the other targets run a local
// listener. The cases come from the client's own config; the entities they
// run on come from the generated table in codec_entities.zig.

const std = @import("std");
const sdk = @import("sdk");
const ents = @import("codec_entities.zig");
const fh = @import("fh.zig");

const h = sdk.h;
const Value = sdk.Value;
const A = h.A;

const Arrived = struct {
    method: []const u8,
    headers: Value,
    body: []const u8,
};

var answer_type: []const u8 = "";
var answer_body: []const u8 = "";
var arrivals: std.ArrayList(Arrived) = .empty;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn answer(ty: []const u8, body: []const u8) void {
    answer_type = ty;
    answer_body = body;
}

fn arrived() !Arrived {
    if (0 == arrivals.items.len) return error.NothingArrived;
    return arrivals.items[arrivals.items.len - 1];
}

fn header(headers: Value, name: []const u8) []const u8 {
    if (headers != .object) return "";
    var it = headers.object.iterator();
    while (it.next()) |kv| {
        if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name) and kv.value_ptr.* == .string) return kv.value_ptr.*.string;
    }
    return "";
}

fn fetchCall(_: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
    const fetchdef = h.get_elem(arg, h.vnum(1), h.vnull());
    const body = h.getp(fetchdef, "body");
    arrivals.append(A(), .{
        .method = h.get_str(fetchdef, "method") orelse "",
        .headers = h.getp(fetchdef, "headers"),
        .body = if (body == .string) body.string else "",
    }) catch {};
    const ty = if (0 == answer_type.len) "application/json" else answer_type;
    const out = h.jo(&.{
        .{ "status", h.vnum(200) },
        .{ "statusText", h.vstr("OK") },
        .{ "headers", h.jo(&.{
            .{ "content-type", h.vstr(ty) },
            .{ "content-length", h.vstr(std.fmt.allocPrint(A(), "{d}", .{answer_body.len}) catch "0") },
        }) },
        .{ "body", h.vstr(answer_body) },
    });
    if (eql(ty, "application/json")) h.setp(out, "json", h.json_thunk(h.jo(&.{.{ "id", h.vstr("p1") }})));
    return out;
}

var fetch_anchor: u8 = 0;

fn client() *sdk.SDK {
    const opts = h.jo(&.{
        .{ "auth", fh.auth_off() },
        .{ "base", h.vstr("http://codec.local") },
        .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(&fetch_anchor), fetchCall) }}) },
    });
    return switch (sdk.SDK.new(fh.at_path(opts))) {
        .ok => |c| c,
        .err => |e| std.debug.panic("{s}", .{e.msg}),
    };
}

fn content(name: []const u8) []const u8 {
    return std.fmt.allocPrint(A(), "file:{s}\x00\xff\r\n--", .{name}) catch "";
}

fn items(v: Value) []const Value {
    return if (v == .array) v.array.data.items else &.{};
}

fn keys(v: Value) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (v == .object) {
        var it = v.object.iterator();
        while (it.next()) |kv| out.append(A(), kv.key_ptr.*) catch {};
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return out.items;
}

// Headers that state a transfer's length, coding, range or condition. A value of a
// test's own there would spoil it, so a point that requires one goes without.
const TRANSFER_HEADERS = [_][]const u8{ "accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range", "transfer-encoding" };

fn ofTransfer(arg: Value) bool {
    const wire = h.get_str(arg, "orig") orelse h.get_str(arg, "name") orelse return false;
    for (TRANSFER_HEADERS) |one| {
        if (std.ascii.eqlIgnoreCase(one, wire)) return true;
    }
    return false;
}

// What a call on the point must carry: its path parameters, and the fields
// its selector requires.
fn params(point: Value) Value {
    const out = h.omap();
    for (items(h.getp(point, "parts"))) |part| {
        if (part != .string) continue;
        var pieces = std.mem.splitScalar(u8, part.string, '{');
        _ = pieces.first();
        while (pieces.next()) |piece| {
            const end = std.mem.indexOfScalar(u8, piece, '}') orelse continue;
            h.setp(out, piece[0..end], h.vstr("p1"));
        }
    }
    for (items(h.getp(h.getp(point, "select"), "exist"))) |f| {
        if (f == .string and h.getp(out, f.string) == .null) h.setp(out, f.string, h.vstr("p1"));
    }
    for (items(h.getp(h.getp(point, "args"), "header"))) |arg| {
        if (ofTransfer(arg)) h.del_prop(out, h.getp(arg, "name"));
    }
    return out;
}

fn action(point: Value) ?[]const u8 {
    return h.get_str(h.getp(point, "select"), "$action");
}

// The transfer header a call must give to reach an endpoint. The suite has no value for
// one, so it leaves the endpoint out and says so. A call reaches its operation's only
// endpoint, and the only one without an action, whatever it lacks.
fn transferHeader(ops: Value, opname: []const u8, point: Value) ?[]const u8 {
    var rivals: usize = 0;
    for (items(h.getp(h.getp(ops, opname), "points"))) |one| {
        if (action(point) != null or action(one) == null) rivals += 1;
    }
    if (rivals < 2) return null;
    for (items(h.getp(h.getp(point, "args"), "header"))) |arg| {
        const name = h.get_str(arg, "name") orelse continue;
        if (!ofTransfer(arg)) continue;
        for (items(h.getp(h.getp(point, "select"), "exist"))) |field| {
            if (field == .string and eql(field.string, name)) return h.get_str(arg, "orig") orelse name;
        }
    }
    return null;
}

fn args(point: Value) Value {
    const out = params(point);
    if (action(point)) |a| h.setp(out, "$action", h.vstr(a));
    return out;
}

const Part = struct {
    name: []const u8,
    value: []const u8,
    filename: ?[]const u8 = null,
    ty: ?[]const u8 = null,
    file: bool = false,
};

fn samePart(a: Part, b: Part) bool {
    const opt = struct {
        fn eq(x: ?[]const u8, y: ?[]const u8) bool {
            if (x == null or y == null) return x == null and y == null;
            return eql(x.?, y.?);
        }
    };
    return eql(a.name, b.name) and eql(a.value, b.value) and a.file == b.file and
        opt.eq(a.filename, b.filename) and opt.eq(a.ty, b.ty);
}

const Plan = struct {
    data: Value,
    sources: []const sdk.SourceEntry,
    expect: []const Part,
};

// The part of a file's name that is sent, after its last separator.
fn baseName(name: []const u8) []const u8 {
    const at = std.mem.lastIndexOfAny(u8, name, "/\\") orelse return name;
    return name[at + 1 ..];
}

// The data a form or multipart point is sent, the sources beside it, and the
// parts it must arrive as.
fn plan(body: Value) Plan {
    const form = eql(h.get_str(body, "kind") orelse "", "form");
    const data = h.omap();
    var sources: std.ArrayList(sdk.SourceEntry) = .empty;
    var expect: std.ArrayList(Part) = .empty;
    for (items(h.getp(body, "fields"))) |field| {
        const name = h.get_str(field, "name") orelse continue;
        if (h.getp(field, "binary") == .bool and h.getp(field, "binary").bool) {
            const ty: ?[]const u8 = if (form) null else (h.get_str(field, "media") orelse "application/octet-stream");
            const path = std.fmt.allocPrint(A(), "/local/dir/{s}.bin", .{name}) catch "";
            sources.append(A(), .{ .name = name, .source = sdk.BinarySource.bytes(content(name), path, ty) }) catch {};
            expect.append(A(), if (form) .{ .name = name, .value = content(name) } else .{
                .name = name,
                .value = content(name),
                .file = true,
                .filename = std.fmt.allocPrint(A(), "{s}.bin", .{baseName(name)}) catch "",
                .ty = ty,
            }) catch {};
        } else if (eql(h.get_str(field, "style") orelse "", "deepObject")) {
            const many = h.getp(field, "list") == .bool and h.getp(field, "list").bool;
            const inner = h.ja(&.{h.jo(&.{.{ "e", h.ja(&.{h.vstr("f")}) }})});
            const texts: [2][]const u8 = if (many) .{ "a", "b c" } else .{ "b c", "f" };
            const ends: [2][]const u8 = if (many) .{ "[]", "[]" } else .{ "[a]", "[d][0][e][]" };
            h.setp(data, name, if (many) h.ja(&.{ h.vstr("a"), h.vstr("b c") }) else h.jo(&.{ .{ "a", h.vstr("b c") }, .{ "d", inner } }));
            for (texts, ends) |text, end| {
                const at = std.fmt.allocPrint(A(), "{s}{s}", .{ name, end }) catch "";
                expect.append(A(), .{ .name = at, .value = text }) catch {};
            }
        } else if (h.getp(field, "list") == .bool and h.getp(field, "list").bool) {
            h.setp(data, name, h.ja(&.{ h.vstr("a"), h.vstr("b c") }));
            expect.append(A(), .{ .name = name, .value = "a" }) catch {};
            expect.append(A(), .{ .name = name, .value = "b c" }) catch {};
        } else if (h.get_str(field, "join")) |join| {
            h.setp(data, name, h.ja(&.{ h.vstr("a"), h.vstr("b") }));
            expect.append(A(), .{ .name = name, .value = std.fmt.allocPrint(A(), "a{s}b", .{join}) catch "" }) catch {};
        } else {
            const v = std.fmt.allocPrint(A(), "v\"{s}\r\n", .{name}) catch "";
            h.setp(data, name, h.vstr(v));
            expect.append(A(), .{ .name = name, .value = v }) catch {};
        }
    }
    return .{ .data = data, .sources = sources.items, .expect = expect.items };
}

fn unhex(c: u8) u8 {
    return std.fmt.charToDigit(c, 16) catch 0;
}

fn formDecode(text: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (c == '+') {
            out.append(A(), ' ') catch {};
        } else if (c == '%' and i + 2 < text.len) {
            out.append(A(), unhex(text[i + 1]) * 16 + unhex(text[i + 2])) catch {};
            i += 2;
        } else {
            out.append(A(), c) catch {};
        }
    }
    return out.items;
}

fn formParts(body: []const u8) []const Part {
    var out: std.ArrayList(Part) = .empty;
    if (0 == body.len) return out.items;
    var pairs = std.mem.splitScalar(u8, body, '&');
    while (pairs.next()) |pair| {
        const at = std.mem.indexOfScalar(u8, pair, '=') orelse pair.len;
        out.append(A(), .{
            .name = formDecode(pair[0..at]),
            .value = if (at < pair.len) formDecode(pair[at + 1 ..]) else "",
        }) catch {};
    }
    return out.items;
}

fn multipartParts(got: Arrived) ![]const Part {
    const ty = header(got.headers, "content-type");
    const at = std.mem.indexOf(u8, ty, "boundary=") orelse return error.NoBoundary;
    const boundary = ty[at + 9 ..];
    const delim = std.fmt.allocPrint(A(), "--{s}", .{boundary}) catch "";
    const close = std.fmt.allocPrint(A(), "--{s}--\r\n", .{boundary}) catch "";
    if (!std.mem.endsWith(u8, got.body, close)) return error.BodyDoesNotClose;

    var out: std.ArrayList(Part) = .empty;
    var pos = std.mem.indexOf(u8, got.body, delim) orelse return error.NoDelimiter;
    while (true) {
        const start = pos + delim.len;
        if (std.mem.startsWith(u8, got.body[start..], "--")) break;
        const next = std.mem.indexOfPos(u8, got.body, start, delim) orelse return error.UnterminatedPart;
        const chunk = got.body[start + 2 .. next - 2];
        const split = std.mem.indexOf(u8, chunk, "\r\n\r\n") orelse return error.NoBlankLine;
        var part = Part{ .name = "", .value = chunk[split + 4 ..] };
        var lines = std.mem.splitSequence(u8, chunk[0..split], "\r\n");
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "Content-Disposition: form-data; ")) {
                var ps = std.mem.splitSequence(u8, line["Content-Disposition: form-data; ".len..], "; ");
                while (ps.next()) |p| {
                    if (std.mem.startsWith(u8, p, "name=")) part.name = std.mem.trim(u8, p[5..], "\"");
                    if (std.mem.startsWith(u8, p, "filename=")) {
                        part.filename = std.mem.trim(u8, p[9..], "\"");
                        part.file = true;
                    }
                }
            } else if (std.mem.startsWith(u8, line, "Content-Type: ")) {
                part.ty = line[14..];
            } else {
                std.debug.print("codec: a part header that is not allowed: {s}\n", .{line});
                return error.PartHeader;
            }
        }
        if (!part.file) part.ty = null;
        out.append(A(), part) catch {};
        pos = next;
    }
    return out.items;
}

fn expectParts(got: []const Part, expect: []const Part) !void {
    var kept: std.ArrayList(Part) = .empty;
    for (got) |g| {
        for (expect) |x| {
            if (eql(x.name, g.name)) {
                kept.append(A(), g) catch {};
                break;
            }
        }
    }
    if (kept.items.len != expect.len) return error.PartCount;
    for (kept.items, expect) |g, x| {
        if (!samePart(g, x)) {
            std.debug.print("codec: part {s} arrived as {any}\n", .{ x.name, g });
            return error.PartDiffers;
        }
    }
}

fn expectCode(code: []const u8, got: ?*sdk.ProjectNameError) !void {
    const e = got orelse return error.NotRefused;
    if (!eql(e.code, code)) {
        std.debug.print("codec: expected {s}, got {s}: {s}\n", .{ code, e.code, e.msg });
        return error.WrongCode;
    }
}

const Kind = enum { encoded, raw_write, raw_read, refusals, store_read, store_write, store_parts, store_plain };

const Case = struct {
    name: []const u8,
    kind: Kind,
    entity: []const u8,
    opname: []const u8 = "",
    point: Value = .{ .null = {} },
    // The store cases: the slot or field, and the read point that names it.
    slot: []const u8 = "",
    read: Value = .{ .null = {} },
};

// A test client whose record p1 is the one the point names, with the slot's
// bytes seeded where given.
fn storeClient(ename: []const u8, point: Value, slots: Value) *sdk.SDK {
    const testopts = h.jo(&.{.{ "entity", h.jo(&.{.{ ename, h.jo(&.{.{ "p1", params(point) }}) }}) }});
    if (slots != .null) h.setp(testopts, "binary", h.jo(&.{.{ ename, h.jo(&.{.{ "p1", slots }}) }}));
    return sdk.test_sdk(testopts, h.vnull());
}

// The slots of an entity that answer bytes, and the write points of any
// binary field, driven offline against the test feature's byte store. A
// record here never holds a source: the data is a value union with no
// variant for one, so there is no data() refusal to drive.
fn runStore(c: Case) !void {
    switch (c.kind) {
        .store_read => {
            const e = ents.entity(storeClient(c.entity, c.point, h.vnull()), c.entity) orelse return error.NoEntity;
            e.set(e.ptr, params(c.point));
            switch (e.bytes.?(e.ptr, c.slot, h.vnull(), h.vnull())) {
                .err => |x| if (404 != x.status) return error.NotA404,
                .ok => return error.NotRefused,
            }
            const seed = try std.fmt.allocPrint(A(), "seed\x00{s}", .{c.slot});
            const key = if (0 == c.slot.len) "$body" else c.slot;
            const slots = h.jo(&.{.{ key, h.jo(&.{
                .{ "data", h.vstr(seed) },
                .{ "type", h.vstr(h.get_str(h.getp(c.point, "response"), "media") orelse "") },
            }) }});
            const s = ents.entity(storeClient(c.entity, c.point, slots), c.entity) orelse return error.NoEntity;
            s.set(s.ptr, params(c.point));
            switch (s.bytes.?(s.ptr, c.slot, h.vnull(), h.vnull())) {
                .err => return error.BytesFailed,
                .ok => |b| if (!eql(b, seed)) return error.BytesDiffer,
            }
        },
        .store_write => {
            const cl = storeClient(c.entity, c.point, h.vnull());
            const e = ents.entity(cl, c.entity) orelse return error.NoEntity;
            const both = params(c.read);
            for (keys(params(c.point))) |k| h.setp(both, k, h.vstr("p1"));
            e.set(e.ptr, both);
            const bytes = content(try std.fmt.allocPrint(A(), "offline {s}", .{c.slot}));
            const media = h.get_str(h.getp(c.point, "body"), "media");
            switch (e.put.?(e.ptr, c.slot, sdk.BinarySource.bytes(bytes, null, media), h.vnull())) {
                .err => return error.PutFailed,
                .ok => |same| if (!same) return error.PutNotTheEntity,
            }
            switch (e.bytes.?(e.ptr, c.slot, h.vnull(), h.vnull())) {
                .err => return error.BytesFailed,
                .ok => |b| if (!eql(b, bytes)) return error.BytesDiffer,
            }
            const view = h.call_vfn(h.getp(cl.get_utility().custom, "testSlots"), h.vnull());
            const one = h.getp(h.getp(h.getp(view, c.entity), "p1"), c.slot);
            if (one != .object or 3 != one.object.count()) return error.NotDescribed;
            if (std.mem.indexOf(u8, h.jsonify_compact(view), "offline") != null) return error.ContentInView;
        },
        .store_parts => {
            const cl = sdk.test_sdk(h.jo(&.{.{ "entity", h.jo(&.{.{ c.entity, h.omap() }}) }}), h.vnull());
            const e = ents.entity(cl, c.entity) orelse return error.NoEntity;
            const bytes = content(try std.fmt.allocPrint(A(), "part {s}", .{c.slot}));
            var field_media: ?[]const u8 = null;
            for (items(h.getp(h.getp(c.point, "body"), "fields"))) |f| {
                if (eql(h.get_str(f, "name") orelse "", c.slot)) field_media = h.get_str(f, "media");
            }
            const sources = [_]sdk.SourceEntry{.{ .name = c.slot, .source = sdk.BinarySource.bytes(bytes, null, field_media) }};
            const made = switch (e.op(e.ptr, "create", args(c.point), h.vnull(), .{ .sources = &sources })) {
                .err => return error.CreateFailed,
                .ok => |d| d,
            };
            if (std.mem.indexOf(u8, h.jsonify_compact(made), "part ") != null) return error.ContentInRecord;
            const m = h.omap();
            for (keys(params(c.read))) |k| {
                const v = h.getp(made, k);
                h.setp(m, k, if (v == .null) h.getp(made, "id") else v);
            }
            e.set(e.ptr, m);
            switch (e.bytes.?(e.ptr, c.slot, h.vnull(), h.vnull())) {
                .err => return error.BytesFailed,
                .ok => |b| if (!eql(b, bytes)) return error.BytesDiffer,
            }
        },
        else => unreachable,
    }
}

// A raw binary body that is no slot is the operation's own: in test mode it
// answers as declared, a record or text, and no bytes are kept.
fn runPlain(c: Case) !void {
    const cl = storeClient(c.entity, c.point, h.vnull());
    const e = ents.entity(cl, c.entity) orelse return error.NoEntity;
    if (!eql(c.opname, "create")) e.set(e.ptr, params(c.point));
    const bytes = content(c.name);
    const media = h.get_str(h.getp(c.point, "body"), "media");
    const sources = [_]sdk.SourceEntry{.{ .name = "$body", .source = sdk.BinarySource.bytes(bytes, null, media) }};
    const made = switch (e.op(e.ptr, c.opname, args(c.point), h.vnull(), .{ .sources = &sources })) {
        .err => |x| {
            std.debug.print("codec: {s}\n", .{x.msg});
            return error.OperationFailed;
        },
        .ok => |d| d,
    };
    const text = eql(h.get_str(h.getp(c.point, "response"), "kind") orelse "", "raw");
    if (!text and h.get_str(made, "id") == null) return error.NoRecord;
    if (std.mem.indexOf(u8, h.jsonify_compact(made), "file:") != null) return error.ContentInRecord;
    const view = h.call_vfn(h.getp(cl.get_utility().custom, "testSlots"), h.vnull());
    const kept = h.getp(view, c.entity);
    if (kept == .object and 0 != kept.object.count()) return error.BytesKept;
}

fn runCase(c: Case) !void {
    if (c.kind == .store_plain) return runPlain(c);
    if (c.kind == .store_read or c.kind == .store_write or c.kind == .store_parts) return runStore(c);
    const e = ents.entity(client(), c.entity) orelse return error.NoEntity;
    const rb = h.getp(c.point, "body");
    const rs = h.getp(c.point, "response");
    switch (c.kind) {
        .encoded => {
            const p = plan(rb);
            const a = args(c.point);
            for (keys(p.data)) |k| h.setp(a, k, h.getp(p.data, k));
            answer("application/json", "{\"id\":\"p1\"}");
            switch (e.op(e.ptr, c.opname, a, h.vnull(), .{ .sources = p.sources })) {
                .err => |x| {
                    std.debug.print("codec: {s}\n", .{x.msg});
                    return error.OperationFailed;
                },
                .ok => {},
            }
            const got = try arrived();
            if (eql(h.get_str(rb, "kind") orelse "", "form")) {
                if (!eql(header(got.headers, "content-type"), h.get_str(rb, "media") orelse "")) return error.ContentType;
                try expectParts(formParts(got.body), p.expect);
            } else {
                try expectParts(try multipartParts(got), p.expect);
            }
        },
        .raw_write => {
            answer("application/json", "{\"id\":\"p1\"}");
            e.set(e.ptr, params(c.point));
            const media = h.get_str(rb, "media") orelse "";
            if (slotted(c.entity, c.opname, c.point)) {
                const put = e.put orelse return error.NoSlot;
                switch (put(e.ptr, action(c.point) orelse "", sdk.BinarySource.bytes(content(c.name), null, media), h.vnull())) {
                    .err => |x| {
                        std.debug.print("codec: {s}\n", .{x.msg});
                        return error.PutFailed;
                    },
                    .ok => |same| if (!same) return error.PutNotTheEntity,
                }
                if (!eql((try arrived()).body, content(c.name))) return error.BodyDiffers;
            } else if (rawBinary(rb)) {
                const src = [_]sdk.SourceEntry{.{ .name = "$body", .source = sdk.BinarySource.bytes(content(c.name), null, media) }};
                switch (e.op(e.ptr, c.opname, args(c.point), h.vnull(), .{ .sources = &src })) {
                    .err => |x| {
                        std.debug.print("codec: {s}\n", .{x.msg});
                        return error.OperationFailed;
                    },
                    .ok => {},
                }
                if (!eql((try arrived()).body, content(c.name))) return error.BodyDiffers;
            } else {
                const text = std.fmt.allocPrint(A(), "text \"{s}\"\n", .{c.name}) catch "";
                const a = args(c.point);
                h.setp(a, "$body", h.vstr(text));
                switch (e.op(e.ptr, c.opname, a, h.vnull(), .{})) {
                    .err => return error.OperationFailed,
                    .ok => {},
                }
                if (!eql((try arrived()).body, text)) return error.BodyDiffers;
            }
            if (!eql(header((try arrived()).headers, "content-type"), media)) return error.ContentType;
        },
        .raw_read => {
            e.set(e.ptr, params(c.point));
            const media = h.get_str(rs, "media") orelse "";
            if (h.getp(rs, "binary") == .bool and h.getp(rs, "binary").bool) {
                answer(media, content(c.name));
                const bytes = e.bytes orelse return error.NoSlot;
                switch (bytes(e.ptr, action(c.point) orelse "", h.vnull(), h.vnull())) {
                    .err => |x| {
                        std.debug.print("codec: {s}\n", .{x.msg});
                        return error.BytesFailed;
                    },
                    .ok => |b| if (!eql(b, content(c.name))) return error.BytesDiffer,
                }
                switch (e.op(e.ptr, "load", args(c.point), h.vnull(), .{})) {
                    .err => |x| try expectCode("binary_sink_required", x),
                    .ok => return error.NotRefused,
                }
            } else {
                const text = std.fmt.allocPrint(A(), "caf\xc3\xa9 {s}", .{c.name}) catch "";
                answer(media, text);
                const explain = h.omap();
                switch (e.op(e.ptr, "load", args(c.point), h.jo(&.{.{ "explain", explain }}), .{})) {
                    .err => return error.OperationFailed,
                    .ok => |data| if (!eql(h.get_str(data, "$body") orelse "", text)) return error.TextDiffers,
                }
                if (!eql(h.get_str(h.getp(explain, "result"), "text") orelse "", text)) return error.ResultTextDiffers;
            }
        },
        .refusals => {
            const inactive = e.inactive orelse return error.NoSlot;
            const bytes = e.bytes.?;
            const put = e.put.?;
            // With the binary feature on, these are its to answer.
            if (client().binaryExt == null) {
                for (inactive(e.ptr, "")) |x| try expectCode("binary_feature_inactive", x);
                switch (bytes(e.ptr, "", h.jo(&.{.{ "range", h.vstr("bytes=0-1") }}), h.vnull())) {
                    .err => |x| try expectCode("binary_feature_inactive", x),
                    .ok => return error.NotRefused,
                }
            }
            switch (bytes(e.ptr, "nope", h.vnull(), h.vnull())) {
                .err => |x| try expectCode("binary_slot_unknown", x),
                .ok => return error.NotRefused,
            }
            for (e.slots) |slot| {
                if (!slot.read) switch (bytes(e.ptr, slot.name, h.vnull(), h.vnull())) {
                    .err => |x| try expectCode("binary_slot_direction", x),
                    .ok => return error.NotRefused,
                };
                if (!slot.write) switch (put(e.ptr, slot.name, sdk.BinarySource.bytes("x", null, null), h.vnull())) {
                    .err => |x| try expectCode("binary_slot_direction", x),
                    .ok => return error.NotRefused,
                };
            }
        },
        .store_read, .store_write, .store_parts, .store_plain => unreachable,
    }
}

fn isSession(ename: []const u8) bool {
    const e = ents.entity(client(), ename) orelse return false;
    return e.session != null;
}

fn rawBinary(side: Value) bool {
    return eql(h.get_str(side, "kind") orelse "", "raw") and isTrue(h.getp(side, "binary"));
}

// The point's slot in the entity's own table, the generator's.
fn slotOf(ename: []const u8, point: Value) ?ents.SlotInfo {
    const e = ents.entity(client(), ename) orelse return null;
    for (e.slots) |s| {
        if (eql(s.name, action(point) orelse "")) return s;
    }
    return null;
}

// A load point answering bytes, or the write point of a slot of the same name.
fn slotted(ename: []const u8, opname: []const u8, point: Value) bool {
    const load = eql(opname, "load");
    const s = slotOf(ename, point) orelse return false;
    return rawBinary(h.getp(point, if (load) "response" else "body")) and
        (if (load) s.read else eql(s.writer, opname));
}

fn labelOf(ename: []const u8, opname: []const u8, point: Value) []const u8 {
    if (action(point)) |a| return std.fmt.allocPrint(A(), "{s}.{s}:{s}", .{ ename, opname, a }) catch "";
    return std.fmt.allocPrint(A(), "{s}.{s}", .{ ename, opname }) catch "";
}

fn isWrite(opname: []const u8) bool {
    return eql(opname, "create") or eql(opname, "update") or eql(opname, "patch");
}

fn isCoded(side: Value) bool {
    const kind = h.get_str(side, "kind") orelse "";
    return eql(kind, "form") or eql(kind, "multipart") or eql(kind, "raw");
}

const Coded = struct { label: []const u8, driven: bool };

// Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
// sends the body of a write and reads the answer of a load.
fn codedPoints() []const Coded {
    var out: std.ArrayList(Coded) = .empty;
    const entmap = h.getp(sdk.make_config(), "entity");
    for (keys(entmap)) |ename| {
        const ops = h.getp(h.getp(entmap, ename), "op");
        for (keys(ops)) |opname| {
            for (items(h.getp(h.getp(ops, opname), "points"))) |point| {
                const sends = isCoded(h.getp(point, "body"));
                const reads = isCoded(h.getp(point, "response"));
                if (!sends and !reads) continue;
                const driven = (sends and isWrite(opname)) or (reads and eql(opname, "load"));
                out.append(A(), .{ .label = labelOf(ename, opname, point), .driven = driven }) catch {};
            }
        }
    }
    return out.items;
}

const LeftOut = struct { label: []const u8, line: []const u8 };

fn reached(label: []const u8, all: []const Case, left: []const LeftOut) bool {
    for (left) |one| {
        if (eql(one.label, label)) return true;
    }
    for (all) |c| {
        if (eql(c.name, label)) return true;
    }
    return false;
}

// The cases, and in left the label of each endpoint left out with a line that names it.
fn cases(left: *std.ArrayList(LeftOut)) []const Case {
    const config = sdk.make_config();
    var out: std.ArrayList(Case) = .empty;
    const entmap = h.getp(config, "entity");
    for (keys(entmap)) |ename| {
        const ops = h.getp(h.getp(entmap, ename), "op");
        for (keys(ops)) |opname| {
            for (items(h.getp(h.getp(ops, opname), "points"))) |point| {
                const label = labelOf(ename, opname, point);
                const rbkind = h.get_str(h.getp(point, "body"), "kind") orelse "";
                const rskind = h.get_str(h.getp(point, "response"), "kind") orelse "";
                const writes = isWrite(opname);
                if (transferHeader(ops, opname, point)) |wire| {
                    if (isCoded(h.getp(point, "body")) or isCoded(h.getp(point, "response"))) {
                        const line = std.fmt.allocPrint(A(), "codec: {s} left out, its endpoint requires {s}", .{ label, wire }) catch "";
                        left.append(A(), .{ .label = label, .line = line }) catch {};
                    }
                    continue;
                }
                const base = Case{ .name = label, .kind = .encoded, .entity = ename, .opname = opname, .point = point };
                if ((eql(rbkind, "form") or eql(rbkind, "multipart")) and writes) {
                    var c = base;
                    c.kind = .encoded;
                    out.append(A(), c) catch {};
                }
                // On a session entity a raw write that is no slot is the
                // session's append, its driver's.
                if (writes and !isSession(ename) and rawBinary(h.getp(point, "body")) and slotOf(ename, point) == null) {
                    var c = base;
                    c.kind = .store_plain;
                    c.name = std.fmt.allocPrint(A(), "{s}: a plain raw binary body answers a record offline", .{label}) catch "";
                    out.append(A(), c) catch {};
                }
                // The reference's bare-stream case past maxBuffer has no counterpart:
                // bytes reach an operation only as a BinarySource, never a bare stream.
                // A session's append is sent through its operation here, as
                // the reference does; the session's own rules are its driver's.
                if (eql(rbkind, "raw") and writes) {
                    var c = base;
                    c.kind = .raw_write;
                    out.append(A(), c) catch {};
                }
                if (eql(rskind, "raw") and eql(opname, "load")) {
                    var c = base;
                    c.kind = .raw_read;
                    out.append(A(), c) catch {};
                }
            }
        }
        storeCases(&out, ename, ops);

        if (ents.entity(client(), ename)) |e| {
            if (e.inactive != null) {
                out.append(A(), .{ .name = ename, .kind = .refusals, .entity = ename }) catch {};
            }
        }
    }
    return out.items;
}

fn storeCases(out: *std.ArrayList(Case), ename: []const u8, ops: Value) void {
    var reads: std.ArrayList(Case) = .empty;
    for (items(h.getp(h.getp(ops, "load"), "points"))) |point| {
        if (!slotted(ename, "load", point) or transferHeader(ops, "load", point) != null) continue;
        const slot = action(point) orelse "";
        const c = Case{ .name = std.fmt.allocPrint(A(), "{s}: slot \"{s}\" never written answers 404, and a seeded one its bytes", .{ ename, slot }) catch "", .kind = .store_read, .entity = ename, .point = point, .slot = slot };
        reads.append(A(), c) catch {};
        out.append(A(), c) catch {};
    }
    for ([_][]const u8{ "create", "update", "patch" }) |opname| {
        for (items(h.getp(h.getp(ops, opname), "points"))) |point| {
            if (transferHeader(ops, opname, point) != null) continue;
            const rb = h.getp(point, "body");
            const slot = action(point) orelse "";
            const raw = slotted(ename, opname, point);
            for (reads.items) |r| {
                if (raw and eql(r.slot, slot)) {
                    out.append(A(), .{ .name = std.fmt.allocPrint(A(), "{s}.{s}: slot \"{s}\" round-trips offline, outside the record", .{ ename, opname, slot }) catch "", .kind = .store_write, .entity = ename, .point = point, .slot = slot, .read = r.point }) catch {};
                }
            }
            if (!eql(h.get_str(rb, "kind") orelse "", "multipart") or !eql(opname, "create")) continue;
            for (items(h.getp(rb, "fields"))) |f| {
                if (!(h.getp(f, "binary") == .bool and h.getp(f, "binary").bool)) continue;
                const name = h.get_str(f, "name") orelse continue;
                for (reads.items) |r| {
                    if (!eql(r.slot, name)) continue;
                    out.append(A(), .{ .name = std.fmt.allocPrint(A(), "{s}.create: multipart field \"{s}\" fills its slot offline", .{ ename, name }) catch "", .kind = .store_parts, .entity = ename, .point = point, .slot = name, .read = r.point }) catch {};
                }
            }
        }
    }
}

test "codec: every body point round-trips through system.fetch" {
    var left: std.ArrayList(LeftOut) = .empty;
    const all = cases(&left);
    const points = codedPoints();
    try std.testing.expect(0 < points.len);
    var driven: usize = 0;
    var missed: usize = 0;
    for (points) |p| {
        if (!p.driven) continue;
        driven += 1;
        if (reached(p.label, all, left.items)) continue;
        missed += 1;
        std.debug.print("codec: no case drives {s}\n", .{p.label});
    }

    var ran: usize = 0;
    var failed: usize = 0;
    for (all) |c| {
        ran += 1;
        arrivals.clearRetainingCapacity();
        answer("", "");
        runCase(c) catch |e| {
            failed += 1;
            std.debug.print("codec: FAILED {s} {s}: {s}\n", .{ c.name, @tagName(c.kind), @errorName(e) });
            continue;
        };
        std.debug.print("codec: ok {s} {s}\n", .{ c.name, @tagName(c.kind) });
    }
    for (left.items) |one| std.debug.print("{s}\n", .{one.line});
    std.debug.print("codec: ran {d} case(s), {d} failed\n", .{ ran, failed });
    try std.testing.expectEqual(@as(usize, 0), failed);
    try std.testing.expectEqual(@as(usize, 0), missed);
    if (0 == driven) {
        std.debug.print("codec: skipped, the suite sends what a write sends and reads what a load reads, so it drives none of", .{});
        for (points, 0..) |p, i| std.debug.print("{s} {s}", .{ if (0 == i) "" else ",", p.label });
        std.debug.print("\n", .{});
        return error.SkipZigTest;
    }
}

// A file read in core holds the type, identity and length rules, by the
// functions the feature uses: answered from a script.
var core_headers: []const [2][]const u8 = &.{};
var core_body: []const u8 = "";
var core_broken = false;
var core_sent: Value = .{ .null = {} };

const Broken = struct {
    n: usize = 0,
    fn next(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Broken = @ptrCast(@alignCast(p));
        self.n += 1;
        return if (1 == self.n) h.vstr("c" ** 40) else h.vnull();
    }
};

fn coreFetch(_: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
    core_sent = h.getp(h.get_elem(arg, h.vnum(1), h.vnull()), "headers");
    const headers = h.omap();
    for (core_headers) |p| h.setp(headers, p[0], h.vstr(p[1]));
    const out = h.jo(&.{ .{ "status", h.vnum(200) }, .{ "statusText", h.vstr("OK") }, .{ "headers", headers } });
    if (core_broken) {
        const b = A().create(Broken) catch unreachable;
        b.* = .{};
        h.setp(out, "stream", h.callable(@ptrCast(b), Broken.next));
    } else {
        h.setp(out, "body", h.vstr(core_body));
    }
    return out;
}

test "codec: core read" {
    const config = sdk.make_config();
    const entmap = h.getp(config, "entity");
    var found: ?struct { ename: []const u8, point: Value } = null;
    for (keys(entmap)) |ename| {
        const ops = h.getp(h.getp(entmap, ename), "op");
        for (items(h.getp(h.getp(ops, "load"), "points"))) |point| {
            if (found == null and slotted(ename, "load", point) and transferHeader(ops, "load", point) == null) {
                found = .{ .ename = ename, .point = point };
            }
        }
    }
    const read = found orelse {
        std.debug.print("codec: core read ran 0 case(s), 0 failed\n", .{});
        return;
    };
    const media = h.get_str(h.getp(read.point, "response"), "media") orelse "";
    const file = "CORE-" ++ "c" ** 95;
    const opts = h.jo(&.{
        .{ "auth", fh.auth_off() },
        .{ "base", h.vstr("http://codec.local") },
        .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(&fetch_anchor), coreFetch) }}) },
    });
    const cl = switch (sdk.SDK.new(fh.at_path(opts))) {
        .ok => |c| c,
        .err => |e| std.debug.panic("{s}", .{e.msg}),
    };
    const e = ents.entity(cl, read.ename) orelse return error.NoEntity;
    e.set(e.ptr, params(read.point));
    const bytes = e.bytes orelse return error.NoSlot;
    const slot = action(read.point) orelse "";

    core_body = file;
    core_headers = &.{ .{ "content-type", media }, .{ "content-length", "100" }, .{ "content-encoding", "identity, IDENTITY" } };
    switch (bytes(e.ptr, slot, h.vnull(), h.vnull())) {
        .ok => |got| try std.testing.expectEqualStrings(file, got),
        .err => |x| std.debug.panic("identity listed twice: {s}", .{x.msg}),
    }
    try std.testing.expectEqualStrings("identity", header(core_sent, "accept-encoding"));

    core_headers = &.{ .{ "content-type", media }, .{ "content-encoding", "gzip" } };
    const coded = switch (bytes(e.ptr, slot, h.vnull(), h.vnull())) {
        .ok => return error.CodedTaken,
        .err => |x| x,
    };
    try std.testing.expectEqualStrings("binary_type_unexpected", coded.code);
    try std.testing.expect(std.mem.indexOf(u8, coded.msg, "content-encoding gzip") != null);

    core_headers = &.{.{ "content-type", "text/html" }};
    core_body = "<b>x";
    try expectCode("binary_type_unexpected", switch (bytes(e.ptr, slot, h.vnull(), h.vnull())) {
        .ok => null,
        .err => |x| x,
    });

    core_body = file;
    core_headers = &.{ .{ "content-type", media }, .{ "content-length", "200" } };
    const short = switch (bytes(e.ptr, slot, h.vnull(), h.vnull())) {
        .ok => return error.ShortTaken,
        .err => |x| x,
    };
    try std.testing.expectEqualStrings("binary_truncated", short.code);
    try std.testing.expect(std.mem.indexOf(u8, short.msg, "100 of the 200 bytes") != null);

    core_broken = true;
    defer core_broken = false;
    core_headers = &.{ .{ "content-type", media }, .{ "content-length", "100" } };
    try expectCode("binary_truncated", switch (bytes(e.ptr, slot, h.vnull(), h.vnull())) {
        .ok => null,
        .err => |x| x,
    });
    std.debug.print("codec: core read ran 5 case(s), 0 failed\n", .{});
}

// Another origin, through the client's own handle and a scripted fetch with
// two logical origins: a download follows bare of every credential, an upload
// is refused, and the Location's query never reaches a diagnostic.
const ORIGIN_SECRET = "ORIGIN-SECRET-w2e3r4t5";
const CAPABILITY = "CAPSIG-q1w2e3r4t5";
const API = "http://127.0.0.1:1";
const OTHER = "http://localhost:2";

const OriginSeen = struct { where: []const u8, method: []const u8, url: []const u8, headers: []const u8, authorization: []const u8 };

var origin_seen: std.ArrayList(OriginSeen) = .empty;
var origin_leaked: usize = 0;

// The credential where a listener may see it: where this API's own auth
// puts it (a header, a Basic pair, a cookie, the query), or in the header
// these cases set, which is all an API declaring no auth carries.
fn carries(seen: OriginSeen) bool {
    if (std.mem.indexOf(u8, seen.headers, ORIGIN_SECRET) != null or std.mem.indexOf(u8, seen.url, ORIGIN_SECRET) != null) return true;
    const auth = std.mem.trim(u8, seen.authorization, " ");
    if (auth.len < 6 or !std.ascii.eqlIgnoreCase(auth[0..6], "basic ")) return false;
    const pair = std.mem.trim(u8, auth[6..], " ");
    const dec = std.base64.standard.Decoder;
    const plain = A().alloc(u8, dec.calcSizeForSlice(pair) catch return false) catch return false;
    dec.decode(plain, pair) catch return false;
    return std.mem.indexOf(u8, plain, ORIGIN_SECRET) != null;
}

// A fetch that follows a redirect by itself, or one that leaves it to the SDK.
const OriginFetch = struct {
    self_follows: bool,

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *OriginFetch = @ptrCast(@alignCast(p));
        const first = h.get_elem(arg, h.vnum(0), h.vnull());
        const url = if (first == .string) first.string else "";
        const def = h.get_elem(arg, h.vnum(1), h.vnull());
        const headers = h.getp(def, "headers");
        const method = h.get_str(def, "method") orelse "GET";
        const where = if (std.mem.startsWith(u8, url, OTHER)) "other" else "api";
        const seen: OriginSeen = .{ .where = where, .method = method, .url = url, .headers = h.jsonify_compact(headers), .authorization = header(headers, "authorization") };
        origin_seen.append(A(), seen) catch {};
        if (eql(where, "other") and carries(seen)) origin_leaked += 1;
        const typed = h.jo(&.{.{ "content-type", h.vstr(header(headers, "x-want")) }});
        if (self.self_follows) {
            return h.jo(&.{
                .{ "status", h.vnum(200) },          .{ "statusText", h.vstr("OK") }, .{ "redirected", h.vbool(true) },
                .{ "url", h.vstr(OTHER ++ "/far") }, .{ "headers", typed },           .{ "body", h.vstr("FAR-BYTES") },
            });
        }
        if (eql(where, "other")) {
            const get = std.ascii.eqlIgnoreCase(method, "GET");
            const out = h.jo(&.{ .{ "status", h.vnum(200) }, .{ "statusText", h.vstr("OK") }, .{ "headers", typed }, .{ "body", h.vstr(if (get) "FAR-BYTES" else "{}") } });
            if (!get) h.setp(out, "json", h.json_thunk(h.omap()));
            return out;
        }
        return h.jo(&.{
            .{ "status", h.vnum(if (std.ascii.eqlIgnoreCase(method, "GET")) 302 else 307) },
            .{ "statusText", h.vstr("Found") },
            .{ "headers", h.jo(&.{.{ "location", h.vstr(OTHER ++ "/far?sig=" ++ CAPABILITY) }}) },
        });
    }
};

fn originEntity(ename: []const u8, point: Value, want: []const u8, self_follows: bool) !ents.CodecEntity {
    const f = A().create(OriginFetch) catch unreachable;
    f.* = .{ .self_follows = self_follows };
    // Where this SDK carries it, retry is on: it repeats no refusal.
    const feature = h.omap();
    if (fh.fh_has_feature("retry")) {
        h.setp(feature, "retry", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "delay", h.jo(&.{.{ "min", h.vnum(1) }}) } }));
    }
    const opts = fh.bound(h.jo(&.{
        .{ "base", h.vstr(API) },
        .{ "feature", feature },
        .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(f), OriginFetch.call) }}) },
        .{ "clean", h.jo(&.{.{ "values", h.ja(&.{h.vstr(ORIGIN_SECRET)}) }}) },
        .{ "headers", h.jo(&.{ .{ "authorization", h.vstr("Bearer " ++ ORIGIN_SECRET) }, .{ "x-want", h.vstr(want) } }) },
    }), ORIGIN_SECRET, ORIGIN_SECRET);
    const cl = switch (sdk.SDK.new(fh.at_path(fh.signed(opts)))) {
        .ok => |c| c,
        .err => |e| std.debug.panic("{s}", .{e.msg}),
    };
    const e = ents.entity(cl, ename) orelse return error.NoEntity;
    e.set(e.ptr, params(point));
    return e;
}

fn isTrue(v: Value) bool {
    return v == .bool and v.bool;
}

test "codec: another origin" {
    const config = sdk.make_config();
    const entmap = h.getp(config, "entity");
    var cases_: usize = 0;
    var refused: usize = 0;
    var followed: usize = 0;
    var failed: usize = 0;
    var reads: usize = 0;
    var writes: usize = 0;
    for (keys(entmap)) |ename| {
        const ops = h.getp(h.getp(entmap, ename), "op");
        for (keys(ops)) |op| {
            for (items(h.getp(h.getp(ops, op), "points"))) |point| {
                if (transferHeader(ops, op, point) != null) continue;
                const rs = h.getp(point, "response");
                const rb = h.getp(point, "body");
                const read = eql(op, "load") and slotted(ename, op, point);
                const write = !eql(op, "load") and slotted(ename, op, point);
                if (read) reads += 1;
                if (write) writes += 1;
                const slot = action(point) orelse "";
                const label = std.fmt.allocPrint(A(), "{s}.{s}:{s}", .{ ename, op, slot }) catch "";
                if (read) {
                    cases_ += 1;
                    origin_seen.clearRetainingCapacity();
                    const media = h.get_str(rs, "media") orelse "";
                    const e = try originEntity(ename, point, media, false);
                    const ok = switch ((e.bytes orelse return error.NoSlot)(e.ptr, slot, h.vnull(), h.vnull())) {
                        .ok => |got| eql(got, "FAR-BYTES") and 2 == origin_seen.items.len and eql(origin_seen.items[0].where, "api") and
                            carries(origin_seen.items[0]) and
                            eql(origin_seen.items[1].where, "other") and 0 == origin_seen.items[1].authorization.len,
                        .err => |x| blk: {
                            std.debug.print("codec: {s}: {s}: {s}\n", .{ label, x.code, x.msg });
                            break :blk false;
                        },
                    };
                    if (ok) followed += 1;
                    if (!ok or 0 != origin_leaked) failed += 1;
                    std.debug.print("codec: {s} {s}: a download follows to another origin, bare\n", .{ if (ok and 0 == origin_leaked) "ok" else "FAILED", label });

                    cases_ += 1;
                    origin_seen.clearRetainingCapacity();
                    const e2 = try originEntity(ename, point, media, true);
                    const refusedHere = switch ((e2.bytes orelse return error.NoSlot)(e2.ptr, slot, h.vnull(), h.vnull())) {
                        .ok => false,
                        .err => |x| eql(x.code, "binary_redirect_refused"),
                    };
                    if (refusedHere) refused += 1 else failed += 1;
                    std.debug.print("codec: {s} {s}: a fetch that followed a redirect by itself is refused\n", .{ if (refusedHere) "ok" else "FAILED", label });
                }
                if (write) {
                    cases_ += 1;
                    origin_seen.clearRetainingCapacity();
                    const e = try originEntity(ename, point, "application/json", false);
                    const explain = h.omap();
                    const src = sdk.BinarySource.bytes("UP", null, h.get_str(rb, "media"));
                    const ok = switch ((e.put orelse return error.NoSlot)(e.ptr, slot, src, h.jo(&.{.{ "explain", explain }}))) {
                        .ok => false,
                        .err => |x| blk: {
                            const shown = std.fmt.allocPrint(A(), "{s}{s}{s}", .{ h.jsonify_compact(explain), x.msg, x.to_json() }) catch "";
                            break :blk eql(x.code, "binary_redirect_refused") and std.mem.indexOf(u8, x.msg, "an upload never follows") != null and
                                1 == origin_seen.items.len and eql(origin_seen.items[0].where, "api") and
                                explain.object.count() != 0 and std.mem.indexOf(u8, shown, CAPABILITY) == null;
                        },
                    };
                    if (ok) refused += 1 else failed += 1;
                    std.debug.print("codec: {s} {s}: an upload never follows to another origin\n", .{ if (ok) "ok" else "FAILED", label });
                }
            }
        }
    }
    if (0 == cases_) {
        std.debug.print("binary: origins skipped, this SDK declares no binary slot\n", .{});
        std.debug.print("binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)\n", .{});
        return;
    }
    if (0 == reads) std.debug.print("binary: origins has no read slot to follow\n", .{});
    if (0 == writes) std.debug.print("binary: origins has no write slot to refuse\n", .{});
    std.debug.print("binary: origins refused {d} redirect(s), followed {d}, leaked {d} credential(s)\n", .{ refused, followed, origin_leaked });
    try std.testing.expectEqual(@as(usize, 0), failed);
    try std.testing.expectEqual(@as(usize, 0), origin_leaked);
}
