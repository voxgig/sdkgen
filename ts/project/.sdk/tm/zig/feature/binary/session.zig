// An upload session's driver: send() is a loop over the entity's own
// operations, reading the offset and appending from it in chunks, each one
// run of the pipeline; the dialect's plugin says what goes on the wire. It
// names no plugin and opens no file: a source opens itself.

const std = @import("std");
const h = @import("../../core/helpers.zig");
const errmod = @import("../../core/error.zig");
const binary = @import("../../core/binary.zig");
const control = @import("../../core/control.zig");
const transfer = @import("../../core/transfer.zig");
const types = @import("../../core/types.zig");
const feature = @import("../binary.zig");
const origin = @import("../../utility/origin.zig");

const Value = h.Value;
const Context = types.Context;
const SdkError = errmod.ProjectNameError;
const BinarySource = binary.BinarySource;
const SessionCall = binary.SessionCall;
const SessionState = binary.SessionState;
const SessionToken = control.SessionToken;
const BinaryCtrl = control.BinaryCtrl;
const SessionPlugin = feature.SessionPlugin;
const Sha256 = std.crypto.hash.sha2.Sha256;
const B64 = std.base64.standard.Encoder;

const CHUNK: u64 = 8388608;

const ATTEMPTS: u64 = 5;

const PROGRESS_INTERVAL_MS: i64 = 100;

// The least a server may hold an append to while more than that is left.
const APPEND_FLOOR: u64 = 1024;

const READ_CHUNK: usize = 65536;

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}

fn mk(code: []const u8, msg: []const u8) *SdkError {
    return SdkError.make(code, msg);
}

fn gone(status: i64) *SdkError {
    const e = mk("binary_session_expired", fmt("The upload session is gone (HTTP {d}): it expired or was " ++
        "abandoned; open a new one.", .{status}));
    e.status = status;
    return e;
}

fn conflict(why: []const u8) *SdkError {
    const e = mk("binary_session_conflict", fmt("The session {s}.", .{why}));
    e.status = 409;
    return e;
}

fn unfit() *SdkError {
    return conflict("answered an offset or a length that does not fit a safe integer");
}

fn spent() *SdkError {
    return mk("binary_source_spent", "A stream source is read once: an append that failed after its bytes " ++
        "left cannot be sent again. Send a source that can be read again (bytes or a file) to resume.");
}

fn invalid(why: []const u8) *SdkError {
    return mk("binary_resume_invalid", fmt("The resume token {s}.", .{why}));
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

// A whole number of bytes a caller passes as an option.
fn wholeOption(v: Value) ?u64 {
    return switch (v) {
        .integer => |i| if (0 <= i) @intCast(i) else null,
        .float => |f| if (std.math.isFinite(f) and @floor(f) == f and 0 <= f and f < 18446744073709551616.0) @intFromFloat(f) else null,
        else => null,
    };
}

fn digest(hash: Sha256) []const u8 {
    var copy = hash;
    var out: [Sha256.digest_length]u8 = undefined;
    copy.final(&out);
    const text = h.A().alloc(u8, B64.calcSize(out.len)) catch return "";
    return B64.encode(text, &out);
}

fn digestForm(text: []const u8) bool {
    if (44 != text.len or text[43] != '=') return false;
    for (text[0..43]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '/') return false;
    }
    return true;
}

