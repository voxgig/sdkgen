// Every binary slot this SDK has, moved through the binary feature. This
// target ships no transport, and a supplied fetch decides redirects for
// itself, so there is no rule for other origins here to drive; the listener
// is a system.fetch: it reads an upload's body function to its end, honours
// ranges and validators, serves digests and a file name, answers a body as a
// function of chunks, and misbehaves or stalls when a case asks it to. The
// slots come from the client's own config; the entities from the generated
// table beside this file.

const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh");
const ents = @import("codec_entities.zig");

const h = sdk.h;
const Value = sdk.Value;
const A = h.A;
const Dir = std.Io.Dir;
const control = sdk.control;
const Ctrl = control.BinaryCtrl;
const Err = sdk.ProjectNameError;
const bf = sdk.binary_feature;

const ETAG = "\"v1\"";
const SIZE: usize = 70000;
const BASE = "http://binary.local";

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(A(), f, args) catch "";
}

const Arrived = struct {
    method: []const u8,
    url: []const u8,
    headers: Value,
    body: []const u8,

    fn header(self: Arrived, name: []const u8) ?[]const u8 {
        return headerOf(self.headers, name);
    }
};

fn headerOf(headers: Value, name: []const u8) ?[]const u8 {
    if (headers != .object) return null;
    var it = headers.object.iterator();
    while (it.next()) |kv| {
        if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name) and kv.value_ptr.* == .string) return kv.value_ptr.*.string;
    }
    return null;
}

const Media = struct { url: []const u8, media: []const u8 };

var fault: []const u8 = "";
var served_name: []const u8 = "take.bin";
var arrivals: std.ArrayList(Arrived) = .empty;
// Every request the transport was handed, read to its end or not.
var fetches: usize = 0;
var media: std.ArrayList(Media) = .empty;

fn setFault(f: []const u8, name: ?[]const u8) void {
    fault = f;
    served_name = name orelse "take.bin";
}

fn file(url: []const u8) []const u8 {
    const out = A().alloc(u8, SIZE) catch unreachable;
    for (out, 0..) |*b, i| b.* = @truncate(i * 7 + url.len);
    return out;
}

fn sha(alg: []const u8, body: []const u8) []const u8 {
    var buf: [64]u8 = undefined;
    const raw: []const u8 = if (eql(alg, "sha-512")) blk: {
        std.crypto.hash.sha2.Sha512.hash(body, buf[0..64], .{});
        break :blk buf[0..64];
    } else blk: {
        std.crypto.hash.sha2.Sha256.hash(body, buf[0..32], .{});
        break :blk buf[0..32];
    };
    const enc = std.base64.standard.Encoder;
    const out = A().alloc(u8, enc.calcSize(raw.len)) catch unreachable;
    return fmt("{s}=:{s}:", .{ alg, enc.encode(out, raw) });
}

fn quoted(name: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (name) |b| {
        if (b == '\\' or b == '"') out.append(A(), '\\') catch {};
        out.append(A(), b) catch {};
    }
    return out.items;
}

// A name as the case title shows it, control characters escaped.
fn shown(name: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (name) |b| {
        if (b < 0x20 or b == 0x7f) {
            out.appendSlice(A(), fmt("\\x{x:0>2}", .{b})) catch {};
        } else {
            out.append(A(), b) catch {};
        }
    }
    return out.items;
}

fn percent(name: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (name) |b| {
        if (std.ascii.isAlphanumeric(b) or std.mem.indexOfScalar(u8, "-._~", b) != null) {
            out.append(A(), b) catch {};
        } else {
            out.appendSlice(A(), fmt("%{X:0>2}", .{b})) catch {};
        }
    }
    return out.items;
}

// A body as the transport contract's stream: the next chunk per call, an
// empty one at the end; past `fail_at`, a read that fails.
const Chunks = struct {
    data: []const u8,
    at: usize = 0,
    fail_at: ?usize = null,

    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Chunks = @ptrCast(@alignCast(p));
        if (self.fail_at) |f| {
            if (f <= self.at) return h.vnull();
        }
        const end = @min(self.data.len, self.at + 16384, self.fail_at orelse self.data.len);
        const chunk = self.data[self.at..end];
        self.at = end;
        return h.vstr(chunk);
    }
};

fn sleepMs(ms: i64) void {
    h.sleep_ms(ms);
}

var last_def: Value = .{ .null = {} };
var found_writes: []const Slot = &.{};

// A body that stalls before its first byte, after `abc`, or trickles a byte
// at a time.
const Slow = struct {
    kind: []const u8,
    n: usize = 0,

    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Slow = @ptrCast(@alignCast(p));
        self.n += 1;
        if (eql(self.kind, "trickle")) {
            if (8 < self.n) return h.vstr("");
            sleepMs(25);
            return h.vstr("x");
        }
        if (eql(self.kind, "stall-body") and 1 == self.n) return h.vstr("abc");
        sleepMs(300);
        return h.vstr("");
    }
};

fn chunks(data: []const u8, fail_at: ?usize) Value {
    const c = A().create(Chunks) catch unreachable;
    c.* = .{ .data = data, .fail_at = fail_at };
    return h.callable(@ptrCast(c), Chunks.call);
}

fn hdrs(pairs: []const [2][]const u8) Value {
    const out = h.omap();
    for (pairs) |p| h.setp(out, p[0], h.vstr(p[1]));
    return out;
}

fn answer(status: i64, text: []const u8, headers: Value) Value {
    return h.jo(&.{ .{ "status", h.vnum(status) }, .{ "statusText", h.vstr(text) }, .{ "headers", headers } });
}

fn json(status: i64, text: []const u8, etag: ?[]const u8, body: []const u8) Value {
    const headers = hdrs(&.{.{ "content-type", "application/json" }});
    if (etag) |e| h.setp(headers, "etag", h.vstr(e));
    const out = answer(status, text, headers);
    h.setp(out, "body", h.vstr(body));
    h.setp(out, "json", h.json_thunk(h.jo(&.{.{ "id", h.vstr("p1") }})));
    return out;
}

fn pathOf(url: []const u8) []const u8 {
    var rest = url;
    if (std.mem.startsWith(u8, rest, BASE)) rest = rest[BASE.len..];
    return rest[0..(std.mem.indexOfScalar(u8, rest, '?') orelse rest.len)];
}

fn fetchCall(_: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
    const first = h.get_elem(arg, h.vnum(0), h.vnull());
    const url = pathOf(if (first == .string) first.string else "");
    const fetchdef = h.get_elem(arg, h.vnum(1), h.vnull());
    fetches += 1;
    last_def = fetchdef;
    const method = h.get_str(fetchdef, "method") orelse "GET";
    const headers = h.getp(fetchdef, "headers");

    // The limit listener of the brief, in memory: a fetch answers when it
    // returns, and a stall is time spent before it does.
    if (eql(fault, "stall-upload")) {
        const b = h.getp(fetchdef, "body");
        _ = h.call_vfn(b, h.vnull());
        sleepMs(300);
        _ = h.call_vfn(b, h.vnull());
        return h.jo(&.{.{ "__err__", h.vstr("the upload was not read") }});
    }
    if (eql(fault, "silent")) sleepMs(300);

    var body: std.ArrayList(u8) = .empty;
    const given = h.getp(fetchdef, "body");
    if (given == .function) {
        while (true) {
            const chunk = h.call_vfn(given, h.vnull());
            if (chunk != .string) return h.jo(&.{.{ "__err__", h.vstr("the upload's body could not be read") }});
            if (0 == chunk.string.len) break;
            body.appendSlice(A(), chunk.string) catch {};
        }
    } else if (given == .string) {
        body.appendSlice(A(), given.string) catch {};
    }
    const req: Arrived = .{ .method = method, .url = url, .headers = headers, .body = body.items };
    arrivals.append(A(), req) catch {};

    if (!eql(method, "GET")) {
        const im = req.header("if-match");
        const inm = req.header("if-none-match");
        if ((im != null and !eql(im.?, ETAG)) or (inm != null and eql(inm.?, "*"))) {
            return json(412, "Precondition Failed", null, "{\"error\":\"precondition\"}");
        }
        return json(200, "OK", "\"v2\"", "{\"id\":\"p1\"}");
    }

    const served = file(url);
    var ty: []const u8 = "application/octet-stream";
    for (media.items) |m| {
        if (eql(m.url, url)) ty = m.media;
    }
    var printable = true;
    for (served_name) |b| {
        if (b < 0x20 or 0x7f <= b) printable = false;
    }
    const disposition = if (printable)
        fmt("attachment; filename=\"{s}\"", .{quoted(served_name)})
    else
        fmt("attachment; filename*=UTF-8''{s}", .{percent(served_name)});
    const out_headers = hdrs(&.{
        .{ "content-type", if (eql(fault, "wrongtype")) "text/html" else ty },
        .{ "etag", ETAG },
        .{ "accept-ranges", "bytes" },
        .{ "content-disposition", disposition },
    });
    if (!eql(fault, "nodigest") and !eql(fault, "sha512")) {
        h.setp(out_headers, "repr-digest", h.vstr(sha("sha-256", if (eql(fault, "corrupt")) "x" else served)));
    }
    if (eql(fault, "sha512")) h.setp(out_headers, "content-digest", h.vstr(sha("sha-512", served)));

    if (req.header("range")) |r| {
        if (std.mem.startsWith(u8, r, "bytes=") and !eql(fault, "norange")) {
            const spec = r[6..];
            const dash = std.mem.indexOfScalar(u8, spec, '-') orelse spec.len;
            var start: usize = 0;
            var end: usize = SIZE - 1;
            if (0 == dash) {
                start = SIZE - (std.fmt.parseInt(usize, spec[1..], 10) catch 0);
            } else {
                start = std.fmt.parseInt(usize, spec[0..dash], 10) catch 0;
                end = @min(std.fmt.parseInt(usize, spec[dash + 1 ..], 10) catch 0, SIZE - 1);
            }
            if (eql(fault, "badrange")) {
                start += 1;
                end += 1;
            }
            const part = served[@min(start, SIZE)..@min(end + 1, SIZE)];
            h.setp(out_headers, "content-range", h.vstr(fmt("bytes {d}-{d}/{d}", .{ start, end, SIZE })));
            h.setp(out_headers, "content-length", h.vstr(fmt("{d}", .{part.len})));
            // A whole body, as a transport that reads one returns it; a short
            // body is short on every answer, a resume's too.
            const out = answer(206, "Partial Content", out_headers);
            h.setp(out, "body", h.vstr(if (eql(fault, "short") and 0 < part.len) part[0 .. part.len - 1] else part));
            return out;
        }
    }

    const out = answer(200, "OK", out_headers);
    if (eql(fault, "gzip")) {
        // Refused on the header, before a byte of the body is read.
        h.setp(out_headers, "content-encoding", h.vstr("gzip"));
        h.setp(out_headers, "content-length", h.vstr(fmt("{d}", .{served.len})));
        h.setp(out, "stream", chunks(served, null));
        return out;
    }
    if (eql(fault, "chunked")) {
        h.setp(out, "stream", chunks(served, null));
        return out;
    }
    if (eql(fault, "stall-headers") or eql(fault, "stall-body") or eql(fault, "trickle")) {
        _ = out_headers.object.fetchOrderedRemove("repr-digest");
        const sl = h.A().create(Slow) catch unreachable;
        sl.* = .{ .kind = fault };
        h.setp(out, "stream", h.callable(@ptrCast(sl), Slow.call));
        return out;
    }
    h.setp(out_headers, "content-length", h.vstr(fmt("{d}", .{served.len})));
    if (eql(fault, "short")) {
        h.setp(out, "stream", chunks(served[0 .. served.len - 1], null));
    } else if (eql(fault, "stall")) {
        h.setp(out, "stream", chunks(served, 1000));
    } else {
        h.setp(out, "stream", chunks(served, null));
    }
    return out;
}

var fetch_anchor: u8 = 0;

fn merge(into: Value, from: Value) void {
    if (from != .object) return;
    var it = from.object.iterator();
    while (it.next()) |kv| h.setp(into, kv.key_ptr.*, kv.value_ptr.*);
}

// The listener finds a file by its route, to which a project may add a prefix.
fn client(opts: Value, sdkopts: Value) *sdk.SDK {
    const binary = h.jo(&.{.{ "active", h.vbool(true) }});
    merge(binary, opts);
    const all = h.jo(&.{
        .{ "auth", fh.auth_off() },
        .{ "base", h.vstr(BASE) },
        .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(&fetch_anchor), fetchCall) }}) },
        .{ "path", h.jo(&.{ .{ "prefix", h.vstr("") }, .{ "suffix", h.vstr("") } }) },
        .{ "feature", h.jo(&.{.{ "binary", binary }}) },
    });
    merge(all, sdkopts);
    return switch (sdk.SDK.new(fh.at_path(all))) {
        .ok => |c| c,
        .err => |e| std.debug.panic("{s}", .{e.msg}),
    };
}

fn plain() *sdk.SDK {
    return client(h.vnull(), h.vnull());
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

// What a call on the point must carry: its path parameters, and the fields
// its selector requires.
fn params(point: Value) Value {
    const out = h.omap();
    for (items(h.getp(point, "parts"))) |part| {
        if (part != .string) continue;
        const s = part.string;
        if (2 < s.len and s[0] == '{' and s[s.len - 1] == '}') h.setp(out, s[1 .. s.len - 1], h.vstr("p1"));
    }
    for (items(h.getp(h.getp(point, "select"), "exist"))) |f| {
        if (f == .string and h.getp(out, f.string) == .null) h.setp(out, f.string, h.vstr("p1"));
    }
    return out;
}

fn urlOf(point: Value) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (items(h.getp(point, "parts"))) |part| {
        out.append(A(), '/') catch {};
        if (part != .string) continue;
        out.appendSlice(A(), if (0 < part.string.len and part.string[0] == '{') "p1" else part.string) catch {};
    }
    return out.items;
}

const Slot = struct {
    entity: []const u8,
    slot: []const u8,
    op: []const u8,
    point: Value,

    fn label(self: Slot) []const u8 {
        return if (0 == self.slot.len) fmt("{s}.{s}", .{ self.entity, self.op }) else fmt("{s}.{s}:{s}", .{ self.entity, self.op, self.slot });
    }
};

fn isTrue(v: Value) bool {
    return v == .bool and v.bool;
}

const Found = struct {
    read: std.ArrayList(Slot) = .empty,
    write: std.ArrayList(Slot) = .empty,
    multipart: std.ArrayList(Slot) = .empty,
};

// A slot is the generator's: the entity's own table names it, and the
// config holds the point each of its directions runs on.
fn slotted(table: []const ents.SlotInfo, opname: []const u8, name: []const u8) bool {
    for (table) |t| {
        if (eql(t.name, name) and (if (eql(opname, "load")) t.read else eql(t.writer, opname))) return true;
    }
    return false;
}

fn slots() Found {
    var out: Found = .{};
    const entmap = h.getp(sdk.make_config(), "entity");
    for (keys(entmap)) |ename| {
        const table: []const ents.SlotInfo = if (ents.entity(plain(), ename)) |e| e.slots else &.{};
        const ops = h.getp(h.getp(entmap, ename), "op");
        for (keys(ops)) |opname| {
            for (items(h.getp(h.getp(ops, opname), "points"))) |point| {
                const slot = h.get_str(h.getp(point, "select"), "$action") orelse "";
                const one = Slot{ .entity = ename, .slot = slot, .op = opname, .point = point };
                const res = h.getp(point, "response");
                const body = h.getp(point, "body");
                const writes = eql(opname, "update") or eql(opname, "patch") or eql(opname, "create");
                if (eql(opname, "load") and eql(h.get_str(res, "kind") orelse "", "raw") and isTrue(h.getp(res, "binary")) and
                    slotted(table, opname, slot))
                {
                    out.read.append(A(), one) catch {};
                }
                if (writes and eql(h.get_str(body, "kind") orelse "", "raw") and isTrue(h.getp(body, "binary")) and
                    slotted(table, opname, slot))
                {
                    var seen = false;
                    for (out.write.items) |w| {
                        if (eql(w.entity, ename) and eql(w.slot, slot)) seen = true;
                    }
                    if (!seen) out.write.append(A(), one) catch {};
                }
                if (writes and eql(h.get_str(body, "kind") orelse "", "multipart")) {
                    for (items(h.getp(body, "fields"))) |f| {
                        if (isTrue(h.getp(f, "binary"))) {
                            out.multipart.append(A(), one) catch {};
                            break;
                        }
                    }
                }
            }
        }
    }
    for ([_]*std.ArrayList(Slot){ &out.read, &out.write, &out.multipart }) |found| {
        var at: usize = 0;
        while (at < found.items.len) {
            if (reached(found.items[at])) {
                at += 1;
            } else {
                _ = found.orderedRemove(at);
            }
        }
    }
    return out;
}

// The endpoints left out, each named by one line.
var left_out: std.ArrayList([]const u8) = .empty;

// Whether a call reaches a slot's endpoint without a transfer header, for which the
// suite has no value: else it is left out, by name. A call reaches its operation's
// only endpoint, and the only one without an action, whatever it lacks.
fn reached(slot: Slot) bool {
    var rivals: usize = 0;
    for (entityPoints(slot.entity, slot.op)) |one| {
        if (0 < slot.slot.len or 0 == actionOf(one).len) rivals += 1;
    }
    for (declaredOf(slot.point, "header")) |arg| {
        const wire = wireOf(arg);
        if (rivals < 2 or !among(existOf(slot.point), nameOf(arg))) continue;
        if (!among(&TRANSFER_HEADERS, cased("header", wire))) continue;
        const line = fmt("binary: {s} left out, its endpoint requires {s}", .{ slot.label(), wire });
        if (!among(left_out.items, line)) {
            std.debug.print("{s}\n", .{line});
            left_out.append(A(), line) catch {};
        }
        return false;
    }
    return true;
}

fn has(plugin: []const u8) bool {
    const p = bf.table.plugins();
    if (eql(plugin, "stream")) return p.stream != null;
    if (eql(plugin, "fs")) return p.fs != null;
    if (eql(plugin, "resume")) return p.@"resume" != null;
    if (eql(plugin, "session-tus")) return p.session_tus != null;
    if (eql(plugin, "session-rufh")) return p.session_rufh != null;
    return p.digest != null;
}

fn ent(c: *sdk.SDK, s: Slot) !ents.CodecEntity {
    const e = ents.entity(c, s.entity) orelse return error.NoEntity;
    e.set(e.ptr, heldBy(s));
    return e;
}

fn fail(comptime f: []const u8, args: anytype) error{CaseFailed} {
    std.debug.print("binary:   " ++ f ++ "\n", args);
    return error.CaseFailed;
}

fn check(ok: bool, what: []const u8) !void {
    if (!ok) return fail("{s}", .{what});
}

fn eqStr(got: ?[]const u8, want: ?[]const u8, what: []const u8) !void {
    if (got == null and want == null) return;
    if (got == null or want == null or !eql(got.?, want.?)) {
        return fail("{s}: got {?s}, want {?s}", .{ what, got, want });
    }
}

fn eqNum(got: anytype, want: @TypeOf(got), what: []const u8) !void {
    if (got != want) return fail("{s}: got {any}, want {any}", .{ what, got, want });
}

fn codeOf(r: anytype) []const u8 {
    return switch (r) {
        .err => |e| e.code,
        .ok => "ok",
    };
}

fn expectCode(r: anytype, want: []const u8, what: []const u8) !void {
    const got = codeOf(r);
    if (!eql(got, want)) {
        const msg = switch (r) {
            .err => |e| e.msg,
            .ok => "",
        };
        return fail("{s}: got {s} ({s}), want {s}", .{ what, got, msg, want });
    }
}

fn okOf(r: anytype) !@TypeOf(r.ok) {
    return switch (r) {
        .err => |e| fail("{s}: {s}", .{ e.code, e.msg }),
        .ok => |v| v,
    };
}

fn errOf(r: anytype) !*Err {
    return switch (r) {
        .err => |e| e,
        .ok => fail("not refused", .{}),
    };
}

fn span(start: i64, length: i64) Value {
    return h.jo(&.{.{ "range", h.jo(&.{ .{ "start", h.vnum(start) }, .{ "length", h.vnum(length) } }) }});
}

var tmp_count: usize = 0;

var made: std.ArrayList([]const u8) = .empty;

// Each test removes the directories it made, on success and on failure.
fn cleanup() void {
    for (made.items) |dir| Dir.cwd().deleteTree(h.IO(), dir) catch {};
    made.clearRetainingCapacity();
}

fn tmpdir() []const u8 {
    tmp_count += 1;
    var bytes: [6]u8 = undefined;
    h.IO().randomSecure(&bytes) catch @panic("no random bytes");
    const hex = std.fmt.bytesToHex(bytes, .lower);
    const dir = fmt(".zig-cache/tmp/binary-test-{s}-{d}", .{ &hex, tmp_count });
    Dir.cwd().createDirPath(h.IO(), dir) catch @panic("a scratch directory");
    made.append(A(), dir) catch {};
    return dir;
}

fn join(dir: []const u8, name: []const u8) []const u8 {
    return fmt("{s}/{s}", .{ dir, name });
}

fn writeFile(path: []const u8, data: []const u8) void {
    Dir.cwd().writeFile(h.IO(), .{ .sub_path = path, .data = data }) catch @panic("a scratch file");
}

fn readFile(path: []const u8) []const u8 {
    return Dir.cwd().readFileAlloc(h.IO(), path, A(), .unlimited) catch "";
}

