// The Utility bundle + the operation-pipeline builders (mirrors go
// core/utility_type.go + tm/go/utility, and rust core/utility_type.rs +
// utility/*.rs). Go carries the utilities as swappable function pointers;
// here they are free functions, and the two members that genuinely vary per
// client stay swappable: the transport (`fetcher`, which transport-wrapping
// features wrap) and the `custom` map of caller-supplied
// callables.

const std = @import("std");
const vs = @import("voxgig-struct");
const h = @import("helpers.zig");
const err = @import("error.zig");
const mem = @import("mem.zig");
const types = @import("types.zig");
const ctxmod = @import("context.zig");
const control_mod = @import("control.zig");
const spec_mod = @import("spec.zig");
const response_mod = @import("response.zig");
const result_mod = @import("result.zig");
const operation_mod = @import("operation.zig");
const jsonparse = @import("../utility/jsonparse.zig");
const sdk = @import("sdk.zig");
// The GENERATED option spec make_options validates against. A leaf module
// (it imports only helpers and jsonparse), so this closes no cycle.
const schema = @import("schema.zig");
const binary = @import("binary.zig");
const transfer_mod = @import("transfer.zig");
const codec = @import("../utility/codec/index.zig");

const Value = h.Value;
const Context = ctxmod.Context;
const CtxSpec = ctxmod.CtxSpec;
const Spec = spec_mod.Spec;
const Response = response_mod.Response;
const SdkResult = result_mod.SdkResult;
const OutVal = types.OutVal;
const Feature = types.Feature;
const Fetcher = types.Fetcher;
const ParamDef = types.ParamDef;
const E = err.E;

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}

// Boolean-or-absent: an option that is unset, null or a non-boolean is false.
fn is_true(v: Value) bool {
    return switch (v) {
        .bool => |b| b,
        else => false,
    };
}

// ============================================================================
// Utility bundle
// ============================================================================

var fetch_dummy: u8 = 0;

pub const BoundaryFn = *const fn (ctx: *Context) []const u8;

pub const Utility = struct {
    fetcher: Fetcher,
    custom: Value,
    // The multipart boundary seam; see utility/codec.
    multipart_boundary: BoundaryFn = codec.multipart_boundary,

    pub fn new() *Utility {
        const u = h.A().create(Utility) catch unreachable;
        u.* = .{
            .fetcher = .{ .ctx = @ptrCast(&fetch_dummy), .call = defaultFetcherCall },
            .custom = h.omap(),
        };
        return u;
    }

    // A fresh view sharing the (possibly feature-wrapped) fetcher, with a
    // shallow copy of the custom map.
    pub fn copy(src: *Utility) *Utility {
        const u = h.A().create(Utility) catch unreachable;
        const custom = h.omap();
        if (src.custom == .object) {
            var it = src.custom.object.iterator();
            while (it.next()) |kv| h.setp(custom, kv.key_ptr.*, kv.value_ptr.*);
        }
        u.* = .{ .fetcher = src.fetcher, .custom = custom, .multipart_boundary = src.multipart_boundary };
        return u;
    }

    pub fn boundary(self: *Utility, ctx: *Context) []const u8 {
        return self.multipart_boundary(ctx);
    }

    pub fn fetch(self: *Utility, ctx: *Context, url: []const u8, fetchdef: Value) E!Value {
        return self.fetcher.invoke(ctx, url, fetchdef);
    }

    pub fn clean(self: *Utility, ctx: *Context, val: Value) Value {
        _ = self;
        return clean_util(ctx, val);
    }
    pub fn clean_str(self: *Utility, ctx: *Context, val: []const u8) []const u8 {
        _ = self;
        return clean_str_util(ctx, val);
    }
    pub fn clean_add(self: *Utility, ctx: *Context, value: []const u8) void {
        _ = self;
        clean_add_util(ctx, value);
    }
    pub fn clean_key(self: *Utility, ctx: *Context, key: []const u8) bool {
        _ = self;
        return clean_key_util(ctx, key);
    }
    pub fn done(self: *Utility, ctx: *Context) E!Value {
        _ = self;
        return done_util(ctx);
    }
    pub fn clean_explain(self: *Utility, ctx: *Context) void {
        _ = self;
        clean_explain_util(ctx);
    }
    pub fn make_error(self: *Utility, ctx: *Context) E!Value {
        _ = self;
        return make_error_util(ctx);
    }
    pub fn feature_add(self: *Utility, ctx: *Context, f: Feature) void {
        _ = self;
        feature_add_util(ctx, f);
    }
    pub fn feature_hook(self: *Utility, ctx: *Context, name: []const u8) void {
        _ = self;
        feature_hook_util(ctx, name);
    }
    pub fn feature_init(self: *Utility, ctx: *Context, f: Feature) void {
        _ = self;
        feature_init_util(ctx, f);
    }
    pub fn make_fetch_def(self: *Utility, ctx: *Context) E!Value {
        _ = self;
        return make_fetch_def_util(ctx);
    }
    pub fn make_context(self: *Utility, ctxspec: CtxSpec, basectx: ?*Context) *Context {
        _ = self;
        return Context.new(ctxspec, basectx);
    }
    pub fn make_options(self: *Utility, ctx: *Context) E!Value {
        _ = self;
        return make_options_util(ctx);
    }
    pub fn make_request(self: *Utility, ctx: *Context) E!*Response {
        _ = self;
        return make_request_util(ctx);
    }
    pub fn make_response(self: *Utility, ctx: *Context) E!*Response {
        _ = self;
        return make_response_util(ctx);
    }
    pub fn make_result(self: *Utility, ctx: *Context) E!*SdkResult {
        _ = self;
        return make_result_util(ctx);
    }
    pub fn make_point(self: *Utility, ctx: *Context) E!Value {
        _ = self;
        return make_point_util(ctx);
    }
    pub fn make_spec(self: *Utility, ctx: *Context) E!*Spec {
        _ = self;
        return make_spec_util(ctx);
    }
    pub fn make_url(self: *Utility, ctx: *Context) E![]const u8 {
        _ = self;
        return make_url_util(ctx);
    }
    pub fn param(self: *Utility, ctx: *Context, paramdef: ParamDef) Value {
        _ = self;
        return param_util(ctx, paramdef);
    }
    pub fn prepare_auth(self: *Utility, ctx: *Context) E!*Spec {
        _ = self;
        return prepare_auth_util(ctx);
    }
    pub fn prepare_headers(self: *Utility, ctx: *Context) Value {
        _ = self;
        return prepare_headers_util(ctx);
    }
};

// ============================================================================
// clean / done / make_error
// ============================================================================

// Everything that leaves the pipeline passes through clean; inside it data
// stays raw, so a hook can still read the header it must add to. The zig
// port of tm/ts/src/utility/CleanUtility.ts. The clean registry is a Value
// map held on the context beside the options (`ctx.cleancfg`), whose
// `values` list is MUTABLE: features register secrets after make_options.

const CLEAN_MAXDEPTH: usize = 32;
const CLEAN_CIRCULAR = "[circular]";
// The key of what stands in for a body of bytes; its value is the kind.
const CLEAN_BINARY_KEY = "binary$";
// The schema's own default, for a context that reaches clean before any
// options exist.
const CLEAN_DEFAULT_KEYS = "key,secret,token,refresh,password,passwd,authorization,cookie,credential,signature";

const CleanCfg = struct {
    active: bool,
    keys: Value,
    values: Value,
    mask: []const u8,
    hint: i64,
    min: i64,
};

// The live bodies of this call that are bytes, each with its type. A
// response read as text does not say how many bytes it was, so is unsized.
const CleanBinary = struct {
    live: [3]Value,
    media: [3]?[]const u8,
    sized: [3]bool,
};

fn clean_normkey(key: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (key) |c| {
        if (c == '-' or c == '_') continue;
        out.append(h.A(), std.ascii.toLower(c)) catch {};
    }
    return out.toOwnedSlice(h.A()) catch key;
}

fn clean_count(v: Value, dflt: i64) i64 {
    return switch (v) {
        .integer => |i| if (i >= 0) i else dflt,
        .float => |f| if (f >= 0) @as(i64, @intFromFloat(@floor(f))) else dflt,
        .string => |s| blk: {
            const n = std.fmt.parseFloat(f64, std.mem.trim(u8, s, " \t")) catch break :blk dflt;
            break :blk if (n >= 0) @as(i64, @intFromFloat(@floor(n))) else dflt;
        },
        else => dflt,
    };
}

pub fn make_clean_config(cleanopts: Value) Value {
    const keys_src: []const u8 = switch (h.getp(cleanopts, "keys")) {
        .string => |s| s,
        else => CLEAN_DEFAULT_KEYS,
    };
    const keys = h.olist();
    var it = std.mem.splitScalar(u8, keys_src, ',');
    while (it.next()) |p| {
        const k = clean_normkey(std.mem.trim(u8, p, " \t"));
        if (k.len != 0) keys.array.append(h.vstr(k)) catch {};
    }
    const active = switch (h.getp(cleanopts, "active")) {
        .bool => |b| b,
        else => true,
    };
    const mask: []const u8 = switch (h.getp(cleanopts, "mask")) {
        .string => |s| s,
        else => "[redacted]",
    };
    return h.jo(&.{
        .{ "active", h.vbool(active) },
        .{ "keys", keys },
        .{ "values", h.olist() },
        .{ "mask", h.vstr(mask) },
        .{ "hint", h.vnum(clean_count(h.getp(cleanopts, "hint"), 0)) },
        .{ "min", h.vnum(@max(1, clean_count(h.getp(cleanopts, "min"), 4))) },
    });
}

// The comma-separated `clean.values` option, or a list of strings.
pub fn clean_splitvalues(values: Value) [][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    switch (values) {
        .array => |l| {
            for (l.data.items) |v| {
                if (v == .string) out.append(h.A(), v.string) catch {};
            }
        },
        .string => |s| {
            var it = std.mem.splitScalar(u8, s, ',');
            while (it.next()) |p| {
                const t = std.mem.trim(u8, p, " \t");
                if (t.len != 0) out.append(h.A(), t) catch {};
            }
        },
        else => {},
    }
    return out.toOwnedSlice(h.A()) catch &.{};
}

// A context without a registry (make_error accepts a bare one) still masks
// by the schema defaults.
fn clean_config(ctx: *Context) Value {
    const cfg = ctx.cleancfg;
    if (cfg == .object and h.getp(cfg, "values") == .array) return cfg;
    return make_clean_config(h.getp(schema.shared_optspec(), "clean"));
}

fn clean_view(cfg: Value) CleanCfg {
    return .{
        .active = h.get_bool(cfg, "active") orelse true,
        .keys = h.getp(cfg, "keys"),
        .values = h.getp(cfg, "values"),
        .mask = h.get_str(cfg, "mask") orelse "[redacted]",
        .hint = h.get_i64(cfg, "hint") orelse 0,
        .min = @max(1, h.get_i64(cfg, "min") orelse 4),
    };
}

fn clean_base64(text: []const u8) []const u8 {
    const enc = std.base64.standard.Encoder;
    const buf = h.A().alloc(u8, enc.calcSize(text.len)) catch return "";
    return enc.encode(buf, text);
}

fn clean_json_escape(text: []const u8) []const u8 {
    const quoted = h.jsonify_compact(h.vstr(text));
    if (quoted.len >= 2 and quoted[0] == '"' and quoted[quoted.len - 1] == '"') {
        return quoted[1 .. quoted.len - 1];
    }
    return text;
}

fn clean_values_has(values: Value, s: []const u8) bool {
    if (values != .array) return false;
    for (values.array.data.items) |v| {
        if (v == .string and std.mem.eql(u8, v.string, s)) return true;
    }
    return false;
}

fn clean_longer_first(_: void, a: Value, b: Value) bool {
    const al: usize = if (a == .string) a.string.len else 0;
    const bl: usize = if (b == .string) b.string.len else 0;
    return al > bl;
}

// Register a value with the encoded forms it travels in.
pub fn clean_add_cfg(cfg: Value, value: []const u8) void {
    const c = clean_view(cfg);
    if (c.values != .array) return;
    if (@as(i64, @intCast(value.len)) < c.min) return;
    const forms = [_][]const u8{ value, clean_base64(value), h.esc_url(value), clean_json_escape(value) };
    var changed = false;
    for (forms) |form| {
        if (form.len == 0 or @as(i64, @intCast(form.len)) < c.min) continue;
        if (clean_values_has(c.values, form)) continue;
        c.values.array.append(h.vstr(form)) catch {};
        changed = true;
    }
    if (changed) std.mem.sort(Value, c.values.array.data.items, {}, clean_longer_first);
}

pub fn clean_add_util(ctx: *Context, value: []const u8) void {
    clean_add_cfg(clean_config(ctx), value);
}

fn clean_mask_value(c: CleanCfg, value: []const u8) []const u8 {
    if (0 < c.hint and @as(i64, @intCast(value.len)) > 2 * c.hint) {
        const keep: usize = @intCast(c.hint);
        return fmt("{s}{s}", .{ c.mask, value[value.len - keep ..] });
    }
    return c.mask;
}

fn clean_string(c: CleanCfg, text: []const u8) []const u8 {
    var out = text;
    if (c.values != .array) return out;
    for (c.values.array.data.items) |v| {
        if (v != .string or v.string.len == 0) continue;
        if (std.mem.indexOf(u8, out, v.string) != null) {
            out = std.mem.replaceOwned(u8, h.A(), out, v.string, clean_mask_value(c, v.string)) catch out;
        }
    }
    return out;
}

fn clean_sensitive_key(c: CleanCfg, key: ?[]const u8) bool {
    const k = key orelse return false;
    if (c.keys != .array) return false;
    const nk = clean_normkey(k);
    for (c.keys.array.data.items) |kv| {
        if (kv == .string and kv.string.len != 0 and std.mem.indexOf(u8, nk, kv.string) != null) return true;
    }
    return false;
}

fn clean_seen(seen: []const usize, id: usize) bool {
    for (seen) |s| {
        if (s == id) return true;
    }
    return false;
}

// A registered value used as a property name is masked like any other
// string; names that mask alike take a counter, so none is lost.
fn clean_name(c: CleanCfg, out: Value, key: []const u8) []const u8 {
    const name = clean_string(c, key);
    if (std.mem.eql(u8, name, key) or out.object.get(name) == null) return name;
    var i: usize = 1;
    while (out.object.get(fmt("{s}#{d}", .{ name, i })) != null) i += 1;
    return fmt("{s}#{d}", .{ name, i });
}

// The request body of a point the model marks binary, and a response body
// that is bytes. A string shorter than the registry accepts is not told
// from ordinary text.
fn clean_binary_body(ctx: *Context) ?CleanBinary {
    var bin = CleanBinary{ .live = .{ h.vnull(), h.vnull(), h.vnull() }, .media = .{ null, null, null }, .sized = .{ true, true, false } };
    const body = h.getp(ctx.point, "body");
    if (is_raw_request(ctx.point) and is_true(h.getp(body, "binary"))) {
        bin.live[0] = if (ctx.spec) |s| s.body else h.vnull();
        bin.live[1] = raw_body(ctx.reqdata);
        for (ctx.sources orelse &.{}) |l| {
            if (std.mem.eql(u8, l.name, RAW_BODY) and l.source == null) bin.live[1] = l.data;
        }
        bin.media[0] = h.get_str(body, "media");
        bin.media[1] = bin.media[0];
    }
    // An encoded multipart body, and a form body that carries a file, are a
    // string here: described by the point's kind.
    const kind = h.get_str(body, "kind") orelse "";
    var files = false;
    const fields = h.getp(body, "fields");
    if (fields == .array) {
        for (fields.array.data.items) |f| {
            if (is_true(h.getp(f, "binary"))) files = true;
        }
    }
    if (std.mem.eql(u8, kind, "multipart") or (std.mem.eql(u8, kind, "form") and files)) {
        if (ctx.spec) |s| {
            bin.live[0] = s.body;
            const ctype = body_header(s.headers, "content-type");
            bin.media[0] = if (ctype.len == 0) null else ctype;
        }
    }
    if (ctx.response) |resp| {
        const ctype = body_header(resp.headers, "content-type");
        if (is_binary_response(ctx.point, ctype)) {
            bin.live[2] = resp.body;
            bin.media[2] = if (ctype.len == 0) null else ctype;
        }
    }
    const min = clean_view(clean_config(ctx)).min;
    var any = false;
    for (&bin.live) |*at| {
        if (at.* != .string or @as(i64, @intCast(at.string.len)) < min) at.* = h.vnull() else any = true;
    }
    return if (any) bin else null;
}

// Bytes are described, never copied (ADR-006). The value union has no
// variant for bytes: a string is bytes only as a live body, by equal
// content.
fn clean_describe_binary(bin: ?CleanBinary, s: []const u8) ?Value {
    const b = bin orelse return null;
    for (b.live, b.media, b.sized) |live, media, sized| {
        if (live != .string or !std.mem.eql(u8, live.string, s)) continue;
        const desc = h.jo(&.{.{ CLEAN_BINARY_KEY, h.vstr("bytes") }});
        if (sized) h.setp(desc, "size", h.vnum(@intCast(s.len)));
        if (media) |m| h.setp(desc, "type", h.vstr(m));
        return desc;
    }
    return null;
}

