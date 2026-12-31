// ProjectName SDK utility: origin

const std = @import("std");
const h = @import("../core/helpers.zig");
const err = @import("../core/error.zig");
const ctxmod = @import("../core/context.zig");
const types = @import("../core/types.zig");
const transfer = @import("../core/transfer.zig");
const utility = @import("../core/utility.zig");
const option = @import("option.zig");

const Value = h.Value;
const Context = ctxmod.Context;
const Fetcher = types.Fetcher;
const E = err.E;

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}

fn lower(text: []const u8) []const u8 {
    return std.ascii.allocLowerString(h.A(), text) catch text;
}

fn list(v: Value) []const Value {
    return if (v == .array) v.array.data.items else &.{};
}

fn own(map: Value, name: []const u8) ?[]const u8 {
    const text = h.get_str(map, name) orelse return null;
    return if (0 < text.len) text else null;
}

/// An http or https URL's origin: empty for any other text, and for a host or
/// port that a caller's transport could read another way.
pub fn origin_of(url: []const u8) []const u8 {
    const named = scheme_len(url);
    if (!std.mem.startsWith(u8, url[named..], "//")) return "";
    const scheme = lower(url[0..named]);
    const port: u16 = if (std.mem.eql(u8, scheme, "http:")) 80 else if (std.mem.eql(u8, scheme, "https:")) 443 else return "";

    const rest = url[named + 2 ..];
    const authority = rest[0 .. std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len];
    for (authority) |c| {
        if (c <= ' ' or c == '\\' or c == 0x7f) return "";
    }
    const at = if (std.mem.indexOfScalar(u8, authority, '@')) |i| i + 1 else 0;
    const host = host_of(authority[at..]) orelse return "";
    const given = port_of(authority[at + host.len ..], port) orelse return "";
    return if (port == given) fmt("{s}//{s}", .{ scheme, lower(host) }) else fmt("{s}//{s}:{d}", .{ scheme, lower(host), given });
}

fn host_of(text: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, text, "[")) {
        const end = std.mem.indexOfScalar(u8, text, ']') orelse return null;
        for (text[1..end]) |c| {
            if (!std.ascii.isHex(c) and c != ':' and c != '.') return null;
        }
        return if (null != std.mem.indexOfScalar(u8, text[0..end], ':')) text[0 .. end + 1] else null;
    }
    const host = text[0 .. std.mem.indexOfScalar(u8, text, ':') orelse text.len];
    for (host) |c| {
        if (c < 0x80 and !std.ascii.isAlphanumeric(c) and null == std.mem.indexOfScalar(u8, "._~-", c)) return null;
    }
    return if (0 < host.len) host else null;
}

fn port_of(text: []const u8, default: u16) ?u16 {
    if (0 == text.len or std.mem.eql(u8, text, ":")) return default;
    if (text[0] != ':') return null;
    for (text[1..]) |c| {
        if (!std.ascii.isDigit(c)) return null;
    }
    return std.fmt.parseInt(u16, text[1..], 10) catch null;
}

/// The origins a link declares for itself; the model's `bn.link.origins`.
pub fn link_origins(link: Value) []const Value {
    return list(h.getp(link, "origins"));
}

// Where the variable that opens a text ends: `{name}`, with no brace in it.
fn variable_end(text: []const u8) ?usize {
    if (!std.mem.startsWith(u8, text, "{")) return null;
    const close = std.mem.indexOfAnyPos(u8, text, 1, "{}") orelse return null;
    return if (1 < close and '}' == text[close]) close + 1 else null;
}

// The length of the scheme a URL opens with, its colon included.
pub fn scheme_len(url: []const u8) usize {
    if (0 == url.len or !std.ascii.isAlphabetic(url[0])) return 0;
    for (url, 0..) |c, at| {
        if (':' == c) return at + 1;
        if (!std.ascii.isAlphanumeric(c) and null == std.mem.indexOfScalar(u8, "+.-", c)) return 0;
    }
    return 0;
}

pub const ServerUrl = struct { url: []const u8, missing: []const []const u8 };

