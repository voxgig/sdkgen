// ProjectName SDK utility: make_options

const std = @import("std");
const vs = @import("voxgig-struct");
const h = @import("../core/helpers.zig");
const err = @import("../core/error.zig");
const ctxmod = @import("../core/context.zig");
const schema = @import("../core/schema.zig");
const ring = @import("../core/ring.zig");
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

    const config = ctx.config;
    var cfgopts: Value = switch (h.getp(config, "options")) {
        .object => |m| .{ .object = m },
        else => h.omap(),
    };
    const sdkname: []const u8 = switch (h.getpath(&.{ "main", "name" }, config)) {
        .string => |s| if (0 < s.len) s else "SDK",
        else => "SDK",
    };

    if (ring.place_of(options)) |at| {
        return ctx.fail("options_invalid", fmt("{s}: the {s} option is a circular reference", .{ sdkname, at }));
    }
    var opts = h.clone(options);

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

    // The chosen set's auth options and exchange sit beneath the caller's, as
    // the primary's do. A set of several schemes places each where the API
    // declares it.
    const chosen = try auth_set(ctx, cleancfg, config, options, opts, cfgopts, sdkname);
    const set: Value = if (chosen) |c| c.set else h.vnull();
    var cfgfeature = h.getp(config, "feature");
    if (set == .object) {
        const members = schemes_of(set);
        const lone: Value = if (1 == members.len) members[0] else h.vnull();
        const setname = h.scalar_str(h.getp(set, "name"));
        if (lone == .null) {
            inline for (SCHEME_AUTH) |key| {
                const given = read(options, "auth." ++ key);
                if (!(given == .null or (given == .string and 0 == given.string.len))) {
                    return ctx.fail("set_placement", clean_text(cleancfg, fmt(
                        "{s}: the auth set '{s}' places each of its schemes where the API declares " ++
                            "it, so it takes no {s} option",
                        .{ sdkname, setname, option.path("auth." ++ key) },
                    )));
                }
            }
            const secretname = option.walk(opts, option.feature_path("secrets", "name"));
            if (h.getp(cfgfeature, "secrets") != .null and secretname == .string and 0 < secretname.string.len) {
                return ctx.fail("secrets_name", clean_text(cleancfg, fmt(
                    "{s}: the auth set '{s}' asks the secrets feature for each of its credentials " ++
                        "by its option's id, so it takes no {s} option",
                    .{ sdkname, setname, option.feature_path("secrets", "name") },
                )));
            }
        }
        if (lone == .null or h.getp(lone, "auth") == .object) {
            cfgopts = scheme_auth(cfgopts, if (lone == .null) h.omap() else h.getp(lone, "auth"));
        }
        const exchanged = set_exchange(cfgfeature, cfgopts, set);
        cfgfeature = exchanged.feature;
        cfgopts = exchanged.cfgopts;
    }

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
    place(layers, fpath, feature_layer(cfgfeature, opts, cfgopts, option.walk(opts, fpath)));
    const beneath = overlay(h.clone(cfgopts), layers);
    // A header of the caller's replaces the default of its name in any case.
    utility.drop_headers(read(beneath, "headers"), h.keysof_vec(read(opts, "headers")));
    const merged = overlay(beneath, opts);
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
            // A feature's option is required only where that feature is active.
            if (entry.feature) |name| {
                if (!feature_active(opts, name)) continue;
            }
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

    // Where the project requires its credential, a client is refused without
    // the chosen set's, unless auth is off, the client is in test mode, or the
    // secrets or station feature supplies it later. With none chosen, every set
    // is named.
    var required: std.ArrayList(Value) = .empty;
    const sets = h.getp(config, "sets");
    if (sets == .array) {
        for (sets.array.data.items) |each| {
            if (0 < ids_of(each, "credential").len) required.append(h.A(), each) catch {};
        }
    }
    var credential: std.ArrayList([]const u8) = .empty;
    if (set == .object) {
        for (ids_of(set, "credential")) |id| credential.append(h.A(), option.path(id)) catch {};
    } else {
        for (ids_of(config, "credential")) |at| credential.append(h.A(), at) catch {};
    }
    var missing: std.ArrayList([]const u8) = .empty;
    for (credential.items) |at| {
        const have = switch (option.walk(opts, at)) {
            .string => |v| 0 < v.len,
            else => false,
        };
        if (!have) missing.append(h.A(), at) catch {};
    }
    if (0 < missing.items.len and !auth_off and !testmode and !secrets_active(opts)) {
        const first = if (chosen) |c| std.mem.eql(u8, c.by, "first") else false;
        var what: []const u8 = undefined;
        if (first and 1 < required.items.len) {
            var parts: std.ArrayList([]const u8) = .empty;
            for (required.items) |each| {
                var named: std.ArrayList([]const u8) = .empty;
                for (ids_of(each, "credential")) |id| named.append(h.A(), fmt("`{s}`", .{option.path(id)})) catch {};
                parts.append(h.A(), join(named.items, " and ")) catch {};
            }
            what = fmt("set {s}", .{join(parts.items, ", or ")});
        } else {
            what = fmt("set the {s} option{s}", .{ join(missing.items, " and "), if (1 < missing.items.len) "s" else "" });
        }
        return ctx.fail("auth_required", clean_text(cleancfg, fmt(
            "{s}: the API requires a credential: {s}, or, for a client that calls only " ++
                "endpoints needing no credential, set {s} to false",
            .{ sdkname, what, option.path("auth.active") },
        )));
    }

    var derived_set = h.vnull();
    if (set == .object and !auth_off) {
        place(opts, option.path("auth.scheme"), h.getp(set, "name"));
        var signs: Value = h.vnull();
        for (schemes_of(set)) |member| {
            if (std.mem.eql(u8, h.get_str(member, "kind") orelse "", "hmac")) {
                signs = member;
                break;
            }
        }
        if (0 < ids_of(set, "credential").len and signs != .null and !testmode and
            !is_true(option.walk(opts, option.feature_path("hmac", "active"))))
        {
            const why: []const u8 = if (h.getp(genv, "hmac") == .object)
                fmt("is not active: set {s}, or", .{option.feature_path("hmac", "active")})
            else
                "is not in this SDK:";
            return ctx.fail("hmac_inactive", clean_text(cleancfg, fmt(
                "{s}: the auth scheme '{s}' signs every request, and the hmac feature " ++
                    "that signs {s} choose another scheme with {s}",
                .{ sdkname, h.scalar_str(h.getp(signs, "name")), why, option.path("auth.scheme") },
            )));
        }
        derived_set = h.clone(set);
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
        .set = derived_set,
        .allowmethod = option.allow_set(read(opts, "allow.method")),
        .allowop = option.allow_set(read(opts, "allow.op")),
        .server = h.jo(&.{
            .{ "base", h.vbool(valued("base", options, h.vnull())) },
            .{ "variable", h.clone(own_variables(options)) },
        }),
    });

    return opts;
}