// A masked plain-data copy: functions dropped, cycles cut, and nothing
// shared with the live value, whose spec must stay raw.
fn clean_snapshot(c: CleanCfg, bin: ?CleanBinary, val: Value, key: ?[]const u8, depth: usize, seen: *std.ArrayList(usize)) Value {
    switch (val) {
        .null => return val,
        .string => |s| {
            if (clean_sensitive_key(c, key)) return h.vstr(clean_mask_value(c, s));
            return clean_describe_binary(bin, s) orelse h.vstr(clean_string(c, s));
        },
        .function => return h.vnull(),
        .bool, .integer, .float, .number_string => return if (clean_sensitive_key(c, key)) h.vstr(c.mask) else val,
        .object => |m| {
            const id = @intFromPtr(m);
            if (CLEAN_MAXDEPTH <= depth or clean_seen(seen.items, id)) return h.vstr(CLEAN_CIRCULAR);
            if (clean_sensitive_key(c, key)) return h.vstr(c.mask);
            seen.append(h.A(), id) catch {};
            defer _ = seen.pop();
            const out = h.omap();
            var it = m.iterator();
            while (it.next()) |kv| {
                if (kv.value_ptr.* == .function) continue;
                const v = clean_snapshot(c, bin, kv.value_ptr.*, kv.key_ptr.*, depth + 1, seen);
                h.setp(out, clean_name(c, out, kv.key_ptr.*), v);
            }
            return out;
        },
        .array => |l| {
            const id = @intFromPtr(l);
            if (CLEAN_MAXDEPTH <= depth or clean_seen(seen.items, id)) return h.vstr(CLEAN_CIRCULAR);
            if (clean_sensitive_key(c, key)) return h.vstr(c.mask);
            seen.append(h.A(), id) catch {};
            defer _ = seen.pop();
            const out = h.olist();
            for (l.data.items) |item| {
                out.array.append(clean_snapshot(c, bin, item, null, depth + 1, seen)) catch {};
            }
            return out;
        },
    }
}

pub fn clean_util(ctx: *Context, val: Value) Value {
    const c = clean_view(clean_config(ctx));
    if (!c.active) return val;
    // A string on its own stays a string, whatever a point sends.
    if (val == .string) return h.vstr(clean_string(c, val.string));
    var seen: std.ArrayList(usize) = .empty;
    return clean_snapshot(c, clean_binary_body(ctx), val, null, 0, &seen);
}

pub fn clean_str_util(ctx: *Context, val: []const u8) []const u8 {
    const c = clean_view(clean_config(ctx));
    if (!c.active) return val;
    return clean_string(c, val);
}

pub fn clean_key_util(ctx: *Context, key: []const u8) bool {
    return clean_sensitive_key(clean_view(clean_config(ctx)), key);
}

// Every scalar under a sensitive name, at any depth and of any shape, is
// registered: a credential mistyped as a map or a number is still a
// credential.
pub fn clean_add_sensitive_cfg(cfg: Value, val: Value) void {
    var seen: std.ArrayList(usize) = .empty;
    clean_add_sensitive_in(cfg, clean_view(cfg), val, false, 0, &seen);
}

pub fn clean_add_sensitive_util(ctx: *Context, val: Value) void {
    clean_add_sensitive_cfg(clean_config(ctx), val);
}

fn clean_add_sensitive_in(cfg: Value, c: CleanCfg, val: Value, under: bool, depth: usize, seen: *std.ArrayList(usize)) void {
    if (CLEAN_MAXDEPTH <= depth) return;
    switch (val) {
        .string, .integer, .float, .number_string => {
            if (under) clean_add_cfg(cfg, h.scalar_str(val));
        },
        .object => |m| {
            const id = @intFromPtr(m);
            if (clean_seen(seen.items, id)) return;
            seen.append(h.A(), id) catch {};
            var it = m.iterator();
            while (it.next()) |kv| {
                const sub = under or clean_sensitive_key(c, kv.key_ptr.*);
                clean_add_sensitive_in(cfg, c, kv.value_ptr.*, sub, depth + 1, seen);
            }
        },
        .array => |l| {
            const id = @intFromPtr(l);
            if (clean_seen(seen.items, id)) return;
            seen.append(h.A(), id) catch {};
            for (l.data.items) |item| clean_add_sensitive_in(cfg, c, item, under, depth + 1, seen);
        },
        else => {},
    }
}

pub fn done_util(ctx: *Context) E!Value {
    clean_explain_util(ctx);

    if (ctx.result) |res| {
        if (res.ok) return res.resdata;
    }

    return make_error_util(ctx);
}

// The body is serialised here, where clean cannot mask a field by its name,
// so only its size is kept; explain.spec.body holds the payload. A record
// cleaned before has no body left, and keeps the size it was given.
fn sent_fetchdef(cleaned: Value, live: Value) Value {
    const fetchdef = h.omap();
    for ([_][]const u8{ "url", "method", "headers" }) |key| {
        const val = h.getp(cleaned, key);
        if (val != .null) h.setp(fetchdef, key, val);
    }
    const body = h.getp(live, "body");
    const size = if (body == .string) h.vnum(@intCast(body.string.len)) else h.getp(live, "bodySize");
    if (size != .null) h.setp(fetchdef, "bodySize", size);
    return fetchdef;
}

// Clean the explain record in place. The caller holds this map, so the
// masked entries replace its own; with clean off the cleaned record is that
// map, already current.
pub fn clean_explain_util(ctx: *Context) void {
    const c = ctx.ctrl;
    if (!c.has_explain()) return;
    const explain = c.explain;
    const cleaned = clean_util(ctx, explain);
    if (cleaned == .object and cleaned.object != explain.object) {
        const live = h.getp(explain, "fetchdef");
        const copied = h.getp(cleaned, "fetchdef");
        if (live == .object and copied == .object) h.setp(cleaned, "fetchdef", sent_fetchdef(copied, live));
        explain.object.data.clearRetainingCapacity();
        var it = cleaned.object.iterator();
        while (it.next()) |kv| h.setp(explain, kv.key_ptr.*, kv.value_ptr.*);
    }
    // explain.result is a to_value snapshot, never the live result.
    if (h.getp(explain, "result") == .object) {
        h.del_prop(h.to_map(h.getp(explain, "result")), h.vstr("err"));
    }
}

pub fn make_error_util(ctx: *Context) E!Value {
    const in_err = ctx.take_err();

    const op = ctx.op;
    var opname = op.name;
    if (opname.len == 0 or std.mem.eql(u8, opname, "_")) opname = "unknown operation";

    const result: *SdkResult = ctx.result orelse blk: {
        const r = SdkResult.make(h.omap());
        ctx.result = r;
        break :blk r;
    };
    result.ok = false;

    const the_err: *err.ProjectNameError = in_err orelse (result.err orelse ctx.make_error("unknown", "unknown error"));

    const errmsg = the_err.msg;
    const msg0 = fmt("ProjectNameSDK: {s}: {s}", .{ opname, errmsg });
    const msg = clean_str_util(ctx, msg0);

    result.err = null;

    const spec_val: Value = if (ctx.spec) |s| s.to_value() else h.vnull();

    clean_explain_util(ctx);

    const c = ctx.ctrl;
    if (c.has_explain()) {
        h.setp(c.explain, "err", h.jo(&.{.{ "message", h.vstr(msg) }}));
    }

    const sdk_err = err.ProjectNameError.make("", msg);
    // A hook's own error supplies the code as well as the message.
    sdk_err.code = clean_str_util(ctx, the_err.code);
    sdk_err.result = clean_util(ctx, result.to_value());
    sdk_err.spec = clean_util(ctx, spec_val);
    sdk_err.status = result.status;
    sdk_err.timeout = the_err.timeout;
    sdk_err.cause = clean_util(ctx, the_err.cause);
    if (the_err.@"resume") |token| sdk_err.@"resume" = clean_token(ctx, token);

    c.err = sdk_err;

    // Fire PreUnexpected so features hooked on it close/record error paths that
    // never reach PreDone (e.g. a PrePoint short-circuit). Fires after ctrl.err
    // is set so hooks can read the error; features guard against
    // double-recording when PreDone already fired.
    feature_hook_util(ctx, "PreUnexpected");

    if (c.throw != null and c.throw.? == false) {
        return result.resdata;
    }

    return ctx.fail_err(sdk_err);
}

fn clean_token(ctx: *Context, token: control_mod.ResumeToken) control_mod.ResumeToken {
    const pairs = h.A().alloc(control_mod.MatchPair, token.match.len) catch unreachable;
    for (token.match, 0..) |m, i| pairs[i] = .{ .key = clean_str_util(ctx, m.key), .value = clean_str_util(ctx, m.value) };
    return .{
        .entity = clean_str_util(ctx, token.entity),
        .match = pairs,
        .slot = clean_str_util(ctx, token.slot),
        .part = clean_str_util(ctx, token.part),
        .offset = token.offset,
        .size = token.size,
        .etag = clean_str_util(ctx, token.etag),
        .sha256 = clean_str_util(ctx, token.sha256),
    };
}

// ============================================================================
// feature add / hook / init
// ============================================================================

pub fn feature_add_util(ctx: *Context, f: Feature) void {
    const client = ctx.client orelse return;
    const fopts = f.add_options();
    if (fopts == .object) {
        const before = h.get_str(fopts, "__before__") orelse "";
        const after = h.get_str(fopts, "__after__") orelse "";
        const replace = h.get_str(fopts, "__replace__") orelse "";
        if (before.len != 0 or after.len != 0 or replace.len != 0) {
            const feats = &client.features;
            var i: usize = 0;
            while (i < feats.items.len) : (i += 1) {
                const nm = feats.items[i].name();
                if (before.len != 0 and std.mem.eql(u8, before, nm)) {
                    feats.insert(h.A(), i, f) catch {};
                    return;
                }
                if (after.len != 0 and std.mem.eql(u8, after, nm)) {
                    feats.insert(h.A(), i + 1, f) catch {};
                    return;
                }
                if (replace.len != 0 and std.mem.eql(u8, replace, nm)) {
                    feats.items[i] = f;
                    return;
                }
            }
        }
    }
    client.features.append(h.A(), f) catch {};
}

pub fn feature_hook_util(ctx: *Context, name: []const u8) void {
    const client = ctx.client orelse return;
    // Snapshot so a hook that mutates the feature set is safe to iterate.
    var snap: std.ArrayList(Feature) = .empty;
    for (client.features.items) |f| snap.append(h.A(), f) catch {};
    for (snap.items) |f| f.dispatch(name, ctx);
}

pub fn feature_init_util(ctx: *Context, f: Feature) void {
    const fname = f.name();
    var fopts = h.omap();
    const options = ctx.options;
    if (options == .object) {
        const feature_opts = h.to_map(h.getp(options, "feature"));
        if (feature_opts == .object) {
            const fo = h.to_map(h.getp(feature_opts, fname));
            if (fo == .object) fopts = fo;
        }
    }
    if (h.get_bool(fopts, "active") orelse false) {
        f.callInit(ctx, fopts);
    }
}

// ============================================================================
// make_options
// ============================================================================

// The model's options for a feature sit beneath the caller's, key by key: a
// key the caller sets replaces the default whole, so a list is never merged.
fn mo_feature_defaults(opts: Value, cfgfeature: Value) void {
    if (cfgfeature != .object) return;
    const given = h.getp(opts, "feature");
    if (given != .object and given != .null and !h.is_noval(given)) return;
    const out = h.omap();
    if (given == .object) {
        var git = given.object.iterator();
        while (git.next()) |kv| h.setp(out, kv.key_ptr.*, kv.value_ptr.*);
    }
    var cit = cfgfeature.object.iterator();
    while (cit.next()) |kv| {
        const dflt = h.getp(kv.value_ptr.*, "options");
        const fopts = h.getp(out, kv.key_ptr.*);
        const named = fopts == .object;
        if (dflt != .object) continue;
        if (!named and fopts != .null and !h.is_noval(fopts)) continue;
        if (!named and !is_true(h.getp(dflt, "active"))) continue;
        const merged = h.clone(dflt);
        if (named) {
            var fit = fopts.object.iterator();
            while (fit.next()) |f| h.setp(merged, f.key_ptr.*, f.value_ptr.*);
        }
        h.setp(out, kv.key_ptr.*, merged);
    }
    h.setp(opts, "feature", out);
}

fn mo_str_less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn mo_plain(val: Value, name: ?[]const u8) Value {
    if (val != .object) return val;
    const rbac = if (name) |n| std.mem.eql(u8, n, "rbac") else false;
    const out = h.omap();
    var it = val.object.iterator();
    while (it.next()) |kv| {
        const k = kv.key_ptr.*;
        if (std.mem.eql(u8, k, "entity") or (rbac and std.mem.eql(u8, k, "rules"))) continue;
        h.setp(out, k, kv.value_ptr.*);
    }
    return out;
}

// The options to scan for secrets. The feature map is keyed by feature
// names, not field names, so it is scanned as a list: `secrets` must not
// make every setting of that feature a secret. Entity blocks hold entity
// settings and seeded records, never a credential, so none is scanned, and
// nor are rbac's rules, keyed by entity and operation names. The raw scan
// still sees the feature list form, whose entries each carry `name`.
fn mo_without(opts: Value, keys: []const []const u8) Value {
    const out = h.omap();
    if (opts != .object) return out;
    var it = opts.object.iterator();
    outer: while (it.next()) |kv| {
        const key = kv.key_ptr.*;
        if (std.mem.eql(u8, key, "entity")) continue;
        for (keys) |k| {
            if (std.mem.eql(u8, key, k)) continue :outer;
        }
        const v = kv.value_ptr.*;
        if (std.mem.eql(u8, key, "feature") and (v == .object or v == .array)) {
            const list = h.olist();
            if (v == .object) {
                var fit = v.object.iterator();
                while (fit.next()) |f| list.array.append(mo_plain(f.value_ptr.*, f.key_ptr.*)) catch {};
            } else {
                for (v.array.data.items) |f| list.array.append(mo_plain(f, h.get_str(f, "name"))) catch {};
            }
            h.setp(out, key, list);
        } else if (std.mem.eql(u8, key, "test")) {
            h.setp(out, key, mo_plain(v, null));
        } else {
            h.setp(out, key, v);
        }
    }
    return out;
}

// The spec less the optional entries the options leave out, one per set:
// validating their alternatives is the bulk of a client's construction.
// Per thread, so no lock.
threadlocal var mo_given_optspecs: ?std.StringHashMap(Value) = null;

fn mo_given_optspec(optspec: Value, opts: Value) Value {
    const top = mo_unused_optional(optspec, opts);
    const named = mo_unused_optional(h.getp(optspec, "feature"), h.getp(opts, "feature"));
    if (0 == top.len and 0 == named.len) return optspec;
    var key: std.ArrayList(u8) = .empty;
    for (top) |name| {
        key.appendSlice(h.A(), name) catch {};
        key.append(h.A(), 0x1f) catch {};
    }
    key.append(h.A(), 0x1e) catch {};
    for (named) |name| {
        key.appendSlice(h.A(), name) catch {};
        key.append(h.A(), 0x1f) catch {};
    }
    if (null == mo_given_optspecs) mo_given_optspecs = std.StringHashMap(Value).init(h.A());
    const memo = &mo_given_optspecs.?;
    if (memo.get(key.items)) |spec| return spec;
    const spec = h.clone(optspec);
    for (top) |name| h.del_prop(spec, h.vstr(name));
    const feature = h.getp(spec, "feature");
    for (named) |name| h.del_prop(feature, h.vstr(name));
    memo.put(key.items, spec) catch {};
    return spec;
}

// An absent value gives no keys. A map spec left with no named key validates
// as open, unless its `$CHILD` names every given key anyway.
fn mo_unused_optional(spec: Value, given_in: Value) []const []const u8 {
    const given = if (given_in == .null) h.omap() else given_in;
    if (spec != .object or given != .object) return &.{};
    const keys = vs.keysof(h.A(), spec) catch return &.{};
    var drop: std.ArrayList([]const u8) = .empty;
    var named = false;
    for (keys.array.data.items) |k| {
        if (null != std.mem.indexOfScalar(u8, k.string, '$')) continue;
        if (null == given.object.get(k.string) and mo_optional_entry(h.getp(spec, k.string))) {
            drop.append(h.A(), k.string) catch {};
        } else {
            named = true;
        }
    }
    const child = vs.haskey(h.A(), spec, h.vstr("`$CHILD`")) catch false;
    return if (named or child) drop.items else &.{};
}

// [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
fn mo_optional_entry(spec: Value) bool {
    const count = h.get_elem(spec, .{ .integer = 1 }, h.vnull());
    const first = h.get_elem(spec, .{ .integer = 0 }, h.vnull());
    const last = h.get_elem(spec, .{ .integer = -1 }, h.vnull());
    const nkeys = if (vs.keysof(h.A(), count)) |keys| keys.array.data.items.len else |_| 0;
    const least = h.getp(count, "min");
    return spec == .array and first == .string and std.mem.eql(u8, "`$NOF`", first.string) and
        last == .string and std.mem.eql(u8, "`$NIL`", last.string) and count == .object and
        1 == nkeys and switch (least) {
        .integer => |n| 1 == n,
        .float => |n| 1 == n,
        else => false,
    };
}