/// A point's server as the client reaches it: each variable at the caller's
/// value by its name, else its default, else, in test mode, a stand-in.
pub fn server_url(ctx: *Context, server: Value) ServerUrl {
    const given = h.getp(option.held(ctx, &option.DERIVED.server), "variable");
    const testmode = h.veq(option.held(ctx, &option.DERIVED.testmode), h.vbool(true));
    const variables = h.getp(server, "variables");
    const declared = own(server, "template") orelse own(server, "url") orelse "";
    var missing: std.ArrayList([]const u8) = .empty;
    var out: std.ArrayList(u8) = .empty;
    var at: usize = 0;
    while (at < declared.len) {
        const end = at + (variable_end(declared[at..]) orelse {
            out.append(h.A(), declared[at]) catch {};
            at += 1;
            continue;
        });
        const name = declared[at + 1 .. end - 1];
        const value = own(given, name) orelse own(variables, name) orelse unset: {
            if (testmode) break :unset fmt("test-{s}", .{name});
            missing.append(h.A(), name) catch {};
            break :unset declared[at..end];
        };
        out.appendSlice(h.A(), value) catch {};
        at = end;
    }
    var url: []const u8 = out.items;
    if (0 < missing.items.len) return .{ .url = url, .missing = missing.items };

    // A variable that opens the URL stands for its origin, as apidef reads it.
    const opened = if (variable_end(declared)) |end|
        end == declared.len or null != std.mem.indexOfScalar(u8, "/?#", declared[end])
    else
        false;
    if (opened and !std.mem.startsWith(u8, url[scheme_len(url)..], "//") and !std.mem.startsWith(u8, url, "/")) {
        url = fmt("https://{s}", .{url});
    }
    const base = option.held(ctx, option.entry("base"));
    if (0 < url.len and 0 == scheme_len(url) and base == .string and 0 < base.string.len) {
        url = transfer.joinUrl(base.string, url) orelse url;
    }
    return .{ .url = url, .missing = missing.items };
}

fn names(declared: []const u8, origin: []const u8) bool {
    return null == std.mem.indexOfAny(u8, declared, "{}") and std.mem.eql(u8, origin, origin_of(declared));
}

/// The API's origins: the client's base, a server the point declares, an
/// origin the link declares, and, without a base, a direct() call's URL. A
/// server with a variable left names none.
pub fn api_origin(ctx: *Context, url: []const u8, link: Value) bool {
    const origin = origin_of(url);
    if (0 == origin.len) return false;
    const base = option.held(ctx, option.entry("base"));
    const without = base != .string or 0 == base.string.len;
    const first = if (without) h.get_str(ctx.out_val("direct"), "path") orelse "" else base.string;
    if (names(first, origin)) return true;
    for (list(h.getp(ctx.point, "servers"))) |server| {
        const filled = server_url(ctx, server);
        if (0 == filled.missing.len and names(filled.url, origin)) return true;
    }
    for (link_origins(link)) |one| {
        if (one == .string and names(one.string, origin)) return true;
    }
    return false;
}

pub const BareHeader = struct { name: []const u8, value: []const u8 };

/// What a bare request was built with. Nothing changes it: a wrapper reads a copy.
pub const BareRecord = struct {
    url: []const u8,
    method: []const u8,
    headers: []const BareHeader,

    fn header_map(self: *const BareRecord) Value {
        const out = h.omap();
        for (self.headers) |one| h.setp(out, one.name, h.vstr(one.value));
        return out;
    }

    fn read(ptr: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *const BareRecord = @ptrCast(@alignCast(ptr));
        return h.jo(&.{
            .{ "url", h.vstr(self.url) },
            .{ "method", h.vstr(self.method) },
            .{ "headers", self.header_map() },
        });
    }
};

fn record_of(url: []const u8, method: []const u8, headers: Value) *const BareRecord {
    const record = h.A().create(BareRecord) catch unreachable;
    record.* = .{
        .url = h.A().dupe(u8, url) catch url,
        .method = method,
        .headers = header_record(headers) orelse &.{},
    };
    return record;
}

// A definition carries the record behind a function, the one value of the
// closed union that a wrapper cannot write into.
fn carry(fetchdef: Value, record: *const BareRecord) void {
    h.setp(fetchdef, "bare", h.callable(@ptrCast(@constCast(record)), BareRecord.read));
}

/// A bare request's `bare` key holds its URL, method and headers as built, and
/// bare_request records the same on its call, so a wrapper that rebuilds the
/// definition does not lose it. No wrapper signs it or adds to it, and it is
/// refused unless all three still read as built.
pub fn mark_bare(url: []const u8, fetchdef: Value) *const BareRecord {
    const record = record_of(url, method_of(fetchdef), h.getp(fetchdef, "headers"));
    carry(fetchdef, record);
    return record;
}

pub fn is_bare(fetchdef: Value) bool {
    return h.getp(fetchdef, "bare") == .function;
}

