// Shared feature-test harness (mirrors the fh* helpers in tm/go/test/
// feature_test.go and tm/rust/tests/common/mod.rs). Feature behaviour is
// unit-tested by driving each feature through a faithful miniature of the
// real operation pipeline against a configurable mock transport — the same
// hook order and short-circuit rules as the generated entity op code, but
// with no live server and no API-specific fixtures.
//
// This file holds NO `test {}` blocks: it is `@import`ed by the behaviour
// suites (feature_test.zig, pipeline_test.zig, primary_utility_test.zig), so
// it must not add test cases of its own. Everything allocates from the
// process arena (h.A()) exactly like the rest of the SDK, so the zig test
// allocator's leak checks never see harness data.

const std = @import("std");
const sdk = @import("sdk");

pub const h = sdk.h;
pub const Value = sdk.Value;
pub const Fetcher = sdk.Fetcher;
pub const Context = sdk.Context;
pub const SdkError = sdk.h.SdkError;
pub const E = sdk.h.E;

fn vnull() Value {
    return Value{ .null = {} };
}

// A live client over `opts`, given a plain base where they name none, so a
// server variable of the API's own URL cannot refuse it, and auth switched off
// where they set no credential, so neither can the credential its scheme needs.
pub fn live_client(opts: Value) *sdk.SDK {
    const o: Value = if (opts == .object) opts else h.omap();
    if (h.getp(o, "base") != .string) h.setp(o, "base", h.vstr("http://localhost:8080"));
    if (!credentialed(o) and h.getp(o, "auth") == .null) h.setp(o, "auth", auth_off());
    return switch (sdk.SDK.new(at_path(o))) {
        .ok => |client| client,
        .err => |e| std.debug.panic("{s}", .{e.msg}),
    };
}

/// The auth option of a client that sends no credential.
pub fn auth_off() Value {
    return h.jo(&.{.{ "active", h.vbool(false) }});
}

/// Whether the options set a credential any scheme of the API binds.
pub fn credentialed(opts: Value) bool {
    const schemes = h.getp(sdk.make_config(), "schemes");
    if (schemes != .array) return false;
    for (schemes.array.data.items) |s| {
        const slots = h.getp(s, "slot");
        if (slots != .object) continue;
        var it = slots.object.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.* != .string) continue;
            const set = sdk.option.walk(opts, id_home(kv.value_ptr.string));
            if (set == .string and 0 < set.string.len) return true;
        }
    }
    return false;
}

/// The scheme a client of these options sends its credential by, were its
/// auth on: the one they choose, else the API's primary; null where the API
/// declares none.
pub fn scheme_of(opts: Value) Value {
    const scope = h.omap();
    if (opts == .object) {
        for ([_][]const u8{ "auth", "server", "base" }) |key| {
            if (opts.object.get(key)) |val| h.setp(scope, key, h.clone(val));
        }
    }
    const auth = h.getp(scope, "auth");
    if (auth == .object) h.del_prop(auth, h.vstr("active"));
    return sdk.option.scheme(sdk.test_sdk(vnull(), at_path(scope)).get_root_ctx());
}

pub fn kind_of(scheme: Value) []const u8 {
    return h.get_str(scheme, "kind") orelse "";
}

/// These options with `key` at the option the first slot of their scheme
/// binds, and `pass` at a Basic password's or a signing secret's.
pub fn bound(opts: Value, key: ?[]const u8, pass: ?[]const u8) Value {
    const out = h.omap();
    if (opts == .object) {
        var it = opts.object.iterator();
        while (it.next()) |kv| h.setp(out, kv.key_ptr.*, kv.value_ptr.*);
    }
    const scheme = scheme_of(out);
    if (key) |k| {
        if (sdk.option.slot_id(scheme, null)) |id| sdk.option.place(out, id_home(id), h.vstr(k));
    }
    if (pass) |p| {
        if (sdk.option.slot_id(scheme, "pass") orelse sdk.option.slot_id(scheme, "secret")) |id| {
            sdk.option.place(out, id_home(id), h.vstr(p));
        }
    }
    return out;
}

/// Where a test sets the option of an id: the generator's path for it.
pub fn id_home(id: []const u8) []const u8 {
    return home_of(sdk.option.path(id));
}

// ---- options ----------------------------------------------------------------

const Move = struct { from: []const u8, to: []const u8 };

fn deeper(_: void, a: Move, b: Move) bool {
    return std.mem.count(u8, a.from, ".") > std.mem.count(u8, b.from, ".");
}