pub fn make_options_util(ctx: *Context) E!Value {
    const options: Value = switch (ctx.options) {
        .object => ctx.options,
        else => h.omap(),
    };

    // Merge custom utility overrides onto the utility object (function values
    // are shared by reference).
    const custom_utils = h.to_map(h.getp(options, "utility"));
    if (custom_utils == .object) {
        if (ctx.utility) |utility| {
            const custom = utility.custom;
            var it = custom_utils.object.iterator();
            while (it.next()) |kv| h.setp(custom, kv.key_ptr.*, kv.value_ptr.*);
        }
    }

    // `auth: null` is the documented way to suppress auth outright, and
    // prepare_auth honours it before it ever reads the apikey. It cannot
    // survive validate: a stored null reads as "no value", so the optspec
    // `auth` default fires and the suppression becomes "use the default auth"
    // - transmitting the credential the caller withheld. Withhold the key for
    // validate, then put the null back. Same fix as ts/js/go make_options.
    //
    // Value has no separate undefined variant (is_noval IS `== .null`), so
    // getp cannot tell an absent key from a stored null. The raw MapRef.get
    // optional can: a null OPTIONAL is absent, a `.null` payload is a stored
    // JSON null.
    const auth_suppressed = switch (options) {
        .object => |m| if (m.get("auth")) |a| a == .null else false,
        else => false,
    };

    var opts = h.clone(options);

    const config = ctx.config;
    var cfgopts: Value = switch (h.to_map(h.getp(config, "options"))) {
        .object => h.to_map(h.getp(config, "options")),
        else => h.omap(),
    };
    const sdkname: []const u8 = switch (h.getpath(&.{ "main", "name" }, config)) {
        .string => |s| if (0 < s.len) s else "SDK",
        else => "SDK",
    };

    // The secret registry exists BEFORE validation, fed from the raw input, so
    // the constructor's own rejection of a mistyped credential is clean too.
    const cfgclean = h.to_map(h.getp(cfgopts, "clean"));
    const rawclean = h.to_map(h.getp(opts, "clean"));
    const cleancfg = make_clean_config(h.merge(h.ja(&.{
        h.omap(),
        h.clone(h.getp(schema.shared_optspec(), "clean")),
        if (cfgclean == .object) h.clone(cfgclean) else h.omap(),
        if (rawclean == .object) h.clone(rawclean) else h.omap(),
    })));
    clean_add_sensitive_cfg(cleancfg, mo_without(opts, &.{"clean"}));
    for (clean_splitvalues(h.getp(cfgclean, "values"))) |raw| clean_add_cfg(cleancfg, raw);
    for (clean_splitvalues(h.getp(rawclean, "values"))) |raw| clean_add_cfg(cleancfg, raw);

    // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    const scheme = try auth_scheme(ctx, cleancfg, config, options, sdkname);
    if (scheme) |sc| {
        const scheme_auth = h.getp(sc, "auth");
        if (scheme_auth == .object) {
            cfgopts = h.clone(cfgopts);
            h.setp(cfgopts, "auth", h.clone(scheme_auth));
        }
    }

    if (auth_suppressed) h.del_prop(opts, h.vstr("auth"));

    // Feature add-order. options.feature may be an ordered list of
    // { name, active, ...opts } entries (the list position IS the order in
    // which features are added), or a { name: {opts} } map. Normalize a list
    // to a map (so merge/validate are unchanged) and remember the explicit
    // order; a map defaults to test-first so the `test` mock transport is
    // installed as the base of the transport wrapper chain.
    const feature_order = h.olist();
    const raw_feature = h.getp(opts, "feature");
    if (raw_feature == .array) {
        const fmap = h.omap();
        for (raw_feature.array.data.items) |entry| {
            if (entry == .object) {
                if (h.get_str(entry, "name")) |nm| {
                    const fopts = h.clone(entry);
                    h.del_prop(fopts, h.vstr("name"));
                    h.setp(fmap, nm, fopts);
                    feature_order.array.append(h.vstr(nm)) catch {};
                }
            }
        }
        h.setp(opts, "feature", fmap);
    }

    mo_feature_defaults(opts, h.getp(config, "feature"));

    // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
    //
    // Built from the model: `main.kit.optspec` for the standard options, plus
    // one entry per feature this target carries, from that feature's own
    // `config.options` / `config.optspec`. Editing this file to add an option
    // would put it back where it was - one of twenty hand-maintained copies of
    // a schema nothing cross-checked - so add it to the model instead and
    // every ported target validates it.
    //
    // Parsed once and shared: make_options validates AGAINST the spec and
    // writes into the options, never into the spec.
    const optspec = schema.shared_optspec();

    // Preserve system.fetch before merge/validate (validation strips it).
    const sys_fetch = h.getpath(&.{ "system", "fetch" }, opts);

    // CLONE the config side: `config` is a process-wide singleton
    // (config.shared_config) and merge uses its nested maps as merge TARGETS,
    // so without this one client's options (headers, server, ...) are written
    // into the shared config and inherited by every client built after it.
    const merged = vs.merge(h.A(), h.ja(&.{ h.omap(), h.clone(cfgopts), opts }), vs.MAXDEPTH) catch opts;
    const vres = vs.validate(h.A(), merged, mo_given_optspec(optspec, merged)) catch null;
    if (vres) |vr| {
        if (vr.err) |msg| {
            return ctx.fail("options_invalid", clean_string(clean_view(cleancfg), msg));
        }
        if (vr.out == .object) opts = vr.out;
    }

    // Restore the suppression the optspec default would otherwise erase. setp
    // does a direct map put, so the explicit null is STORED, not treated as a
    // delete.
    if (auth_suppressed) h.setp(opts, "auth", h.vnull());

    const testmode =
        is_true(h.getpath(&.{ "test", "active" }, opts)) or
        is_true(h.getpath(&.{ "feature", "test", "active" }, opts));

    // A server named by the caller gives the base URL, unless the caller gave
    // one, and its own variables' defaults.
    var server = h.getp(opts, "server");
    switch (h.getp(options, "server")) {
        .string => |wanted| {
            var named: Value = h.vnull();
            var found = false;
            var names: std.ArrayList(u8) = .empty;
            switch (h.getp(config, "servers")) {
                .array => |l| {
                    for (l.data.items) |sv| {
                        switch (h.getp(sv, "name")) {
                            .string => |sn| {
                                if (0 < names.items.len) names.appendSlice(h.A(), ", ") catch {};
                                names.appendSlice(h.A(), sn) catch {};
                                if (!found and std.mem.eql(u8, sn, wanted)) {
                                    named = sv;
                                    found = true;
                                }
                            },
                            else => {},
                        }
                    }
                },
                else => {},
            }
            if (!found) {
                const declared: []const u8 = if (0 == names.items.len) "none" else names.items;
                return ctx.fail("server_unknown", clean_string(clean_view(cleancfg), fmt(
                    "{s}: no server is named '{s}': the API declares {s}",
                    .{ sdkname, wanted, declared },
                )));
            }
            const based = switch (h.getp(options, "base")) {
                .string => |b| 0 < b.len,
                else => false,
            };
            if (!based) h.setp(opts, "base", h.getp(named, "url"));
            server = h.getp(named, "variables");
        },
        else => {},
    }

    // Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
    // Every placeholder must resolve to a non-empty value: from the server
    // variables. A placeholder that resolves to "" is a construction ERROR in
    // live mode - the URL cannot work - but in test mode substitutes the
    // deterministic value "test-<name>" so offline tests need no configuration.
    //
    // Scanned by hand: a placeholder is `{` followed by [A-Za-z0-9_]+ and `}`;
    // anything else is literal text, so a stray brace in a URL is left alone.
    switch (h.getp(opts, "base")) {
        .string => |base| {
            if (null != std.mem.indexOfScalar(u8, base, '{')) {
                var out: std.ArrayList(u8) = .empty;
                var i: usize = 0;
                while (i < base.len) {
                    if ('{' != base[i]) {
                        out.append(h.A(), base[i]) catch {};
                        i += 1;
                        continue;
                    }
                    var j = i + 1;
                    while (j < base.len and (std.ascii.isAlphanumeric(base[j]) or '_' == base[j])) {
                        j += 1;
                    }
                    if (j >= base.len or '}' != base[j] or j == i + 1) {
                        out.append(h.A(), base[i]) catch {};
                        i += 1;
                        continue;
                    }
                    const name = base[i + 1 .. j];
                    const val: []const u8 = switch (h.getp(server, name)) {
                        .string => |s| s,
                        else => "",
                    };
                    if (0 == val.len) {
                        if (testmode) {
                            out.appendSlice(h.A(), "test-") catch {};
                            out.appendSlice(h.A(), name) catch {};
                        } else {
                            return ctx.fail("server_var_required", fmt(
                                "{s}: the server variable '{s}' is required: the API " ++
                                    "base URL is '{s}' - pass .server = .{{ .{s} = \"...\" }} " ++
                                    "in the SDK options",
                                .{ sdkname, name, base, name },
                            ));
                        }
                    } else {
                        out.appendSlice(h.A(), val) catch {};
                    }
                    i = j + 1;
                }
                h.setp(opts, "base", h.vstr(out.toOwnedSlice(h.A()) catch base));
            }
        },
        else => {},
    }

    // An active feature is one this SDK generates, or one an extension
    // carries (station's adopt path): new_with names those in shared.
    {
        var generated: std.ArrayList([]const u8) = .empty;
        const genv = h.getp(config, "feature");
        if (genv == .object) {
            var git = genv.object.iterator();
            while (git.next()) |kv| generated.append(h.A(), kv.key_ptr.*) catch {};
        }
        std.mem.sort([]const u8, generated.items, {}, mo_str_less);
        var unknown: ?[]const u8 = null;
        const fmapv = h.getp(opts, "feature");
        if (fmapv == .object) {
            var fit = fmapv.object.iterator();
            while (fit.next()) |kv| {
                if (!is_true(h.getp(kv.value_ptr.*, "active"))) continue;
                var known = false;
                for (generated.items) |g| {
                    if (std.mem.eql(u8, g, kv.key_ptr.*)) known = true;
                }
                if (is_true(h.getp(h.getp(ctx.shared, "extend$"), kv.key_ptr.*))) known = true;
                if (!known and (null == unknown or mo_str_less({}, kv.key_ptr.*, unknown.?))) {
                    unknown = kv.key_ptr.*;
                }
            }
        }
        if (unknown) |fname| {
            var names: std.ArrayList(u8) = .empty;
            for (generated.items) |g| {
                if (0 < names.items.len) names.appendSlice(h.A(), ", ") catch {};
                names.appendSlice(h.A(), g) catch {};
            }
            const declared: []const u8 = if (0 == names.items.len) "none" else names.items;
            return ctx.fail("feature_unknown", clean_string(clean_view(cleancfg), fmt(
                "{s}: no feature is named '{s}': the SDK generates {s}",
                .{ sdkname, fname, declared },
            )));
        }
    }

    // Refused without the credential the scheme needs, unless auth is off,
    // the client is in test mode, or the secrets feature supplies it later.
    if (!auth_suppressed and !testmode and !h.secrets_active(opts)) {
        var missing: std.ArrayList(u8) = .empty;
        var count: usize = 0;
        const credential = if (scheme) |sc| h.getp(sc, "credential") else h.getp(config, "credential");
        switch (if (credential == .array) credential else h.getp(config, "credential")) {
            .array => |l| {
                for (l.data.items) |item| {
                    if (item != .string) continue;
                    const have = switch (h.getp(opts, item.string)) {
                        .string => |v| 0 < v.len,
                        else => false,
                    };
                    if (!have) {
                        if (0 < count) missing.appendSlice(h.A(), " and ") catch {};
                        missing.appendSlice(h.A(), item.string) catch {};
                        count += 1;
                    }
                }
            },
            else => {},
        }
        if (0 < count) {
            const plural: []const u8 = if (1 < count) "s" else "";
            return ctx.fail("auth_required", clean_string(clean_view(cleancfg), fmt(
                "{s}: the API requires a credential: set the {s} option{s}, or, for a " ++
                    "client that calls only endpoints needing no credential, pass .auth = null",
                .{ sdkname, missing.items, plural },
            )));
        }
    }

    if (scheme) |sc| {
        if (!auth_suppressed) {
            const authv = h.getp(opts, "auth");
            if (authv == .object) h.setp(authv, "scheme", h.getp(sc, "name"));
            const signs = switch (h.getp(sc, "kind")) {
                .string => |k| std.mem.eql(u8, k, "hmac"),
                else => false,
            };
            if (signs and !testmode and !is_true(h.getpath(&.{ "feature", "hmac", "active" }, opts))) {
                const name = h.scalar_str(h.getp(sc, "name"));
                const why: []const u8 = if (h.getp(h.getp(config, "feature"), "hmac") == .object)
                    "is not active: set feature.hmac.active, or"
                else
                    "is not in this SDK:";
                return ctx.fail("hmac_inactive", clean_string(clean_view(cleancfg), fmt(
                    "{s}: the auth scheme '{s}' signs every request, and the hmac feature " ++
                        "that signs {s} choose another scheme with auth.scheme",
                    .{ sdkname, name, why },
                )));
            }
        }
    }

    // Restore system.fetch.
    if (!h.is_noval(sys_fetch)) {
        const sysv = h.getp(opts, "system");
        if (sysv == .object) {
            h.setp(sysv, "fetch", sys_fetch);
        } else {
            h.setp(opts, "system", h.jo(&.{.{ "fetch", sys_fetch }}));
        }
    }

    // Resolve the feature add-order: an explicit list order (above) wins, and
    // the names it leaves out follow it test-first, then sorted, so the outcome
    // is deterministic and `test` is the base transport of a map.
    {
        const fmapv = h.getp(opts, "feature");
        if (fmapv == .object) {
            var names: std.ArrayList([]const u8) = .empty;
            var nit = fmapv.object.iterator();
            while (nit.next()) |kv| {
                var ordered = false;
                for (feature_order.array.data.items) |g| {
                    if (g == .string and std.mem.eql(u8, g.string, kv.key_ptr.*)) ordered = true;
                }
                if (!ordered) names.append(h.A(), kv.key_ptr.*) catch {};
            }
            std.mem.sort([]const u8, names.items, {}, mo_str_less);
            var rest: std.ArrayList([]const u8) = .empty;
            var has_test = false;
            for (names.items) |nm| {
                if (std.mem.eql(u8, nm, "test")) has_test = true;
            }
            if (has_test) rest.append(h.A(), "test") catch {};
            for (names.items) |nm| {
                if (!std.mem.eql(u8, nm, "test")) rest.append(h.A(), nm) catch {};
            }
            // Station's transport wrap sits just outside the base transport, so a
            // map-form activation hoists it to just after test, or first.
            var si: ?usize = null;
            for (rest.items, 0..) |nm, i| {
                if (std.mem.eql(u8, nm, "station")) si = i;
            }
            if (si) |i| {
                _ = rest.orderedRemove(i);
                rest.insert(h.A(), if (has_test) 1 else 0, "station") catch {};
            }
            for (rest.items) |nm| feature_order.array.append(h.vstr(nm)) catch {};
        }
    }

    const derived = h.jo(&.{
        .{ "featureorder", feature_order },
        .{ "testmode", h.vbool(testmode) },
    });
    if (scheme) |sc| {
        if (!auth_suppressed) h.setp(derived, "scheme", h.clone(sc));
    }
    h.setp(opts, "__derived__", derived);

    // Beside the options, not in them: options_map hands them to callers.
    ctx.cleancfg = cleancfg;

    // Again over the merged result: the config's own defaults can carry one.
    clean_add_sensitive_cfg(cleancfg, mo_without(opts, &.{ "clean", "__derived__" }));

    return opts;
}