fn listing(dir: []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var d = Dir.cwd().openDir(h.IO(), dir, .{ .iterate = true }) catch return out.items;
    defer d.close(h.IO());
    var it = d.iterate();
    while (it.next(h.IO()) catch null) |entry| out.append(A(), A().dupe(u8, entry.name) catch "") catch {};
    std.mem.sort([]const u8, out.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return out.items;
}

fn noPartials(dir: []const u8) !void {
    for (listing(dir)) |name| {
        if (std.mem.endsWith(u8, name, ".part")) return fail("a partial file was left: {s}", .{name});
    }
}

fn emptyDir(dir: []const u8) !void {
    const names = listing(dir);
    if (0 != names.len) return fail("the directory holds {d} file(s), first {s}", .{ names.len, names[0] });
}

const Seen = struct {
    list: std.ArrayList(control.Progress) = .empty,
    cancel: ?*std.atomic.Value(bool) = null,

    fn call(p: *anyopaque, pr: control.Progress) void {
        const self: *Seen = @ptrCast(@alignCast(p));
        self.list.append(A(), pr) catch {};
        if (self.cancel) |c| c.store(true, .seq_cst);
    }

    fn ctrl(self: *Seen) Ctrl {
        return .{ .progress = .{ .ptr = @ptrCast(self), .call = call }, .cancel = self.cancel };
    }

    fn last(self: *Seen) ?control.Progress {
        if (0 == self.list.items.len) return null;
        return self.list.items[self.list.items.len - 1];
    }
};

const Collect = struct {
    got: std.ArrayList(u8) = .empty,

    fn write(p: *anyopaque, chunk: []const u8) ?*Err {
        const self: *Collect = @ptrCast(@alignCast(p));
        self.got.appendSlice(A(), chunk) catch {};
        return null;
    }
};

const Which = enum {
    read_whole,
    read_span,
    read_last,
    range_ignored,
    range_other,
    range_invalid,
    wrongtype,
    gzip,
    short,
    max_buffer,
    max_buffer_counted,
    digest_mismatch,
    sha512,
    require_digest,
    read_denied,
    progress,
    stream_whole,
    stream_short,
    pipe,
    stream_inactive,
    save,
    save_link,
    save_long_ascii,
    save_long_multibyte,
    save_failed,
    save_max_bytes,
    save_cancelled,
    save_into,
    save_inactive,
    put_bytes,
    put_string,
    put_conditional,
    write_denied,
    put_digest,
    put_path,
    put_path_leak,
    path_inactive,
    empty_path,
    empty_stream,
    put_stream,
    stream_source_inactive,
    multipart,
    marked_stream,
    marked_path,
    broken_source,
    past_max_buffer,
    limit_silent,
    limit_stall_headers,
    limit_stall_body,
    limit_upload,
    limit_trickle,
    limit_feature,
};

const Case = struct {
    name: []const u8,
    slot: Slot,
    which: Which,
    given: []const u8 = "",
    expected: ?[]const u8 = null,
};

const SAFE = [_][2]?[]const u8{
    .{ "../../etc/passwd", "passwd" },
    .{ "/abs/x.wav", "x.wav" },
    .{ "C:\\dir\\y.wav", "y.wav" },
    .{ "CON.wav", "_CON.wav" },
    .{ "a\x01b\r\n.wav", "ab.wav" },
    .{ "..", null },
};

fn readCases(out: *std.ArrayList(Case), s: Slot) void {
    const add = struct {
        fn f(o_: *std.ArrayList(Case), sl: Slot, w: Which, name: []const u8) void {
            o_.append(A(), .{ .name = fmt("{s}: {s}", .{ sl.label(), name }), .slot = sl, .which = w }) catch {};
        }
    }.f;
    add(out, s, .read_whole, "bytes() reads the whole file, verified");
    add(out, s, .read_span, "bytes() reads a range { start, length }");
    add(out, s, .read_last, "bytes() reads a range { last }");
    add(out, s, .range_ignored, "a range the server ignores is refused, unless taken whole");
    add(out, s, .range_other, "a 206 for another range is refused");
    add(out, s, .range_invalid, "an invalid range is refused before any request");
    add(out, s, .wrongtype, "an undeclared media type is refused");
    add(out, s, .gzip, "a compressed answer is refused");
    add(out, s, .short, "fewer bytes than declared is a failed transfer");
    add(out, s, .max_buffer, "past limit.buffer is refused in memory");
    add(out, s, .max_buffer_counted, "past limit.buffer with no declared length is refused as it arrives");
    add(out, s, .digest_mismatch, "a digest that does not match fails closed");
    add(out, s, .sha512, "a SHA-512 Content-Digest is verified");
    add(out, s, .require_digest, "digest.required refuses a file with no digest");
    add(out, s, .read_denied, "read: false refuses before any request");
    add(out, s, .progress, "progress reports the count, and once at the end");
    add(out, s, .limit_silent, "a fetch that answers past connect fails connect");
    add(out, s, .limit_stall_headers, "a body that starts past idle fails idle");
    add(out, s, .limit_stall_body, "a body that stalls past idle fails idle");
    add(out, s, .limit_trickle, "a slow body that keeps moving arrives");
    if (h.getp(h.getp(sdk.make_config(), "feature"), "timeout") == .object) {
        add(out, s, .limit_feature, "the timeout feature leaves a transfer to its limits");
    }
    if (has("stream")) {
        add(out, s, .stream_whole, "stream() yields the file a chunk at a time");
        add(out, s, .stream_short, "stream() fails on its last read when bytes are missing");
        add(out, s, .pipe, "pipe() writes into a callback");
    } else {
        add(out, s, .stream_inactive, "stream() and pipe() name the stream plugin");
    }
    if (has("fs")) {
        add(out, s, .save, "save() writes the file whole, owner-only, and never over one");
        add(out, s, .save_link, "save() never writes through a link");
        add(out, s, .save_long_ascii, "a destination name of 255 bytes (ASCII) saves, and leaves no partial file");
        add(out, s, .save_long_multibyte, "a destination name of 255 bytes (multi-byte) saves, and leaves no partial file");
        add(out, s, .save_failed, "a failed save leaves no partial file");
        add(out, s, .save_max_bytes, "an undeclared length past size.max fails, and leaves no partial file");
        add(out, s, .save_cancelled, "a cancelled save leaves no partial file");
        for (SAFE) |pair| {
            out.append(A(), .{
                .name = fmt("{s}: saveInto() makes the name \"{s}\" safe", .{ s.label(), shown(pair[0].?) }),
                .slot = s,
                .which = .save_into,
                .given = pair[0].?,
                .expected = pair[1],
            }) catch {};
        }
    } else {
        add(out, s, .save_inactive, "save() and saveInto() name the fs plugin");
    }
}

fn writeCases(out: *std.ArrayList(Case), s: Slot) void {
    const add = struct {
        fn f(o_: *std.ArrayList(Case), sl: Slot, w: Which, name: []const u8) void {
            o_.append(A(), .{ .name = fmt("{s}: {s}", .{ sl.label(), name }), .slot = sl, .which = w }) catch {};
        }
    }.f;
    add(out, s, .put_bytes, "put() sends bytes and resolves to the entity");
    add(out, s, .put_string, "a string is content, never a path");
    add(out, s, .put_conditional, "put() is conditional");
    add(out, s, .write_denied, "write: false refuses before any request, by handle and by operation");
    if (has("digest")) add(out, s, .put_digest, "put() sends a digest of the content");
    if (has("fs")) {
        add(out, s, .put_path, "put() streams a file named in code");
        add(out, s, .put_path_leak, "a failed upload of a file carries neither its bytes nor its path");
    } else {
        add(out, s, .path_inactive, "binary.path() names the fs plugin");
    }
    if (has("fs")) {
        add(out, s, .empty_path, "a file that holds no bytes arrives with a length of zero");
        add(out, s, .marked_path, "a file upload is marked a transfer, with a reopen for another attempt");
    }
    if (has("stream")) {
        add(out, s, .empty_stream, "a stream that holds no bytes arrives with a length of zero");
        add(out, s, .put_stream, "put() streams a source once, and refuses it spent");
        add(out, s, .marked_stream, "a streamed upload is marked a transfer, with no reopen");
        add(out, s, .broken_source, "a source that fails mid-send under its transfer limits is refused, its error not repeated");
        add(out, s, .past_max_buffer, "a stream source past limit.buffer still moves, unbuffered");
        add(out, s, .limit_upload, "an upload the server stops reading fails idle");
    } else {
        add(out, s, .stream_source_inactive, "binary.stream() names the stream plugin");
    }
}

fn content(s: Slot, lead: []const u8) []const u8 {
    return fmt("{s}{s}\r\n--", .{ lead, s.label() });
}

fn opArgs(s: Slot) Value {
    const a = params(s.point);
    if (0 < s.slot.len) h.setp(a, "$action", h.vstr(s.slot));
    return a;
}

fn run(c: Case) !void {
    const s = c.slot;
    const url = urlOf(s.point);
    const none = h.vnull();
    switch (c.which) {
        .read_whole => {
            const e = try ent(plain(), s);
            const got = try okOf(e.xbytes.?(e.ptr, s.slot, none, .{}));
            try check(eql(got, file(url)), "the bytes differ");
            const info = e.xinfo.?(e.ptr, s.slot) orelse return fail("no info", .{});
            try eqNum(info.size, @as(?u64, SIZE), "size");
            try eqStr(info.etag, ETAG, "etag");
            try eqStr(info.name, "take.bin", "name");
            const d = info.digest orelse return fail("no digest", .{});
            try eqNum(d.verified, has("digest"), "verified");
            try eqStr(arrivals.items[0].header("accept-encoding"), "identity", "accept-encoding");
        },
        .read_span => {
            const e = try ent(plain(), s);
            const got = try okOf(e.xbytes.?(e.ptr, s.slot, span(10, 5), .{}));
            try check(eql(got, file(url)[10..15]), "the range differs");
            try eqStr(arrivals.items[0].header("range"), "bytes=10-14", "range header");
            const info = e.xinfo.?(e.ptr, s.slot) orelse return fail("no info", .{});
            const r = info.range orelse return fail("no range info", .{});
            try eqNum(r.start, 10, "start");
            try eqNum(r.end, 14, "end");
            try eqNum(r.total, @as(?u64, SIZE), "total");
        },
        .read_last => {
            const e = try ent(plain(), s);
            const got = try okOf(e.xbytes.?(e.ptr, s.slot, h.jo(&.{.{ "range", h.jo(&.{.{ "last", h.vnum(4) }}) }}), .{}));
            try check(eql(got, file(url)[SIZE - 4 ..]), "the last bytes differ");
        },
        .range_ignored => {
            setFault("norange", null);
            const e = try ent(plain(), s);
            try expectCode(e.xbytes.?(e.ptr, s.slot, span(0, 4), .{}), "binary_range_ignored", "refused");
            const opts = span(0, 4);
            h.setp(opts, "acceptWhole", h.vbool(true));
            const got = try okOf(e.xbytes.?(e.ptr, s.slot, opts, .{}));
            try eqNum(got.len, SIZE, "whole");
        },
        .range_other => {
            setFault("badrange", null);
            const e = try ent(plain(), s);
            try expectCode(e.xbytes.?(e.ptr, s.slot, span(0, 4), .{}), "binary_truncated", "refused");
        },
        .range_invalid => {
            const e = try ent(plain(), s);
            try expectCode(e.xbytes.?(e.ptr, s.slot, span(-1, 4), .{}), "binary_range_invalid", "refused");
            try eqNum(arrivals.items.len, 0, "arrivals");
        },
        .wrongtype, .gzip => {
            setFault(if (c.which == .gzip) "gzip" else "wrongtype", null);
            const e = try ent(plain(), s);
            try expectCode(e.xbytes.?(e.ptr, s.slot, none, .{}), "binary_type_unexpected", "refused");
        },
        .short => {
            setFault("short", null);
            const e = try ent(plain(), s);
            try expectCode(e.xbytes.?(e.ptr, s.slot, none, .{}), "binary_truncated", "refused");
        },
        .max_buffer, .max_buffer_counted => {
            if (c.which == .max_buffer_counted) setFault("chunked", null);
            const e = try ent(client(none, h.jo(&.{.{ "limit", h.jo(&.{.{ "buffer", h.vnum(100) }}) }})), s);
            try expectCode(e.xbytes.?(e.ptr, s.slot, none, .{}), "binary_too_large", "refused");
        },
        .digest_mismatch => {
            setFault("corrupt", null);
            const e = try ent(plain(), s);
            if (has("digest")) {
                try expectCode(e.xbytes.?(e.ptr, s.slot, none, .{}), "binary_digest_mismatch", "refused");
            } else {
                _ = try okOf(e.xbytes.?(e.ptr, s.slot, none, .{}));
                const info = e.xinfo.?(e.ptr, s.slot) orelse return fail("no info", .{});
                const d = info.digest orelse return fail("no digest", .{});
                try eqNum(d.verified, false, "verified");
            }
        },
        .sha512 => {
            setFault("sha512", null);
            const e = try ent(plain(), s);
            _ = try okOf(e.xbytes.?(e.ptr, s.slot, none, .{}));
            const info = e.xinfo.?(e.ptr, s.slot) orelse return fail("no info", .{});
            const d = info.digest orelse return fail("no digest", .{});
            try eqStr(d.algorithm, "sha-512", "algorithm");
            try eqNum(d.verified, has("digest"), "verified");
        },
        .require_digest => {
            setFault("nodigest", null);
            const e = try ent(client(h.jo(&.{.{ "digest", h.jo(&.{.{ "required", h.vbool(true) }}) }}), none), s);
            try expectCode(e.xbytes.?(e.ptr, s.slot, none, .{}), "binary_digest_required", "refused");
        },
        .read_denied => {
            const e = try ent(client(h.jo(&.{.{ "read", h.vbool(false) }}), none), s);
            try expectCode(e.xbytes.?(e.ptr, s.slot, none, .{}), "binary_denied", "bytes");
            if (has("fs")) {
                const kept = join(tmpdir(), "kept.bin");
                writeFile(kept, "mine");
                try expectCode(e.xsave.?(e.ptr, s.slot, kept, none, .{}), "binary_denied", "save");
            }
            try eqNum(arrivals.items.len, 0, "arrivals");
        },
        .progress => {
            var seen: Seen = .{};
            const e = try ent(plain(), s);
            _ = try okOf(e.xbytes.?(e.ptr, s.slot, none, seen.ctrl()));
            const last = seen.last() orelse return fail("no progress", .{});
            try eqStr(last.slot, s.slot, "slot");
            try eqStr(last.direction, "read", "direction");
            try eqNum(last.count, SIZE, "count");
            try eqNum(last.total, @as(?u64, SIZE), "total");
            try eqNum(last.attempt, 1, "attempt");
            try eqNum(last.restarted, false, "restarted");
        },
        .stream_whole, .stream_short => {
            if (c.which == .stream_short) setFault("short", null);
            const e = try ent(plain(), s);
            const rs = try okOf(e.xstream.?(e.ptr, s.slot, none, .{}));
            var got: std.ArrayList(u8) = .empty;
            var buf: [8192]u8 = undefined;
            const failed: ?*Err = while (true) {
                switch (rs.read(&buf)) {
                    .err => |x| break x,
                    .n => |n| {
                        if (0 == n) break null;
                        got.appendSlice(A(), buf[0..n]) catch {};
                    },
                }
            };
            if (c.which == .stream_short) {
                const x = failed orelse return fail("no failure", .{});
                try eqStr(x.code, "binary_truncated", "code");
            } else {
                if (failed) |x| return fail("{s}: {s}", .{ x.code, x.msg });
                try check(eql(got.items, file(url)), "the stream differs");
                const info = rs.info() orelse return fail("no info", .{});
                try eqNum(info.size, @as(?u64, SIZE), "size");
            }
        },
        .pipe => {
            const e = try ent(plain(), s);
            var col: Collect = .{};
            const same = try okOf(e.xpipe.?(e.ptr, s.slot, .{ .ptr = @ptrCast(&col), .write = Collect.write }, none, .{}));
            try check(same, "resolves to the entity");
            try check(eql(col.got.items, file(url)), "the callback's bytes differ");
        },
        .stream_inactive => {
            const e = try ent(plain(), s);
            var col: Collect = .{};
            for ([_]*Err{
                try errOf(e.xstream.?(e.ptr, s.slot, none, .{})),
                try errOf(e.xpipe.?(e.ptr, s.slot, .{ .ptr = @ptrCast(&col), .write = Collect.write }, none, .{})),
            }) |x| {
                try eqStr(x.code, "binary_feature_inactive", "code");
                try check(std.mem.indexOf(u8, x.msg, "stream plugin") != null, x.msg);
            }
        },
        .save => {
            const dir = tmpdir();
            const path = join(dir, "out.bin");
            const e = try ent(plain(), s);
            try check(try okOf(e.xsave.?(e.ptr, s.slot, path, none, .{})), "resolves to the entity");
            try check(eql(readFile(path), file(url)), "the file differs");
            const stat = Dir.cwd().statFile(h.IO(), path, .{}) catch return fail("no file", .{});
            if (@import("builtin").os.tag != .windows) {
                try eqNum(@intFromEnum(stat.permissions) & 0o777, 0o600, "mode");
            }
            writeFile(path, "mine");
            arrivals.clearRetainingCapacity();
            try expectCode(e.xsave.?(e.ptr, s.slot, path, none, .{}), "binary_exists", "exists");
            try check(eql(readFile(path), "mine"), "the existing file was not kept");
            try eqNum(arrivals.items.len, 0, "an existing file is refused before any request");
            _ = try okOf(e.xsave.?(e.ptr, s.slot, path, h.jo(&.{.{ "overwrite", h.vbool(true) }}), .{}));
            try check(eql(readFile(path), file(url)), "not replaced");
            try noPartials(dir);
        },
        .save_link => {
            if (@import("builtin").os.tag == .windows) return;
            const dir = tmpdir();
            const aim = join(dir, "aim.txt");
            writeFile(aim, "kept");
            const link = join(dir, "link.bin");
            Dir.cwd().symLink(h.IO(), "aim.txt", link, .{}) catch return fail("no symlink", .{});
            const e = try ent(plain(), s);
            try expectCode(e.xsave.?(e.ptr, s.slot, link, h.jo(&.{.{ "overwrite", h.vbool(true) }}), .{}), "binary_path_refused", "refused");
            try check(eql(readFile(aim), "kept"), "the link's target changed");
            try eqNum(arrivals.items.len, 0, "a link is refused before any request");
        },
        .save_long_ascii, .save_long_multibyte => {
            const base = if (c.which == .save_long_ascii) "n" ** 251 ++ ".bin" else "\u{00e9}" ** 127 ++ "x";
            comptime std.debug.assert(255 == ("n" ** 251 ++ ".bin").len and 255 == ("\u{00e9}" ** 127 ++ "x").len);
            const dir = tmpdir();
            const path = join(dir, base);
            // A file system with a shorter name limit cannot hold the case.
            Dir.cwd().writeFile(h.IO(), .{ .sub_path = path, .data = "" }) catch {
                std.debug.print("binary: skip {s}: the temporary directory holds no 255-byte name\n", .{c.name});
                return;
            };
            Dir.cwd().deleteFile(h.IO(), path) catch {};
            const e = try ent(plain(), s);
            try check(try okOf(e.xsave.?(e.ptr, s.slot, path, none, .{})), "resolves to the entity");
            try check(eql(readFile(path), file(url)), "the file differs");
            const names = listing(dir);
            try eqNum(names.len, 1, "one file and no partial");
        },
        .save_failed => {
            setFault("short", null);
            const dir = tmpdir();
            const e = try ent(plain(), s);
            try expectCode(e.xsave.?(e.ptr, s.slot, join(dir, "x.bin"), none, .{}), "binary_truncated", "refused");
            try emptyDir(dir);
        },
        .save_max_bytes => {
            setFault("chunked", null);
            const dir = tmpdir();
            const e = try ent(client(h.jo(&.{.{ "size", h.jo(&.{.{ "max", h.vnum(100) }}) }}), none), s);
            try expectCode(e.xsave.?(e.ptr, s.slot, join(dir, "x.bin"), none, .{}), "binary_too_large", "refused");
            try emptyDir(dir);
        },
        .save_cancelled => {
            setFault("stall", null);
            const dir = tmpdir();
            var flag = std.atomic.Value(bool).init(false);
            var seen: Seen = .{ .cancel = &flag };
            const e = try ent(plain(), s);
            try expectCode(e.xsave.?(e.ptr, s.slot, join(dir, "x.bin"), none, seen.ctrl()), "request_aborted", "refused");
            try emptyDir(dir);
        },
        .save_into => {
            setFault("", c.given);
            const dir = tmpdir();
            const e = try ent(plain(), s);
            if (c.expected) |name| {
                _ = try okOf(e.xsaveInto.?(e.ptr, s.slot, dir, none, .{}));
                const names = listing(dir);
                try eqNum(names.len, 1, "files");
                try eqStr(names[0], name, "name");
                try check(eql(readFile(join(dir, name)), file(url)), "the file differs");
            } else {
                try expectCode(e.xsaveInto.?(e.ptr, s.slot, dir, none, .{}), "binary_path_refused", "refused");
                _ = try okOf(e.xsaveInto.?(e.ptr, s.slot, dir, h.jo(&.{.{ "name", h.vstr("mine.bin") }}), .{}));
                const names = listing(dir);
                try eqNum(names.len, 1, "files");
                try eqStr(names[0], "mine.bin", "name");
            }
        },
        .save_inactive => {
            const e = try ent(plain(), s);
            for ([_]*Err{
                try errOf(e.xsave.?(e.ptr, s.slot, "x", none, .{})),
                try errOf(e.xsaveInto.?(e.ptr, s.slot, ".", none, .{})),
            }) |x| {
                try eqStr(x.code, "binary_feature_inactive", "code");
                try check(std.mem.indexOf(u8, x.msg, "fs plugin") != null, x.msg);
            }
        },
        .put_bytes => {
            const data = content(s, "RIFF\x00\xff");
            const e = try ent(plain(), s);
            try check(try okOf(e.xput.?(e.ptr, s.slot, sdk.BinarySource.bytes(data, null, null), none, .{})), "resolves to the entity");
            try check(eql(arrivals.items[0].body, data), "the body differs");
            const info = e.xinfo.?(e.ptr, s.slot) orelse return fail("no info", .{});
            try eqStr(info.etag, "\"v2\"", "etag");
        },
        .put_string => {
            const e = try ent(plain(), s);
            _ = try okOf(e.xput.?(e.ptr, s.slot, sdk.BinarySource.bytes("/etc/passwd", null, null), none, .{}));
            try check(eql(arrivals.items[0].body, "/etc/passwd"), "the body differs");
        },
        .put_conditional => {
            const data = content(s, "RIFF\x00\xff");
            const e = try ent(plain(), s);
            const first = try errOf(e.xput.?(e.ptr, s.slot, sdk.BinarySource.bytes(data, null, null), h.jo(&.{.{ "ifMatch", h.vstr("\"other\"") }}), .{}));
            try eqNum(first.status, 412, "status");
            _ = try okOf(e.xput.?(e.ptr, s.slot, sdk.BinarySource.bytes(data, null, null), h.jo(&.{.{ "ifMatch", h.vstr(ETAG) }}), .{}));
            try eqStr(arrivals.items[1].header("if-match"), ETAG, "if-match");
            const last = try errOf(e.xput.?(e.ptr, s.slot, sdk.BinarySource.bytes(data, null, null), h.jo(&.{.{ "ifNoneMatch", h.vstr("*") }}), .{}));
            try eqNum(last.status, 412, "status");
        },
        .write_denied => {
            const data = content(s, "RIFF\x00\xff");
            const e = try ent(client(h.jo(&.{.{ "write", h.vbool(false) }}), none), s);
            try expectCode(e.xput.?(e.ptr, s.slot, sdk.BinarySource.bytes(data, null, null), none, .{}), "binary_denied", "handle");
            const sources = [_]sdk.SourceEntry{.{ .name = "$body", .source = sdk.BinarySource.bytes(data, null, null) }};
            try expectCode(e.op(e.ptr, s.op, opArgs(s), none, .{ .sources = &sources }), "binary_denied", "operation");
            try eqNum(arrivals.items.len, 0, "arrivals");
        },
        .put_digest => {
            const data = content(s, "RIFF\x00\xff");
            const e = try ent(plain(), s);
            _ = try okOf(e.xput.?(e.ptr, s.slot, sdk.BinarySource.bytes(data, null, null), h.jo(&.{.{ "digest", h.vstr("sha-256") }}), .{}));
            try eqStr(arrivals.items[0].header("repr-digest"), sha("sha-256", data), "repr-digest");
        },
        .put_path => {
            const data = content(s, "RIFF\x00\xff");
            const path = join(tmpdir(), "up.bin");
            writeFile(path, data);
            const cl = plain();
            const e = try ent(cl, s);
            var seen: Seen = .{};
            const src = try okOf(cl.Binary().path(path, null, null));
            _ = try okOf(e.xput.?(e.ptr, s.slot, src, none, seen.ctrl()));
            try check(eql(arrivals.items[0].body, data), "the body differs");
            try eqStr(arrivals.items[0].header("content-length"), fmt("{d}", .{data.len}), "content-length");
            const last = seen.last() orelse return fail("no progress", .{});
            try eqNum(last.count, data.len, "progress");
        },
        .put_path_leak => {
            const data = content(s, "RIFF\x00\xff");
            const path = join(tmpdir(), "secret-name.bin");
            writeFile(path, data);
            const cl = plain();
            const e = try ent(cl, s);
            const src = try okOf(cl.Binary().path(path, null, null));
            const x = try errOf(e.xput.?(e.ptr, s.slot, src, h.jo(&.{.{ "ifMatch", h.vstr("\"other\"") }}), .{}));
            const text = fmt("{s}{s}{s}", .{ x.to_json(), x.to_string(), x.msg });
            try check(std.mem.indexOf(u8, text, s.label()) == null, text);
            try check(std.mem.indexOf(u8, text, "secret-name") == null, text);
        },
        .path_inactive => {
            const x = try errOf(plain().Binary().path("x", null, null));
            try eqStr(x.code, "binary_feature_inactive", "code");
            try check(std.mem.indexOf(u8, x.msg, "fs plugin") != null, x.msg);
        },
        .empty_path, .empty_stream => {
            const cl = plain();
            const src = if (c.which == .empty_path) blk: {
                const path = join(tmpdir(), "empty.bin");
                writeFile(path, "");
                break :blk try okOf(cl.Binary().path(path, null, null));
            } else try okOf(cl.Binary().stream(sdk.binary.bytesReader(""), 0, null, null));
            const e = try ent(cl, s);
            _ = try okOf(e.xput.?(e.ptr, s.slot, src, none, .{}));
            try eqNum(arrivals.items[0].body.len, 0, "arrived");
            try eqStr(arrivals.items[0].header("content-length"), "0", "content-length");
        },
        .put_stream => {
            const data = content(s, "RIFF\x00\xff");
            const cl = plain();
            const e = try ent(cl, s);
            const src = try okOf(cl.Binary().stream(sdk.binary.bytesReader(data), null, null, null));
            _ = try okOf(e.xput.?(e.ptr, s.slot, src, none, .{}));
            try check(eql(arrivals.items[0].body, data), "the body differs");
            try expectCode(e.xput.?(e.ptr, s.slot, src, none, .{}), "binary_source_spent", "spent");
            try eqNum(fetches, 1, "a spent source is refused before any request");
        },
        .stream_source_inactive => {
            const x = try errOf(plain().Binary().stream(sdk.binary.bytesReader(""), null, null, null));
            try eqStr(x.code, "binary_feature_inactive", "code");
            try check(std.mem.indexOf(u8, x.msg, "stream plugin") != null, x.msg);
        },
        .marked_stream, .marked_path => {
            const data = content(s, "RIFF\x00\xff");
            const cl = plain();
            const e = try ent(cl, s);
            const src = if (c.which == .marked_path) blk: {
                const path = join(tmpdir(), "again.bin");
                writeFile(path, data);
                break :blk try okOf(cl.Binary().path(path, null, null));
            } else try okOf(cl.Binary().stream(sdk.binary.bytesReader(data), null, null, null));
            _ = try okOf(e.xput.?(e.ptr, s.slot, src, none, .{}));
            const tr = h.getp(last_def, "transfer");
            try eqStr(h.get_str(tr, "direction"), "write", "direction");
            try eqStr(h.get_str(tr, "slot"), s.slot, "slot");
            const reopen = h.getp(last_def, "reopen");
            if (c.which == .marked_stream) {
                try check(reopen == .null, "a stream has no reopen");
            } else {
                try check(reopen == .function, "no reopen");
                const again = h.call_vfn(reopen, none);
                var got: std.ArrayList(u8) = .empty;
                while (true) {
                    const chunk = h.call_vfn(again, none);
                    if (chunk != .string or 0 == chunk.string.len) break;
                    got.appendSlice(A(), chunk.string) catch {};
                }
                try check(eql(got.items, data), "reopen() does not give the file");
            }
        },
        .broken_source => {
            const Broken = struct {
                at: usize = 0,
                fn read(p: *anyopaque, buf: []u8) sdk.binary.ReadResult {
                    const self: *@This() = @ptrCast(@alignCast(p));
                    if (65536 <= self.at) return .{ .err = Err.make("stream_failed", "the source broke mid-send") };
                    const n = @min(buf.len, 65536 - self.at);
                    @memset(buf[0..n], 7);
                    self.at += n;
                    return .{ .n = n };
                }
            };
            const b = A().create(Broken) catch unreachable;
            b.* = .{};
            const cl = client(h.jo(&.{ .{ "idle", h.vnum(5000) }, .{ "connect", h.vnum(5000) } }), none);
            const e = try ent(cl, s);
            const src = try okOf(cl.Binary().stream(.{ .ptr = @ptrCast(b), .readFn = Broken.read }, null, null, null));
            const x = try errOf(e.xput.?(e.ptr, s.slot, src, none, .{}));
            try eqStr(x.code, "binary_source_refused", "code");
            try check(std.mem.indexOf(u8, x.msg, "the source broke mid-send") == null, x.msg);
        },
        .past_max_buffer => {
            const cl = client(none, h.jo(&.{.{ "limit", h.jo(&.{.{ "buffer", h.vnum(1024) }}) }}));
            const e = try ent(cl, s);
            const data = A().alloc(u8, 64 * 512) catch unreachable;
            for (data, 0..) |*byte, i| byte.* = @intCast(i / 512);
            const src = try okOf(cl.Binary().stream(sdk.binary.bytesReader(data), null, null, null));
            _ = try okOf(e.xput.?(e.ptr, s.slot, src, none, .{}));
            try eqNum(arrivals.items[0].body.len, 64 * 512, "arrived");
            try eqNum(arrivals.items[0].body[64 * 512 - 1], 63, "last byte");
        },
        .limit_silent, .limit_stall_headers, .limit_stall_body => {
            setFault(switch (c.which) {
                .limit_silent => "silent",
                .limit_stall_headers => "stall-headers",
                else => "stall-body",
            }, null);
            // Wide margins: the in-memory server's own work counts towards each limit.
            const silent = c.which == .limit_silent;
            const lim: i64 = 100;
            const opts = h.jo(&.{ .{ "connect", h.vnum(if (silent) lim else 10000) }, .{ "idle", h.vnum(lim) } });
            const e = try ent(client(opts, none), s);
            const x = try errOf(e.xbytes.?(e.ptr, s.slot, none, .{}));
            try eqStr(x.code, "timeout", "code");
            try eqStr(h.get_str(x.timeout, "kind"), if (silent) "connect" else "idle", "kind");
            try check(h.veq(h.getp(x.timeout, "ms"), h.vnum(lim)), "ms");
        },
        .limit_upload => {
            setFault("stall-upload", null);
            // With retry off: another attempt would find the stream spent.
            const e = try ent(client(none, h.jo(&.{.{ "feature", h.jo(&.{
                .{ "binary", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "idle", h.vnum(100) } }) },
                .{ "retry", h.jo(&.{.{ "active", h.vbool(false) }}) },
            }) }})), s);
            const Endless = struct {
                fn read(_: *anyopaque, buf: []u8) sdk.binary.ReadResult {
                    @memset(buf, 'z');
                    return .{ .n = buf.len };
                }
            };
            var anchor: u8 = 0;
            const src = try okOf(plain().Binary().stream(.{ .ptr = @ptrCast(&anchor), .readFn = Endless.read }, null, null, null));
            const x = try errOf(e.xput.?(e.ptr, s.slot, src, none, .{}));
            try eqStr(h.get_str(x.timeout, "kind"), "idle", "kind");
        },
        .limit_trickle, .limit_feature => {
            setFault("trickle", null);
            const sdkopts = if (c.which == .limit_feature) h.jo(&.{.{ "feature", h.jo(&.{
                .{ "binary", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "idle", h.vnum(1500) } }) },
                .{ "timeout", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "ms", h.vnum(50) } }) },
            }) }}) else none;
            const cl = client(h.jo(&.{.{ "idle", h.vnum(1500) }}), sdkopts);
            const e = try ent(cl, s);
            try eqStr(try okOf(e.xbytes.?(e.ptr, s.slot, none, .{})), "xxxxxxxx", "trickle");
            if (c.which == .limit_feature and has("stream")) {
                // An upload that keeps moving for longer than the deadline.
                for (found_writes) |w| {
                    if (!eql(w.entity, s.entity)) continue;
                    const Trickle = struct {
                        n: usize = 0,
                        fn read(p: *anyopaque, buf: []u8) sdk.binary.ReadResult {
                            const self: *@This() = @ptrCast(@alignCast(p));
                            if (8 <= self.n) return .{ .n = 0 };
                            sleepMs(25);
                            self.n += 1;
                            buf[0] = 'x';
                            return .{ .n = 1 };
                        }
                    };
                    const t = A().create(Trickle) catch unreachable;
                    t.* = .{};
                    setFault("", null);
                    const we = try ent(cl, w);
                    const src = try okOf(cl.Binary().stream(.{ .ptr = @ptrCast(t), .readFn = Trickle.read }, null, null, null));
                    _ = try okOf(we.xput.?(we.ptr, w.slot, src, none, .{}));
                    break;
                }
            }
        },
        .multipart => {
            const data = content(s, "part\x00\xff");
            var field: []const u8 = "";
            for (items(h.getp(h.getp(s.point, "body"), "fields"))) |f| {
                if (isTrue(h.getp(f, "binary"))) {
                    field = h.get_str(f, "name") orelse "";
                    break;
                }
            }
            const cl = plain();
            const src = if (has("fs")) blk: {
                const path = join(tmpdir(), "part.bin");
                writeFile(path, data);
                break :blk try okOf(cl.Binary().path(path, null, "application/octet-stream"));
            } else if (has("stream"))
                try okOf(cl.Binary().stream(sdk.binary.bytesReader(data), null, "part.bin", null))
            else
                sdk.BinarySource.bytes(data, "part.bin", null);
            const e = ents.entity(cl, s.entity) orelse return error.NoEntity;
            const sources = [_]sdk.SourceEntry{.{ .name = field, .source = src }};
            _ = try okOf(e.op(e.ptr, s.op, opArgs(s), none, .{ .sources = &sources }));
            const body = arrivals.items[0].body;
            try check(std.mem.indexOf(u8, body, "filename=\"part.bin\"") != null, "no file name");
            try check(std.mem.indexOf(u8, body, data) != null, "no content");
        },
    }
}

// An SDK built with every feature need not declare a binary slot; the
// binary lane requires the `ran` line, so a skip there still fails it. The
// suite says so once, whichever test meets it first.
var said_no_slot = false;

fn noSlot() error{SkipZigTest} {
    if (!said_no_slot) {
        std.debug.print("binary: skipped, this SDK declares no binary slot\n", .{});
        for ([_][]const u8{ "", "store ", "arguments ", "resume ", "session ", "hardening ", "transport " }) |block| {
            std.debug.print("binary: {s}ran 0 case(s), 0 failed\n", .{block});
        }
    }
    said_no_slot = true;
    return error.SkipZigTest;
}

// Nothing at all to drive: no slot, no multipart file, no upload session.
fn nothing(found: Found) bool {
    return !any(found) and 0 == sessionsFound().len;
}

fn any(found: Found) bool {
    return 0 < found.read.items.len + found.write.items.len + found.multipart.items.len;
}

const NO_READ = "this SDK declares no binary slot to read";
const ONLY_SESSIONS = "this SDK declares no binary slot, only upload sessions";

// A block that needs what this SDK lacks is left out, and says so once, with
// its counted line at zero.
fn lacking(block: []const u8, why: []const u8) void {
    const sep = if (0 == block.len) "" else " ";
    std.debug.print("binary: {s}{s}skipped, {s}\n", .{ block, sep, why });
    std.debug.print("binary: {s}{s}ran 0 case(s), 0 failed\n", .{ block, sep });
}

