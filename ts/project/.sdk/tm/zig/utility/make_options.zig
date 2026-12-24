// ProjectName SDK utility: make_options

const std = @import("std");
const vs = @import("voxgig-struct");
const h = @import("../core/helpers.zig");
const err = @import("../core/error.zig");
const ctxmod = @import("../core/context.zig");
const schema = @import("../core/schema.zig");
const utility = @import("../core/utility.zig");
const option = @import("option.zig");

const Value = h.Value;
const Context = ctxmod.Context;
const E = err.E;

const CLEAN = [_][]const u8{ "active", "keys", "values", "mask", "hint", "min" };

// The auth options a scheme sets, by the key after `auth.` in each option's id.
const SCHEME_AUTH = [_][]const u8{ "prefix", "name" };

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}

fn is_true(v: Value) bool {
    return v == .bool and v.bool;
}

fn is_false(v: Value) bool {
    return v == .bool and !v.bool;
}

fn str_less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn has(names: []const []const u8, name: []const u8) bool {
    for (names) |n| {
        if (std.mem.eql(u8, n, name)) return true;
    }
    return false;
}

fn join(names: []const []const u8, sep: []const u8) []const u8 {
    return std.mem.join(h.A(), sep, names) catch "";
}

pub fn make_options_util(ctx: *Context) E!Value {
    const options: Value = switch (ctx.options) {
        .object => ctx.options,
        else => h.omap(),
    };

    var opts = h.clone(options);

    const config = ctx.config;
    var cfgopts: Value = switch (h.getp(config, "options")) {
        .object => |m| .{ .object = m },
        else => h.omap(),
    };
    const sdkname: []const u8 = switch (h.getpath(&.{ "main", "name" }, config)) {
        .string => |s| if (0 < s.len) s else "SDK",
        else => "SDK",
    };

    const optspec = schema.shared_optspec();

    // The secret registry exists BEFORE validation, fed from the raw input, so
    // the constructor's own rejection of a mistyped credential is clean too.
    const cleancfg = utility.make_clean_config(clean_settings(cfgopts, opts));
    utility.clean_add_sensitive_cfg(cleancfg, settings(opts));
    for ([_]Value{ cfgopts, opts }) |src| {
        for (utility.clean_splitvalues(read(src, "clean.values"))) |raw| utility.clean_add_cfg(cleancfg, raw);
    }

    // Feature add-order. The feature option may be an ordered list of
    // { name, active, ...opts } entries (the list position IS the order in
    // which features are added), or a { name: {opts} } map. A list becomes a
    // map, so merge and validate are unchanged, and its order is kept.
    const fpath = option.path("feature");
    const feature_order = h.olist();
    const raw_feature = option.walk(opts, fpath);
    if (raw_feature == .array) {
        const fmap = h.omap();
        for (raw_feature.array.data.items) |entry| {
            if (entry != .object) continue;
            const nm = h.get_str(entry, "name") orelse continue;
            const fopts = h.clone(entry);
            h.del_prop(fopts, h.vstr("name"));
            h.setp(fmap, nm, fopts);
            feature_order.array.append(h.vstr(nm)) catch {};
        }
        place(opts, fpath, fmap);
    }
    add_secrets(cleancfg, opts);

    // Refused before validation: an option in its former form, set where it
    // was, retired, or a credential no scheme reads.
    if (option.refused_option(opts)) |refused| {
        return ctx.fail(refused.code, clean_text(cleancfg, fmt(
            "{s}: the {s} option {s}",
            .{ sdkname, refused.at, refused.text },
        )));
    }

    // Either switch puts the client in test mode; the mock transport is on
    // unless the caller switched the feature off itself.
    const testpath = option.feature_path("test", "active");
    if (is_true(read(opts, "test.active")) and h.getp(h.getp(config, "feature"), "test") != .null and
        null == option.lookup(opts, testpath)) place(opts, testpath, h.vbool(true));

    // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    const scheme = try auth_scheme(ctx, cleancfg, config, options, sdkname);
    if (h.getp(scheme, "auth") == .object) cfgopts = scheme_auth(cfgopts, h.getp(scheme, "auth"));

    // No function the pipeline calls can be passed in options, so the
    // utility map is kept in `custom`, where a test or project reads it.
    const custom_utils = read(options, "utility");
    if (custom_utils == .object) {
        if (ctx.utility) |u| {
            var it = custom_utils.object.iterator();
            while (it.next()) |kv| h.setp(u.custom, kv.key_ptr.*, kv.value_ptr.*);
        }
    }

    // Validation strips a function, so the caller's fetch is put back after it.
    const sys_fetch = read(opts, "system.fetch");

    // The config's options and each feature's defaults sit beneath the
    // caller's: maps merge key by key, and anything else replaces, so a list
    // is never merged by index.
    const layers = h.omap();
    place(layers, fpath, feature_layer(h.getp(config, "feature"), option.walk(opts, fpath)));
    const merged = overlay(overlay(h.clone(cfgopts), layers), opts);
    for (&schema.OPTION) |*entry| {
        if (entry.active and null != entry.default and null == option.lookup(merged, entry.path)) {
            place(merged, entry.path, entry.default_value());
        }
    }
    add_secrets(cleancfg, merged);
    const vres = vs.validate(h.A(), merged, given_optspec(optspec, merged)) catch null;
    if (vres) |vr| {
        if (vr.err) |msg| return ctx.fail("options_invalid", clean_text(cleancfg, msg));
        opts = if (vr.out == .object) vr.out else merged;
    } else {
        opts = merged;
    }

    // There is no platform fetch to place as a default.
    if (sys_fetch != .null) place(opts, option.path("system.fetch"), sys_fetch);

    const auth_off = is_false(read(opts, "auth.active"));

    const testmode = is_true(read(opts, "test.active")) or
        is_true(option.walk(opts, option.feature_path("test", "active")));

    if (!testmode) {
        for (&schema.OPTION) |*entry| {
            if (!entry.required) continue;
            const unset = switch (option.walk(opts, entry.path)) {
                .null => true,
                .string => |s| 0 == s.len,
                else => false,
            };
            if (unset) {
                return ctx.fail("option_required", clean_text(cleancfg, fmt(
                    "{s}: the {s} option is required",
                    .{ sdkname, entry.path },
                )));
            }
        }
    }

    // A server named by the caller gives the base URL, unless the caller gave
    // one, and its own variables' defaults beneath the caller's.
    const basepath = option.path("base");
    var server = read(opts, "server.variable");
    switch (read(options, "server.name")) {
        .string => |wanted| {
            var named: ?Value = null;
            var names: std.ArrayList([]const u8) = .empty;
            const servers = h.getp(config, "servers");
            if (servers == .array) {
                for (servers.array.data.items) |sv| {
                    const sn = h.get_str(sv, "name") orelse continue;
                    names.append(h.A(), sn) catch {};
                    if (null == named and std.mem.eql(u8, sn, wanted)) named = sv;
                }
            }
            const found = named orelse {
                const declared: []const u8 = if (0 == names.items.len) "none" else join(names.items, ", ");
                return ctx.fail("server_unknown", clean_text(cleancfg, fmt(
                    "{s}: no server is named '{s}': the API declares {s}",
                    .{ sdkname, wanted, declared },
                )));
            };
            const based = switch (read(options, "base")) {
                .string => |b| 0 < b.len,
                else => false,
            };
            if (!based) place(opts, basepath, h.getp(found, "url"));
            const own = h.getp(found, "variables");
            const defaults = if (own == .object) own else h.omap();
            const given = read(options, "server.variable");
            server = if (given == .object) overlay(h.clone(defaults), given) else h.clone(defaults);
            place(opts, option.path("server.variable"), server);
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
    switch (option.walk(opts, basepath)) {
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
                            return ctx.fail("server_var_required", clean_text(cleancfg, fmt(
                                "{s}: the server variable '{s}' is required: the API " ++
                                    "base URL is '{s}' — pass {s} in the SDK options",
                                .{ sdkname, name, base, passed(option.path("server.variable"), fmt(".{{ .{s} = \"...\" }}", .{name})) },
                            )));
                        }
                    } else {
                        out.appendSlice(h.A(), val) catch {};
                    }
                    i = j + 1;
                }
                place(opts, basepath, h.vstr(out.toOwnedSlice(h.A()) catch base));
            }
        },
        else => {},
    }

    // An active feature is one this SDK generates, or one an extension
    // carries (station's adopt path): new_with names those in shared.
    var generated: std.ArrayList([]const u8) = .empty;
    const genv = h.getp(config, "feature");
    if (genv == .object) {
        var git = genv.object.iterator();
        while (git.next()) |kv| generated.append(h.A(), kv.key_ptr.*) catch {};
    }
    std.mem.sort([]const u8, generated.items, {}, str_less);
    var listed: std.ArrayList([]const u8) = .empty;
    const fmapv = option.walk(opts, fpath);
    if (fmapv == .object) {
        var fit = fmapv.object.iterator();
        while (fit.next()) |kv| listed.append(h.A(), kv.key_ptr.*) catch {};
    }
    {
        const names = h.A().dupe([]const u8, listed.items) catch listed.items;
        std.mem.sort([]const u8, names, {}, str_less);
        for (names) |fname| {
            if (!is_true(h.getp(h.getp(fmapv, fname), "active"))) continue;
            if (has(generated.items, fname) or is_true(h.getp(h.getp(ctx.shared, "extend$"), fname))) continue;
            const declared: []const u8 = if (0 == generated.items.len) "none" else join(generated.items, ", ");
            return ctx.fail("feature_unknown", clean_text(cleancfg, fmt(
                "{s}: no feature is named '{s}': the SDK generates {s}",
                .{ sdkname, fname, declared },
            )));
        }
    }

    // Refused without the credential the scheme needs, unless auth is off,
    // the client is in test mode, or the secrets or station feature supplies it later.
    var missing: std.ArrayList([]const u8) = .empty;
    const credential = if (h.getp(scheme, "credential") == .array) h.getp(scheme, "credential") else h.getp(config, "credential");
    if (credential == .array) {
        for (credential.array.data.items) |item| {
            if (item != .string) continue;
            const have = switch (option.walk(opts, item.string)) {
                .string => |v| 0 < v.len,
                else => false,
            };
            if (!have) missing.append(h.A(), item.string) catch {};
        }
    }
    if (0 < missing.items.len and !auth_off and !testmode and !secrets_active(opts)) {
        return ctx.fail("auth_required", clean_text(cleancfg, fmt(
            "{s}: the API requires a credential: set the {s} option{s}, or, for a " ++
                "client that calls only endpoints needing no credential, set {s} to false",
            .{ sdkname, join(missing.items, " and "), if (1 < missing.items.len) "s" else "", option.path("auth.active") },
        )));
    }

    var derived_scheme = h.vnull();
    if (scheme == .object) {
        const name = h.scalar_str(h.getp(scheme, "name"));
        place(opts, option.path("auth.scheme"), h.getp(scheme, "name"));
        const signs = std.mem.eql(u8, h.get_str(scheme, "kind") orelse "", "hmac");
        if (signs and !testmode and !is_true(option.walk(opts, option.feature_path("hmac", "active")))) {
            const why: []const u8 = if (h.getp(genv, "hmac") == .object)
                fmt("is not active: set {s}, or", .{option.feature_path("hmac", "active")})
            else
                "is not in this SDK:";
            return ctx.fail("hmac_inactive", clean_text(cleancfg, fmt(
                "{s}: the auth scheme '{s}' signs every request, and the hmac feature " ++
                    "that signs {s} choose another scheme with {s}",
                .{ sdkname, name, why, option.path("auth.scheme") },
            )));
        }
        derived_scheme = h.clone(scheme);
    }

    // Names an explicit list order leaves out follow it test-first, then
    // sorted, so the outcome is deterministic and `test` is the base transport
    // of a map. A feature this SDK generates is placed too where its switch
    // sits outside the map.
    {
        var names: std.ArrayList([]const u8) = .empty;
        for (listed.items) |nm| names.append(h.A(), nm) catch {};
        for (generated.items) |nm| {
            if (!has(listed.items, nm) and is_true(option.walk(opts, option.feature_path(nm, "active")))) {
                names.append(h.A(), nm) catch {};
            }
        }
        var rest: std.ArrayList([]const u8) = .empty;
        for (names.items) |nm| {
            var ordered = false;
            for (feature_order.array.data.items) |g| {
                if (g == .string and std.mem.eql(u8, g.string, nm)) ordered = true;
            }
            if (!ordered) rest.append(h.A(), nm) catch {};
        }
        std.mem.sort([]const u8, rest.items, {}, str_less);
        if (has(rest.items, "test")) {
            for (rest.items, 0..) |nm, i| {
                if (!std.mem.eql(u8, nm, "test")) continue;
                _ = rest.orderedRemove(i);
                rest.insert(h.A(), 0, "test") catch {};
                break;
            }
        }
        // Station's transport wrap sits just outside the base transport, so a
        // map-form activation hoists it to just after test, or first.
        for (rest.items, 0..) |nm, i| {
            if (!std.mem.eql(u8, nm, "station")) continue;
            _ = rest.orderedRemove(i);
            rest.insert(h.A(), if (has(rest.items, "test")) 1 else 0, "station") catch {};
            break;
        }
        for (rest.items) |nm| feature_order.array.append(h.vstr(nm)) catch {};
    }

    // Beside the options, not in them: options() hands them to callers.
    ctx.cleancfg = cleancfg;

    // Again over the merged result: the config's own defaults can carry one.
    utility.clean_add_sensitive_cfg(cleancfg, settings(opts));

    // Last, once the options are final: each is read here, once, by its path.
    ctx.optable = option.make_option_table(opts, .{
        .featureorder = feature_order,
        .testmode = testmode,
        .scheme = derived_scheme,
        .allowmethod = option.allow_set(read(opts, "allow.method")),
        .allowop = option.allow_set(read(opts, "allow.op")),
    });

    return opts;
}

