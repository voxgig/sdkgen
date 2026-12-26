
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
const utility = @import("utility.zig");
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
    utility.drop_headers(spec.headers, &.{name});
    if (value) |v| h.setp(spec.headers, name, h.vstr(v));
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

// Whether the set's credential went onto this request, kept on the call's
// context for the error a 401 or 403 becomes, with the feature it needed and
// lacked. A scheme this step did not place counts as sent where the caller's
// own header carries it, and with every one so carried there is no mark. None
// where the secrets or station feature places the credential, later and
// perhaps on another thread.
fn credential_mark(ctx: *Context, set: Value, lacking: []const Value, carried: []const []const u8, feature: ?[]const u8) void {
    if (option.secrets_active(ctx)) return;
    const lone = 1 == utility.set_schemes(set).len;
    var missing: std.ArrayList(Value) = .empty;
    for (lacking) |scheme| {
        if (!utility.carries(ctx, scheme, lone, carried)) missing.append(h.A(), scheme) catch {};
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
        if (!utility.among(need.string, theirs.items)) continue;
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
    const schemes = utility.set_schemes(set);
    const lone = 1 == schemes.len;
    const off = auth_off(ctx);
    const own = utility.own_headers(ctx);
    utility.register_headers(ctx);

    // Every query parameter and cookie the API's first set and this set send
    // under is this step's, and what it does not send there goes: a credential
    // left under one would travel beside the set's.
    for ([_][]const Value{ utility.first_schemes(ctx), schemes }, 0..) |list, i| {
        for (list) |scheme| {
            const at = placement(ctx, scheme, lone and 1 == i);
            if (std.mem.eql(u8, at.where, "header")) continue;
            place(spec, at.where, at.declared, null);
            place(spec, at.where, at.name, null);
        }
    }

    // A client with auth switched off sends no credential, and is marked
    // before its set is read.
    var marked = off;
    var signed = false;
    const Send = struct { at: Placement, value: []const u8 };
    var sends: std.ArrayList(Send) = .empty;
    var lacking: std.ArrayList(Value) = .empty;
    var feature: ?[]const u8 = null;
    for (schemes) |scheme| {
        // A call's own header under the scheme's name is its credential.
        const owned = utility.carries(ctx, scheme, lone, own);
        if (off) {
            if (!owned) lacking.append(h.A(), scheme) catch {};
            continue;
        }

        // The hmac feature writes the signature on each attempt, after this step.
        const signs = std.mem.eql(u8, h.get_str(scheme, "kind") orelse "", "hmac");
        if (signs and h.veq(option.feature_option(ctx, "hmac", "active"), h.vbool(true))) {
            signed = true;
            continue;
        }

        marked = true;
        if (owned) continue;
        const cred: []const u8 = if (signs) "" else credential(ctx, scheme);
        if (0 == cred.len) {
            lacking.append(h.A(), scheme) catch {};
            // A token is bought by the secrets feature where the caller holds none.
            const needs: []const u8 = if (signs) "hmac" else h.get_str(scheme, "feature") orelse "";
            if (null == feature and (signs or std.mem.eql(u8, needs, "secrets"))) feature = needs;
            continue;
        }
        // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
        // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined. A query
        // or a cookie takes no prefix.
        const at = placement(ctx, scheme, lone);
        const prefixed = std.mem.eql(u8, at.where, "header") and 0 < at.prefix.len;
        const value = if (prefixed) fmt("{s} {s}", .{ at.prefix, cred }) else cred;
        sends.append(h.A(), .{ .at = at, .value = value }) catch {};
    }

    if (signed or 0 < sends.items.len) utility.drop_caller_headers(ctx, spec.headers, own, lacking.items);
    // What the caller's own headers carry, read before the credentials go in.
    var carried: std.ArrayList([]const u8) = .empty;
    for (h.keysof_vec(spec.headers)) |key| carried.append(h.A(), fold("header", key)) catch {};
    for (sends.items) |send| place(spec, send.at.where, send.at.name, send.value);

    if (marked) credential_mark(ctx, set, lacking.items, carried.items, feature);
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