test "binary: slots move through the feature" {
    defer cleanup();
    var found = slots();
    var all: std.ArrayList(Case) = .empty;
    for (found.read.items) |s| {
        readCases(&all, s);
        media.append(A(), .{ .url = urlOf(s.point), .media = h.get_str(h.getp(s.point, "response"), "media") orelse "" }) catch {};
    }
    for (found.write.items) |s| writeCases(&all, s);
    found_writes = found.write.items;
    for (found.multipart.items) |s| {
        all.append(A(), .{ .name = fmt("{s}: a multipart body carries its file part", .{s.label()}), .slot = s, .which = .multipart }) catch {};
    }
    _ = &found;
    if (nothing(found)) return noSlot();
    if (!any(found)) return lacking("", ONLY_SESSIONS);

    var ran: usize = 0;
    var failed: usize = 0;
    for (all.items) |c| {
        ran += 1;
        arrivals.clearRetainingCapacity();
        fetches = 0;
        setFault("", null);
        run(c) catch |e| {
            failed += 1;
            std.debug.print("binary: FAILED {s}: {s}\n", .{ c.name, @errorName(e) });
            continue;
        };
        std.debug.print("binary: ok {s}\n", .{c.name});
    }
    std.debug.print("binary: ran {d} case(s), {d} failed\n", .{ ran, failed });
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "binary: a server file name and a digest field" {
    try std.testing.expectEqualStrings("passwd", bf.safe_name("../../etc/passwd").?);
    try std.testing.expectEqualStrings("_CON.wav", bf.safe_name("CON.wav").?);
    try std.testing.expectEqualStrings("_com1", bf.safe_name("com1").?);
    try std.testing.expectEqualStrings("a", bf.safe_name("a. . ").?);
    try std.testing.expect(bf.safe_name("..") == null);
    try std.testing.expectEqualStrings("ab.wav", bf.disposition_name("attachment; filename=\"a\\\"b.wav\"").?);
    try std.testing.expectEqualStrings("caf\xc3\xa9.bin", bf.disposition_name("attachment; filename=\"x.bin\"; filename*=UTF-8''caf%C3%A9.bin").?);
    const d = bf.offered_digest("md5=:AAA=:, sha-256=:BBB=:").?;
    try std.testing.expectEqualStrings("sha-256", d.algorithm);
    try std.testing.expectEqualStrings("BBB=", d.value);
    try std.testing.expectEqualStrings("sha-512", bf.offered_digest("sha-256=:AAAA:,sha-512=:BBBB:").?.algorithm);
    try std.testing.expect(bf.offered_digest("md5=:AAA=:") == null);
    try std.testing.expect(bf.offered_digest("sha-256=:not base64!:").?.invalid);
    try std.testing.expectEqualStrings("BBBB", bf.offered_digest("sha-256=:AAAA:, sha-256=:BBBB:").?.value);
}

test "binary: the range rules" {
    const tr = sdk.transfer;
    for ([_][]const u8{ "bytes 5-2/*", "bytes 0-9/5", "bytes 0-9/9", "bytes +0-9/10", "bytes 0x0-9/10", "bytes 0-9/99999999999999999999", "bytes 0-9", "Bytes 0-9/10", "bytes  0-9/10", "bytes 0-0/0" }) |refused| {
        try std.testing.expect(tr.contentRange(refused) == null);
    }
    try std.testing.expectEqual(@as(?u64, 10), tr.contentRange("bytes 0-9/10").?.total);
    const R = struct { asked: ?control.ByteRange, header: []const u8, want: bool };
    for ([_]R{
        .{ .asked = .{ .span = .{ .start = 0, .length = 10 } }, .header = "bytes 0-9/*", .want = true },
        .{ .asked = .{ .span = .{ .start = 5, .length = 10 } }, .header = "bytes 5-7/8", .want = true },
        .{ .asked = .{ .span = .{ .start = 5, .length = 10 } }, .header = "bytes 5-7/*", .want = false },
        .{ .asked = .{ .last = 4 }, .header = "bytes 6-9/10", .want = true },
        .{ .asked = .{ .last = 10 }, .header = "bytes 0-9/*", .want = false },
        .{ .asked = .{ .last = 3 }, .header = "bytes 6-9/10", .want = false },
        .{ .asked = .{ .last = 100 }, .header = "bytes 900-999/1000", .want = true },
        .{ .asked = .{ .last = 100 }, .header = "bytes 998-999/1000", .want = false },
        .{ .asked = .{ .last = 100 }, .header = "bytes 0-69/70", .want = true },
        .{ .asked = null, .header = "bytes 0-9/10", .want = false },
    }) |r| {
        try std.testing.expectEqual(r.want, tr.rangeAnswered(r.asked, tr.contentRange(r.header)));
    }
}

// The same handle in test mode, against the test feature's byte store: no
// fetch of the suite's own, every slot seeded or written through the feature.
const STORE: usize = 1000;

fn seeded(s: Slot) []const u8 {
    const out = A().alloc(u8, STORE) catch unreachable;
    for (out, 0..) |*b, i| b.* = @truncate(i * 13 + s.slot.len);
    return out;
}

fn offline(s: Slot, digest: ?[]const u8) *sdk.SDK {
    return offlineSeeded(s, digest, true);
}

fn offlineSeeded(s: Slot, digest: ?[]const u8, typed: bool) *sdk.SDK {
    const ty = h.get_str(h.getp(s.point, "response"), "media") orelse
        h.get_str(h.getp(s.point, "body"), "media") orelse "application/octet-stream";
    const seed = if (typed) h.jo(&.{ .{ "data", h.vstr(seeded(s)) }, .{ "type", h.vstr(ty) } }) else h.vstr(seeded(s));
    if (digest) |d| h.setp(seed, "digest", h.vstr(d));
    const key = if (0 == s.slot.len) "$body" else s.slot;
    const testopts = h.jo(&.{
        .{ "entity", h.jo(&.{.{ s.entity, h.jo(&.{.{ "p1", params(s.point) }}) }}) },
        .{ "binary", h.jo(&.{.{ s.entity, h.jo(&.{.{ "p1", h.jo(&.{.{ key, seed }}) }}) }}) },
    });
    return sdk.test_sdk(testopts, fh.at_path(h.jo(&.{.{ "feature", h.jo(&.{.{ "binary", h.jo(&.{.{ "active", h.vbool(true) }}) }}) }})));
}

const StoreWhich = enum { read, untyped, range, if_match, digest, stream, save, put, put_digest, put_stream };

const StoreCase = struct { name: []const u8, slot: Slot, read: Slot, which: StoreWhich };

fn runStore(c: StoreCase) !void {
    const s = c.slot;
    const none = h.vnull();
    switch (c.which) {
        .read => {
            const e = try ent(offline(s, null), s);
            try check(eql(try okOf(e.xbytes.?(e.ptr, s.slot, none, .{})), seeded(s)), "the bytes differ");
            const info = e.xinfo.?(e.ptr, s.slot) orelse return fail("no info", .{});
            try eqNum(info.size, @as(?u64, STORE), "size");
            try eqNum((info.etag orelse @as([]const u8, "")).len, 34, "etag");
            try eqNum((info.digest orelse return fail("no digest", .{})).verified, has("digest"), "verified");
        },
        .untyped => {
            const e = try ent(offlineSeeded(s, null, false), s);
            try check(eql(try okOf(e.xbytes.?(e.ptr, s.slot, none, .{})), seeded(s)), "the bytes differ");
        },
        .range => {
            const e = try ent(offline(s, null), s);
            try check(eql(try okOf(e.xbytes.?(e.ptr, s.slot, span(10, 5), .{})), seeded(s)[10..15]), "the range differs");
            const r = (e.xinfo.?(e.ptr, s.slot) orelse return fail("no info", .{})).range orelse return fail("no range", .{});
            try eqNum(r.start, 10, "start");
            try eqNum(r.end, 14, "end");
            try eqNum(r.total, @as(?u64, STORE), "total");
            const last = try okOf(e.xbytes.?(e.ptr, s.slot, h.jo(&.{.{ "range", h.jo(&.{.{ "last", h.vnum(4) }}) }}), .{}));
            try check(eql(last, seeded(s)[STORE - 4 ..]), "the last bytes differ");
        },
        .if_match => {
            const e = try ent(offline(s, null), s);
            _ = try okOf(e.xbytes.?(e.ptr, s.slot, none, .{}));
            const etag = (e.xinfo.?(e.ptr, s.slot) orelse return fail("no info", .{})).etag orelse "";
            try check(eql(try okOf(e.xbytes.?(e.ptr, s.slot, h.jo(&.{.{ "ifMatch", h.vstr(etag) }}), .{})), seeded(s)), "named");
            try eqNum((try errOf(e.xbytes.?(e.ptr, s.slot, h.jo(&.{.{ "ifMatch", h.vstr("\"other\"") }}), .{}))).status, 412, "status");
        },
        .digest => {
            const e = try ent(offline(s, sha("sha-256", "not the content")), s);
            if (has("digest")) {
                try expectCode(e.xbytes.?(e.ptr, s.slot, none, .{}), "binary_digest_mismatch", "refused");
            } else {
                _ = try okOf(e.xbytes.?(e.ptr, s.slot, none, .{}));
                const d = (e.xinfo.?(e.ptr, s.slot) orelse return fail("no info", .{})).digest orelse return fail("no digest", .{});
                try eqNum(d.verified, false, "verified");
            }
        },
        .stream => {
            const e = try ent(offline(s, null), s);
            const rs = try okOf(e.xstream.?(e.ptr, s.slot, none, .{}));
            var got: std.ArrayList(u8) = .empty;
            var buf: [4096]u8 = undefined;
            while (true) {
                switch (rs.read(&buf)) {
                    .err => |x| return fail("{s}", .{x.msg}),
                    .n => |n| {
                        if (0 == n) break;
                        got.appendSlice(A(), buf[0..n]) catch {};
                    },
                }
            }
            try check(eql(got.items, seeded(s)), "stream");
            var col: Collect = .{};
            _ = try okOf(e.xpipe.?(e.ptr, s.slot, .{ .ptr = @ptrCast(&col), .write = Collect.write }, none, .{}));
            try check(eql(col.got.items, seeded(s)), "pipe");
        },
        .save => {
            const e = try ent(offline(s, null), s);
            const path = join(tmpdir(), "saved.bin");
            try check(try okOf(e.xsave.?(e.ptr, s.slot, path, none, .{})), "resolves to the entity");
            try check(eql(readFile(path), seeded(s)), "the file differs");
        },
        .put, .put_digest, .put_stream => {
            const data = fmt("stored\x00\xff{s}", .{s.slot});
            const cl = offline(c.read, null);
            const e = try ent(cl, s);
            // An entity whose match serves the slot's read too.
            const both = heldBy(c.read);
            merge(both, heldBy(s));
            _ = e.matchv(e.ptr, both);
            if (c.which == .put) {
                _ = try okOf(e.xbytes.?(e.ptr, s.slot, none, .{}));
                const before = (e.xinfo.?(e.ptr, s.slot) orelse return fail("no info", .{})).etag orelse "";
                try eqNum((try errOf(e.xput.?(e.ptr, s.slot, sdk.BinarySource.bytes(data, null, null), h.jo(&.{.{ "ifMatch", h.vstr("\"other\"") }}), .{}))).status, 412, "ifMatch");
                try eqNum((try errOf(e.xput.?(e.ptr, s.slot, sdk.BinarySource.bytes(data, null, null), h.jo(&.{.{ "ifNoneMatch", h.vstr("*") }}), .{}))).status, 412, "ifNoneMatch");
                _ = try okOf(e.xput.?(e.ptr, s.slot, sdk.BinarySource.bytes(data, null, null), h.jo(&.{.{ "ifMatch", h.vstr(before) }}), .{}));
                const after = (e.xinfo.?(e.ptr, s.slot) orelse return fail("no info", .{})).etag orelse "";
                try check(!eql(before, after), "the stored version did not change");
            } else if (c.which == .put_digest) {
                _ = try okOf(e.xput.?(e.ptr, s.slot, sdk.BinarySource.bytes(data, null, null), h.jo(&.{.{ "digest", h.vstr("sha-256") }}), .{}));
            } else {
                const src = try okOf(cl.Binary().stream(sdk.binary.bytesReader(data), null, null, null));
                _ = try okOf(e.xput.?(e.ptr, s.slot, src, none, .{}));
            }
            try check(eql(try okOf(e.xbytes.?(e.ptr, s.slot, none, .{})), data), "read back");
        },
    }
}

test "binary: slots move through the store" {
    defer cleanup();
    const found = slots();
    if (nothing(found)) return noSlot();
    if (0 == found.read.items.len) return lacking("store", NO_READ);
    var all: std.ArrayList(StoreCase) = .empty;
    const add = struct {
        fn f(o_: *std.ArrayList(StoreCase), sl: Slot, rd: Slot, w: StoreWhich, name: []const u8) void {
            o_.append(A(), .{ .name = fmt("{s}:{s}: {s}", .{ sl.entity, if (0 == sl.slot.len) "(unnamed)" else sl.slot, name }), .slot = sl, .read = rd, .which = w }) catch {};
        }
    }.f;
    for (found.read.items) |s| {
        add(&all, s, s, .read, "bytes() reads the seeded slot, verified where it can be");
        add(&all, s, s, .untyped, "a slot seeded with no type is answered as the point declares");
        add(&all, s, s, .range, "bytes() reads a range of each form");
        add(&all, s, s, .if_match, "ifMatch reads the version named, and refuses another");
        add(&all, s, s, .digest, "a seeded digest that does not match fails closed");
        if (has("stream")) add(&all, s, s, .stream, "stream() and pipe() read the slot");
        if (has("fs")) add(&all, s, s, .save, "save() writes the slot to a file");
    }
    for (found.write.items) |s| {
        for (found.read.items) |r| {
            if (!eql(r.entity, s.entity) or !eql(r.slot, s.slot)) continue;
            add(&all, s, r, .put, "put() stores what bytes() then reads, under its conditions");
            if (has("digest")) add(&all, s, r, .put_digest, "put() with a digest is checked by the store");
            if (has("stream")) add(&all, s, r, .put_stream, "put() of a stream source stores it whole");
        }
    }
    try std.testing.expect(0 < all.items.len);
    var failed: usize = 0;
    for (all.items) |c| {
        runStore(c) catch |e| {
            failed += 1;
            std.debug.print("binary: FAILED {s}: {s}\n", .{ c.name, @errorName(e) });
            continue;
        };
        std.debug.print("binary: ok {s}\n", .{c.name});
    }
    std.debug.print("binary: store ran {d} case(s), {d} failed\n", .{ all.items.len, failed });
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "binary: an entity keeps its own transfer info" {
    // What info() answers lives on the entity: a second instance of the same
    // record has none of the first's, and the first keeps its own however
    // many others come and go.
    const found = slots();
    if (0 == found.read.items.len) return;
    const s = found.read.items[0];
    const cl = offline(s, null);
    const first = try ent(cl, s);
    _ = try okOf(first.xbytes.?(first.ptr, s.slot, h.vnull(), .{}));
    for (0..64) |_| {
        const other = try ent(cl, s);
        try std.testing.expect(other.xinfo.?(other.ptr, s.slot) == null);
    }
    try std.testing.expectEqual(@as(?u64, STORE), (first.xinfo.?(first.ptr, s.slot) orelse return error.NoInfo).size);
}

// What the reviews found, a case per rule. This target ships no transport:
// every case answers from a scripted system.fetch, and where a case names
// the wire (a body cut short, a slow reader) the script does what that wire
// would do to the fetch's answer.
const Script = struct {
    reply: *const fn (self: *Script, url: []const u8, def: Value) Value,
    urls: std.ArrayList([]const u8) = .empty,
    defs: std.ArrayList(Value) = .empty,
    status: i64 = 200,
    headers: []const [2][]const u8 = &.{},
    body: []const u8 = "",
    // A body the script hands over as a stream, with its pulls and its cancel.
    counted: ?*Counted = null,
    // For argReply: the slot whose file it answers, null for a record, and
    // where each answer in turn is cut short.
    slot: ?Slot = null,
    cuts: []const usize = &.{},

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Script = @ptrCast(@alignCast(p));
        const first = h.get_elem(arg, h.vnum(0), h.vnull());
        const url = if (first == .string) first.string else "";
        const def = h.get_elem(arg, h.vnum(1), h.vnull());
        self.urls.append(A(), url) catch {};
        self.defs.append(A(), def) catch {};
        return self.reply(self, url, def);
    }

    fn fetch(self: *Script) Value {
        return h.callable(@ptrCast(self), call);
    }

    fn calls(self: *Script) usize {
        return self.urls.items.len;
    }
};

fn fixed(self: *Script, _: []const u8, _: Value) Value {
    const out = answer(self.status, "x", hdrs(self.headers));
    if (self.counted) |c| return c.attach(out);
    if (204 != self.status and 304 != self.status) h.setp(out, "body", h.vstr(self.body));
    return out;
}

fn script(status: i64, headers: []const [2][]const u8, body: []const u8) *Script {
    const s = A().create(Script) catch unreachable;
    s.* = .{ .reply = fixed, .status = status, .headers = headers, .body = body };
    return s;
}

fn scriptWith(reply: *const fn (self: *Script, url: []const u8, def: Value) Value) *Script {
    const s = A().create(Script) catch unreachable;
    s.* = .{ .reply = reply };
    return s;
}

// A body that counts what its reader pulled, and whether it was let go.
const Counted = struct {
    chunks: usize,
    size: usize,
    pulls: usize = 0,
    cancelled: bool = false,
    releases: usize = 0,
    fail_after: ?usize = null,

    fn next(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Counted = @ptrCast(@alignCast(p));
        self.pulls += 1;
        if (self.fail_after) |f| {
            if (f < self.pulls) return h.vnull();
        }
        if (self.chunks < self.pulls) return h.vstr("");
        const buf = A().alloc(u8, self.size) catch unreachable;
        @memset(buf, @truncate(self.pulls));
        return h.vstr(buf);
    }

    fn cancel(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Counted = @ptrCast(@alignCast(p));
        self.cancelled = true;
        self.releases += 1;
        return h.vnull();
    }

    fn attach(self: *Counted, out: Value) Value {
        h.setp(out, "stream", h.callable(@ptrCast(self), next));
        h.setp(out, "cancel", h.callable(@ptrCast(self), cancel));
        return out;
    }
};

fn countedBody(n: usize, size: usize) *Counted {
    const c = A().create(Counted) catch unreachable;
    c.* = .{ .chunks = n, .size = size };
    return c;
}

fn via(fetch: Value, opts: Value, sdkopts: Value) *sdk.SDK {
    const binary = h.jo(&.{.{ "active", h.vbool(true) }});
    merge(binary, opts);
    const all = h.jo(&.{
        .{ "auth", fh.auth_off() },
        .{ "base", h.vstr(BASE) },
        .{ "system", h.jo(&.{.{ "fetch", fetch }}) },
        .{ "feature", h.jo(&.{.{ "binary", binary }}) },
    });
    merge(all, sdkopts);
    return switch (sdk.SDK.new(fh.at_path(all))) {
        .ok => |c| c,
        .err => |e| std.debug.panic("{s}", .{e.msg}),
    };
}

var hr: ?Slot = null;
var hw: ?Slot = null;
var hm: ?Slot = null;
var hnamed: ?Slot = null;
var hmedia: []const u8 = "application/octet-stream";
const HFILE = "FILE-" ++ "x" ** 995;

fn withType(extra: []const [2][]const u8) []const [2][]const u8 {
    var out: std.ArrayList([2][]const u8) = .empty;
    out.append(A(), .{ "content-type", hmedia }) catch {};
    out.appendSlice(A(), extra) catch {};
    return out.items;
}

fn readEnt(fetch: Value, opts: Value) !ents.CodecEntity {
    return ent(via(fetch, opts, h.vnull()), hr.?);
}

fn bytesOf(e: ents.CodecEntity, opts: Value, ctrl: Ctrl) ents.Bytes {
    return e.xbytes.?(e.ptr, hr.?.slot, opts, ctrl);
}

fn rangeLast(n: i64) Value {
    return h.jo(&.{.{ "range", h.jo(&.{.{ "last", h.vnum(n) }}) }});
}

fn hH1() !void {
    for ([_]i64{ 204, 300 }) |status| {
        const s = script(status, withType(&.{}), "CHOICES");
        const x = try errOf(bytesOf(try readEnt(s.fetch(), h.vnull()), h.vnull(), .{}));
        try eqStr(x.code, "request_status", "code");
        try eqNum(x.status, status, "status");
    }
    const Loop = struct {
        fn reply(_: *Script, url: []const u8, _: Value) Value {
            const out = answer(302, "Found", hdrs(withType(&.{.{ "location", url }})));
            h.setp(out, "body", h.vstr("NOT-THE-FILE"));
            return out;
        }
    };
    const loop = scriptWith(Loop.reply);
    const x = try errOf(bytesOf(try readEnt(loop.fetch(), h.vnull()), h.vnull(), .{}));
    try eqStr(x.code, "request_status", "past the hop limit");
    try eqNum(x.status, 302, "status");
    try eqNum(loop.calls(), 6, "requests");
}

fn hH2() !void {
    const Row = struct { range: Value, header: []const u8 };
    const rows = [_]Row{
        .{ .range = rangeLast(10), .header = "bytes 0-9/*" },
        .{ .range = span(0, 10), .header = "bytes 0-9/5" },
        .{ .range = span(5, 3), .header = "bytes 7-5/*" },
        .{ .range = span(0, 10), .header = "bytes 0-9/99999999999999999999" },
        .{ .range = span(0, 10), .header = "bytes +0-9/10" },
        .{ .range = span(0, 10), .header = "bytes 0x0-9/10" },
        .{ .range = rangeLast(4), .header = "bytes 10-5/*" },
        .{ .range = rangeLast(4), .header = "bytes 0-18446744073709551615/5" },
        .{ .range = span(0, 5), .header = "bytes 0-18446744073709551615/18446744073709551615" },
        .{ .range = rangeLast(4), .header = "bytes 0-0/0" },
    };
    for (rows) |row| {
        const s = script(206, withType(&.{ .{ "content-range", row.header }, .{ "content-length", "10" } }), HFILE[0..10]);
        try expectCode(bytesOf(try readEnt(s.fetch(), h.vnull()), row.range, .{}), "binary_truncated", row.header);
    }
    const s = script(206, withType(&.{ .{ "content-range", "bytes 0-9/1000" }, .{ "content-length", "10" } }), HFILE[0..10]);
    try check(eql(try okOf(bytesOf(try readEnt(s.fetch(), h.vnull()), span(0, 10), .{})), HFILE[0..10]), "a range within the file");
}

fn hH3() !void {
    const hex = script(200, withType(&.{.{ "content-length", "0x10" }}), HFILE);
    try eqNum((try okOf(bytesOf(try readEnt(hex.fetch(), h.vnull()), h.vnull(), .{}))).len, HFILE.len, "hex");
    const big = script(200, withType(&.{.{ "content-length", "99999999999999999999" }}), HFILE);
    try expectCode(bytesOf(try readEnt(big.fetch(), h.vnull()), h.vnull(), .{}), "binary_too_large", "too large");
}

fn hH4() !void {
    const s = script(200, withType(&.{.{ "content-length", "10" }}), "");
    const c = countedBody(1, 5);
    c.fail_after = 1;
    s.counted = c;
    const x = try errOf(bytesOf(try readEnt(s.fetch(), h.vnull()), h.vnull(), .{}));
    try eqStr(x.code, "binary_truncated", "code");
    try check(c.cancelled, "the broken body was not let go");
}

fn hH5() !void {
    // A NaN or an infinity cannot reach the options: validation refuses it.
    for ([_]f64{ -1, 1.5, 1e20 }) |bad| {
        const s = script(200, withType(&.{}), HFILE);
        const opts = h.jo(&.{ .{ "size", h.jo(&.{.{ "max", .{ .float = bad } }}) }, .{ "idle", .{ .float = bad } }, .{ "connect", .{ .float = bad } } });
        const e = try readEnt(s.fetch(), opts);
        if (has("stream")) {
            const rs = try okOf(e.xstream.?(e.ptr, hr.?.slot, h.vnull(), .{}));
            var n: usize = 0;
            var buf: [4096]u8 = undefined;
            while (true) {
                switch (rs.read(&buf)) {
                    .err => |x| return fail("size.max {d}: {s}", .{ bad, x.msg }),
                    .n => |k| {
                        if (0 == k) break;
                        n += k;
                    },
                }
            }
            try eqNum(n, HFILE.len, "size.max");
        } else {
            try eqNum((try okOf(bytesOf(e, h.vnull(), .{}))).len, HFILE.len, "bytes");
        }
        const t = script(200, withType(&.{}), HFILE);
        const cl = via(t.fetch(), h.vnull(), h.jo(&.{.{ "limit", h.jo(&.{.{ "buffer", .{ .float = bad } }}) }}));
        const ce = try ent(cl, hr.?);
        try eqNum((try okOf(bytesOf(ce, h.vnull(), .{}))).len, HFILE.len, "limit.buffer");
    }
    const s = script(200, withType(&.{}), HFILE);
    try expectCode(bytesOf(try readEnt(s.fetch(), h.vnull()), span(9007199254740991, 2), .{}), "binary_range_invalid", "past 2^53");
    try eqNum(s.calls(), 0, "requests");
}

fn hH6() !void {
    const bad = script(200, withType(&.{.{ "repr-digest", "sha-256=:not base64!:" }}), HFILE);
    try expectCode(bytesOf(try readEnt(bad.fetch(), h.vnull()), h.vnull(), .{}), "binary_digest_mismatch", "invalid");
    const twice = fmt("{s}, {s}", .{ sha("sha-256", "x"), sha("sha-256", HFILE) });
    const s = script(200, withType(&.{.{ "repr-digest", twice }}), HFILE);
    const e = try readEnt(s.fetch(), h.vnull());
    try check(eql(try okOf(bytesOf(e, h.vnull(), .{})), HFILE), "bytes");
    const d = (e.xinfo.?(e.ptr, hr.?.slot) orelse return fail("no info", .{})).digest orelse return fail("no digest", .{});
    try eqNum(d.verified, has("digest"), "verified");
}

fn hH7() !void {
    const s = script(500, &.{.{ "content-type", "application/json" }}, "");
    const c = countedBody(1024, 1024);
    s.counted = c;
    const x = try errOf(bytesOf(try readEnt(s.fetch(), h.vnull()), h.vnull(), .{}));
    try eqNum(x.status, 500, "status");
    try check(c.pulls <= 64 + 1, fmt("pulled {d} chunks of the error body", .{c.pulls}));
    try check(c.cancelled, "the rest of the body was kept");
}

fn hH13() !void {
    const canary = "H13-CANARY-" ++ "z" ** 40;
    const s = script(200, withType(&.{}), canary);
    const explain = h.omap();
    _ = try okOf(bytesOf(try readEnt(s.fetch(), h.vnull()), h.vnull(), .{ .ctrl = h.jo(&.{.{ "explain", explain }}) }));
    const fd = h.getp(explain, "fetchdef");
    try check(fd != .null, "no explain record");
    try check(h.getp(fd, "transfer") == .null and h.getp(fd, "reopen") == .null, "the transfer is shown");
    try check(std.mem.indexOf(u8, h.jsonify_compact(explain), canary) == null, "the content reached the record");
}

fn hH16() !void {
    const s = script(200, &.{.{ "content-type", "text/html" }}, "");
    const c = countedBody(10, 100);
    s.counted = c;
    try expectCode(bytesOf(try readEnt(s.fetch(), h.vnull()), h.vnull(), .{}), "binary_type_unexpected", "refused");
    try check(c.cancelled, "the refused body was kept");
    if (has("stream")) {
        const t = script(200, withType(&.{}), "");
        const d = countedBody(10, 100);
        t.counted = d;
        const e = try readEnt(t.fetch(), h.vnull());
        const rs = try okOf(e.xstream.?(e.ptr, hr.?.slot, h.vnull(), .{}));
        var buf: [100]u8 = undefined;
        _ = rs.read(&buf);
        rs.cancel();
        try check(d.cancelled, "an abandoned stream() kept its body");
    }
}

// The clock passes the connect limit while the fetch is out: at the lapse
// the answer comes with no byte moved; after it, the fetch first finds the
// upload's body refused.
var h47_body: ?*Counted = null;
var h47_reads = false;

fn h47Reply(_: *Script, _: []const u8, def: Value) Value {
    fake_now += 500;
    const b = h.getp(def, "body");
    if (h47_reads and b == .function) _ = h.call_vfn(b, h.vnull());
    return h47_body.?.attach(answer(200, "OK", hdrs(withType(&.{}))));
}

fn hH47() !void {
    // A project may start retry for every client: one body serves one attempt.
    const opts = h.jo(&.{.{ "feature", h.jo(&.{
        .{ "binary", h.jo(&.{
            .{ "active", h.vbool(true) },
            .{ "connect", h.vnum(100) },
            .{ "now", h.callable(@ptrCast(&clock_anchor), fakeNow) },
        }) },
        .{ "retry", h.jo(&.{.{ "active", h.vbool(false) }}) },
    }) }});
    h47_reads = false;
    h47_body = countedBody(1, 10);
    const reading = via(scriptWith(h47Reply).fetch(), h.vnull(), opts);
    try expectCode(bytesOf(try ent(reading, hr.?), h.vnull(), .{}), "timeout", "at the lapse");
    const at = h47_body.?.releases;
    var after: usize = 1;
    if (hw != null and has("stream")) {
        h47_reads = true;
        h47_body = countedBody(1, 10);
        const cl = via(scriptWith(h47Reply).fetch(), h.vnull(), opts);
        var produced: Produced = .{};
        const src = try okOf(cl.Binary().stream(produced.reader(), null, null, null));
        const e = try ent(cl, hw.?);
        try expectCode(e.xput.?(e.ptr, hw.?.slot, src, h.vnull(), .{}), "timeout", "after the lapse");
        after = h47_body.?.releases;
    }
    if (1 != at or 1 != after) return fail("the answers were let go at the lapse {d}, after the lapse {d} time(s)", .{ at, after });
}

fn hH42() !void {
    for ([_]usize{ 1, 2 }) |times| {
        const s = script(200, withType(&.{}), "");
        const c = countedBody(64, 1024);
        s.counted = c;
        const e = try readEnt(s.fetch(), h.vnull());
        const rs = try okOf(e.xstream.?(e.ptr, hr.?.slot, h.vnull(), .{}));
        for (0..times) |_| rs.cancel();
        try check(c.cancelled, "the response of an unread stream was kept");
        try eqNum(c.pulls, 0, "read before it was asked");
    }
}

fn hH19() !void {
    const s = script(200, withType(&.{}), "");
    const c = countedBody(64, 1024);
    s.counted = c;
    const e = try readEnt(s.fetch(), h.vnull());
    const rs = try okOf(e.xstream.?(e.ptr, hr.?.slot, h.vnull(), .{}));
    var buf: [1024]u8 = undefined;
    for (0..3) |_| _ = rs.read(&buf);
    try check(c.pulls <= 3 + 3, fmt("pulled {d} for 3 read", .{c.pulls}));
}

fn hH20() !void {
    const hop = script(302, withType(&.{.{ "location", "http://elsewhere.test/f" }}), "");
    try expectCode(bytesOf(try readEnt(hop.fetch(), h.vnull()), h.vnull(), .{}), "binary_redirect_refused", "hop");
    try eqStr(h.get_str(hop.defs.items[0], "redirect"), "manual", "redirect");
    const Followed = struct {
        fn reply(_: *Script, _: []const u8, _: Value) Value {
            const out = answer(200, "OK", hdrs(withType(&.{})));
            h.setp(out, "body", h.vstr(HFILE));
            h.setp(out, "redirected", h.vbool(true));
            h.setp(out, "url", h.vstr("http://elsewhere.test/f"));
            return out;
        }
    };
    try expectCode(bytesOf(try readEnt(scriptWith(Followed.reply).fetch(), h.vnull()), h.vnull(), .{}), "binary_redirect_refused", "followed");
}

// A report reads info() at its last call: the record comes first.
const LastSeen = struct {
    e: ents.CodecEntity,
    status: ?i64 = null,
    reports: usize = 0,

    fn call(p: *anyopaque, _: control.Progress) void {
        const self: *LastSeen = @ptrCast(@alignCast(p));
        self.reports += 1;
        self.status = if (self.e.xinfo.?(self.e.ptr, hr.?.slot)) |i| i.status else null;
    }
};

fn hH22() !void {
    const s = script(200, withType(&.{.{ "etag", "\"k1\"" }}), HFILE);
    const e = try readEnt(s.fetch(), h.vnull());
    var seen: LastSeen = .{ .e = e };
    _ = try okOf(bytesOf(e, h.vnull(), .{ .progress = .{ .ptr = @ptrCast(&seen), .call = LastSeen.call } }));
    try check(0 < seen.reports, "no report");
    try eqNum(seen.status, @as(?i64, 200), "the final report came before the record");
}

fn hH29() !void {
    // The digests cover the coded bytes; the body is the decoded file, as a
    // decoding transport delivers it.
    const dg = sha("sha-256", "\x1f\x8b CODED BYTES");
    for ([_]bool{ false, true }) |require| {
        const s = script(200, withType(&.{ .{ "content-encoding", "gzip" }, .{ "content-digest", dg }, .{ "repr-digest", dg } }), HFILE);
        const e = try readEnt(s.fetch(), h.jo(&.{ .{ "identity", h.vbool(false) }, .{ "digest", h.jo(&.{.{ "required", h.vbool(require) }}) } }));
        if (require) {
            try expectCode(bytesOf(e, h.vnull(), .{}), "binary_digest_required", "required");
        } else {
            try check(eql(try okOf(bytesOf(e, h.vnull(), .{})), HFILE), "bytes");
            const d = (e.xinfo.?(e.ptr, hr.?.slot) orelse return fail("no info", .{})).digest orelse return fail("no digest", .{});
            try eqStr(d.algorithm, "sha-256", "algorithm");
            try eqNum(d.verified, false, "verified");
            try eqStr(d.reason, "coded", "reason");
        }
    }
    for ([_][]const u8{ "identity, identity", " IDENTITY ,identity" }) |listed| {
        const s = script(200, withType(&.{ .{ "content-encoding", listed }, .{ "repr-digest", sha("sha-256", HFILE) } }), HFILE);
        const e = try readEnt(s.fetch(), h.vnull());
        try check(eql(try okOf(bytesOf(e, h.vnull(), .{})), HFILE), listed);
        const d = (e.xinfo.?(e.ptr, hr.?.slot) orelse return fail("no info", .{})).digest orelse return fail("no digest", .{});
        try eqNum(d.verified, has("digest"), listed);
    }
}

fn hA11() !void {
    const whole = fmt("__proto__=:AAAA:, constructor=x, {s}", .{sha("sha-256", HFILE)});
    const s = script(200, withType(&.{.{ "repr-digest", whole }}), HFILE);
    const e = try readEnt(s.fetch(), h.vnull());
    _ = try okOf(bytesOf(e, h.vnull(), .{}));
    const d = (e.xinfo.?(e.ptr, hr.?.slot) orelse return fail("no info", .{})).digest orelse return fail("no digest", .{});
    try eqNum(d.verified, has("digest"), "verified");
    for ([_][]const u8{ "toString", "__proto__", "nope" }) |name| {
        const x = e.xinfoChecked.?(e.ptr, name) orelse return fail("{s}: not refused", .{name});
        try eqStr(x.code, "binary_slot_unknown", name);
    }
}

fn hA6() !void {
    const s = script(200, withType(&.{.{ "repr-digest", sha("sha-256", "other") }}), HFILE);
    const e = try readEnt(s.fetch(), h.vnull());
    const rs = try okOf(e.xstream.?(e.ptr, hr.?.slot, h.vnull(), .{}));
    var buf: [4096]u8 = undefined;
    const x: *Err = while (true) {
        switch (rs.read(&buf)) {
            .err => |x| break x,
            .n => |n| if (0 == n) return fail("no failure", .{}),
        }
    };
    try eqStr(x.code, "binary_digest_mismatch", "code");
    try check(std.mem.indexOf(u8, x.msg, "SDK: load: The file does not match") != null and
        1 == std.mem.count(u8, x.msg, "SDK: "), x.msg);
}

fn hH1Save() !void {
    const dir = tmpdir();
    const path = join(dir, "keep.wav");
    writeFile(path, "PRECIOUS-LOCAL-COPY");
    const s = script(304, withType(&.{.{ "etag", "\"v1\"" }}), "");
    const e = try readEnt(s.fetch(), h.vnull());
    const x = try errOf(e.xsave.?(e.ptr, hr.?.slot, path, h.jo(&.{ .{ "overwrite", h.vbool(true) }, .{ "ifNoneMatch", h.vstr("\"v1\"") } }), .{}));
    try eqStr(x.code, "request_status", "code");
    try eqNum(x.status, 304, "status");
    try check(eql(readFile(path), "PRECIOUS-LOCAL-COPY"), "the file changed");
    try eqNum(listing(dir).len, 1, "files");
}

fn hH8H9() !void {
    const dir = tmpdir();
    const long = "n" ** 300 ++ ".wav";
    for ([_][2][]const u8{ .{ join(join(dir, "no-such-sub"), "x.wav"), "no-such-sub" }, .{ join(dir, long), "nnnnnnnnnn" } }) |pair| {
        const s = script(200, withType(&.{}), HFILE);
        const explain = h.omap();
        const e = try readEnt(s.fetch(), h.vnull());
        const x = try errOf(e.xsave.?(e.ptr, hr.?.slot, pair[0], h.vnull(), .{ .ctrl = h.jo(&.{.{ "explain", explain }}) }));
        try eqStr(x.code, "binary_path_refused", x.msg);
        try eqNum(s.calls(), 0, "requests");
        const text = fmt("{s}{s}{s}", .{ x.msg, x.to_json(), h.jsonify_compact(explain) });
        try check(std.mem.indexOf(u8, text, dir) == null and std.mem.indexOf(u8, text, pair[1]) == null, text);
    }
    const plainfile = join(dir, "plain");
    writeFile(plainfile, "x");
    const s = script(200, withType(&.{}), HFILE);
    const e = try readEnt(s.fetch(), h.vnull());
    const x = try errOf(e.xsave.?(e.ptr, hr.?.slot, join(plainfile, "x.wav"), h.vnull(), .{}));
    try eqStr(x.code, "binary_path_refused", x.msg);
    try check(std.mem.indexOf(u8, x.msg, "is not a directory") != null, x.msg);
}

fn hH9() !void {
    if (@import("builtin").os.tag != .windows) {
        const x = try errOf(via(script(200, &.{}, "").fetch(), h.vnull(), h.vnull()).Binary().path("/dev/zero", null, null));
        try eqStr(x.code, "binary_source_refused", "/dev/zero");
    }
    std.debug.print("binary: H9: no FIFO is made here (std.Io makes none), its half is not run\n", .{});
}

fn hH10() !void {
    for ([_][]const u8{ "a" ** 246 ++ ".wav", "\u{e9}" ** 150 ++ ".wav" }) |name| {
        const dir = tmpdir();
        const header = fmt("attachment; filename*=UTF-8''{s}", .{percent(name)});
        const s = script(200, withType(&.{.{ "content-disposition", header }}), HFILE);
        const e = try readEnt(s.fetch(), h.vnull());
        _ = try okOf(e.xsaveInto.?(e.ptr, hr.?.slot, dir, h.vnull(), .{}));
        const saved = listing(dir);
        try eqNum(saved.len, 1, "one file");
        try check(saved[0].len <= 255 and std.mem.startsWith(u8, name, saved[0]) and std.unicode.utf8ValidateSlice(saved[0]), saved[0]);
    }
}

fn hH11() !void {
    const Row = struct { header: []const u8, want: ?[]const u8 };
    const enc = struct {
        fn f(name: []const u8) []const u8 {
            return fmt("attachment; filename*=UTF-8''{s}", .{percent(name)});
        }
    }.f;
    const rows = [_]Row{
        .{ .header = "attachment; filename=\".bashrc\"", .want = "bashrc" },
        .{ .header = enc("invoice\u{202e}txt.exe"), .want = "invoicetxt.exe" },
        .{ .header = enc("a\u{85}b\u{2028}c.wav"), .want = "abc.wav" },
        .{ .header = "attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", .want = "plain.wav" },
        .{ .header = "attachment; filename*=UTF-8''%E3%80%80", .want = null },
        .{ .header = enc("invoice\u{61c}txt.exe"), .want = "invoicetxt.exe" },
        .{ .header = enc("pay\u{200b}pal.exe"), .want = "paypal.exe" },
        .{ .header = enc("\u{feff}report.pdf"), .want = "report.pdf" },
        .{ .header = enc("\u{200b}"), .want = null },
        .{ .header = "attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"", .want = "safe.txt; filename=UTF-8''evil.exe" },
        .{ .header = "attachment; xfilename=\"chosen.exe\"", .want = null },
        .{ .header = "attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", .want = "a.wav" },
    };
    for (rows) |row| {
        const dir = tmpdir();
        const s = script(200, withType(&.{.{ "content-disposition", row.header }}), HFILE);
        const e = try readEnt(s.fetch(), h.vnull());
        const done = e.xsaveInto.?(e.ptr, hr.?.slot, dir, h.vnull(), .{});
        if (row.want) |want| {
            _ = try okOf(done);
            const names = listing(dir);
            try eqNum(names.len, 1, row.header);
            try eqStr(names[0], want, row.header);
        } else {
            try expectCode(done, "binary_path_refused", row.header);
        }
    }
}

fn hH12() !void {
    const broken = tmpdir();
    const s = script(200, withType(&.{.{ "content-length", fmt("{d}", .{HFILE.len}) }}), "");
    const c = countedBody(1, 100);
    c.fail_after = 1;
    s.counted = c;
    const e = try readEnt(s.fetch(), h.vnull());
    try expectCode(e.xsave.?(e.ptr, hr.?.slot, join(broken, "p.wav"), h.vnull(), .{}), "binary_truncated", "broken");
    try emptyDir(broken);
    try check(c.cancelled, "the broken body was not let go");
}

// A body that never ends, a chunk at a time, until the call is cancelled.
const Unending = struct {
    fn reply(_: *Script, _: []const u8, _: Value) Value {
        const out = answer(200, "OK", hdrs(withType(&.{.{ "content-length", "1000000000" }})));
        const c = countedBody(std.math.maxInt(usize), 10);
        const Slowly = struct {
            fn next(p: *anyopaque, a: std.mem.Allocator, v: Value) anyerror!Value {
                sleepMs(20);
                return Counted.next(p, a, v);
            }
        };
        h.setp(out, "stream", h.callable(@ptrCast(c), Slowly.next));
        h.setp(out, "cancel", h.callable(@ptrCast(c), Counted.cancel));
        return out;
    }
};

fn setLater(flag: *std.atomic.Value(bool)) void {
    sleepMs(200);
    flag.store(true, .seq_cst);
}

fn hH14() !void {
    const dir = tmpdir();
    var flag = std.atomic.Value(bool).init(false);
    const e = try readEnt(scriptWith(Unending.reply).fetch(), h.vnull());
    const began = h.now_ms();
    const thread = std.Thread.spawn(.{}, setLater, .{&flag}) catch return fail("no thread", .{});
    const got = e.xsave.?(e.ptr, hr.?.slot, join(dir, "s.wav"), h.vnull(), .{ .cancel = &flag });
    thread.join();
    try expectCode(got, "request_aborted", "code");
    try check(h.now_ms() - began < 5000, "the stalled save was not ended");
    try emptyDir(dir);
}

fn hH22Save() !void {
    const dir = tmpdir();
    const path = join(dir, "g.bin");
    const s = script(200, withType(&.{.{ "etag", "\"k1\"" }}), HFILE);
    const e = try readEnt(s.fetch(), h.vnull());
    var seen: LastSeen = .{ .e = e };
    _ = try okOf(e.xsave.?(e.ptr, hr.?.slot, path, h.vnull(), .{ .progress = .{ .ptr = @ptrCast(&seen), .call = LastSeen.call } }));
    try check(eql(readFile(path), HFILE), "file");
    try eqNum(s.calls(), 1, "requests");
    try eqNum(seen.status, @as(?i64, 200), "the final report came before the record");
    try eqNum(listing(dir).len, 1, "files");
}

fn hH27() !void {
    const dir = tmpdir();
    writeFile(join(dir, "keep-me.cfg"), "LOCAL");
    const opts = h.jo(&.{ .{ "overwrite", h.vbool(true) }, .{ "name", h.vstr("mine.bin") } });
    const s = script(200, withType(&.{.{ "content-disposition", "attachment; filename=\"keep-me.cfg\"" }}), HFILE);
    const e = try readEnt(s.fetch(), h.vnull());
    const x = try errOf(e.xsaveInto.?(e.ptr, hr.?.slot, dir, opts, .{}));
    try eqStr(x.code, "binary_exists", "code");
    try check(std.mem.indexOf(u8, x.msg, "keep-me.cfg") != null and std.mem.indexOf(u8, x.msg, "server") != null and
        std.mem.indexOf(u8, x.msg, dir) == null, x.msg);
    try check(eql(readFile(join(dir, "keep-me.cfg")), "LOCAL"), "replaced");
    writeFile(join(dir, "mine.bin"), "OLD");
    const t = script(200, withType(&.{}), HFILE);
    const f = try readEnt(t.fetch(), h.vnull());
    _ = try okOf(f.xsaveInto.?(f.ptr, hr.?.slot, dir, opts, .{}));
    try check(eql(readFile(join(dir, "mine.bin")), HFILE), "the caller's own name");
}

fn okAnswer(_: *Script, _: []const u8, def: Value) Value {
    // Reads an upload's body to its end, as a transport would.
    const b = h.getp(def, "body");
    if (b == .function) {
        while (true) {
            const chunk = h.call_vfn(b, h.vnull());
            if (chunk != .string) return h.jo(&.{.{ "__err__", h.vstr("the upload's body could not be read") }});
            if (0 == chunk.string.len) break;
        }
    }
    return json(200, "OK", null, "{}");
}

fn wr(fetch: Value) !ents.CodecEntity {
    return ent(via(fetch, h.vnull(), h.vnull()), hw.?);
}

fn openFds() ?usize {
    var d = Dir.cwd().openDir(h.IO(), "/proc/self/fd", .{ .iterate = true }) catch return null;
    defer d.close(h.IO());
    var n: usize = 0;
    var it = d.iterate();
    while (it.next(h.IO()) catch null) |_| n += 1;
    return n;
}

fn hH8Source() !void {
    const dir = tmpdir();
    const src = join(dir, "secret-source-name.wav");
    writeFile(src, HFILE);
    const s = scriptWith(okAnswer);
    const cl = via(s.fetch(), h.vnull(), h.vnull());
    const source = try okOf(cl.Binary().path(src, null, null));
    Dir.cwd().deleteFile(h.IO(), src) catch {};
    const e = try ent(cl, hw.?);
    const x = try errOf(e.xput.?(e.ptr, hw.?.slot, source, h.vnull(), .{}));
    try eqStr(x.code, "binary_source_refused", x.msg);
    const text = fmt("{s}{s}", .{ x.msg, x.to_json() });
    try check(std.mem.indexOf(u8, text, dir) == null and std.mem.indexOf(u8, text, "secret-source-name") == null, text);
}

fn hH37() !void {
    if (@import("builtin").os.tag == .windows) return;
    const dir = tmpdir();
    const src = join(dir, "src.bin");
    const cl = via(scriptWith(okAnswer).fetch(), h.vnull(), h.vnull());
    writeFile(src, HFILE);
    const same = try okOf(cl.Binary().path(src, null, null));
    writeFile(join(dir, "src.new"), "y" ** HFILE.len);
    Dir.cwd().rename(join(dir, "src.new"), Dir.cwd(), src, h.IO()) catch return fail("no rename", .{});
    const e = try ent(cl, hw.?);
    try expectCode(e.xput.?(e.ptr, hw.?.slot, same, h.vnull(), .{}), "binary_source_refused", "another file");
    std.debug.print("binary: H37: no FIFO is made here (std.Io makes none), its half is not run\n", .{});
}

const Grown = struct {
    var path: []const u8 = "";

    fn take(_: *Script, _: []const u8, _: Value) Value {
        writeFile(path, "late");
        return answer(307, "x", hdrs(&.{.{ "location", "/moved" }}));
    }
};

fn hGrown() !void {
    Grown.path = join(tmpdir(), "late.bin");
    writeFile(Grown.path, "");
    const s = scriptWith(Grown.take);
    const cl = via(s.fetch(), h.vnull(), h.vnull());
    const src = try okOf(cl.Binary().path(Grown.path, null, null));
    const e = try ent(cl, hw.?);
    try expectCode(e.xput.?(e.ptr, hw.?.slot, src, h.vnull(), .{}), "binary_source_refused", "the code");
    try eqNum(s.calls(), 1, "requests");
}

fn early413(_: *Script, _: []const u8, def: Value) Value {
    const b = h.getp(def, "body");
    if (b == .function) {
        _ = h.call_vfn(b, h.vnull());
        _ = h.call_vfn(b, h.vnull());
    }
    return json(413, "Content Too Large", null, "{}");
}

// A caller's reader that counts what it produced, and whether it was closed.
const Produced = struct {
    n: usize = 0,
    closed: bool = false,

    fn read(p: *anyopaque, buf: []u8) sdk.binary.ReadResult {
        const self: *Produced = @ptrCast(@alignCast(p));
        self.n += 1;
        const k = @min(buf.len, 1024);
        @memset(buf[0..k], 'p');
        return .{ .n = k };
    }

    fn close(p: *anyopaque) void {
        const self: *Produced = @ptrCast(@alignCast(p));
        self.closed = true;
    }

    fn reader(self: *Produced) sdk.binary.Reader {
        return .{ .ptr = @ptrCast(self), .readFn = read, .closeFn = close };
    }
};

fn hStreamSize() !void {
    for ([_]u64{ 10, 3 }) |size| {
        const cl = via(scriptWith(okAnswer).fetch(), h.vnull(), h.vnull());
        const src = try okOf(cl.Binary().stream(sdk.binary.bytesReader("abcde"), size, null, null));
        const e = try ent(cl, hw.?);
        try expectCode(e.xput.?(e.ptr, hw.?.slot, src, h.vnull(), .{}), "binary_source_refused", fmt("size {d}", .{size}));
    }
}

// Gives 3 bytes and then 2.
const Surplus = struct {
    var went: usize = 0;
    pieces: usize = 0,

    fn read(p: *anyopaque, buf: []u8) sdk.binary.ReadResult {
        const self: *Surplus = @ptrCast(@alignCast(p));
        self.pieces += 1;
        const n = @min(buf.len, @as(usize, switch (self.pieces) {
            1 => 3,
            2 => 2,
            else => 0,
        }));
        @memset(buf[0..n], 's');
        return .{ .n = n };
    }

    fn take(_: *Script, _: []const u8, def: Value) Value {
        const b = h.getp(def, "body");
        while (b == .function) {
            const chunk = h.call_vfn(b, h.vnull());
            if (chunk != .string) return h.jo(&.{.{ "__err__", h.vstr("the upload's body could not be read") }});
            if (0 == chunk.string.len) break;
            went += chunk.string.len;
        }
        return json(200, "OK", null, "{}");
    }
};

fn hStreamZero() !void {
    const s = scriptWith(Surplus.take);
    const cl = via(s.fetch(), h.vnull(), h.vnull());
    const src = try okOf(cl.Binary().stream(sdk.binary.bytesReader("abc"), 0, null, null));
    const e = try ent(cl, hw.?);
    try expectCode(e.xput.?(e.ptr, hw.?.slot, src, h.vnull(), .{}), "binary_source_refused", "the code");
    try eqNum(s.urls.items.len, 0, "requests");
}

fn hStreamSurplus() !void {
    Surplus.went = 0;
    var given: Surplus = .{};
    const cl = via(scriptWith(Surplus.take).fetch(), h.vnull(), h.vnull());
    const src = try okOf(cl.Binary().stream(.{ .ptr = @ptrCast(&given), .readFn = Surplus.read }, 3, null, null));
    const e = try ent(cl, hw.?);
    try expectCode(e.xput.?(e.ptr, hw.?.slot, src, h.vnull(), .{}), "binary_source_refused", "the code");
    try check(Surplus.went < 3, fmt("{d} of the 3 bytes went", .{Surplus.went}));
}

fn hH15() !void {
    // Answered before a byte is read, and after a chunk: the caller's reader
    // is let go either way.
    for ([_]bool{ false, true }) |reads| {
        const Early = struct {
            fn none(_: *Script, _: []const u8, _: Value) Value {
                return json(413, "Content Too Large", null, "{}");
            }
        };
        const cl = via(scriptWith(if (reads) early413 else Early.none).fetch(), h.vnull(), h.vnull());
        var produced: Produced = .{};
        const src = try okOf(cl.Binary().stream(produced.reader(), null, null, null));
        const e = try ent(cl, hw.?);
        try eqNum((try errOf(e.xput.?(e.ptr, hw.?.slot, src, h.vnull(), .{}))).status, 413, "status");
        try check(produced.closed, "the caller's stream was kept");
    }
    if (has("fs")) {
        const path = join(tmpdir(), "up.bin");
        writeFile(path, "u" ** 200000);
        const before = openFds() orelse return;
        for (0..20) |_| {
            const cl = via(scriptWith(early413).fetch(), h.vnull(), h.vnull());
            const src = try okOf(cl.Binary().path(path, null, null));
            const e = try ent(cl, hw.?);
            _ = e.xput.?(e.ptr, hw.?.slot, src, h.vnull(), .{});
        }
        const after = openFds() orelse return;
        try check(after <= before + 1, fmt("file descriptors went from {d} to {d}", .{ before, after }));
    }
}

fn hH19Up() !void {
    const cl = via(scriptWith(early413).fetch(), h.vnull(), h.vnull());
    var produced: Produced = .{};
    const src = try okOf(cl.Binary().stream(produced.reader(), null, null, null));
    const e = try ent(cl, hw.?);
    _ = e.xput.?(e.ptr, hw.?.slot, src, h.vnull(), .{});
    try check(produced.n <= 2 + 3, fmt("produced {d} chunks for 2 read", .{produced.n}));
}

fn hB10() !void {
    const cl = via(scriptWith(okAnswer).fetch(), h.vnull(), h.vnull());
    const e = try ent(cl, hw.?);
    const data = A().alloc(u8, 300) catch unreachable;
    @memset(data, 0);
    _ = try okOf(e.xput.?(e.ptr, hw.?.slot, sdk.BinarySource.bytes(data, null, null), h.vnull(), .{}));
    try eqNum((e.xinfo.?(e.ptr, hw.?.slot) orelse return fail("no info", .{})).size, @as(?u64, 300), "bytes");
    if (has("stream")) {
        const four = A().alloc(u8, 400) catch unreachable;
        @memset(four, 1);
        const src = try okOf(cl.Binary().stream(sdk.binary.bytesReader(four), 400, null, null));
        _ = try okOf(e.xput.?(e.ptr, hw.?.slot, src, h.vnull(), .{}));
        try eqNum((e.xinfo.?(e.ptr, hw.?.slot) orelse return fail("no info", .{})).size, @as(?u64, 400), "stream");
    }
}

fn multiField() []const u8 {
    for (items(h.getp(h.getp(hm.?.point, "body"), "fields"))) |f| {
        if (isTrue(h.getp(f, "binary"))) return h.get_str(f, "name") orelse "";
    }
    return "";
}

fn multiOp(cl: *sdk.SDK, src: sdk.BinarySource) sdk.binary.Res(Value) {
    const e = ents.entity(cl, hm.?.entity) orelse return .{ .err = Err.make("no_entity", "no entity") };
    const sources = A().alloc(sdk.SourceEntry, 1) catch unreachable;
    sources[0] = .{ .name = multiField(), .source = src };
    return switch (e.op(e.ptr, hm.?.op, opArgs(hm.?), h.vnull(), .{ .sources = sources })) {
        .err => |x| .{ .err = x },
        .ok => |v| .{ .ok = v },
    };
}

var redirect_status: i64 = 302;

fn postRedirects(_: *Script, _: []const u8, def: Value) Value {
    if (eql(h.get_str(def, "method") orelse "", "POST")) {
        return answer(redirect_status, "x", hdrs(&.{.{ "location", if (303 == redirect_status) "/done" else "/elsewhere" }}));
    }
    return json(200, "OK", null, "{\"id\":\"p1\"}");
}

fn hH21() !void {
    for ([_]i64{ 302, 301 }) |status| {
        redirect_status = status;
        const cl = via(scriptWith(postRedirects).fetch(), h.vnull(), h.vnull());
        try expectCode(multiOp(cl, sdk.BinarySource.bytes(HFILE, "f.bin", null)), "binary_redirect_refused", fmt("{d}", .{status}));
    }
    redirect_status = 303;
    const s = scriptWith(postRedirects);
    _ = try okOf(multiOp(via(s.fetch(), h.vnull(), h.vnull()), sdk.BinarySource.bytes(HFILE, "f.bin", null)));
    try eqNum(s.calls(), 2, "requests");
    try eqStr(h.get_str(s.defs.items[1], "method"), "GET", "the 303 is a GET");
}

const HCase = struct { name: []const u8, run: *const fn () anyerror!void };

test "binary: hardening" {
    const found = slots();
    if (nothing(found)) return noSlot();
    if (!any(found)) return lacking("hardening", ONLY_SESSIONS);
    defer cleanup();
    hr = if (0 < found.read.items.len) found.read.items[0] else null;
    hw = if (0 < found.write.items.len) found.write.items[0] else null;
    for (found.write.items) |w| {
        for (found.read.items) |r| {
            if (eql(r.entity, w.entity) and eql(r.slot, w.slot)) hw = w;
        }
    }
    hm = if (0 < found.multipart.items.len) found.multipart.items[0] else null;
    if (hr) |r| hmedia = h.get_str(h.getp(r.point, "response"), "media") orelse "application/octet-stream";

    var all: std.ArrayList(HCase) = .empty;
    const add = struct {
        fn f(o: *std.ArrayList(HCase), name: []const u8, run_: *const fn () anyerror!void) void {
            o.append(A(), .{ .name = name, .run = run_ }) catch {};
        }
    }.f;
    if (hr != null) {
        add(&all, "H1: a 204, a 300 and a redirect past the hop limit are their status errors", hH1);
        add(&all, "H2: a Content-Range other than the range asked, or unparsable, is refused, and never overflows", hH2);
        add(&all, "H3: a Content-Length not all digits is undeclared; one that does not fit is too large", hH3);
        add(&all, "H4: a body that breaks before its declared length is binary_truncated, and let go", hH4);
        add(&all, "H5: a numeric option out of range takes its default; a range past 2^53 is invalid", hH5);
        add(&all, "H6: a digest that does not parse fails closed; of two, the last counts", hH6);
        add(&all, "H7: an error answer to a file point is read to 64 KiB, the rest let go", hH7);
        add(&all, "H13: the explain record never holds the transfer record", hH13);
        add(&all, "H16: a refused or abandoned download lets its body go", hH16);
        add(&all, "H47: an answer that comes once the transfer timer has lapsed is let go", hH47);
        add(&all, "H20: a supplied fetch is asked not to follow, and its own redirect is refused", hH20);
        add(&all, "H22: the last progress report sees info()", hH22);
        add(&all, "H29: a coded answer is never digest-verified; identity listed twice is identity", hH29);
        add(&all, "A11: an unknown slot name is refused by info(); a digest name is never a key that counts", hA11);
        if (has("stream")) {
            add(&all, "H42: a stream() that was never read is let go by cancel()", hH42);
            add(&all, "H19: a slow reader holds the download back", hH19);
            if (has("digest")) add(&all, "A6: a stream() that fails while it is read is the SDK's error, with its prefix", hA6);
        }
        if (has("fs")) {
            add(&all, "H1: a 304 to a conditional save leaves the file and creates nothing", hH1Save);
            add(&all, "H8 H9: a missing directory and a long name are refused before any request, naming no path", hH8H9);
            add(&all, "H9: a special file is never a source", hH9);
            add(&all, "H10: a server name of 250 bytes saves whole; of 300, cut at a character", hH10);
            add(&all, "H11 A11: dotfiles, controls and format characters never reach a saved name; the header is read parameter by parameter", hH11);
            add(&all, "H12: a body that breaks leaves no partial", hH12);
            add(&all, "H14: a cancel from another thread ends a slow save, and leaves nothing", hH14);
            add(&all, "H22: the last progress report of a save sees info()", hH22Save);
            add(&all, "H27: a name the server gives never replaces a file, whatever overwrite says", hH27);
            if (has("resume")) {
                add(&all, "H24: a token resume takes a 206 only as its continuation; the partial is left as it was", hH24);
                add(&all, "H24: a continuation that sends more than it declared, or starts elsewhere, is final", hH24Final);
                add(&all, "H40: a continuation is checked as the first answer is: its media type and its coding", hH40);
                if (has("digest")) add(&all, "H41: a digest on a resumed download is verified, or it does not count", hH41);
                add(&all, "H25: a kept partial that is a link, has another name, or other content is refused", hH25);
                add(&all, "H25: a partial swapped for a link while it is written is never moved into place", hH25Swap);
                add(&all, "H26: a failed save's token is on its error, and a later save of the slot keeps it", hH26);
                add(&all, "a link that a token's match holds is masked on the error, and the token still resumes", linkedMatch);
                add(&all, "H44: a write that fails partway through a chunk keeps the partial its token resumes", hH44Rolled);
                add(&all, "H44: a partial that cannot be rolled back is not kept", hH44NotKept);
                add(&all, "H44: a restart whose truncation fails lets its answer go", hH44Restart);
                add(&all, "every answer the loop leaves is let go once, a broken one before the rest is asked for", hLetGo);
            }
        }
    }
    if (hw != null) {
        add(&all, "H22 B10: info() after a put has the bytes sent", hB10);
        if (has("fs")) {
            add(&all, "H8: a path source removed after it was made fails naming no path", hH8Source);
            add(&all, "H37: a path source replaced by another file is refused", hH37);
            add(&all, "an empty file that has grown when it is sent again is refused", hGrown);
        }
        if (has("stream")) {
            add(&all, "a stream source declaring more bytes than it yields, or fewer, is refused", hStreamSize);
            add(&all, "a stream that declares no bytes and gives some sends nothing", hStreamZero);
            add(&all, "a stream longer than it declares gives no request the whole of that length", hStreamSurplus);
            add(&all, "H15: an upload answered early lets its source go", hH15);
            add(&all, "H19: a slow transport holds the upload back", hH19Up);
        }
    }
    if (hm != null) add(&all, "H21: a multipart create answered 302 is refused; a 303 is followed", hH21);

    var failed: usize = 0;
    for (all.items) |c| {
        c.run() catch |e| {
            failed += 1;
            std.debug.print("binary: FAILED {s}: {s}\n", .{ c.name, @errorName(e) });
            continue;
        };
        std.debug.print("binary: ok {s}\n", .{c.name});
    }
    std.debug.print("binary: hardening ran {d} case(s), {d} failed\n", .{ all.items.len, failed });
    try std.testing.expectEqual(@as(usize, 0), failed);
}

// What the wire may do to a transfer, around a scripted system.fetch: this
// target ships no transport, so a connection closed early is a body that
// fails after its first chunks, and a slow network is a clock the suite
// moves itself.
var fake_now: i64 = 1000;

fn fakeNow(_: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
    return h.vnum(fake_now);
}

var clock_anchor: u8 = 0;

fn clocked(idle: i64) Value {
    return h.jo(&.{ .{ "idle", h.vnum(idle) }, .{ "now", h.callable(@ptrCast(&clock_anchor), fakeNow) } });
}

const SlowSink = struct {
    took: usize = 0,
    wait: i64 = 0,

    fn write(p: *anyopaque, chunk: []const u8) ?*Err {
        const self: *SlowSink = @ptrCast(@alignCast(p));
        if (0 == self.wait) {
            sleepMs(15);
        } else if (0 == self.took) {
            fake_now += self.wait;
        }
        self.took += chunk.len;
        return null;
    }
};

fn cutBody(_: *Script, _: []const u8, _: Value) Value {
    const out = answer(200, "OK", hdrs(withType(&.{ .{ "content-length", "1048576" }, .{ "etag", "\"t1\"" } })));
    const c = countedBody(12, 16384);
    c.fail_after = 12;
    return c.attach(out);
}

fn tH23Pipe() !void {
    const e = try readEnt(scriptWith(cutBody).fetch(), h.vnull());
    var sink: SlowSink = .{};
    const x = try errOf(e.xpipe.?(e.ptr, hr.?.slot, .{ .ptr = @ptrCast(&sink), .write = SlowSink.write }, h.vnull(), .{}));
    try eqStr(x.code, "binary_truncated", x.msg);
    try check(sink.took < 1048576, "took the whole file");
}

fn tH23Save() !void {
    const dir = tmpdir();
    const e = try readEnt(scriptWith(cutBody).fetch(), h.vnull());
    try expectCode(e.xsave.?(e.ptr, hr.?.slot, join(dir, "early.bin"), h.vnull(), .{}), "binary_truncated", "code");
    try emptyDir(dir);
}

fn tH28() !void {
    const short = script(206, withType(&.{ .{ "content-range", "bytes 998-999/1000" }, .{ "content-length", "2" } }), HFILE[0..2]);
    try expectCode(bytesOf(try readEnt(short.fetch(), h.vnull()), rangeLast(100), .{}), "binary_truncated", "short");
    const whole = script(206, withType(&.{ .{ "content-range", "bytes 0-69/70" }, .{ "content-length", "70" } }), HFILE[0..70]);
    try check(eql(try okOf(bytesOf(try readEnt(whole.fetch(), h.vnull()), rangeLast(100), .{})), HFILE[0..70]), "a shorter file whole");
}

fn flood(self: *Script, _: []const u8, _: Value) Value {
    const out = answer(200, "OK", hdrs(withType(&.{.{ "content-length", "200000" }})));
    const c = countedBody(10, 20000);
    self.counted = c;
    return c.attach(out);
}

// The clock moves only while a reader waits, never inside a chunk call: a
// limit that timed the reader would lapse in its wait. Each reader waits
// once, half as long again as the limit.
fn tH30() !void {
    const IDLE = 1000;
    const WAIT = 1500;
    const s1 = scriptWith(flood);
    const e1 = try readEnt(s1.fetch(), clocked(IDLE));
    const rs = try okOf(e1.xstream.?(e1.ptr, hr.?.slot, h.vnull(), .{}));
    var got: usize = 0;
    var buf: [65536]u8 = undefined;
    while (true) {
        switch (rs.read(&buf)) {
            .err => |x| return fail("stream: {s}", .{x.msg}),
            .n => |n| {
                if (0 == n) break;
                if (0 == got) fake_now += WAIT;
                got += n;
            },
        }
    }
    try eqNum(got, 200000, "stream");
    const e2 = try readEnt(scriptWith(flood).fetch(), clocked(IDLE));
    var sink: SlowSink = .{ .wait = WAIT };
    _ = try okOf(e2.xpipe.?(e2.ptr, hr.?.slot, .{ .ptr = @ptrCast(&sink), .write = SlowSink.write }, h.vnull(), .{}));
    try eqNum(sink.took, 200000, "pipe");
    const e3 = try readEnt(scriptWith(flood).fetch(), clocked(IDLE));
    const unread = try okOf(e3.xstream.?(e3.ptr, hr.?.slot, h.vnull(), .{}));
    fake_now += WAIT;
    var late: usize = 0;
    while (true) {
        switch (unread.read(&buf)) {
            .err => |x| return fail("unread: {s}", .{x.msg}),
            .n => |n| {
                if (0 == n) break;
                late += n;
            },
        }
    }
    try eqNum(late, 200000, "unread");
}

var moved_status: i64 = 307;
var moved_far: ?[]const u8 = null;
var moved_sizes: std.ArrayList(usize) = .empty;

fn bodySize(def: Value) usize {
    const b = h.getp(def, "body");
    if (b == .string) return b.string.len;
    if (b != .function) return 0;
    var n: usize = 0;
    while (true) {
        const chunk = h.call_vfn(b, h.vnull());
        if (chunk != .string or 0 == chunk.string.len) break;
        n += chunk.string.len;
    }
    return n;
}

fn moved(_: *Script, url: []const u8, def: Value) Value {
    moved_sizes.append(A(), bodySize(def)) catch {};
    if (std.mem.endsWith(u8, url, "/moved") and moved_far == null) return json(200, "OK", null, "{\"id\":\"p1\"}");
    if (moved_far) |far| {
        if (0 == far.len) return answer(moved_status, "x", hdrs(&.{}));
        return answer(moved_status, "x", hdrs(&.{.{ "location", far }}));
    }
    return answer(moved_status, "x", hdrs(&.{.{ "location", "/moved" }}));
}

fn redirected(send: *const fn (cl: *sdk.SDK, src: sdk.BinarySource) sdk.binary.Res(Value)) !void {
    for ([_]i64{ 307, 308 }) |status| {
        moved_status = status;
        moved_far = null;
        moved_sizes.clearRetainingCapacity();
        const near = scriptWith(moved);
        const cl = via(near.fetch(), h.vnull(), h.vnull());
        const src = if (has("fs")) blk: {
            const path = join(tmpdir(), "up.bin");
            writeFile(path, HFILE);
            break :blk try okOf(cl.Binary().path(path, null, null));
        } else sdk.BinarySource.bytes(HFILE, "up.bin", null);
        _ = try okOf(send(cl, src));
        try eqNum(near.calls(), 2, "requests");
        try check(std.mem.endsWith(u8, near.urls.items[1], "/moved"), near.urls.items[1]);
        try eqNum(moved_sizes.items[1], moved_sizes.items[0], "the body went again whole");
        try check(HFILE.len <= moved_sizes.items[1], "the file went again");
        for ([_][]const u8{ "https://elsewhere.test/moved", "" }) |far| {
            moved_far = far;
            const s = scriptWith(moved);
            const c2 = via(s.fetch(), h.vnull(), h.vnull());
            try expectCode(send(c2, sdk.BinarySource.bytes(HFILE, "up.bin", null)), "binary_redirect_refused", far);
            try eqNum(s.calls(), 1, "requests");
        }
    }
    moved_far = null;
}

fn sendMulti(cl: *sdk.SDK, src: sdk.BinarySource) sdk.binary.Res(Value) {
    return multiOp(cl, src);
}

fn sendBody(cl: *sdk.SDK, src: sdk.BinarySource) sdk.binary.Res(Value) {
    const e = ents.entity(cl, hw.?.entity) orelse return .{ .err = Err.make("no_entity", "no entity") };
    const sources = A().alloc(sdk.SourceEntry, 1) catch unreachable;
    sources[0] = .{ .name = "$body", .source = src };
    return switch (e.op(e.ptr, hw.?.op, opArgs(hw.?), h.vnull(), .{ .sources = sources })) {
        .err => |x| .{ .err = x },
        .ok => |v| .{ .ok = v },
    };
}

fn tH34Multi() !void {
    try redirected(sendMulti);
}

fn tH34Body() !void {
    try redirected(sendBody);
}

// The same rule holds a file given as data, a string here.
fn redirectedData(send: *const fn (cl: *sdk.SDK, given: Value) sdk.binary.Res(Value)) !void {
    const refusals = [_][2][]const u8{
        .{ "https://elsewhere.test/moved", "an upload never follows a redirect to another origin" },
        .{ "", "it names no location" },
    };
    for ([_]i64{ 307, 308 }) |status| {
        moved_status = status;
        for (refusals) |r| {
            moved_far = r[0];
            const s = scriptWith(moved);
            const e = try errOf(send(via(s.fetch(), h.vnull(), h.vnull()), h.vstr(HFILE)));
            try eqStr(e.code, "binary_redirect_refused", fmt("{d} {s}: {s}", .{ status, r[0], e.msg }));
            try check(std.mem.indexOf(u8, e.msg, r[1]) != null, e.msg);
            try eqNum(s.calls(), 1, "requests");
        }
        moved_far = null;
        moved_sizes.clearRetainingCapacity();
        const near = scriptWith(moved);
        _ = try okOf(send(via(near.fetch(), h.vnull(), h.vnull()), h.vstr(HFILE)));
        try eqNum(near.calls(), 2, "requests");
        try check(std.mem.endsWith(u8, near.urls.items[1], "/moved"), near.urls.items[1]);
        try eqNum(moved_sizes.items[1], moved_sizes.items[0], "the body went again whole");
        try check(HFILE.len <= moved_sizes.items[1], "the file went again");
    }
}

fn dataOp(cl: *sdk.SDK, slot: Slot, name: []const u8, given: Value) sdk.binary.Res(Value) {
    const e = ents.entity(cl, slot.entity) orelse return .{ .err = Err.make("no_entity", "no entity") };
    const args = opArgs(slot);
    h.setp(args, name, given);
    return switch (e.op(e.ptr, slot.op, args, h.vnull(), .{})) {
        .err => |x| .{ .err = x },
        .ok => |v| .{ .ok = v },
    };
}

fn sendMultiData(cl: *sdk.SDK, given: Value) sdk.binary.Res(Value) {
    return dataOp(cl, hm.?, multiField(), given);
}

fn sendBodyData(cl: *sdk.SDK, given: Value) sdk.binary.Res(Value) {
    return dataOp(cl, hw.?, "$body", given);
}

fn tH34MultiData() !void {
    try redirectedData(sendMultiData);
}

fn tH34BodyData() !void {
    try redirectedData(sendBodyData);
}

test "binary: transport" {
    const found = slots();
    if (nothing(found)) return noSlot();
    if (!any(found)) return lacking("transport", ONLY_SESSIONS);
    defer cleanup();
    hr = if (0 < found.read.items.len) found.read.items[0] else null;
    hw = if (0 < found.write.items.len) found.write.items[0] else null;
    hm = if (0 < found.multipart.items.len) found.multipart.items[0] else null;
    if (hr) |r| hmedia = h.get_str(h.getp(r.point, "response"), "media") orelse "application/octet-stream";
    hnamed = null;
    for (found.read.items) |r| {
        if (0 < r.slot.len) hnamed = r;
    }

    var all: std.ArrayList(HCase) = .empty;
    const add = struct {
        fn f(o: *std.ArrayList(HCase), name: []const u8, run_: *const fn () anyerror!void) void {
            o.append(A(), .{ .name = name, .run = run_ }) catch {};
        }
    }.f;
    if (hr != null) {
        if (has("stream")) add(&all, "H23: a body that fails early under a slow reader fails the call", tH23Pipe);
        if (has("fs")) add(&all, "H23: a body that fails early fails a save and leaves nothing behind", tH23Save);
        if (has("fs") and has("resume")) add(&all, "H23: a body closed early is asked again from where it stopped, and completes", tH23Resume);
        if (hnamed != null) add(&all, "H38: a simulated body fault touches a transfer and nothing else", tH38);
        add(&all, "H28: a suffix range is answered whole, or refused", tH28);
        if (has("stream")) add(&all, "H30: the idle limit times the fetch's chunks, not a reader that waits", tH30);
    }
    if (hm != null) add(&all, "H34: a multipart create answered 307 or 308 follows by the upload rule, or fails", tH34Multi);
    if (hw != null) add(&all, "H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails", tH34Body);
    if (hm != null) add(&all, "H34: a multipart create sending a file as data follows a 307 or 308 by the upload rule, or fails", tH34MultiData);
    if (hw != null) add(&all, "H34: a plain operation sending a file as data in $body follows a 307 or 308 by the upload rule, or fails", tH34BodyData);

    var failed: usize = 0;
    for (all.items) |c| {
        c.run() catch |e| {
            failed += 1;
            std.debug.print("binary: FAILED {s}: {s}\n", .{ c.name, @errorName(e) });
            continue;
        };
        std.debug.print("binary: ok {s}\n", .{c.name});
    }
    std.debug.print("binary: transport ran {d} case(s), {d} failed\n", .{ all.items.len, failed });
    try std.testing.expectEqual(@as(usize, 0), failed);
}

// A broken save() resumed: the listener is a scripted system.fetch that
// answers one call at a time and reads the case's plan as each request
// arrives, before it answers a byte, so a case's cut never reaches the
// next case. A cut is a body that fails after that many bytes.
const RPlan = struct {
    cuts: []const usize = &.{},
    used: usize = 0,
    version: u8 = 1,
    weak: bool = false,
    norange: bool = false,
    lie: bool = false,
    retag_after: ?usize = null,
    // A 200 declares no length.
    unsized: bool = false,
    // A 206's range and body end this many bytes early.
    short_range: usize = 0,
    // Once: a 206 of total * whose body is this many bytes short.
    star_short: ?usize = null,
    nodigest: bool = false,
};

const RGot = struct { range: ?[]const u8, if_range: ?[]const u8 };

var rplan: RPlan = .{};
var gets: std.ArrayList(RGot) = .empty;

fn version(v: u8) []const u8 {
    const out = A().alloc(u8, SIZE) catch unreachable;
    for (out, 0..) |*b, i| b.* = @truncate(i * 7 + @as(usize, v) * 31);
    return out;
}

fn rtag(v: u8) []const u8 {
    return fmt("{s}\"r{d}\"", .{ if (rplan.weak) "W/" else "", v });
}

const Asked = struct { first: usize, last: ?usize };

fn rangeStart(range: []const u8) ?Asked {
    if (!std.mem.startsWith(u8, range, "bytes=")) return null;
    const spec = range[6..];
    const dash = std.mem.indexOfScalar(u8, spec, '-') orelse return null;
    const a = std.fmt.parseInt(usize, spec[0..dash], 10) catch return null;
    const b: ?usize = if (dash + 1 == spec.len) null else (std.fmt.parseInt(usize, spec[dash + 1 ..], 10) catch return null);
    return .{ .first = a, .last = b };
}

fn resumeReply(_: *Script, _: []const u8, def: Value) Value {
    const headers = h.getp(def, "headers");
    const range = headerOf(headers, "range");
    const if_range = headerOf(headers, "if-range");
    gets.append(A(), .{ .range = range, .if_range = if_range }) catch {};
    if (rplan.retag_after) |n| {
        if (n < gets.items.len) rplan.version = 2;
    }
    const body = version(rplan.version);
    const tag = rtag(rplan.version);
    const out_headers = hdrs(withType(&.{ .{ "etag", tag }, .{ "accept-ranges", "bytes" } }));
    if (!rplan.nodigest) h.setp(out_headers, "repr-digest", h.vstr(sha("sha-256", body)));
    var status: i64 = 200;
    var part = body;
    var star = false;
    if (range) |r| {
        if (rangeStart(r)) |ab| {
            const honour = !rplan.norange and (if_range == null or eql(if_range.?, tag));
            if (honour or rplan.lie) {
                const end = (ab.last orelse SIZE - 1) - rplan.short_range;
                part = body[ab.first .. end + 1];
                status = 206;
                star = rplan.star_short != null;
                const total = if (star) "*" else fmt("{d}", .{SIZE});
                h.setp(out_headers, "content-range", h.vstr(fmt("bytes {d}-{d}/{s}", .{ ab.first, end, total })));
                if (rplan.star_short) |n| {
                    part = part[0 .. part.len - n];
                    rplan.star_short = null;
                }
            }
        }
    }
    if (!star and !(rplan.unsized and 200 == status)) h.setp(out_headers, "content-length", h.vstr(fmt("{d}", .{part.len})));
    const cut: ?usize = if (rplan.used < rplan.cuts.len) blk: {
        rplan.used += 1;
        break :blk rplan.cuts[rplan.used - 1];
    } else null;
    const out = answer(status, "x", out_headers);
    h.setp(out, "stream", chunks(part, cut));
    return out;
}

fn rclient(opts: Value) !struct { e: ents.CodecEntity, s: *Script } {
    const s = scriptWith(resumeReply);
    return .{ .e = try readEnt(s.fetch(), opts), .s = s };
}

fn keepPartial() Value {
    return h.jo(&.{.{ "keepPartial", h.vbool(true) }});
}

fn opt(name: []const u8, v: Value) Value {
    return h.jo(&.{.{ name, v }});
}

fn saveR(e: ents.CodecEntity, path: []const u8, opts: Value, ctrl: Ctrl) ents.Same {
    return e.xsave.?(e.ptr, hr.?.slot, path, opts, ctrl);
}

fn tokenOf(e: ents.CodecEntity) !?control.ResumeToken {
    return switch (e.xtoken.?(e.ptr, hr.?.slot, A())) {
        .err => |x| fail("token(): {s}", .{x.msg}),
        .ok => |t| t,
    };
}

fn rs1() !void {
    rplan.cuts = &.{1000};
    const r = try rclient(h.vnull());
    const dir = tmpdir();
    var seen: Seen = .{};
    _ = try okOf(saveR(r.e, join(dir, "r.bin"), h.vnull(), seen.ctrl()));
    try check(eql(readFile(join(dir, "r.bin")), version(1)), "the file is not version 1");
    try eqNum(gets.items.len, 2, "requests");
    try eqStr(gets.items[1].range, "bytes=1000-69999", "range");
    try eqStr(gets.items[1].if_range, "\"r1\"", "if-range");
    const last = seen.last() orelse return fail("no progress", .{});
    try eqNum(last.count, @as(u64, SIZE), "count");
    try eqNum(last.attempt, 2, "attempt");
    try check(!last.restarted, "restarted");
    try noPartials(dir);
}

fn rs2() !void {
    rplan.cuts = &.{ 500, 20000, 9000 };
    const r = try rclient(h.vnull());
    const dir = tmpdir();
    _ = try okOf(saveR(r.e, join(dir, "r.bin"), h.vnull(), .{}));
    try check(eql(readFile(join(dir, "r.bin")), version(1)), "the file is not version 1");
    try eqNum(gets.items.len, 4, "requests");
    for ([_][]const u8{ "bytes=500-69999", "bytes=20500-69999", "bytes=29500-69999" }, 1..) |want, i| try eqStr(gets.items[i].range, want, "range");
}

fn rs3() !void {
    rplan.cuts = &.{4000};
    rplan.norange = true;
    const r = try rclient(h.vnull());
    const dir = tmpdir();
    var seen: Seen = .{};
    _ = try okOf(saveR(r.e, join(dir, "r.bin"), h.vnull(), seen.ctrl()));
    try check(eql(readFile(join(dir, "r.bin")), version(1)), "the file is not version 1");
    try check((seen.last() orelse return fail("no progress", .{})).restarted, "not restarted");
}

fn rs4() !void {
    rplan.cuts = &.{30000};
    rplan.retag_after = 1;
    const r = try rclient(h.vnull());
    const dir = tmpdir();
    _ = try okOf(saveR(r.e, join(dir, "r.bin"), h.vnull(), .{}));
    try check(eql(readFile(join(dir, "r.bin")), version(2)), "the file is not version 2");
    try eqStr(gets.items[1].if_range, "\"r1\"", "if-range");
}

fn rs5() !void {
    rplan.cuts = &.{30000};
    rplan.retag_after = 1;
    const r = try rclient(opt("restart", h.vbool(false)));
    const dir = tmpdir();
    try expectCode(saveR(r.e, join(dir, "r.bin"), h.vnull(), .{}), "binary_changed", "restart: false");
    try emptyDir(dir);
}

fn rs6() !void {
    rplan.cuts = &.{30000};
    rplan.retag_after = 1;
    rplan.lie = true;
    const r = try rclient(h.vnull());
    const dir = tmpdir();
    try expectCode(saveR(r.e, join(dir, "r.bin"), h.vnull(), .{}), "binary_truncated", "another version");
    try emptyDir(dir);
}

fn rs6a() !void {
    rplan.cuts = &.{1000};
    rplan.unsized = true;
    const r = try rclient(h.vnull());
    const dir = tmpdir();
    var seen: Seen = .{};
    _ = try okOf(saveR(r.e, join(dir, "r.bin"), h.vnull(), seen.ctrl()));
    try check(eql(readFile(join(dir, "r.bin")), version(1)), "the file is not version 1");
    try eqStr(gets.items[1].range, "bytes=1000-", "range");
    const last = seen.last() orelse return fail("no progress", .{});
    try eqNum(last.total, @as(?u64, SIZE), "total");
}

fn rs6b() !void {
    rplan.cuts = &.{1000};
    rplan.unsized = true;
    rplan.short_range = 100;
    rplan.nodigest = true;
    const r = try rclient(h.vnull());
    const dir = tmpdir();
    try expectCode(saveR(r.e, join(dir, "r.bin"), h.vnull(), .{}), "binary_truncated", "a short range");
    try emptyDir(dir);
}

fn rs6c() !void {
    rplan.cuts = &.{1000};
    rplan.unsized = true;
    rplan.star_short = 2000;
    rplan.nodigest = true;
    const r = try rclient(h.vnull());
    const dir = tmpdir();
    _ = try okOf(saveR(r.e, join(dir, "r.bin"), h.vnull(), .{}));
    try check(eql(readFile(join(dir, "r.bin")), version(1)), "the file is not version 1");
    try eqNum(gets.items.len, 3, "requests");
    try eqStr(gets.items[1].range, "bytes=1000-", "range");
    try eqStr(gets.items[2].range, fmt("bytes={d}-{d}", .{ SIZE - 2000, SIZE - 1 }), "range");
}

fn rs7() !void {
    rplan.cuts = &.{1000};
    rplan.weak = true;
    const r = try rclient(h.vnull());
    const dir = tmpdir();
    _ = try errOf(saveR(r.e, join(dir, "r.bin"), keepPartial(), .{}));
    try eqNum(gets.items.len, 1, "requests");
    try emptyDir(dir);
    try check(try tokenOf(r.e) == null, "a token was kept");
}

fn rs8() !void {
    rplan.cuts = &.{ 100, 100, 100, 100 };
    const r = try rclient(opt("attempts", h.vnum(3)));
    const dir = tmpdir();
    _ = try errOf(saveR(r.e, join(dir, "r.bin"), h.vnull(), .{}));
    try eqNum(gets.items.len, 3, "requests");
    try emptyDir(dir);
}

fn rs9() !void {
    rplan.cuts = &.{33333};
    const r = try rclient(h.vnull());
    _ = try okOf(saveR(r.e, join(tmpdir(), "r.bin"), h.vnull(), .{}));
    const info = r.e.xinfo.?(r.e.ptr, hr.?.slot) orelse return fail("no info", .{});
    const d = info.digest orelse return fail("no digest", .{});
    try eqStr(d.algorithm, "sha-256", "algorithm");
    try check(d.verified, "not verified");
}

fn rs10() !void {
    rplan.cuts = &.{5000};
    const dir = tmpdir();
    const path = join(dir, "r.bin");
    const first = try rclient(opt("attempts", h.vnum(1)));
    _ = try errOf(saveR(first.e, path, keepPartial(), .{}));
    // The caller's copy, on the testing allocator: freed, or the suite fails.
    var token = switch (first.e.xtoken.?(first.e.ptr, hr.?.slot, std.testing.allocator)) {
        .err => |x| return fail("token(): {s}", .{x.msg}),
        .ok => |t| t orelse return fail("no token", .{}),
    };
    defer token.deinit(std.testing.allocator);
    try eqNum(token.offset, 5000, "offset");
    try eqNum(token.size, @as(u64, SIZE), "size");
    try eqStr(token.etag, "\"r1\"", "etag");
    const text = try token.toJson(std.testing.allocator);
    defer std.testing.allocator.free(text);
    try check(std.mem.indexOf(u8, text, dir) == null, "the token names a path");
    var back = switch (control.ResumeToken.fromJson(std.testing.allocator, text)) {
        .err => |x| return fail("fromJson: {s}", .{x.msg}),
        .ok => |t| t,
    };
    defer back.deinit(std.testing.allocator);
    try eqStr(back.part, token.part, "the token read back");
    var parts: usize = 0;
    for (listing(dir)) |name| {
        if (std.mem.endsWith(u8, name, ".part")) parts += 1;
    }
    try eqNum(parts, 1, "partials");

    const other = try rclient(h.vnull());
    var bad = [_]control.ResumeToken{ token, token, token, token };
    bad[0].slot = "other";
    bad[1].offset = 4000;
    bad[2].etag = "W/\"r1\"";
    bad[3].part = "../x.part";
    for (bad) |b| try expectCode(other.e.xsaveResume.?(other.e.ptr, hr.?.slot, path, &b, h.vnull(), .{}), "binary_resume_invalid", "a token that does not fit");
    try eqNum(gets.items.len, 1, "requests");
    _ = try okOf(other.e.xsaveResume.?(other.e.ptr, hr.?.slot, path, &back, h.vnull(), .{}));
    try check(eql(readFile(path), version(1)), "the file is not version 1");
    try eqStr(gets.items[1].range, "bytes=5000-69999", "range");
    try eqStr(gets.items[1].if_range, "\"r1\"", "if-range");
    try noPartials(dir);
}

fn rs11() !void {
    rplan.cuts = &.{1000};
    const r = try rclient(h.vnull());
    const rs = try okOf(r.e.xstream.?(r.e.ptr, hr.?.slot, h.vnull(), .{}));
    var buf: [65536]u8 = undefined;
    const failed = while (true) {
        switch (rs.read(&buf)) {
            .err => break true,
            .n => |n| if (0 == n) break false,
        }
    };
    try check(failed, "the cut stream ended whole");
    try eqNum(gets.items.len, 1, "requests");
}

fn rsOff() !void {
    rplan.cuts = &.{1000};
    const r = try rclient(h.vnull());
    const dir = tmpdir();
    _ = try errOf(saveR(r.e, join(dir, "r.bin"), keepPartial(), .{}));
    try eqNum(gets.items.len, 1, "requests");
    try emptyDir(dir);
    const token: control.ResumeToken = .{};
    const x = try errOf(r.e.xsaveResume.?(r.e.ptr, hr.?.slot, join(dir, "r.bin"), &token, h.vnull(), .{}));
    try eqStr(x.code, "binary_feature_inactive", x.msg);
    try check(std.mem.indexOf(u8, x.msg, "resume plugin") != null, x.msg);
}

// The same loop against the test feature's store and its simulated faults.
fn offlineResume(net: Value, opts: Value) *sdk.SDK {
    const s = hr.?;
    const seed = h.jo(&.{ .{ "data", h.vstr(version(3)) }, .{ "type", h.vstr(hmedia) }, .{ "digest", h.vstr(sha("sha-256", version(3))) } });
    const key = if (0 == s.slot.len) "$body" else s.slot;
    const testopts = h.jo(&.{
        .{ "entity", h.jo(&.{.{ s.entity, h.jo(&.{.{ "p1", params(s.point) }}) }}) },
        .{ "binary", h.jo(&.{.{ s.entity, h.jo(&.{.{ "p1", h.jo(&.{.{ key, seed }}) }}) }}) },
        .{ "net", net },
    });
    const binary = h.jo(&.{.{ "active", h.vbool(true) }});
    merge(binary, opts);
    return sdk.test_sdk(testopts, fh.at_path(h.jo(&.{.{ "feature", h.jo(&.{.{ "binary", binary }}) }})));
}

fn bodyFault(kind: []const u8, fields: Value) Value {
    return h.jo(&.{.{ "body", h.jo(&.{.{ kind, fields }}) }});
}

fn ro1() !void {
    const e = try ent(offlineResume(bodyFault("cut", h.jo(&.{ .{ "after", h.vnum(12345) }, .{ "times", h.vnum(2) } })), h.vnull()), hr.?);
    const path = join(tmpdir(), "r.bin");
    _ = try okOf(saveR(e, path, h.vnull(), .{}));
    try check(eql(readFile(path), version(3)), "the file is not the seed");
    if (has("digest")) {
        const info = e.xinfo.?(e.ptr, hr.?.slot) orelse return fail("no info", .{});
        try check(info.digest != null and info.digest.?.verified, "the digest was not verified");
    }
}

fn ro2() !void {
    const e = try ent(offlineResume(bodyFault("corrupt", h.jo(&.{.{ "at", h.vnum(777) }})), h.vnull()), hr.?);
    const dir = tmpdir();
    try expectCode(saveR(e, join(dir, "r.bin"), keepPartial(), .{}), "binary_digest_mismatch", "a corrupt byte");
    try emptyDir(dir);
}

var slept: std.ArrayList(i64) = .empty;

fn recordSleep(_: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
    slept.append(A(), h.to_int(arg)) catch {};
    return h.vnull();
}

var sleep_anchor: u8 = 0;

fn ro3() !void {
    slept.clearRetainingCapacity();
    const net = bodyFault("stall", h.jo(&.{ .{ "after", h.vnum(100) }, .{ "ms", h.vnum(5) } }));
    h.setp(net, "sleep", h.callable(@ptrCast(&sleep_anchor), recordSleep));
    const e = try ent(offlineResume(net, h.vnull()), hr.?);
    const path = join(tmpdir(), "r.bin");
    _ = try okOf(saveR(e, path, h.vnull(), .{}));
    try check(eql(readFile(path), version(3)), "the file is not the seed");
    try eqNum(slept.items.len, 1, "sleeps");
    try eqNum(slept.items[0], 5, "slept");
}

test "binary: resume" {
    const found = slots();
    if (nothing(found)) return noSlot();
    if (0 == found.read.items.len) return lacking("resume", NO_READ);
    defer cleanup();
    hr = if (0 < found.read.items.len) found.read.items[0] else null;
    if (hr) |r| hmedia = h.get_str(h.getp(r.point, "response"), "media") orelse "application/octet-stream";

    var all: std.ArrayList(HCase) = .empty;
    const add = struct {
        fn f(o: *std.ArrayList(HCase), name: []const u8, run_: *const fn () anyerror!void) void {
            o.append(A(), .{ .name = name, .run = run_ }) catch {};
        }
    }.f;
    if (hr != null and has("fs") and has("resume")) {
        add(&all, "a cut body is asked again from where it stopped, If-Range on its validator", rs1);
        add(&all, "three cuts at different offsets still make one whole file", rs2);
        add(&all, "a server that ignores the range restarts the file from zero, and says so", rs3);
        add(&all, "a file that changes between attempts is never joined: it restarts whole", rs4);
        add(&all, "with restart: false a changed file fails binary_changed, and leaves nothing", rs5);
        add(&all, "a server that answers a resume with another version is refused", rs6);
        add(&all, "a cut body of no declared length takes its length from the resume", rs6a);
        add(&all, "a resume of no declared length that stops short of the file is refused", rs6b);
        add(&all, "a resume of unknown total is held to its own range, and asked again", rs6c);
        add(&all, "a weak validator means no resume: one request, and the failure is final", rs7);
        add(&all, "the attempts option bounds the loop", rs8);
        if (has("digest")) add(&all, "the digest is verified over the whole resumed file", rs9);
        add(&all, "a kept partial resumes in another client from its token", rs10);
        if (has("stream")) add(&all, "stream() is not resumed: a cut stream fails once", rs11);
        add(&all, "offline: a cut in the store's answer is resumed to the whole file", ro1);
        if (has("digest")) add(&all, "offline: a corrupt byte fails the digest, and nothing is kept", ro2);
        add(&all, "offline: a stall shorter than the idle limit is waited through", ro3);
    } else if (hr != null and has("fs")) {
        add(&all, "without the resume plugin a cut save fails once, and a token is refused", rsOff);
    }
    if (hr != null and has("fs")) try check(0 < all.items.len, "no resume case was built");
    if (hr == null or !has("fs")) return;

    var failed: usize = 0;
    for (all.items) |c| {
        gets.clearRetainingCapacity();
        rplan = .{};
        c.run() catch |e| {
            failed += 1;
            std.debug.print("binary: FAILED {s}: {s}\n", .{ c.name, @errorName(e) });
            continue;
        };
        std.debug.print("binary: ok {s}\n", .{c.name});
    }
    std.debug.print("binary: resume ran {d} case(s), {d} failed\n", .{ all.items.len, failed });
    try std.testing.expectEqual(@as(usize, 0), failed);
}

// A resume from a token, and inside one save, against scripted answers: a
// file of KSIZE bytes whose strong validator is "k1".
const KSIZE: usize = 20000;

fn kfull() []const u8 {
    const out = A().alloc(u8, KSIZE) catch unreachable;
    for (out, 0..) |*b, i| b.* = @truncate(i * 11 + 17);
    return out;
}

const Over = struct { name: []const u8, value: ?[]const u8 };

fn overridden(base: []const [2][]const u8, over: []const Over) Value {
    const out = hdrs(withType(base));
    for (over) |o| {
        if (o.value) |v| {
            h.setp(out, o.name, h.vstr(v));
        } else {
            _ = out.object.fetchOrderedRemove(o.name);
        }
    }
    return out;
}

// A 200 broken at `at` bytes.
fn kcut(at: usize, over: []const Over) Value {
    const out = answer(200, "OK", overridden(&.{ .{ "etag", "\"k1\"" }, .{ "content-length", fmt("{d}", .{KSIZE}) } }, over));
    h.setp(out, "stream", chunks(kfull()[0..at], at));
    return out;
}

// A 206 for the rest of the file from `first`, each header overridable or
// left out, with the body given or the rest of the file.
fn krest(first: usize, over: []const Over, body: ?[]const u8) Value {
    const out = answer(206, "Partial Content", overridden(&.{
        .{ "etag", "\"k1\"" },
        .{ "content-range", fmt("bytes {d}-{d}/{d}", .{ first, KSIZE - 1, KSIZE }) },
        .{ "content-length", fmt("{d}", .{KSIZE - first}) },
    }, over));
    h.setp(out, "stream", chunks(body orelse kfull()[first..], null));
    return out;
}

// The answers a script gives, by the number of the call.
var kreply: *const fn (n: usize, def: Value) Value = undefined;

fn kdispatch(self: *Script, _: []const u8, def: Value) Value {
    return kreply(self.calls(), def);
}

fn kscript(reply: *const fn (n: usize, def: Value) Value) *Script {
    kreply = reply;
    return scriptWith(kdispatch);
}

const Kept = struct {
    dir: []const u8,
    file: []const u8,
    err: *Err,
    token: control.ResumeToken,
    part: []const u8,

    fn bytes(self: Kept) []const u8 {
        return readFile(self.part);
    }
};

fn cut5000(_: usize, _: Value) Value {
    return kcut(5000, &.{});
}

// A save broken at 5000 bytes that kept its partial.
fn keptPartial() !Kept {
    const dir = tmpdir();
    const file_ = join(dir, "k.bin");
    const e = try readEnt(kscript(cut5000).fetch(), opt("attempts", h.vnum(1)));
    const x = try errOf(e.xsave.?(e.ptr, hr.?.slot, file_, keepPartial(), .{}));
    const token = (try tokenOf(e)) orelse return fail("no token was kept", .{});
    return .{ .dir = dir, .file = file_, .err = x, .token = token, .part = join(dir, token.part) };
}

fn exists(path: []const u8) bool {
    _ = Dir.cwd().statFile(h.IO(), path, .{ .follow_symlinks = false }) catch return false;
    return true;
}

var kover: []const Over = &.{};
var kbody: ?[]const u8 = null;
var kfirst: usize = 5000;

fn restOver(_: usize, _: Value) Value {
    return krest(kfirst, kover, kbody);
}

fn resumeWith(k: Kept, reply: *const fn (n: usize, def: Value) Value, opts: Value) !struct { r: ents.Same, s: *Script, e: ents.CodecEntity } {
    const s = kscript(reply);
    const e = try readEnt(s.fetch(), opts);
    return .{ .r = e.xsaveResume.?(e.ptr, hr.?.slot, k.file, &k.token, h.vnull(), .{}), .s = s, .e = e };
}

fn hH24() !void {
    const k = try keptPartial();
    try eqStr(k.err.code, "binary_truncated", k.err.msg);
    const before = k.bytes();
    const Other = struct { name: []const u8, first: usize, over: []const Over };
    const others = [_]Other{
        .{ .name = "no etag", .first = 5000, .over = &.{.{ .name = "etag", .value = null }} },
        .{ .name = "a weak etag", .first = 5000, .over = &.{.{ .name = "etag", .value = "W/\"k1\"" }} },
        .{ .name = "another etag", .first = 5000, .over = &.{.{ .name = "etag", .value = "\"k2\"" }} },
        .{ .name = "another first byte", .first = 4000, .over = &.{} },
        .{ .name = "another total", .first = 5000, .over = &.{.{ .name = "content-range", .value = "bytes 5000-19999/30000" }} },
        .{ .name = "no total", .first = 5000, .over = &.{.{ .name = "content-range", .value = "bytes 5000-19999/*" }} },
    };
    for (others) |o| {
        kfirst = o.first;
        kover = o.over;
        kbody = null;
        const got = try resumeWith(k, restOver, h.vnull());
        try expectCode(got.r, "binary_resume_invalid", o.name);
        try check(eql(k.bytes(), before), o.name);
        try check(!exists(k.file), o.name);
    }
    kfirst = 5000;
    kover = &.{};
    const whole = struct {
        fn f(_: usize, _: Value) Value {
            const out = answer(200, "OK", hdrs(withType(&.{ .{ "etag", "\"k2\"" }, .{ "content-length", fmt("{d}", .{KSIZE}) } })));
            h.setp(out, "stream", chunks(kfull(), null));
            return out;
        }
    }.f;
    try expectCode((try resumeWith(k, whole, opt("restart", h.vbool(false)))).r, "binary_changed", "a whole answer under restart: false");
    try check(eql(k.bytes(), before), "the partial changed");

    var elsewhere = k.token;
    const pairs = A().alloc(control.MatchPair, k.token.match.len + 1) catch unreachable;
    @memcpy(pairs[0..k.token.match.len], k.token.match);
    pairs[k.token.match.len] = .{ .key = "other", .value = "p2" };
    elsewhere.match = pairs;
    const s = kscript(restOver);
    const e = try readEnt(s.fetch(), h.vnull());
    try expectCode(e.xsaveResume.?(e.ptr, hr.?.slot, k.file, &elsewhere, h.vnull(), .{}), "binary_resume_invalid", "another record");
    try eqNum(s.calls(), 0, "requests");

    kover = &.{.{ .name = "content-digest", .value = sha("sha-256", kfull()[5000..]) }};
    const got = try resumeWith(k, restOver, h.vnull());
    _ = try okOf(got.r);
    try check(eql(readFile(k.file), kfull()), "the file is not whole");
    const info = got.e.xinfo.?(got.e.ptr, hr.?.slot);
    try check(info == null or info.?.digest == null or !info.?.digest.?.verified, "a digest of the part verified the file");
    try noPartials(k.dir);
    kover = &.{};
}

fn cutThenRest6000(n: usize, _: Value) Value {
    return if (1 == n) kcut(5000, &.{}) else krest(6000, &.{}, null);
}

fn hH24Final() !void {
    const k = try keptPartial();
    var more: std.ArrayList(u8) = .empty;
    more.appendSlice(A(), kfull()[5000..]) catch {};
    more.appendNTimes(A(), 0, 100) catch {};
    kfirst = 5000;
    kover = &.{};
    kbody = more.items;
    const got = try resumeWith(k, restOver, h.vnull());
    kbody = null;
    try expectCode(got.r, "binary_truncated", "more than declared");
    try eqNum(got.s.calls(), 1, "requests");
    try check(!exists(k.file), "the destination was written");
    const dir = tmpdir();
    const s = kscript(cutThenRest6000);
    const e = try readEnt(s.fetch(), h.vnull());
    try expectCode(e.xsave.?(e.ptr, hr.?.slot, join(dir, "g.bin"), h.vnull(), .{}), "binary_truncated", "another first byte");
    try eqNum(s.calls(), 2, "requests");
    try emptyDir(dir);
}

fn cutThenOver(n: usize, _: Value) Value {
    return if (1 == n) kcut(5000, &.{}) else krest(5000, kover, null);
}

fn hH40() !void {
    const Wrong = struct { name: []const u8, over: []const Over };
    const wrongs = [_]Wrong{
        .{ .name = "another media type", .over = &.{.{ .name = "content-type", .value = "text/html" }} },
        .{ .name = "a coded answer", .over = &.{.{ .name = "content-encoding", .value = "gzip" }} },
    };
    for (wrongs) |w| {
        kover = w.over;
        const dir = tmpdir();
        const path = join(dir, "g.bin");
        const s = kscript(cutThenOver);
        const e = try readEnt(s.fetch(), h.vnull());
        const x = try errOf(e.xsave.?(e.ptr, hr.?.slot, path, keepPartial(), .{}));
        try eqStr(x.code, "binary_type_unexpected", w.name);
        try eqNum(s.calls(), 2, w.name);
        try check(!exists(path), w.name);
        const token = x.@"resume" orelse return fail("{s}: no token on the error", .{w.name});
        try check(eql(readFile(join(dir, token.part)), kfull()[0..5000]), "the continuation was written");

        const bare = tmpdir();
        const t = kscript(cutThenOver);
        const e2 = try readEnt(t.fetch(), h.vnull());
        try expectCode(e2.xsave.?(e2.ptr, hr.?.slot, join(bare, "g.bin"), h.vnull(), .{}), "binary_type_unexpected", w.name);
        try emptyDir(bare);

        const k = try keptPartial();
        const before = k.bytes();
        kfirst = 5000;
        kbody = null;
        try expectCode((try resumeWith(k, restOver, h.vnull())).r, "binary_type_unexpected", w.name);
        try check(eql(k.bytes(), before), w.name);
        try check(!exists(k.file), w.name);
    }
    kover = &.{};
}

fn hH41() !void {
    const wrong = sha("sha-256", "another file");
    const part256 = sha("sha-256", kfull()[5000..]);
    kfirst = 5000;
    kbody = null;

    kover = &.{.{ .name = "content-digest", .value = wrong }};
    var k = try keptPartial();
    try expectCode((try resumeWith(k, restOver, h.vnull())).r, "binary_digest_mismatch", "a wrong digest of the part passed");
    try check(!exists(k.file), "a wrong digest of the part");

    kover = &.{.{ .name = "content-digest", .value = part256 }};
    k = try keptPartial();
    var before = k.bytes();
    try expectCode((try resumeWith(k, restOver, opt("digest", h.jo(&.{.{ "required", h.vbool(true) }})))).r, "binary_digest_required", "a digest of the part stood for the file");
    try check(!exists(k.file), "required");
    try check(eql(k.bytes(), before), "required: the partial changed");

    k = try keptPartial();
    var got = try resumeWith(k, restOver, h.vnull());
    _ = try okOf(got.r);
    const info = got.e.xinfo.?(got.e.ptr, hr.?.slot);
    try check(info == null or info.?.digest == null or !info.?.digest.?.verified, "a digest of the part verified the file");

    for ([_][]const u8{ "sha-256", "sha-512" }) |alg| {
        kover = &.{.{ .name = "repr-digest", .value = sha(alg, kfull()) }};
        k = try keptPartial();
        got = try resumeWith(k, restOver, opt("digest", h.jo(&.{.{ "required", h.vbool(true) }})));
        _ = try okOf(got.r);
        try check(eql(readFile(k.file), kfull()), alg);
        const d = (got.e.xinfo.?(got.e.ptr, hr.?.slot) orelse return fail("no info", .{})).digest orelse return fail("no digest", .{});
        try eqStr(d.algorithm, alg, alg);
        try check(d.verified and d.reason == null, alg);
    }

    kover = &.{.{ .name = "repr-digest", .value = wrong }};
    k = try keptPartial();
    before = k.bytes();
    try expectCode((try resumeWith(k, restOver, h.vnull())).r, "binary_digest_mismatch", "a wrong digest of the file");
    try check(!exists(k.file), "a wrong digest of the file");

    kover = &.{.{ .name = "content-digest", .value = wrong }};
    const dir = tmpdir();
    const s = kscript(cutThenOver);
    const e = try readEnt(s.fetch(), h.vnull());
    try expectCode(e.xsave.?(e.ptr, hr.?.slot, join(dir, "g.bin"), h.vnull(), .{}), "binary_digest_mismatch", "a continuation's wrong digest passed");
    try emptyDir(dir);

    kover = &.{.{ .name = "content-digest", .value = part256 }};
    const t = kscript(struct {
        fn f(n: usize, _: Value) Value {
            return if (1 == n) kcut(5000, &.{.{ .name = "repr-digest", .value = sha("sha-256", kfull()) }}) else krest(5000, kover, null);
        }
    }.f);
    const e2 = try readEnt(t.fetch(), h.vnull());
    _ = try okOf(e2.xsave.?(e2.ptr, hr.?.slot, join(dir, "g.bin"), h.vnull(), .{}));
    try check(eql(readFile(join(dir, "g.bin")), kfull()), "the file is not whole");
    const d = (e2.xinfo.?(e2.ptr, hr.?.slot) orelse return fail("no info", .{})).digest orelse return fail("no digest", .{});
    try check(d.verified, "the whole file's digest was not verified");
    kover = &.{};
}

fn realpath(path: []const u8) []const u8 {
    return Dir.cwd().realPathFileAlloc(h.IO(), path, A()) catch path;
}

// A link the platform really made, or null where it made none.
fn symlinked(target: []const u8, at: []const u8) bool {
    Dir.cwd().symLink(h.IO(), realpath(target), at, .{}) catch return false;
    const st = Dir.cwd().statFile(h.IO(), at, .{ .follow_symlinks = false }) catch return false;
    return st.kind == .sym_link;
}

fn kresume(k: Kept, file_: []const u8, token: *const control.ResumeToken) ![]const u8 {
    kfirst = 5000;
    kover = &.{};
    kbody = null;
    const s = kscript(restOver);
    const e = try readEnt(s.fetch(), h.vnull());
    const x = try errOf(e.xsaveResume.?(e.ptr, hr.?.slot, file_, token, h.vnull(), .{}));
    try eqNum(s.calls(), 0, "requests");
    _ = k;
    return x.code;
}

fn hH25() !void {
    const io = h.IO();
    const cwd = Dir.cwd();
    const k = try keptPartial();
    try check(0 < k.token.sha256.len, "the token binds no content");
    const before = k.bytes();
    const victim = join(tmpdir(), "victim.bin");
    writeFile(victim, before);
    const away = fmt("{s}.away", .{k.part});
    cwd.rename(k.part, cwd, away, io) catch return fail("no rename", .{});
    if (symlinked(victim, k.part)) {
        try eqStr(try kresume(k, k.file, &k.token), "binary_resume_invalid", "a link");
        try check(eql(readFile(victim), before), "the victim changed");
        cwd.deleteFile(io, k.part) catch {};
    } else {
        std.debug.print("binary: H25: no link is made here, its link half is not run\n", .{});
    }
    cwd.rename(away, cwd, k.part, io) catch return fail("no rename back", .{});

    const hard = fmt("{s}.hard", .{victim});
    if (cwd.hardLink(k.part, cwd, hard, io, .{})) {
        try eqStr(try kresume(k, k.file, &k.token), "binary_resume_invalid", "a second link");
        cwd.deleteFile(io, hard) catch {};
    } else |_| {
        std.debug.print("binary: H25: no hard link is made here, its half is not run\n", .{});
    }

    const other = A().dupe(u8, before) catch unreachable;
    other[100] ^= 0xff;
    writeFile(k.part, other);
    try eqStr(try kresume(k, k.file, &k.token), "binary_resume_invalid", "other content");
    try check(eql(k.bytes(), other), "other content: the partial changed");
    writeFile(k.part, before);

    try eqStr(try kresume(k, join(k.dir, "z.bin"), &k.token), "binary_resume_invalid", "another destination");
    try eqStr(try kresume(k, join(k.dir, "k"), &k.token), "binary_resume_invalid", "a destination it prefixes");
    var bare = k.token;
    bare.sha256 = "";
    try eqStr(try kresume(k, k.file, &bare), "binary_resume_invalid", "no hash");
    try check(eql(k.bytes(), before), "the partial changed");
    try check(!exists(k.file), "the destination was written");
}

// The first report renames the partial away and puts a link to a victim in
// its place.
const Swap = struct {
    part: []const u8,
    victim: []const u8,
    swapped: bool = false,
    linked: bool = false,

    fn call(p: *anyopaque, _: control.Progress) void {
        const self: *Swap = @ptrCast(@alignCast(p));
        if (self.swapped) return;
        self.swapped = true;
        Dir.cwd().rename(self.part, Dir.cwd(), fmt("{s}.away", .{self.part}), h.IO()) catch return;
        self.linked = symlinked(self.victim, self.part);
    }
};

fn hH25Swap() !void {
    const k = try keptPartial();
    const victim = join(tmpdir(), "victim.bin");
    writeFile(victim, "VICTIM");
    var swap: Swap = .{ .part = k.part, .victim = victim };
    kfirst = 5000;
    kover = &.{};
    kbody = null;
    const s = kscript(restOver);
    const e = try readEnt(s.fetch(), h.vnull());
    const r = e.xsaveResume.?(e.ptr, hr.?.slot, k.file, &k.token, h.vnull(), .{ .progress = .{ .ptr = @ptrCast(&swap), .call = Swap.call } });
    try check(swap.swapped, "no progress was reported");
    if (!swap.linked) {
        std.debug.print("binary: H25: no link is made here, the swap is not run\n", .{});
        return;
    }
    try expectCode(r, "binary_resume_invalid", "a swapped partial");
    try check(eql(readFile(victim), "VICTIM"), "the victim changed");
    try check(!exists(k.file), "the destination was written");
}

fn h26Reply(n: usize, def: Value) Value {
    if (1 == n) return kcut(7000, &.{});
    if (headerOf(h.getp(def, "headers"), "range") != null) return krest(7000, &.{}, null);
    const out = answer(200, "OK", hdrs(withType(&.{ .{ "etag", "\"k1\"" }, .{ "content-length", fmt("{d}", .{KSIZE}) } })));
    h.setp(out, "stream", chunks(kfull(), null));
    return out;
}

fn sameToken(a: control.ResumeToken, b: control.ResumeToken) bool {
    if (a.match.len != b.match.len) return false;
    for (a.match, b.match) |x, y| {
        if (!eql(x.key, y.key) or !eql(x.value, y.value)) return false;
    }
    return eql(a.entity, b.entity) and eql(a.slot, b.slot) and eql(a.part, b.part) and a.offset == b.offset and
        a.size == b.size and eql(a.etag, b.etag) and eql(a.sha256, b.sha256);
}

fn hH26() !void {
    const dir = tmpdir();
    const e = try readEnt(kscript(h26Reply).fetch(), opt("attempts", h.vnum(1)));
    const x = try errOf(e.xsave.?(e.ptr, hr.?.slot, join(dir, "a.bin"), keepPartial(), .{}));
    const token = x.@"resume" orelse return fail("no token on the error", .{});
    try eqNum(token.offset, 7000, "offset");
    try check(std.mem.indexOf(u8, x.to_json(), dir) == null, "the error names a path");
    const raw = (try tokenOf(e)) orelse return fail("no token kept", .{});
    // The error masks a credential that the token's match holds.
    var unmasked = token;
    unmasked.match = raw.match;
    try check(sameToken(raw, unmasked), "token() is not the error's");
    _ = try okOf(e.xsave.?(e.ptr, hr.?.slot, join(dir, "b.bin"), h.vnull(), .{}));
    try check(sameToken((try tokenOf(e)) orelse return fail("the token was dropped", .{}), raw), "another save dropped the token");
    _ = try okOf(e.xsaveResume.?(e.ptr, hr.?.slot, join(dir, "a.bin"), &token, h.vnull(), .{}));
    try check(eql(readFile(join(dir, "a.bin")), kfull()), "the file is not whole");
    try check((try tokenOf(e)) == null, "the token outlived its partial");
    const names = listing(dir);
    try eqNum(names.len, 2, "files");
    try eqStr(names[0], "a.bin", "files");
    try eqStr(names[1], "b.bin", "files");
}

// The token an error carries masks a link that its match holds.
fn linkedMatch() !void {
    const dir = tmpdir();
    const file_ = join(dir, "a.bin");
    const cl = via(kscript(h26Reply).fetch(), opt("attempts", h.vnum(1)), h.vnull());
    const config = copied(cl.get_root_ctx().config);
    const entities = copied(h.getp(config, "entity"));
    const entity = copied(h.getp(entities, hr.?.entity));
    h.setp(entity, "links", h.ja(&.{h.vstr("at")}));
    h.setp(entities, hr.?.entity, entity);
    h.setp(config, "entity", entities);
    cl.get_root_ctx().config = config;

    const e = ents.entity(cl, hr.?.entity) orelse return error.NoEntity;
    const held = heldBy(hr.?);
    h.setp(held, "at", h.vstr("https://files.test/a?sig=1"));
    e.set(e.ptr, held);
    const x = try errOf(e.xsave.?(e.ptr, hr.?.slot, file_, keepPartial(), .{}));
    const token = x.@"resume" orelse return fail("no token on the error", .{});
    const at = for (token.match) |pair| {
        if (eql(pair.key, "at")) break pair.value;
    } else "";
    try eqStr(at, "[redacted]", "the link in the token's match");
    _ = try okOf(e.xsaveResume.?(e.ptr, hr.?.slot, file_, &token, h.vnull(), .{}));
    try check(eql(readFile(file_), kfull()), "the resumed file differs");
}

// H44: the fs plugin's file calls are faulted through its seam.
var filled: usize = 0;
var cutbacks: usize = 0;

// A disk that fills: the first write passes, the second writes half of what
// it is given, and every one after fails.
fn filling(handle: std.Io.File, bytes: []const u8, at: u64) anyerror!usize {
    filled += 1;
    if (2 < filled) return error.NoSpaceLeft;
    return handle.writePositional(h.IO(), &.{if (2 == filled) bytes[0 .. bytes.len / 2] else bytes}, at);
}

fn stuck(_: std.Io.File, _: u64) anyerror!void {
    cutbacks += 1;
    return error.InputOutput;
}

fn partCount(dir: []const u8) usize {
    var n: usize = 0;
    for (listing(dir)) |name| {
        if (std.mem.endsWith(u8, name, ".part")) n += 1;
    }
    return n;
}

// The whole file, with a strong validator, a quarter at a time.
fn quarters(_: usize, _: Value) Value {
    const out = answer(200, "OK", overridden(&.{ .{ "etag", "\"k1\"" }, .{ "content-length", fmt("{d}", .{KSIZE}) } }, &.{}));
    return letAnswer(out, kfull(), null, 0);
}

fn hH44Rolled() !void {
    const dir = tmpdir();
    const file_ = join(dir, "w.bin");
    let_given.clearRetainingCapacity();
    const s = kscript(quarters);
    const e = try readEnt(s.fetch(), h.vnull());
    filled = 0;
    bf.file_write = filling;
    const r = e.xsave.?(e.ptr, hr.?.slot, file_, keepPartial(), .{});
    bf.file_write = null;
    const x = try errOf(r);
    try eqStr(x.code, "binary_path_refused", x.msg);
    try eqNum(s.calls(), 1, "requests");
    const token = x.@"resume" orelse return fail("the error carries no token", .{});
    try check(0 < token.offset, "the error carries no token");
    const st = Dir.cwd().statFile(h.IO(), join(dir, token.part), .{ .follow_symlinks = false }) catch
        return fail("the token's partial is gone", .{});
    if (st.size != token.offset) return fail("the partial holds {d} bytes, its token {d}", .{ st.size, token.offset });
    kfirst = @intCast(token.offset);
    kover = &.{};
    kbody = null;
    const again = try readEnt(kscript(restOver).fetch(), h.vnull());
    _ = try okOf(again.xsaveResume.?(again.ptr, hr.?.slot, file_, &token, h.vnull(), .{}));
    try check(eql(readFile(file_), kfull()), "the file is not the source");
    try check(0 == partCount(dir), "a partial is left beside the destination");
}

fn hH44NotKept() !void {
    const dir = tmpdir();
    const file_ = join(dir, "w.bin");
    let_given.clearRetainingCapacity();
    const e = try readEnt(kscript(quarters).fetch(), h.vnull());
    filled = 0;
    cutbacks = 0;
    bf.file_write = filling;
    bf.file_truncate = stuck;
    const r = e.xsave.?(e.ptr, hr.?.slot, file_, keepPartial(), .{});
    bf.file_write = null;
    bf.file_truncate = null;
    const x = try errOf(r);
    try eqStr(x.code, "binary_path_refused", x.msg);
    if (x.@"resume") |t| return fail("the error carries a token from {d}", .{t.offset});
    try check((try tokenOf(e)) == null, "the client holds a token for the slot");
    try check(0 == partCount(dir), "a partial is left beside the destination");
    try check(!exists(file_), "the destination was written");
    try check(0 < cutbacks, "the partial was never cut back");
}

fn h44Restart(n: usize, _: Value) Value {
    if (1 == n) return kcut(5000, &.{});
    const out = answer(200, "OK", overridden(&.{ .{ "etag", "\"k2\"" }, .{ "content-length", fmt("{d}", .{KSIZE}) } }, &.{}));
    return letAnswer(out, kfull(), null, 0);
}

fn hH44Restart() !void {
    const dir = tmpdir();
    let_given.clearRetainingCapacity();
    const s = kscript(h44Restart);
    const e = try readEnt(s.fetch(), h.vnull());
    bf.file_truncate = stuck;
    const r = e.xsave.?(e.ptr, hr.?.slot, join(dir, "g.bin"), keepPartial(), .{});
    bf.file_truncate = null;
    const x = try errOf(r);
    try eqStr(x.code, "binary_path_refused", x.msg);
    try eqNum(s.calls(), 2, "requests");
    const released = if (1 == let_given.items.len) let_given.items[0].cancels else 0;
    if (1 != released) return fail("the restart's answer was let go {d} time(s)", .{released});
    try check(0 == partCount(dir), "a partial is left beside the destination");
    try check((try tokenOf(e)) == null, "the client holds a token for the slot");
}

// Every answer the loop leaves behind is let go once: a cut one before the
// rest is asked for, a refused continuation as it fails, an aborted one
// where the cancel stopped it.
const LET_HEAD: usize = 5000;

// An answer's body in pieces of LET_HEAD bytes that counts each cancel: a
// read past `fail_at` fails, and the pull after the first piece waits
// `stall_ms` before it answers.
const Let = struct {
    data: []const u8,
    fail_at: ?usize = null,
    stall_ms: i64 = 0,
    at: usize = 0,
    cancels: usize = 0,

    fn next(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Let = @ptrCast(@alignCast(p));
        if (self.fail_at) |f| {
            if (f <= self.at) return h.vnull();
        }
        if (0 < self.stall_ms and 0 < self.at) {
            sleepMs(self.stall_ms);
            self.stall_ms = 0;
        }
        const end = @min(self.data.len, self.at + LET_HEAD, self.fail_at orelse self.data.len);
        const chunk = self.data[self.at..end];
        self.at = end;
        return h.vstr(chunk);
    }

    fn cancel(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Let = @ptrCast(@alignCast(p));
        self.cancels += 1;
        return h.vnull();
    }
};

var let_given: std.ArrayList(*Let) = .empty;
var let_seen: std.ArrayList(usize) = .empty;
// 0: a cut body continued twice; 1: the rest refused; 2: aborted; 3: a
// stall; 4: a body that ends short.
var let_way: usize = 0;

fn letAnswer(out: Value, data: []const u8, fail_at: ?usize, stall_ms: i64) Value {
    const l = A().create(Let) catch unreachable;
    l.* = .{ .data = data, .fail_at = fail_at, .stall_ms = stall_ms };
    let_given.append(A(), l) catch {};
    h.setp(out, "stream", h.callable(@ptrCast(l), Let.next));
    h.setp(out, "cancel", h.callable(@ptrCast(l), Let.cancel));
    return out;
}

fn letReply(n: usize, _: Value) Value {
    const full = kfull();
    if (1 == n) {
        const out = answer(200, "OK", overridden(&.{ .{ "etag", "\"k1\"" }, .{ "content-length", fmt("{d}", .{KSIZE}) } }, &.{}));
        return switch (let_way) {
            0, 1 => letAnswer(out, full, LET_HEAD, 0),
            3 => letAnswer(out, full, null, 800),
            4 => letAnswer(out, full[0..LET_HEAD], null, 0),
            else => letAnswer(out, full, null, 0),
        };
    }
    let_seen.append(A(), let_given.items[let_given.items.len - 1].cancels) catch {};
    if (1 == let_way) return letAnswer(krest(LET_HEAD + 1, &.{}, null), full[LET_HEAD + 1 ..], null, 0);
    if (0 == let_way and 2 == n) return letAnswer(krest(LET_HEAD, &.{}, null), full[LET_HEAD..], LET_HEAD, 0);
    const first = if (0 == let_way) 2 * LET_HEAD else LET_HEAD;
    return letAnswer(krest(first, &.{}, null), full[first..], null, 0);
}

fn letScript(way: usize) *Script {
    let_way = way;
    let_given.clearRetainingCapacity();
    let_seen.clearRetainingCapacity();
    return kscript(letReply);
}

fn letList(nums: []const usize) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (nums, 0..) |n, i| {
        if (0 < i) out.appendSlice(A(), ", ") catch {};
        out.appendSlice(A(), fmt("{d}", .{n})) catch {};
    }
    return out.items;
}

fn letReleased() []const u8 {
    var counts: std.ArrayList(usize) = .empty;
    for (let_given.items) |l| counts.append(A(), l.cancels) catch {};
    return letList(counts.items);
}

fn letEach(n: usize) bool {
    if (let_given.items.len != n) return false;
    for (let_given.items) |l| {
        if (1 != l.cancels) return false;
    }
    return true;
}

fn letSeen(want: []const usize) bool {
    return std.mem.eql(usize, let_seen.items, want);
}

fn letProblem(problems: *std.ArrayList(u8), good: bool, what: []const u8) void {
    if (good) return;
    if (0 < problems.items.len) problems.appendSlice(A(), "; ") catch {};
    problems.appendSlice(A(), what) catch {};
}

fn hLetGo() !void {
    const dir = tmpdir();
    const full = kfull();
    var problems: std.ArrayList(u8) = .empty;

    const cut = try readEnt(letScript(0).fetch(), h.vnull());
    _ = try okOf(cut.xsave.?(cut.ptr, hr.?.slot, join(dir, "r0.bin"), h.vnull(), .{}));
    try check(eql(readFile(join(dir, "r0.bin")), full), "the file is not the whole");
    letProblem(&problems, letSeen(&.{ 1, 1 }), fmt("cut: released before each ask [{s}]", .{letList(let_seen.items)}));
    letProblem(&problems, letEach(3), fmt("cut: released {s}", .{letReleased()}));

    const refused = try readEnt(letScript(1).fetch(), h.vnull());
    try expectCode(refused.xsave.?(refused.ptr, hr.?.slot, join(dir, "r1.bin"), h.vnull(), .{}), "binary_truncated", "refused");
    letProblem(&problems, letEach(2), fmt("refused: released {s}", .{letReleased()}));

    var flag = std.atomic.Value(bool).init(false);
    var stop: Seen = .{ .cancel = &flag };
    const aborted = try readEnt(letScript(2).fetch(), h.vnull());
    try expectCode(aborted.xsave.?(aborted.ptr, hr.?.slot, join(dir, "r2.bin"), h.vnull(), stop.ctrl()), "request_aborted", "aborted");
    letProblem(&problems, letEach(1), fmt("aborted: released {s}", .{letReleased()}));

    const stalled = try readEnt(letScript(3).fetch(), opt("idle", h.vnum(200)));
    _ = try okOf(stalled.xsave.?(stalled.ptr, hr.?.slot, join(dir, "r3.bin"), h.vnull(), .{}));
    try check(eql(readFile(join(dir, "r3.bin")), full), "the stalled file is not the whole");
    letProblem(&problems, letSeen(&.{1}) and letEach(2), fmt("stall: at ask [{s}], released {s}", .{ letList(let_seen.items), letReleased() }));

    const short = try readEnt(letScript(4).fetch(), h.vnull());
    _ = try okOf(short.xsave.?(short.ptr, hr.?.slot, join(dir, "r4.bin"), h.vnull(), .{}));
    try check(eql(readFile(join(dir, "r4.bin")), full), "the short file is not the whole");
    letProblem(&problems, letSeen(&.{1}) and letEach(2), fmt("short: at ask [{s}], released {s}", .{ letList(let_seen.items), letReleased() }));

    try check(0 == problems.items.len, problems.items);
}

// H23's second half: a body closed early is asked again from where it
// stopped, and completes.
const EARLY_CUT: usize = 9000;
var early_asked: std.ArrayList(?usize) = .empty;

fn earlyReply(_: *Script, url: []const u8, def: Value) Value {
    const whole = file(url);
    const range = headerOf(h.getp(def, "headers"), "range");
    early_asked.append(A(), if (range) |r| (if (rangeStart(r)) |a| a.first else null) else null) catch {};
    const headers = hdrs(withType(&.{ .{ "etag", "\"t1\"" }, .{ "accept-ranges", "bytes" } }));
    if (range) |r| {
        if (rangeStart(r)) |a| {
            h.setp(headers, "content-range", h.vstr(fmt("bytes {d}-{d}/{d}", .{ a.first, SIZE - 1, SIZE })));
            h.setp(headers, "content-length", h.vstr(fmt("{d}", .{SIZE - a.first})));
            const out = answer(206, "Partial Content", headers);
            h.setp(out, "stream", chunks(whole[a.first..], null));
            return out;
        }
    }
    h.setp(headers, "content-length", h.vstr(fmt("{d}", .{SIZE})));
    const out = answer(200, "OK", headers);
    h.setp(out, "stream", chunks(whole[0..EARLY_CUT], EARLY_CUT));
    return out;
}

fn tH23Resume() !void {
    early_asked.clearRetainingCapacity();
    const s = scriptWith(earlyReply);
    const e = try readEnt(s.fetch(), h.vnull());
    const path = join(tmpdir(), "resumed.bin");
    _ = try okOf(e.xsave.?(e.ptr, hr.?.slot, path, h.vnull(), .{}));
    try eqNum(early_asked.items.len, 2, "requests");
    try check(early_asked.items[0] == null, "the first request asked a range");
    const second = early_asked.items[1] orelse return fail("the second request asked no range", .{});
    try check(0 < second and second <= EARLY_CUT, "the second request did not ask from where the body stopped");
    try eqStr(sha("sha-256", readFile(path)), sha("sha-256", file(s.urls.items[0])), "the file");
}

// H38: a simulated body fault touches a transfer and nothing else, such as
// the entity's own load where it has one.
fn tH38() !void {
    const s = hnamed.?;
    const seed = A().alloc(u8, STORE) catch unreachable;
    for (seed, 0..) |*b, i| b.* = @truncate(i * 5 + 3);
    const beside = recordLoad(s.entity);
    const held = params(s.point);
    merge(held, params(beside));
    const testopts = h.jo(&.{
        .{ "entity", h.jo(&.{.{ s.entity, h.jo(&.{.{ "p1", held }}) }}) },
        .{ "binary", h.jo(&.{.{ s.entity, h.jo(&.{.{ "p1", h.jo(&.{.{ s.slot, h.vstr(seed) }}) }}) }}) },
        .{ "net", h.jo(&.{.{ "body", h.jo(&.{ .{ "cut", h.jo(&.{.{ "after", h.vnum(10) }}) }, .{ "corrupt", h.jo(&.{.{ "at", h.vnum(2) }}) } }) }}) },
    });
    const cl = sdk.test_sdk(testopts, fh.at_path(h.jo(&.{.{ "feature", h.jo(&.{.{ "binary", h.jo(&.{.{ "active", h.vbool(true) }}) }}) }})));
    if (beside != .null) {
        const record = try ent(cl, s);
        _ = try okOf(record.op(record.ptr, "load", params(beside), h.vnull(), .{}));
    }
    const e = try ent(cl, s);
    try expectCode(e.xbytes.?(e.ptr, s.slot, h.vnull(), .{}), "binary_truncated", "the slot's first read");
    try check(eql(try okOf(e.xbytes.?(e.ptr, s.slot, h.vnull(), .{})), seed), "the next read is not whole");
}

// Each call through a slot's handle takes the query, header and cookie
// arguments of its endpoint from the entity's match. The fetch is scripted:
// it keeps what each request carried of them.
const KINDS = [_][]const u8{ "query", "header", "cookie" };

// Headers that state a transfer's length, range or condition.
const TRANSFER_HEADERS = [_][]const u8{ "accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range" };

// Others that a transfer, or a feature that is on, sends by itself.
const SET_HEADERS = [_][]const u8{
    "accept",          "content-digest", "content-type", "cookie",
    "idempotency-key", "repr-digest",    "traceparent",  "user-agent",
    "x-client-id",     "x-request-id",   "x-span-id",    "x-trace-id",
};

const ARG_FILE = "FILE-" ++ "z" ** 995;

const Arg = struct {
    kind: []const u8,
    name: []const u8,
    wire: []const u8,
    value: Value,
    needed: bool,

    fn same(self: Arg, other: Arg) bool {
        return eql(self.kind, other.kind) and eql(self.name, other.name) and eql(self.wire, other.wire);
    }

    fn with(self: Arg, value: Value) Arg {
        return .{ .kind = self.kind, .name = self.name, .wire = self.wire, .value = value, .needed = self.needed };
    }
};

fn among(names: []const []const u8, name: []const u8) bool {
    for (names) |one| {
        if (eql(one, name)) return true;
    }
    return false;
}

fn entityPoints(ename: []const u8, opname: []const u8) []const Value {
    return items(h.getpath(&.{ "entity", ename, "op", opname, "points" }, sdk.make_config()));
}

fn actionOf(point: Value) []const u8 {
    return h.get_str(h.getp(point, "select"), "$action") orelse "";
}

// The entity's own load, null where it has none.
fn recordLoad(ename: []const u8) Value {
    for (entityPoints(ename, "load")) |point| {
        if (0 == actionOf(point).len and !isTrue(h.getp(h.getp(point, "response"), "binary"))) return point;
    }
    return h.vnull();
}

fn declaredOf(point: Value, kind: []const u8) []const Value {
    return items(h.getpath(&.{ "args", kind }, point));
}

fn everyArg(point: Value) []const Value {
    var out: std.ArrayList(Value) = .empty;
    for ([_][]const u8{ "params", "query", "header", "cookie" }) |kind| {
        out.appendSlice(A(), declaredOf(point, kind)) catch {};
    }
    return out.items;
}

fn nameOf(arg: Value) []const u8 {
    return h.get_str(arg, "name") orelse "";
}

fn wireOf(arg: Value) []const u8 {
    const orig = h.get_str(arg, "orig") orelse "";
    return if (0 < orig.len) orig else nameOf(arg);
}

fn countNamed(point: Value, name: []const u8) usize {
    var n: usize = 0;
    for (everyArg(point)) |arg| {
        if (eql(nameOf(arg), name)) n += 1;
    }
    return n;
}

// Whether a header is one of those, or one the client sends by itself.
fn isSet(name: []const u8) bool {
    if (among(&TRANSFER_HEADERS, name) or among(&SET_HEADERS, name)) return true;
    for (keys(h.getpath(&.{ "options", "headers" }, sdk.make_config()))) |one| {
        if (eql(cased("header", one), name)) return true;
    }
    return false;
}

// What a slot's entity holds: what the endpoint requires, less each transfer header, and
// less any other header sent by itself where the endpoint is its operation's only one.
fn heldBy(slot: Slot) Value {
    const out = params(slot.point);
    const lone = 1 == entityPoints(slot.entity, slot.op).len;
    for (declaredOf(slot.point, "header")) |arg| {
        const wire = cased("header", wireOf(arg));
        const own = if (lone) isSet(wire) else among(&TRANSFER_HEADERS, wire);
        if (own) h.del_prop(out, h.vstr(nameOf(arg)));
    }
    return out;
}

fn existOf(point: Value) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (items(h.getpath(&.{ "select", "exist" }, point))) |one| {
        if (one == .string) out.append(A(), one.string) catch {};
    }
    return out.items;
}

