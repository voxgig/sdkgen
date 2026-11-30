// Every binary slot this SDK has, moved through the binary feature. This
// target ships no transport, so the listener is a system.fetch: it reads an
// upload's body function to its end, honours ranges and validators, serves
// digests and a file name, answers a body as a function of chunks, and
// misbehaves when a case asks it to. The slots come from the client's own
// config; the entities from the generated table beside this file.

const std = @import("std");
const sdk = @import("sdk");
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
    const method = h.get_str(fetchdef, "method") orelse "GET";
    const headers = h.getp(fetchdef, "headers");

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
            // A whole body, as a transport that reads one returns it.
            const out = answer(206, "Partial Content", out_headers);
            h.setp(out, "body", h.vstr(part));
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

fn client(opts: Value, sdkopts: Value) *sdk.SDK {
    const binary = h.jo(&.{.{ "active", h.vbool(true) }});
    merge(binary, opts);
    const all = h.jo(&.{
        .{ "base", h.vstr(BASE) },
        .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(&fetch_anchor), fetchCall) }}) },
        .{ "feature", h.jo(&.{.{ "binary", binary }}) },
    });
    merge(all, sdkopts);
    return switch (sdk.SDK.new(all)) {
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

fn params(point: Value) Value {
    const out = h.omap();
    for (items(h.getp(point, "parts"))) |part| {
        if (part != .string) continue;
        const s = part.string;
        if (2 < s.len and s[0] == '{' and s[s.len - 1] == '}') h.setp(out, s[1 .. s.len - 1], h.vstr("p1"));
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

fn slots() Found {
    var out: Found = .{};
    const entmap = h.getp(sdk.make_config(), "entity");
    for (keys(entmap)) |ename| {
        const ops = h.getp(h.getp(entmap, ename), "op");
        for (keys(ops)) |opname| {
            for (items(h.getp(h.getp(ops, opname), "points"))) |point| {
                const slot = h.get_str(h.getp(point, "select"), "$action") orelse "";
                const one = Slot{ .entity = ename, .slot = slot, .op = opname, .point = point };
                const res = h.getp(point, "response");
                const body = h.getp(point, "body");
                const writes = eql(opname, "update") or eql(opname, "patch") or eql(opname, "create");
                if (eql(opname, "load") and eql(h.get_str(res, "kind") orelse "", "raw") and isTrue(h.getp(res, "binary"))) {
                    out.read.append(A(), one) catch {};
                }
                if (writes and eql(h.get_str(body, "kind") orelse "", "raw") and isTrue(h.getp(body, "binary"))) {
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
    return out;
}

fn has(plugin: []const u8) bool {
    const p = bf.table.plugins();
    if (eql(plugin, "stream")) return p.stream != null;
    if (eql(plugin, "fs")) return p.fs != null;
    return p.digest != null;
}

fn ent(c: *sdk.SDK, s: Slot) !ents.CodecEntity {
    const e = ents.entity(c, s.entity) orelse return error.NoEntity;
    e.set(e.ptr, params(s.point));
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

fn tmpdir() []const u8 {
    tmp_count += 1;
    var bytes: [6]u8 = undefined;
    h.IO().randomSecure(&bytes) catch @panic("no random bytes");
    const hex = std.fmt.bytesToHex(bytes, .lower);
    const dir = fmt(".zig-cache/tmp/binary-test-{s}-{d}", .{ &hex, tmp_count });
    Dir.cwd().createDirPath(h.IO(), dir) catch @panic("a scratch directory");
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
    put_stream,
    stream_source_inactive,
    multipart,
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
    add(out, s, .max_buffer, "past maxBuffer is refused in memory");
    add(out, s, .max_buffer_counted, "past maxBuffer with no declared length is refused as it arrives");
    add(out, s, .digest_mismatch, "a digest that does not match fails closed");
    add(out, s, .sha512, "a SHA-512 Content-Digest is verified");
    add(out, s, .require_digest, "requireDigest refuses a file with no digest");
    add(out, s, .read_denied, "read: false refuses before any request");
    add(out, s, .progress, "progress reports the count, and once at the end");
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
        add(out, s, .save_failed, "a failed save leaves no partial file");
        add(out, s, .save_max_bytes, "an undeclared length past maxBytes fails, and leaves no partial file");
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
    if (has("stream")) {
        add(out, s, .put_stream, "put() streams a source once, and refuses it spent");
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
            const e = try ent(client(none, h.jo(&.{.{ "maxBuffer", h.vnum(100) }})), s);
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
            const e = try ent(client(h.jo(&.{.{ "requireDigest", h.vbool(true) }}), none), s);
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
            const e = try ent(client(h.jo(&.{.{ "maxBytes", h.vnum(100) }}), none), s);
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
            } else try okOf(cl.Binary().stream(sdk.binary.bytesReader(data), null, "part.bin", null));
            const e = ents.entity(cl, s.entity) orelse return error.NoEntity;
            const sources = [_]sdk.SourceEntry{.{ .name = field, .source = src }};
            _ = try okOf(e.op(e.ptr, s.op, opArgs(s), none, .{ .sources = &sources }));
            const body = arrivals.items[0].body;
            try check(std.mem.indexOf(u8, body, "filename=\"part.bin\"") != null, "no file name");
            try check(std.mem.indexOf(u8, body, data) != null, "no content");
        },
    }
}

test "binary: slots move through the feature" {
    var found = slots();
    var all: std.ArrayList(Case) = .empty;
    for (found.read.items) |s| {
        readCases(&all, s);
        media.append(A(), .{ .url = urlOf(s.point), .media = h.get_str(h.getp(s.point, "response"), "media") orelse "" }) catch {};
    }
    for (found.write.items) |s| writeCases(&all, s);
    if (has("fs") or has("stream")) {
        for (found.multipart.items) |s| {
            all.append(A(), .{ .name = fmt("{s}: a multipart body streams its file part", .{s.label()}), .slot = s, .which = .multipart }) catch {};
        }
    }
    _ = &found;
    // An SDK built with every feature need not declare a binary slot; the
    // binary lane requires the `ran` line, so a skip there still fails it.
    if (0 == all.items.len) {
        std.debug.print("binary: skipped, this SDK declares no binary slot\n", .{});
        return error.SkipZigTest;
    }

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
    try std.testing.expectEqualStrings("sha-512", bf.offered_digest("sha-256=:A=:,sha-512=:B=:").?.algorithm);
    try std.testing.expect(bf.offered_digest("md5=:AAA=:") == null);
}