// The caller's own variables, else the option's own default; never the base URL's.
fn own_variables(options: Value) Value {
    const at = option.path("server.variable");
    if (option.lookup(options, at)) |own| return own;
    const e = option.entry("server.variable") orelse return h.vnull();
    return if (e.active) e.default_value() else h.vnull();
}

/// The secrets and station features supply the credential at the transport,
/// after the construction check and the auth step.
pub fn secrets_active(opts: Value) bool {
    return option.secrets_active(Context.new(.{ .options = opts }, null));
}

/// Whether the constructor turns a feature on, asked before there is a table.
fn feature_active(opts: Value, name: []const u8) bool {
    return is_true(option.feature_option(Context.new(.{ .options = opts }, null), name, "active"));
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

const Chosen = struct { set: Value, by: []const u8 };

/// The schemes of a set, none where it has no list.
fn schemes_of(set: Value) []const Value {
    const list = h.getp(set, "scheme");
    return if (list == .array) list.array.data.items else &.{};
}

// The strings of a list a map holds at a key.
fn ids_of(of: Value, key: []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const list = h.getp(of, key);
    if (list == .array) {
        for (list.array.data.items) |item| {
            if (item == .string) out.append(h.A(), item.string) catch {};
        }
    }
    return out.items;
}

// The set the caller names, else the server in use's, else the first whose
// every credential has a value, else the first.
fn auth_set(ctx: *Context, cleancfg: Value, config: Value, given: Value, opts: Value, cfgopts: Value, sdkname: []const u8) E!?Chosen {
    const sets = h.getp(config, "sets");
    if (sets != .array or 0 == sets.array.data.items.len) return null;
    if (is_false(read(given, "auth.active"))) return null;
    const list = sets.array.data.items;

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
    const name: []const u8 = if (asked == .string and 0 < asked.string.len) asked.string else switch (h.getp(server, "set")) {
        .string => |named| named,
        else => h.get_str(server, "scheme") orelse "",
    };
    if (0 < name.len) return .{ .set = try named_set(ctx, cleancfg, list, name, sdkname), .by = "name" };

    for (list) |each| {
        var met = true;
        for (schemes_of(each)) |member| {
            if (!scheme_met(member, opts, cfgopts)) met = false;
        }
        if (met) return .{ .set = each, .by = "met" };
    }
    return .{ .set = list[0], .by = "first" };
}

// Whether the caller's options, else the config's, give the record a value.
fn valued(id: ?[]const u8, opts: Value, cfgopts: Value) bool {
    const one = id orelse return false;
    const at = option.path(one);
    const own = option.walk(opts, at);
    const val = if (own == .null) option.walk(cfgopts, at) else own;
    return val == .string and 0 < val.string.len;
}

// A scheme has what it sends with: every slot's credential, or for a kind
// that refreshes its token, the token or what refreshes it.
fn scheme_met(scheme: Value, opts: Value, cfgopts: Value) bool {
    const slot = h.getp(scheme, "slot");
    const kind = h.get_str(scheme, "kind") orelse "";
    if (std.mem.eql(u8, kind, "client")) {
        return valued(h.get_str(slot, "token"), opts, cfgopts) or
            (valued(h.get_str(slot, "id"), opts, cfgopts) and valued(h.get_str(slot, "secret"), opts, cfgopts));
    }
    if (std.mem.eql(u8, kind, "refresh")) {
        return valued(h.get_str(slot, "token"), opts, cfgopts) or valued(h.get_str(slot, "refresh"), opts, cfgopts);
    }
    if (slot != .object) return true;
    var it = slot.object.iterator();
    while (it.next()) |kv| {
        if (!valued(if (kv.value_ptr.* == .string) kv.value_ptr.*.string else null, opts, cfgopts)) return false;
    }
    return true;
}

// The schemes' names of a set name, sorted, so a name matches in any order.
fn set_key(name: []const u8) []const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, name, '+');
    while (it.next()) |part| parts.append(h.A(), part) catch {};
    std.mem.sort([]const u8, parts.items, {}, str_less);
    return join(parts.items, "+");
}