/// The secrets and station features supply the credential at the transport,
/// after the construction check and the auth step.
pub fn secrets_active(opts: Value) bool {
    return option.secrets_active(Context.new(.{ .options = opts }, null));
}

/// A value as a caller passes it at a path: `.a = .{ .b = value }`.
pub fn passed(at: []const u8, value: []const u8) []const u8 {
    var out = value;
    var inner = true;
    var keys = std.mem.splitBackwardsScalar(u8, at, '.');
    while (keys.next()) |key| {
        out = if (inner) fmt(".{s} = {s}", .{ key, out }) else fmt(".{s} = .{{ {s} }}", .{ key, out });
        inner = false;
    }
    return out;
}

fn clean_text(cleancfg: Value, text: []const u8) []const u8 {
    return utility.clean_cfg_string(cleancfg, text);
}

// An option's value at its path in a map, by its id.
fn read(map: Value, id: []const u8) Value {
    return option.walk(map, option.path(id));
}

const place = option.place;

fn unplace(map: Value, at: []const u8) void {
    const cut = std.mem.lastIndexOfScalar(u8, at, '.');
    const parent = if (cut) |i| option.walk(map, at[0..i]) else map;
    if (parent == .object) h.del_prop(parent, h.vstr(if (cut) |i| at[i + 1 ..] else at));
}

