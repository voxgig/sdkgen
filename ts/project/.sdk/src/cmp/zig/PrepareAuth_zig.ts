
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
  const name = authFact.name
  const prefix = authFact.prefix
  const schemes = fact(model.main[KIT], 'schemes')
  const basic = authFact.basic || schemes.some((s: any) => 'basic' === s.kind)
  const signed = schemes.some((s: any) => 'hmac' === s.kind)

  File({ name: 'prepare_auth.' + target.ext }, () => {
    Content(render({ active, where, name, prefix, basic, signed }))
  })
})


type AuthSpec = {
  active: boolean
  where: string
  name: string
  prefix: string
  basic: boolean
  signed: boolean
}


const HEAD = `// prepare_auth — GENERATED from the model (src/cmp/zig/PrepareAuth_zig.ts),
// not copied from tm/zig, because WHERE THE CREDENTIAL GOES IS A FACT ABOUT
// THIS API. apidef resolves the security scheme's \`in\` and \`name\` into
// main.kit.info.security; a template can hold only one answer, and the one it
// held was an \`authorization\` header, so an apiKey-in-query API was sent a
// header it does not read and never sent the query parameter it does.
//
// This function used to live in core/utility.zig. It is re-exported from
// there (\`pub const prepare_auth_util = @import("prepare_auth.zig")...\`), so
// Utility.prepare_auth, make_spec_util and sdk.utilmod.prepare_auth_util all
// still reach the same symbol.
`