// A running SHA-256 of a source's bytes from its start: `base` holds the
// bytes the server has acknowledged, `run` those read in order beyond them.
// A hash state is a plain value, so a copy of it is a copy of the state.
const Prefix = struct {
    base: Sha256 = Sha256.init(.{}),
    run: Sha256 = Sha256.init(.{}),
    at: u64 = 0,
    run_at: u64 = 0,

    fn feed(self: *Prefix, at: u64, chunk: []const u8) void {
        if (at <= self.run_at and self.run_at < at + chunk.len) {
            self.run.update(chunk[@intCast(self.run_at - at)..]);
            self.run_at = at + chunk.len;
        }
    }

    // The digest moves to a stated offset; false when the bytes up to it
    // cannot be read again.
    fn settle(self: *Prefix, cursor: *Cursor, offset: u64) bool {
        if (offset != self.run_at) {
            if (!cursor.replayable) return false;
            const from = if (offset < self.at) 0 else self.at;
            self.run = if (0 == from) Sha256.init(.{}) else self.base;
            self.run_at = from;
            const reader = switch (cursor.source.openAt(from)) {
                .err => return false,
                .ok => |r| r,
            };
            defer reader.close();
            const buf = h.A().alloc(u8, READ_CHUNK) catch return false;
            while (self.run_at < offset) {
                const want: usize = @intCast(@min(@as(u64, buf.len), offset - self.run_at));
                const n = switch (reader.read(buf[0..want])) {
                    .err => return false,
                    .n => |n| n,
                };
                if (0 == n) break;
                self.run.update(buf[0..n]);
                self.run_at += n;
            }
            if (offset != self.run_at) return false;
        }
        self.base = self.run;
        self.at = offset;
        return true;
    }
};

// The bytes of a source from an offset, one attempt each. A source that can
// be read again opens there afresh; a stream is read once, by every slice in
// turn, and is spent the moment a slice it fed fails.
const Cursor = struct {
    source: BinarySource,
    replayable: bool,
    prefix: ?*Prefix = null,
    reader: ?binary.Reader = null,
    at: u64 = 0,
    failed: bool = false,

    fn slice(self: *Cursor, start: u64, length: u64) BinarySource {
        const s = h.A().create(Slice) catch unreachable;
        s.* = .{ .cursor = self, .start = start, .length = length };
        var src = BinarySource.bytes("", null, self.source.ty);
        // No release of its own: a request's end never ends the caller's stream.
        src.content = .{
            .ptr = @ptrCast(s),
            .kind = "bytes",
            .size = length,
            .replayable = self.replayable,
            .openFn = Slice.open,
        };
        return src;
    }

    // No append reads a source that declares no bytes: what it gives is seen here.
    fn checkEmpty(self: *Cursor) ?*SdkError {
        if (0 != (self.source.knownSize() orelse 1)) return null;
        const reader = switch (self.source.openAt(0)) {
            .err => |e| return e,
            .ok => |rd| rd,
        };
        var one: [1]u8 = undefined;
        const got = reader.read(&one);
        if (self.replayable) reader.close() else self.reader = reader;
        return switch (got) {
            .err => |e| e,
            .n => null,
        };
    }

    // The caller's source is let go: its reader closed, and a source never
    // read released.
    fn release(self: *Cursor) void {
        if (self.reader) |r| r.close();
        self.reader = null;
        self.failed = true;
        self.source.release();
    }
};

// One append's share of a source.
const Slice = struct {
    cursor: *Cursor,
    start: u64,
    length: u64,
    left: u64 = 0,
    inner: ?binary.Reader = null,

    fn open(p: *anyopaque) binary.OpenResult {
        const self: *Slice = @ptrCast(@alignCast(p));
        const c = self.cursor;
        const r = h.A().create(Slice) catch unreachable;
        r.* = .{ .cursor = c, .start = self.start, .length = self.length, .left = self.length };
        if (c.replayable) {
            r.inner = switch (c.source.openAt(self.start)) {
                .err => |e| return .{ .err = e },
                .ok => |rd| rd,
            };
        } else {
            if (null == c.reader) {
                c.reader = switch (c.source.openAt(self.start)) {
                    .err => |e| return .{ .err = e },
                    .ok => |rd| rd,
                };
                c.at = self.start;
            }
            if (c.failed or self.start != c.at) return .{ .err = spent() };
        }
        return .{ .ok = .{ .ptr = @ptrCast(r), .readFn = read, .closeFn = close } };
    }

    fn read(p: *anyopaque, buf: []u8) binary.ReadResult {
        const self: *Slice = @ptrCast(@alignCast(p));
        const c = self.cursor;
        if (0 == self.left) {
            close(p);
            return .{ .n = 0 };
        }
        // A read of nothing answers nothing, before any check.
        if (0 == buf.len) return .{ .n = 0 };
        const reader = (if (c.replayable) self.inner else c.reader) orelse return .{ .err = spent() };
        const want: usize = @intCast(@min(@as(u64, buf.len), self.left));
        const n = switch (reader.read(buf[0..want])) {
            .err => |e| return .{ .err = e },
            .n => |n| n,
        };
        if (0 == n) {
            return .{ .err = mk("binary_source_refused", fmt("The source ended {d} bytes before the size the " ++
                "session was given.", .{self.left})) };
        }
        const at = self.start + self.length - self.left;
        if (c.prefix) |pre| pre.feed(at, buf[0..n]);
        self.left -= n;
        if (!c.replayable) c.at += n;
        return .{ .n = n };
    }

    fn close(p: *anyopaque) void {
        const self: *Slice = @ptrCast(@alignCast(p));
        if (self.inner) |r| r.close();
        self.inner = null;
    }
};

