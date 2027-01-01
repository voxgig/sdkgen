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
const binary = @import("binary.zig");
const transfer_mod = @import("transfer.zig");
const codec = @import("../utility/codec/index.zig");
const option = @import("../utility/option.zig");
const origin_mod = @import("../utility/origin.zig");

const Allocator = std.mem.Allocator;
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
    pub fn clean_add_call(self: *Utility, ctx: *Context, value: []const u8) void {
        _ = self;
        clean_add_call_util(ctx, value);
    }
    pub fn clean_key(self: *Utility, ctx: *Context, key: []const u8) bool {
        _ = self;
        return clean_key_util(ctx, key);
    }
    pub fn clean_secret(self: *Utility, ctx: *Context, key: []const u8, value: []const u8) bool {
        _ = self;
        return clean_secret_util(ctx, key, value);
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
// How deep JSON is followed inside JSON strings. Each level is written back
// with its escapes escaped, so one more level can double the text.
const CLEAN_MAXNEST: usize = 8;
const CLEAN_CIRCULAR = "[circular]";
// The key of what stands in for a body of bytes; its value is the kind.
const CLEAN_BINARY_KEY = "binary$";
const CLEAN_MASK = "[redacted]";
// The search of a text for held links stays linear while no link holds more
// URLs than this.
const MOST_URLS: usize = 8;

// The letters that escape a character in a JSON string, and what each says.
const CLEAN_ESCAPES = "\"\\/bfnrt";
const CLEAN_CONTROLS = "\"\\/\x08\x0c\n\r\t";

const CleanCfg = struct {
    active: bool,
    keys: Value,
    // Longest first.
    values: []const Value,
    mask: []const u8,
    hint: usize,
    min: usize,
    links: ?CleanLinks = null,
    // For what one clean needs itself, which ends with it.
    tmp: Allocator,
};

const CleanNames = std.array_hash_map.String(void);

// The links that a call holds, in every form each travels in: the URLs sorted,
// each with the place of the longest other that it begins with, and the ones
// that name no host, which are told by standing alone.
const CleanLinks = struct {
    urls: []const []const u8,
    inner: []const ?usize,
    alone: CleanNames,
};

// What stands in a text from one place to another, and what to write there.
const CleanSpan = struct {
    from: usize,
    to: usize,
    clear: []const u8,
};

const CleanSpans = std.ArrayList(CleanSpan);

// The live bodies of this call that are bytes, each with its type. A
// response read as text does not say how many bytes it was, so is unsized.
const CleanBinary = struct {
    live: [3]Value,
    media: [3]?[]const u8,
    sized: [3]bool,
};

fn clean_arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(std.heap.page_allocator);
}

fn clean_normkey(alloc: Allocator, key: []const u8) Allocator.Error![]const u8 {
    var out = try std.ArrayList(u8).initCapacity(alloc, key.len);
    for (key) |c| {
        if (c != '-' and c != '_') out.appendAssumeCapacity(std.ascii.toLower(c));
    }
    return out.items;
}

fn clean_count(v: Value, dflt: i64) i64 {
    return switch (v) {
        .integer => |i| if (i >= 0) i else dflt,
        .float => |f| if (f >= 0 and f == @floor(f)) @as(i64, @intFromFloat(f)) else dflt,
        else => dflt,
    };
}