// A value of its own for the nth argument, where its type is a plain one.
fn plainValue(arg: Value, n: usize) ?Value {
    const ty = std.mem.trim(u8, h.get_str(arg, "type") orelse "", "`$");
    if (eql(ty, "STRING") or eql(ty, "ANY")) return h.vstr(fmt("a{d}", .{n}));
    if (eql(ty, "INTEGER") or eql(ty, "NUMBER")) return h.vnum(@intCast(10 + n));
    if (eql(ty, "BOOLEAN")) return h.vbool(true);
    return null;
}

// The arguments an endpoint takes outside its path that hold one plain value,
// each by a name no other one has.
fn slotArgs(point: Value) []const Arg {
    var out: std.ArrayList(Arg) = .empty;
    for (KINDS) |kind| {
        for (declaredOf(point, kind)) |arg| {
            const name = nameOf(arg);
            const wire = wireOf(arg);
            const value = plainValue(arg, out.items.len) orelse continue;
            if (1 != countNamed(point, name) or (eql(kind, "header") and isSet(cased(kind, wire)))) continue;
            const needed = among(existOf(point), name);
            out.append(A(), .{ .kind = kind, .name = name, .wire = wire, .value = value, .needed = needed }) catch {};
        }
    }
    return out.items;
}

// The arguments, those of these kinds each with another value.
fn changedArgs(args: []const Arg, kinds: []const []const u8) []const Arg {
    var out: std.ArrayList(Arg) = .empty;
    for (args) |arg| {
        const other: Value = switch (arg.value) {
            .integer => |n| h.vnum(n + 100),
            .string => |s| h.vstr(fmt("{s}x", .{s})),
            else => arg.value,
        };
        out.append(A(), if (among(kinds, arg.kind)) arg.with(other) else arg) catch {};
    }
    return out.items;
}