fn pluginName(dialect: []const u8) []const u8 {
    if (eql(dialect, "tus")) return "session-tus";
    if (eql(dialect, "ietf")) return "session-rufh";
    return "session";
}

fn dialectOf(core: *feature.Core, dialect: []const u8) ?SessionPlugin {
    if (eql(dialect, "tus")) return core.plugins.session_tus;
    if (eql(dialect, "ietf")) return core.plugins.session_rufh;
    return null;
}

fn originText(url: []const u8) ?[]const u8 {
    const o = transfer.originOf(url) orelse return null;
    return fmt("{s}://{s}", .{ o.scheme, o.host });
}

// The URL is on an origin the entity's operations go to: the client's base, or
// a server that one of them declares.
fn ownOrigin(ctx: *Context, entity: []const u8, url: []const u8) bool {
    const declared = h.olist();
    for (h.items_vec(h.getpath(&.{ "entity", entity, "op" }, ctx.config))) |op| {
        const points = h.getp(op.v, "points");
        if (points != .array) continue;
        for (points.array.data.items) |point| {
            const servers = h.getp(point, "servers");
            if (servers != .array) continue;
            for (servers.array.data.items) |server| declared.array.append(h.vstr(origin.server_url(ctx, server).url)) catch {};
        }
    }
    return origin.api_origin(ctx, url, h.jo(&.{.{ "origins", declared }}));
}

// The API's own origin, or a host the hosts option names.
fn reachable(ctx: *Context, own: bool, url: []const u8) bool {
    if (own) return true;
    const to = transfer.originOf(url) orelse return false;
    for (transfer.transferHosts(ctx)) |name| {
        if (eql(name, to.hostname) or eql(name, to.host)) return true;
    }
    return false;
}

fn userinfo(url: []const u8) bool {
    const sep = std.mem.indexOf(u8, url, "://") orelse return false;
    const rest = url[sep + 3 ..];
    const authority = rest[0 .. std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len];
    return std.mem.indexOfScalar(u8, authority, '@') != null;
}

fn httpUrl(url: []const u8) bool {
    const o = transfer.originOf(url) orelse return false;
    return eql(o.scheme, "http") or eql(o.scheme, "https");
}

// A plain value of the record as text: a whole number or a string.
fn recordWhole(record: Value, key: []const u8) ?u64 {
    return wholeOption(h.getp(record, key));
}

fn matchText(v: Value) ?[]const u8 {
    return switch (v) {
        .string => |s| s,
        .integer, .float, .number_string, .bool => h.jsonify_compact(v),
        else => null,
    };
}