fn add_secrets(cleancfg: Value, opts: Value) void {
    for (&schema.OPTION) |*entry| {
        if (entry.active and entry.secret) utility.clean_add_secret_cfg(cleancfg, option.walk(opts, entry.path));
    }
}

// A copy of the config's options with the primary's auth options replaced by
// the scheme's, each at its option's path.
fn scheme_auth(cfgopts: Value, auth: Value) Value {
    const out = h.clone(cfgopts);
    place(out, option.path("auth"), h.omap());
    inline for (SCHEME_AUTH) |key| {
        const at = option.path("auth." ++ key);
        if (option.lookup(auth, key)) |val| place(out, at, h.clone(val)) else unplace(out, at);
    }
    return out;
}

// The caller's scheme, else the named server's, else the default server's
// where the caller gave no base, else the primary.
fn auth_scheme(ctx: *Context, cleancfg: Value, config: Value, given: Value, sdkname: []const u8) E!Value {
    const schemes = h.getp(config, "schemes");
    if (schemes != .array or 0 == schemes.array.data.items.len) return h.vnull();
    if (is_false(read(given, "auth.active"))) return h.vnull();

    var server: Value = h.vnull();
    const servers = h.getp(config, "servers");
    const given_server = read(given, "server.name");
    const given_base = read(given, "base");
    if (servers == .array) {
        if (given_server == .string) {
            for (servers.array.data.items) |sv| {
                if (std.mem.eql(u8, h.get_str(sv, "name") orelse "", given_server.string)) {
                    server = sv;
                    break;
                }
            }
        } else if (given_base != .string or 0 == given_base.string.len) {
            if (0 < servers.array.data.items.len) server = servers.array.data.items[0];
        }
    }

    const asked = read(given, "auth.scheme");
    const name: []const u8 = if (asked == .string and 0 < asked.string.len)
        asked.string
    else
        h.get_str(server, "scheme") orelse "";
    if (0 == name.len) return schemes.array.data.items[0];

    // A declared name, else a kind exactly one scheme has.
    var found: ?Value = null;
    var kinded: std.ArrayList(Value) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    for (schemes.array.data.items) |sc| {
        const sn = h.get_str(sc, "name") orelse "";
        if (null == found and std.mem.eql(u8, sn, name)) found = sc;
        if (std.mem.eql(u8, h.get_str(sc, "kind") orelse "", name)) kinded.append(h.A(), sc) catch {};
        if (0 < sn.len) names.append(h.A(), sn) catch {};
    }
    if (null == found and 1 == kinded.items.len) found = kinded.items[0];
    if (null == found and 1 < kinded.items.len) {
        var choices: std.ArrayList([]const u8) = .empty;
        for (kinded.items) |sc| choices.append(h.A(), h.scalar_str(h.getp(sc, "name"))) catch {};
        return ctx.fail("scheme_ambiguous", clean_text(cleancfg, fmt(
            "{s}: the API declares {d} '{s}' schemes: name one of {s}",
            .{ sdkname, kinded.items.len, name, join(choices.items, ", ") },
        )));
    }
    const sc = found orelse {
        const declared: []const u8 = if (0 == names.items.len) "none" else join(names.items, ", ");
        return ctx.fail("scheme_unknown", clean_text(cleancfg, fmt(
            "{s}: no auth scheme is named '{s}': the API declares {s}",
            .{ sdkname, name, declared },
        )));
    };

    // prepare_auth places a credential where the primary scheme does, and nowhere else.
    const own = placement(sc);
    const primary = placement(schemes.array.data.items[0]);
    const signs = std.mem.eql(u8, h.get_str(sc, "kind") orelse "", "hmac");
    if (!signs and !std.mem.eql(u8, own, primary)) {
        return ctx.fail("scheme_placement", clean_text(cleancfg, fmt(
            "{s}: the auth scheme '{s}' sends its credential in the {s}, " ++
                "and this client places one in the {s}",
            .{ sdkname, name, own, primary },
        )));
    }

    return sc;
}