// The names of the sets holding any of these schemes.
fn holding(list: []const Value, names: []const []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (list) |each| {
        for (schemes_of(each)) |member| {
            if (has(names, h.scalar_str(h.getp(member, "name")))) {
                out.append(h.A(), h.scalar_str(h.getp(each, "name"))) catch {};
                break;
            }
        }
    }
    return out.items;
}

// A set by its name, its schemes' names joined by + in any order, else the
// set a declared scheme, or a kind only one scheme has, is sent alone in.
fn named_set(ctx: *Context, cleancfg: Value, list: []const Value, name: []const u8, sdkname: []const u8) E!Value {
    const key = set_key(name);
    for (list) |each| {
        if (std.mem.eql(u8, key, set_key(h.scalar_str(h.getp(each, "name"))))) return each;
    }

    var named = false;
    var kinded: std.ArrayList([]const u8) = .empty;
    for (list) |each| {
        for (schemes_of(each)) |member| {
            const sn = h.scalar_str(h.getp(member, "name"));
            if (std.mem.eql(u8, sn, name)) named = true;
            if (std.mem.eql(u8, h.get_str(member, "kind") orelse "", name) and !has(kinded.items, sn)) {
                kinded.append(h.A(), sn) catch {};
            }
        }
    }
    const scheme: ?[]const u8 = if (named) name else if (1 == kinded.items.len) kinded.items[0] else null;

    if (scheme) |sn| {
        for (list) |each| {
            const members = schemes_of(each);
            if (1 == members.len and std.mem.eql(u8, sn, h.scalar_str(h.getp(members[0], "name")))) return each;
        }
        const sending = holding(list, &.{sn});
        var quoted: std.ArrayList([]const u8) = .empty;
        for (sending) |n| quoted.append(h.A(), fmt("'{s}'", .{n})) catch {};
        return ctx.fail("scheme_unknown", clean_text(cleancfg, fmt(
            "{s}: no set sends the auth scheme '{s}' alone: name {s}{s}",
            .{ sdkname, sn, if (1 == sending.len) "the set " else "one of the sets ", join(quoted.items, ", ") },
        )));
    }

    if (1 < kinded.items.len) {
        return ctx.fail("scheme_ambiguous", clean_text(cleancfg, fmt(
            "{s}: the API declares {d} '{s}' schemes: name one of {s}",
            .{ sdkname, kinded.items.len, name, join(holding(list, kinded.items), ", ") },
        )));
    }

    var names: std.ArrayList([]const u8) = .empty;
    for (list) |each| {
        const n = h.scalar_str(h.getp(each, "name"));
        if (0 < n.len) names.append(h.A(), n) catch {};
    }
    return ctx.fail("scheme_unknown", clean_text(cleancfg, fmt(
        "{s}: no auth scheme is named '{s}': the API declares {s}",
        .{ sdkname, name, if (0 == names.items.len) "none" else join(names.items, ", ") },
    )));
}