// A create of a session entity says where the session is.
pub fn done(ctx: *Context) void {
    if (!eql(ctx.op.name, "create")) return;
    const entity = ctx.entity orelse return;
    const state = entity.sessionState() orelse return;
    const result = ctx.result orelse return;
    if (result.status < 200 or 300 <= result.status) return;
    const spec = ctx.spec orelse return;
    state.origin = originText(spec.url);
    const location = transfer.header(result.headers, "location");
    if (0 == location.len) return;
    state.location = transfer.joinUrl(spec.url, location);
    const at = state.location orelse return;
    // The session keeps this URL, so its mask outlives the call that met it.
    if (transfer.crossOrigin(spec.url, at)) capability(ctx, at, &.{});
}

// A session URL and a record name are capabilities: a secret of the client
// from the moment a token holds them.
fn capability(ctx: *Context, url: []const u8, match: []const control.MatchPair) void {
    const util = @import("../../core/utility.zig");
    if (0 < url.len) {
        for (transfer.capabilityForms(ctx, url)) |form| util.clean_add_util(ctx, form);
    }
    for (match) |m| util.clean_add_util(ctx, m.value);
}

pub fn token(_: *anyopaque, call: SessionCall) SessionToken {
    const state = call.state;
    const record = call.entity.data(null);
    var pairs: std.ArrayList(control.MatchPair) = .empty;
    const put = struct {
        fn f(out: *std.ArrayList(control.MatchPair), key: []const u8, value: []const u8) void {
            for (out.items) |*m| {
                if (eql(m.key, key)) {
                    m.value = value;
                    return;
                }
            }
            out.append(h.A(), .{ .key = key, .value = value }) catch {};
        }
    }.f;
    if (matchText(h.getp(record, "id"))) |id| put(&pairs, "id", id);
    const mtch = call.entity.matchv(null);
    if (mtch == .object) {
        var it = mtch.object.iterator();
        while (it.next()) |kv| {
            if (matchText(kv.value_ptr.*)) |v| put(&pairs, kv.key_ptr.*, v);
        }
    }
    control.sortPairs(pairs.items);
    const tok: SessionToken = .{
        .entity = call.entity_name,
        .dialect = call.def.dialect,
        .match = pairs.items,
        .offset = state.offset orelse 0,
        .size = state.size orelse recordWhole(record, "size"),
        .url = state.location orelse "",
        .sha256 = if (state.offset != null) (state.sha256 orelse "") else "",
        .refused = state.refused,
    };
    capability(call.ctx, tok.url, tok.match);
    return tok;
}

// A token, checked whole, makes `call`'s fresh instance the session it names.
pub fn @"resume"(_: *anyopaque, call: SessionCall, given: *const SessionToken) ?*SdkError {
    const tok = given;
    const ctx = call.ctx;
    if (!eql(call.entity_name, tok.entity) or !eql(call.def.dialect, tok.dialect)) {
        return invalid("is for another entity or dialect");
    }
    if (tok.size) |size| {
        if (size < tok.offset) return invalid("holds an offset past its size");
    }
    if (0 < tok.sha256.len and !digestForm(tok.sha256)) return invalid("holds a digest that is not a SHA-256 value");
    if (tok.refused != null) return invalid("is of an upload that was refused: open a new one");
    if (0 < tok.url.len) {
        if (!httpUrl(tok.url)) return invalid("holds a session URL that is not http or https");
        if (userinfo(tok.url)) return invalid("holds a session URL with credentials in it");
        if (!reachable(ctx, ownOrigin(ctx, call.entity_name, tok.url), tok.url)) return invalid("holds a session URL on an origin this client does not reach");
    }
    capability(ctx, tok.url, tok.match);

    const record = h.omap();
    for (tok.match) |m| h.setp(record, h.A().dupe(u8, m.key) catch m.key, h.vstr(h.A().dupe(u8, m.value) catch m.value));
    _ = call.entity.matchv(record);
    _ = call.entity.data(record);
    const state = call.state;
    state.* = .{
        .offset = tok.offset,
        .size = tok.size,
        .sha256 = if (0 < tok.sha256.len) (h.A().dupe(u8, tok.sha256) catch null) else null,
        .location = if (0 < tok.url.len) (h.A().dupe(u8, tok.url) catch null) else null,
        .origin = originText(tok.url),
        .resumed = true,
    };
    return null;
}