fn placement(scheme: Value) []const u8 {
    const in = h.get_str(h.getp(scheme, "auth"), "in") orelse "";
    return if (0 < in.len) in else "header";
}

// The spec less the optional entries the options leave out, one per set:
// validating their alternatives is the bulk of a client's construction.
// Per thread, so no lock.
threadlocal var given_optspecs: ?std.StringHashMap(Value) = null;

fn given_optspec(optspec: Value, opts: Value) Value {
    const top = unused_optional(optspec, opts);
    const named = unused_optional(h.getp(optspec, "feature"), h.getp(opts, "feature"));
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
    if (null == given_optspecs) given_optspecs = std.StringHashMap(Value).init(h.A());
    const memo = &given_optspecs.?;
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
fn unused_optional(spec: Value, given_in: Value) []const []const u8 {
    const given = if (given_in == .null) h.omap() else given_in;
    if (spec != .object or given != .object) return &.{};
    const keys = vs.keysof(h.A(), spec) catch return &.{};
    var drop: std.ArrayList([]const u8) = .empty;
    var named = false;
    for (keys.array.data.items) |k| {
        if (null != std.mem.indexOfScalar(u8, k.string, '$')) continue;
        if (null == given.object.get(k.string) and optional_entry(h.getp(spec, k.string))) {
            drop.append(h.A(), k.string) catch {};
        } else {
            named = true;
        }
    }
    const child = vs.haskey(h.A(), spec, h.vstr("`$CHILD`")) catch false;
    return if (named or child) drop.items else &.{};
}

// [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
fn optional_entry(spec: Value) bool {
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

// Each feature's defaults the client starts from: those of a feature the
// caller names, and of one its model switches on.
fn feature_layer(cfgfeature: Value, feature: Value) Value {
    const out = h.omap();
    if (cfgfeature != .object) return out;
    var it = cfgfeature.object.iterator();
    while (it.next()) |kv| {
        const dflt = h.getp(kv.value_ptr.*, "options");
        if (dflt != .object) continue;
        const given = h.getp(feature, kv.key_ptr.*);
        if (given != .object and (given != .null or !is_true(h.getp(dflt, "active")))) continue;
        h.setp(out, kv.key_ptr.*, dflt);
    }
    return out;
}

/// The `top` values on `base`, which it changes: maps merge at every depth,
/// and anything else, a list among them, replaces what is beneath it.
pub fn overlay(base: Value, top: Value) Value {
    if (base != .object or top != .object) return h.clone(top);
    var it = top.object.iterator();
    while (it.next()) |kv| h.setp(base, kv.key_ptr.*, overlay(h.getp(base, kv.key_ptr.*), kv.value_ptr.*));
    return base;
}

// The clean settings, each read at its option's path: the caller's over the
// config's over the option's own, each of its default's kind.
fn clean_settings(cfgopts: Value, opts: Value) Value {
    const out = h.omap();
    inline for (CLEAN) |key| {
        const at = option.path("clean." ++ key);
        const kind = option.kind_of(option.initial("clean." ++ key));
        var val = option.initial("clean." ++ key);
        for ([_]Value{ cfgopts, opts }) |src| {
            const given = option.lookup(src, at) orelse continue;
            if (std.mem.eql(u8, option.kind_of(given), kind)) val = given;
        }
        h.setp(out, key, h.clone(val));
    }
    return out;
}

// The options to scan for secrets, less the clean settings wherever the model
// places them.
fn settings(opts: Value) Value {
    var out = without(opts, &.{"clean"});
    inline for (CLEAN) |key| out = omit(out, option.path("clean." ++ key));
    return out;
}

// A copy of a map without the value at a path; the map is untouched.
fn omit(map: Value, at: []const u8) Value {
    if (map != .object) return map;
    const dot = std.mem.indexOfScalar(u8, at, '.');
    const key = if (dot) |i| at[0..i] else at;
    if (null == map.object.get(key)) return map;
    const out = h.omap();
    var it = map.object.iterator();
    while (it.next()) |kv| {
        if (!std.mem.eql(u8, kv.key_ptr.*, key)) {
            h.setp(out, kv.key_ptr.*, kv.value_ptr.*);
        } else if (dot) |i| {
            h.setp(out, kv.key_ptr.*, omit(kv.value_ptr.*, at[i + 1 ..]));
        }
    }
    return out;
}

// The feature map is keyed by feature names, not field names, so it is
// scanned as a list: `secrets` must not make every setting of that feature a
// secret. Entity blocks hold entity settings and seeded records, never a
// credential, so none is scanned, and nor are rbac's rules, keyed by entity
// and operation names.
fn without(opts: Value, keys: []const []const u8) Value {
    const out = h.omap();
    if (opts != .object) return out;
    var it = opts.object.iterator();
    while (it.next()) |kv| {
        const key = kv.key_ptr.*;
        if (std.mem.eql(u8, key, "entity") or has(keys, key)) continue;
        const v = kv.value_ptr.*;
        if (std.mem.eql(u8, key, "feature") and (v == .object or v == .array)) {
            const list = h.olist();
            if (v == .object) {
                var fit = v.object.iterator();
                while (fit.next()) |f| list.array.append(plain(f.value_ptr.*, f.key_ptr.*)) catch {};
            } else {
                for (v.array.data.items) |f| list.array.append(plain(f, h.get_str(f, "name"))) catch {};
            }
            h.setp(out, key, list);
        } else if (std.mem.eql(u8, key, "test")) {
            h.setp(out, key, plain(v, null));
        } else {
            h.setp(out, key, v);
        }
    }
    return out;
}

fn plain(val: Value, name: ?[]const u8) Value {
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