const Exchanged = struct { feature: Value, cfgopts: Value };

// The chosen set's exchange in the feature's options, where the model's hold
// the primary's. A key bound to an option of its own goes to that option.
fn set_exchange(cfgfeature: Value, cfgopts: Value, set: Value) Exchanged {
    var scheme: Value = h.vnull();
    for (schemes_of(set)) |member| {
        if (h.getp(member, "exchange") == .object) {
            scheme = member;
            break;
        }
    }
    const exchange = h.getp(scheme, "exchange");
    const secrets = h.getp(cfgfeature, "secrets");
    const fopts = h.getp(secrets, "options");
    if (exchange != .object or fopts != .object) return .{ .feature = cfgfeature, .cfgopts = cfgopts };

    const block = option.feature_path("secrets", "exchange");
    const own = h.omap();
    const placed = h.clone(cfgopts);
    var it = exchange.object.iterator();
    while (it.next()) |kv| {
        const bound: Value = if (std.mem.eql(u8, kv.key_ptr.*, "scope")) h.getpath(&.{ "slot", "scope" }, scheme) else h.vnull();
        const at = if (bound == .string)
            option.path(bound.string)
        else
            option.feature_path("secrets", fmt("exchange.{s}", .{kv.key_ptr.*}));
        if (std.mem.eql(u8, at, fmt("{s}.{s}", .{ block, kv.key_ptr.* }))) {
            h.setp(own, kv.key_ptr.*, h.clone(kv.value_ptr.*));
        } else {
            place(placed, at, h.clone(kv.value_ptr.*));
        }
    }
    const was = h.getp(fopts, "exchange");
    const options = h.omap();
    var oit = fopts.object.iterator();
    while (oit.next()) |kv| h.setp(options, kv.key_ptr.*, kv.value_ptr.*);
    h.setp(options, "exchange", overlay(if (was == .object) h.clone(was) else h.omap(), own));
    const feature = h.omap();
    var fit = cfgfeature.object.iterator();
    while (fit.next()) |kv| h.setp(feature, kv.key_ptr.*, kv.value_ptr.*);
    const declared = h.omap();
    var sit = secrets.object.iterator();
    while (sit.next()) |kv| h.setp(declared, kv.key_ptr.*, kv.value_ptr.*);
    h.setp(declared, "options", options);
    h.setp(feature, "secrets", declared);
    return .{ .feature = feature, .cfgopts = placed };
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

// Whether a feature starts: its switch may sit outside the feature map.
fn starts(name: []const u8, dflt: Value, opts: Value, cfgopts: Value) bool {
    const at = option.feature_path(name, "active");
    var on = option.walk(opts, at);
    if (on == .null) on = option.walk(cfgopts, at);
    return is_true(if (on == .null) h.getp(dflt, "active") else on);
}

// Each feature's defaults the client starts from: those of a feature the
// caller names, and of one that starts without being named.
fn feature_layer(cfgfeature: Value, opts: Value, cfgopts: Value, feature: Value) Value {
    const out = h.omap();
    if (cfgfeature != .object) return out;
    var it = cfgfeature.object.iterator();
    while (it.next()) |kv| {
        const dflt = h.getp(kv.value_ptr.*, "options");
        if (dflt != .object) continue;
        const given = h.getp(feature, kv.key_ptr.*);
        if (given != .object and (given != .null or !starts(kv.key_ptr.*, dflt, opts, cfgopts))) continue;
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