// Each option the model sets elsewhere than the generator: from where, to
// where, deepest first.
fn moves(to_path: bool) []const Move {
    var out: std.ArrayList(Move) = .empty;
    for (sdk.option.OPTION) |*entry| {
        const home = entry.home orelse continue;
        out.append(h.A(), if (to_path) .{ .from = home, .to = entry.path } else .{ .from = entry.path, .to = home }) catch {};
    }
    std.mem.sort(Move, out.items, {}, deeper);
    return out.items;
}

/// Options a test writes at the generator's paths, at this SDK's model paths.
pub fn at_path(opts: Value) Value {
    return moved(opts, moves(true));
}

/// Options this SDK hands back, where the generator sets them.
pub fn at_home(opts: Value) Value {
    return moved(opts, moves(false));
}

/// Where this SDK's model sets what the generator sets at a path.
pub fn path_of(path: []const u8) []const u8 {
    return renamed(path, moves(true));
}

pub fn home_of(path: []const u8) []const u8 {
    return renamed(path, moves(false));
}

/// A client with features of a test's own: zig takes them beside the
/// options, so only the options move.
pub fn extended_client(opts: Value, extend: []const sdk.Feature) sdk.NewResult {
    return sdk.SDK.new_with(at_path(opts), extend);
}

fn renamed(path: []const u8, list: []const Move) []const u8 {
    var found: ?Move = null;
    for (list) |m| {
        const under = std.mem.startsWith(u8, path, m.from) and path.len > m.from.len and path[m.from.len] == '.';
        if (!std.mem.eql(u8, path, m.from) and !under) continue;
        if (found == null or m.from.len > found.?.from.len) found = m;
    }
    const m = found orelse return path;
    return std.mem.concat(h.A(), u8, &.{ m.to, path[m.from.len..] }) catch path;
}

fn named(item: Value) ?[]const u8 {
    const name = h.getp(item, "name");
    return if (name == .string) name.string else null;
}

fn str_less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

// Deepest first, each value leaves the maps it emptied and merges into a map
// already at its new path. A feature list is moved as the map it names.
fn moved(opts: Value, list: []const Move) Value {
    if (list.len == 0 or opts != .object) return opts;
    const out = h.clone(opts);
    const flist = h.getp(out, "feature");
    if (flist == .array) {
        const fmap = h.omap();
        for (flist.array.data.items) |item| {
            const name = named(item) orelse continue;
            const rest = h.clone(item);
            h.del_prop(rest, h.vstr("name"));
            h.setp(fmap, name, rest);
        }
        h.setp(out, "feature", fmap);
    }
    for (list) |m| {
        if (take(out, m.from)) |val| put(out, m.to, val);
    }
    if (flist == .array) {
        const fmap = h.to_map(h.getp(out, "feature"));
        const items = h.olist();
        var listed: std.ArrayList([]const u8) = .empty;
        for (flist.array.data.items) |item| {
            const name = named(item) orelse {
                items.array.append(item) catch {};
                continue;
            };
            listed.append(h.A(), name) catch {};
            items.array.append(held(fmap, name)) catch {};
        }
        var rest: std.ArrayList([]const u8) = .empty;
        if (fmap == .object) {
            var it = fmap.object.iterator();
            outer: while (it.next()) |kv| {
                for (listed.items) |name| {
                    if (std.mem.eql(u8, name, kv.key_ptr.*)) continue :outer;
                }
                rest.append(h.A(), kv.key_ptr.*) catch {};
            }
        }
        std.mem.sort([]const u8, rest.items, {}, str_less);
        for (rest.items) |name| items.array.append(held(fmap, name)) catch {};
        h.setp(out, "feature", items);
    }
    return out;
}

fn held(fmap: Value, name: []const u8) Value {
    const item = h.jo(&.{.{ "name", h.vstr(name) }});
    const given = h.getp(fmap, name);
    if (given == .object) {
        var it = given.object.iterator();
        while (it.next()) |kv| h.setp(item, kv.key_ptr.*, kv.value_ptr.*);
    }
    return item;
}

// The value at a path, removed with every map that held only it; null is a value.
fn take(node: Value, path: []const u8) ?Value {
    var keys: std.ArrayList([]const u8) = .empty;
    var split = std.mem.splitScalar(u8, path, '.');
    while (split.next()) |key| keys.append(h.A(), key) catch {};
    var chain: std.ArrayList(Value) = .empty;
    chain.append(h.A(), node) catch {};
    for (keys.items[0 .. keys.items.len - 1]) |key| {
        const at = chain.items[chain.items.len - 1];
        const next = if (at == .object) at.object.get(key) else null;
        if (next == null or next.? != .object) return null;
        chain.append(h.A(), next.?) catch {};
    }
    const last = chain.items[chain.items.len - 1];
    if (last != .object) return null;
    const removed = last.object.fetchOrderedRemove(keys.items[keys.items.len - 1]) orelse return null;
    var i = chain.items.len - 1;
    while (0 < i and chain.items[i].object.count() == 0) : (i -= 1) {
        _ = chain.items[i - 1].object.fetchOrderedRemove(keys.items[i - 1]);
    }
    return removed.value;
}

