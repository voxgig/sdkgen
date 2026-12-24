
import {
  Content,
  File,
  cmp,
  fact,
} from '@voxgig/sdkgen'


import {
  KIT,
} from '@voxgig/apidef'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  const active = !authFact.suppressed
  const where = authFact.in
  const basic = (authFact.basic && 'header' === authFact.in) ||
    fact(model.main[KIT], 'schemes').some((s: any) => 'basic' === s.kind && 'header' === s.in)

  File({ name: 'prepare_auth.' + target.ext }, () => {
    Content(render({ active, where, basic }))
  })
})


type AuthSpec = {
  active: boolean
  where: string
  basic: boolean
}


const HEAD = `// prepare_auth — GENERATED from the model (src/cmp/zig/PrepareAuth_zig.ts),
// not copied from tm/zig, because an SDK whose authentication the project
// switched off sends no credential and carries none of the placing code.
//
// Each scheme of the client's set is placed as its own entry says: a header,
// the query or the cookie, under its declared name. A set of one scheme takes
// the client's auth.name and auth.prefix options, beneath which make_options
// sets the scheme's own.
//
// This function used to live in core/utility.zig. It is re-exported from
// there (\`pub const prepare_auth_util = @import("prepare_auth.zig")...\`), so
// Utility.prepare_auth, make_spec_util and sdk.utilmod.prepare_auth_util all
// still reach the same symbol.
`


function render(spec: AuthSpec): string {
  return spec.active ? renderActive(spec) : renderInactive()
}


function renderInactive(): string {
  return HEAD + `//
// THIS SDK SENDS NO CREDENTIAL: it is configured with authentication off.
// The function stays in the pipeline because make_spec calls
// it unconditionally.

const h = @import("helpers.zig");
const ctxmod = @import("context.zig");
const spec_mod = @import("spec.zig");

const Context = ctxmod.Context;
const Spec = spec_mod.Spec;
const E = h.E;
` + facts('header', false, false) + `
pub fn prepare_auth_util(ctx: *Context) E!*Spec {
    const spec = ctx.spec orelse return ctx.fail("auth_no_spec", "Expected context spec property to be defined.");
    return spec;
}
`
}