// A copy of a map with each of these arguments under its name.
fn naming(from: Value, args: []const Arg) Value {
    const out = h.omap();
    merge(out, from);
    for (args) |arg| h.setp(out, arg.name, arg.value);
    return out;
}

fn cased(kind: []const u8, name: []const u8) []const u8 {
    if (!eql(kind, "header")) return name;
    return std.ascii.allocLowerString(A(), name) catch name;
}

fn decoded(text: []const u8) []const u8 {
    return std.Uri.percentDecodeInPlace(A().dupe(u8, text) catch return text);
}

fn lined(lines: [][]const u8) []const u8 {
    std.mem.sort([]const u8, lines, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return std.mem.join(A(), ", ", lines) catch "";
}

const Carried = struct {
    args: []const Arg,
    lines: std.ArrayList([]const u8) = .empty,

    fn note(self: *Carried, kind: []const u8, given: []const u8, value: []const u8) void {
        const name = cased(kind, given);
        for (self.args) |arg| {
            if (eql(name, cased(kind, arg.name)) or eql(name, cased(kind, arg.wire))) {
                if (eql(kind, "header") and isSet(name)) return;
                self.lines.append(A(), fmt("{s} {s}={s}", .{ kind, name, value })) catch {};
                return;
            }
        }
    }

    fn pairs(self: *Carried, kind: []const u8, text: []const u8, sep: u8) void {
        var parts = std.mem.tokenizeScalar(u8, text, sep);
        while (parts.next()) |part| {
            const pair = std.mem.trim(u8, part, " ");
            const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
            self.note(kind, decoded(pair[0..eq]), decoded(pair[eq + 1 ..]));
        }
    }
};

// What a request carries under any name of these arguments, and what it is to.
fn carriedArgs(url: []const u8, def: Value, args: []const Arg) []const u8 {
    var out: Carried = .{ .args = args };
    const headers = h.getp(def, "headers");
    for (keys(headers)) |name| {
        if (headerOf(headers, name)) |value| out.note("header", name, value);
    }
    const query = std.mem.indexOfScalar(u8, url, '?') orelse url.len;
    out.pairs("query", std.mem.trimStart(u8, url[query..], "?"), '&');
    out.pairs("cookie", headerOf(headers, "cookie") orelse "", ';');
    return lined(out.lines.items);
}

fn expectedArgs(args: []const Arg) []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (args) |arg| {
        out.append(A(), fmt("{s} {s}={s}", .{ arg.kind, cased(arg.kind, arg.wire), h.scalar_str(arg.value) })) catch {};
    }
    return lined(out.items);
}