fn put(node: Value, path: []const u8, val: Value) void {
    var keys: std.ArrayList([]const u8) = .empty;
    var split = std.mem.splitScalar(u8, path, '.');
    while (split.next()) |key| keys.append(h.A(), key) catch {};
    var at = node;
    for (keys.items[0 .. keys.items.len - 1]) |key| {
        var next = h.getp(at, key);
        if (next != .object) {
            next = h.omap();
            h.setp(at, key, next);
        }
        at = next;
    }
    const last = keys.items[keys.items.len - 1];
    const here = h.getp(at, last);
    if (here == .object and val == .object) {
        const merged = h.omap();
        var git = val.object.iterator();
        while (git.next()) |kv| h.setp(merged, kv.key_ptr.*, kv.value_ptr.*);
        var hit = here.object.iterator();
        while (hit.next()) |kv| h.setp(merged, kv.key_ptr.*, kv.value_ptr.*);
        h.setp(at, last, merged);
        return;
    }
    h.setp(at, last, val);
}

// ---- the shared corpus's options -------------------------------------------

/// Options the shared corpus states with sdkgen 4's keys, at the paths this
/// SDK takes them: an option set where it was goes where it is set now, one
/// in a form that moved goes to the option that took it, a number where a map
/// of numbers is now sets each of them, and a retired one is left out.
pub fn translated(opts: Value) Value {
    return translated_for(opts, vnull());
}

/// As translated, an earlier path several options took going to the one this
/// scheme binds, where null the primary's.
pub fn translated_for(opts: Value, scheme: Value) Value {
    const out = h.omap();
    if (opts == .object) {
        var it = opts.object.iterator();
        while (it.next()) |kv| translate_into(out, kv.key_ptr.*, kv.value_ptr.*, scheme);
    }
    return out;
}

fn translate_into(out: Value, at: []const u8, val: Value, scheme: Value) void {
    for (sdk.option.OPTION) |*e| {
        const earlier = e.earlier orelse continue;
        if (!std.mem.eql(u8, earlier.at, at) or !earlier_form(val, earlier)) continue;
        if (std.mem.eql(u8, earlier.code, "option_moved")) {
            sdk.option.place(out, e.path, val);
            return;
        }
        if (std.mem.eql(u8, earlier.from, "number")) {
            for (sdk.option.OPTION) |*leaf| {
                if (leaf.active and below(leaf.path, at)) sdk.option.place(out, leaf.path, val);
            }
            return;
        }
    }
    if (val == .object and holds_options(at)) {
        var it = val.object.iterator();
        while (it.next()) |kv| {
            translate_into(out, std.mem.concat(h.A(), u8, &.{ at, ".", kv.key_ptr.* }) catch at, kv.value_ptr.*, scheme);
        }
        if (0 == val.object.count()) sdk.option.place(out, at, val);
        return;
    }
    if (sdk.option.entry(at)) |e| {
        if (e.retired != null) return;
        if (e.active) {
            sdk.option.place(out, e.path, val);
            return;
        }
    }
    sdk.option.place(out, moved_to(at, scheme) orelse at, val);
}

fn below(path: []const u8, at: []const u8) bool {
    return path.len > at.len and std.mem.startsWith(u8, path, at) and '.' == path[at.len];
}

// Whether some option, or some path an option was set at, sits under this one.
fn holds_options(at: []const u8) bool {
    for (sdk.option.OPTION) |*e| {
        if (below(e.path, at)) return true;
        for (e.was) |was| {
            if (below(was, at)) return true;
        }
    }
    return false;
}

fn earlier_form(val: Value, earlier: sdk.option.OptionEarlier) bool {
    const from = earlier.from;
    if (std.mem.eql(u8, from, "null")) return val == .null;
    if (std.mem.eql(u8, from, "list")) return val == .array;
    if (std.mem.eql(u8, from, "string")) return val == .string;
    if (std.mem.eql(u8, from, "boolean")) return val == .bool;
    if (std.mem.eql(u8, from, "number")) return val == .integer or val == .float;
    if (!std.mem.eql(u8, from, "map") or val != .object) return false;
    var it = val.object.iterator();
    while (it.next()) |kv| {
        const inner = std.mem.concat(h.A(), u8, &.{ earlier.at, ".", kv.key_ptr.* }) catch continue;
        var known = false;
        for (sdk.option.OPTION) |*e| {
            if (e.active and (std.mem.eql(u8, e.path, inner) or below(e.path, inner))) known = true;
        }
        if (!known) return true;
    }
    return false;
}