// The secrets feature resolves at the transport, after this step, and places
// what it resolved there, so a credential here is the option's alone.
function renderActive(spec: AuthSpec): string {
  return HEAD + `
const std = @import("std");
const h = @import("helpers.zig");
const ctxmod = @import("context.zig");
const spec_mod = @import("spec.zig");
const option = @import("../utility/option.zig");

const Value = h.Value;
const Context = ctxmod.Context;
const Spec = spec_mod.Spec;
const E = h.E;

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}
` + facts(spec.where, spec.basic, true) + `
const COOKIE_HEADER = "cookie";

/// Where a scheme sends its credential, and under what name.
pub const Placement = struct {
    where: []const u8,
    declared: []const u8,
    name: []const u8,
    prefix: []const u8,
};

const At = struct { where: []const u8, name: []const u8 };

fn among(name: []const u8, list: []const []const u8) bool {
    for (list) |n| {
        if (std.mem.eql(u8, n, name)) return true;
    }
    return false;
}

/// The schemes of a set, none where it has no list.
pub fn schemes_of(set: Value) []const Value {
    const list = h.getp(set, "scheme");
    return if (list == .array) list.array.data.items else &.{};
}

fn fold(where: []const u8, name: []const u8) []const u8 {
    if (!std.mem.eql(u8, where, "header")) return name;
    return std.ascii.allocLowerString(h.A(), name) catch name;
}

fn auth_off(ctx: *Context) bool {
    const active = option.held(ctx, option.entry("auth.active"));
    return active == .bool and !active.bool;
}

/// Where a scheme sends its credential, and under what name. A set of one
/// scheme takes the client's auth.name and auth.prefix options.
pub fn placement(ctx: *Context, scheme: Value, lone: bool) Placement {
    const auth = h.getp(scheme, "auth");
    const in = h.get_str(auth, "in") orelse "";
    const where: []const u8 = if (0 == in.len) "header" else in;
    const declared = fold(where, h.get_str(auth, "name") orelse "");
    var name = declared;
    var prefix: []const u8 = h.get_str(auth, "prefix") orelse "";
    if (lone) {
        const asked = option.held(ctx, option.entry("auth.name"));
        if (asked == .string and 0 < asked.string.len) name = fold(where, asked.string);
        prefix = switch (option.held(ctx, option.entry("auth.prefix"))) {
            .string => |s| s,
            else => "",
        };
    }
    return .{ .where = where, .declared = declared, .name = name, .prefix = prefix };
}

// The names a scheme's credential may sit under: the declared one and the
// client's own; a signature's header, which the hmac feature writes.
fn names(ctx: *Context, scheme: Value, lone: bool) []const At {
    if (std.mem.eql(u8, h.get_str(scheme, "kind") orelse "", "hmac")) {
        const name = h.get_str(h.getp(scheme, "hmac"), "header") orelse "";
        if (0 == name.len) return &.{};
        return h.A().dupe(At, &.{.{ .where = "header", .name = fold("header", name) }}) catch &.{};
    }
    const at = placement(ctx, scheme, lone);
    return h.A().dupe(At, &.{
        .{ .where = at.where, .name = at.declared },
        .{ .where = at.where, .name = at.name },
    }) catch &.{};
}

/// Sets the credential under a name in a spec, or with none removes it.
pub fn place(spec: *Spec, where: []const u8, name: []const u8, value: ?[]const u8) void {
    if (std.mem.eql(u8, where, "query")) {
        if (value) |v| h.setp(spec.query, name, h.vstr(v)) else h.del_prop(spec.query, h.vstr(name));
        return;
    }
    // A cookie has no header of its own: its pair sits in the cookie header.
    if (std.mem.eql(u8, where, "cookie")) {
        var kept: std.ArrayList([]const u8) = .empty;
        kept.appendSlice(h.A(), h.cookie_keep(h.get_str(spec.headers, COOKIE_HEADER) orelse "", &[_][]const u8{name})) catch {};
        if (value) |v| kept.append(h.A(), fmt("{s}={s}", .{ name, v })) catch {};
        if (0 == kept.items.len) {
            h.del_prop(spec.headers, h.vstr(COOKIE_HEADER));
        } else {
            h.setp(spec.headers, COOKIE_HEADER, h.vstr(std.mem.join(h.A(), "; ", kept.items) catch ""));
        }
        return;
    }
    if (value) |v| h.setp(spec.headers, name, h.vstr(v)) else h.del_prop(spec.headers, h.vstr(name));
}

fn text(v: Value) []const u8 {
    return if (v == .string) v.string else "";
}
${spec.basic ? `
// Standard base64, arena-allocated - the encoding peer of sekreto's unbase64.
fn base64_std(plain: []const u8) []const u8 {
    const enc = std.base64.standard.Encoder;
    const buf = h.A().alloc(u8, enc.calcSize(plain.len)) catch return "";
    return enc.encode(buf, plain);
}
` : ''}
// What a scheme sends, from the options its slots bind.
fn credential(ctx: *Context, scheme: Value) []const u8 {${spec.basic ? `
    // HTTP Basic joins the user and the password, base64-encoded. The password
    // may be empty (RFC 7617): Lob, for one, documents the key as the user with
    // a blank password (\`curl -u key:\`).
    if (std.mem.eql(u8, h.get_str(scheme, "kind") orelse "", "basic")) {
        const slots = h.getp(scheme, "slot");
        const user = text(option.held(ctx, option.entry(h.get_str(slots, "user") orelse "")));
        if (0 == user.len) return "";
        const pass = text(option.held(ctx, option.entry(h.get_str(slots, "pass") orelse "")));
        const b64 = base64_std(fmt("{s}:{s}", .{ user, pass }));
        // The joined, encoded pair is a wire form neither credential's own
        // registration covers.
        ctx.util().clean_add(ctx, b64);
        return b64;
    }` : ''}
    return text(option.held(ctx, option.entry(option.slot_id(scheme, null) orelse "")));
}

// A call's own header under a scheme's name is the caller's credential: each
// is registered, since a redirect to another origin drops what the registry knows.
fn own_headers(ctx: *Context, schemes: []const Value) []const []const u8 {
    var named: std.ArrayList([]const u8) = .empty;
    for (schemes) |scheme| {
        for (names(ctx, scheme, 1 == schemes.len)) |at| {
            if (std.mem.eql(u8, at.where, "header")) named.append(h.A(), at.name) catch {};
        }
    }
    var own: std.ArrayList([]const u8) = .empty;
    const defs: Value = h.getpath(&.{ "args", "header" }, ctx.point);
    if (defs == .array) {
        for (defs.array.data.items) |ad| {
            const name = h.getp(ad, "name");
            if (name != .string or name.string.len == 0) continue;
            const orig = h.getp(ad, "orig");
            const wire: []const u8 = if (orig == .string and orig.string.len != 0) orig.string else name.string;
            var val = h.getp(ctx.reqmatch, name.string);
            if (h.is_noval(val)) val = h.getp(ctx.reqdata, name.string);
            if (h.is_noval(val)) continue;
            const lower = fold("header", wire);
            if (!among(lower, named.items)) continue;
            own.append(h.A(), lower) catch {};
            ctx.util().clean_add(ctx, h.stringify(val));
        }
    }
    const call = ctx.ctrl.headers;
    if (call == .object) {
        var it = call.object.iterator();
        while (it.next()) |kv| {
            if (h.is_noval(kv.value_ptr.*)) continue;
            const lower = fold("header", kv.key_ptr.*);
            if (!among(lower, named.items)) continue;
            own.append(h.A(), lower) catch {};
            ctx.util().clean_add(ctx, h.stringify(kv.value_ptr.*));
        }
    }
    return own.items;
}

// The header names the request carries before this step places a credential:
// a caller's header under a scheme's name in another case is not cleared, and
// goes out.
fn carried_headers(spec: *Spec) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (spec.headers == .object) {
        var it = spec.headers.object.iterator();
        while (it.next()) |kv| out.append(h.A(), fold("header", kv.key_ptr.*)) catch {};
    }
    return out.items;
}

fn header_among(ats: []const At, list: []const []const u8) bool {
    for (ats) |at| {
        if (std.mem.eql(u8, at.where, "header") and among(at.name, list)) return true;
    }
    return false;
}

// Whether the set's credential went onto this request, kept on the call's
// context for the error a 401 or 403 becomes, with the feature it needed and
// lacked. A scheme this step did not place counts as sent where the caller's
// own header carries it, and with every one so carried there is no mark. None
// where the secrets or station feature places the credential, later and
// perhaps on another thread.
fn credential_mark(ctx: *Context, set: Value, lacking: []const Value, carried: []const []const u8, feature: ?[]const u8) void {
    if (option.secrets_active(ctx)) return;
    const lone = 1 == schemes_of(set).len;
    var missing: std.ArrayList(Value) = .empty;
    for (lacking) |scheme| {
        if (!header_among(names(ctx, scheme, lone), carried)) missing.append(h.A(), scheme) catch {};
    }
    if (0 == missing.items.len) {
        if (0 == lacking.len) ctx.out_set("credential", .{ .val = h.jo(&.{.{ "sent", h.vbool(true) }}) });
        return;
    }
    const needs = h.olist();
    const ids = h.getp(set, "option");
    if (ids == .array) {
        for (ids.array.data.items) |id| needs.array.append(h.vstr(option.path(text(id)))) catch {};
    }
    var theirs: std.ArrayList([]const u8) = .empty;
    for (missing.items) |scheme| {
        const slots = h.getp(scheme, "slot");
        if (slots != .object) continue;
        var it = slots.object.iterator();
        while (it.next()) |kv| theirs.append(h.A(), option.path(text(kv.value_ptr.*))) catch {};
    }
    const unset = h.olist();
    for (needs.array.data.items) |need| {
        if (!among(need.string, theirs.items)) continue;
        if (0 == text(option.option_at(ctx, need.string)).len) unset.array.append(need) catch {};
    }
    const mark = h.jo(&.{
        .{ "sent", h.vbool(false) },
        .{ "off", h.vbool(auth_off(ctx)) },
        .{ "needs", needs },
        .{ "unset", unset },
    });
    if (feature) |f| h.setp(mark, "feature", h.vstr(f));
    ctx.out_set("credential", .{ .val = mark });
}

pub fn prepare_auth_util(ctx: *Context) E!*Spec {
    const spec = ctx.spec orelse return ctx.fail("auth_no_spec", "Expected context spec property to be defined.");

    const set = option.declared_set(ctx);
    const schemes = schemes_of(set);
    const lone = 1 == schemes.len;
    const off = auth_off(ctx);
    const own = own_headers(ctx, schemes);

    // Every name the API's first set and this set send under is this step's,
    // and what it does not send there goes: a credential left under one would
    // travel beside the set's.
    const sets = h.getp(ctx.config, "sets");
    const first: Value = if (sets == .array and 0 < sets.array.data.items.len) sets.array.data.items[0] else h.vnull();
    for ([_][]const Value{ schemes_of(first), schemes }, 0..) |list, i| {
        for (list) |scheme| {
            for (names(ctx, scheme, lone and 1 == i)) |at| {
                if (!(std.mem.eql(u8, at.where, "header") and among(at.name, own))) place(spec, at.where, at.name, null);
            }
        }
    }

    const carried = carried_headers(spec);

    // A client with auth switched off sends no credential, and is marked
    // before its set is read.
    var marked = off;
    var lacking: std.ArrayList(Value) = .empty;
    var feature: ?[]const u8 = null;
    for (schemes) |scheme| {
        // A call's own header under the scheme's name is its credential.
        if (header_among(names(ctx, scheme, lone), own)) {
            marked = true;
            continue;
        }
        if (off) {
            lacking.append(h.A(), scheme) catch {};
            continue;
        }

        // The hmac feature writes the signature on each attempt, after this step.
        if (std.mem.eql(u8, h.get_str(scheme, "kind") orelse "", "hmac")) {
            if (!h.veq(option.feature_option(ctx, "hmac", "active"), h.vbool(true))) {
                marked = true;
                lacking.append(h.A(), scheme) catch {};
                if (null == feature) feature = "hmac";
            }
            continue;
        }

        marked = true;
        const at = placement(ctx, scheme, lone);
        const cred = credential(ctx, scheme);
        if (0 == cred.len) {
            lacking.append(h.A(), scheme) catch {};
            // A token is bought by the secrets feature where the caller holds none.
            if (null == feature and std.mem.eql(u8, h.get_str(scheme, "feature") orelse "", "secrets")) feature = "secrets";
        } else {
            // A raw credential (empty prefix, e.g. an apiKey scheme) goes in
            // as-is; only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
            const header = std.mem.eql(u8, at.where, "header");
            place(spec, at.where, at.name, if (header and 0 < at.prefix.len) fmt("{s} {s}", .{ at.prefix, cred }) else cred);
        }
    }

    if (marked) credential_mark(ctx, set, lacking.items, carried, feature);
    return spec;
}
`
}


function facts(where: string, basic: boolean, active: boolean): string {
  const placement = active ? where : 'none'

  return `
/// WHERE this SDK places its credential: "header", "query", "cookie", or
/// "none" when this SDK is configured with authentication off.
pub const PLACEMENT = ${zigstr(placement)};

/// True when the scheme is genuine HTTP Basic - two credentials, base64-joined
/// - rather than a single token. Header-only by definition, so false for every
/// other placement.
pub const BASIC = ${(basic && 'header' === where && active) ? 'true' : 'false'};
`
}


function zigstr(s: string): string {
  return '"' + String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"'
}


export {
  PrepareAuth
}