// A slot's file, whole or the range asked for, or a record.
fn argReply(self: *Script, _: []const u8, def: Value) Value {
    const slot = self.slot orelse return json(200, "OK", null, "{\"id\":\"p1\"}");
    const asked = rangeStart(headerOf(h.getp(def, "headers"), "range") orelse "");
    const first = if (asked) |a| a.first else 0;
    const last = if (asked) |a| a.last orelse ARG_FILE.len - 1 else ARG_FILE.len - 1;
    const part = ARG_FILE[first .. last + 1];
    const headers = hdrs(&.{
        .{ "content-type", h.get_str(h.getp(slot.point, "response"), "media") orelse "application/octet-stream" },
        .{ "content-length", fmt("{d}", .{part.len}) },
        .{ "etag", ETAG },
    });
    if (asked != null) h.setp(headers, "content-range", h.vstr(fmt("bytes {d}-{d}/{d}", .{ first, last, ARG_FILE.len })));
    var cut: ?usize = null;
    if (0 < self.cuts.len) {
        cut = self.cuts[0];
        self.cuts = self.cuts[1..];
    }
    const out = answer(if (asked == null) 200 else 206, "x", headers);
    h.setp(out, "stream", chunks(part, cut));
    return out;
}

// A slot, with the arguments its endpoint takes outside its path.
const Argued = struct {
    slot: Slot,
    args: []const Arg,

    fn reads(self: Argued) bool {
        return eql(self.slot.op, "load");
    }

    fn needed(self: Argued) []const Arg {
        var out: std.ArrayList(Arg) = .empty;
        for (self.args) |arg| {
            if (arg.needed) out.append(A(), arg) catch {};
        }
        return out.items;
    }

    fn header(self: Argued) ?Arg {
        for (self.args) |arg| {
            if (eql("header", arg.kind)) return arg;
        }
        return null;
    }

    // The client's params are strings and numbers.
    fn defaulted(self: Argued) []const Arg {
        var out: std.ArrayList(Arg) = .empty;
        for (self.args) |arg| {
            if (eql("query", arg.kind) and arg.value != .bool) out.append(A(), arg) catch {};
        }
        return out.items;
    }

    // Those sent under a name that no argument has.
    fn renamed(self: Argued) []const Arg {
        var out: std.ArrayList(Arg) = .empty;
        for (self.args) |arg| {
            if (0 == countNamed(self.slot.point, arg.wire)) out.append(A(), arg) catch {};
        }
        return out.items;
    }

    // What that load takes too, and does not require.
    fn shared(self: Argued) []const Arg {
        const point = recordLoad(self.slot.entity);
        var out: std.ArrayList(Arg) = .empty;
        for (self.args) |arg| {
            if (among(existOf(point), arg.name)) continue;
            for (declaredOf(point, arg.kind)) |one| {
                if (eql(arg.name, h.get_str(one, "name") orelse "")) out.append(A(), arg) catch {};
            }
        }
        return out.items;
    }

    fn matching(self: Argued, given: []const Arg) Value {
        return naming(heldBy(self.slot), given);
    }

    fn without(self: Argued, gone: []const Arg) Value {
        const out = self.matching(self.args);
        for (gone) |arg| h.del_prop(out, h.vstr(arg.name));
        return out;
    }

    // What every call gives, each a value of its type where that is a plain one.
    fn plainly(self: Argued) ?Value {
        const out = heldBy(self.slot);
        for (everyArg(self.slot.point)) |arg| {
            const name = nameOf(arg);
            if (h.getp(out, name) != .null) h.setp(out, name, plainValue(arg, 0) orelse return null);
        }
        return out;
    }
};

const ArgOptions = struct {
    opts: Value = .{ .null = {} },
    defaults: Value = .{ .null = {} },
    feature: Value = .{ .null = {} },
    cuts: []const usize = &.{},
    record: bool = false,
};

// A slot's handle on an entity that holds a match alone, and the requests it
// sent. A read is cut short at each of `cuts` in turn, or answered by a
// `record`.
const ArgCall = struct {
    at: Argued,
    s: *Script,
    e: ents.CodecEntity,

    fn make(at: Argued, held: Value, given: ArgOptions) !ArgCall {
        const s = scriptWith(argReply);
        if (at.reads() and !given.record) s.slot = at.slot;
        s.cuts = given.cuts;
        const binary = h.jo(&.{.{ "active", h.vbool(true) }});
        merge(binary, given.opts);
        const features = h.jo(&.{.{ "binary", binary }});
        merge(features, given.feature);
        const sdkopts = h.jo(&.{.{ "feature", features }});
        if (given.defaults == .object) h.setp(sdkopts, "params", given.defaults);
        const e = ents.entity(via(s.fetch(), h.vnull(), sdkopts), at.slot.entity) orelse return error.NoEntity;
        _ = e.matchv(e.ptr, held);
        return .{ .at = at, .s = s, .e = e };
    }

    fn refusal(self: ArgCall, ctrl: Value) ?*Err {
        const name = self.at.slot.slot;
        if (self.at.reads()) {
            return switch (self.e.xbytes.?(self.e.ptr, name, h.vnull(), .{ .ctrl = ctrl })) {
                .err => |x| x,
                .ok => null,
            };
        }
        return switch (self.e.xput.?(self.e.ptr, name, sdk.BinarySource.bytes(ARG_FILE, null, null), h.vnull(), .{ .ctrl = ctrl })) {
            .err => |x| x,
            .ok => null,
        };
    }

    fn send(self: ArgCall, ctrl: Value) !void {
        if (self.refusal(ctrl)) |x| return fail("{s}: {s}", .{ x.code, x.msg });
    }

    fn carried(self: ArgCall, want: []const []const Arg) !void {
        try eqNum(self.s.calls(), want.len, "requests");
        for (want, self.s.urls.items, self.s.defs.items) |args, url, def| {
            try eqStr(carriedArgs(url, def, self.at.args), expectedArgs(args), "a request carried");
        }
    }

    fn saved(self: ArgCall, path: []const u8, token: ?*const control.ResumeToken) !void {
        const name = self.at.slot.slot;
        const got = if (token) |t|
            self.e.xsaveResume.?(self.e.ptr, name, path, t, h.vnull(), .{})
        else
            self.e.xsave.?(self.e.ptr, name, path, h.vnull(), .{});
        _ = try okOf(got);
        try check(eql(readFile(path), ARG_FILE), "the saved file differs");
        try Dir.cwd().deleteFile(h.IO(), path);
    }
};

fn argEach(at: Argued) !void {
    const call = try ArgCall.make(at, at.matching(at.args), .{});
    try call.send(h.vnull());
    var want: std.ArrayList([]const Arg) = .empty;
    want.append(A(), at.args) catch {};
    if (at.reads()) {
        _ = try okOf(call.e.xbytes.?(call.e.ptr, at.slot.slot, span(0, 5), .{}));
        want.append(A(), at.args) catch {};
        if (has("stream")) {
            const rs = try okOf(call.e.xstream.?(call.e.ptr, at.slot.slot, h.vnull(), .{}));
            var buf: [2048]u8 = undefined;
            while (true) {
                switch (rs.read(&buf)) {
                    .err => |x| return fail("{s}: {s}", .{ x.code, x.msg }),
                    .n => |n| if (0 == n) break,
                }
            }
            want.append(A(), at.args) catch {};
        }
    }
    try call.carried(want.items);
}

fn argLeftOut(at: Argued) !void {
    const call = try ArgCall.make(at, at.matching(at.needed()), .{});
    try call.send(h.vnull());
    try call.carried(&.{at.needed()});
}

fn argWire(at: Argued) !void {
    const held = at.without(at.renamed());
    for (at.renamed()) |arg| h.setp(held, arg.wire, arg.value);
    const call = try ArgCall.make(at, held, .{});
    try call.send(h.vnull());
    try call.carried(&.{at.args});
}

fn argKept(at: Argued) !void {
    const others = changedArgs(at.args, &KINDS);
    const call = try ArgCall.make(at, at.matching(at.args), .{});
    try call.send(h.vnull());
    try call.send(h.vnull());
    try eqStr(h.stringify(call.e.matchv(call.e.ptr, null)), h.stringify(at.matching(at.args)), "the match");
    _ = call.e.matchv(call.e.ptr, at.matching(others));
    try call.send(h.vnull());
    try call.carried(&.{ at.args, at.args, others });
}

fn argOwnHeader(at: Argued) !void {
    const header = at.header() orelse return fail("no header argument", .{});
    const call = try ArgCall.make(at, at.matching(at.args), .{});
    try call.send(h.jo(&.{.{ "headers", h.jo(&.{.{ header.wire, h.vstr("own") }}) }}));
    var want: std.ArrayList(Arg) = .empty;
    for (at.args) |arg| want.append(A(), if (arg.same(header)) arg.with(h.vstr("own")) else arg) catch {};
    try call.carried(&.{want.items});
}

fn argParams(at: Argued) !void {
    const defaults = naming(h.omap(), changedArgs(at.defaulted(), &KINDS));
    const call = try ArgCall.make(at, at.matching(at.args), .{ .defaults = defaults });
    try call.send(h.vnull());
    _ = call.e.matchv(call.e.ptr, at.without(at.defaulted()));
    try call.send(h.vnull());
    try call.carried(&.{ at.args, changedArgs(at.args, &.{"query"}) });
}

fn argMissing(at: Argued) !void {
    const needed = at.needed();
    const call = try ArgCall.make(at, at.without(needed[needed.len - 1 ..]), .{});
    const x = call.refusal(h.vnull()) orelse return fail("not refused", .{});
    try eqStr(x.code, "point_no_match", x.msg);
    try call.carried(&.{});
}