// The option an earlier path became: where several did, the one the scheme
// binds, else the first.
fn moved_to(at: []const u8, scheme: Value) ?[]const u8 {
    var first: ?[]const u8 = null;
    const schemes = h.getp(sdk.make_config(), "schemes");
    const primary = if (scheme == .object)
        h.getp(scheme, "slot")
    else if (schemes == .array and 0 < schemes.array.data.items.len)
        h.getp(schemes.array.data.items[0], "slot")
    else
        h.vnull();
    for (sdk.option.OPTION) |*e| {
        if (!e.active) continue;
        for (e.was) |was| {
            if (!std.mem.eql(u8, was, at)) continue;
            if (primary == .object) {
                var it = primary.object.iterator();
                while (it.next()) |kv| {
                    if (kv.value_ptr.* == .string and std.mem.eql(u8, kv.value_ptr.string, e.id)) return e.path;
                }
            }
            if (first == null) first = e.path;
        }
    }
    return first;
}

// ---- feature presence guard (mirrors rust fh_present) -------------------

// Whether a client of these options would sign: its scheme is one the hmac
// feature signs with.
pub fn signs(opts: Value) bool {
    return std.mem.eql(u8, kind_of(scheme_of(opts)), "hmac");
}

// A test of where the credential goes needs a scheme that places one. Where a
// client of these options would sign, they are pinned to the first declared
// scheme placing a key where the primary does; null where there is none.
pub const UNKEYED = "a client of these options signs, and this SDK declares no scheme " ++
    "placing a credential where its primary does";

pub fn placement(auth: Value) []const u8 {
    const in = h.get_str(auth, "in") orelse "";
    return if (0 == in.len) "header" else in;
}

pub fn keyed(opts: Value) ?Value {
    const given = h.omap();
    if (opts == .object) {
        var it = opts.object.iterator();
        while (it.next()) |kv| h.setp(given, kv.key_ptr.*, kv.value_ptr.*);
    }
    if (!signs(given)) return given;
    const schemes = h.getp(sdk.make_config(), "schemes");
    const primary = placement(h.getp(schemes.array.data.items[0], "auth"));
    for (schemes.array.data.items) |s| {
        if (std.mem.eql(u8, h.get_str(s, "kind") orelse "", "hmac")) continue;
        if (!std.mem.eql(u8, placement(h.getp(s, "auth")), primary)) continue;
        const auth = h.omap();
        const was = h.getp(given, "auth");
        if (was == .object) {
            var it = was.object.iterator();
            while (it.next()) |kv| h.setp(auth, kv.key_ptr.*, kv.value_ptr.*);
        }
        h.setp(auth, "scheme", h.getp(s, "name"));
        h.setp(given, "auth", auth);
        return given;
    }
    return null;
}

// A client that would sign is refused while the signer is off, so where this
// SDK carries the signer these options switch it on, as a caller would.
pub fn signed(opts: Value) Value {
    const given = h.omap();
    if (opts == .object) {
        var it = opts.object.iterator();
        while (it.next()) |kv| h.setp(given, kv.key_ptr.*, kv.value_ptr.*);
    }
    if (!fh_has_feature("hmac") or !signs(given)) return given;
    const feature = h.omap();
    const was = h.getp(given, "feature");
    if (was == .object) {
        var it = was.object.iterator();
        while (it.next()) |kv| h.setp(feature, kv.key_ptr.*, kv.value_ptr.*);
    }
    const hmac = h.omap();
    const had = h.getp(feature, "hmac");
    if (had == .object) {
        var it = had.object.iterator();
        while (it.next()) |kv| h.setp(hmac, kv.key_ptr.*, kv.value_ptr.*);
    }
    h.setp(hmac, "active", h.vbool(true));
    h.setp(feature, "hmac", hmac);
    h.setp(given, "feature", feature);
    return given;
}

pub fn fh_has_feature(name: []const u8) bool {
    const cfg = sdk.make_config();
    const fm = h.getp(cfg, "feature");
    return h.getp(fm, name) == .object;
}

pub fn fh_present(names: []const []const u8) bool {
    for (names) |name| {
        if (!fh_has_feature(name)) {
            std.debug.print("skip: feature not present in this SDK: {s}\n", .{name});
            return false;
        }
    }
    return true;
}

// ---- deterministic virtual clock (mirrors rust FhClock) -----------------