/// The record of a bare request: its definition's, else its call's for the URL.
/// While a call has one on its way, a request to neither its URL nor one of the
/// API's origins is that request with its URL changed.
pub fn bare_of(ctx: *Context, url: []const u8, fetchdef: Value) ?*const BareRecord {
    if (is_bare(fetchdef)) {
        const record = h.call_vfn(h.getp(fetchdef, "bare"), h.vnull());
        return record_of(h.get_str(record, "url") orelse "", method_of(record), h.getp(record, "headers"));
    }
    const calls = bare_calls(ctx);
    for (calls) |record| {
        if (std.mem.eql(u8, url, record.url)) return record;
    }
    return if (0 == calls.len or api_origin(ctx, url, h.vnull())) null else calls[calls.len - 1];
}

pub fn bare_calls(ctx: *Context) []const *const BareRecord {
    const held = ctx.out_get("bare") orelse return &.{};
    return if (held == .bare) held.bare else &.{};
}

fn method_of(fetchdef: Value) []const u8 {
    const method = own(fetchdef, "method") orelse "GET";
    return std.ascii.allocUpperString(h.A(), method) catch method;
}

// As the transport reads headers: a map alone, a null one left unsent, any
// other as the text that goes out, and each spelling of a name as its own line.
fn header_record(headers: Value) ?[]const BareHeader {
    if (headers != .object and headers != .null) return null;
    var out: std.ArrayList(BareHeader) = .empty;
    for (h.items_vec(headers)) |kv| {
        if (h.is_noval(kv.v)) continue;
        const name = lower(kv.k);
        const text = std.mem.trim(u8, utility.header_text(name, kv.v), &std.ascii.whitespace);
        for (out.items) |*sent| {
            if (!std.mem.eql(u8, name, sent.name)) continue;
            sent.value = fmt("{s}, {s}", .{ sent.value, text });
            break;
        } else out.append(h.A(), .{ .name = name, .value = text }) catch {};
    }
    return out.items;
}

fn holds(headers: []const BareHeader, one: BareHeader) bool {
    for (headers) |sent| {
        if (std.mem.eql(u8, one.name, sent.name)) return std.mem.eql(u8, one.value, sent.value);
    }
    return false;
}

fn name_before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

pub fn bare_refusal(ctx: *Context, url: []const u8, fetchdef: Value, built: *const BareRecord) ?*err.ProjectNameError {
    const code = "binary_link_refused";
    const changed: ?[]const u8 = if (!std.mem.eql(u8, url, built.url)) "URL" else if (!std.mem.eql(u8, method_of(fetchdef), built.method)) "method" else null;
    if (changed) |what| {
        return ctx.make_error(code, fmt("a request to another origin had its {s} changed after it was built", .{what}));
    }
    const now = header_record(h.getp(fetchdef, "headers")) orelse
        return ctx.make_error(code, "a request to another origin carries headers that cannot be read");
    var differ: std.ArrayList([]const u8) = .empty;
    for ([_][2][]const BareHeader{ .{ built.headers, now }, .{ now, built.headers } }) |pair| {
        for (pair[0]) |one| {
            if (!holds(pair[1], one) and !utility.among(one.name, differ.items)) differ.append(h.A(), one.name) catch {};
        }
    }
    if (0 == differ.items.len) return null;
    std.mem.sort([]const u8, differ.items, {}, name_before);
    return ctx.make_error(code, fmt("a request to another origin had its headers changed after it was built: {s}", .{std.mem.join(h.A(), ", ", differ.items) catch ""}));
}

/// A bare request as sent, with its own headers and none of a caller's
/// transport's credentials, else refused; any other request as it is.
pub fn bare_checked(ctx: *Context, url: []const u8, fetchdef: Value) E!Value {
    const bare = bare_of(ctx, url, fetchdef) orelse return fetchdef;
    if (bare_refusal(ctx, url, fetchdef, bare)) |refused| return ctx.fail_err(refused);
    const sent = h.omap();
    for (h.items_vec(fetchdef)) |kv| h.setp(sent, kv.k, kv.v);
    h.setp(sent, "headers", bare.header_map());
    h.setp(sent, "credentials", h.vstr("omit"));
    carry(sent, bare);
    return sent;
}

/// The check in front of the transport the client installed: its own, or the
/// test feature's mock.
pub fn bare_guard(inner: Fetcher) Fetcher {
    const held = h.A().create(Fetcher) catch unreachable;
    held.* = inner;
    return .{ .ctx = @ptrCast(held), .call = guarded };
}

fn guarded(ptr: *anyopaque, ctx: *Context, url: []const u8, fetchdef: Value) E!Value {
    const inner: *const Fetcher = @ptrCast(@alignCast(ptr));
    return inner.invoke(ctx, url, try bare_checked(ctx, url, fetchdef));
}