// The last append's answer, stating the whole size, completes the upload
// unless the dialect signals completion and the answer denies it: one that
// omits Upload-Complete counts.
fn lastCompletes(signals: bool, confirms: ?bool) bool {
    return !signals or confirms != false;
}

const First = struct { offset: u64, size: ?u64, limit: ?u64, complete: ?bool };

const Read = union(enum) { ok: First, err: *SdkError };

// One send(): the loop's own state, beside what it was given.
const Run = struct {
    call: SessionCall,
    plugin: SessionPlugin,
    cursor: *Cursor,
    ctrl: BinaryCtrl,
    attempts: u64,
    chunk: u64,
    signals: bool,
    size: u64 = 0,
    offset: u64 = 0,
    acked: u64 = 0,
    sent: u64 = 0,
    failures: u64 = 0,
    rewinds: u64 = 0,
    complete: bool = false,
    attempt: u32 = 1,
    last_report: ?i64 = null,

    // The caller's progress reports and never changes the outcome: zig's
    // callback answers nothing, so there is nothing of it to discard.
    fn report(self: *Run, final: bool) void {
        const progress = self.ctrl.progress orelse return;
        const now = h.now_ms();
        if (!final and self.last_report != null and now - self.last_report.? < PROGRESS_INTERVAL_MS) return;
        self.last_report = now;
        progress.call(progress.ptr, .{
            .slot = "",
            .direction = "write",
            .count = self.offset,
            .total = self.size,
            .attempt = self.attempt,
            .restarted = 1 < self.attempt,
        });
    }

    fn cancelled(self: *Run) bool {
        if (control.signal_cancelled(h.getp(self.ctrl.ctrl, "signal"))) return true;
        const c = self.ctrl.cancel orelse return false;
        return c.load(.seq_cst);
    }

    fn transferOf(self: *Run, phase: []const u8, headers: []const [2][]const u8) *control.Transfer {
        const t = feature.quietTransfer(self.ctrl);
        const wire = h.A().create(control.SessionWire) catch unreachable;
        wire.* = .{ .dialect = self.plugin.dialect, .phase = phase, .headers = headers };
        t.session = wire;
        return t;
    }

    fn readOffset(self: *Run) Read {
        const t = self.transferOf("offset", self.plugin.offsetHeaders());
        if (self.call.runOp(self.call.def.offset, self.ctrl.ctrl, .{ .transfer = t })) |e| {
            return .{ .err = if (404 == e.status or 410 == e.status) gone(e.status) else e };
        }
        const answer = t.session.?.answer;
        const record = self.call.entity.data(null);
        const told = self.plugin.offsetOf(answer);
        const length = self.plugin.sizeOf(answer);
        if (told == .unfit or length == .unfit) return .{ .err = unfit() };
        return .{ .ok = .{
            .offset = if (told == .value) told.value else recordWhole(record, "offset") orelse 0,
            .size = if (length == .value) length.value else recordWhole(record, "size"),
            .limit = if (self.plugin.limitOf) |f| f(answer) else null,
            .complete = if (self.plugin.completeOf) |f| f(answer) else null,
        } };
    }

    fn append(self: *Run, t: *control.Transfer, length: u64) ?*SdkError {
        const body = self.cursor.slice(self.offset, length);
        t.total = length;
        const sources = h.A().alloc(binary.SourceEntry, 1) catch unreachable;
        sources[0] = .{ .name = binary.RAW_BODY, .source = body };
        return self.call.runOp(self.call.def.append, self.ctrl.ctrl, .{ .sources = sources, .transfer = t });
    }

    // An offset the server states: whole, within what was sent and the
    // size; one behind what it acknowledged is a rewind, which no later
    // success forgives.
    fn stated(self: *Run, told: u64) ?*SdkError {
        if (self.size < told or @max(self.sent, self.acked) < told) {
            return conflict("answered an offset past the bytes sent or the size of the upload");
        }
        if (told < self.acked) {
            self.rewinds += 1;
            if (self.attempts <= self.rewinds) {
                return conflict("moved its offset back behind bytes it had acknowledged, more often than the " ++
                    "attempts option allows");
            }
        }
        self.acked = @max(self.acked, told);
        return null;
    }

    fn settle(self: *Run, at: u64) void {
        self.offset = at;
        const state = self.call.state;
        state.offset = at;
        state.sha256 = null;
        if (self.cursor.prefix) |pre| {
            if (pre.settle(self.cursor, at)) state.sha256 = digest(pre.base) else self.cursor.prefix = null;
        }
    }

    // The server's word completes an upload at its last byte, and refuses one before it.
    fn judge(self: *Run, said: ?bool) ?*SdkError {
        if (said == true and self.offset < self.size) return conflict("marked the upload complete before its last byte");
        self.complete = self.offset == self.size and (!self.signals or said == true);
        return null;
    }

    fn reread(self: *Run) ?*SdkError {
        const read = switch (self.readOffset()) {
            .err => |e| return e,
            .ok => |r| r,
        };
        if (self.stated(read.offset)) |e| return e;
        self.settle(read.offset);
        return self.judge(read.complete);
    }

    // A source that can be read from its start must begin with the bytes the
    // session already holds, as far as a digest of them was kept.
    fn verify(self: *Run, offset: u64) ?*SdkError {
        const state = self.call.state;
        const pre = h.A().create(Prefix) catch unreachable;
        pre.* = .{};
        self.cursor.prefix = pre;
        if (state.sha256) |kept| {
            if (state.offset) |at| {
                if (self.cursor.replayable) {
                    if (!pre.settle(self.cursor, at) or !eql(kept, digest(pre.base))) {
                        return mk("binary_resume_invalid", fmt("The source is not the file the session holds: " ++
                            "its first {d} bytes differ.", .{at}));
                    }
                }
            }
        }
        self.settle(offset);
        return null;
    }

    fn go(self: *Run, opts: Value) ?*SdkError {
        const state = self.call.state;
        if (state.refused) |status| {
            return conflict(fmt("ended with HTTP {d} and takes no more bytes: open a new one", .{status}));
        }
        const first = switch (self.readOffset()) {
            .err => |e| return e,
            .ok => |r| r,
        };
        const known = [_]?u64{ wholeOption(h.getp(opts, "size")), self.cursor.source.knownSize(), state.size, first.size };
        var size: ?u64 = null;
        for (known) |k| {
            const n = k orelse continue;
            if (size == null) size = n;
            if (n != size.?) {
                return if (state.resumed)
                    mk("binary_resume_invalid", "The source is not the file the session holds: their sizes differ.")
                else
                    mk("binary_source_refused", "The source's size, the size option and the session's size do not agree.");
            }
        }
        self.size = size orelse return mk("binary_source_refused", "send() needs the size of what it sends: give a " ++
            "source that knows it, or the size option.");
        if (self.size < first.offset) return conflict("answered an offset past the size of the upload");
        if (first.limit) |lim| {
            if (lim < APPEND_FLOOR and lim < self.size - first.offset) {
                return conflict(fmt("limits an append to {d} bytes, below the least this SDK sends ({d})", .{ lim, APPEND_FLOOR }));
            }
            self.chunk = @min(self.chunk, lim);
        }
        state.size = self.size;

        if (self.verify(first.offset)) |e| return e;
        if (self.cursor.checkEmpty()) |e| return e;

        self.acked = first.offset;
        self.sent = first.offset;
        if (self.judge(first.complete)) |e| return e;

        while (!self.complete) {
            const length = @min(self.chunk, self.size - self.offset);
            const end = self.offset + length;
            const final = end == self.size;
            self.sent = @max(self.sent, end);
            const t = self.transferOf("append", self.plugin.appendHeaders(self.offset, length, final));
            const failed = self.append(t, length);
            const answer = t.session.?.answer;
            const confirms: ?bool = if (self.plugin.completeOf) |f| f(answer) else null;
            if (failed) |e| {
                if (eql(e.code, "request_aborted") or self.cancelled()) return e;
                // The upload is whole, and what it was for refused it: no append changes that.
                if (400 <= e.status and confirms == true) {
                    state.refused = e.status;
                    return e;
                }
                if (404 == e.status or 410 == e.status) return gone(e.status);
                if (!self.cursor.replayable) {
                    self.cursor.failed = true;
                    return if (eql(e.code, "binary_source_spent")) e else spent();
                }
                self.failures += 1;
                self.attempt += 1;
                if (self.attempts <= self.failures) return e;
                if (self.reread()) |x| return x;
                continue;
            }

            const moved: u64 = switch (self.plugin.offsetOf(answer)) {
                .unfit => return unfit(),
                .value => |v| v,
                .absent => blk: {
                    // An answer that says only whether the upload is complete took the whole append.
                    if (!final and confirms != null) break :blk end;
                    if (!(self.signals and final)) return conflict("answered an append without the offset it reached");
                    if (confirms != true) {
                        if (self.reread()) |x| return x;
                        if (!self.complete) return conflict("did not confirm the upload complete");
                        break;
                    }
                    break :blk self.size;
                },
            };
            const was = self.offset;
            if (self.stated(moved)) |e| return e;
            self.settle(moved);
            if (confirms == true) {
                if (self.judge(confirms)) |e| return e;
            }
            if (final and self.offset == self.size) {
                if (lastCompletes(self.signals, confirms)) {
                    self.complete = true;
                } else {
                    if (self.reread()) |x| return x;
                    if (!self.complete) return conflict("did not confirm the upload complete");
                }
            } else if (self.offset <= was) {
                self.failures += 1;
                self.attempt += 1;
                if (self.attempts <= self.failures) {
                    return conflict("took no bytes of an append, more often than the attempts option allows");
                }
                continue;
            } else {
                self.failures = 0;
            }
            self.report(false);
        }

        self.report(true);
        return null;
    }
};