// The caller's scheme, else the named server's, else the default server's
// where the caller gave no base, else the primary.
fn auth_scheme(ctx: *Context, cleancfg: Value, config: Value, given: Value, sdkname: []const u8) E!?Value {
    const schemes = h.getp(config, "schemes");
    if (schemes != .array or 0 == schemes.array.data.items.len) return null;
    const given_auth: ?Value = if (given == .object) given.object.get("auth") else null;
    if (given_auth) |a| {
        if (a == .null) return null;
    }

    var server: Value = h.vnull();
    const servers = h.getp(config, "servers");
    const given_server = h.getp(given, "server");
    const given_base = h.getp(given, "base");
    if (servers == .array) {
        if (given_server == .string) {
            for (servers.array.data.items) |sv| {
                const sn = h.getp(sv, "name");
                if (sn == .string and std.mem.eql(u8, sn.string, given_server.string)) {
                    server = sv;
                    break;
                }
            }
        } else if (given_base != .string or 0 == given_base.string.len) {
            if (0 < servers.array.data.items.len) server = servers.array.data.items[0];
        }
    }

    const asked = h.getpath(&.{ "auth", "scheme" }, given);
    const named = h.getp(server, "scheme");
    const name: []const u8 = if (asked == .string and 0 < asked.string.len)
        asked.string
    else if (named == .string)
        named.string
    else
        "";
    if (0 == name.len) return schemes.array.data.items[0];

    // A declared name, else a kind exactly one scheme has.
    var found: ?Value = null;
    var kinded: std.ArrayList(Value) = .empty;
    var names: std.ArrayList(u8) = .empty;
    for (schemes.array.data.items) |sc| {
        const sn = h.getp(sc, "name");
        const kind = h.getp(sc, "kind");
        if (null == found and sn == .string and std.mem.eql(u8, sn.string, name)) found = sc;
        if (kind == .string and std.mem.eql(u8, kind.string, name)) kinded.append(h.A(), sc) catch {};
        if (sn == .string and 0 < sn.string.len) {
            if (0 < names.items.len) names.appendSlice(h.A(), ", ") catch {};
            names.appendSlice(h.A(), sn.string) catch {};
        }
    }
    if (null == found and 1 == kinded.items.len) found = kinded.items[0];
    if (null == found and 1 < kinded.items.len) {
        var choices: std.ArrayList(u8) = .empty;
        for (kinded.items) |sc| {
            if (0 < choices.items.len) choices.appendSlice(h.A(), ", ") catch {};
            choices.appendSlice(h.A(), h.scalar_str(h.getp(sc, "name"))) catch {};
        }
        return ctx.fail("scheme_ambiguous", clean_string(clean_view(cleancfg), fmt(
            "{s}: the API declares {d} '{s}' schemes: name one of {s}",
            .{ sdkname, kinded.items.len, name, choices.items },
        )));
    }
    const sc = found orelse {
        const declared: []const u8 = if (0 == names.items.len) "none" else names.items;
        return ctx.fail("scheme_unknown", clean_string(clean_view(cleancfg), fmt(
            "{s}: no auth scheme is named '{s}': the API declares {s}",
            .{ sdkname, name, declared },
        )));
    };

    // PrepareAuth places a credential where the primary scheme does, and nowhere else.
    const placed = scheme_where(h.getp(sc, "auth"));
    const primary = scheme_where(h.getpath(&.{ "options", "auth" }, config));
    const signs = switch (h.getp(sc, "kind")) {
        .string => |k| std.mem.eql(u8, k, "hmac"),
        else => false,
    };
    if (!signs and !std.mem.eql(u8, placed, primary)) {
        return ctx.fail("scheme_placement", clean_string(clean_view(cleancfg), fmt(
            "{s}: the auth scheme '{s}' sends its credential in the {s}, " ++
                "and this client places one in the {s}",
            .{ sdkname, name, placed, primary },
        )));
    }

    return sc;
}

fn scheme_where(auth: Value) []const u8 {
    const in = h.getp(auth, "in");
    return if (in == .string and 0 < in.string.len) in.string else "header";
}

// ============================================================================
// make_point (and the rbac PrePoint short-circuit)
// ============================================================================

// How many path segments a point has.
fn point_parts_len(point: Value) i64 {
    const parts = h.getp(point, "parts");
    if (parts != .array) return 0;
    return @intCast(parts.array.data.items.len);
}

// Does this point's path end in a parameter? A record route ends in the
// record's identifier (/boards/{id}); a cross-reference that also returns the
// entity ends in the relationship's name (/posts/{id}/author). That, then
// fewest segments, is what tells the entity's own route from a
// cross-reference. The same rule runs at generation time, in
// helpers/opShape.ts — both sides must move together.
fn point_terminal_param(point: Value) bool {
    const parts = h.getp(point, "parts");
    if (parts != .array) return false;
    const items = parts.array.data.items;
    if (0 == items.len) return false;
    const last = items[items.len - 1];
    if (last != .string) return false;
    return 0 < last.string.len and '{' == last.string[0];
}

fn own_point(points: []const Value) Value {
    var best = points[0];
    for (points) |cand| {
        const cand_term = point_terminal_param(cand);
        const best_term = point_terminal_param(best);
        if (cand_term != best_term) {
            if (cand_term) best = cand;
        } else if (point_parts_len(cand) < point_parts_len(best)) {
            best = cand;
        }
    }
    return best;
}

// The path parameters of a point that neither the call nor the entity gives a
// value for, looked up as param_util looks them up.
fn unfilled_params(ctx: *Context, point: Value) [][]const u8 {
    var missing: std.ArrayList([]const u8) = .empty;
    const parts = h.getp(point, "parts");
    if (parts == .array) {
        for (parts.array.data.items) |part| {
            if (part != .string) continue;
            const text = part.string;
            if (text.len < 3 or '{' != text[0] or '}' != text[text.len - 1] or
                std.mem.indexOfAny(u8, text[1 .. text.len - 1], "{}/") != null) continue;
            const name = text[1 .. text.len - 1];
            if (h.is_noval(param_value(ctx, point, name))) missing.append(h.A(), name) catch {};
        }
    }
    return missing.toOwnedSlice(h.A()) catch &.{};
}

// Whether the call or its entity holds a select.exist key of a point: one of
// the point's path parameters wherever param_util would find it, any other
// key in the call's argument or the entity's selector.
fn point_has(ctx: *Context, reqselector: Value, selector: Value, point: Value, key: []const u8) bool {
    const pl: Value = h.getpath(&.{ "args", "params" }, point);
    if (pl == .array) {
        for (pl.array.data.items) |pd| {
            const name = h.getp(pd, "name");
            if (name == .string and std.mem.eql(u8, name.string, key)) {
                return !h.is_noval(param_value(ctx, point, key));
            }
        }
    }
    return !h.is_noval(h.getp(reqselector, key)) or !h.is_noval(h.getp(selector, key));
}

// How many of a point's path parameters the call's own argument names, under
// the parameter's name or the point's alias for it.
fn point_named(reqselector: Value, point: Value) i64 {
    var count: i64 = 0;
    const pl: Value = h.getpath(&.{ "args", "params" }, point);
    if (pl != .array) return count;
    for (pl.array.data.items) |pd| {
        const name = h.getp(pd, "name");
        if (name != .string) continue;
        const akey = param_alias(point, name.string);
        if (!h.is_noval(h.getp(reqselector, name.string)) or
            (akey.len != 0 and !h.is_noval(h.getp(reqselector, akey)))) count += 1;
    }
    return count;
}

// The fields the action's points' select.exist lists that neither the call
// nor the entity holds, each named once; null when no point declares it.
fn absent_fields(ctx: *Context, points: Value, plen: i64, action: Value, reqselector: Value, selector: Value) ?[][]const u8 {
    var missing: std.ArrayList([]const u8) = .empty;
    var acting = false;
    var i: i64 = 0;
    while (i < plen) : (i += 1) {
        const cand = h.get_elem(points, h.vnum(i), h.vnull());
        const select = h.to_map(h.getp(cand, "select"));
        if (!h.veq(action, h.getp(select, "$action"))) continue;
        acting = true;
        const exist = h.getp(select, "exist");
        if (exist != .array) continue;
        for (exist.array.data.items) |ek| {
            if (ek != .string) continue;
            const key = ek.string;
            if (point_has(ctx, reqselector, selector, cand, key)) continue;
            var seen = false;
            for (missing.items) |m| seen = seen or std.mem.eql(u8, m, key);
            if (!seen) missing.append(h.A(), key) catch {};
        }
    }
    if (!acting) return null;
    return missing.toOwnedSlice(h.A()) catch &.{};
}

// Once the point is known, a body of bytes it answers is refused and the
// sources its binary fields carry are lifted out of the data.
pub fn make_point_util(ctx: *Context) E!Value {
    const point = try select_point(ctx);
    try binary.bytes_refused(ctx);
    try binary.lift_sources(ctx);
    return point;
}

fn select_point(ctx: *Context) E!Value {
    if (ctx.out_get("point")) |ov| {
        switch (ov) {
            .err => |e| return ctx.fail_err(e),
            .val => |v| {
                if (v == .object) {
                    ctx.point = v;
                    return v;
                }
            },
            else => {},
        }
    }

    const op = ctx.op;
    const options = ctx.options;

    const allow_op: []const u8 = switch (h.getpath(&.{ "allow", "op" }, options)) {
        .string => |s| s,
        else => "",
    };
    const allow_val = h.getpath(&.{ "allow", "op" }, options);
    const admitted = for (h.op_keys(ctx)) |key| {
        if (h.allow_list_has(allow_val, key)) break true;
    } else false;
    if (!admitted) {
        const opname = if (h.op_action(ctx)) |action| fmt("{s}:{s}", .{ op.name, action }) else op.name;
        return ctx.fail("point_op_allow", fmt("Operation \"{s}\" not allowed by SDK option allow.op value: \"{s}\"", .{ opname, allow_op }));
    }

    const points = op.points;
    const plen = h.sizeOf(points);

    if (plen == 0) {
        return ctx.fail("point_no_points", fmt("Operation \"{s}\" has no endpoint definitions.", .{op.name}));
    }

    const reqselector: Value = if (std.mem.eql(u8, op.input, "data")) ctx.reqdata else ctx.reqmatch;
    const selector: Value = if (std.mem.eql(u8, op.input, "data")) ctx.data else ctx.mtch;

    // A lone point still needs the call's action to agree with its own; the
    // selection below refuses a mismatch either way.
    const lone = h.get_elem(points, h.vnum(0), h.vnull());
    if (plen == 1 and h.veq(h.getp(reqselector, "$action"), h.getp(h.to_map(h.getp(lone, "select")), "$action"))) {
        ctx.point = lone;
    } else {
        // Of the points the call satisfies, the one whose path it names most
        // closely; the first of equals.
        var point: Value = h.vnull();
        var best: i64 = -1;
        var i: i64 = 0;
        while (i < plen) : (i += 1) {
            const cand = h.get_elem(points, h.vnum(i), h.vnull());
            const select_def = h.to_map(h.getp(cand, "select"));
            var found = true;

            if (!h.is_noval(selector) and !h.is_noval(select_def)) {
                const exist = h.getp(select_def, "exist");
                if (exist == .array) {
                    for (exist.array.data.items) |ek| {
                        if (ek == .string) {
                            if (!point_has(ctx, reqselector, selector, cand, ek.string)) {
                                found = false;
                                break;
                            }
                        }
                    }
                }
            }

            if (found) {
                const req_action = h.getp(reqselector, "$action");
                const select_action = h.getp(select_def, "$action");
                if (!h.veq(req_action, select_action)) found = false;
            }

            if (found) {
                const score = point_named(reqselector, cand);
                if (best < score) {
                    point = cand;
                    best = score;
                }
            }
        }
        const matched = -1 < best;

        // select.exist can list more than the params needed to pick a point
        // (for /boards/{id} it is Trello's 17 optional query-includes), so a
        // plain {id} call matches NOTHING. Fall back to the entity's own
        // route rather than whichever point came last.
        if (!matched) {
            // A request naming an action reaches here only because that
            // action's own point failed its exist test, so it is unbuildable
            // whatever we pick. Refuse it BEFORE choosing a fallback: the
            // guard below compares the chosen point's $action and would wave
            // the request through whenever the fallback lands on the action
            // point itself.
            const unmatched_action = h.getp(reqselector, "$action");
            if (!h.is_noval(unmatched_action)) {
                if (absent_fields(ctx, points, plen, unmatched_action, reqselector, selector)) |absent| {
                    const missing = std.mem.join(h.A(), ", ", absent) catch "";
                    return ctx.fail("point_no_match", fmt("Operation \"{s}\" action \"{s}\" has no endpoint whose required fields are all given (missing: {s}).", .{ op.name, h.stringify(unmatched_action), missing }));
                }
                return ctx.fail("point_action_invalid", fmt("Operation \"{s}\" action \"{s}\" is not valid.", .{ op.name, h.stringify(unmatched_action) }));
            }

            // A call without an action falls back to a point without one, as
            // generation does, and only to a route the call can fill.
            var plain: std.ArrayList(Value) = .empty;
            var j: i64 = 0;
            while (j < plen) : (j += 1) {
                const cand = h.get_elem(points, h.vnum(j), h.vnull());
                if (h.is_noval(h.getp(h.to_map(h.getp(cand, "select")), "$action"))) plain.append(h.A(), cand) catch {};
            }
            if (0 == plain.items.len) {
                return ctx.fail("point_action_required", fmt("Operation \"{s}\" has only action endpoints; pass $action to choose one.", .{op.name}));
            }
            var fillable: std.ArrayList(Value) = .empty;
            for (plain.items) |cand| {
                if (0 == unfilled_params(ctx, cand).len) fillable.append(h.A(), cand) catch {};
            }

            if (0 == fillable.items.len) {
                const missing = std.mem.join(h.A(), ", ", unfilled_params(ctx, own_point(plain.items))) catch "";
                return ctx.fail("point_no_match", fmt("Operation \"{s}\" has no endpoint whose path parameters are all given (missing: {s}).", .{ op.name, missing }));
            }

            point = own_point(fillable.items);
        }

        const req_action = h.getp(reqselector, "$action");
        if (!h.is_noval(req_action) and !h.is_noval(point)) {
            const point_select = h.to_map(h.getp(point, "select"));
            const point_action = h.getp(point_select, "$action");
            if (!h.veq(req_action, point_action)) {
                return ctx.fail("point_action_invalid", fmt("Operation \"{s}\" action \"{s}\" is not valid.", .{ op.name, h.stringify(req_action) }));
            }
        }

        ctx.point = point;
    }

    return ctx.point;
}

// ============================================================================
// make_spec / make_url / make_fetch_def
// ============================================================================

pub fn make_spec_util(ctx: *Context) E!*Spec {
    if (ctx.out_get("spec")) |ov| {
        switch (ov) {
            // A PreSpec feature hook (e.g. validate) may short-circuit the
            // operation by storing an error here; surface it before the
            // request is built, the same way make_point surfaces
            // out["point"].
            .err => |e| return ctx.fail_err(e),
            .spec => |sp| {
                ctx.spec = sp;
                return sp;
            },
            else => {},
        }
    }

    const point = ctx.point;
    const options = ctx.options;

    const specmap = h.omap();
    h.setp(specmap, "base", h.getp(options, "base"));
    h.setp(specmap, "prefix", h.getp(options, "prefix"));
    h.setp(specmap, "suffix", h.getp(options, "suffix"));
    h.setp(specmap, "parts", h.getp(point, "parts"));
    h.setp(specmap, "step", h.vstr("start"));

    const spec = Spec.make(specmap);
    ctx.spec = spec;

    const method = prepare_method_util(ctx);
    spec.method = method;

    const allow_method: []const u8 = switch (h.getpath(&.{ "allow", "method" }, options)) {
        .string => |s| s,
        else => "",
    };
    if (!h.allow_list_has(h.getpath(&.{ "allow", "method" }, options), method)) {
        return ctx.fail("spec_method_allow", fmt("Method \"{s}\" not allowed by SDK option allow.method value: \"{s}\"", .{ method, allow_method }));
    }

    spec.params = prepare_params_util(ctx);
    spec.query = prepare_query_util(ctx);
    spec.headers = prepare_headers_util(ctx);

    // A call's accept names one declared response type, and wins over the client's.
    if (ctx.ctrl.accept) |want| {
        const accept = chosen_media(point, want) orelse {
            const declared = std.mem.join(h.A(), ", ", declared_media(point)) catch "";
            return ctx.fail("spec_accept_undeclared", fmt("Accept \"{s}\" is not a response type operation \"{s}\" declares (declared: {s}).", .{ want, ctx.op.name, if (declared.len == 0) "none" else declared }));
        };
        if (spec.headers == .object) {
            while (true) {
                var kit = spec.headers.object.iterator();
                const found: ?[]const u8 = while (kit.next()) |kv| {
                    if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, "accept")) break kv.key_ptr.*;
                } else null;
                _ = spec.headers.object.fetchOrderedRemove(found orelse break);
            }
        }
        h.setp(spec.headers, "accept", h.vstr(accept));
    }

    const kind: []const u8 = switch (h.getp(point, "kind")) {
        .string => |s| s,
        else => "",
    };

    if (std.mem.eql(u8, kind, "graphql")) {
        // GraphQL addresses one endpoint: no path parts, no query string,
        // and the body carries the operation. prepare_body is skipped
        // deliberately — it builds only a REST body, whereas
        // every GraphQL op posts one, including load/list/remove.
        spec.body = graphql_body_util(ctx);
        spec.path = "";
        // prepare_query already copied the op's match arguments into the
        // query string. Those same values are bound as operation variables,
        // so leaving them would send /graphql?id=i1.
        spec.query = h.omap();
        h.setp(spec.headers, "content-type", h.vstr(GRAPHQL_CONTENT_TYPE));
    } else {
        spec.body = try prepare_body_util(ctx);
        spec.path = prepare_path_util(ctx);
    }

    const c = ctx.ctrl;
    if (c.has_explain()) h.setp(c.explain, "spec", spec.to_value());

    const query = h.clone(spec.query);
    const spec2 = try prepare_auth_util(ctx);
    spec2.note_authquery(query);
    ctx.spec = spec2;
    return spec2;
}

// The {name} placeholders in a text, in order.
fn placeholders(text: []const u8) [][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if ('{' != text[i]) continue;
        const rest = text[i + 1 ..];
        const n = std.mem.indexOfAny(u8, rest, "{}/") orelse rest.len;
        if (0 < n and n < rest.len and '}' == rest[n]) {
            out.append(h.A(), text[i .. i + n + 2]) catch {};
            i += n + 1;
        }
    }
    return out.toOwnedSlice(h.A()) catch &.{};
}