function render(spec: AuthSpec): string {
  if (!spec.active) return renderInactive()

  if ('query' === spec.where) return renderQuery(spec)
  if ('cookie' === spec.where) return renderCookie(spec)

  return renderHeader(spec)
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


function renderHeader(spec: AuthSpec): string {
  const withBasic = spec.basic

  return HEAD + imports({ vs: true, fmt: true }) +
    facts(spec.where, withBasic, true) + `
const CRED_NAME = ${zigstr(credLiteral(spec.where, spec.name))};
const OPTION_APIKEY = "apikey";
` + (withBasic ? `const OPTION_SECRET = "secret";
` : '') + `const NOT_FOUND = "__NOTFOUND__";
` + authName(true) + markHelper(true) + (withBasic ? basicHelpers() : '') + `
// A call passing the credential header as an argument its operation
// declares sends that value, under the declared or the run-time name.
// A redirect to another origin drops what the registry knows.
fn own_header(ctx: *Context, declared: []const u8) bool {
    const defs: Value = h.getpath(&.{ "args", "header" }, ctx.point);
    if (defs != .array) return false;
    var own = false;
    for (defs.array.data.items) |ad| {
        const name = h.getp(ad, "name");
        if (name != .string or name.string.len == 0) continue;
        const orig = h.getp(ad, "orig");
        const wire: []const u8 = if (orig == .string and orig.string.len != 0) orig.string else name.string;
        var val = h.getp(ctx.reqmatch, name.string);
        if (h.is_noval(val)) val = h.getp(ctx.reqdata, name.string);
        if (h.is_noval(val)) continue;
        if (!std.ascii.eqlIgnoreCase(wire, CRED_NAME) and !std.ascii.eqlIgnoreCase(wire, declared)) continue;
        ctx.util().clean_add(ctx, h.stringify(val));
        own = true;
    }
    return own;
}

pub fn prepare_auth_util(ctx: *Context) E!*Spec {
    const spec = ctx.spec orelse return ctx.fail("auth_no_spec", "Expected context spec property to be defined.");

    const headers = spec.headers;
    const options: Value = if (ctx.client) |client| client.options_map() else ctx.options;
    if (own_header(ctx, auth_name(options))) {
        credential_mark(ctx, options, true);
        return spec;
    }

    // Public APIs that need no auth omit the options.auth block entirely.
    const auth = h.getp(options, "auth");
    if (h.is_noval(auth)) {
        h.del_prop(headers, h.vstr(CRED_NAME));
        credential_mark(ctx, options, false);
        return spec;
    }
` + signedBlock(spec.signed, 'h.del_prop(headers, h.vstr(CRED_NAME));') + `
    const name = auth_name(options);

    // A credential left under the declared name would travel beside the renamed one.
    if (!std.mem.eql(u8, name, CRED_NAME)) {
        h.del_prop(headers, h.vstr(CRED_NAME));
    }

    const apikey = vs.getprop(h.A(), options, h.vstr(OPTION_APIKEY), h.vstr(NOT_FOUND)) catch h.vstr(NOT_FOUND);

    const skip = switch (apikey) {
        .null => true,
        .string => |s| std.mem.eql(u8, s, NOT_FOUND) or s.len == 0,
        else => false,
    };
` + (withBasic ? basicBlock() : '') + `
    if (skip) {
        h.del_prop(headers, h.vstr(name));
    } else {
        const auth_prefix: []const u8 = switch (h.getpath(&.{ "auth", "prefix" }, options)) {
            .string => |s| s,
            else => "",
        };
        const apikey_val: []const u8 = switch (apikey) {
            .string => |s| s,
            else => "",
        };
        // A raw credential (empty prefix, e.g. an apiKey scheme) must go in
        // as-is; only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
        if (auth_prefix.len == 0) {
            h.setp(headers, name, h.vstr(apikey_val));
        } else {
            h.setp(headers, name, h.vstr(fmt("{s} {s}", .{ auth_prefix, apikey_val })));
        }
    }

    credential_mark(ctx, options, !skip);
    return spec;
}
`
}


function renderQuery(spec: AuthSpec): string {
  return HEAD + imports({ vs: true, fmt: false }) +
    facts(spec.where, false, true) + `
const CRED_NAME = ${zigstr(credLiteral(spec.where, spec.name))};
const OPTION_APIKEY = "apikey";
const NOT_FOUND = "__NOTFOUND__";
` + authName(false) + markHelper(false) + `
pub fn prepare_auth_util(ctx: *Context) E!*Spec {
    const spec = ctx.spec orelse return ctx.fail("auth_no_spec", "Expected context spec property to be defined.");

    const query = spec.query;
    const options: Value = if (ctx.client) |client| client.options_map() else ctx.options;

    // Public APIs that need no auth omit the options.auth block entirely.
    const auth = h.getp(options, "auth");
    if (h.is_noval(auth)) {
        h.del_prop(query, h.vstr(CRED_NAME));
        credential_mark(ctx, options, false);
        return spec;
    }
` + signedBlock(spec.signed, 'h.del_prop(query, h.vstr(CRED_NAME));') + `
    const name = auth_name(options);

    // A credential left under the declared name would travel beside the renamed one.
    if (!std.mem.eql(u8, name, CRED_NAME)) {
        h.del_prop(query, h.vstr(CRED_NAME));
    }

    const apikey = vs.getprop(h.A(), options, h.vstr(OPTION_APIKEY), h.vstr(NOT_FOUND)) catch h.vstr(NOT_FOUND);

    const skip = switch (apikey) {
        .null => true,
        .string => |s| std.mem.eql(u8, s, NOT_FOUND) or s.len == 0,
        else => false,
    };

    if (skip) {
        h.del_prop(query, h.vstr(name));
    } else {
        const apikey_val: []const u8 = switch (apikey) {
            .string => |s| s,
            else => "",
        };
        // NO PREFIX IN A QUERY STRING. \`?${spec.name}=Bearer%20abc\` is not a
        // thing any API reads: the prefix is a header convention, so it is
        // dropped here deliberately rather than silently concatenated. Nor is
        // there an HTTP Basic branch - \`Authorization: Basic base64(u:p)\`
        // cannot be a query parameter.
        h.setp(query, name, h.vstr(apikey_val));
    }

    credential_mark(ctx, options, !skip);
    return spec;
}
`
}


// COOKIE — a cookie IS a header, so the credential rides the header bag; but
// the `cookie` header is SHARED with whatever cookies the caller set, so the
// pair is spliced in and out rather than assigned over. Splicing is also what
// makes this idempotent: a retried request cannot carry the credential twice.
function renderCookie(spec: AuthSpec): string {
  return HEAD + imports({ vs: true, fmt: true }) +
    facts(spec.where, false, true) + `
const COOKIE_HEADER = "cookie";
const CRED_NAME = ${zigstr(credLiteral(spec.where, spec.name))};
const OPTION_APIKEY = "apikey";
const NOT_FOUND = "__NOTFOUND__";
` + authName(false) + markHelper(false) + `
// The cookie header minus the named pair, every other cookie left alone.
fn cookies_without_cred(headers: Value, name: []const u8) []const u8 {
    const existing: []const u8 = switch (h.getp(headers, COOKIE_HEADER)) {
        .string => |s| s,
        else => "",
    };
    if (existing.len == 0) return "";

    return std.mem.join(h.A(), "; ", h.cookie_keep(existing, &[_][]const u8{name})) catch "";
}

// Set (a value) or remove (null) the named pair, leaving every other cookie in place.
fn apply_cookie(headers: Value, name: []const u8, value: ?[]const u8) void {
    const rest = cookies_without_cred(headers, name);

    if (value) |v| {
        // NO PREFIX IN A COOKIE either - a cookie carries a bare \`name=value\`
        // pair, not a header's scheme-prefixed credential.
        const pair = fmt("{s}={s}", .{ name, v });
        h.setp(headers, COOKIE_HEADER, h.vstr(if (rest.len == 0) pair else fmt("{s}; {s}", .{ rest, pair })));
        return;
    }

    if (rest.len == 0) {
        h.del_prop(headers, h.vstr(COOKIE_HEADER));
    } else {
        h.setp(headers, COOKIE_HEADER, h.vstr(rest));
    }
}

pub fn prepare_auth_util(ctx: *Context) E!*Spec {
    const spec = ctx.spec orelse return ctx.fail("auth_no_spec", "Expected context spec property to be defined.");

    const headers = spec.headers;
    const options: Value = if (ctx.client) |client| client.options_map() else ctx.options;

    // Public APIs that need no auth omit the options.auth block entirely.
    const auth = h.getp(options, "auth");
    if (h.is_noval(auth)) {
        apply_cookie(headers, CRED_NAME, null);
        credential_mark(ctx, options, false);
        return spec;
    }
` + signedBlock(spec.signed, 'apply_cookie(headers, CRED_NAME, null);') + `
    const name = auth_name(options);

    // A credential left under the declared name would travel beside the renamed one.
    if (!std.mem.eql(u8, name, CRED_NAME)) {
        apply_cookie(headers, CRED_NAME, null);
    }

    const apikey = vs.getprop(h.A(), options, h.vstr(OPTION_APIKEY), h.vstr(NOT_FOUND)) catch h.vstr(NOT_FOUND);

    const skip = switch (apikey) {
        .null => true,
        .string => |s| std.mem.eql(u8, s, NOT_FOUND) or s.len == 0,
        else => false,
    };

    if (skip) {
        apply_cookie(headers, name, null);
    } else {
        const apikey_val: []const u8 = switch (apikey) {
            .string => |s| s,
            else => "",
        };
        apply_cookie(headers, name, apikey_val);
    }

    credential_mark(ctx, options, !skip);
    return spec;
}
`
}


// A signing scheme's credential is the signature the hmac feature writes on
// each attempt, so nothing is placed here.
function signedBlock(signed: boolean, clear: string): string {
  return !signed ? '' : `
    const kind = h.getpath(&.{ "__derived__", "scheme", "kind" }, options);
    if (kind == .string and std.mem.eql(u8, kind.string, "hmac")) {
        ${clear}
        return spec;
    }
`
}


function markHelper(header: boolean): string {
  return (!header ? '' : `
// A header the caller set under the scheme's name in another case is not
// cleared, and goes out.
fn own_spelled(headers: Value, options: Value) bool {
    if (headers != .object) return false;
    const declared = auth_name(options);
    var it = headers.object.iterator();
    while (it.next()) |e| {
        const key = e.key_ptr.*;
        if (std.ascii.eqlIgnoreCase(key, CRED_NAME) or std.ascii.eqlIgnoreCase(key, declared)) return true;
    }
    return false;
}
`) + `
// Whether a credential went onto this request under the scheme's name, kept on
// the call's context for the error a 401 or 403 becomes. None where the secrets
// feature places the credential, later and perhaps on another thread.
fn credential_mark(ctx: *Context, options: Value, sent: bool) void {
    if (h.secrets_active(options)) return;
` + (!header ? '' : `    if (!sent) {
        if (ctx.spec) |spec| {
            if (own_spelled(spec.headers, options)) return;
        }
    }
`) + `    if (sent) {
        ctx.out_set("credential", .{ .val = h.jo(&.{.{ "sent", h.vbool(true) }}) });
        return;
    }
    var needs = h.getpath(&.{ "__derived__", "scheme", "needs" }, options);
    if (needs != .array) needs = h.getp(ctx.config, "needs");
    const unset = h.olist();
    if (needs == .array) {
        for (needs.array.data.items) |need| {
            const value: []const u8 = if (need == .string) (h.get_str(options, need.string) orelse "") else "";
            if (value.len == 0) unset.array.append(need) catch {};
        }
    }
    ctx.out_set("credential", .{ .val = h.jo(&.{
        .{ "sent", h.vbool(false) },
        .{ "off", h.vbool(h.is_noval(h.getp(options, "auth"))) },
        .{ "needs", if (needs == .array) h.clone(needs) else h.olist() },
        .{ "unset", unset },
    }) });
}
`
}


// The client's `auth.name` option, when set, replaces the declared name; a
// header name travels lower-cased.
function authName(header: boolean): string {
  return `
// The client's auth.name option, when set, replaces the name the API declares.
fn auth_name(options: Value) []const u8 {
    return switch (h.getpath(&.{ "auth", "name" }, options)) {
        .string => |s| if (s.len == 0) CRED_NAME else ${header ? 'std.ascii.allocLowerString(h.A(), s) catch CRED_NAME' : 's'},
        else => CRED_NAME,
    };
}
`
}


function imports(need: { vs: boolean, fmt: boolean }): string {
  return `
const std = @import("std");
` + (need.vs ? `const vs = @import("voxgig-struct");
` : '') + `const h = @import("helpers.zig");
const ctxmod = @import("context.zig");
const spec_mod = @import("spec.zig");

const Value = h.Value;
const Context = ctxmod.Context;
const Spec = spec_mod.Spec;
const E = h.E;
` + (need.fmt ? `
fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}
` : '')
}


function basicHelpers(): string {
  return `
// Boolean-or-absent: an option that is unset, null or a non-boolean is false
// (core/utility.zig's is_true, which this file can no longer see).
fn is_true(v: Value) bool {
    return switch (v) {
        .bool => |b| b,
        else => false,
    };
}

// Standard base64, arena-allocated - the encoding peer of sekreto's unbase64.
fn base64_std(text: []const u8) []const u8 {
    const enc = std.base64.standard.Encoder;
    const buf = h.A().alloc(u8, enc.calcSize(text.len)) catch return "";
    return enc.encode(buf, text);
}
`
}


// HTTP Basic is header-only BY DEFINITION: the scheme is
// `Authorization: Basic base64(user:pass)`. It cannot be expressed as a query
// parameter or a cookie, so this branch is emitted only where it can mean
// something — and only when the model says the scheme IS basic.
function basicBlock(): string {
  return `
    // True HTTP Basic Auth joins the two credentials, base64-encoded - a single
    // token in the header (the branch below) can never authenticate against
    // an API that actually checks \`Authorization: Basic base64(user:pass)\`.
    // The password may be empty (RFC 7617): Lob, for one, documents the key as
    // the user with a blank password (\`curl -u key:\`).
    if (is_true(h.getpath(&.{ "auth", "basic" }, options))) {
        const secret = vs.getprop(h.A(), options, h.vstr(OPTION_SECRET), h.vstr(NOT_FOUND)) catch h.vstr(NOT_FOUND);

        const no_secret = switch (secret) {
            .null => true,
            .string => |s| std.mem.eql(u8, s, NOT_FOUND) or s.len == 0,
            else => false,
        };

        if (skip) {
            h.del_prop(headers, h.vstr(name));
        } else {
            const basic_prefix: []const u8 = switch (h.getpath(&.{ "auth", "prefix" }, options)) {
                .string => |s| s,
                else => "",
            };
            const apikey_val: []const u8 = switch (apikey) {
                .string => |s| s,
                else => "",
            };
            const secret_val: []const u8 = if (no_secret) "" else switch (secret) {
                .string => |s| s,
                else => "",
            };
            const b64 = base64_std(fmt("{s}:{s}", .{ apikey_val, secret_val }));
            // The joined, encoded pair is a wire form neither credential's own
            // registration covers.
            ctx.util().clean_add(ctx, b64);
            if (basic_prefix.len == 0) {
                h.setp(headers, name, h.vstr(b64));
            } else {
                h.setp(headers, name, h.vstr(fmt("{s} {s}", .{ basic_prefix, b64 })));
            }
        }

        credential_mark(ctx, options, !skip);
        return spec;
    }
`
}


function credLiteral(where: string, name: string): string {
  return 'header' === where ? String(name).toLowerCase() : String(name)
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