pub fn make_clean_config(cleanopts: Value) Value {
    const given = h.getp(cleanopts, "keys");
    const names = if (given == .array) given else option.initial("clean.keys");
    const keys = h.olist();
    if (names == .array) {
        for (names.array.data.items) |k| {
            if (k != .string) continue;
            const nk = clean_normkey(h.A(), k.string) catch continue;
            if (nk.len != 0) keys.array.append(h.vstr(nk)) catch {};
        }
    }
    const active = switch (h.getp(cleanopts, "active")) {
        .bool => |b| b,
        else => true,
    };
    const mask: []const u8 = switch (h.getp(cleanopts, "mask")) {
        .string => |s| s,
        else => CLEAN_MASK,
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

// The strings the `clean.values` option lists.
pub fn clean_splitvalues(values: Value) [][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (values == .array) {
        for (values.array.data.items) |v| {
            if (v == .string) out.append(h.A(), v.string) catch {};
        }
    }
    return out.toOwnedSlice(h.A()) catch &.{};
}

// A context without a registry (make_error accepts a bare one) still masks
// by the schema defaults, each at its option's path.
fn clean_config(ctx: *Context) Value {
    const cfg = ctx.cleancfg;
    if (cfg == .object and h.getp(cfg, "values") == .array) return cfg;
    const block = h.omap();
    inline for (.{ "active", "keys", "mask", "hint", "min" }) |key| {
        h.setp(block, key, option.initial("clean." ++ key));
    }
    return make_clean_config(block);
}

fn clean_active(cfg: Value) bool {
    return h.get_bool(cfg, "active") orelse true;
}

fn clean_min(cfg: Value) usize {
    return @intCast(@max(1, h.get_i64(cfg, "min") orelse 4));
}

fn clean_view(cfg: Value, tmp: Allocator) CleanCfg {
    const values = h.getp(cfg, "values");
    return .{
        .active = clean_active(cfg),
        .keys = h.getp(cfg, "keys"),
        .values = if (values == .array) values.array.data.items else &.{},
        .mask = h.get_str(cfg, "mask") orelse CLEAN_MASK,
        .hint = @intCast(@max(0, h.get_i64(cfg, "hint") orelse 0)),
        .min = clean_min(cfg),
        .tmp = tmp,
    };
}

// The client's registry, and what this call alone masks beside it.
fn clean_call_config(ctx: *Context, cfg: Value, tmp: Allocator) Allocator.Error!CleanCfg {
    var c = clean_view(cfg, tmp);
    const own = ctx.out_val("clean");
    if (own == .array) {
        const all = try std.mem.concat(tmp, Value, &.{ c.values, own.array.data.items });
        std.mem.sort(Value, all, {}, clean_longer_first);
        c.values = all;
    }
    c.links = try clean_call_links(ctx, c);
    return c;
}

// The model says where a link may stand: its name need not tell a capability.
// None is registered, for a list holds many, and an entity keeps its own.
fn clean_call_links(ctx: *Context, c: CleanCfg) Allocator.Error!?CleanLinks {
    const entity = ctx.entity orelse return null;
    const paths = h.getp(h.getp(h.getp(ctx.config, "entity"), entity.get_name()), "links");
    if (paths != .array) return null;

    var found: CleanNames = .empty;
    var fields: std.ArrayList([]const u8) = .empty;
    for (paths.array.data.items) |path| {
        if (path != .string) continue;
        if (!std.mem.startsWith(u8, path.string, "header:")) {
            try fields.append(c.tmp, path.string);
        } else if (ctx.response) |response| {
            try clean_link_add(c, &found, body_header(response.headers, path.string[7..]));
        }
    }

    const body = if (ctx.result) |result| result.body else h.vnull();
    const resdata = if (ctx.result) |result| result.resdata else h.vnull();
    var text = if (ctx.result) |result| result.text else h.vnull();
    // The set grows as it is walked, and takes each value once.
    var nodes: std.array_hash_map.Auto(usize, Value) = .empty;
    for ([_]Value{ entity.held_data(), ctx.reqdata, body, resdata }) |node| try clean_node_add(c, &nodes, node);
    var i: usize = 0;
    while (i < nodes.count()) : (i += 1) {
        const node = nodes.values()[i];
        if (node == .array) {
            for (node.array.data.items) |sub| try clean_node_add(c, &nodes, sub);
            continue;
        }
        for (fields.items) |path| {
            var at = node;
            var names = std.mem.splitScalar(u8, path, '.');
            while (names.next()) |name| at = if (at == .object) at.object.get(name) orelse h.vnull() else h.vnull();
            if (at == .string) try clean_link_add(c, &found, at.string);
        }
        var it = node.object.iterator();
        while (it.next()) |kv| try clean_node_add(c, &nodes, kv.value_ptr.*);
    }

    // An answer already read has its text on the response before a result is made.
    if (ctx.response) |response| {
        const ctype = body_header(response.headers, "content-type");
        if (text == .null and !is_binary_response(ctx.point, ctype)) text = response.body;
    }
    // An event stream, or an answer that did not parse, has its fields there alone.
    if (text == .string and (body == .null or h.getp(body, RAW_BODY) != .null)) {
        var names: CleanNames = .empty;
        for (fields.items) |path| {
            try names.put(c.tmp, if (std.mem.lastIndexOfScalar(u8, path, '.')) |dot| path[dot + 1 ..] else path, {});
        }
        for (try clean_field_texts(c.tmp, text.string, names)) |held| try clean_link_add(c, &found, held);
    }

    var held: CleanNames = .empty;
    var alone: CleanNames = .empty;
    for (found.keys()) |link| {
        for (try clean_forms(c.tmp, link)) |form| {
            try (if (clean_found_by_url(form)) &held else &alone).put(c.tmp, form, {});
        }
    }
    if (0 == held.count() + alone.count()) return null;
    const urls = held.keys();
    return .{ .urls = urls, .inner = try clean_sort_links(c.tmp, urls), .alone = alone };
}

fn clean_link_add(c: CleanCfg, links: *CleanNames, link: []const u8) Allocator.Error!void {
    if (c.min <= link.len and null != std.mem.indexOfAny(u8, link, "/?")) try links.put(c.tmp, link, {});
}

fn clean_node_add(c: CleanCfg, nodes: *std.array_hash_map.Auto(usize, Value), node: Value) Allocator.Error!void {
    const id = switch (node) {
        .object => |m| @intFromPtr(m),
        .array => |l| @intFromPtr(l),
        else => return,
    };
    try nodes.put(c.tmp, id, node);
}

// Whether a text holds a form of a link where a URL begins in it.
fn clean_found_by_url(form: []const u8) bool {
    if (!clean_starts_url(form)) return false;
    var urls: usize = 0;
    var start = clean_url_start(form, 0);
    while (start) |at| : (start = clean_url_start(form, at + 1)) {
        urls += 1;
        if (MOST_URLS < urls) return false;
    }
    return true;
}

// Whether a URL begins a text, its scheme in any case: as it stands,
// percent-encoded or in base64.
fn clean_starts_url(text: []const u8) bool {
    if (std.ascii.startsWithIgnoreCase(text, "http")) {
        const rest = text[if (std.ascii.startsWithIgnoreCase(text[4..], "s")) 5 else 4..];
        return std.mem.startsWith(u8, rest, "://") or std.ascii.startsWithIgnoreCase(rest, "%3a%2f%2f");
    }
    if (text.len < 9) return false;
    for ([_][]const u8{ "as", "hf", "r", "0u", "cu" }, text[0..5]) |any, c| {
        if (null == std.mem.indexOfScalar(u8, any, std.ascii.toLower(c))) return false;
    }
    for ([_][]const u8{ "dovl", "hm6ly", "fm6ly" }) |rest| {
        if (std.ascii.startsWithIgnoreCase(text[5..], rest)) return true;
    }
    return false;
}

fn clean_url_start(text: []const u8, from: usize) ?usize {
    for (text[from..], from..) |c, at| {
        switch (c) {
            'H', 'h', 'A', 'a', 'S', 's' => if (clean_starts_url(text[at..])) return at,
            else => {},
        }
    }
    return null;
}

// In order, what one URL begins with stands before it, so the nearest before it
// that it begins with is the longest.
fn clean_sort_links(tmp: Allocator, urls: [][]const u8) Allocator.Error![]const ?usize {
    const inner = try tmp.alloc(?usize, urls.len);
    std.mem.sort([]const u8, urls, {}, keyLessThan);
    for (urls, inner, 0..) |url, *longest, i| {
        var at: ?usize = if (0 == i) null else i - 1;
        while (at) |j| : (at = inner[j]) {
            if (std.mem.startsWith(u8, url, urls[j])) break;
        }
        longest.* = at;
    }
    return inner;
}

// The longest URL held that a text begins with. Each one that it does begins
// the last of them sorted before the text as well.
fn clean_link_at(links: CleanLinks, text: []const u8) ?[]const u8 {
    var low: usize = 0;
    var end = links.urls.len;
    while (low < end) {
        const mid = low + (end - low) / 2;
        if (std.mem.order(u8, links.urls[mid], text) == .gt) end = mid else low = mid + 1;
    }
    if (0 == low) return null;
    const last = links.urls[low - 1];
    const same = std.mem.indexOfDiff(u8, last, text) orelse last.len;
    var at: ?usize = low - 1;
    while (at) |i| : (at = links.inner[i]) {
        if (links.urls[i].len <= same) return links.urls[i];
    }
    return null;
}

fn clean_base64(alloc: Allocator, text: []const u8) Allocator.Error![]const u8 {
    const enc = std.base64.standard.Encoder;
    return enc.encode(try alloc.alloc(u8, enc.calcSize(text.len)), text);
}

// The encoded forms a value travels in.
fn clean_forms(alloc: Allocator, value: []const u8) Allocator.Error![]const []const u8 {
    const quoted = try clean_quote(alloc, value);
    var out: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{
        value,
        try clean_base64(alloc, value),
        try vs.escurl(alloc, value),
        quoted[1 .. quoted.len - 1],
    }) |form| {
        const known = for (out.items) |held| {
            if (std.mem.eql(u8, held, form)) break true;
        } else 0 == form.len;
        if (!known) try out.append(alloc, form);
    }
    return out.items;
}

fn clean_values_has(values: Value, s: []const u8) bool {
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

fn clean_register(values: Value, min: usize, value: []const u8) void {
    if (values != .array or value.len < min) return;
    var work = clean_arena();
    defer work.deinit();
    const held = values.array.data.items.len;
    for (clean_forms(work.allocator(), value) catch return) |form| {
        if (form.len < min or clean_values_has(values, form)) continue;
        values.array.append(h.vstr(h.A().dupe(u8, form) catch continue)) catch {};
    }
    if (held < values.array.data.items.len) {
        std.mem.sort(Value, values.array.data.items, {}, clean_longer_first);
    }
}

// Register a value with the encoded forms it travels in.
pub fn clean_add_cfg(cfg: Value, value: []const u8) void {
    clean_register(h.getp(cfg, "values"), clean_min(cfg), value);
}

pub fn clean_add_util(ctx: *Context, value: []const u8) void {
    clean_add_cfg(clean_config(ctx), value);
}

// For a value that is a secret of this call alone, which ends with it: a
// client that kept each would hold and search more with every download.
pub fn clean_add_call_util(ctx: *Context, value: []const u8) void {
    if (ctx.out_val("clean") != .array) ctx.out_set("clean", .{ .val = h.olist() });
    clean_register(ctx.out_val("clean"), clean_min(clean_config(ctx)), value);
}

// Not a byte of a character's middle.
fn clean_begins(byte: u8) bool {
    return 0x80 != byte & 0xC0;
}

pub fn clean_characters(text: []const u8) usize {
    var count: usize = 0;
    for (text) |byte| count += @intFromBool(clean_begins(byte));
    return count;
}

fn clean_mask_value(alloc: Allocator, c: CleanCfg, value: []const u8) Allocator.Error![]const u8 {
    if (0 == c.hint or clean_characters(value) <= 2 * c.hint) return c.mask;
    var at = value.len;
    var left = c.hint;
    while (0 < left) {
        at -= 1;
        left -= @intFromBool(clean_begins(value[at]));
    }
    return std.mem.concat(alloc, u8, &.{ c.mask, value[at..] });
}

pub fn clean_cfg_string(cfg: Value, text: []const u8) []const u8 {
    var work = clean_arena();
    defer work.deinit();
    return clean_string(clean_view(cfg, work.allocator()), text);
}

// A text as it may leave, which outlives the clean.
fn clean_string(c: CleanCfg, text: []const u8) []const u8 {
    const out = clean_text(c, text, 0) catch return c.mask;
    return if (out.ptr == text.ptr) text else h.A().dupe(u8, out) catch c.mask;
}

fn clean_text(c: CleanCfg, text: []const u8, nest: usize) Allocator.Error![]const u8 {
    if (c.links) |links| {
        if (links.alone.contains(text)) return clean_mask_value(c.tmp, c, text);
    }
    var spans: CleanSpans = .empty;
    try clean_field_spans(c, text, nest, &spans);
    try clean_link_spans(c, text, &spans);
    var out = try clean_mask_spans(c, text, &spans);
    for (c.values) |v| {
        if (v != .string or 0 == v.string.len or null == std.mem.indexOf(u8, out, v.string)) continue;
        out = try std.mem.replaceOwned(u8, c.tmp, out, v.string, try clean_mask_value(c.tmp, c, v.string));
    }
    return out;
}

fn clean_span_before(_: void, a: CleanSpan, b: CleanSpan) bool {
    return a.from < b.from or (a.from == b.from and b.to < a.to);
}

// The secrets of a text are masked at once: a mask could hide a name or a link
// from the next search. A registered value that holds a field, as a key file
// does, is masked whole.
fn clean_mask_spans(c: CleanCfg, text: []const u8, spans: *CleanSpans) Allocator.Error![]const u8 {
    if (0 == spans.items.len) return text;

    for (c.values) |v| {
        if (v != .string or 0 == v.string.len) continue;
        var start = std.mem.indexOf(u8, text, v.string);
        while (start) |from| : (start = std.mem.indexOfPos(u8, text, from + v.string.len, v.string)) {
            try spans.append(c.tmp, .{
                .from = from,
                .to = from + v.string.len,
                .clear = try clean_mask_value(c.tmp, c, v.string),
            });
        }
    }

    var out: std.ArrayList(u8) = .empty;
    var last: CleanSpan = .{ .from = 0, .to = 0, .clear = "" };
    std.mem.sort(CleanSpan, spans.items, {}, clean_span_before);
    for (spans.items) |span| {
        if (last.to <= span.from) {
            try out.appendSlice(c.tmp, last.clear);
            try out.appendSlice(c.tmp, text[last.to..span.from]);
            last = span;
        } else if (last.to < span.to) {
            last = .{ .from = last.from, .to = span.to, .clear = c.mask };
        }
    }
    try out.appendSlice(c.tmp, last.clear);
    try out.appendSlice(c.tmp, text[last.to..]);
    return out.items;
}

fn clean_link_spans(c: CleanCfg, text: []const u8, spans: *CleanSpans) Allocator.Error!void {
    const links = c.links orelse return;
    var start = if (0 == links.urls.len) null else clean_url_start(text, 0);
    while (start) |at| : (start = clean_url_start(text, at + 1)) {
        const link = clean_link_at(links, text[at..]) orelse continue;
        try spans.append(c.tmp, .{ .from = at, .to = at + link.len, .clear = try clean_mask_value(c.tmp, c, link) });
    }
}

// JSON inside a text: what stands under a sensitive name, and each string that
// holds JSON or a link in turn. A text need not begin where a string does, so
// each quote may open one: every second quote belongs to the same reading,
// which masks a value within another once.
fn clean_field_spans(c: CleanCfg, text: []const u8, nest: usize, spans: *CleanSpans) Allocator.Error!void {
    var named: std.StringHashMapUnmanaged(bool) = .empty;
    var masked = [_]usize{ 0, 0 };
    var reading: usize = 0;
    var next: usize = 0;
    var start = std.mem.indexOfScalar(u8, text, '"');
    while (start) |at| : (start = std.mem.indexOfScalarPos(u8, text, @max(at + 1, next - 1), '"')) {
        next = clean_string_end(text, at);
        const token = text[at..next];
        const from = clean_field_value(text, next);
        if (null != from and masked[reading] <= from.?) {
            const name = try named.getOrPut(c.tmp, token);
            if (!name.found_existing) name.value_ptr.* = clean_sensitive_key(c, try clean_unquote(c.tmp, token));
            if (name.value_ptr.*) {
                const to = clean_value_end(text, from.?);
                masked[reading] = to;
                const value = text[from.?..to];
                if (0 < value.len and !std.mem.eql(u8, value, "null")) {
                    const said = try clean_unquote(c.tmp, value);
                    const clear = if (said) |text_| try clean_mask_value(c.tmp, c, text_) else c.mask;
                    try spans.append(c.tmp, .{ .from = from.?, .to = to, .clear = try clean_quote(c.tmp, clear) });
                }
            }
        }
        const held = if (clean_is_escaped(token)) try clean_unquote_cut(c.tmp, token) else null;
        if (held) |said| {
            const clear = if (nest < CLEAN_MAXNEST) try clean_text(c, said, nest + 1) else c.mask;
            if (!std.mem.eql(u8, said, clear)) {
                try spans.append(c.tmp, .{ .from = at, .to = next, .clear = try clean_quote(c.tmp, clear) });
            }
        }
        const link = clean_between(token);
        if (c.links != null and c.links.?.alone.contains(link)) {
            const clear = try clean_mask_value(c.tmp, c, link);
            try spans.append(c.tmp, .{ .from = at + 1, .to = at + 1 + link.len, .clear = clear });
        }
        reading = 1 - reading;
    }
}

// Whether an escape in a JSON string can hide what it says from a search of
// the text.
fn clean_is_escaped(token: []const u8) bool {
    var start = std.mem.indexOfScalar(u8, token, '\\');
    while (start) |at| : (start = std.mem.indexOfScalarPos(u8, token, at + 1, '\\')) {
        if (at + 1 < token.len and null != std.mem.indexOfScalar(u8, "\"/u\\", token[at + 1])) return true;
    }
    return false;
}

// Where the value of a JSON field begins, for a name that ends at `end`.
fn clean_field_value(text: []const u8, end: usize) ?usize {
    const colon = clean_past_space(text, end);
    return if (colon < text.len and ':' == text[colon]) clean_past_space(text, colon + 1) else null;
}

// What a text states, as JSON does, for each field of these names, however it
// spells them.
fn clean_field_texts(tmp: Allocator, text: []const u8, names: CleanNames) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var next: usize = 0;
    var start = std.mem.indexOfScalar(u8, text, '"');
    while (start) |at| : (start = std.mem.indexOfScalarPos(u8, text, @max(at + 1, next - 1), '"')) {
        next = clean_string_end(text, at);
        const from = clean_field_value(text, next) orelse continue;
        if (from == text.len or '"' != text[from]) continue;
        const name = try clean_unquote(tmp, text[at..next]) orelse continue;
        if (!names.contains(name)) continue;
        const said = text[from..clean_string_end(text, from)];
        if (try clean_unquote_cut(tmp, said)) |held| try out.append(tmp, held);
    }
    return out.items;
}

fn clean_past_space(text: []const u8, from: usize) usize {
    var at = from;
    while (at < text.len and text[at] <= ' ') at += 1;
    return at;
}

// Past the JSON string that begins at `at`.
fn clean_string_end(text: []const u8, at: usize) usize {
    var i = at + 1;
    while (i < text.len) : (i += 1) {
        if ('\\' == text[i]) i += 1 else if ('"' == text[i]) return i + 1;
    }
    return text.len;
}

// Past the JSON value that begins at `at`, a list or a map whole.
fn clean_value_end(text: []const u8, at: usize) usize {
    var depth: usize = 0;
    var i = at;
    while (i < text.len) : (i += 1) {
        switch (text[i]) {
            '"' => {
                i = clean_string_end(text, i) - 1;
                if (0 == depth) return i + 1;
            },
            '{', '[' => depth += 1,
            '}', ']' => {
                if (0 == depth) return i;
                depth -= 1;
                if (0 == depth) return i + 1;
            },
            0...' ', ',' => if (0 == depth) return i,
            else => {},
        }
    }
    return text.len;
}

// What a JSON string says; null where the text is no whole one.
fn clean_unquote(tmp: Allocator, token: []const u8) Allocator.Error!?[]const u8 {
    if (token.len < 2 or '"' != token[0] or '"' != token[token.len - 1]) return null;
    return clean_unescape(tmp, token[1 .. token.len - 1]);
}

// What stands between a string's quotes, the last of which a cut text lacks.
fn clean_between(token: []const u8) []const u8 {
    return token[1..if (1 < token.len and '"' == token[token.len - 1]) token.len - 1 else token.len];
}

// As clean_unquote, for a string that may run past the end of its text.
fn clean_unquote_cut(tmp: Allocator, token: []const u8) Allocator.Error!?[]const u8 {
    if (try clean_unquote(tmp, token)) |said| return said;
    if (try clean_unescape(tmp, token[1..])) |said| return said;
    return clean_unescape(tmp, clean_uncut(token)[1..]);
}

// A text without the escape that its end cuts short.
fn clean_uncut(text: []const u8) []const u8 {
    const at = std.mem.lastIndexOfScalar(u8, text, '\\') orelse return text;
    const rest = text[at + 1 ..];
    if (4 < rest.len or (0 < rest.len and 'u' != std.ascii.toLower(rest[0]))) return text;
    for (rest[@min(1, rest.len)..]) |c| {
        if (!std.ascii.isHex(c)) return text;
    }
    return text[0..at];
}

// What stands between the quotes of a JSON string, as it says it; null where
// it is no JSON. Half of a surrogate pair stays, as the bytes UTF-8 would give
// it, so that clean_quote can write it back.
fn clean_unescape(tmp: Allocator, body: []const u8) Allocator.Error!?[]const u8 {
    if (null == std.mem.indexOfScalar(u8, body, '\\')) return body;
    var out: std.ArrayList(u8) = .empty;
    var from: usize = 0;
    var at: usize = 0;
    while (at < body.len) : (at += 1) {
        if (body[at] < ' ' or '"' == body[at]) return null;
        if ('\\' != body[at]) continue;
        try out.appendSlice(tmp, body[from..at]);
        const rest = body[at + 1 ..];
        if (0 == rest.len) return null;
        if (std.mem.indexOfScalar(u8, CLEAN_ESCAPES, rest[0])) |i| {
            try out.append(tmp, CLEAN_CONTROLS[i]);
            at += 1;
        } else {
            var code = clean_escaped_code(rest) orelse return null;
            at += 5;
            const low = if (0xD800 == code & 0xFC00 and std.mem.startsWith(u8, rest[5..], "\\")) clean_escaped_code(rest[6..]) else null;
            if (null != low and 0xDC00 == low.? & 0xFC00) {
                code = 0x10000 + ((code & 0x3FF) << 10) + (low.? & 0x3FF);
                at += 6;
            }
            var bytes: [4]u8 = undefined;
            try out.appendSlice(tmp, bytes[0 .. std.unicode.wtf8Encode(code, &bytes) catch unreachable]);
        }
        from = at + 1;
    }
    try out.appendSlice(tmp, body[from..]);
    return out.items;
}

// The code that `u` and its digits stand for, where a text begins with them.
fn clean_escaped_code(text: []const u8) ?u21 {
    if (text.len < 5 or 'u' != text[0]) return null;
    var code: u21 = 0;
    for (text[1..5]) |c| code = code << 4 | (std.fmt.charToDigit(c, 16) catch return null);
    return code;
}

// A JSON string as JSON.stringify writes it.
fn clean_quote(alloc: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var out = try std.ArrayList(u8).initCapacity(alloc, text.len + 2);
    out.appendAssumeCapacity('"');
    var from: usize = 0;
    var at: usize = 0;
    while (at < text.len) : (at += 1) {
        const c = text[at];
        const half = 0xED == c and at + 2 < text.len and 0xA0 == text[at + 1] & 0xE0;
        if (' ' <= c and '"' != c and '\\' != c and !half) continue;
        try out.appendSlice(alloc, text[from..at]);
        if (std.mem.indexOfScalar(u8, CLEAN_CONTROLS, c)) |i| {
            try out.appendSlice(alloc, &.{ '\\', CLEAN_ESCAPES[i] });
        } else if (half) {
            const code = @as(u16, 0xD000) | @as(u16, text[at + 1] & 0x3F) << 6 | (text[at + 2] & 0x3F);
            try out.print(alloc, "\\u{x:0>4}", .{code});
            at += 2;
        } else {
            try out.print(alloc, "\\u{x:0>4}", .{c});
        }
        from = at + 1;
    }
    try out.appendSlice(alloc, text[from..]);
    try out.append(alloc, '"');
    return out.items;
}

fn clean_sensitive_key(c: CleanCfg, key: ?[]const u8) bool {
    const k = key orelse return false;
    if (c.keys != .array) return false;
    const nk = clean_normkey(c.tmp, k) catch return true;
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
fn clean_binary_body(ctx: *Context, c: CleanCfg) ?CleanBinary {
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
    var any = false;
    for (&bin.live) |*at| {
        if (at.* != .string or at.string.len < c.min) at.* = h.vnull() else any = true;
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
            if (clean_sensitive_key(c, key)) return h.vstr(clean_mask_value(h.A(), c, s) catch c.mask);
            return clean_describe_binary(bin, s) orelse h.vstr(clean_string(c, s));
        },
        .function => return h.vnull(),
        .bool, .integer, .float, .number_string => return if (clean_sensitive_key(c, key)) h.vstr(c.mask) else val,
        .object => |m| {
            const id = @intFromPtr(m);
            if (CLEAN_MAXDEPTH <= depth or clean_seen(seen.items, id)) return h.vstr(CLEAN_CIRCULAR);
            if (clean_sensitive_key(c, key)) return h.vstr(c.mask);
            seen.append(c.tmp, id) catch return h.vstr(c.mask);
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
            seen.append(c.tmp, id) catch return h.vstr(c.mask);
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
    const cfg = clean_config(ctx);
    if (!clean_active(cfg)) return val;
    var work = clean_arena();
    defer work.deinit();
    const c = clean_call_config(ctx, cfg, work.allocator()) catch return h.vstr(CLEAN_MASK);
    // A string on its own stays a string, whatever a point sends.
    if (val == .string) return h.vstr(clean_string(c, val.string));
    var seen: std.ArrayList(usize) = .empty;
    return clean_snapshot(c, clean_binary_body(ctx, c), val, null, 0, &seen);
}

pub fn clean_str_util(ctx: *Context, val: []const u8) []const u8 {
    const cfg = clean_config(ctx);
    if (!clean_active(cfg)) return val;
    var work = clean_arena();
    defer work.deinit();
    return clean_string(clean_call_config(ctx, cfg, work.allocator()) catch return CLEAN_MASK, val);
}

pub fn clean_key_util(ctx: *Context, key: []const u8) bool {
    var work = clean_arena();
    defer work.deinit();
    return clean_sensitive_key(clean_view(clean_config(ctx), work.allocator()), key);
}

// Whether a named value is a secret: by its name, or since clean would mask
// what it holds. Answered with clean off too: a redirect asks, not a diagnostic.
pub fn clean_secret_util(ctx: *Context, key: []const u8, value: []const u8) bool {
    var work = clean_arena();
    defer work.deinit();
    const c = clean_call_config(ctx, clean_config(ctx), work.allocator()) catch return true;
    if (clean_sensitive_key(c, key)) return true;
    return !std.mem.eql(u8, value, clean_text(c, value, 0) catch return true);
}

// Every scalar under a sensitive name, at any depth and of any shape, is
// registered: a credential mistyped as a map or a number is still a
// credential.
pub fn clean_add_sensitive_cfg(cfg: Value, val: Value) void {
    clean_register_in(cfg, val, false);
}

// A value an option record marks secret, registered whatever its keys are named.
pub fn clean_add_secret_cfg(cfg: Value, val: Value) void {
    clean_register_in(cfg, val, true);
}

fn clean_register_in(cfg: Value, val: Value, under: bool) void {
    var work = clean_arena();
    defer work.deinit();
    var seen: std.ArrayList(usize) = .empty;
    clean_add_sensitive_in(cfg, clean_view(cfg, work.allocator()), val, under, 0, &seen);
}

pub fn clean_add_sensitive_util(ctx: *Context, val: Value) void {
    clean_add_sensitive_cfg(clean_config(ctx), val);
}

fn clean_add_sensitive_in(cfg: Value, c: CleanCfg, val: Value, under: bool, depth: usize, seen: *std.ArrayList(usize)) void {
    if (CLEAN_MAXDEPTH <= depth) return;
    switch (val) {
        .string, .integer, .float, .number_string => {
            if (under) {
                clean_add_cfg(cfg, h.stringify(val));
                clean_add_cfg(cfg, h.scalar_str(val));
            }
        },
        .object => |m| {
            const id = @intFromPtr(m);
            if (clean_seen(seen.items, id)) return;
            seen.append(c.tmp, id) catch {};
            var it = m.iterator();
            while (it.next()) |kv| {
                const sub = under or clean_sensitive_key(c, kv.key_ptr.*);
                clean_add_sensitive_in(cfg, c, kv.value_ptr.*, sub, depth + 1, seen);
            }
        },
        .array => |l| {
            const id = @intFromPtr(l);
            if (clean_seen(seen.items, id)) return;
            seen.append(c.tmp, id) catch {};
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
    // explain.result is a to_value snapshot, never the live result. With clean
    // off it holds that one's data, so it gets its own.
    const record = h.getp(explain, "result");
    if (record == .object) {
        h.del_prop(record, h.vstr("err"));
        const off = cleaned == .object and cleaned.object == explain.object;
        for ([_][]const u8{ "body", "resdata" }) |key| {
            const held = h.getp(record, key);
            if (off and held != .null) h.setp(record, key, h.clone(held));
        }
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
    return .{
        .entity = clean_str_util(ctx, token.entity),
        .match = clean_match(ctx, token.match),
        .slot = clean_str_util(ctx, token.slot),
        .part = clean_str_util(ctx, token.part),
        .offset = token.offset,
        .size = token.size,
        .etag = clean_str_util(ctx, token.etag),
        .sha256 = clean_str_util(ctx, token.sha256),
    };
}

// The match of a resume token, as an error carries it.
pub fn clean_match(ctx: *Context, match: []const control_mod.MatchPair) []control_mod.MatchPair {
    const pairs = h.A().alloc(control_mod.MatchPair, match.len) catch unreachable;
    for (match, pairs) |m, *p| p.* = .{ .key = clean_str_util(ctx, m.key), .value = clean_str_util(ctx, m.value) };
    return pairs;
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
    const fopts = option.feature_options(ctx, f.name());
    if (h.get_bool(fopts, "active") orelse false) {
        f.callInit(ctx, fopts);
    }
}

// ============================================================================
// make_options
// ============================================================================

pub const make_options_util = @import("../utility/make_options.zig").make_options_util;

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
// key in the call's argument, the entity's selector or what a handle's call
// takes.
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
    if (!h.is_noval(h.getp(reqselector, key)) or !h.is_noval(h.getp(selector, key))) return true;
    for ([_][]const u8{ "query", "header", "cookie" }) |kind| {
        for (declared_args(point, kind)) |arg| {
            const name = h.getp(arg, "name");
            if (name == .string and std.mem.eql(u8, name.string, key) and
                !h.is_noval(handle_arg(ctx, point, kind, arg))) return true;
        }
    }
    return false;
}

// Whether the call gives what another point asks for beyond all this one does.
fn point_outdone(ctx: *Context, reqselector: Value, point: Value) bool {
    const others: Value = h.getpath(&.{ "select", "unless" }, point);
    if (others != .array) return false;
    for (others.array.data.items) |names| {
        if (names != .array) continue;
        for (names.array.data.items) |name| {
            if (name != .string or !point_has(ctx, reqselector, h.vnull(), point, name.string)) break;
        } else return true;
    }
    return false;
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

    const allowop = option.held(ctx, &option.DERIVED.allowop);
    const admitted = for (h.op_keys(ctx)) |key| {
        if (option.allows(allowop, key)) break true;
    } else false;
    if (!admitted) {
        const opname = if (h.op_action(ctx)) |action| fmt("{s}:{s}", .{ op.name, action }) else op.name;
        const allow_op = option.listed(option.held(ctx, option.entry("allow.op")));
        return ctx.fail("point_op_allow", fmt("Operation \"{s}\" not allowed by SDK option {s} value: \"{s}\"", .{ opname, option.path("allow.op"), allow_op }));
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

            if (found and !point_outdone(ctx, reqselector, cand)) {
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

// An operation that declares servers goes to the first, unless the caller gave
// a base; any other goes to the client's base.
fn spec_base(ctx: *Context) E!Value {
    const servers = h.getp(ctx.point, "servers");
    const first = if (servers == .array and 0 < servers.array.data.items.len) servers.array.data.items[0] else h.vnull();
    const given = !h.veq(h.getp(option.held(ctx, &option.DERIVED.server), "base"), h.vbool(false));
    if (first == .null or given) return option.option(ctx, option.entry("base"));
    const filled = origin_mod.server_url(ctx, first);
    if (0 == filled.missing.len) return h.vstr(filled.url);
    const template = h.get_str(first, "template") orelse "";
    const declared = if (0 < template.len) template else h.get_str(first, "url") orelse "";
    return ctx.fail("server_var_required", fmt("The server variable '{s}' is required: operation \"{s}\" is sent to {s}, " ++
        "which has no default for it. Pass it in the SDK option {s}.", .{ filled.missing[0], ctx.op.name, declared, option.path("server.variable") }));
}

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

    const specmap = h.omap();
    h.setp(specmap, "base", try spec_base(ctx));
    h.setp(specmap, "prefix", option.option(ctx, option.entry("path.prefix")));
    h.setp(specmap, "suffix", option.option(ctx, option.entry("path.suffix")));
    h.setp(specmap, "parts", h.getp(point, "parts"));
    h.setp(specmap, "step", h.vstr("start"));

    const spec = Spec.make(specmap);
    ctx.spec = spec;

    const method = prepare_method_util(ctx);
    spec.method = method;

    if (!option.allows(option.held(ctx, &option.DERIVED.allowmethod), method)) {
        const allow_method = option.listed(option.held(ctx, option.entry("allow.method")));
        return ctx.fail("spec_method_allow", fmt("Method \"{s}\" not allowed by SDK option {s} value: \"{s}\"", .{ method, option.path("allow.method"), allow_method }));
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
    spec2.note_authquery(query, sent_in("query:", credential_names(ctx, config_sets(ctx))));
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

pub const UrlParts = struct { route: []const u8, query: []const u8, fragment: []const u8 };

// A URL's or a path's route, its query with the ?, and its fragment with the #.
pub fn part_url(url: []const u8) UrlParts {
    const hash = std.mem.indexOfScalar(u8, url, '#') orelse url.len;
    const mark = std.mem.indexOfScalar(u8, url[0..hash], '?') orelse hash;
    return .{ .route = url[0..mark], .query = url[mark..hash], .fragment = url[hash..] };
}

pub fn make_url_util(ctx: *Context) E![]const u8 {
    const spec = ctx.spec orelse return ctx.fail("url_no_spec", "Expected context spec property to be defined.");
    const result = ctx.result orelse return ctx.fail("url_no_result", "Expected context result property to be defined.");

    // join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
    const route = part_url(spec.path).route;
    var tail = spec.path[route.len..];
    var url = vs.join(h.A(), h.ja(&.{
        h.vstr(spec.base),
        h.vstr(spec.prefix),
        h.vstr(route),
        h.vstr(spec.suffix),
    }), "/", true) catch "";
    if (spec.followed) {
        const lead: usize = if (std.mem.startsWith(u8, route, "/")) 1 else 0;
        const rest = if (spec.base.len == 0) std.mem.trimStart(u8, route, "/") else route[lead..];
        url = std.mem.concat(h.A(), u8, &.{ spec.base, "/", rest }) catch url;
    }

    // A route ending in a slash keeps it, as defined or as passed to direct(), for
    // Django, and a host with no path takes /, or luasocket reads a query as the host.
    // A followed link keeps its own ending, whatever the route's.
    const orig = h.getp(ctx.point, "orig");
    const slashed = (!spec.followed and orig == .string and std.mem.endsWith(u8, part_url(orig.string).route, "/")) or
        std.mem.endsWith(u8, route, "/");
    if (slashed and spec.suffix.len == 0 and !std.mem.endsWith(u8, url, "/")) {
        url = std.mem.concat(h.A(), u8, &.{ url, "/" }) catch url;
    }
    if (std.mem.indexOf(u8, url, "://")) |authority| {
        if (0 < authority and std.mem.indexOfAny(u8, url[authority + 3 ..], "/?#") == null) {
            url = std.mem.concat(h.A(), u8, &.{ url, "/" }) catch url;
        }
    }

    const handled = through_handle(ctx);
    const resmatch = if (handled) map_copy(ctx.mtch) else h.omap();

    if (spec.params == .object) {
        var it = spec.params.object.iterator();
        while (it.next()) |kv| {
            const key = kv.key_ptr.*;
            const val = kv.value_ptr.*;
            if (esc_items(val, ",")) |text| {
                // A whole . or .. in the route is a dot segment, which moves the request to another one.
                const needle = fmt("{{{s}}}", .{key});
                const dotted = std.mem.eql(u8, text, ".") or std.mem.eql(u8, text, "..");
                if (dotted and std.mem.indexOf(u8, url, needle) != null) {
                    return ctx.fail("url_param_invalid", fmt("URL path parameter {s} cannot be \"{s}\".", .{ key, text }));
                }
                url = std.mem.replaceOwned(u8, h.A(), url, needle, text) catch url;
                tail = std.mem.replaceOwned(u8, h.A(), tail, needle, text) catch tail;
                h.setp(resmatch, key, val);
            }
        }
    }

    // A placeholder left in the route would send the request to the wrong route.
    // The base's own placeholders are server variables, resolved with the options.
    var blen = spec.base.len;
    while (0 < blen and '/' == spec.base[blen - 1]) blen -= 1;
    const filled = if (std.mem.startsWith(u8, url, spec.base[0..blen])) url[blen..] else url;
    const unfilled = placeholders(std.mem.concat(h.A(), u8, &.{ filled, tail }) catch filled);
    if (0 < unfilled.len) {
        return ctx.fail("url_param_missing", fmt("URL path has no value for {s}.", .{std.mem.join(h.A(), ", ", unfilled) catch ""}));
    }

    const parts = part_url(tail);
    url = std.mem.concat(h.A(), u8, &.{ url, parts.query }) catch url;
    const open = std.mem.endsWith(u8, parts.query, "?") or std.mem.endsWith(u8, parts.query, "&");
    var qsep: []const u8 = if (0 == parts.query.len) "?" else if (open) "" else "&";
    if (spec.query == .object) {
        var it = spec.query.object.iterator();
        while (it.next()) |kv| {
            const key = kv.key_ptr.*;
            const val = kv.value_ptr.*;
            if (!h.is_noval(val)) {
                // A name that a followed link repeats goes out as the link has it.
                for (query_pairs(if (spec.followed) h.vnull() else ctx.point, key, val)) |pair| {
                    url = fmt("{s}{s}{s}", .{ url, qsep, pair });
                    qsep = "&";
                }
                // Sent with the request, never recorded as the entity's match.
                if (!handled and !spec.authquery_has(key)) h.setp(resmatch, key, val);
            }
        }
    }

    result.resmatch = resmatch;
    return std.mem.concat(h.A(), u8, &.{ url, parts.fragment }) catch url;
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

// What the simple style of a path or a header sends: a list's items, or a map's
// names and values in turn, without a null one.
fn simple_items(val: Value) [][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (val != .array and val != .object) {
        if (!h.is_noval(val)) out.append(h.A(), h.scalar_str(val)) catch {};
        return out.items;
    }
    const entries = vs.items(h.A(), val) catch h.ja(&.{});
    for (entries.array.data.items) |entry| {
        const item = entry.array.data.items[1];
        if (h.is_noval(item)) continue;
        if (val == .object) out.append(h.A(), entry.array.data.items[0].string) catch {};
        out.append(h.A(), h.wire_text(item)) catch {};
    }
    return out.items;
}

// What the simple style sends of a value, each item escaped, or null where it
// sends none.
fn esc_items(val: Value, delimiter: []const u8) ?[]const u8 {
    const texts = simple_items(val);
    if (0 == texts.len) return null;
    for (texts) |*text| text.* = h.esc_url(text.*);
    return std.mem.join(h.A(), delimiter, texts) catch "";
}

fn esc_query(v: Value) []const u8 {
    return if (h.is_noval(v)) "" else h.esc_url(h.wire_text(v));
}

// What a name of a deepObject's map holds: a list of plain values is one text,
// with commas, and a null an empty one.
fn deep_held(val: Value) Value {
    if (h.is_noval(val)) return h.vstr("");
    if (!binary.is_flat(val)) return val;
    const texts = simple_items(val);
    return if (0 == texts.len) h.vnull() else h.vstr(std.mem.join(h.A(), ",", texts) catch "");
}

// A query value as its parameter's style and explode send it, where OpenAPI's
// default is form and exploded. An empty list or map sends nothing.
fn query_pairs(point: Value, key: []const u8, val: Value) []const []const u8 {
    var pairs = std.array_list.Managed([]const u8).init(h.A());
    const is_list = val == .array;
    const is_map = val == .object;
    if (!is_list and !is_map) {
        pairs.append(fmt("{s}={s}", .{ h.esc_url(key), esc_query(val) })) catch {};
        return pairs.items;
    }
    const arg = query_arg(point, key);
    const style_v = h.getp(arg, "style");
    const style: []const u8 = if (style_v == .string) style_v.string else "form";
    const explode_v = h.getp(arg, "explode");
    const explode = if (explode_v == .bool) explode_v.bool else std.mem.eql(u8, style, "form");
    const deep = std.mem.eql(u8, style, "deepObject");
    if (is_list and deep) {
        for (binary.deep_pairs(key, val)) |pair| {
            pairs.append(fmt("{s}={s}", .{ h.esc_url(pair.name), esc_query(pair.value) })) catch {};
        }
        return pairs.items;
    }
    var parts = std.array_list.Managed([]const u8).init(h.A());
    const entries = vs.items(h.A(), val) catch h.ja(&.{});
    for (entries.array.data.items) |entry| {
        const k = entry.array.data.items[0].string;
        const v = entry.array.data.items[1];
        if (deep) {
            for (binary.deep_pairs(fmt("{s}[{s}]", .{ key, k }), deep_held(v))) |pair| {
                pairs.append(fmt("{s}={s}", .{ h.esc_url(pair.name), esc_query(pair.value) })) catch {};
            }
        } else if (explode) {
            const name = if (is_list) key else k;
            pairs.append(fmt("{s}={s}", .{ h.esc_url(name), esc_query(v) })) catch {};
        } else if (is_list) {
            parts.append(esc_query(v)) catch {};
        } else {
            parts.append(h.esc_url(k)) catch {};
            parts.append(esc_query(v)) catch {};
        }
    }
    if (0 < parts.items.len) {
        const joined = std.mem.join(h.A(), query_delimiter(style), parts.items) catch "";
        pairs.append(fmt("{s}={s}", .{ h.esc_url(key), joined })) catch {};
    }
    return pairs.items;
}

// A server may refuse a content type without a body. None does for a GET or a
// HEAD, which keep the client's, and a call that passes a type itself keeps it.
fn drop_unused_type(ctx: *Context, spec: *Spec) void {
    const bare = ctx.plan == null and h.is_noval(spec.body) and
        !std.mem.eql(u8, spec.method, "GET") and !std.mem.eql(u8, spec.method, "HEAD");
    if (bare and !among(placed("header", "content-type"), own_names(ctx))) drop_headers(spec.headers, &.{"content-type"});
}

pub fn make_fetch_def_util(ctx: *Context) E!Value {
    const spec = ctx.spec orelse return ctx.fail("fetchdef_no_spec", "Expected context spec property to be defined.");

    if (ctx.result == null) ctx.result = SdkResult.make(h.omap());

    spec.step = "prepare";

    const url = try make_url_util(ctx);
    spec.url = url;
    drop_unused_type(ctx, spec);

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

    // A text goes as given unless the point declares a JSON body, and a stream
    // always does. Any other value is JSON, a number's own text.
    const body = spec.body;
    if (!h.is_noval(body)) {
        const encode = switch (body) {
            .object, .array, .integer, .float, .number_string, .bool => true,
            .string => is_json_request(ctx.point),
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
    r.cancel = h.vnull();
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
    const spec = ctx.spec orelse return ctx.fail("result_no_spec", "Expected context spec property to be defined.");
    const result = ctx.result orelse return ctx.fail("result_no_result", "Expected context result property to be defined.");

    spec.step = "result";

    _ = transform_response_util(ctx);

    // Value has no slot for an entity, so the operation makes one of each
    // record that a list holds.
    if (std.mem.eql(u8, op.name, "list") and result.resdata != .array) result.resdata = h.olist();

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
    const params = option.option(ctx, option.entry("params"));

    var val = h.getp(params, name);
    if (h.is_noval(val) and orig.len != 0) val = h.getp(params, orig);

    return val;
}

// A model-names table beside the config it came from, for each thread.
threadlocal var model_names_config: Value = .{ .null = {} };
threadlocal var model_names_table: Value = .{ .null = {} };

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

fn with_query(path: []const u8, asked: []const u8) []const u8 {
    const lead = asked.len > 0 and (asked[0] == '?' or asked[0] == '&');
    const text = if (lead) asked[1..] else asked;
    if (text.len == 0) return path;
    const parts = part_url(path);
    const last: u8 = if (parts.query.len == 0) 0 else parts.query[parts.query.len - 1];
    const sep: []const u8 = switch (last) {
        0 => "?",
        '?', '&' => "",
        else => "&",
    };
    return std.mem.concat(h.A(), u8, &.{ parts.route, parts.query, sep, text, parts.fragment }) catch path;
}

// A raw request's arguments as the pipeline reads them: its path takes a query
// given as text. One that holds no names is refused.
pub fn direct_args(ctx: *Context, fetchargs: Value) E!Value {
    if (!h.is_noval(fetchargs) and fetchargs != .object) {
        const why = std.fmt.allocPrint(h.A(), "raw request: takes a map of arguments, got {s}", .{option.kind_of(fetchargs)});
        return ctx.fail("request_args_invalid", why catch "");
    }
    const args = map_copy(fetchargs);
    const query = h.getp(args, "query");
    if (query == .string) {
        h.setp(args, "path", h.vstr(with_query(h.get_str(args, "path") orelse "", query.string)));
        h.setp(args, "query", h.vnull());
    }
    for ([_][]const u8{ "headers", "query", "params" }) |name| {
        const val = h.getp(args, name);
        if (h.is_noval(val) or val == .object) continue;
        const why = std.fmt.allocPrint(h.A(), "raw request: \"{s}\" takes names with their values, got {s}", .{ name, option.kind_of(val) });
        return ctx.fail("request_args_invalid", why catch "");
    }
    return args;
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

// One argument a point declares, with the name it travels under, the value the
// call passes for it, and whether the entity's match holds that.
const CallArg = struct { name: []const u8, wire: []const u8, val: Value, held: bool };

// The arguments a point declares in one location, query or header, each with
// the name it travels under, the value this call passes in its match or else
// its data, and whether the entity's match holds that. It gives one only to a
// call through a binary handle, which takes none of its own; no stored data
// gives one.
fn call_args(ctx: *Context, kind: []const u8) []CallArg {
    var out: std.ArrayList(CallArg) = .empty;
    for (declared_args(ctx.point, kind)) |ad| {
        const name = h.getp(ad, "name");
        if (name != .string or name.string.len == 0) continue;
        const orig = h.getp(ad, "orig");
        const wire: []const u8 = if (orig == .string and orig.string.len != 0) orig.string else name.string;
        var own = h.getp(ctx.reqmatch, name.string);
        if (h.is_noval(own)) own = h.getp(ctx.reqdata, name.string);
        const val = if (h.is_noval(own)) held_arg(ctx, ctx.point, ad) else own;
        const held = h.is_noval(own) and !h.is_noval(val);
        out.append(h.A(), .{ .name = name.string, .wire = wire, .val = val, .held = held }) catch {};
    }
    return out.toOwnedSlice(h.A()) catch &.{};
}

pub fn declared_args(point: Value, kind: []const u8) []const Value {
    const defs = h.getpath(&.{ "args", kind }, point);
    return if (defs == .array) defs.array.data.items else &.{};
}

/// Whether a binary handle, or an upload session, makes the call.
pub fn through_handle(ctx: *Context) bool {
    return ctx.ctrl.transfer != null;
}

// What the entity's match holds for an argument of a call through a handle, by
// its name or the name it is sent by, unless that is another argument's name.
fn held_arg(ctx: *Context, point: Value, arg: Value) Value {
    if (!through_handle(ctx)) return h.vnull();
    const val = h.getp(ctx.mtch, h.get_str(arg, "name") orelse "");
    const orig = h.get_str(arg, "orig") orelse "";
    if (!h.is_noval(val) or 0 == orig.len) return val;
    for ([_][]const u8{ "params", "query", "header", "cookie" }) |kind| {
        if (names_key(h.getpath(&.{ "args", kind }, point), orig)) return val;
    }
    return h.getp(ctx.mtch, orig);
}

/// That or, for a query argument, what the client's params option gives.
pub fn handle_arg(ctx: *Context, point: Value, kind: []const u8, arg: Value) Value {
    const held = held_arg(ctx, point, arg);
    if (!h.is_noval(held) or !std.mem.eql(u8, kind, "query") or !through_handle(ctx)) return held;
    return param_default(ctx, h.get_str(arg, "name") orelse "", h.get_str(arg, "orig") orelse "");
}

// A header's value as the text that goes out.
pub fn header_text(name: []const u8, val: Value) []const u8 {
    const between = if (std.ascii.eqlIgnoreCase(name, "cookie")) "; " else ",";
    return std.mem.join(h.A(), between, simple_items(val)) catch "";
}

// A call's own headers, each value as the text that goes out. A null stays,
// since it drops the client's header of its name.
fn call_headers(ctx: *Context) Value {
    const out = h.omap();
    for (h.items_vec(ctx.ctrl.headers)) |kv| {
        h.setp(out, kv.k, if (h.is_noval(kv.v)) kv.v else h.vstr(header_text(kv.k, kv.v)));
    }
    return out;
}

// The arguments a call gives in its headers or cookies. One that the entity's
// match holds gives way to the call's own headers.
fn carried_args(ctx: *Context, kind: []const u8) []const CallArg {
    const headers = call_headers(ctx);
    var own: std.ArrayList([]const u8) = .empty;
    for (h.keysof_vec(headers)) |key| own.append(h.A(), placed("header", key)) catch {};
    for (parted(sent_cookies(headers, &.{}))) |kv| own.append(h.A(), placed("cookie", kv.k)) catch {};
    var out: std.ArrayList(CallArg) = .empty;
    for (call_args(ctx, kind)) |arg| {
        if (h.is_noval(arg.val) or (arg.held and among(placed(kind, arg.wire), own.items))) continue;
        out.append(h.A(), arg) catch {};
    }
    return out.items;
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

// A server's event stream: text, and no record. A 204 or a 304 has no body.
pub fn is_event_stream(status: i64, headers: Value) bool {
    return status < 400 and status != 204 and status != 304 and
        std.mem.eql(u8, transfer_mod.essence(body_header(headers, "content-type")), "text/event-stream");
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
    // A call's own headers replace the client's of the same name, whatever its case.
    const own = option.option(ctx, option.entry("headers"));
    const out: Value = if (own == .object) own else h.omap();
    const call = call_headers(ctx);
    clean_add_sensitive_util(ctx, h.jo(&.{.{ "headers", call }}));
    for (h.items_vec(call)) |kv| {
        drop_headers(out, &.{kv.k});
        if (!h.is_noval(kv.v)) h.setp(out, kv.k, kv.v);
    }
    media_headers(ctx.point, out);

    // A header argument replaces a default of the same name, whatever its case.
    for (carried_args(ctx, "header")) |arg| {
        drop_headers(out, &.{arg.wire});
        h.setp(out, fold(arg.wire), h.vstr(header_text(arg.wire, arg.val)));
    }

    // A cookie argument travels in the cookie header, form serialized and
    // percent-encoded, replacing a same-named cookie the caller's headers send.
    const args = carried_args(ctx, "cookie");
    if (0 < args.len) {
        var names: std.ArrayList([]const u8) = .empty;
        for (args) |arg| {
            if (arg.val == .object) {
                for (h.keysof_vec(arg.val)) |key| names.append(h.A(), h.esc_url(key)) catch {};
            } else {
                names.append(h.A(), arg.wire) catch {};
            }
        }
        var cookies: std.ArrayList([]const u8) = .empty;
        cookies.appendSlice(h.A(), sent_cookies(out, names.items)) catch {};
        for (args) |arg| {
            const pair = cookie_pair(arg.wire, arg.val);
            if (0 < pair.len) cookies.append(h.A(), pair) catch {};
        }
        set_cookies(out, cookies.items);
    }

    // One cookie header goes out, however often the caller spells its name.
    var spelled: usize = 0;
    for (h.keysof_vec(out)) |key| {
        if (std.ascii.eqlIgnoreCase(key, "cookie")) spelled += 1;
    }
    if (1 < spelled) set_cookies(out, sent_cookies(out, &.{}));

    return out;
}

/// Removes the headers of these names, whatever their case.
pub fn drop_headers(headers: Value, names: []const []const u8) void {
    for (h.keysof_vec(headers)) |key| {
        for (names) |name| {
            if (std.ascii.eqlIgnoreCase(key, name)) _ = headers.object.fetchOrderedRemove(key);
        }
    }
}

/// The control of a direct call, with the headers it passes beside it over the control's own.
pub fn direct_ctrl(fetchargs: Value) Value {
    const ctrl = map_copy(h.getp(fetchargs, "ctrl"));
    const own = h.getp(fetchargs, "headers");
    if (own == .object) {
        const headers = map_copy(h.getp(ctrl, "headers"));
        const names = h.keysof_vec(own);
        drop_headers(headers, names);
        for (names) |name| h.setp(headers, name, h.getp(own, name));
        h.setp(ctrl, "headers", headers);
    }
    return ctrl;
}

fn map_copy(given: Value) Value {
    const out = h.omap();
    for (h.keysof_vec(given)) |key| h.setp(out, key, h.getp(given, key));
    return out;
}

fn fold(name: []const u8) []const u8 {
    return std.ascii.allocLowerString(h.A(), name) catch name;
}

pub fn among(name: []const u8, names: []const []const u8) bool {
    for (names) |one| {
        if (std.mem.eql(u8, one, name)) return true;
    }
    return false;
}

/// The cookies these headers send, however the header is spelled, less the named ones.
pub fn sent_cookies(headers: Value, names: []const []const u8) []const []const u8 {
    var cookies: std.ArrayList([]const u8) = .empty;
    for (h.items_vec(headers)) |kv| {
        if (!std.ascii.eqlIgnoreCase(kv.k, "cookie") or kv.v != .string) continue;
        cookies.appendSlice(h.A(), h.cookie_keep(kv.v.string, names)) catch {};
    }
    return cookies.items;
}

pub fn set_cookies(headers: Value, cookies: []const []const u8) void {
    drop_headers(headers, &.{"cookie"});
    if (0 < cookies.len) h.setp(headers, "cookie", h.vstr(std.mem.join(h.A(), "; ", cookies) catch ""));
}

/// A name after the place it is sent in. A header's has no case; a cookie's
/// and a query parameter's have one.
fn placed(where: []const u8, name: []const u8) []const u8 {
    return fmt("{s}:{s}", .{ where, if (std.mem.eql(u8, where, "header")) fold(name) else name });
}

fn parted(pairs: []const []const u8) []const h.KVpair {
    var out: std.ArrayList(h.KVpair) = .empty;
    for (pairs) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse pair.len;
        const value = std.mem.trim(u8, pair[@min(eq + 1, pair.len)..], " \t");
        out.append(h.A(), .{ .k = std.mem.trim(u8, pair[0..eq], " \t"), .v = h.vstr(value) }) catch {};
    }
    return out.items;
}

fn unescaped(text: []const u8) []const u8 {
    return std.Uri.percentDecodeInPlace(h.A().dupe(u8, text) catch return text);
}

// The names, decoded, and the values of the query a path holds.
fn path_query(path: []const u8) []const h.KVpair {
    var pairs: std.ArrayList([]const u8) = .empty;
    var pieces = std.mem.tokenizeScalar(u8, std.mem.trimStart(u8, part_url(path).query, "?"), '&');
    while (pieces.next()) |piece| pairs.append(h.A(), piece) catch {};
    var out: std.ArrayList(h.KVpair) = .empty;
    for (parted(pairs.items)) |kv| out.append(h.A(), .{ .k = unescaped(kv.k), .v = kv.v }) catch {};
    return out.items;
}

fn add_names(names: *std.ArrayList([]const u8), where: []const u8, held: []const h.KVpair) void {
    for (held) |kv| {
        if (!h.is_noval(kv.v)) names.append(h.A(), placed(where, kv.k)) catch {};
    }
}

fn names_in(headers: Value, query: Value, path: []const u8) []const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    add_names(&names, "header", h.items_vec(headers));
    add_names(&names, "cookie", parted(sent_cookies(headers, &.{})));
    add_names(&names, "query", h.items_vec(query));
    add_names(&names, "query", path_query(path));
    return names.items;
}

/// The names a call passes itself: in its headers, in the header and cookie
/// arguments its operation declares, and in the query of a direct call or of
/// the path. A query argument gives way to the client's credential: the types
/// name it, so a call may pass a placeholder there.
pub fn own_names(ctx: *Context) []const []const u8 {
    var own: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "header", "cookie" }) |where| {
        for (carried_args(ctx, where)) |arg| {
            if (std.mem.eql(u8, where, "cookie")) {
                add_names(&own, where, parted(h.cookie_keep(cookie_pair(arg.wire, arg.val), &.{})));
            } else {
                own.append(h.A(), placed(where, arg.wire)) catch {};
            }
        }
    }
    const direct = ctx.out_val("direct");
    const path = h.get_str(direct, "path") orelse h.get_str(ctx.point, "orig") orelse "";
    own.appendSlice(h.A(), names_in(call_headers(ctx), h.getp(direct, "query"), path)) catch {};
    return own.items;
}

/// The names what the request carries is sent under.
pub fn sent_names(ctx: *Context) []const []const u8 {
    const spec = ctx.spec orelse return &.{};
    return names_in(spec.headers, spec.query, spec.path);
}

/// The schemes of a set, none where it has no list.
pub fn set_schemes(set: Value) []const Value {
    const list = h.getp(set, "scheme");
    return if (list == .array) list.array.data.items else &.{};
}

fn config_sets(ctx: *Context) []const Value {
    const sets = h.getp(ctx.config, "sets");
    return if (sets == .array) sets.array.data.items else &.{};
}

/// The names the schemes send a credential under.
fn scheme_names(ctx: *Context, schemes: []const Value, lone: bool) []const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (schemes) |scheme| {
        const signs = std.mem.eql(u8, h.get_str(scheme, "kind") orelse "", "hmac");
        const auth = h.getp(scheme, "auth");
        const in: []const u8 = if (signs) "" else h.get_str(auth, "in") orelse "";
        const where: []const u8 = if (0 < in.len) in else "header";
        const given = [_]Value{
            if (signs) h.getp(h.getp(scheme, "hmac"), "header") else h.getp(auth, "name"),
            if (lone and !signs) option.held(ctx, option.entry("auth.name")) else h.vnull(),
        };
        for (given) |name| {
            if (name == .string and 0 < name.string.len) names.append(h.A(), placed(where, name.string)) catch {};
        }
    }
    return names.items;
}

/// The names these sets and the client's own send a credential under.
fn credential_names(ctx: *Context, sets: []const Value) []const []const u8 {
    const schemes = set_schemes(option.declared_set(ctx));
    var names: std.ArrayList([]const u8) = .empty;
    names.appendSlice(h.A(), scheme_names(ctx, schemes, 1 == schemes.len)) catch {};
    for (sets) |set| {
        names.appendSlice(h.A(), scheme_names(ctx, set_schemes(set), false)) catch {};
    }
    return names.items;
}

// The names among these that are sent in one place, as they are sent.
fn sent_in(place: []const u8, names: []const []const u8) []const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    for (names) |name| {
        if (std.mem.startsWith(u8, name, place)) found.append(h.A(), name[place.len..]) catch {};
    }
    return found.items;
}

/// Whether one of these names is one the scheme sends under.
pub fn carries(ctx: *Context, scheme: Value, lone: bool, names: []const []const u8) bool {
    for (scheme_names(ctx, &.{scheme}, lone)) |name| {
        if (among(name, names)) return true;
    }
    return false;
}

/// Beside a credential of the client's, what the caller set under a scheme's
/// name stays only where the call passes it or its scheme lacks a credential.
/// Takes the rest out of the headers, and returns the query parameters that go.
pub fn drop_caller(ctx: *Context, headers: Value, own: []const []const u8, lacking: []const Value) []const []const u8 {
    const kept = scheme_names(ctx, lacking, 1 == set_schemes(option.declared_set(ctx)).len);
    const sets = config_sets(ctx);
    var gone: std.ArrayList([]const u8) = .empty;
    for (credential_names(ctx, sets[0..@min(1, sets.len)])) |name| {
        if (!among(name, own) and !among(name, kept)) gone.append(h.A(), name) catch {};
    }
    drop_headers(headers, sent_in("header:", gone.items));
    const cookies = sent_cookies(headers, sent_in("cookie:", gone.items));
    if (cookies.len < sent_cookies(headers, &.{}).len) set_cookies(headers, cookies);
    return sent_in("query:", gone.items);
}

/// A value the caller sends under a scheme's name is a credential: a redirect
/// to another origin and a cleaned copy drop only what the registry knows. A
/// parameter the call does not pass itself may yet give way to what the secrets
/// feature resolves, so that feature registers those it leaves.
pub fn register_caller(ctx: *Context, own: []const []const u8) void {
    const spec = ctx.spec orelse return;
    const names = credential_names(ctx, config_sets(ctx));
    for (h.items_vec(spec.headers)) |kv| register_named(ctx, names, "header", kv.k, &.{kv.v});
    for (parted(sent_cookies(spec.headers, &.{}))) |kv| {
        register_named(ctx, names, "cookie", kv.k, &.{ kv.v, h.vstr(unescaped(kv.v.string)) });
    }
    const resolves = h.veq(option.feature_option(ctx, "secrets", "active"), h.vbool(true));
    for (h.items_vec(spec.query)) |kv| {
        if (!resolves or among(placed("query", kv.k), own)) register_named(ctx, names, "query", kv.k, &.{kv.v});
    }
    register_query(ctx, spec.path, spec.params);
}

/// Registers what the query of a URL or a path carries under a scheme's name.
pub fn register_query(ctx: *Context, url: []const u8, params: Value) void {
    const names = credential_names(ctx, config_sets(ctx));
    for (path_query(url)) |kv| {
        const value = kv.v.string;
        if (std.mem.startsWith(u8, value, "{") and std.mem.endsWith(u8, value, "}")) {
            register_named(ctx, names, "query", kv.k, &.{h.getp(params, value[1 .. value.len - 1])});
        } else {
            register_named(ctx, names, "query", kv.k, &.{ kv.v, h.vstr(unescaped(value)) });
        }
    }
}

fn register_named(ctx: *Context, names: []const []const u8, where: []const u8, name: []const u8, values: []const Value) void {
    if (!among(placed(where, name), names)) return;
    for (values) |value| {
        if (!h.is_noval(value)) clean_add_util(ctx, h.wire_text(value));
    }
}

fn keyLessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

// JSON has no form for a number that is not finite, and its null stands for one.
fn cookie_text(val: Value) []const u8 {
    return h.esc_url(if (val == .float and !std.math.isFinite(val.float)) h.stringify(val) else h.wire_text(val));
}

// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
fn cookie_pair(wire: []const u8, val: Value) []const u8 {
    var pairs: std.ArrayList([]const u8) = .empty;
    switch (val) {
        .array => |items| {
            for (items.data.items) |item| {
                const text = cookie_text(item);
                const pair = std.fmt.allocPrint(h.A(), "{s}={s}", .{ wire, text }) catch continue;
                pairs.append(h.A(), pair) catch {};
            }
        },
        .object => {
            const keys = h.keysof_vec(val);
            std.mem.sort([]const u8, keys, {}, keyLessThan);
            for (keys) |key| {
                const text = cookie_text(h.getp(val, key));
                const pair = std.fmt.allocPrint(h.A(), "{s}={s}", .{ h.esc_url(key), text }) catch continue;
                pairs.append(h.A(), pair) catch {};
            }
        },
        else => {
            const text = cookie_text(val);
            const pair = std.fmt.allocPrint(h.A(), "{s}={s}", .{ wire, text }) catch return "";
            pairs.append(h.A(), pair) catch {};
        },
    }
    return std.mem.join(h.A(), "; ", pairs.items) catch "";
}

pub fn prepare_body_util(ctx: *Context) E!Value {
    const kind = h.get_str(h.getp(ctx.point, "body"), "kind") orelse "";
    var body = h.vnull();
    if (std.mem.eql(u8, ctx.op.input, "data")) {
        try binary.lift_sources(ctx);
        if (is_raw_request(ctx.point)) return lifted_raw_body(ctx);
        body = transform_request_util(ctx);
        if (std.mem.eql(u8, kind, "form") or std.mem.eql(u8, kind, "multipart")) {
            return encode_body(ctx, kind, body);
        }
    } else {
        const fields = h.getp(ctx.point, "fields");
        if (fields == .array and fields.array.data.items.len != 0) body = match_body(ctx, fields);
    }
    return if (std.mem.eql(u8, kind, "none")) undeclared_body(body) else body;
}

// The definition declares no body, so one goes out only where the call gives
// more than the operation's arguments.
fn undeclared_body(body: Value) Value {
    return if (h.is_empty(body)) h.vnull() else body;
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

// What a server calls an error's kind, less its separators, by the SDK's code.
const GRAPHQL_KINDS = [_]struct { code: []const u8, words: []const []const u8 }{
    .{ .code = "request_notfound", .words = &.{"NOTFOUND"} },
    .{ .code = "request_auth", .words = &.{ "AUTH", "FORBIDDEN", "ACCESSDENIED", "INSUFFICIENTSCOPES" } },
    .{ .code = "request_ratelimit", .words = &.{ "RATELIMIT", "TOOMANY", "THROTTLED" } },
    .{ .code = "request_invalid", .words = &.{ "BADUSERINPUT", "VALIDATION", "INVALID" } },
};

// The SDK's code for a GraphQL error. A server names its kind in
// `extensions.code`, in `extensions.type` or beside the message in `type`;
// the first of them that says one listed above decides.
pub fn graphql_error_code(gqlerr: Value) []const u8 {
    const ext = h.getp(gqlerr, "extensions");
    const kinds = [_]Value{ h.getp(ext, "code"), h.getp(ext, "type"), h.getp(gqlerr, "type") };
    for (kinds) |kind| {
        if (kind != .string) continue;
        const said = h.A().alloc(u8, kind.string.len) catch continue;
        var held: usize = 0;
        for (kind.string) |ch| {
            if (!std.ascii.isAlphanumeric(ch)) continue;
            said[held] = std.ascii.toUpper(ch);
            held += 1;
        }
        for (GRAPHQL_KINDS) |known| {
            for (known.words) |word| {
                if (null != std.mem.indexOf(u8, said[0..held], word)) return known.code;
            }
        }
    }

    return "request_graphql";
}

// Build the request body for a GraphQL point.
//
// Variables come from the op's own arguments: a named variable binds to the
// like-named argument (`from`), and the input-object variable (empty `from`)
// takes the rest of the request data — which is what makes a generated
// create/update call look exactly like its REST equivalent.
// Whether another variable of the document takes this name of the call.
fn graphql_taken(varlist: Value, key: []const u8) bool {
    for (varlist.array.data.items) |spec| {
        switch (h.getp(spec, "from")) {
            .string => |s| if (std.mem.eql(u8, s, key)) return true,
            else => {},
        }
    }
    return false;
}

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
                // The input object IS the request body, less the action
                // selector, an SDK-side point discriminator, and each name
                // another variable takes.
                const body = h.omap();
                var it = reqsrc.object.iterator();
                while (it.next()) |kv| {
                    const key = kv.key_ptr.*;
                    if (!std.mem.eql(u8, key, "$action") and !graphql_taken(varlist, key)) {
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
// credential names the options its set takes that the client has not set and
// the feature it needed that is off, or says auth is switched off. No mark,
// no hint.
fn credential_hint(ctx: *Context, status: i64) []const u8 {
    const mark = ctx.out_val("credential");
    const needs = h.getp(mark, "needs");
    const count: usize = if (needs == .array) needs.array.data.items.len else 0;
    const sent = h.getp(mark, "sent");
    if ((status != 401 and status != 403) or !(sent == .bool and !sent.bool) or count == 0) return "";
    const off = h.getp(mark, "off");
    if (off == .bool and off.bool) return ": auth is switched off for this client";
    const unset = h.getp(mark, "unset");
    var names: std.ArrayList([]const u8) = .empty;
    if (unset == .array) {
        for (unset.array.data.items) |name| names.append(h.A(), h.stringify(name)) catch {};
    }
    const many = 1 < names.items.len;
    const named: []const u8 = if (2 < names.items.len)
        fmt("{s} and {s}", .{ std.mem.join(h.A(), ", ", names.items[0 .. names.items.len - 1]) catch "", names.items[names.items.len - 1] })
    else
        std.mem.join(h.A(), " and ", names.items) catch "";
    var missing: std.ArrayList([]const u8) = .empty;
    if (0 < names.items.len) {
        missing.append(h.A(), fmt("the {s} {s} not set", .{ named, if (many) "options are" else "option is" })) catch {};
    }
    const feature = h.getp(mark, "feature");
    if (feature == .string) missing.append(h.A(), fmt("the {s} feature is not active", .{feature.string})) catch {};
    if (0 == missing.items.len) return "";
    return fmt(": {s}", .{std.mem.join(h.A(), if (many) ", and " else " and ", missing.items) catch ""});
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
            if (res.err == null and (resp.stream == .function or !h.is_noval(body)) and
                is_event_answer(ctx, res.status, resp.headers))
            {
                read_events(ctx, resp, res) catch {
                    res.err = ctx.take_err();
                };
                return result;
            }
            if (json == .function and (!h.is_noval(body) or resp.json_only)) {
                res.body = h.call_json(json);
            } else if (res.err != null and resp.cancel == .function) {
                _ = h.call_vfn(resp.cancel, h.vnull());
                resp.cancel = h.vnull();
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

// An event stream where the model gives JSON. A list keeps its error: a
// stream is no list of records.
fn is_event_answer(ctx: *Context, status: i64, headers: Value) bool {
    const kind = h.get_str(h.getp(ctx.point, "response"), "kind") orelse "";
    return !std.mem.eql(u8, ctx.op.name, "list") and !std.mem.eql(u8, kind, "raw") and
        is_event_stream(status, headers);
}

// An event stream's text as the record. JSON sent under this type is read as
// JSON. A stream is read once, so its text comes first.
fn read_events(ctx: *Context, response: *Response, result: *SdkResult) E!void {
    if (response.stream != .function) {
        const given = h.call_json(response.json);
        if (!h.is_noval(given)) {
            result.body = given;
            if (response.body == .string) result.text = response.body;
            return;
        }
    }
    const text = try read_text(ctx, response);
    const parsed: Value = if (response.stream == .function)
        jsonparse.json_parse(jsonparse.json_text(text.string)) catch h.vnull()
    else
        h.vnull();
    result.body = if (h.is_noval(parsed)) text_record(text) else parsed;
    result.text = text;
}

// Whether the record is an event stream's text, which no response transform reads.
fn is_event_record(ctx: *Context, result: *SdkResult) bool {
    const response = ctx.response orelse return false;
    return h.get_str(result.body, RAW_BODY) != null and is_event_answer(ctx, result.status, response.headers);
}

// The whole body as text, within the bound.
pub fn read_text(ctx: *Context, response: *Response) E!Value {
    return h.vstr(try read_bounded(ctx, response, binary.max_buffer(ctx), "response_too_large", false));
}

pub fn text_record(text: Value) Value {
    return h.jo(&.{.{ RAW_BODY, text }});
}

// Tells the transport that the rest of the body is not read.
pub fn release_body(response: *Response) void {
    if (response.cancel == .function) _ = h.call_vfn(response.cancel, h.vnull());
}

fn body_too_large(ctx: *Context, code: []const u8, max: usize, declared: ?usize) E {
    const at = option.path("limit.buffer");
    const msg = if (declared) |n|
        std.fmt.allocPrint(h.A(), "response: body of {d} bytes exceeds {s} ({d} bytes)", .{ n, at, max })
    else
        std.fmt.allocPrint(h.A(), "response: body is longer than {s} ({d} bytes)", .{ at, max });
    return ctx.fail(code, msg catch "response: body exceeds its limit");
}

// A body that stopped before its end.
fn read_failed(ctx: *Context, response: *Response) E {
    if (ctx.ctrl.cancelled()) return ctx.fail("request_aborted", "request aborted");
    const ctype = body_header(response.headers, "content-type");
    return ctx.fail("response_body_read", std.fmt.allocPrint(
        h.A(),
        "response: body could not be read (HTTP {d}, content-type {s})",
        .{ response.status, if (0 == ctype.len) "none" else ctype },
    ) catch "response: body could not be read");
}

// A body in chunks, as one slice: each chunk's bytes, in order.
fn joined_chunks(chunks: []const Value) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (chunks) |chunk| {
        out.appendSlice(h.A(), if (chunk == .string) chunk.string else h.stringify(chunk)) catch {};
    }
    return out.toOwnedSlice(h.A()) catch "";
}

// The whole body, refused past the bound: by its declared length before a
// byte is taken, else by the count. A file is also held to its declared
// length, and a read that fails is a truncated transfer.
pub fn read_bounded(ctx: *Context, response: *Response, max: usize, code: []const u8, file: bool) E![]const u8 {
    const stated: ?u64 = switch (transfer_mod.headerInteger(response.headers, "content-length")) {
        .unfit => {
            release_body(response);
            return body_too_large(ctx, code, max, null);
        },
        .value => |n| n,
        .absent => null,
    };
    if (stated) |n| {
        if (max < n) {
            release_body(response);
            return body_too_large(ctx, code, max, @intCast(@min(n, std.math.maxInt(usize))));
        }
    }
    // A body handed over as a stream is read no further than the bound.
    const body: []const u8 = if (response.stream == .function) blk: {
        var out: std.ArrayList(u8) = .empty;
        while (out.items.len <= max) {
            const chunk = h.call_vfn(response.stream, h.vnull());
            if (chunk != .string) {
                const lapse: ?*err.ProjectNameError = if (ctx.transfer()) |t| t.lapse else null;
                release_body(response);
                if (file) return ctx.fail_err(transfer_mod.bodyFailure(lapse, out.items.len, stated));
                if (lapse) |l| return ctx.fail_err(l);
                return read_failed(ctx, response);
            }
            if (0 == chunk.string.len) break;
            out.appendSlice(h.A(), chunk.string) catch {};
            if (file) {
                if (transfer_mod.lengthFailure(out.items.len, stated, false)) |e| return ctx.fail_err(e);
            }
        }
        break :blk out.items;
    } else switch (response.body) {
        .null => "",
        .string => |s| s,
        .array => |chunks| joined_chunks(chunks.data.items),
        else => |v| h.stringify(v),
    };
    if (max < body.len) {
        release_body(response);
        return body_too_large(ctx, code, max, null);
    }
    if (file) {
        if (transfer_mod.lengthFailure(body.len, stated, true)) |e| return ctx.fail_err(e);
    }
    return body;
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

// Whether an answer has a body to read. A null one is no content; one left
// out is read by the answer's json, unless its status or its length says none.
pub fn has_body(res: Value) bool {
    if (res == .object) {
        if (res.object.get("body")) |body| return !h.is_noval(body);
    }
    const status = h.to_int(h.getp(res, "status"));
    return status != 204 and status != 304 and
        !std.mem.eql(u8, body_header(h.getp(res, "headers"), "content-length"), "0");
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
// prepare_query_util sends it, and a `path` one in the URL, so the body is
// built from the request data without it, unless the point marks it as a field
// the body keeps.
fn routed_arg_names(ctx: *Context) [][]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "header", "cookie", "query", "path" }) |kind| {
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

    if (form_path(reqform)) |path| {
        // A copy, since a step or a hook may write into the body.
        return strip_action(h.clone(path_value(h.jo(&.{.{ "reqdata", reqdata }}), path)));
    }

    const fields = body_fields(reqform);
    const store = h.jo(&.{.{ "reqdata", canonical_data(reqdata, fields) }});
    // transform now reports collected injection errors beside the value; .out
    // is what it used to return on its own, errors or not.
    const tres = vs.transform(h.A(), store, reqform) catch return strip_action(reqdata);
    return strip_action(pass_through(point, reqdata, tres.out, fields));
}

// The path of a transform that is one plain path: it reads a value and shapes
// none, so its reader takes the value as it stands.
fn form_path(form: Value) ?[]const u8 {
    if (form != .string) return null;
    const ref = form.string;
    if (ref.len < 3 or ref[0] != '`' or ref[ref.len - 1] != '`') return null;
    const path = ref[1 .. ref.len - 1];
    var before: u8 = '.';
    for (path) |c| {
        if (c == '`' or c == '$' or (c == '.' and before == '.')) return null;
        before = c;
    }
    return if (before == '.') null else path;
}

fn path_value(store: Value, path: []const u8) Value {
    return vs.getpath(h.A(), h.vstr(path), h.jo(&.{.{ "$TOP", store }})) catch h.vnull();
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

    if (is_event_record(ctx, res)) {
        res.resdata = res.body;
        return res.body;
    }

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

    const resdata = if (form_path(resform)) |path|
        path_value(store, path)
    else
        (vs.transform(h.A(), store, resform) catch return h.vnull()).out;
    res.resdata = resdata;
    return resdata;
}

// ============================================================================
// fetcher (default transport)
// ============================================================================

fn defaultFetcherCall(_: *anyopaque, opctx: *Context, url: []const u8, fetchdef: Value) E!Value {
    return fetcher_util(opctx, url, fetchdef);
}

pub fn fetcher_util(ctx: *Context, fullurl: []const u8, given: Value) E!Value {
    const fetchdef = try origin_mod.bare_checked(ctx, fullurl, given);
    const client = ctx.client orelse return ctx.fail("fetch_no_client", "Expected context client.");

    const mode = client.mode;
    if (!std.mem.eql(u8, mode, "live")) {
        return ctx.fail("fetch_mode_block", fmt("Request blocked by mode: \"{s}\" (URL was: \"{s}\")", .{ mode, fullurl }));
    }

    if (h.veq(option.feature_option(ctx, "test", "active"), h.vbool(true))) {
        return ctx.fail("fetch_test_block", fmt("Request blocked as test feature is active (URL was: \"{s}\")", .{fullurl}));
    }

    const sys_fetch = option.option(ctx, option.entry("system.fetch"));

    if (h.is_noval(sys_fetch)) {
        return default_http_fetch(ctx, fullurl, fetchdef);
    }

    if (sys_fetch == .function) {
        if (!transfer_mod.governed(ctx)) return sendOnce(ctx, sys_fetch, fullurl, fetchdef);
        return suppliedHops(ctx, sys_fetch, fullurl, fetchdef);
    }

    return ctx.fail("fetch_invalid", fmt("{s} is not a valid function", .{option.path("system.fetch")}));
}

// A request that states no bytes is whole with its headers, so what its body
// gives is read before they go.
fn checkEmpty(ctx: *Context, def: Value) E!void {
    const body = h.getp(def, "body");
    const length = h.get_str(h.getp(def, "headers"), "content-length") orelse return;
    if (body != .function or !std.mem.eql(u8, "0", length)) return;
    _ = h.call_vfn(body, h.vnull());
    if (ctx.plan) |plan| {
        if (plan.failure) |failed| return ctx.fail_err(failed);
    }
}

fn sendOnce(ctx: *Context, fetch: Value, url: []const u8, def: Value) E!Value {
    // Every attempt and every hop: a file can have grown since the last one.
    try checkEmpty(ctx, def);
    const out = if (ctx.transfer()) |t| transfer_mod.timedFetch(ctx, t, fetch, url, def) else h.call_vfn(fetch, h.ja(&.{ h.vstr(url), def }));
    if (h.get_str(out, "__lapse__") != null) {
        return ctx.fail_err(ctx.transfer().?.lapse.?);
    }
    if (h.get_str(out, "__err__")) |msg| {
        return ctx.fail("fetch_system", msg);
    }
    return out;
}

// A credential crosses origins only between two of the API's own.
fn leaves_api(ctx: *Context, url: []const u8, next: []const u8) bool {
    return !(origin_mod.api_origin(ctx, url, h.vnull()) and origin_mod.api_origin(ctx, next, h.vnull()));
}

// An answer after a hop names the URL that gave it, where the fetch did not.
fn answered(out: Value, url: []const u8) Value {
    const from = h.get_str(out, "url") orelse "";
    if (out != .object or 0 < from.len) return out;
    const named = map_copy(out);
    h.setp(named, "url", h.vstr(url));
    return named;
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
            .replayable = if (ctx.plan) |p| p.replayable() else h.getp(def, "body") != .function or h.getp(def, "reopen") == .function,
            .redirected = h.get_bool(out, "redirected") orelse false,
            .final_url = h.get_str(out, "url") orelse "",
        };
        switch (transfer_mod.nextHop(ctx, ask)) {
            .answer => return if (0 == hops) out else answered(out, url),
            .refuse => |why| {
                transfer_mod.cancelBody(out);
                return ctx.fail_err(transfer_mod.redirectRefused(status, why));
            },
            .follow => |f| {
                transfer_mod.cancelBody(out);
                const leaves = f.cross and leaves_api(ctx, url, f.next);
                const headers = h.omap();
                const given = h.getp(def, "headers");
                if (given == .object) {
                    var it = given.object.iterator();
                    while (it.next()) |kv| {
                        const name = kv.key_ptr.*;
                        const drop = (f.toget and std.ascii.startsWithIgnoreCase(name, "content-")) or
                            (leaves and transfer_mod.isCredential(ctx, name, header_text(name, kv.value_ptr.*)));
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
                // while the chain stays on the API's origins; once it has left
                // them, no hop is signed, and a bare request never is.
                left = left or leaves;
                const signer: ?types.Fetcher = if (origin_mod.is_bare(def)) null else if (ctx.client) |client| client.hopSigner else null;
                if (!left and signer != null) def = try signer.?.invoke(ctx, url, def);
                hops += 1;
            },
        }
    }
}

/// The one way to send a request to another origin: bare, with the headers
/// given and nothing of the client's. A credential among them is the link's
/// own, sent as stated and masked for its call. A body that streams is a
/// function, as make_fetch_def gives one, beside a `reopen` where it has one.
pub fn bare_request(ctx: *Context, url: []const u8, given: Value) E!Value {
    const headers = h.omap();
    for (h.items_vec(h.getp(given, "headers"))) |kv| {
        const text = if (h.is_noval(kv.v)) "null" else header_text(kv.k, kv.v);
        if (transfer_mod.isCredential(ctx, kv.k, text)) add_stated(ctx, text);
        h.setp(headers, fold(kv.k), h.vstr(text));
    }
    const method = h.get_str(given, "method") orelse "";
    const fetchdef = h.jo(&.{
        .{ "method", h.vstr(std.ascii.allocUpperString(h.A(), if (0 < method.len) method else "GET") catch method) },
        .{ "headers", headers },
        .{ "credentials", h.vstr("omit") },
    });
    for ([_][]const u8{ "body", "reopen", "signal" }) |key| {
        const value = h.getp(given, key);
        if (!h.is_noval(value)) h.setp(fetchdef, key, value);
    }
    const record = origin_mod.mark_bare(url, fetchdef);
    var calls: std.ArrayList(*const origin_mod.BareRecord) = .empty;
    calls.appendSlice(h.A(), origin_mod.bare_calls(ctx)) catch {};
    calls.append(h.A(), record) catch {};
    ctx.out_set("bare", .{ .bare = calls.items });
    // The operation's own streamed body is no part of it.
    const plan = ctx.plan;
    ctx.plan = null;
    defer {
        ctx.plan = plan;
        var left: std.ArrayList(*const origin_mod.BareRecord) = .empty;
        for (origin_mod.bare_calls(ctx)) |one| {
            if (one != record) left.append(h.A(), one) catch {};
        }
        ctx.out_set("bare", .{ .bare = left.items });
    }
    return ctx.util().fetch(ctx, url, fetchdef);
}

// The whole value, and the token after a scheme word.
fn add_stated(ctx: *Context, value: []const u8) void {
    clean_add_call_util(ctx, value);
    const text = std.mem.trim(u8, value, &std.ascii.whitespace);
    const end = std.mem.indexOfAny(u8, text, &std.ascii.whitespace) orelse return;
    const token = std.mem.trimStart(u8, text[end..], &std.ascii.whitespace);
    if (!std.ascii.isAlphabetic(text[0]) or null != std.mem.indexOfAny(u8, token, &std.ascii.whitespace)) return;
    for (text[0..end]) |c| {
        if (!std.ascii.isAlphanumeric(c) and null == std.mem.indexOfScalar(u8, "_.+-", c)) return;
    }
    clean_add_call_util(ctx, token);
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