pub fn make_url_util(ctx: *Context) E![]const u8 {
    const spec = ctx.spec orelse return ctx.fail("url_no_spec", "Expected context spec property to be defined.");
    const result = ctx.result orelse return ctx.fail("url_no_result", "Expected context result property to be defined.");

    var url = vs.join(h.A(), h.ja(&.{
        h.vstr(spec.base),
        h.vstr(spec.prefix),
        h.vstr(spec.path),
        h.vstr(spec.suffix),
    }), "/", true) catch "";

    // A route ending in a slash keeps it, as defined or as passed to direct(), for
    // Django, and a host with no path takes /, or luasocket reads a query as the host.
    const orig = h.getp(ctx.point, "orig");
    const slashed = (orig == .string and std.mem.endsWith(u8, orig.string, "/")) or
        std.mem.endsWith(u8, spec.path, "/");
    if (slashed and spec.suffix.len == 0 and !std.mem.endsWith(u8, url, "/")) {
        url = std.mem.concat(h.A(), u8, &.{ url, "/" }) catch url;
    }
    if (std.mem.indexOf(u8, url, "://")) |authority| {
        if (0 < authority and std.mem.indexOfAny(u8, url[authority + 3 ..], "/?#") == null) {
            url = std.mem.concat(h.A(), u8, &.{ url, "/" }) catch url;
        }
    }

    const resmatch = h.omap();

    if (spec.params == .object) {
        var it = spec.params.object.iterator();
        while (it.next()) |kv| {
            const key = kv.key_ptr.*;
            const val = kv.value_ptr.*;
            if (!h.is_noval(val)) {
                // A whole . or .. is a dot segment, which moves the request to another route.
                const text = h.scalar_str(val);
                if (std.mem.eql(u8, text, ".") or std.mem.eql(u8, text, "..")) {
                    return ctx.fail("url_param_invalid", fmt("URL path parameter {s} cannot be \"{s}\".", .{ key, text }));
                }
                const needle = fmt("{{{s}}}", .{key});
                const sub = h.esc_url(text);
                url = std.mem.replaceOwned(u8, h.A(), url, needle, sub) catch url;
                h.setp(resmatch, key, val);
            }
        }
    }

    // A placeholder left in the route would send the request to the wrong route.
    // The base's own placeholders are server variables, resolved with the options.
    var blen = spec.base.len;
    while (0 < blen and '/' == spec.base[blen - 1]) blen -= 1;
    const route = if (std.mem.startsWith(u8, url, spec.base[0..blen])) url[blen..] else url;
    const unfilled = placeholders(route);
    if (0 < unfilled.len) {
        return ctx.fail("url_param_missing", fmt("URL path has no value for {s}.", .{std.mem.join(h.A(), ", ", unfilled) catch ""}));
    }

    var qsep: []const u8 = "?";
    if (spec.query == .object) {
        var it = spec.query.object.iterator();
        while (it.next()) |kv| {
            const key = kv.key_ptr.*;
            const val = kv.value_ptr.*;
            if (!h.is_noval(val)) {
                for (query_pairs(ctx.point, key, val)) |pair| {
                    url = fmt("{s}{s}{s}", .{ url, qsep, pair });
                    qsep = "&";
                }
                // Sent with the request, never recorded as the entity's match.
                if (!spec.authquery_has(key)) h.setp(resmatch, key, val);
            }
        }
    }

    result.resmatch = resmatch;
    return url;
}

fn query_delimiter(style: []const u8) []const u8 {
    if (std.mem.eql(u8, style, "spaceDelimited")) return "%20";
    if (std.mem.eql(u8, style, "pipeDelimited")) return "%7C";
    if (std.mem.eql(u8, style, "tabDelimited")) return "%09";
    return ",";
}

// The point's query argument that travels under key: by its orig, else its name.
fn query_arg(point: Value, key: []const u8) Value {
    const ql: Value = h.getpath(&.{ "args", "query" }, point);
    if (ql != .array) return h.vnull();
    for ([_][]const u8{ "orig", "name" }) |field| {
        for (ql.array.data.items) |qd| {
            const wire = h.getp(qd, field);
            if (wire == .string and std.mem.eql(u8, wire.string, key)) return qd;
        }
    }
    return h.vnull();
}

// A query value as its parameter's style and explode send it, where OpenAPI's
// default is form and exploded. An empty list or map sends nothing.
fn query_pairs(point: Value, key: []const u8, val: Value) []const []const u8 {
    var pairs = std.array_list.Managed([]const u8).init(h.A());
    const is_list = val == .array;
    const is_map = val == .object;
    if (!is_list and !is_map) {
        pairs.append(fmt("{s}={s}", .{ h.esc_url(key), h.esc_url(h.scalar_str(val)) })) catch {};
        return pairs.items;
    }
    const arg = query_arg(point, key);
    const style_v = h.getp(arg, "style");
    const style: []const u8 = if (style_v == .string) style_v.string else "form";
    const explode_v = h.getp(arg, "explode");
    const explode = if (explode_v == .bool) explode_v.bool else std.mem.eql(u8, style, "form");
    var parts = std.array_list.Managed([]const u8).init(h.A());
    const entries = vs.items(h.A(), val) catch h.ja(&.{});
    for (entries.array.data.items) |entry| {
        const k = entry.array.data.items[0].string;
        const v = entry.array.data.items[1];
        if (is_map and std.mem.eql(u8, style, "deepObject")) {
            const name = fmt("{s}[{s}]", .{ key, k });
            pairs.append(fmt("{s}={s}", .{ h.esc_url(name), h.esc_url(h.scalar_str(v)) })) catch {};
        } else if (explode) {
            const name = if (is_list) key else k;
            pairs.append(fmt("{s}={s}", .{ h.esc_url(name), h.esc_url(h.scalar_str(v)) })) catch {};
        } else if (is_list) {
            parts.append(h.esc_url(h.scalar_str(v))) catch {};
        } else {
            parts.append(h.esc_url(k)) catch {};
            parts.append(h.esc_url(h.scalar_str(v))) catch {};
        }
    }
    if (0 < parts.items.len) {
        const joined = std.mem.join(h.A(), query_delimiter(style), parts.items) catch "";
        pairs.append(fmt("{s}={s}", .{ h.esc_url(key), joined })) catch {};
    }
    return pairs.items;
}

pub fn make_fetch_def_util(ctx: *Context) E!Value {
    const spec = ctx.spec orelse return ctx.fail("fetchdef_no_spec", "Expected context spec property to be defined.");

    if (ctx.result == null) ctx.result = SdkResult.make(h.omap());

    spec.step = "prepare";

    const url = try make_url_util(ctx);
    spec.url = url;

    const fetchdef = h.omap();
    h.setp(fetchdef, "url", h.vstr(url));
    h.setp(fetchdef, "method", h.vstr(spec.method));
    h.setp(fetchdef, "headers", spec.headers);
    if (ctx.ctrl.signal == .function) h.setp(fetchdef, "signal", ctx.ctrl.signal);

    // The context's transfer record, named so a transport can tell a file
    // transfer from a record request.
    if (ctx.transfer()) |t| {
        h.setp(fetchdef, "transfer", h.jo(&.{ .{ "slot", h.vstr(t.slot) }, .{ "direction", h.vstr(t.direction) } }));
        // A file read in core asks for the bytes as stored; the feature asks for itself.
        const sent = h.getp(fetchdef, "headers");
        if (std.mem.eql(u8, t.direction, "read") and t.receive == null and sent == .object) {
            while (true) {
                var kit = sent.object.iterator();
                const named: ?[]const u8 = while (kit.next()) |kv| {
                    if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, "accept-encoding")) break kv.key_ptr.*;
                } else null;
                _ = sent.object.fetchOrderedRemove(named orelse break);
            }
            h.setp(sent, "accept-encoding", h.vstr("identity"));
        }
    }

    // A body that streams goes to the transport as a reader: `body` is a
    // function answering the next chunk ("" at the end), and `reopen` one
    // answering a fresh body, present only when every source can be read again.
    if (ctx.plan) |plan| {
        if (plan.spent()) {
            return ctx.fail("binary_source_spent", "A stream source is read once, and this one has been: build a new one to send it again.");
        }
        while (true) {
            var kit = spec.headers.object.iterator();
            const named: ?[]const u8 = while (kit.next()) |kv| {
                if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, "content-length")) break kv.key_ptr.*;
            } else null;
            _ = spec.headers.object.fetchOrderedRemove(named orelse break);
        }
        if (plan.size()) |n| h.setp(spec.headers, "content-length", h.vstr(fmt("{d}", .{n})));
        h.setp(fetchdef, "headers", spec.headers);
        h.setp(fetchdef, "body", planBody(ctx, plan));
        if (plan.replayable()) {
            const again = h.A().create(PlanOpen) catch unreachable;
            again.* = .{ .ctx = ctx, .plan = plan };
            h.setp(fetchdef, "reopen", h.callable(@ptrCast(again), PlanOpen.call));
        }
        return fetchdef;
    }

    // A map or a list is JSON, and so is a scalar on a point that declares a
    // JSON body. Anything else goes as given.
    const body = spec.body;
    if (!h.is_noval(body)) {
        const encode = switch (body) {
            .object, .array => true,
            .string, .integer, .float, .number_string, .bool => is_json_request(ctx.point),
            else => false,
        };
        if (encode) {
            h.setp(fetchdef, "body", h.vstr(h.jsonify_compact(body)));
        } else {
            h.setp(fetchdef, "body", body);
        }
    }

    return fetchdef;
}

const PlanChunks = struct {
    reader: binary.Reader,
    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *PlanChunks = @ptrCast(@alignCast(p));
        const buf = h.A().alloc(u8, 65536) catch return h.vnull();
        return switch (self.reader.read(buf)) {
            .n => |n| h.vstr(buf[0..n]),
            .err => h.vnull(),
        };
    }
};

const PlanOpen = struct {
    ctx: *Context,
    plan: *binary.BodyPlan,
    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *PlanOpen = @ptrCast(@alignCast(p));
        return planBody(self.ctx, self.plan);
    }
};

// One attempt's body as the transport reads it: the next chunk per call, an
// empty one at the end, null on a source's failure (the plan records it).
fn planBody(ctx: *Context, plan: *binary.BodyPlan) Value {
    const c = h.A().create(PlanChunks) catch unreachable;
    c.* = .{ .reader = plan.open(ctx.transfer()) };
    return h.callable(@ptrCast(c), PlanChunks.call);
}

// ============================================================================
// make_request / make_response / make_result
// ============================================================================

pub fn make_request_util(ctx: *Context) E!*Response {
    if (ctx.out_get("request")) |ov| {
        switch (ov) {
            .response => |resp| return resp,
            // A PreRequest hook (the binary feature's switches) refuses here.
            .err => |e| return ctx.fail_err(e),
            else => {},
        }
    }

    const response = Response.make(h.omap());
    ctx.result = SdkResult.make(h.omap());

    const spec = ctx.spec orelse return ctx.fail("request_no_spec", "Expected context spec property to be defined.");

    const fetchdef = make_fetch_def_util(ctx) catch {
        response.err = ctx.take_err();
        ctx.response = response;
        spec.step = "postrequest";
        return response;
    };

    // A copy without the transfer: what it later holds is never shown.
    const c = ctx.ctrl;
    if (c.has_explain()) {
        const shown = h.omap();
        if (fetchdef == .object) {
            var it = fetchdef.object.iterator();
            while (it.next()) |kv| {
                if (!std.mem.eql(u8, kv.key_ptr.*, "transfer") and !std.mem.eql(u8, kv.key_ptr.*, "reopen")) {
                    h.setp(shown, kv.key_ptr.*, kv.value_ptr.*);
                }
            }
        }
        h.setp(c.explain, "fetchdef", shown);
    }

    // What the transport is handed, for the hooks after this step.
    ctx.out_set("fetchdef", .{ .val = fetchdef });

    spec.step = "prerequest";

    const url = h.get_str(fetchdef, "url") orelse "";
    const fetched = if (c.cancelled()) ctx.fail("request_aborted", "request aborted") else ctx.util().fetch(ctx, url, fetchdef);

    var out_resp: *Response = response;
    if (fetched) |fv| {
        switch (fv) {
            .object => {
                transfer_mod.registerLocation(ctx, url, h.getp(fv, "headers"));
                out_resp = Response.make(fv);
            },
            .null => {
                const r = Response.make(h.omap());
                r.err = ctx.make_error("request_no_response", "response: undefined");
                out_resp = r;
            },
            else => {
                response.err = ctx.make_error("request_invalid_response", "response: invalid type");
                out_resp = response;
            },
        }
    } else |_| {
        response.err = ctx.take_err();
        // A request that failed once its signal cancelled failed because of
        // it, whatever the transport returned for it.
        if (c.cancelled()) response.err = ctx.make_error("request_aborted", "request aborted");
        out_resp = response;
    }

    // A source that failed while the transport read it says why; the
    // transport's own report names only itself.
    if (ctx.plan) |plan| {
        if (plan.failure) |f| {
            if (out_resp.err != null) out_resp.err = f;
        }
        plan.release();
    }
    boundErrorBody(ctx, out_resp);

    spec.step = "postrequest";
    ctx.response = out_resp;
    return out_resp;
}

// A failed answer to a file transfer is read to a small bound for the
// error's preview; the rest of its body is let go.
fn boundErrorBody(ctx: *Context, r: *Response) void {
    if (ctx.transfer() == null or r.status < 400 or r.stream != .function) return;
    var out: std.ArrayList(u8) = .empty;
    while (out.items.len < transfer_mod.ERROR_BODY_MAX) {
        const chunk = h.call_vfn(r.stream, h.vnull());
        if (chunk != .string or 0 == chunk.string.len) break;
        const room = transfer_mod.ERROR_BODY_MAX - out.items.len;
        out.appendSlice(h.A(), chunk.string[0..@min(room, chunk.string.len)]) catch {};
    }
    if (r.cancel == .function) _ = h.call_vfn(r.cancel, h.vnull());
    r.stream = h.vnull();
    r.body = h.vstr(out.items);
}

pub fn make_response_util(ctx: *Context) E!*Response {
    if (ctx.out_get("response")) |ov| {
        switch (ov) {
            .response => |resp| return resp,
            else => {},
        }
    }

    const spec = ctx.spec orelse return ctx.fail("response_no_spec", "Expected context spec property to be defined.");
    const response = ctx.response orelse return ctx.fail("response_no_response", "Expected context response property to be defined.");
    const result = ctx.result orelse return ctx.fail("response_no_result", "Expected context result property to be defined.");

    spec.step = "response";

    _ = result_basic_util(ctx);
    _ = result_headers_util(ctx);
    _ = result_body_util(ctx);

    // GraphQL reports failures as a top-level `errors` array under HTTP 200,
    // so result_basic's status check never sees them. Lift them here, before
    // the response transform tries to unwrap data that is not there.
    _ = graphql_errors_util(ctx);

    _ = transform_response_util(ctx);

    if (result.err == null) result.ok = true;

    const c = ctx.ctrl;
    if (c.has_explain()) h.setp(c.explain, "result", result.to_value());

    return response;
}

pub fn make_result_util(ctx: *Context) E!*SdkResult {
    if (ctx.out_get("result")) |ov| {
        switch (ov) {
            .result => |res| return res,
            else => {},
        }
    }

    const op = ctx.op;
    const entity = ctx.entity;
    const spec = ctx.spec orelse return ctx.fail("result_no_spec", "Expected context spec property to be defined.");
    const result = ctx.result orelse return ctx.fail("result_no_result", "Expected context result property to be defined.");

    spec.step = "result";

    _ = transform_response_util(ctx);

    if (std.mem.eql(u8, op.name, "list")) {
        const resdata = result.resdata;
        result.resdata = h.olist();

        if (resdata == .array and entity != null) {
            const ent = entity.?;
            if (resdata.array.data.items.len != 0) {
                const entities = h.olist();
                for (resdata.array.data.items) |entry| {
                    const e = ent.makeEnt();
                    const out = e.data(entry);
                    entities.array.append(out) catch {};
                }
                result.resdata = entities;
            }
        }
    }

    const c = ctx.ctrl;
    if (c.has_explain()) h.setp(c.explain, "result", result.to_value());

    return result;
}

// ============================================================================
// param / prepare_* / result_* / transform_*
// ============================================================================

pub fn param_util(ctx: *Context, paramdef: ParamDef) Value {
    const key = paramdef.name;

    const akey = param_alias(ctx.point, key);
    if (akey.len != 0 and h.is_noval(h.getp(ctx.reqmatch, key)) and h.is_noval(h.getp(ctx.mtch, key))) {
        if (ctx.spec) |sp| {
            h.setp(sp.alias, akey, h.vstr(key));
        }
    }

    return param_value(ctx, ctx.point, key);
}

// The name a point gives a parameter in the call, if it renames it.
fn param_alias(point: Value, key: []const u8) []const u8 {
    if (h.is_noval(point)) return "";
    const alias = h.to_map(h.getp(point, "alias"));
    if (h.is_noval(alias)) return "";
    return h.get_str(alias, key) orelse "";
}