fn argLoad(at: Argued) !void {
    const loaded: Argued = .{ .slot = at.slot, .args = at.shared() };
    const call = try ArgCall.make(loaded, at.matching(at.args), .{ .record = true });
    for ([_][]const Arg{ &.{}, at.shared() }) |given| {
        _ = try okOf(call.e.op(call.e.ptr, "load", naming(params(recordLoad(at.slot.entity)), given), h.vnull(), .{}));
    }
    try call.carried(&.{ &.{}, at.shared() });
}

fn argValidate(at: Argued) !void {
    const held = naming(at.plainly() orelse return fail("a value is not a plain one", .{}), at.args);
    for ([_]bool{ false, true }) |strict| {
        const on = h.jo(&.{ .{ "active", h.vbool(true) }, .{ "strict", h.vbool(strict) } });
        const call = try ArgCall.make(at, held, .{ .feature = h.jo(&.{.{ "validate", on }}) });
        try call.send(h.vnull());
        try call.carried(&.{at.args});
    }
}

fn argResumed(at: Argued) !void {
    const path = join(tmpdir(), "args.bin");
    const whole = try ArgCall.make(at, at.matching(at.args), .{ .cuts = &.{400} });
    try whole.saved(path, null);
    try whole.carried(&.{ at.args, at.args });

    const first = try ArgCall.make(at, at.matching(at.args), .{ .opts = opt("attempts", h.vnum(1)), .cuts = &.{400} });
    const x = try errOf(first.e.xsave.?(first.e.ptr, at.slot.slot, path, keepPartial(), .{}));
    const token = x.@"resume" orelse return fail("no token on the error: {s}", .{x.msg});
    const next = try ArgCall.make(at, at.matching(at.args), .{});
    try next.saved(path, &token);
    try next.carried(&.{at.args});
}

const ArgCase = struct { name: []const u8, at: Argued, run: *const fn (at: Argued) anyerror!void };

fn argumentCases(out: *std.ArrayList(ArgCase), slot: Slot) void {
    const at: Argued = .{ .slot = slot, .args = slotArgs(slot.point) };
    const points = entityPoints(slot.entity, slot.op);
    var own: usize = 0;
    for (points) |point| {
        if (eql(actionOf(point), slot.slot)) own += 1;
    }
    if (0 == at.args.len or 1 != own) return;

    const named = if (0 == slot.slot.len) "(unnamed)" else slot.slot;
    const Rows = struct { when: bool, name: []const u8, run: *const fn (at: Argued) anyerror!void };
    for ([_]Rows{
        .{ .when = true, .name = "each argument the match holds is sent once, by its own name", .run = argEach },
        .{ .when = true, .name = "an argument the match leaves out is not sent", .run = argLeftOut },
        .{ .when = 0 < at.renamed().len, .name = "the match may hold an argument by the name it is sent under", .run = argWire },
        .{ .when = true, .name = "a call leaves the match as it was, and the next one sends what it then holds", .run = argKept },
        .{ .when = at.header() != null, .name = "a header the call passes itself is sent instead", .run = argOwnHeader },
        .{ .when = 0 < at.defaulted().len, .name = "the match comes before the client's params, which give what it lacks", .run = argParams },
        // An operation's only endpoint is taken whatever the match lacks.
        .{ .when = 0 < at.needed().len and 0 < slot.slot.len and 1 < points.len, .name = "a required argument the match lacks stops the call before a request", .run = argMissing },
        .{ .when = 0 < at.shared().len, .name = "the entity's own load takes them from its call alone", .run = argLoad },
        .{ .when = fh.fh_has_feature("validate") and at.plainly() != null, .name = "validate passes what the match holds, strict or not", .run = argValidate },
        .{ .when = at.reads() and has("fs") and has("resume"), .name = "a save that is resumed sends them on each request, from a kept token too", .run = argResumed },
    }) |row| {
        if (!row.when) continue;
        const name = fmt("{s}.{s}:{s}: {s}", .{ slot.entity, slot.op, named, row.name });
        out.append(A(), .{ .name = name, .at = at, .run = row.run }) catch {};
    }
}

test "binary: a handle's call takes its arguments from the match" {
    const found = slots();
    if (nothing(found)) return noSlot();
    defer cleanup();
    var all: std.ArrayList(ArgCase) = .empty;
    for (found.read.items) |s| argumentCases(&all, s);
    for (found.write.items) |s| argumentCases(&all, s);
    if (0 == all.items.len) return lacking("arguments", "this SDK declares no binary slot that takes an argument outside its path");
    var failed: usize = 0;
    for (all.items) |c| {
        c.run(c.at) catch |e| {
            failed += 1;
            std.debug.print("binary: FAILED {s}: {s}\n", .{ c.name, @errorName(e) });
            continue;
        };
        std.debug.print("binary: ok {s}\n", .{c.name});
    }
    std.debug.print("binary: arguments ran {d} case(s), {d} failed\n", .{ all.items.len, failed });
    try std.testing.expectEqual(@as(usize, 0), failed);
}

// Upload sessions, in both dialects, for each session entity this SDK has.
// This target ships no transport: the session listener is a system.fetch in
// one thread that answers one call at a time, and keeps each session's
// offset, its bytes and the fault a case planned in this suite's own memory,
// so a case's plan is read as its request arrives, before a byte is answered.
// A connection dropped mid-append is a fetch that fails after it consumed
// part of the request body: the stream contract has no error slot, so a
// broken body is a failed read.
const SESSION_SIZE: usize = 5000;
const ELSEWHERE = "http://elsewhere.local";
const SESSION_SIGNED = "q8Zt4LmW2xYb";

const SessionRef = struct { entity: []const u8, dialect: []const u8, path: []const u8 };

fn sessionContent(seed: usize) []const u8 {
    const out = A().alloc(u8, SESSION_SIZE) catch unreachable;
    for (out, 0..) |*b, i| b.* = @truncate(i * 13 + seed);
    return out;
}

// The session entities, by the driver the generated table gives them.
fn sessionsFound() []const SessionRef {
    var out: std.ArrayList(SessionRef) = .empty;
    const entmap = h.getp(sdk.make_config(), "entity");
    for (keys(entmap)) |ename| {
        const e = ents.entity(plain(), ename) orelse continue;
        const ops = e.session orelse continue;
        const create = items(h.getp(h.getp(h.getp(h.getp(entmap, ename), "op"), "create"), "points"));
        if (0 == create.len) continue;
        out.append(A(), .{ .entity = ename, .dialect = ops.dialect, .path = urlOf(create[0]) }) catch {};
    }
    return out.items;
}

fn pluginOf(ref: SessionRef) []const u8 {
    return if (eql(ref.dialect, "tus")) "session-tus" else "session-rufh";
}

fn num(n: usize) []const u8 {
    return fmt("{d}", .{n});
}

fn cat(a: []const [2][]const u8, b: []const [2][]const u8) []const [2][]const u8 {
    var out: std.ArrayList([2][]const u8) = .empty;
    out.appendSlice(A(), a) catch {};
    out.appendSlice(A(), b) catch {};
    return out.items;
}

fn ietfDone(dialect: []const u8, done: bool) []const [2][]const u8 {
    if (!eql(dialect, "ietf")) return &.{};
    return if (done) &.{.{ "upload-complete", "?1" }} else &.{.{ "upload-complete", "?0" }};
}

fn sanswer(dialect: []const u8, status: i64, extra: []const [2][]const u8, body: ?Value) Value {
    const headers = hdrs(&.{.{ "content-type", "application/json" }});
    if (eql(dialect, "tus")) h.setp(headers, "tus-resumable", h.vstr("1.0.0"));
    for (extra) |p| h.setp(headers, p[0], h.vstr(p[1]));
    const out = answer(status, "x", headers);
    if (body) |b| {
        h.setp(out, "body", h.vstr(h.jsonify_compact(b)));
        h.setp(out, "json", h.json_thunk(b));
    }
    return out;
}

fn srecord(id: []const u8, size: usize, offset: usize) Value {
    return h.jo(&.{ .{ "id", h.vstr(id) }, .{ "size", h.vnum(@intCast(size)) }, .{ "offset", h.vnum(@intCast(offset)) } });
}

fn lastSeg(url: []const u8) []const u8 {
    return url[(std.mem.lastIndexOfScalar(u8, url, '/') orelse 0) + 1 ..];
}

fn sizeIn(body: []const u8) usize {
    const v = std.json.parseFromSliceLeaky(std.json.Value, A(), body, .{}) catch return 0;
    if (v != .object) return 0;
    const n = v.object.get("size") orelse return 0;
    return if (n == .integer and 0 <= n.integer) @intCast(n.integer) else 0;
}

const SKept = struct {
    id: []const u8,
    size: usize,
    bytes: std.ArrayList(u8) = .empty,
    dialect: []const u8,
    location: []const u8,
};

const SPatch = struct { headers: Value, length: usize };

var sfound: []const SessionRef = &.{};
var skept: std.ArrayList(*SKept) = .empty;
var sfault: []const u8 = "";
var spatches: std.ArrayList(SPatch) = .empty;
var sreads: usize = 0;
var sfetch_anchor: u8 = 0;

fn skeptOf(id: []const u8) ?*SKept {
    for (skept.items) |k| {
        if (eql(k.id, id)) return k;
    }
    return null;
}

fn sdialect(url: []const u8) []const u8 {
    for (sfound) |ref| {
        if (std.mem.startsWith(u8, url, ref.path)) return ref.dialect;
    }
    return "";
}

fn sessionFetch(_: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
    const first = h.get_elem(arg, h.vnum(0), h.vnull());
    const url = pathOf(if (first == .string) first.string else "");
    const def = h.get_elem(arg, h.vnum(1), h.vnull());
    const method = h.get_str(def, "method") orelse "GET";
    const headers = h.getp(def, "headers");
    const dialect = sdialect(url);
    const own: []const [2][]const u8 = &.{};

    var body: std.ArrayList(u8) = .empty;
    const given = h.getp(def, "body");
    if (given == .function) {
        while (true) {
            const chunk = h.call_vfn(given, h.vnull());
            if (chunk != .string) return h.jo(&.{.{ "__err__", h.vstr("the upload's body could not be read") }});
            if (0 == chunk.string.len) break;
            body.appendSlice(A(), chunk.string) catch {};
            if (eql(sfault, "drop") and eql(method, "PATCH") and 1000 <= body.items.len) {
                sfault = "";
                if (skeptOf(lastSeg(url))) |k| k.bytes.appendSlice(A(), body.items[0..600]) catch {};
                return h.jo(&.{.{ "__err__", h.vstr("the connection was dropped") }});
            }
        }
    } else if (given == .string) {
        body.appendSlice(A(), given.string) catch {};
    }

    if (eql(method, "POST")) {
        const id = fmt("s{d}", .{skept.items.len});
        const location = if (eql(sfault, "elsewhere"))
            fmt("{s}{s}/{s}?signature={s}", .{ ELSEWHERE, url, id, SESSION_SIGNED })
        else
            fmt("{s}/{s}", .{ url, id });
        const k = A().create(SKept) catch unreachable;
        k.* = .{ .id = id, .size = sizeIn(body.items), .dialect = dialect, .location = location };
        skept.append(A(), k) catch {};
        return sanswer(dialect, 201, &.{.{ "location", location }}, srecord(id, k.size, 0));
    }
    const id = lastSeg(url);
    const k = skeptOf(id) orelse return sanswer(dialect, 404, own, h.jo(&.{.{ "error", h.vstr("gone") }}));
    if (eql(sfault, "expire") or (eql(sfault, "lapse") and eql(method, "PATCH"))) {
        return sanswer(dialect, 404, own, h.jo(&.{.{ "error", h.vstr("gone") }}));
    }
    if (eql(method, "GET")) {
        sreads += 1;
        var extra: std.ArrayList([2][]const u8) = .empty;
        if (eql(k.dialect, "ietf")) extra.append(A(), .{ "upload-offset", num(k.bytes.items.len) }) catch {};
        if (eql(sfault, "limit")) extra.append(A(), .{ "upload-limit", "max-append-size=1024" }) catch {};
        return sanswer(dialect, 200, extra.items, srecord(id, k.size, k.bytes.items.len));
    }
    if (eql(method, "DELETE")) return sanswer(dialect, 204, own, null);

    spatches.append(A(), .{ .headers = headers, .length = body.items.len }) catch {};
    const ty = headerOf(headers, "content-type") orelse "";
    const offset = std.fmt.parseInt(usize, headerOf(headers, "upload-offset") orelse "", 10) catch std.math.maxInt(usize);
    if (eql(k.dialect, "tus") and (!eql(headerOf(headers, "tus-resumable") orelse "", "1.0.0") or
        !eql(ty, "application/offset+octet-stream")))
    {
        return sanswer(dialect, 412, own, null);
    }
    if (eql(k.dialect, "ietf") and (!eql(headerOf(headers, "upload-draft-interop-version") orelse "", "11") or
        !eql(ty, "application/partial-upload")))
    {
        return sanswer(dialect, 400, own, null);
    }
    if (eql(sfault, "advance")) {
        sfault = "";
        k.bytes.appendSlice(A(), body.items[0..@min(100, body.items.len)]) catch {};
    }
    if (offset != k.bytes.items.len) {
        return sanswer(dialect, 409, cat(&.{.{ "upload-offset", num(k.bytes.items.len) }}, ietfDone(k.dialect, false)), null);
    }
    k.bytes.appendSlice(A(), body.items) catch {};
    const complete = k.bytes.items.len == k.size;
    if (eql(k.dialect, "ietf") and complete != eql(headerOf(headers, "upload-complete") orelse "", "?1")) {
        return sanswer(dialect, 400, own, null);
    }
    return sanswer(dialect, 204, cat(&.{.{ "upload-offset", num(k.bytes.items.len) }}, ietfDone(k.dialect, complete)), null);
}

fn sclient(opts: Value) *sdk.SDK {
    return via(h.callable(@ptrCast(&sfetch_anchor), sessionFetch), opts, h.vnull());
}

fn sopts(chunk: ?i64, attempts: ?i64) Value {
    const session = h.omap();
    if (chunk) |c| h.setp(session, "chunk", h.vnum(c));
    if (attempts) |a| h.setp(session, "attempts", h.vnum(a));
    return h.jo(&.{.{ "session", session }});
}

fn sizeOpt(n: usize) Value {
    return h.jo(&.{.{ "size", h.vnum(@intCast(n)) }});
}

fn bytesSrc(data: []const u8) sdk.BinarySource {
    return sdk.BinarySource.bytes(data, null, null);
}

fn sentity(cl: *sdk.SDK, ref: SessionRef) !ents.CodecEntity {
    return ents.entity(cl, ref.entity) orelse error.NoEntity;
}

fn opened(cl: *sdk.SDK, ref: SessionRef, size: usize) !ents.CodecEntity {
    const e = try sentity(cl, ref);
    _ = try okOf(e.op(e.ptr, "create", sizeOpt(size), h.vnull(), .{}));
    return e;
}

fn sendOf(e: ents.CodecEntity, src: sdk.BinarySource, opts: Value, ctrl: Ctrl) ents.Same {
    return e.session.?.send(e.ptr, src, opts, ctrl);
}

fn sent(e: ents.CodecEntity, src: sdk.BinarySource, opts: Value, ctrl: Ctrl) !void {
    try check(try okOf(sendOf(e, src, opts, ctrl)), "send() did not resolve to the entity");
}

fn tokenOfSession(e: ents.CodecEntity, a: std.mem.Allocator) !control.SessionToken {
    return switch (e.session.?.token(e.ptr, a)) {
        .err => |x| fail("token(): {s}", .{x.msg}),
        .ok => |t| t,
    };
}

fn resumed(e: ents.CodecEntity, tok: *const control.SessionToken) ents.Resumed {
    return e.session.?.@"resume"(e.ptr, tok);
}

fn idOf(e: ents.CodecEntity) []const u8 {
    return h.get_str(e.record(e.ptr), "id") orelse "";
}

fn stored(e: ents.CodecEntity) []const u8 {
    const k = skeptOf(idOf(e)) orelse return "";
    return k.bytes.items;
}

fn masked(cl: *sdk.SDK, v: Value) []const u8 {
    return h.jsonify_compact(cl.get_utility().clean(cl.get_root_ctx(), v));
}

fn sha256Of(bytes: []const u8) []const u8 {
    var out: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &out, .{});
    const enc = std.base64.standard.Encoder;
    const text = A().alloc(u8, enc.calcSize(out.len)) catch unreachable;
    return enc.encode(text, &out);
}

// A caller's stream, a reader of its content a step at a time, that says
// whether it was let go.
const CallerStream = struct {
    data: []const u8,
    at: usize = 0,
    step: usize = 500,
    closed: bool = false,

    fn read(p: *anyopaque, buf: []u8) sdk.binary.ReadResult {
        const self: *CallerStream = @ptrCast(@alignCast(p));
        const n = @min(self.step, buf.len, self.data.len - self.at);
        @memcpy(buf[0..n], self.data[self.at .. self.at + n]);
        self.at += n;
        return .{ .n = n };
    }

    fn close(p: *anyopaque) void {
        const self: *CallerStream = @ptrCast(@alignCast(p));
        self.closed = true;
    }

    fn make(data: []const u8, step: usize) *CallerStream {
        const c = A().create(CallerStream) catch unreachable;
        c.* = .{ .data = data, .step = step };
        return c;
    }

    fn reader(self: *CallerStream) sdk.binary.Reader {
        return .{ .ptr = @ptrCast(self), .readFn = read, .closeFn = close };
    }
};

fn streamSrc(cl: *sdk.SDK, data: []const u8, size: ?u64, step: usize) !struct { src: sdk.BinarySource, caller: *CallerStream } {
    const caller = CallerStream.make(data, step);
    return .{ .src = try okOf(cl.Binary().stream(caller.reader(), size, null, null)), .caller = caller };
}

fn ss1(ref: SessionRef) !void {
    const e = try opened(sclient(sopts(1000, null)), ref, SESSION_SIZE);
    var seen: Seen = .{};
    try sent(e, bytesSrc(sessionContent(1)), h.vnull(), seen.ctrl());
    try check(eql(stored(e), sessionContent(1)), "the stored bytes differ");
    try eqNum(spatches.items.len, 5, "appends");
    const last = spatches.items[spatches.items.len - 1].headers;
    if (eql(ref.dialect, "tus")) {
        try eqStr(headerOf(last, "tus-resumable"), "1.0.0", "tus-resumable");
    } else {
        try eqStr(headerOf(last, "upload-complete"), "?1", "the last upload-complete");
        try eqStr(headerOf(spatches.items[0].headers, "upload-complete"), "?0", "the first upload-complete");
    }
    try eqNum((seen.last() orelse return fail("no progress", .{})).count, @as(u64, SESSION_SIZE), "count");
}

fn ss2(ref: SessionRef) !void {
    if (!has("fs")) return;
    const path = join(tmpdir(), "up.bin");
    writeFile(path, sessionContent(2));
    const cl = sclient(sopts(2000, null));
    const e = try opened(cl, ref, SESSION_SIZE);
    sfault = "drop";
    try sent(e, try okOf(cl.Binary().path(path, null, null)), h.vnull(), .{});
    try check(eql(stored(e), sessionContent(2)), "the stored bytes differ");
}

fn ss3(ref: SessionRef) !void {
    if (!has("stream")) return;
    const cl = sclient(sopts(2000, null));
    const e = try opened(cl, ref, SESSION_SIZE);
    sfault = "drop";
    const s = try streamSrc(cl, sessionContent(3), SESSION_SIZE, 500);
    try expectCode(sendOf(e, s.src, h.vnull(), .{}), "binary_source_spent", "a dropped stream");
    try eqNum(sreads, 1, "offset reads");
}

fn ss4(ref: SessionRef) !void {
    const e = try opened(sclient(sopts(1000, null)), ref, SESSION_SIZE);
    sfault = "advance";
    try sent(e, bytesSrc(sessionContent(4)), h.vnull(), .{});
    try check(eql(stored(e), sessionContent(4)), "the stored bytes differ");
    try eqNum(sreads, 2, "offset reads");
}

fn ss5(ref: SessionRef) !void {
    for ([_][]const u8{ "expire", "lapse" }) |lapse| {
        const e = try opened(sclient(h.vnull()), ref, SESSION_SIZE);
        sfault = lapse;
        const x = try errOf(sendOf(e, bytesSrc(sessionContent(5)), h.vnull(), .{}));
        try eqStr(x.code, "binary_session_expired", lapse);
        try eqNum(x.status, 404, lapse);
    }
}

fn ss6(ref: SessionRef) !void {
    const e = try opened(sclient(sopts(2000, 1)), ref, SESSION_SIZE);
    sfault = "drop";
    _ = try errOf(sendOf(e, bytesSrc(sessionContent(6)), h.vnull(), .{}));
    // The caller's copies, on the testing allocator: freed, or the suite fails.
    const ta = std.testing.allocator;
    var tok = try tokenOfSession(e, ta);
    defer tok.deinit(ta);
    const text = try tok.toJson(ta);
    defer ta.free(text);
    try check(std.mem.indexOf(u8, text, "\"binary$\":\"session\"") != null, text);
    var back = switch (control.SessionToken.fromJson(ta, text)) {
        .err => |x| return fail("fromJson: {s}", .{x.msg}),
        .ok => |t| t,
    };
    defer back.deinit(ta);
    try eqStr(back.entity, ref.entity, "entity");
    const again = try sentity(sclient(sopts(2000, null)), ref);
    const next = try okOf(resumed(again, &back));
    try sent(next, bytesSrc(sessionContent(6)), h.vnull(), .{});
    const id = if (0 < back.match.len) back.match[0].value else "";
    try check(eql((skeptOf(id) orelse return fail("no session {s}", .{id})).bytes.items, sessionContent(6)), "the stored bytes differ");
}

fn ss7(ref: SessionRef) !void {
    const e = try sentity(sclient(h.vnull()), ref);
    const texts = [_][]const u8{
        "null",
        fmt("{{\"binary$\":\"session\",\"entity\":\"{s}\",\"dialect\":\"{s}\",\"match\":{{\"id\":{{}}}},\"offset\":0}}", .{ ref.entity, ref.dialect }),
        fmt("{{\"binary$\":\"session\",\"entity\":\"{s}\",\"dialect\":\"{s}\",\"match\":{{}},\"offset\":-1}}", .{ ref.entity, ref.dialect }),
    };
    for (texts) |text| {
        switch (control.SessionToken.fromJson(A(), text)) {
            .ok => |t| try expectCode(resumed(e, &t), "binary_resume_invalid", text),
            .err => |x| try eqStr(x.code, "binary_resume_invalid", text),
        }
    }
    const other: control.SessionToken = .{ .entity = "other", .dialect = ref.dialect };
    try expectCode(resumed(e, &other), "binary_resume_invalid", "another entity");
}

// A client of a session masks its URL in every form that says where it is.
fn masksSession(cl: *sdk.SDK, url: []const u8) !void {
    for ([_][]const u8{ url, url["http://".len..], "signature=" ++ SESSION_SIGNED, SESSION_SIGNED }) |form| {
        try eqStr(cl.get_utility().clean_str(cl.get_root_ctx(), form), "[redacted]", form);
    }
}

fn ss8(ref: SessionRef) !void {
    const cl = sclient(h.vnull());
    sfault = "elsewhere";
    const e = try opened(cl, ref, SESSION_SIZE);
    sfault = "";
    const told = (skeptOf(idOf(e)) orelse return fail("no session", .{})).location;
    try check(std.mem.indexOf(u8, masked(cl, h.jo(&.{.{ "told", h.vstr(told) }})), told) == null, "the create's Location is not a secret");
    try masksSession(cl, told);
    try expectCode(sendOf(e, bytesSrc(sessionContent(7)), h.vnull(), .{}), "binary_redirect_refused", "another origin");
    const tok = try tokenOfSession(e, A());
    try check(std.mem.startsWith(u8, tok.url, ELSEWHERE), tok.url);
    try check(std.mem.indexOf(u8, masked(cl, h.jo(&.{.{ "url", h.vstr(tok.url) }})), tok.url) == null, "the token's url is not a secret");
    try eqStr(tok.url, told, "the token's url");
    const later = sclient(opt("hosts", h.ja(&.{h.vstr("elsewhere.local")})));
    const there = try sentity(later, ref);
    _ = try okOf(resumed(there, &tok));
    try masksSession(later, told);
}

fn ss9(ref: SessionRef) !void {
    const e = try opened(sclient(h.jo(&.{.{ "write", h.vbool(false) }})), ref, SESSION_SIZE);
    spatches.clearRetainingCapacity();
    try expectCode(sendOf(e, bytesSrc(sessionContent(8)), h.vnull(), .{}), "binary_denied", "write: false");
    try eqNum(spatches.items.len, 0, "appends");
}

fn ss10(ref: SessionRef) !void {
    if (!eql(ref.dialect, "ietf")) return;
    const e = try opened(sclient(sopts(4000, null)), ref, SESSION_SIZE);
    sfault = "limit";
    try sent(e, bytesSrc(sessionContent(9)), h.vnull(), .{});
    for (spatches.items) |p| try check(p.length <= 1024, num(p.length));
    try check(eql(stored(e), sessionContent(9)), "the stored bytes differ");
}

fn ss11(ref: SessionRef) !void {
    if (has(pluginOf(ref))) return;
    const e = try opened(sclient(h.vnull()), ref, SESSION_SIZE);
    const x = try errOf(sendOf(e, bytesSrc(sessionContent(10)), h.vnull(), .{}));
    try eqStr(x.code, "binary_feature_inactive", x.msg);
    try check(std.mem.indexOf(u8, x.msg, fmt("{s} plugin", .{pluginOf(ref)})) != null, x.msg);
}

// The server a session entity's operations declare, for a client without a base.
const FILES = "http://files.local";

fn copied(map: Value) Value {
    const out = h.omap();
    merge(out, map);
    return out;
}

// A client on a config of its own, whose every operation of this entity
// declares the server: the generated config is one for every client.
fn serving(cl: *sdk.SDK, ref: SessionRef) *sdk.SDK {
    const config = copied(cl.get_root_ctx().config);
    const entities = copied(h.getp(config, "entity"));
    const entity = h.clone(h.getp(entities, ref.entity));
    const server = h.jo(&.{.{ "url", h.vstr(FILES) }});
    for (h.items_vec(h.getp(entity, "op"))) |op| {
        for (items(h.getp(op.v, "points"))) |point| h.setp(point, "servers", h.ja(&.{server}));
    }
    h.setp(entities, ref.entity, entity);
    h.setp(config, "entity", entities);
    cl.get_root_ctx().config = config;
    return cl;
}

fn unbased(ref: SessionRef) *sdk.SDK {
    const base = h.jo(&.{.{ "base", h.vstr("") }});
    return serving(via(h.callable(@ptrCast(&sfetch_anchor), sessionFetch), sopts(2000, 1), base), ref);
}

fn ss12(ref: SessionRef) !void {
    const e = try opened(unbased(ref), ref, SESSION_SIZE);
    sfault = "drop";
    _ = try errOf(sendOf(e, bytesSrc(sessionContent(10)), h.vnull(), .{}));
    var tok = try tokenOfSession(e, A());
    try check(std.mem.startsWith(u8, tok.url, FILES ++ "/"), tok.url);
    const next = try okOf(resumed(try sentity(unbased(ref), ref), &tok));
    try sent(next, bytesSrc(sessionContent(10)), h.vnull(), .{});
    try check(eql(stored(e), sessionContent(10)), "the stored bytes differ");
    tok.url = ELSEWHERE ++ "/x";
    try expectCode(resumed(try sentity(unbased(ref), ref), &tok), "binary_resume_invalid", "another origin");
}

// What a session server, a token or the caller's own code may not do to a
// send(): each case scripts the server on system.fetch, so none depends on
// the listener above or on a clock.
const Said = struct { status: i64, headers: []const [2][]const u8 = &.{}, body: ?Value = null };

const SS = struct {
    dialect: []const u8,
    size: usize = 0,
    bytes: std.ArrayList(u8) = .empty,
    patches: usize = 0,
    reads: usize = 0,
    puts: std.ArrayList([]const u8) = .empty,
    complete: bool = false,
    location: ?[]const u8 = null,
    asked: []const u8 = "",
    refusal: i64 = 0,
    on_read: ?*const fn (s: *SS) ?Said = null,
    on_append: ?*const fn (s: *SS, offset: usize, body: []const u8, last: bool) ?Said = null,

    fn say(self: *SS, said: Said) Value {
        return sanswer(self.dialect, said.status, said.headers, said.body);
    }

    fn done(self: *SS, complete: bool) []const [2][]const u8 {
        return cat(&.{.{ "upload-offset", num(self.bytes.items.len) }}, ietfDone(self.dialect, complete));
    }

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *SS = @ptrCast(@alignCast(p));
        const first = h.get_elem(arg, h.vnum(0), h.vnull());
        const url = pathOf(if (first == .string) first.string else "");
        const def = h.get_elem(arg, h.vnum(1), h.vnull());
        const method = h.get_str(def, "method") orelse "GET";
        const headers = h.getp(def, "headers");
        var body: std.ArrayList(u8) = .empty;
        const given = h.getp(def, "body");
        if (given == .function) {
            while (true) {
                const chunk = h.call_vfn(given, h.vnull());
                if (chunk != .string) return h.jo(&.{.{ "__err__", h.vstr("the upload's body could not be read") }});
                if (0 == chunk.string.len) break;
                body.appendSlice(A(), chunk.string) catch {};
            }
        } else if (given == .string) {
            body.appendSlice(A(), given.string) catch {};
        }
        if (eql(method, "POST")) {
            self.size = sizeIn(body.items);
            self.complete = eql(self.dialect, "tus") and 0 == self.size;
            self.asked = A().dupe(u8, if (first == .string) first.string else "") catch "";
            const location = self.location orelse fmt("{s}/s1", .{url});
            return self.say(.{ .status = 201, .headers = &.{.{ "location", location }}, .body = srecord("s1", self.size, 0) });
        }
        if (eql(method, "GET")) {
            self.reads += 1;
            if (self.on_read) |f| {
                if (f(self)) |said| return self.say(said);
            }
            return self.say(.{ .status = 200, .headers = self.done(self.complete), .body = srecord("s1", self.size, self.bytes.items.len) });
        }
        self.patches += 1;
        self.puts.append(A(), headerOf(headers, "upload-complete") orelse "") catch {};
        const offset = std.fmt.parseInt(usize, headerOf(headers, "upload-offset") orelse "", 10) catch std.math.maxInt(usize);
        const last = eql(headerOf(headers, "upload-complete") orelse "", "?1");
        if (self.on_append) |f| {
            if (f(self, offset, body.items, last)) |said| return self.say(said);
        }
        if (offset != self.bytes.items.len) {
            return self.say(.{ .status = 409, .headers = &.{.{ "upload-offset", num(self.bytes.items.len) }} });
        }
        self.bytes.appendSlice(A(), body.items) catch {};
        self.complete = self.bytes.items.len == self.size and (eql(self.dialect, "tus") or last);
        return self.say(.{ .status = 204, .headers = self.done(self.complete) });
    }

    fn fetch(self: *SS) Value {
        return h.callable(@ptrCast(self), call);
    }
};

fn scripted(ref: SessionRef) *SS {
    const s = A().create(SS) catch unreachable;
    s.* = .{ .dialect = ref.dialect };
    return s;
}

fn scriptedOpen(ref: SessionRef, s: *SS, opts: Value, size: usize, sdkopts: Value) !struct { cl: *sdk.SDK, e: ents.CodecEntity } {
    const cl = via(s.fetch(), opts, sdkopts);
    return .{ .cl = cl, .e = try opened(cl, ref, size) };
}

fn conflicted(r: ents.Same, why: []const u8) !*Err {
    const x = try errOf(r);
    try eqStr(x.code, "binary_session_conflict", fmt("{s}: {s}", .{ why, x.msg }));
    try eqNum(x.status, 409, why);
    return x;
}

fn sh32Past(ref: SessionRef) !void {
    const s = scripted(ref);
    s.on_append = struct {
        fn f(self: *SS, _: usize, body: []const u8, _: bool) ?Said {
            self.bytes.appendSlice(A(), body) catch {};
            return .{ .status = 204, .headers = &.{.{ "upload-offset", "5000" }} };
        }
    }.f;
    const o = try scriptedOpen(ref, s, sopts(1000, null), SESSION_SIZE, h.vnull());
    _ = try conflicted(sendOf(o.e, bytesSrc(sessionContent(11)), h.vnull(), .{}), "offset past the bytes sent");
    try eqNum(s.patches, 1, "appends");
    try eqNum(s.bytes.items.len, 1000, "held");
}

fn sh32ReadPast(ref: SessionRef) !void {
    const s = scripted(ref);
    s.on_read = struct {
        fn f(self: *SS) ?Said {
            return .{ .status = 200, .headers = &.{.{ "upload-offset", "999999" }}, .body = srecord("s1", self.size, 999999) };
        }
    }.f;
    const o = try scriptedOpen(ref, s, sopts(1000, null), SESSION_SIZE, h.vnull());
    _ = try conflicted(sendOf(o.e, bytesSrc(sessionContent(12)), h.vnull(), .{}), "read past the size");
    try eqNum(s.patches, 0, "appends");
}

const HUGE = "99999999999999999999";

fn sh32Unfit(ref: SessionRef) !void {
    const read = scripted(ref);
    read.on_read = struct {
        fn f(self: *SS) ?Said {
            return .{ .status = 200, .headers = &.{.{ "upload-offset", HUGE }}, .body = h.jo(&.{ .{ "id", h.vstr("s1") }, .{ "size", h.vnum(@intCast(self.size)) } }) };
        }
    }.f;
    const first = try scriptedOpen(ref, read, h.vnull(), SESSION_SIZE, h.vnull());
    _ = try conflicted(sendOf(first.e, bytesSrc(sessionContent(13)), h.vnull(), .{}), "read");
    try eqNum(read.patches, 0, "appends");
    const answered = scripted(ref);
    answered.on_append = struct {
        fn f(_: *SS, _: usize, _: []const u8, _: bool) ?Said {
            return .{ .status = 204, .headers = &.{.{ "upload-offset", HUGE }} };
        }
    }.f;
    const second = try scriptedOpen(ref, answered, sopts(1000, null), SESSION_SIZE, h.vnull());
    const x = try conflicted(sendOf(second.e, bytesSrc(sessionContent(13)), h.vnull(), .{}), "answered");
    try check(std.mem.indexOf(u8, x.msg, "safe integer") != null, x.msg);
    try eqNum(answered.patches, 1, "appends");
}