// now() advances only when sleep(ms) is called, so timing-based features can
// be asserted without real delays. Exposed as injectable function Values.
pub const FhClock = struct {
    t: i64 = 0,

    fn nowCall(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *FhClock = @ptrCast(@alignCast(p));
        return h.vnum(self.t);
    }
    fn sleepCall(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *FhClock = @ptrCast(@alignCast(p));
        self.t += h.to_int(arg);
        return vnull();
    }

    pub fn new() *FhClock {
        const c = h.A().create(FhClock) catch unreachable;
        c.* = .{};
        return c;
    }
    pub fn now_fn(self: *FhClock) Value {
        return h.callable(@ptrCast(self), nowCall);
    }
    pub fn sleep_fn(self: *FhClock) Value {
        return h.callable(@ptrCast(self), sleepCall);
    }
    pub fn now(self: *FhClock) i64 {
        return self.t;
    }
    pub fn advance(self: *FhClock, ms: i64) void {
        self.t += ms;
    }
};

// A clock whose now() walks a fixed sequence (each read advances; the last
// value repeats). Used to drive timeout's elapsed check deterministically.
pub const FhSeqClock = struct {
    idx: usize = 0,
    seq: []const i64,

    fn nowCall(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *FhSeqClock = @ptrCast(@alignCast(p));
        const n = self.seq.len;
        const i = if (self.idx >= n) n - 1 else self.idx;
        self.idx += 1;
        return h.vnum(self.seq[i]);
    }

    pub fn new(seq: []const i64) *FhSeqClock {
        const c = h.A().create(FhSeqClock) catch unreachable;
        c.* = .{ .seq = h.A().dupe(i64, seq) catch seq };
        return c;
    }
    pub fn now_fn(self: *FhSeqClock) Value {
        return h.callable(@ptrCast(self), nowCall);
    }
};

// ---- injectable value functions -----------------------------------------

// A function value that ignores its argument and returns a fixed Value.
pub const ConstFn = struct {
    v: Value,
    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *ConstFn = @ptrCast(@alignCast(p));
        return self.v;
    }
    pub fn make(v: Value) Value {
        const s = h.A().create(ConstFn) catch unreachable;
        s.* = .{ .v = v };
        return h.callable(@ptrCast(s), call);
    }
};

pub fn constFn(v: Value) Value {
    return ConstFn.make(v);
}

// A function value that returns `<arg-as-string><suffix>` (arg defaults to
// "x" when not a string). Models the injectable idgen/keygen of the donors.
pub const SuffixFn = struct {
    suffix: []const u8,
    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *SuffixFn = @ptrCast(@alignCast(p));
        const k: []const u8 = switch (arg) {
            .string => |s| s,
            else => "x",
        };
        return h.vstr(std.fmt.allocPrint(h.A(), "{s}{s}", .{ k, self.suffix }) catch k);
    }
    pub fn make(suffix: []const u8) Value {
        const s = h.A().create(SuffixFn) catch unreachable;
        s.* = .{ .suffix = suffix };
        return h.callable(@ptrCast(s), call);
    }
};

pub fn suffixFn(suffix: []const u8) Value {
    return SuffixFn.make(suffix);
}

// ---- collector (exporter / onEntry / sink callback recorder) ------------

pub const Collector = struct {
    items: std.ArrayList(Value),

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Collector = @ptrCast(@alignCast(p));
        self.items.append(h.A(), arg) catch {};
        return vnull();
    }
    pub fn new() *Collector {
        const s = h.A().create(Collector) catch unreachable;
        s.* = .{ .items = .empty };
        return s;
    }
    pub fn fn_val(self: *Collector) Value {
        return h.callable(@ptrCast(self), call);
    }
    pub fn len(self: *Collector) usize {
        return self.items.items.len;
    }
    pub fn at(self: *Collector, i: usize) Value {
        return self.items.items[i];
    }
};

// ---- transport-shaped response (mirrors rust fh_response) ---------------

fn lowerAlloc(s: []const u8) []const u8 {
    const buf = h.A().alloc(u8, s.len) catch return s;
    return std.ascii.lowerString(buf, s);
}

pub fn fh_response(status: i64, data: Value, headers: Value) Value {
    const hh = h.omap();
    if (headers == .object) {
        var it = headers.object.iterator();
        while (it.next()) |kv| h.setp(hh, lowerAlloc(kv.key_ptr.*), kv.value_ptr.*);
    }
    const st: []const u8 = if (status >= 400) "ERR" else "OK";
    return h.jo(&.{
        .{ "status", h.vnum(status) },
        .{ "statusText", h.vstr(st) },
        .{ "body", h.vstr("not-used") },
        .{ "json", h.json_thunk(data) },
        .{ "headers", hh },
    });
}

// ---- mock transports -----------------------------------------------------

// Optional reply hook: (call-count, opctx, fetchdef) -> response|error.
pub const ReplyFn = *const fn (n: i64, opctx: *Context, fetchdef: Value) E!Value;