// The value the call or its entity gives a point's parameter, under its name
// or the point's alias for it, else the client's default for a declared one.
pub fn param_value(ctx: *Context, point: Value, key: []const u8) Value {
    const akey = param_alias(point, key);

    var val = h.getp(ctx.reqmatch, key);
    if (h.is_noval(val)) val = h.getp(ctx.mtch, key);
    if (h.is_noval(val) and akey.len != 0) val = h.getp(ctx.reqmatch, akey);
    if (h.is_noval(val)) val = h.getp(ctx.reqdata, key);
    if (h.is_noval(val)) val = h.getp(ctx.data, key);

    if (h.is_noval(val) and akey.len != 0) {
        val = h.getp(ctx.reqdata, akey);
        if (h.is_noval(val)) val = h.getp(ctx.data, akey);
    }

    if (h.is_noval(val)) {
        const pl: Value = h.getpath(&.{ "args", "params" }, point);
        if (pl == .array) {
            for (pl.array.data.items) |pd| {
                const name = h.getp(pd, "name");
                if (name == .string and std.mem.eql(u8, name.string, key)) {
                    val = param_default(ctx, key, h.get_str(pd, "orig") orelse "");
                    break;
                }
            }
        }
    }

    return val;
}

// The client's params option for a parameter, under the model's name for it,
// else the API's.
pub fn param_default(ctx: *Context, name: []const u8, orig: []const u8) Value {
    const params = h.getp(ctx.options, "params");

    var val = h.getp(params, name);
    if (h.is_noval(val) and orig.len != 0) val = h.getp(params, orig);

    return val;
}

// A model-names table beside the config it came from.
var model_names_config: Value = .{ .null = {} };
var model_names_table: Value = .{ .null = {} };

fn model_name_less(_: void, a: Value, b: Value) bool {
    return std.mem.lessThan(u8, a.string, b.string);
}

// The model's names for each name the API gives a path parameter, sorted,
// from every point the config declares. Derived once per config.
fn model_names(config: Value) Value {
    if (config == .object and model_names_config == .object and
        model_names_config.object == config.object) return model_names_table;

    const table = h.omap();
    const entities = h.getp(config, "entity");
    if (entities == .object) {
        var eit = entities.object.iterator();
        while (eit.next()) |ent| {
            const ops = h.getp(ent.value_ptr.*, "op");
            if (ops != .object) continue;
            var oit = ops.object.iterator();
            while (oit.next()) |op| {
                const points = h.getp(op.value_ptr.*, "points");
                if (points != .array) continue;
                for (points.array.data.items) |point| {
                    const pl: Value = h.getpath(&.{ "args", "params" }, point);
                    if (pl != .array) continue;
                    for (pl.array.data.items) |pd| {
                        const name = h.get_str(pd, "name") orelse "";
                        const orig = h.get_str(pd, "orig") orelse "";
                        if (name.len == 0 or orig.len == 0) continue;
                        var named = h.getp(table, orig);
                        if (named != .array) {
                            named = h.olist();
                            h.setp(table, orig, named);
                        }
                        var have = false;
                        for (named.array.data.items) |n| {
                            if (std.mem.eql(u8, n.string, name)) have = true;
                        }
                        if (!have) named.array.append(h.vstr(name)) catch {};
                    }
                }
            }
        }
    }

    var tit = table.object.iterator();
    while (tit.next()) |kv| std.mem.sort(Value, kv.value_ptr.array.data.items, {}, model_name_less);

    model_names_config = config;
    model_names_table = table;
    return table;
}

// The client's params option for a placeholder of a direct call's path, which
// has no point to name its parameter: under the first model name the API's
// name stands for, in sorted order, that the option holds, else the API's.
fn direct_default(ctx: *Context, name: []const u8) Value {
    const named = h.getp(model_names(ctx.config), name);
    if (named == .array) {
        for (named.array.data.items) |model| {
            const val = param_default(ctx, model.string, "");
            if (!h.is_noval(val)) return val;
        }
    }
    return param_default(ctx, name, "");
}

// A direct call's path parameters: the call's own, and the client's params
// option for each other placeholder its path names.
pub fn direct_params(ctx: *Context, path: []const u8, params: Value) Value {
    const out = h.omap();
    if (params == .object) {
        var it = params.object.iterator();
        while (it.next()) |kv| h.setp(out, kv.key_ptr.*, kv.value_ptr.*);
    }

    for (placeholders(path)) |placeholder| {
        const name = placeholder[1 .. placeholder.len - 1];
        if (h.is_noval(h.getp(out, name))) {
            const val = direct_default(ctx, name);
            if (!h.is_noval(val)) h.setp(out, name, val);
        }
    }

    return out;
}

pub fn prepare_method_util(ctx: *Context) []const u8 {
    const opname = ctx.op.name;

    // The API definition is authoritative: a POST-only or PATCH-based API
    // exposes `update` as POST or PATCH, not the PUT the op name implies.
    // Only fall back to the op-name convention when the point has no method.
    switch (h.getp(ctx.point, "method")) {
        .string => |m| {
            if (0 < m.len) {
                const upper = h.A().alloc(u8, m.len) catch return m;
                for (m, 0..) |c, i| upper[i] = std.ascii.toUpper(c);
                return upper;
            }
        },
        else => {},
    }

    if (std.mem.eql(u8, opname, "create")) return "POST";
    if (std.mem.eql(u8, opname, "update")) return "PUT";
    if (std.mem.eql(u8, opname, "load")) return "GET";
    if (std.mem.eql(u8, opname, "list")) return "GET";
    if (std.mem.eql(u8, opname, "remove")) return "DELETE";
    if (std.mem.eql(u8, opname, "patch")) return "PATCH";

    // NO CATCH-ALL GET. The ts reference returns methodMap[key], which is
    // undefined for an op the map does not name, so the request is refused
    // rather than issued. Returning "GET" here made every unrecognised op a
    // GET — a mistyped or unsupported op quietly fetched — and the method
    // feeds the allow.method gate, so it is not cosmetic. ocaml had the same
    // fallback; the shared corpus caught both.
    return "";
}

// One argument a point declares, with the name it travels under and the value
// the call passes for it.
const CallArg = struct { name: []const u8, wire: []const u8, val: Value };

// The arguments a point declares in one location, query or header, each with
// the name it travels under and the value this call passes in its match or
// else its data. Unlike a path parameter, the entity's stored match and data
// never supply one.
fn call_args(ctx: *Context, kind: []const u8) []CallArg {
    var out: std.ArrayList(CallArg) = .empty;
    const defs: Value = h.getpath(&.{ "args", kind }, ctx.point);
    if (defs == .array) {
        for (defs.array.data.items) |ad| {
            const name = h.getp(ad, "name");
            if (name != .string or name.string.len == 0) continue;
            const orig = h.getp(ad, "orig");
            const wire: []const u8 = if (orig == .string and orig.string.len != 0) orig.string else name.string;
            var val = h.getp(ctx.reqmatch, name.string);
            if (h.is_noval(val)) val = h.getp(ctx.reqdata, name.string);
            out.append(h.A(), .{ .name = name.string, .wire = wire, .val = val }) catch {};
        }
    }
    return out.toOwnedSlice(h.A()) catch &.{};
}

// ============================================================================
// media
// ============================================================================

// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.

// The data key holding a raw request body. Like `$action`, it can never be a
// declared argument name.
pub const RAW_BODY = "$body";

pub fn is_json_media(media: []const u8) bool {
    const semi = std.mem.indexOfScalar(u8, media, ';') orelse media.len;
    const m = std.mem.trim(u8, media[0..semi], " \t");
    return std.ascii.eqlIgnoreCase(m, "application/json") or
        std.ascii.eqlIgnoreCase(m, "text/json") or
        (m.len >= 5 and std.ascii.eqlIgnoreCase(m[m.len - 5 ..], "+json"));
}

fn media_text(v: Value) ?[]const u8 {
    return if (v == .string and v.string.len != 0) v.string else null;
}

// Every response type a point declares, in model order.
pub fn declared_media(point: Value) [][]const u8 {
    const res = h.getp(point, "response");
    var medias: std.ArrayList([]const u8) = .empty;
    if (media_text(h.getp(res, "media"))) |m| medias.append(h.A(), m) catch {};
    const alts = h.getp(res, "alternatives");
    if (alts == .array) {
        for (alts.array.data.items) |alt| {
            if (media_text(h.getp(alt, "media"))) |m| medias.append(h.A(), m) catch {};
        }
    }
    return medias.toOwnedSlice(h.A()) catch &.{};
}

// The declared type a call names with ctrl.accept, in its declared spelling.
pub fn chosen_media(point: Value, accept: []const u8) ?[]const u8 {
    const want = std.mem.trim(u8, accept, " \t");
    for (declared_media(point)) |m| {
        if (std.ascii.eqlIgnoreCase(m, want)) return m;
    }
    return null;
}

// The declared JSON type alone, else every declared type in the model's
// order; null when no success response declares a body.
pub fn accept_of(point: Value) ?[]const u8 {
    const res = h.getp(point, "response");
    const media = media_text(h.getp(res, "media")) orelse return null;
    if (media_text(h.getp(res, "kind"))) |kind| {
        if (std.mem.eql(u8, kind, "json")) return media;
    }
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(h.A(), media) catch return media;
    const alts = h.getp(res, "alternatives");
    if (alts == .array) {
        for (alts.array.data.items) |alt| {
            const m = media_text(h.getp(alt, "media")) orelse continue;
            out.appendSlice(h.A(), ", ") catch return media;
            out.appendSlice(h.A(), m) catch return media;
        }
    }
    return out.toOwnedSlice(h.A()) catch media;
}

pub fn is_raw_request(point: Value) bool {
    const kind = media_text(h.getp(h.getp(point, "body"), "kind")) orelse return false;
    return std.mem.eql(u8, kind, "raw");
}

pub fn is_json_request(point: Value) bool {
    const kind = media_text(h.getp(h.getp(point, "body"), "kind")) orelse return false;
    return std.mem.eql(u8, kind, "json");
}

fn has_media_header(headers: Value, name: []const u8) bool {
    var kit = headers.object.iterator();
    while (kit.next()) |kv| {
        if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name)) return true;
    }
    return false;
}

// A caller's accept wins. A declared request type replaces each JSON
// content-type, the SDK default, and leaves any other the caller set.
pub fn media_headers(point: Value, headers: Value) void {
    if (headers != .object) return;
    if (accept_of(point)) |accept| {
        if (!has_media_header(headers, "accept")) h.setp(headers, "accept", h.vstr(accept));
    }

    const body = h.getp(point, "body");
    const kind = media_text(h.getp(body, "kind")) orelse return;
    const media = media_text(h.getp(body, "media")) orelse return;
    if (!std.mem.eql(u8, kind, "raw") and !std.mem.eql(u8, kind, "json")) return;
    while (true) {
        var kit = headers.object.iterator();
        const json: ?[]const u8 = while (kit.next()) |kv| {
            const v = kv.value_ptr.*;
            if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, "content-type") and
                v == .string and is_json_media(v.string)) break kv.key_ptr.*;
        } else null;
        _ = headers.object.fetchOrderedRemove(json orelse break);
    }
    if (!has_media_header(headers, "content-type")) h.setp(headers, "content-type", h.vstr(media));
}

// A string of text or bytes, sent as it is.
pub fn raw_body(reqdata: Value) Value {
    return h.getp(reqdata, RAW_BODY);
}

// A source is sent as its bytes; the data's own `$body` as it was.
fn lifted_raw_body(ctx: *Context) Value {
    var out: Value = h.vnull();
    for (ctx.sources orelse &.{}) |l| {
        if (!std.mem.eql(u8, l.name, RAW_BODY)) continue;
        if (l.source) |src| {
            if (!src.streams()) return h.vstr(src.data);
            const parts = h.A().alloc(binary.PlanPart, 1) catch unreachable;
            parts[0] = .{ .source = src };
            const plan = binary.BodyPlan.make(parts, src.ty);
            ctx.plan = plan;
            return plan.to_value();
        }
        out = l.data;
    }
    return out;
}

// The encoded body, with its content type replacing any the headers carry:
// a multipart boundary is the encoder's alone to choose.
fn encode_body(ctx: *Context, kind: []const u8, data: Value) E!Value {
    const encode = codec.encoder(kind) orelse
        return ctx.fail("body_codec_missing", fmt("This SDK was generated without a {s} encoder.", .{kind}));
    const encoded = try encode(ctx, data, ctx.sources orelse &.{});
    if (ctx.spec) |spec| {
        const headers = spec.headers;
        if (headers == .object) {
            while (true) {
                var kit = headers.object.iterator();
                const named: ?[]const u8 = while (kit.next()) |kv| {
                    if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, "content-type")) break kv.key_ptr.*;
                } else null;
                _ = headers.object.fetchOrderedRemove(named orelse break);
            }
            h.setp(headers, "content-type", h.vstr(encoded.ty));
        }
    }
    if (encoded.plan) |plan| ctx.plan = plan;
    return encoded.body;
}

pub fn prepare_headers_util(ctx: *Context) Value {
    const options: Value = if (ctx.client) |client| client.options_map() else ctx.options;

    const headers = h.getp(options, "headers");
    const out: Value = if (h.is_noval(headers)) h.omap() else switch (h.clone(headers)) {
        .object => h.clone(headers),
        else => h.omap(),
    };
    media_headers(ctx.point, out);

    // A header argument replaces a default of the same name, whatever its case.
    for (call_args(ctx, "header")) |arg| {
        if (h.is_noval(arg.val)) continue;
        const key = std.ascii.allocLowerString(h.A(), arg.wire) catch arg.wire;
        while (true) {
            var kit = out.object.iterator();
            const same: ?[]const u8 = while (kit.next()) |kv| {
                if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, key)) break kv.key_ptr.*;
            } else null;
            _ = out.object.fetchOrderedRemove(same orelse break);
        }
        h.setp(out, key, h.vstr(h.stringify(arg.val)));
    }

    // A cookie argument travels in the cookie header, form serialized and
    // percent-encoded, replacing a cookie of the same name among those the
    // caller's headers already send.
    var sent: std.ArrayList(CallArg) = .empty;
    for (call_args(ctx, "cookie")) |arg| {
        if (!h.is_noval(arg.val)) sent.append(h.A(), arg) catch {};
    }
    if (0 < sent.items.len) {
        var names: std.ArrayList([]const u8) = .empty;
        for (sent.items) |arg| {
            if (arg.val == .object) {
                for (h.keysof_vec(arg.val)) |key| names.append(h.A(), h.esc_url(key)) catch {};
            } else {
                names.append(h.A(), arg.wire) catch {};
            }
        }
        var kept: std.ArrayList([]const u8) = .empty;
        while (true) {
            var kit = out.object.iterator();
            const same: ?[]const u8 = while (kit.next()) |kv| {
                if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, "cookie")) break kv.key_ptr.*;
            } else null;
            const removed = out.object.fetchOrderedRemove(same orelse break) orelse break;
            if (removed.value != .string) continue;
            for (h.cookie_keep(removed.value.string, names.items)) |cookie| kept.append(h.A(), cookie) catch {};
        }
        for (sent.items) |arg| {
            const pair = cookie_pair(arg.wire, arg.val);
            if (0 < pair.len) kept.append(h.A(), pair) catch {};
        }
        if (0 < kept.items.len) {
            const joined = std.mem.join(h.A(), "; ", kept.items) catch "";
            h.setp(out, "cookie", h.vstr(joined));
        }
    }

    return out;
}

fn keyLessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
fn cookie_pair(wire: []const u8, val: Value) []const u8 {
    var pairs: std.ArrayList([]const u8) = .empty;
    switch (val) {
        .array => |items| {
            for (items.data.items) |item| {
                const text = h.esc_url(h.stringify(item));
                const pair = std.fmt.allocPrint(h.A(), "{s}={s}", .{ wire, text }) catch continue;
                pairs.append(h.A(), pair) catch {};
            }
        },
        .object => {
            const keys = h.keysof_vec(val);
            std.mem.sort([]const u8, keys, {}, keyLessThan);
            for (keys) |key| {
                const text = h.esc_url(h.stringify(h.getp(val, key)));
                const pair = std.fmt.allocPrint(h.A(), "{s}={s}", .{ h.esc_url(key), text }) catch continue;
                pairs.append(h.A(), pair) catch {};
            }
        },
        else => {
            const text = h.esc_url(h.stringify(val));
            const pair = std.fmt.allocPrint(h.A(), "{s}={s}", .{ wire, text }) catch return "";
            pairs.append(h.A(), pair) catch {};
        },
    }
    return std.mem.join(h.A(), "; ", pairs.items) catch "";
}

pub fn prepare_body_util(ctx: *Context) E!Value {
    if (std.mem.eql(u8, ctx.op.input, "data")) {
        try binary.lift_sources(ctx);
        if (is_raw_request(ctx.point)) return lifted_raw_body(ctx);
        const body = transform_request_util(ctx);
        const kind = h.get_str(h.getp(ctx.point, "body"), "kind") orelse "";
        if (std.mem.eql(u8, kind, "form") or std.mem.eql(u8, kind, "multipart")) {
            return encode_body(ctx, kind, body);
        }
        return body;
    }
    const fields = h.getp(ctx.point, "fields");
    if (fields == .array and fields.array.data.items.len != 0) return match_body(ctx, fields);
    return h.vnull();
}