fn sh32Judged(ref: SessionRef) !void {
    const s = scripted(ref);
    s.on_append = struct {
        fn f(_: *SS, _: usize, _: []const u8, _: bool) ?Said {
            return .{ .status = 409, .headers = &.{.{ "upload-offset", "5000" }} };
        }
    }.f;
    const o = try scriptedOpen(ref, s, sopts(1000, 3), SESSION_SIZE, h.vnull());
    _ = try errOf(sendOf(o.e, bytesSrc(sessionContent(14)), h.vnull(), .{}));
    try eqNum(s.bytes.items.len, 0, "held");
    try eqNum(s.patches, 3, "appends");
    try eqNum(s.reads, 3, "offset reads");
}

fn sh32NoOffset(ref: SessionRef) !void {
    const s = scripted(ref);
    s.on_append = struct {
        fn f(self: *SS, _: usize, body: []const u8, _: bool) ?Said {
            self.bytes.appendSlice(A(), body) catch {};
            return .{ .status = 204 };
        }
    }.f;
    const o = try scriptedOpen(ref, s, sopts(1000, null), SESSION_SIZE, h.vnull());
    const x = try conflicted(sendOf(o.e, bytesSrc(sessionContent(15)), h.vnull(), .{}), "no offset");
    try check(std.mem.indexOf(u8, x.msg, "without the offset") != null, x.msg);
    try eqNum(s.patches, 1, "appends");
}

fn sh32Short(ref: SessionRef) !void {
    const s = scripted(ref);
    s.on_append = struct {
        fn f(self: *SS, offset: usize, body: []const u8, last: bool) ?Said {
            if (offset != self.bytes.items.len) return null;
            const taken = if (body.len <= 100) body else body[0 .. body.len - 100];
            self.bytes.appendSlice(A(), taken) catch {};
            self.complete = self.bytes.items.len == self.size and (eql(self.dialect, "tus") or last);
            return .{ .status = 204, .headers = self.done(self.complete) };
        }
    }.f;
    const o = try scriptedOpen(ref, s, sopts(1000, null), SESSION_SIZE, h.vnull());
    try sent(o.e, bytesSrc(sessionContent(16)), h.vnull(), .{});
    try check(eql(s.bytes.items, sessionContent(16)), "the stored bytes differ");
}

fn sh32NoBytes(ref: SessionRef) !void {
    const s = scripted(ref);
    s.on_append = struct {
        fn f(self: *SS, _: usize, _: []const u8, _: bool) ?Said {
            if (20 < self.patches) return .{ .status = 410, .body = h.omap() };
            return .{ .status = 204, .headers = self.done(false) };
        }
    }.f;
    const o = try scriptedOpen(ref, s, sopts(1000, 3), SESSION_SIZE, h.vnull());
    _ = try conflicted(sendOf(o.e, bytesSrc(sessionContent(17)), h.vnull(), .{}), "no advance");
    try eqNum(s.patches, 3, "appends");
}

fn sh32Empty(ref: SessionRef) !void {
    for ([_]bool{ false, has("stream") }) |streamed| {
        const s = scripted(ref);
        const o = try scriptedOpen(ref, s, h.vnull(), 0, h.vnull());
        const src = if (streamed) try okOf(o.cl.Binary().stream(sdk.binary.bytesReader(""), 0, null, null)) else bytesSrc("");
        try sent(o.e, src, h.vnull(), .{});
        if (eql(ref.dialect, "ietf")) {
            try eqNum(s.puts.items.len, 1, "appends");
            try eqStr(s.puts.items[0], "?1", "upload-complete");
        } else {
            try eqNum(s.puts.items.len, 0, "appends");
        }
        try check(s.complete, "the server does not hold the upload complete");
    }
}

fn shStreamZero(ref: SessionRef) !void {
    if (!has("stream")) return;
    const s = scripted(ref);
    const o = try scriptedOpen(ref, s, h.vnull(), 0, h.vnull());
    const src = try okOf(o.cl.Binary().stream(sdk.binary.bytesReader("abc"), 0, null, null));
    try expectCode(sendOf(o.e, src, h.vnull(), .{}), "binary_source_refused", "the code");
    try eqNum(s.patches, 0, "appends");
}

fn sh32Ietf(ref: SessionRef) !void {
    if (!eql(ref.dialect, "ietf")) return;
    const unconfirmed = scripted(ref);
    unconfirmed.on_append = struct {
        fn f(self: *SS, offset: usize, body: []const u8, last: bool) ?Said {
            if (offset != self.bytes.items.len) return null;
            self.bytes.appendSlice(A(), body) catch {};
            return .{ .status = 204, .headers = cat(&.{.{ "upload-offset", num(self.bytes.items.len) }}, if (last) &.{.{ "upload-complete", "?0" }} else &.{}) };
        }
    }.f;
    const first = try scriptedOpen(ref, unconfirmed, sopts(1000, null), SESSION_SIZE, h.vnull());
    _ = try conflicted(sendOf(first.e, bytesSrc(sessionContent(18)), h.vnull(), .{}), "unconfirmed");
    try eqNum(unconfirmed.reads, 2, "offset reads");

    const confirmed = scripted(ref);
    confirmed.on_append = struct {
        fn f(self: *SS, offset: usize, body: []const u8, last: bool) ?Said {
            if (offset != self.bytes.items.len) return null;
            self.bytes.appendSlice(A(), body) catch {};
            self.complete = last;
            if (last) return .{ .status = 200, .headers = &.{.{ "upload-complete", "?1" }}, .body = h.jo(&.{.{ "id", h.vstr("s1") }}) };
            return .{ .status = 204, .headers = cat(&.{.{ "upload-offset", num(self.bytes.items.len) }}, &.{}) };
        }
    }.f;
    const second = try scriptedOpen(ref, confirmed, sopts(1000, null), SESSION_SIZE, h.vnull());
    try sent(second.e, bytesSrc(sessionContent(18)), h.vnull(), .{});
    try check(eql(confirmed.bytes.items, sessionContent(18)), "the stored bytes differ");
}

fn sh32Alone(ref: SessionRef) !void {
    if (!eql(ref.dialect, "ietf")) return;
    const s = scripted(ref);
    s.on_append = struct {
        fn f(self: *SS, offset: usize, body: []const u8, last: bool) ?Said {
            if (offset != self.bytes.items.len) return null;
            self.bytes.appendSlice(A(), body) catch {};
            self.complete = last;
            return .{ .status = 204, .headers = ietfDone(self.dialect, last) };
        }
    }.f;
    const o = try scriptedOpen(ref, s, sopts(1000, null), SESSION_SIZE, h.vnull());
    try sent(o.e, bytesSrc(sessionContent(18)), h.vnull(), .{});
    try check(eql(s.bytes.items, sessionContent(18)), "the stored bytes differ");
    try eqNum(s.patches, 5, "appends");
    try eqNum(s.reads, 1, "offset reads");
}

fn sh32Refused(ref: SessionRef) !void {
    if (!eql(ref.dialect, "ietf")) return;
    for ([_]struct { i64, usize }{ .{ 403, 1 }, .{ 422, 5 } }) |pair| {
        const s = scripted(ref);
        s.refusal = pair[0];
        s.on_append = struct {
            fn f(self: *SS, _: usize, body: []const u8, _: bool) ?Said {
                if (self.patches != @as(usize, if (403 == self.refusal) 1 else 5)) return null;
                self.bytes.appendSlice(A(), body) catch {};
                self.complete = true;
                return .{ .status = self.refusal, .headers = ietfDone(self.dialect, true), .body = h.jo(&.{.{ "message", h.vstr("refused") }}) };
            }
        }.f;
        const o = try scriptedOpen(ref, s, sopts(1000, null), SESSION_SIZE, h.vnull());
        const x = try errOf(sendOf(o.e, bytesSrc(sessionContent(18)), h.vnull(), .{}));
        try eqNum(x.status, pair[0], x.msg);
        const again = try conflicted(sendOf(o.e, bytesSrc(sessionContent(18)), h.vnull(), .{}), "sent again");
        try check(std.mem.indexOf(u8, again.msg, fmt("ended with HTTP {d}", .{pair[0]})) != null, again.msg);
        try eqNum(s.patches, pair[1], "appends");
        try eqNum(s.reads, 1, "offset reads");
        const text = try (try tokenOfSession(o.e, A())).toJson(A());
        try check(std.mem.indexOf(u8, text, fmt("\"refused\":{d}", .{pair[0]})) != null, text);
        const back = try okOf(control.SessionToken.fromJson(A(), text));
        try expectCode(resumed(try sentity(o.cl, ref), &back), "binary_resume_invalid", "a refused upload's token");
    }
}

fn sh32Early(ref: SessionRef) !void {
    if (!eql(ref.dialect, "ietf")) return;
    const stated = scripted(ref);
    stated.on_append = struct {
        fn f(self: *SS, _: usize, _: []const u8, _: bool) ?Said {
            return .{ .status = 204, .headers = cat(&.{.{ "upload-offset", "1000" }}, ietfDone(self.dialect, true)) };
        }
    }.f;
    const alone = scripted(ref);
    alone.on_append = struct {
        fn f(self: *SS, _: usize, _: []const u8, _: bool) ?Said {
            return .{ .status = 204, .headers = ietfDone(self.dialect, true) };
        }
    }.f;
    const read = scripted(ref);
    read.on_read = struct {
        fn f(self: *SS) ?Said {
            return .{ .status = 200, .headers = cat(&.{.{ "upload-offset", "1000" }}, ietfDone(self.dialect, true)), .body = srecord("s1", self.size, 1000) };
        }
    }.f;
    for ([_]struct { *SS, usize }{ .{ stated, 1 }, .{ alone, 1 }, .{ read, 0 } }) |pair| {
        const o = try scriptedOpen(ref, pair[0], sopts(1000, null), SESSION_SIZE, h.vnull());
        const x = try conflicted(sendOf(o.e, bytesSrc(sessionContent(18)), h.vnull(), .{}), "complete early");
        try check(std.mem.indexOf(u8, x.msg, "before its last byte") != null, x.msg);
        try eqNum(pair[0].patches, pair[1], "appends");
        try eqNum(pair[0].reads, 1, "offset reads");
    }
}

fn withParameters(s: *SS) []const [2][]const u8 {
    const out = A().alloc([2][]const u8, 4) catch unreachable;
    out[0] = .{ "upload-offset", fmt("{d};a=1", .{s.bytes.items.len}) };
    out[1] = .{ "upload-length", fmt("{d};a", .{s.size}) };
    out[2] = .{ "upload-complete", if (s.complete) "?1;a=\"b;c\"" else "?0;a=\"b;c\"" };
    out[3] = .{ "upload-limit", "max-size=9000;a, max-append-size=2000;a=\"b\"" };
    return out;
}

fn sh32Parameters(ref: SessionRef) !void {
    if (!eql(ref.dialect, "ietf")) return;
    const s = scripted(ref);
    s.on_read = struct {
        fn f(self: *SS) ?Said {
            return .{ .status = 200, .headers = withParameters(self), .body = h.jo(&.{.{ "id", h.vstr("s1") }}) };
        }
    }.f;
    s.on_append = struct {
        fn f(self: *SS, offset: usize, body: []const u8, last: bool) ?Said {
            if (offset != self.bytes.items.len) return null;
            self.bytes.appendSlice(A(), body) catch {};
            self.complete = last;
            return .{ .status = 204, .headers = withParameters(self) };
        }
    }.f;
    const o = try scriptedOpen(ref, s, h.vnull(), SESSION_SIZE, h.vnull());
    try sent(o.e, bytesSrc(sessionContent(18)), h.vnull(), .{});
    try check(eql(s.bytes.items, sessionContent(18)), "the stored bytes differ");
    try eqNum(s.patches, 3, "appends");
    try eqNum(s.reads, 1, "offset reads");
}

fn sh33(ref: SessionRef) !void {
    const s = scripted(ref);
    s.on_append = struct {
        fn f(self: *SS, offset: usize, body: []const u8, _: bool) ?Said {
            if (50 < self.patches) return null;
            if (0 != offset) {
                self.bytes.clearRetainingCapacity();
                return .{ .status = 409, .headers = &.{.{ "upload-offset", "0" }} };
            }
            self.bytes.clearRetainingCapacity();
            self.bytes.appendSlice(A(), body) catch {};
            return .{ .status = 204, .headers = self.done(false) };
        }
    }.f;
    const o = try scriptedOpen(ref, s, sopts(1000, 3), SESSION_SIZE, h.vnull());
    _ = try conflicted(sendOf(o.e, bytesSrc(sessionContent(19)), h.vnull(), .{}), "rewinds");
    try check(s.patches <= 6, fmt("appends sent: {d}", .{s.patches}));
}

// zig's progress callback answers nothing, so it cannot fail: the case holds
// that its reports, on every source, leave the send as it would have been.
fn sh22Send(ref: SessionRef) !void {
    for ([_]bool{ false, true }) |streamed| {
        if (streamed and !has("stream")) continue;
        const s = scripted(ref);
        const o = try scriptedOpen(ref, s, sopts(1000, null), SESSION_SIZE, h.vnull());
        const src = if (streamed) (try streamSrc(o.cl, sessionContent(20), SESSION_SIZE, 500)).src else bytesSrc(sessionContent(20));
        var seen: Seen = .{};
        try sent(o.e, src, h.vnull(), seen.ctrl());
        try check(eql(s.bytes.items, sessionContent(20)), "the stored bytes differ");
        try eqNum(s.reads, 1, "offset reads");
        try check(0 < seen.list.items.len, "no progress");
    }
}

var arrived_lengths: std.ArrayList(usize) = .empty;

fn lengthAnswer(_: *Script, _: []const u8, def: Value) Value {
    const b = h.getp(def, "body");
    var n: usize = 0;
    if (b == .function) {
        while (true) {
            const chunk = h.call_vfn(b, h.vnull());
            if (chunk != .string) return h.jo(&.{.{ "__err__", h.vstr("the upload's body could not be read") }});
            if (0 == chunk.string.len) break;
            n += chunk.string.len;
        }
    } else if (b == .string) n = b.string.len;
    arrived_lengths.append(A(), n) catch {};
    return json(200, "OK", null, "{}");
}

fn sh22Put(ref: SessionRef) !void {
    const write = hw orelse return;
    if (!eql(ref.entity, sfound[0].entity)) return;
    const body = A().alloc(u8, 70000) catch unreachable;
    @memset(body, 7);
    const path = join(tmpdir(), "up.bin");
    writeFile(path, body);
    for ([_]bool{ true, false }) |streamed| {
        if (streamed and !has("stream")) continue;
        if (!streamed and !has("fs")) continue;
        arrived_lengths.clearRetainingCapacity();
        const cl = via(scriptWith(lengthAnswer).fetch(), h.vnull(), h.vnull());
        const src = if (streamed) (try streamSrc(cl, body, body.len, 7000)).src else try okOf(cl.Binary().path(path, null, null));
        const e = try ent(cl, write);
        var seen: Seen = .{};
        try check(try okOf(e.xput.?(e.ptr, write.slot, src, h.vnull(), seen.ctrl())), "put() did not resolve to the entity");
        try eqNum(arrived_lengths.items.len, 1, "requests");
        try eqNum(arrived_lengths.items[0], body.len, "arrived");
    }
}

fn sh35(ref: SessionRef) !void {
    if (!has("stream")) return;
    for ([_]i64{ 410, 413 }) |status| {
        const s = scripted(ref);
        s.on_append = if (410 == status) &struct {
            fn f(_: *SS, _: usize, _: []const u8, _: bool) ?Said {
                return .{ .status = 410, .body = h.omap() };
            }
        }.f else &struct {
            fn f(_: *SS, _: usize, _: []const u8, _: bool) ?Said {
                return .{ .status = 413, .body = h.omap() };
            }
        }.f;
        const o = try scriptedOpen(ref, s, sopts(1000, null), SESSION_SIZE, h.vnull());
        const st = try streamSrc(o.cl, sessionContent(21), SESSION_SIZE, 500);
        _ = try errOf(sendOf(o.e, st.src, h.vnull(), .{}));
        try check(st.caller.closed, fmt("{d}: the caller's stream was kept", .{status}));
    }
    const unread = scripted(ref);
    unread.on_read = struct {
        fn f(_: *SS) ?Said {
            return .{ .status = 410, .body = h.omap() };
        }
    }.f;
    const early = try scriptedOpen(ref, unread, h.vnull(), SESSION_SIZE, h.vnull());
    const never = try streamSrc(early.cl, sessionContent(21), SESSION_SIZE, 500);
    try expectCode(sendOf(early.e, never.src, h.vnull(), .{}), "binary_session_expired", "an expired read");
    try check(never.caller.closed, "the unread stream was kept");

    const s = scripted(ref);
    const o = try scriptedOpen(ref, s, sopts(1000, null), 3000, h.vnull());
    const longer = try streamSrc(o.cl, sessionContent(21), null, 500);
    try sent(o.e, longer.src, sizeOpt(3000), .{});
    try eqNum(s.bytes.items.len, 3000, "held");
    try check(longer.caller.closed, "the longer stream was kept after the send");
}

// A session the server dropped after its first append, and its token.
fn dropped(ref: SessionRef, data: []const u8) !struct { s: *SS, tok: control.SessionToken } {
    const s = scripted(ref);
    s.on_append = struct {
        fn f(self: *SS, _: usize, _: []const u8, _: bool) ?Said {
            return if (2 == self.patches) .{ .status = 500, .body = h.omap() } else null;
        }
    }.f;
    const o = try scriptedOpen(ref, s, sopts(1000, 1), SESSION_SIZE, h.vnull());
    _ = try errOf(sendOf(o.e, bytesSrc(data), h.vnull(), .{}));
    return .{ .s = s, .tok = try tokenOfSession(o.e, A()) };
}

fn sh36Size(ref: SessionRef) !void {
    const d = try dropped(ref, sessionContent(21));
    try eqNum(d.tok.offset, 1000, "offset");
    const again = try sentity(via(d.s.fetch(), h.vnull(), h.vnull()), ref);
    const patches = d.s.patches;
    const bigger = cat2(sessionContent(21), sessionContent(21));
    try expectCode(sendOf(try okOf(resumed(again, &d.tok)), bytesSrc(bigger), h.vnull(), .{}), "binary_resume_invalid", "a bigger source");
    try expectCode(sendOf(try okOf(resumed(again, &d.tok)), bytesSrc(sessionContent(21)), sizeOpt(6000), .{}), "binary_resume_invalid", "a size option");
    try eqNum(d.s.patches, patches, "appends");

    const fresh = scripted(ref);
    const fo = try scriptedOpen(ref, fresh, h.vnull(), SESSION_SIZE, h.vnull());
    try expectCode(sendOf(fo.e, bytesSrc(sessionContent(21)), sizeOpt(6000), .{}), "binary_source_refused", "a fresh size option");
    const told = scripted(ref);
    told.on_read = struct {
        fn f(self: *SS) ?Said {
            return .{ .status = 200, .headers = &.{ .{ "upload-offset", "0" }, .{ "upload-length", "6000" } }, .body = srecord("s1", self.size, 0) };
        }
    }.f;
    const t = try scriptedOpen(ref, told, h.vnull(), SESSION_SIZE, h.vnull());
    try expectCode(sendOf(t.e, bytesSrc(sessionContent(21)), h.vnull(), .{}), "binary_source_refused", "a stated length");
    try eqNum(fresh.patches + told.patches, 0, "appends");
}

fn cat2(a: []const u8, b: []const u8) []const u8 {
    const out = A().alloc(u8, a.len + b.len) catch unreachable;
    @memcpy(out[0..a.len], a);
    @memcpy(out[a.len..], b);
    return out;
}

fn sh36Content(ref: SessionRef) !void {
    const d = try dropped(ref, sessionContent(22));
    try eqStr(d.tok.sha256, sha256Of(sessionContent(22)[0..1000]), "the token's digest");
    const again = try sentity(via(d.s.fetch(), sopts(1000, null), h.vnull()), ref);
    const patches = d.s.patches;
    try expectCode(sendOf(try okOf(resumed(again, &d.tok)), bytesSrc(sessionContent(23)), h.vnull(), .{}), "binary_resume_invalid", "other content");
    try eqNum(d.s.patches, patches, "appends");
    const next = try okOf(resumed(again, &d.tok));
    try sent(next, bytesSrc(sessionContent(22)), h.vnull(), .{});
    try check(eql(d.s.bytes.items, sessionContent(22)), "the stored bytes differ");
    try eqStr((try tokenOfSession(next, A())).sha256, sha256Of(sessionContent(22)), "the next token's digest");
}

fn sh39Refused(ref: SessionRef) !void {
    const e = try sentity(sclient(h.jo(&.{.{ "hosts", h.ja(&.{h.vstr("cdn.test")}) }})), ref);
    const base: control.SessionToken = .{ .entity = ref.entity, .dialect = ref.dialect, .match = &.{.{ .key = "id", .value = "s1" }}, .offset = 0, .size = 10 };
    var bad = [_]control.SessionToken{ base, base, base, base, base, base, base };
    bad[0].url = "http://user:pw@binary.local/upload/s1";
    bad[1].url = "ftp://binary.local/upload/s1";
    bad[2].url = "ftp://cdn.test/upload/s1";
    bad[3].url = "javascript:alert(1)";
    bad[4].url = "http://elsewhere.test/upload/s1";
    bad[5].offset = 11;
    bad[6].sha256 = "not a digest";
    for (bad, 0..) |b, i| try expectCode(resumed(e, &b), "binary_resume_invalid", fmt("token {d}", .{i}));
    for ([_][]const u8{ BASE ++ "/upload/s1", "https://cdn.test/upload/s1" }) |url| {
        var good = base;
        good.url = url;
        const next = try okOf(resumed(e, &good));
        try eqStr((try tokenOfSession(next, A())).url, url, "the token's url");
    }
}

fn sh39Query(ref: SessionRef) !void {
    const s = scripted(ref);
    s.location = "?upload_id=s1";
    const o = try scriptedOpen(ref, s, h.vnull(), SESSION_SIZE, h.vnull());
    const path = s.asked[0 .. std.mem.indexOfScalar(u8, s.asked, '?') orelse s.asked.len];
    try eqStr((try tokenOfSession(o.e, A())).url, fmt("{s}?upload_id=s1", .{path}), "the token's url");
}

fn sh39Secret(ref: SessionRef) !void {
    const cl = sclient(h.vnull());
    const url = BASE ++ "/upload/s1?sig=CAPSIG-r5t6y7u8i9";
    const id = "CAPID-o9i8u7y6t5";
    const tok: control.SessionToken = .{ .entity = ref.entity, .dialect = ref.dialect, .match = &.{.{ .key = "id", .value = id }}, .url = url };
    _ = try okOf(resumed(try sentity(cl, ref), &tok));
    const seen = masked(cl, h.jo(&.{ .{ "url", h.vstr(url) }, .{ "id", h.vstr(id) } }));
    try check(std.mem.indexOf(u8, seen, "CAPSIG") == null and std.mem.indexOf(u8, seen, id) == null, seen);
}

fn sh39Floor(ref: SessionRef) !void {
    if (!eql(ref.dialect, "ietf")) return;
    for ([_]struct { []const u8, usize }{ .{ "500", 0 }, .{ "0", 5 } }) |pair| {
        const s = scripted(ref);
        s.on_read = if (eql(pair[0], "500")) &struct {
            fn f(self: *SS) ?Said {
                return .{ .status = 200, .headers = cat(self.done(self.complete), &.{.{ "upload-limit", "max-append-size=500" }}), .body = srecord("s1", self.size, self.bytes.items.len) };
            }
        }.f else &struct {
            fn f(self: *SS) ?Said {
                return .{ .status = 200, .headers = cat(self.done(self.complete), &.{.{ "upload-limit", "max-append-size=0" }}), .body = srecord("s1", self.size, self.bytes.items.len) };
            }
        }.f;
        const o = try scriptedOpen(ref, s, sopts(1000, null), SESSION_SIZE, h.vnull());
        if (eql(pair[0], "500")) {
            const x = try conflicted(sendOf(o.e, bytesSrc(sessionContent(24)), h.vnull(), .{}), "limit");
            try check(std.mem.indexOf(u8, x.msg, "500") != null, x.msg);
        } else {
            try sent(o.e, bytesSrc(sessionContent(24)), h.vnull(), .{});
        }
        try eqNum(s.patches, pair[1], fmt("max-append-size={s}", .{pair[0]}));
    }
}

fn sChunkZero(ref: SessionRef) !void {
    const s = scripted(ref);
    const o = try scriptedOpen(ref, s, sopts(0, null), SESSION_SIZE, h.vnull());
    try sent(o.e, bytesSrc(sessionContent(25)), h.vnull(), .{});
    try eqNum(s.patches, 1, "appends");
    try check(eql(s.bytes.items, sessionContent(25)), "the stored bytes differ");
}

fn sUndeclared(ref: SessionRef) !void {
    const s = scripted(ref);
    const e = try sentity(via(s.fetch(), h.vnull(), h.vnull()), ref);
    const sources = A().alloc(sdk.binary.SourceEntry, 1) catch unreachable;
    sources[0] = .{ .name = "note", .source = bytesSrc("x") };
    const x = switch (e.op(e.ptr, "create", sizeOpt(5), h.vnull(), .{ .sources = sources })) {
        .err => |x| x,
        .ok => return fail("not refused", .{}),
    };
    try eqStr(x.code, "binary_source_refused", x.msg);
    try eqNum(s.size, 0, "a create arrived");
}

fn sSources(ref: SessionRef) !void {
    const write = hw orelse return;
    if (!eql(ref.entity, sfound[0].entity)) return;
    arrived_lengths.clearRetainingCapacity();
    const cl = via(scriptWith(lengthAnswer).fetch(), h.vnull(), h.vnull());
    const e = try ent(cl, write);
    if (has("stream")) {
        const more = A().alloc(u8, 4000) catch unreachable;
        @memset(more, 0);
        const src = (try streamSrc(cl, more, 3000, 4000)).src;
        const x = try errOf(e.xput.?(e.ptr, write.slot, src, h.vnull(), .{}));
        try eqStr(x.code, "binary_source_refused", x.msg);
        try check(std.mem.indexOf(u8, x.msg, "more than the 3000 bytes") != null, x.msg);

        arrived_lengths.clearRetainingCapacity();
        const hundred = A().alloc(u8, 100) catch unreachable;
        @memset(hundred, 0);
        const once = (try streamSrc(cl, hundred, 100, 100)).src;
        _ = try okOf(e.xput.?(e.ptr, write.slot, once, h.vnull(), .{}));
        try expectCode(e.xput.?(e.ptr, write.slot, once, h.vnull(), .{}), "binary_source_spent", "a spent stream");
        try eqNum(arrived_lengths.items.len, 1, "requests");
        try eqNum(arrived_lengths.items[0], 100, "arrived");
    }
    if (has("fs")) {
        const path = join(tmpdir(), "grows.bin");
        const first = A().alloc(u8, 3000) catch unreachable;
        @memset(first, 1);
        writeFile(path, first);
        const named = try okOf(cl.Binary().path(path, null, null));
        writeFile(path, cat2(first, "\x02\x02\x02\x02\x02\x02\x02\x02\x02\x02"));
        const x = try errOf(e.xput.?(e.ptr, write.slot, named, h.vnull(), .{}));
        try eqStr(x.code, "binary_source_refused", x.msg);
        try check(std.mem.indexOf(u8, x.msg, "changed size") != null, x.msg);
    }
}

// The arguments outside their path that both endpoints send() calls declare.
fn sessionArgs(ref: SessionRef) []const Arg {
    var append = h.vnull();
    for ([_][]const u8{ "update", "patch", "create" }) |opname| {
        for (entityPoints(ref.entity, opname)) |point| {
            const body = h.getp(point, "body");
            if (append == .null and eql(h.get_str(body, "kind") orelse "", "raw") and isTrue(h.getp(body, "binary"))) append = point;
        }
    }
    const loads = entityPoints(ref.entity, "load");
    var out: std.ArrayList(Arg) = .empty;
    if (0 == loads.len) return out.items;
    for (slotArgs(loads[0])) |arg| {
        for (slotArgs(append)) |one| {
            if (one.same(arg)) out.append(A(), arg) catch {};
        }
    }
    return out.items;
}

var held_args: []const Arg = &.{};
var held_sent: std.ArrayList([]const u8) = .empty;

fn heldFetch(p: *anyopaque, a: std.mem.Allocator, arg: Value) anyerror!Value {
    const url = h.get_elem(arg, h.vnum(0), h.vnull());
    const def = h.get_elem(arg, h.vnum(1), h.vnull());
    if (url == .string and !eql(h.get_str(def, "method") orelse "", "POST")) {
        held_sent.append(A(), carriedArgs(url.string, def, held_args)) catch {};
    }
    return sessionFetch(p, a, arg);
}

fn ssHeld(ref: SessionRef) !void {
    held_args = sessionArgs(ref);
    held_sent.clearRetainingCapacity();
    const cl = via(h.callable(@ptrCast(&sfetch_anchor), heldFetch), sopts(2000, null), h.vnull());
    const e = try opened(cl, ref, SESSION_SIZE);
    _ = e.matchv(e.ptr, naming(e.matchv(e.ptr, null), held_args));
    try sent(e, bytesSrc(sessionContent(16)), h.vnull(), .{});
    try check(eql(stored(e), sessionContent(16)), "the stored bytes differ");
    try check(0 < spatches.items.len and 0 < sreads, fmt("appends {d}, reads {d}", .{ spatches.items.len, sreads }));
    try eqNum(held_sent.items.len, spatches.items.len + sreads, "requests");
    for (held_sent.items) |got| try eqStr(got, expectedArgs(held_args), "a request carried");
}

const SCase = struct { name: []const u8, run: *const fn (ref: SessionRef) anyerror!void };

const HELD_CASE = "send() takes the arguments its entity's match holds";

const SESSION_CASES = [_]SCase{
    .{ .name = "send() moves the whole source in chunks, with the dialect's own headers", .run = ss1 },
    .{ .name = HELD_CASE, .run = ssHeld },
    .{ .name = "a dropped append resumes from the offset the server holds", .run = ss2 },
    .{ .name = "a stream source that failed after bytes left is spent, never buffered", .run = ss3 },
    .{ .name = "a 409 moves the append to the offset read after it", .run = ss4 },
    .{ .name = "an expired session is final, with its status", .run = ss5 },
    .{ .name = "a token resumes the session in another client", .run = ss6 },
    .{ .name = "a token on the server its operations declare resumes there", .run = ss12 },
    .{ .name = "a token for another entity, or none, is refused", .run = ss7 },
    .{ .name = "a session on another origin is refused, and its URL is a secret", .run = ss8 },
    .{ .name = "write: false refuses before any request", .run = ss9 },
    .{ .name = "a server's max-append-size bounds each append", .run = ss10 },
    .{ .name = "send() names the dialect's plugin when the SDK lacks it", .run = ss11 },
    .{ .name = "H32: an append answered with an offset past what it sent is refused for good", .run = sh32Past },
    .{ .name = "H32: an offset read past the size is refused before any append", .run = sh32ReadPast },
    .{ .name = "H32: an offset that does not fit a safe integer is refused, read or answered", .run = sh32Unfit },
    .{ .name = "H32: a 409 is judged by the offset read after it, never by its own header", .run = sh32Judged },
    .{ .name = "H32: an append answered without the offset it reached is refused", .run = sh32NoOffset },
    .{ .name = "H32: an offset short of what was sent is continued from", .run = sh32Short },
    .{ .name = "H32: an append the server takes no bytes of is a failure", .run = sh32NoBytes },
    .{ .name = "H32: an empty source completes the session the dialect's way", .run = sh32Empty },
    .{ .name = "a stream that declares no bytes and gives some is refused by send()", .run = shStreamZero },
    .{ .name = "H32: the IETF upload ends only when the server says it is complete", .run = sh32Ietf },
    .{ .name = "H32: an IETF append answered with Upload-Complete alone took all it was sent", .run = sh32Alone },
    .{ .name = "H32: an IETF upload whose target refuses it is over", .run = sh32Refused },
    .{ .name = "H32: an IETF upload that is complete before its last byte is refused", .run = sh32Early },
    .{ .name = "H32: a parameter on a header of the IETF dialect changes nothing", .run = sh32Parameters },
    .{ .name = "H33: a server that rewinds after every success fails within attempts", .run = sh33 },
    .{ .name = "H22: a progress callback that throws, or rejects, changes nothing in send()", .run = sh22Send },
    .{ .name = "H22: a progress callback that throws does not cut a put()'s body", .run = sh22Put },
    .{ .name = "H35: send() lets the caller's stream go, whatever the end", .run = sh35 },
    .{ .name = "H36: a resumed session refuses a source of another size", .run = sh36Size },
    .{ .name = "H36: a resumed session refuses a source of other content, and takes its own", .run = sh36Content },
    .{ .name = "H39: a token naming credentials, another scheme or an unlisted origin is refused", .run = sh39Refused },
    .{ .name = "H39: a session whose Location is a query alone keeps the path of its create", .run = sh39Query },
    .{ .name = "H39: resume() makes the token's URL and record a secret of the client", .run = sh39Secret },
    .{ .name = "H39: an append limit below the floor is refused; a limit of zero is none", .run = sh39Floor },
    .{ .name = "a chunk option of 0 takes the default chunk", .run = sChunkZero },
    .{ .name = "a source in a field the operation does not declare binary is refused, unsent", .run = sUndeclared },
    .{ .name = "a source that changes, says more than it has, or is spent is refused", .run = sSources },
};

test "binary: session" {
    const found = sessionsFound();
    if (nothing(slots())) return noSlot();
    if (0 == found.len) return lacking("session", "this SDK declares no upload session");
    defer cleanup();
    sfound = found;
    const write = slots().write;
    hw = if (0 < write.items.len) write.items[0] else null;

    var ran: usize = 0;
    var failed: usize = 0;
    for (found) |ref| {
        for (SESSION_CASES) |c| {
            const named = std.mem.startsWith(u8, c.name, "send() names");
            if (named == has(pluginOf(ref)) or (eql(c.name, HELD_CASE) and 0 == sessionArgs(ref).len)) continue;
            ran += 1;
            sfault = "";
            spatches.clearRetainingCapacity();
            sreads = 0;
            c.run(ref) catch |e| {
                failed += 1;
                std.debug.print("binary: FAILED {s} ({s}): {s}: {s}\n", .{ ref.entity, ref.dialect, c.name, @errorName(e) });
                continue;
            };
            std.debug.print("binary: ok {s} ({s}): {s}\n", .{ ref.entity, ref.dialect, c.name });
        }
    }
    std.debug.print("binary: session ran {d} case(s), {d} failed\n", .{ ran, failed });
    try std.testing.expectEqual(@as(usize, 0), failed);
}