// A mock transport recording every call (url + fetchdef), replying via an
// optional hook (default: 200 with a call counter). Mirrors rust fh_recorder.
pub const Recorder = struct {
    calls: std.ArrayList(Value),
    reply: ?ReplyFn,

    fn call(p: *anyopaque, opctx: *Context, url: []const u8, fetchdef: Value) E!Value {
        const self: *Recorder = @ptrCast(@alignCast(p));
        self.calls.append(h.A(), h.jo(&.{
            .{ "url", h.vstr(url) },
            .{ "fetchdef", fetchdef },
        })) catch {};
        const n: i64 = @intCast(self.calls.items.len);
        if (self.reply) |rf| return rf(n, opctx, fetchdef);
        return fh_response(200, h.jo(&.{
            .{ "ok", h.vbool(true) },
            .{ "n", h.vnum(n) },
        }), vnull());
    }
    pub fn new(reply: ?ReplyFn) *Recorder {
        const s = h.A().create(Recorder) catch unreachable;
        s.* = .{ .calls = .empty, .reply = reply };
        return s;
    }
    pub fn fetcher(self: *Recorder) Fetcher {
        return .{ .ctx = @ptrCast(self), .call = call };
    }
    pub fn count(self: *Recorder) usize {
        return self.calls.items.len;
    }
};

pub fn rec_call(rec: *Recorder, i: usize) Value {
    if (i >= rec.calls.items.len) return vnull();
    return rec.calls.items[i];
}
pub fn rec_fetchdef(rec: *Recorder, i: usize) Value {
    return h.getp(rec_call(rec, i), "fetchdef");
}
pub fn rec_headers(rec: *Recorder, i: usize) Value {
    return h.getp(rec_fetchdef(rec, i), "headers");
}
pub fn rec_url(rec: *Recorder, i: usize) []const u8 {
    return h.get_str(rec_call(rec, i), "url") orelse "";
}

// A transport that always errors at the connection level, counting calls.
pub const ErrServer = struct {
    n: i64 = 0,
    fn call(p: *anyopaque, opctx: *Context, _: []const u8, _: Value) E!Value {
        const self: *ErrServer = @ptrCast(@alignCast(p));
        self.n += 1;
        return opctx.fail("boom", "boom");
    }
    pub fn new() *ErrServer {
        const s = h.A().create(ErrServer) catch unreachable;
        s.* = .{};
        return s;
    }
    pub fn fetcher(self: *ErrServer) Fetcher {
        return .{ .ctx = @ptrCast(self), .call = call };
    }
};

// A transport returning nil (Noval) for the first (threshold-1) calls, then
// a 200. Exercises retry's nil-result handling.
pub const NilThenOkServer = struct {
    n: i64 = 0,
    threshold: i64 = 2,
    fn call(p: *anyopaque, _: *Context, _: []const u8, _: Value) E!Value {
        const self: *NilThenOkServer = @ptrCast(@alignCast(p));
        self.n += 1;
        if (self.n < self.threshold) return vnull();
        return fh_response(200, h.jo(&.{.{ "ok", h.vbool(true) }}), vnull());
    }
    pub fn new(threshold: i64) *NilThenOkServer {
        const s = h.A().create(NilThenOkServer) catch unreachable;
        s.* = .{ .threshold = threshold };
        return s;
    }
    pub fn fetcher(self: *NilThenOkServer) Fetcher {
        return .{ .ctx = @ptrCast(self), .call = call };
    }
};

// ---- the operation-pipeline harness (mirrors rust FhHarness) ------------

pub const FeatSpec = struct {
    feat: sdk.Feature,
    options: Value = .{ .null = {} },
};

pub const FhOpSpec = struct {
    entity: []const u8 = "",
    op: []const u8 = "",
    method: []const u8 = "",
    path: []const u8 = "",
    query: Value = .{ .null = {} },
    headers: Value = .{ .null = {} },
    body: Value = .{ .null = {} },
    ctrl: Value = .{ .null = {} },
    reqmatch: Value = .{ .null = {} },
    reqdata: Value = .{ .null = {} },
    // A streamed body's fresh copy for another attempt, as makeFetchDef sets it.
    reopen: Value = .{ .null = {} },
};

pub const FhOpResult = struct {
    ok: bool,
    data: Value,
    err: ?*SdkError,
    result: ?*sdk.SdkResult,
    ctx: *Context,
};

pub fn fh_err_code(err: ?*SdkError) []const u8 {
    return if (err) |e| e.code else "";
}

// Which request argument an operation reads, as the generated Context decides.
fn fhOpInput(op: []const u8) []const u8 {
    if (std.mem.eql(u8, op, "create") or std.mem.eql(u8, op, "update") or std.mem.eql(u8, op, "patch")) return "data";
    return "match";
}