// A list, load or remove routed to a method with a body sends the match
// fields that body declares, never a path parameter, and never a header,
// cookie or query argument the body does not also declare as a field.
fn match_body(ctx: *Context, fields: Value) Value {
    const body = h.omap();
    for (fields.array.data.items) |f| {
        if (f != .string or std.mem.eql(u8, f.string, "$action") or body_routed(ctx.point, f.string)) continue;
        const val = h.getp(ctx.reqmatch, f.string);
        if (!h.is_noval(val)) h.setp(body, f.string, val);
    }
    return body;
}

fn body_routed(point: Value, key: []const u8) bool {
    if (listed(h.getp(point, "params"), key) or names_key(h.getpath(&.{ "args", "params" }, point), key)) return true;
    for ([_][]const u8{ "header", "cookie", "query" }) |kind| {
        const defs: Value = h.getpath(&.{ "args", kind }, point);
        if (defs != .array) continue;
        for (defs.array.data.items) |ad| {
            const n = h.getp(ad, "name");
            const f = h.getp(ad, "field");
            if (n == .string and std.mem.eql(u8, n.string, key) and !(f == .bool and f.bool)) return true;
        }
    }
    return false;
}

pub fn prepare_params_util(ctx: *Context) Value {
    const point = ctx.point;
    const args = h.to_map(h.getp(point, "args"));
    const params: Value = if (args == .object)
        (switch (h.getp(args, "params")) {
            .array => h.getp(args, "params"),
            else => h.olist(),
        })
    else
        h.olist();

    const out = h.omap();
    if (params == .array) {
        for (params.array.data.items) |pv| {
            if (pv != .object) continue;
            const pd = ParamDef.from_value(pv);
            const val = param_util(ctx, pd);
            if (!h.is_noval(val) and pd.name.len != 0) h.setp(out, pd.name, val);
        }
    }
    return out;
}

pub fn prepare_path_util(ctx: *Context) []const u8 {
    const point = ctx.point;
    const parts: Value = switch (h.getp(point, "parts")) {
        .array => h.getp(point, "parts"),
        else => h.olist(),
    };
    return vs.join(h.A(), parts, "/", true) catch "";
}

// Whether a list of argument definitions names this key.
fn names_key(defs: Value, key: []const u8) bool {
    if (defs != .array) return false;
    for (defs.array.data.items) |d| {
        const name = h.getp(d, "name");
        if (name == .string and std.mem.eql(u8, name.string, key)) return true;
    }
    return false;
}

// Whether a list of names holds this key.
fn listed(names: Value, key: []const u8) bool {
    if (names != .array) return false;
    for (names.array.data.items) |v| {
        if (v == .string and std.mem.eql(u8, v.string, key)) return true;
    }
    return false;
}

pub fn prepare_query_util(ctx: *Context) Value {
    const point = ctx.point;
    const reqmatch: Value = switch (ctx.reqmatch) {
        .object => ctx.reqmatch,
        else => h.omap(),
    };
    const params: Value = switch (h.getp(point, "params")) {
        .array => h.getp(point, "params"),
        else => h.olist(),
    };
    // A path parameter travels in the path. The generated config lists them
    // as args.params, which prepare_params reads; params is the older list.
    const aparams: Value = h.getpath(&.{ "args", "params" }, point);
    // A header or cookie parameter travels in the headers, which prepare_headers
    // fills, and a field the point's body declares travels in the body, which
    // prepare_body fills, unless a query parameter shares its name: then both
    // are sent.
    const aheader: Value = h.getpath(&.{ "args", "header" }, point);
    const acookie: Value = h.getpath(&.{ "args", "cookie" }, point);
    const fields: Value = h.getp(point, "fields");
    // A query parameter travels under the name the definition gives it, its
    // orig, which the model may have renamed for the caller.
    const aquery: Value = h.getpath(&.{ "args", "query" }, point);

    const out = h.omap();
    if (reqmatch == .object) {
        var it = reqmatch.object.iterator();
        while (it.next()) |kv| {
            const key = kv.key_ptr.*;
            const val = kv.value_ptr.*;
            var contained = false;
            if (params == .array) {
                for (params.array.data.items) |v| {
                    if (v == .string and std.mem.eql(u8, v.string, key)) {
                        contained = true;
                        break;
                    }
                }
            }
            if (!contained) contained = names_key(aparams, key) or
                ((names_key(aheader, key) or names_key(acookie, key) or listed(fields, key)) and
                    !names_key(aquery, key));
            var wire: []const u8 = key;
            if (aquery == .array) {
                for (aquery.array.data.items) |qd| {
                    const name = h.getp(qd, "name");
                    const orig = h.getp(qd, "orig");
                    if (name == .string and orig == .string and orig.string.len != 0 and
                        std.mem.eql(u8, name.string, key))
                    {
                        wire = orig.string;
                        break;
                    }
                }
            }
            if (!h.is_noval(val) and !std.mem.eql(u8, key, "$action") and !contained) h.setp(out, wire, val);
        }
    }

    // A create or update passes its query arguments in its data, and the
    // client's params option gives one the call does not.
    for (call_args(ctx, "query")) |arg| {
        var contained = names_key(aparams, arg.name) or
            ((names_key(aheader, arg.name) or names_key(acookie, arg.name) or listed(fields, arg.name)) and
                !names_key(aquery, arg.name));
        if (params == .array) {
            for (params.array.data.items) |v| {
                if (v == .string and std.mem.eql(u8, v.string, arg.name)) contained = true;
            }
        }
        if (contained) continue;
        var val = arg.val;
        if (h.is_noval(val) and h.is_noval(h.getp(out, arg.wire))) val = param_default(ctx, arg.name, arg.wire);
        if (!h.is_noval(val)) h.setp(out, arg.wire, val);
    }
    return out;
}

// ============================================================================
// graphql (transport)
//
// GraphQL transport. API-INDEPENDENT: every GraphQL SDK this generator
// produces uses this code unchanged. The API-specific part — which
// operations exist and what each one's document is — is model data,
// computed once by apidef and emitted into Config.
//
// Two jobs:
//
//   graphql_body   — build { query, variables } for a point, binding the
//                    op's arguments to the document's declared variables.
//
//   graphql_errors — lift a GraphQL failure into an SDK error. GraphQL
//                    reports failures as a top-level `errors` array under
//                    HTTP 200, so the status-driven path in result_basic
//                    never sees them.
// ============================================================================

// Content type every GraphQL-over-HTTP request uses.
pub const GRAPHQL_CONTENT_TYPE = "application/json";

// Map a GraphQL error to the same error codes the HTTP path produces, so a
// caller handles auth or rate limiting identically on both transports.
// Servers put the machine-readable code in `extensions.code`; Linear-style
// APIs use `extensions.type`.
pub fn graphql_error_code(gqlerr: Value) []const u8 {
    const ext = h.getp(gqlerr, "extensions");

    var code: []const u8 = switch (h.getp(ext, "code")) {
        .string => |s| s,
        else => "",
    };
    if (code.len == 0) {
        code = switch (h.getp(ext, "type")) {
            .string => |s| s,
            else => "",
        };
    }

    const raw: []const u8 = std.ascii.allocUpperString(h.A(), code) catch "";

    if (std.mem.indexOf(u8, raw, "AUTH") != null or
        std.mem.indexOf(u8, raw, "FORBIDDEN") != null or
        std.mem.indexOf(u8, raw, "UNAUTHENTICATED") != null)
    {
        return "request_auth";
    }
    if (std.mem.indexOf(u8, raw, "RATELIMIT") != null or
        std.mem.indexOf(u8, raw, "RATE_LIMIT") != null or
        std.mem.indexOf(u8, raw, "TOO_MANY") != null)
    {
        return "request_ratelimit";
    }
    if (std.mem.indexOf(u8, raw, "BAD_USER_INPUT") != null or
        std.mem.indexOf(u8, raw, "VALIDATION") != null or
        std.mem.indexOf(u8, raw, "INVALID") != null)
    {
        return "request_invalid";
    }

    return "request_graphql";
}

// Build the request body for a GraphQL point.
//
// Variables come from the op's own arguments: a named variable binds to the
// like-named argument (`from`), and the input-object variable (empty `from`)
// takes the request data as a whole — which is what makes a generated
// create/update call look exactly like its REST equivalent.
pub fn graphql_body_util(ctx: *Context) Value {
    const gql = h.getp(ctx.point, "graphql");
    if (gql != .object) return h.vnull();

    // reqmatch/reqdata hold the caller's arguments for this operation; which
    // one depends on whether the op takes match or data input.
    var reqsrc = ctx.reqmatch;
    var datasrc = ctx.mtch;
    if (std.mem.eql(u8, ctx.op.input, "data")) {
        reqsrc = ctx.reqdata;
        datasrc = ctx.data;
    }
    if (reqsrc != .object) reqsrc = h.omap();
    if (datasrc != .object) datasrc = h.omap();

    const variables = h.omap();

    const varlist = h.getp(gql, "vars");
    if (varlist == .array) {
        for (varlist.array.data.items) |spec| {
            if (spec != .object) continue;

            const name: []const u8 = switch (h.getp(spec, "name")) {
                .string => |s| s,
                else => "",
            };
            if (name.len == 0) continue;

            const from: []const u8 = switch (h.getp(spec, "from")) {
                .string => |s| s,
                else => "",
            };

            if (from.len == 0) {
                // The input object IS the request body. Strip the action
                // selector, which is an SDK-side point discriminator, not
                // an API field.
                const body = h.omap();
                var it = reqsrc.object.iterator();
                while (it.next()) |kv| {
                    const key = kv.key_ptr.*;
                    if (!std.mem.eql(u8, key, "$action")) {
                        h.setp(body, key, kv.value_ptr.*);
                    }
                }
                h.setp(variables, name, body);
                continue;
            }

            // Only send variables the caller actually supplied: sending an
            // explicit null would clear a field on many APIs.
            var val = h.getp(reqsrc, from);
            if (h.is_noval(val) or h.is_null(val)) val = h.getp(datasrc, from);
            if (!h.is_noval(val) and !h.is_null(val)) {
                h.setp(variables, name, val);
            }
        }
    }

    const out = h.omap();
    h.setp(out, "query", h.getp(gql, "doc"));
    h.setp(out, "variables", variables);
    return out;
}

// Inspect a decoded GraphQL response body and record a failure when the
// server reported one. Returns true when an error was recorded.
//
// Partial data (`data` alongside `errors`) is treated as failure: the REST
// surface has no partial-success concept, and silently returning half an
// object would be worse than failing.
pub fn graphql_errors_util(ctx: *Context) bool {
    const result = ctx.result orelse return false;

    const kind: []const u8 = switch (h.getp(ctx.point, "kind")) {
        .string => |s| s,
        else => "",
    };
    if (!std.mem.eql(u8, kind, "graphql")) return false;

    const errors = h.getp(result.body, "errors");
    if (errors != .array or errors.array.data.items.len == 0) return false;

    const count = errors.array.data.items.len;
    const first = errors.array.data.items[0];

    var msg: []const u8 = switch (h.getp(first, "message")) {
        .string => |s| s,
        else => "",
    };
    if (msg.len == 0) msg = "graphql error";
    if (1 < count) msg = fmt("{s} (+{d} more)", .{ msg, count - 1 });

    result.err = ctx.make_error(graphql_error_code(first), fmt("graphql: {s}", .{msg}));
    result.ok = false;

    return true;
}

// prepare_auth IS GENERATED (src/cmp/zig/PrepareAuth_zig.ts), not templated.
//
// WHERE THE CREDENTIAL GOES IS A FACT ABOUT THE API. apidef resolves the
// security scheme's `in` and `name` into main.kit.info.security - joplin's
// says `in: "query", name: "token"` - and this file could hold only one
// answer, which was `const HEADER_AUTH = "authorization"`. So an
// apiKey-in-query API was sent a header it does not read and never sent the
// query parameter it does. Header, query and cookie need three different
// bodies; a component emits the one this API uses and nothing else.
//
// RE-EXPORTED, NOT REWIRED. Every caller keeps naming the same symbol:
// `Utility.prepare_auth` above, `make_spec_util`'s unqualified
// `try prepare_auth_util(ctx)`, and `sdk.utilmod.prepare_auth_util` - the
// path root.zig publishes and test/primary_utility_test.zig drives the
// shared corpus's `prepareAuth` section through. A file-scope const bound to
// the generated function is the whole of the binding change.
pub const prepare_auth_util = @import("prepare_auth.zig").prepare_auth_util;

// A 401 or 403 to a request the auth step marked as sent without a
// credential names the options the scheme takes that the client has not set,
// or says auth is switched off. No mark, no hint.
fn credential_hint(ctx: *Context, status: i64) []const u8 {
    const mark = ctx.out_val("credential");
    const needs = h.getp(mark, "needs");
    const count: usize = if (needs == .array) needs.array.data.items.len else 0;
    const sent = h.getp(mark, "sent");
    if ((status != 401 and status != 403) or !(sent == .bool and !sent.bool) or count == 0) return "";
    const off = h.getp(mark, "off");
    if (off == .bool and off.bool) return ": auth is switched off for this client";
    const unset = h.getp(mark, "unset");
    const left: usize = if (unset == .array) unset.array.data.items.len else 0;
    if (left == 0) return "";
    var named: []const u8 = "";
    for (unset.array.data.items, 0..) |name, i| {
        named = if (i == 0) h.stringify(name) else fmt("{s} and {s}", .{ named, h.stringify(name) });
    }
    return fmt(": the {s} {s} not set", .{ named, if (left > 1) "options are" else "option is" });
}

pub fn result_basic_util(ctx: *Context) ?*SdkResult {
    const response = ctx.response;
    const result = ctx.result;

    if (result != null and response != null) {
        const res = result.?;
        const resp = response.?;
        res.status = resp.status;
        res.status_text = resp.status_text;

        if (res.status >= 400) {
            const msg = fmt("request: {d}: {s}{s}", .{ res.status, res.status_text, credential_hint(ctx, res.status) });
            if (res.err) |prev| {
                res.err = ctx.make_error("request_status", fmt("{s}: {s}", .{ prev.msg, msg }));
            } else {
                res.err = ctx.make_error("request_status", msg);
            }
        } else if (resp.err) |rerr| {
            res.err = rerr;
        }
    }
    return result;
}

pub fn result_headers_util(ctx: *Context) ?*SdkResult {
    const response = ctx.response;
    const result = ctx.result;

    if (result) |res| {
        const headers: Value = if (response) |r| (switch (r.headers) {
            .object => r.headers,
            else => h.omap(),
        }) else h.omap();
        res.headers = headers;
    }
    return result;
}

pub fn result_body_util(ctx: *Context) ?*SdkResult {
    const response = ctx.response;
    const result = ctx.result;

    if (result) |res| {
        if (response) |resp| {
            const raw = std.mem.eql(u8, h.get_str(h.getp(ctx.point, "response"), "kind") orelse "", "raw");
            if (codec.reader()) |read| {
                if (raw and res.err == null and resp.err == null and res.status < 400) {
                    read(ctx) catch {
                        res.err = ctx.take_err();
                    };
                    return result;
                }
            }
            const json = resp.json;
            const body = resp.body;
            if (json == .function and !h.is_noval(body)) {
                res.body = h.call_json(json);
            }
            if (body == .string) res.text = body;
            if (resp.unreadable) {
                const sent: Value = if (ctx.spec) |sp| sp.headers else h.vnull();
                res.err = unreadable_body(ctx, res.status, res.headers, body, sent, res.err);
            }
        }
    }
    return result;
}

const PREVIEW_LENGTH = 160;

// A body that is not JSON. An HTTP failure keeps its own error, with the
// response described; otherwise the code tells a wrong content type from
// malformed JSON.
pub fn unreadable_body(
    ctx: *Context,
    status: i64,
    headers: Value,
    text: Value,
    sent: Value,
    failed: ?*err.ProjectNameError,
) *err.ProjectNameError {
    const ctype = body_header(headers, "content-type");
    const agent = clean_str_util(ctx, body_header(sent, "user-agent"));
    const detail = fmt("HTTP {d}, content-type {s}, user-agent {s}{s}", .{
        status,
        if (ctype.len == 0) "none" else ctype,
        if (agent.len == 0) "transport default" else agent,
        if (h.is_noval(text) or text == .null or is_binary_response(ctx.point, ctype))
            ""
        else
            fmt(", body: {s}", .{body_preview(ctx, text)}),
    });

    if (failed) |f| {
        f.msg = fmt("{s} ({s})", .{ f.msg, detail });
        return f;
    }
    if (ctype.len == 0 or std.ascii.indexOfIgnoreCase(ctype, "json") != null) {
        return ctx.make_error("response_json_invalid", fmt("response: body is not valid JSON ({s})", .{detail}));
    }
    return ctx.make_error("response_content_type", fmt("response: expected JSON, got {s} ({s})", .{ ctype, detail }));
}

pub fn body_header(headers: Value, name: []const u8) []const u8 {
    if (headers == .object) {
        var it = headers.object.iterator();
        while (it.next()) |kv| {
            if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name)) {
                return switch (kv.value_ptr.*) {
                    .string => |sv| sv,
                    else => h.stringify(kv.value_ptr.*),
                };
            }
        }
    }
    return "";
}