// A session URL is a capability and no request follows it. One on another
// origin refuses the session unless the hosts option names its host.
fn origins(ctx: *Context, state: *SessionState) ?*SdkError {
    const location = state.location orelse return null;
    const own = if (state.origin) |held| !transfer.crossOrigin(held, location) else false;
    if (!reachable(ctx, own, location)) {
        return mk("binary_redirect_refused", "The upload session is on another origin, which no append reaches " ++
            "unless the binary feature's hosts option names it.");
    }
    return null;
}

// The whole source, from the offset the server holds. Every way out lets the
// caller's source go.
pub fn send(p: *anyopaque, call: SessionCall, source: BinarySource, opts: Value, ctrl: BinaryCtrl) ?*SdkError {
    const core: *feature.Core = @ptrCast(@alignCast(p));
    const cursor = h.A().create(Cursor) catch unreachable;
    cursor.* = .{ .source = source, .replayable = source.replayable() };
    defer cursor.release();

    const plugin = dialectOf(core, call.def.dialect) orelse
        return binary.plugin_inactive("send()", pluginName(call.def.dialect));
    if (!core.allows("write")) return feature.denied("write");
    if (origins(call.ctx, call.state)) |e| return e;

    const session = h.getp(core.options, "session");
    var run: Run = .{
        .call = call,
        .plugin = plugin,
        .cursor = cursor,
        .ctrl = ctrl,
        .attempts = transfer.numericOption(h.getp(session, "attempts"), ATTEMPTS, 1),
        .chunk = transfer.numericOption(h.getp(opts, "chunk"), transfer.numericOption(h.getp(session, "chunk"), CHUNK, 1), 1),
        .signals = plugin.completeOf != null,
    };
    return run.go(opts);
}