fn fhDefaultMethod(op: []const u8) []const u8 {
    if (std.mem.eql(u8, op, "create")) return "POST";
    if (std.mem.eql(u8, op, "update") or std.mem.eql(u8, op, "patch")) return "PATCH";
    if (std.mem.eql(u8, op, "remove")) return "DELETE";
    return "GET";
}

fn strLess(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn fhBuildUrl(spec: *sdk.Spec) []const u8 {
    var url = std.fmt.allocPrint(h.A(), "{s}{s}", .{ spec.base, spec.path }) catch spec.path;
    if (spec.query == .object) {
        var keys: std.ArrayList([]const u8) = .empty;
        var it = spec.query.object.iterator();
        while (it.next()) |kv| {
            if (!h.is_noval(kv.value_ptr.*)) keys.append(h.A(), kv.key_ptr.*) catch {};
        }
        if (keys.items.len != 0) {
            std.mem.sort([]const u8, keys.items, {}, strLess);
            var qs: std.ArrayList(u8) = .empty;
            for (keys.items) |k| {
                if (qs.items.len != 0) qs.append(h.A(), '&') catch {};
                const v = h.getp(spec.query, k);
                const part = std.fmt.allocPrint(h.A(), "{s}={s}", .{ h.esc_url(k), h.esc_url(h.scalar_str(v)) }) catch "";
                qs.appendSlice(h.A(), part) catch {};
            }
            url = std.fmt.allocPrint(h.A(), "{s}?{s}", .{ url, qs.items }) catch url;
        }
    }
    return url;
}

pub const FhHarness = struct {
    client: *sdk.SDK,
    utility: *sdk.Utility,
    rootctx: *Context,
    base: []const u8,

    fn populate_result(self: *FhHarness, ctx: *Context, had_err: bool, fetch_err: ?*SdkError, fetched_val: Value) void {
        _ = self;
        const result = sdk.SdkResult.make(h.omap());
        ctx.result = result;

        if (had_err) {
            result.err = fetch_err;
            return;
        }
        if (fetched_val != .object) {
            result.err = ctx.make_error("request_no_response", "response: undefined");
            return;
        }

        const resp = sdk.Response.make(fetched_val);
        result.status = resp.status;
        result.status_text = resp.status_text;
        if (resp.headers == .object) result.headers = resp.headers;
        if (resp.json == .function) result.body = h.call_json(resp.json);
        result.resdata = result.body;

        if (result.status >= 400) {
            result.err = ctx.make_error("request_status", std.fmt.allocPrint(h.A(), "request: {d}: {s}", .{ result.status, result.status_text }) catch "request error");
        }
        if (result.err == null) result.ok = true;
    }

    fn fail(self: *FhHarness, ctx: *Context, e: *SdkError) FhOpResult {
        ctx.ctrl.err = e;
        self.utility.feature_hook(ctx, "PreUnexpected");
        return .{ .ok = false, .data = h.vnull(), .err = e, .result = ctx.result, .ctx = ctx };
    }

    // op: one operation through the mini pipeline (mirrors the generated
    // entity op code: hook, short-circuit, make*, hook, ...).
    pub fn op(self: *FhHarness, o: FhOpSpec) FhOpResult {
        const entity = if (o.entity.len == 0) "widget" else o.entity;
        const opname = if (o.op.len == 0) "load" else o.op;
        const method = if (o.method.len == 0) fhDefaultMethod(opname) else o.method;
        const ctrl: Value = if (o.ctrl == .object) o.ctrl else h.omap();

        const ctx = self.utility.make_context(sdk.CtxSpec{
            .opname = opname,
            .ctrl = ctrl,
        }, self.rootctx);
        ctx.op = sdk.Operation.make(h.jo(&.{
            .{ "entity", h.vstr(entity) },
            .{ "name", h.vstr(opname) },
            .{ "input", h.vstr(fhOpInput(opname)) },
        }));
        ctx.reqmatch = if (o.reqmatch == .object) o.reqmatch else h.omap();
        ctx.reqdata = if (o.reqdata == .object) o.reqdata else h.omap();

        self.utility.feature_hook(ctx, "PostConstructEntity");

        self.utility.feature_hook(ctx, "PrePoint");
        if (ctx.out_get("point")) |ov| {
            switch (ov) {
                .err => |e| return self.fail(ctx, e),
                else => {},
            }
        }

        self.utility.feature_hook(ctx, "PreSpec");
        const path: []const u8 = if (o.path.len == 0)
            (std.fmt.allocPrint(h.A(), "/{s}", .{entity}) catch "/x")
        else
            o.path;

        const headers = h.omap();
        if (o.headers == .object) {
            var it = o.headers.object.iterator();
            while (it.next()) |kv| h.setp(headers, kv.key_ptr.*, kv.value_ptr.*);
        }
        const query = h.omap();
        if (o.query == .object) {
            var it = o.query.object.iterator();
            while (it.next()) |kv| h.setp(query, kv.key_ptr.*, kv.value_ptr.*);
        }

        const spec = sdk.Spec.make(h.jo(&.{
            .{ "method", h.vstr(method) },
            .{ "base", h.vstr(self.base) },
            .{ "path", h.vstr(path) },
            .{ "headers", headers },
            .{ "query", query },
            .{ "step", h.vstr("start") },
        }));
        if (!h.is_noval(o.body)) spec.body = o.body;
        ctx.spec = spec;

        self.utility.feature_hook(ctx, "PreRequest");
        const url = fhBuildUrl(spec);
        spec.url = url;

        const fetchdef = h.omap();
        h.setp(fetchdef, "url", h.vstr(url));
        h.setp(fetchdef, "method", h.vstr(spec.method));
        h.setp(fetchdef, "headers", spec.headers);
        // Serialised, as make_fetch_def serialises a structured body.
        if (spec.body == .object or spec.body == .array) {
            h.setp(fetchdef, "body", h.vstr(h.jsonify_compact(spec.body)));
        } else if (!h.is_noval(spec.body)) {
            h.setp(fetchdef, "body", spec.body);
        }
        if (ctx.ctrl.signal == .function) h.setp(fetchdef, "signal", ctx.ctrl.signal);
        if (o.reopen == .function) h.setp(fetchdef, "reopen", o.reopen);
        ctx.out_set("fetchdef", .{ .val = fetchdef });

        var fetched_val: Value = h.vnull();
        var had_err = false;
        var fetch_err: ?*SdkError = null;
        var used_short = false;
        if (ctx.out_get("request")) |ov| {
            switch (ov) {
                .val => |v| {
                    if (!h.is_noval(v)) {
                        fetched_val = v;
                        used_short = true;
                    }
                },
                else => {},
            }
        }
        if (!used_short) {
            if (self.utility.fetch(ctx, url, fetchdef)) |fv| {
                fetched_val = fv;
            } else |_| {
                had_err = true;
                fetch_err = ctx.take_err();
            }
        }

        if (!had_err and fetched_val == .object) {
            ctx.response = sdk.Response.make(fetched_val);
        }

        self.utility.feature_hook(ctx, "PreResponse");
        self.populate_result(ctx, had_err, fetch_err, fetched_val);
        self.utility.feature_hook(ctx, "PreResult");
        self.utility.feature_hook(ctx, "PreDone");

        if (ctx.result) |r| {
            if (r.ok) {
                return .{ .ok = true, .data = r.resdata, .err = null, .result = r, .ctx = ctx };
            }
        }
        const e: *SdkError = blk: {
            if (ctx.result) |r| {
                if (r.err) |re| break :blk re;
            }
            break :blk ctx.make_error("op_failed", "operation failed");
        };
        return self.fail(ctx, e);
    }
};

// fh_make: a real (test-mode) client, an isolated utility whose fetcher is
// the mock server, and the requested features initialised against it. Fires
// PostConstruct once wiring is complete. Mirrors rust fh_make.
pub fn fh_make(server: ?Fetcher, feats: []const FeatSpec) *FhHarness {
    return fh_make_with(server, feats, vnull());
}

// fh_make over a client built from these options.
pub fn fh_make_with(server: ?Fetcher, feats: []const FeatSpec, sdkopts: Value) *FhHarness {
    const client = sdk.test_sdk(vnull(), sdkopts);
    client.features.clearRetainingCapacity();

    const utility = client.get_utility();
    utility.fetcher = server orelse Recorder.new(null).fetcher();

    const rootctx = utility.make_context(sdk.CtxSpec{
        .client = client,
        .utility = utility,
    }, client.get_root_ctx());

    for (feats) |fs| {
        const fopts = h.jo(&.{.{ "active", h.vbool(true) }});
        if (fs.options == .object) {
            var it = fs.options.object.iterator();
            while (it.next()) |kv| h.setp(fopts, kv.key_ptr.*, kv.value_ptr.*);
        }
        fs.feat.callInit(rootctx, fopts);
        client.features.append(h.A(), fs.feat) catch {};
    }

    utility.feature_hook(rootctx, "PostConstruct");

    const hh = h.A().create(FhHarness) catch unreachable;
    hh.* = .{ .client = client, .utility = utility, .rootctx = rootctx, .base = "http://api.test" };
    return hh;
}