const TEXT_MEDIA = [_][]const u8{
    "json", "xml", "html", "javascript", "ecmascript", "yaml", "urlencoded", "graphql",
};

// A response whose body is bytes: by the model, or by the type it declares.
// Text is no declared type, text/*, or a structured text format.
pub fn is_binary_response(point: Value, ctype: []const u8) bool {
    if (is_true(h.getp(h.getp(point, "response"), "binary"))) return true;
    const end = std.mem.indexOfScalar(u8, ctype, ';') orelse ctype.len;
    const media = std.mem.trim(u8, ctype[0..end], &std.ascii.whitespace);
    if (media.len == 0 or std.ascii.startsWithIgnoreCase(media, "text/")) return false;
    for (TEXT_MEDIA) |part| {
        if (std.ascii.indexOfIgnoreCase(media, part) != null) return false;
    }
    return true;
}

// Cleaned whole: a secret the bound would split could leave its prefix.
fn body_preview(ctx: *Context, text: Value) []const u8 {
    const raw: []const u8 = switch (text) {
        .string => |sv| sv,
        else => h.stringify(text),
    };
    var spaced: std.ArrayList(u8) = .empty;
    var space = false;
    for (raw) |c| {
        if (std.ascii.isWhitespace(c)) {
            space = spaced.items.len > 0;
            continue;
        }
        if (space) {
            spaced.append(h.A(), ' ') catch {};
            space = false;
        }
        spaced.append(h.A(), c) catch {};
    }
    const flat = clean_str_util(ctx, spaced.items);
    var points: usize = 0;
    var end: usize = 0;
    while (end < flat.len) : (end += 1) {
        if ((flat[end] & 0xC0) == 0x80) continue;
        if (points == PREVIEW_LENGTH) return fmt("{s}...", .{flat[0..end]});
        points += 1;
    }
    return flat;
}

// `$action` selects the point (see make_point_util); it is never an API
// field, so the body is a copy without it. The caller's map is left untouched.
fn strip_action(reqdata: Value) Value {
    return omit_keys(reqdata, &.{}, true);
}

// A header, cookie or query argument travels where prepare_headers_util or
// prepare_query_util sends it, so the body is built from the request data
// without it, unless the point marks it as a field the body keeps.
fn routed_arg_names(ctx: *Context) [][]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "header", "cookie", "query" }) |kind| {
        for (call_args(ctx, kind)) |arg| {
            if (!field_arg(ctx, arg.name)) names.append(h.A(), arg.name) catch {};
        }
    }
    return names.toOwnedSlice(h.A()) catch &.{};
}

fn dropped(key: []const u8, routed: []const []const u8, action: bool) bool {
    if (action) return std.mem.eql(u8, key, "$action");
    for (routed) |name| {
        if (std.mem.eql(u8, name, key)) return true;
    }
    return false;
}

fn omit_keys(reqdata: Value, routed: []const []const u8, action: bool) Value {
    if (reqdata != .object) return reqdata;
    var found = false;
    var it = reqdata.object.iterator();
    while (it.next()) |kv| found = found or dropped(kv.key_ptr.*, routed, action);
    if (!found) return reqdata;
    const body = h.omap();
    var bit = reqdata.object.iterator();
    while (bit.next()) |kv| {
        const key = kv.key_ptr.*;
        if (!dropped(key, routed, action)) h.setp(body, key, kv.value_ptr.*);
    }
    return body;
}

pub fn transform_request_util(ctx: *Context) Value {
    const spec = ctx.spec;
    const point = ctx.point;

    if (spec) |sp| sp.step = "reqform";

    const reqdata = omit_keys(ctx.reqdata, routed_arg_names(ctx), false);

    const transform = h.to_map(h.getp(point, "transform"));
    if (h.is_noval(transform)) return strip_action(reqdata);

    const reqform = h.getp(transform, "req");
    if (h.is_noval(reqform)) return strip_action(reqdata);

    const fields = body_fields(reqform);
    const store = h.jo(&.{.{ "reqdata", canonical_data(reqdata, fields) }});
    // transform now reports collected injection errors beside the value; .out
    // is what it used to return on its own, errors or not.
    const tres = vs.transform(h.A(), store, reqform) catch return strip_action(reqdata);
    return strip_action(pass_through(point, reqdata, tres.out, fields));
}

fn field_arg(ctx: *Context, name: []const u8) bool {
    for ([_][]const u8{ "header", "cookie", "query" }) |kind| {
        const defs: Value = h.getpath(&.{ "args", kind }, ctx.point);
        if (defs != .array) continue;
        for (defs.array.data.items) |ad| {
            const n = h.getp(ad, "name");
            const f = h.getp(ad, "field");
            if (n == .string and std.mem.eql(u8, n.string, name) and f == .bool and f.bool) return true;
        }
    }
    return false;
}

const BodyField = struct { orig: []const u8, canon: []const u8 };

// The field a `reqdata.<name>` reference reads, where the name is an identifier.
fn field_ref(val: Value) ?[]const u8 {
    if (val != .string) return null;
    const ref = val.string;
    const prefix = "`reqdata.";
    if (ref.len < prefix.len + 2 or !std.mem.startsWith(u8, ref, prefix) or ref[ref.len - 1] != '`') return null;
    const name = ref[prefix.len .. ref.len - 1];
    if (std.ascii.isDigit(name[0])) return null;
    for (name) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_')) return null;
    }
    return name;
}

// The (original, canonical) name pairs of a request transform that maps each
// top-level body field to one request data field; null for any other shape.
fn body_fields(reqform: Value) ?[]const BodyField {
    if (reqform != .object or reqform.object.count() == 0) return null;
    var fields: std.ArrayList(BodyField) = .empty;
    var it = reqform.object.iterator();
    while (it.next()) |kv| {
        const canon = field_ref(kv.value_ptr.*) orelse return null;
        fields.append(h.A(), .{ .orig = kv.key_ptr.*, .canon = canon }) catch {};
    }
    return fields.toOwnedSlice(h.A()) catch null;
}

// The request data with each field given only under its original name copied
// to its canonical name, which the transform reads.
fn canonical_data(data: Value, fields: ?[]const BodyField) Value {
    const list = fields orelse return data;
    if (data != .object) return data;
    var out: ?Value = null;
    for (list) |f| {
        const given = h.getp(data, f.orig);
        if (!std.mem.eql(u8, f.orig, f.canon) and h.getp(data, f.canon) == .null and given != .null) {
            if (out == null) {
                const copy = h.omap();
                var it = data.object.iterator();
                while (it.next()) |kv| h.setp(copy, kv.key_ptr.*, kv.value_ptr.*);
                out = copy;
            }
            h.setp(out.?, f.canon, given);
        }
    }
    return out orelse data;
}

// The request data read the way the transform reads it, as a copy holding each
// field of a flat transform under its canonical name only.
pub fn canonical_request(point: Value, data: Value) Value {
    const list = body_fields(h.getp(h.to_map(h.getp(point, "transform")), "req")) orelse return data;
    if (data != .object) return data;
    const src = canonical_data(data, list);
    const out = h.omap();
    var it = src.object.iterator();
    while (it.next()) |kv| h.setp(out, kv.key_ptr.*, kv.value_ptr.*);
    for (list) |f| {
        if (!canon_name(list, f.orig)) _ = out.object.fetchOrderedRemove(f.orig);
    }
    return out;
}

fn canon_name(fields: []const BodyField, key: []const u8) bool {
    for (fields) |f| {
        if (std.mem.eql(u8, f.canon, key)) return true;
    }
    return false;
}

// Whether a key is a name, in either spelling, of a point's arguments or its
// id alias.
fn point_name(point: Value, key: []const u8) bool {
    for ([_][]const u8{ "params", "header", "cookie", "query" }) |kind| {
        const defs: Value = h.getpath(&.{ "args", kind }, point);
        if (defs != .array) continue;
        for (defs.array.data.items) |ad| {
            for ([_][]const u8{ "name", "orig" }) |prop| {
                const n = h.getp(ad, prop);
                if (n == .string and std.mem.eql(u8, n.string, key)) return true;
            }
        }
    }
    const alias = h.getp(point, "alias");
    if (alias != .object) return false;
    var it = alias.object.iterator();
    while (it.next()) |kv| {
        if (std.mem.eql(u8, kv.key_ptr.*, key)) return true;
        const v = kv.value_ptr.*;
        if (v == .string and std.mem.eql(u8, v.string, key)) return true;
    }
    return false;
}

fn field_name(fields: []const BodyField, key: []const u8) bool {
    for (fields) |f| {
        if (std.mem.eql(u8, f.orig, key) or std.mem.eql(u8, f.canon, key)) return true;
    }
    return false;
}

// A field the point neither sends nor routes keeps the name the caller gave.
fn pass_through(point: Value, data: Value, body: Value, fields: ?[]const BodyField) Value {
    const list = fields orelse return body;
    const kind = h.getpath(&.{ "body", "kind" }, point);
    if (kind == .string and (std.mem.eql(u8, kind.string, "form") or std.mem.eql(u8, kind.string, "multipart"))) return body;
    if (data != .object or body != .object) return body;
    var it = data.object.iterator();
    while (it.next()) |kv| {
        const key = kv.key_ptr.*;
        if (key.len == 0 or key[0] == '$' or field_name(list, key) or point_name(point, key)) continue;
        if (body.object.get(key) == null) h.setp(body, key, kv.value_ptr.*);
    }
    return body;
}

pub fn transform_response_util(ctx: *Context) Value {
    const spec = ctx.spec;
    const result = ctx.result;
    const point = ctx.point;

    if (spec) |sp| sp.step = "resform";

    const res = result orelse return h.vnull();
    if (!res.ok) return h.vnull();

    const transform = h.to_map(h.getp(point, "transform"));
    if (h.is_noval(transform)) return h.vnull();

    const resform = h.getp(transform, "res");
    if (h.is_noval(resform)) return h.vnull();

    const store = h.jo(&.{
        .{ "ok", h.vbool(res.ok) },
        .{ "status", h.vnum(res.status) },
        .{ "statusText", h.vstr(res.status_text) },
        .{ "headers", res.headers },
        .{ "body", res.body },
        .{ "resdata", res.resdata },
        .{ "resmatch", res.resmatch },
    });

    const tres = vs.transform(h.A(), store, resform) catch return h.vnull();
    const resdata = tres.out;
    res.resdata = resdata;
    return resdata;
}

// ============================================================================
// fetcher (default transport)
// ============================================================================

fn defaultFetcherCall(_: *anyopaque, opctx: *Context, url: []const u8, fetchdef: Value) E!Value {
    return fetcher_util(opctx, url, fetchdef);
}

pub fn fetcher_util(ctx: *Context, fullurl: []const u8, fetchdef: Value) E!Value {
    const client = ctx.client orelse return ctx.fail("fetch_no_client", "Expected context client.");

    const mode = client.mode;
    if (!std.mem.eql(u8, mode, "live")) {
        return ctx.fail("fetch_mode_block", fmt("Request blocked by mode: \"{s}\" (URL was: \"{s}\")", .{ mode, fullurl }));
    }

    const options = client.options_map();
    if (h.veq(h.getpath(&.{ "feature", "test", "active" }, options), h.vbool(true))) {
        return ctx.fail("fetch_test_block", fmt("Request blocked as test feature is active (URL was: \"{s}\")", .{fullurl}));
    }

    const sys_fetch = h.getpath(&.{ "system", "fetch" }, options);

    if (h.is_noval(sys_fetch)) {
        return default_http_fetch(ctx, fullurl, fetchdef);
    }

    if (sys_fetch == .function) {
        if (!transfer_mod.governed(ctx)) return sendOnce(ctx, sys_fetch, fullurl, fetchdef);
        return suppliedHops(ctx, sys_fetch, fullurl, fetchdef);
    }

    return ctx.fail("fetch_invalid", "system.fetch is not a valid function");
}

fn sendOnce(ctx: *Context, fetch: Value, url: []const u8, def: Value) E!Value {
    const out = if (ctx.transfer()) |t| transfer_mod.timedFetch(ctx, t, fetch, url, def) else h.call_vfn(fetch, h.ja(&.{ h.vstr(url), def }));
    if (h.get_str(out, "__lapse__") != null) {
        return ctx.fail_err(ctx.transfer().?.lapse.?);
    }
    if (h.get_str(out, "__err__")) |msg| {
        return ctx.fail("fetch_system", msg);
    }
    return out;
}

// This target ships no transport, so the hop rule runs around the supplied
// fetch: it is asked not to follow, a 3xx it returns is decided here, and an
// answer that shows it followed a redirect itself is refused. A fetch whose
// answer says nothing of the URL it reached is judged by the hop rule alone.
fn suppliedHops(ctx: *Context, fetch: Value, fullurl: []const u8, fetchdef: Value) E!Value {
    var url = fullurl;
    var def = h.clone(fetchdef);
    h.setp(def, "redirect", h.vstr("manual"));
    var hops: usize = 0;
    var left = false;
    while (true) {
        const out = try sendOnce(ctx, fetch, url, def);
        const status: i64 = if (h.getp(out, "status") == .null) 0 else h.to_int(h.getp(out, "status"));
        const ask: transfer_mod.HopAsk = .{
            .url = url,
            .method = h.get_str(def, "method") orelse "GET",
            .status = status,
            .location = transfer_mod.header(h.getp(out, "headers"), "location"),
            .hops = hops,
            .body = h.getp(def, "body") != .null,
            .replayable = if (ctx.plan) |p| p.replayable() else true,
            .redirected = h.get_bool(out, "redirected") orelse false,
            .final_url = h.get_str(out, "url") orelse "",
        };
        switch (transfer_mod.nextHop(ctx, ask)) {
            .answer => return out,
            .refuse => |why| {
                transfer_mod.cancelBody(out);
                return ctx.fail_err(transfer_mod.redirectRefused(status, why));
            },
            .follow => |f| {
                transfer_mod.cancelBody(out);
                const headers = h.omap();
                const given = h.getp(def, "headers");
                if (given == .object) {
                    var it = given.object.iterator();
                    while (it.next()) |kv| {
                        const name = kv.key_ptr.*;
                        const drop = (f.toget and std.ascii.startsWithIgnoreCase(name, "content-")) or
                            (f.cross and transfer_mod.isCredential(ctx, name));
                        if (!drop) h.setp(headers, name, kv.value_ptr.*);
                    }
                }
                const nextdef = h.clone(def);
                h.setp(nextdef, "method", h.vstr(f.method));
                h.setp(nextdef, "headers", headers);
                if (f.toget) {
                    _ = nextdef.object.fetchOrderedRemove("body");
                    _ = nextdef.object.fetchOrderedRemove("reopen");
                } else if (h.getp(def, "reopen") == .function) {
                    h.setp(nextdef, "body", h.call_vfn(h.getp(def, "reopen"), h.vnull()));
                }
                if (getonly_refusal(f.next, nextdef)) |msg| return ctx.fail("fetch_getonly_block", msg);
                url = f.next;
                def = nextdef;
                // A signature covers one request, so a hop is signed afresh
                // while the chain is on its first origin; once it has left,
                // no hop is signed.
                left = left or f.cross;
                const signer: ?types.Fetcher = if (ctx.client) |client| client.hopSigner else null;
                if (!left and signer != null) def = try signer.?.invoke(ctx, url, def);
                hops += 1;
            },
        }
    }
}

// A GET-only live run refuses any other method before it is sent. The error
// names the path alone: the query can carry a credential.
pub fn getonly_refusal(fullurl: []const u8, fetchdef: Value) ?[]const u8 {
    const environ = mem.threaded().environ.process_environ;
    const flag = environ.getAlloc(h.A(), "VOXGIG_GETONLY_GUARD") catch return null;
    if (!std.mem.eql(u8, flag, "TRUE")) return null;
    const raw = h.get_str(fetchdef, "method") orelse "";
    var buf: [16]u8 = undefined;
    const method = if (raw.len == 0) "GET" else std.ascii.upperString(buf[0..@min(raw.len, buf.len)], raw[0..@min(raw.len, buf.len)]);
    if (std.mem.eql(u8, method, "GET")) return null;
    var rest = fullurl;
    if (std.mem.indexOf(u8, rest, "://")) |i| {
        rest = rest[i + 3 ..];
        rest = rest[(std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len)..];
    }
    const path = rest[0..(std.mem.indexOfAny(u8, rest, "?#") orelse rest.len)];
    return fmt("[GET-ONLY GUARD] blocked {s} {s}", .{ method, if (path.len == 0) "/" else path });
}

fn default_http_fetch(ctx: *Context, fullurl: []const u8, fetchdef: Value) E!Value {
    if (getonly_refusal(fullurl, fetchdef)) |msg| {
        return ctx.fail("fetch_getonly_block", msg);
    }
    // Live HTTP transport. The generated test suite runs entirely against the
    // offline mock (the `test` feature), so this path is not exercised by
    // tests; a real deployment injects `system.fetch`. A std.http.Client
    // implementation can be wired here. Until then nothing here can honour
    // the tls option: the options carry it, and a supplied fetch reads it there.
    return ctx.fail("fetch_transport", fmt("live transport unavailable (URL was: \"{s}\")", .{fullurl}));
}
