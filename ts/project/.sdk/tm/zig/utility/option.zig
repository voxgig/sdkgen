// ProjectName SDK utility: option

const std = @import("std");
const h = @import("../core/helpers.zig");
const ctxmod = @import("../core/context.zig");
const schema = @import("../core/schema.zig");
const jsonparse = @import("jsonparse.zig");
const sdkroot = @import("../root.zig");

const Value = h.Value;
const Context = ctxmod.Context;

/// An option record as the schema carries it, or a value make_options derives.
pub const OptionEntry = struct {
    id: []const u8 = "",
    slot: usize = 0,
    path: []const u8 = "",
    home: ?[]const u8 = null,
    was: []const []const u8 = &.{},
    active: bool = false,
    required: bool = false,
    secret: bool = false,
    retired: ?[]const u8 = null,
    /// Why no scheme of the SDK reads this credential, where none does.
    unused: ?[]const u8 = null,
    earlier: ?OptionEarlier = null,
    /// The value of an option that is off, or of one the spec cannot type, as JSON.
    default: ?[]const u8 = null,
    /// What a test gives the option where the model requires it, as JSON.
    example: ?[]const u8 = null,
    feature: ?[]const u8 = null,
    key: ?[]const u8 = null,
    derive: ?*const fn (Value) Value = null,

    pub fn default_value(self: *const OptionEntry) Value {
        const text = self.default orelse return h.vnull();
        return jsonparse.json_parse(text) catch @panic("an option default is JSON");
    }

    pub fn example_value(self: *const OptionEntry) Value {
        const text = self.example orelse return h.vnull();
        return jsonparse.json_parse(text) catch @panic("an option example is JSON");
    }
};

/// A value of the kind `from` at `at`, refused with `code` and `text`.
pub const OptionEarlier = struct {
    at: []const u8,
    from: []const u8,
    code: []const u8,
    text: []const u8,
};

/// Every option record, in slot order.
pub const OPTION: []const OptionEntry = &schema.OPTION;

const SIZE = schema.OPTION.len;

/// What make_options derives, in the slots after the options.
pub const DERIVED = struct {
    pub const featureorder = OptionEntry{ .slot = SIZE };
    pub const testmode = OptionEntry{ .slot = SIZE + 1 };
    pub const set = OptionEntry{ .slot = SIZE + 2 };
    pub const allowmethod = OptionEntry{ .slot = SIZE + 3, .derive = derive_allowmethod };
    pub const allowop = OptionEntry{ .slot = SIZE + 4, .derive = derive_allowop };
    // A base the caller gave wins over a point's servers; its variables fill theirs.
    pub const server = OptionEntry{ .slot = SIZE + 5, .derive = derive_server };
};

fn derive_allowmethod(options: Value) Value {
    return allow_set(walk(options, path("allow.method")));
}

fn derive_allowop(options: Value) Value {
    return allow_set(walk(options, path("allow.op")));
}

fn derive_server(options: Value) Value {
    const variable = if (entry("server.variable")) |e| given_value(options, e) else h.vnull();
    return h.jo(&.{ .{ "base", h.vbool(true) }, .{ "variable", variable } });
}

/// The derived values, as make_options gives them to the table.
pub const OptionDerived = struct {
    featureorder: Value,
    testmode: bool,
    set: Value,
    allowmethod: Value,
    allowop: Value,
    server: Value,
};

pub fn entry(id: []const u8) ?*const OptionEntry {
    for (&schema.OPTION) |*e| {
        if (std.mem.eql(u8, id, e.id)) return e;
    }
    return null;
}

/// Where a caller sets an option, by its id.
pub fn path(id: []const u8) []const u8 {
    return if (entry(id)) |e| e.path else id;
}

/// What an option holds where nothing sets it: its default, or the spec's
/// where the spec carries one.
pub fn initial(id: []const u8) Value {
    const e = entry(id) orelse return h.vnull();
    if (null != e.default) return e.default_value();
    return walk(schema.shared_optspec(), e.path);
}

/// A value's JSON kind, by the names the option records use.
pub fn kind_of(val: Value) []const u8 {
    if (val == .null) return "null";
    if (val == .array) return "list";
    if (val == .object) return "map";
    if (val == .string) return "string";
    if (val == .bool) return "boolean";
    if (val == .integer or val == .float or val == .number_string) return "number";
    return "other";
}

// Each feature's options by the key its source reads.
fn feature_entry(name: []const u8, key: []const u8) ?*const OptionEntry {
    for (&schema.OPTION) |*e| {
        const f = e.feature orelse continue;
        const k = e.key orelse continue;
        if (std.mem.eql(u8, name, f) and std.mem.eql(u8, key, k)) return e;
    }
    return null;
}

/// An option's value, from the table the client's context carries. A copy,
/// since what the table holds is what every request reads.
pub fn option(ctx: *Context, e: ?*const OptionEntry) Value {
    return h.clone(held(ctx, e));
}

/// The table's own value, for a reader that only inspects it.
pub fn held(ctx: *Context, e: ?*const OptionEntry) Value {
    const it = e orelse return h.vnull();
    if (ctx.optable) |table| return slot(table, it.slot);
    return untabled(ctx, it);
}

// A context built by hand has no table: its options map is read as
// make_options would read it, else its client's table, else its client's options.
fn untabled(ctx: *Context, e: *const OptionEntry) Value {
    var options = ctx.options;
    if (options == .null) {
        if (ctx.client) |client| {
            if (client.rootctx) |root| {
                if (root.optable) |table| return slot(table, e.slot);
            }
            options = client.options();
        }
    }
    if (e.derive) |derive| return derive(options);
    return given_value(options, e);
}

fn given_value(options: Value, e: *const OptionEntry) Value {
    return if (e.active) walk(options, e.path) else e.default_value();
}

fn slot(table: []const Value, at: usize) Value {
    return if (at < table.len) table[at] else h.vnull();
}

pub fn config_option(ctx: *Context, e: ?*const OptionEntry) Value {
    const it = e orelse return h.vnull();
    return walk(child(ctx.config, "options"), it.path);
}

/// The option a caller sets at a path, as the config's `needs` names it.
pub fn option_at(ctx: *Context, at: []const u8) Value {
    for (&schema.OPTION) |*e| {
        if (e.active and std.mem.eql(u8, at, e.path)) return option(ctx, e);
    }
    return h.vnull();
}

/// A feature's option by the key its source reads. The feature need not be
/// in this SDK: one an extension supplies has only its place in the feature map.
pub fn feature_option(ctx: *Context, name: []const u8, key: []const u8) Value {
    if (feature_entry(name, key)) |e| return option(ctx, e);
    return h.clone(child(child(held(ctx, entry("feature")), name), key));
}

pub fn feature_path(name: []const u8, key: []const u8) []const u8 {
    if (feature_entry(name, key)) |e| return e.path;
    return std.fmt.allocPrint(h.A(), "{s}.{s}.{s}", .{ path("feature"), name, key }) catch key;
}

/// The client's set of schemes, none where auth is off; `declared_set` either way.
pub fn auth_set(ctx: *Context) Value {
    if (h.veq(held(ctx, entry("auth.active")), h.vbool(false))) return h.vnull();
    return declared_set(ctx);
}

/// The set the client chose, else the API's first; null where it declares none.
pub fn declared_set(ctx: *Context) Value {
    const chosen = held(ctx, &DERIVED.set);
    if (chosen == .object) return chosen;
    const sets = child(ctx.config, "sets");
    if (sets != .array or 0 == sets.array.data.items.len) return h.vnull();
    return sets.array.data.items[0];
}

/// A credential's value: what the secrets feature resolved, else the option's.
/// The feature is reached by name because a trimmed SDK has no such type.
pub fn held_option(ctx: *Context, id: ?[]const u8) Value {
    const one = id orelse return h.vnull();
    if (comptime @hasDecl(sdkroot, "SecretsFeature")) {
        if (ctx.client) |client| {
            for (client.features.items) |f| {
                if (!std.mem.eql(u8, f.name(), "secrets") or !f.active()) continue;
                const secrets: *sdkroot.SecretsFeature = @ptrCast(@alignCast(f.ptr));
                const resolved = secrets.held(one);
                if (0 < resolved.len) return h.vstr(resolved);
            }
        }
    }
    return held(ctx, entry(one));
}

/// Kept for a project's own code: the first scheme of the client's set.
pub fn scheme(ctx: *Context) Value {
    if (h.veq(held(ctx, entry("auth.active")), h.vbool(false))) return h.vnull();
    return declared_scheme(ctx);
}

pub fn declared_scheme(ctx: *Context) Value {
    const list = child(declared_set(ctx), "scheme");
    if (list != .array or 0 == list.array.data.items.len) return h.vnull();
    const first = list.array.data.items[0];
    const schemes = child(ctx.config, "schemes");
    if (schemes == .array) {
        for (schemes.array.data.items) |s| {
            if (h.veq(child(s, "name"), child(first, "name"))) return s;
        }
    }
    return first;
}

// The slot of each kind that holds the credential.
const CREDENTIAL_SLOT = [_][2][]const u8{
    .{ "apikey", "key" },   .{ "bearer", "token" },  .{ "basic", "user" }, .{ "hmac", "id" },
    .{ "client", "token" }, .{ "refresh", "token" },
};

/// The id of the option a scheme's slot binds; the credential's slot by default.
pub fn slot_id(of: Value, name: ?[]const u8) ?[]const u8 {
    const slots = child(of, "slot");
    if (slots != .object) return null;
    const one = name orelse kind_slot: {
        const kind = switch (child(of, "kind")) {
            .string => |k| k,
            else => "",
        };
        for (CREDENTIAL_SLOT) |pair| {
            if (std.mem.eql(u8, pair[0], kind)) break :kind_slot pair[1];
        }
        return null;
    };
    return switch (child(slots, one)) {
        .string => |id| id,
        else => null,
    };
}

/// One predicate for the constructor's credential check and the mark a call carries.
pub fn secrets_active(ctx: *Context) bool {
    return h.veq(feature_option(ctx, "secrets", "active"), h.vbool(true)) or
        h.veq(feature_option(ctx, "station", "active"), h.vbool(true));
}

/// A feature's options in the shape its own model declares, wherever a project sets them.
pub fn feature_options(ctx: *Context, name: []const u8) Value {
    const given = h.clone(child(held(ctx, entry("feature")), name));
    const out = if (given == .object) given else h.omap();
    const prefix = std.fmt.allocPrint(h.A(), "{s}.{s}.", .{ path("feature"), name }) catch return out;
    // Every moved key goes before any is restored, since options may swap paths.
    for (&schema.OPTION) |*e| {
        const f = e.feature orelse continue;
        const key = e.key orelse continue;
        if (!std.mem.eql(u8, name, f) or !std.mem.startsWith(u8, e.path, prefix)) continue;
        const rest = e.path[prefix.len..];
        if (std.mem.eql(u8, rest, key)) continue;
        const first = rest[0 .. std.mem.indexOfScalar(u8, rest, '.') orelse rest.len];
        _ = out.object.fetchOrderedRemove(first);
    }
    for (&schema.OPTION) |*e| {
        const f = e.feature orelse continue;
        const key = e.key orelse continue;
        if (!std.mem.eql(u8, name, f)) continue;
        const val = option(ctx, e);
        if (val != .null) place(out, key, val);
    }
    return out;
}

/// Each option read once at its path, or its default where it is off, then the derived values.
pub fn make_option_table(opts: Value, derived: OptionDerived) []const Value {
    const table = h.A().alloc(Value, SIZE + 6) catch @panic("out of memory");
    for (&schema.OPTION) |*e| table[e.slot] = given_value(opts, e);
    table[DERIVED.featureorder.slot] = derived.featureorder;
    table[DERIVED.testmode.slot] = h.vbool(derived.testmode);
    table[DERIVED.set.slot] = derived.set;
    table[DERIVED.allowmethod.slot] = derived.allowmethod;
    table[DERIVED.allowop.slot] = derived.allowop;
    table[DERIVED.server.slot] = derived.server;
    return table;
}

/// An option a caller set in a form or at a path the client no longer takes:
/// refused with `code`, as `the <at> option <text>`.
pub const Refusal = struct {
    code: []const u8,
    at: []const u8,
    text: []const u8,
};

/// The refusal for the deepest path set in a former form, at an earlier path,
/// at all where retired, or where no scheme reads it, the first in slot order
/// of paths as deep.
pub fn refused_option(opts: Value) ?Refusal {
    var refused: ?Refusal = null;
    for (&schema.OPTION) |*e| {
        if (e.earlier) |earlier| {
            if (deeper(refused, earlier.at)) {
                if (lookup(opts, earlier.at)) |val| {
                    if (former(val, earlier)) refused = .{ .code = earlier.code, .at = earlier.at, .text = earlier.text };
                }
            }
        }
        if (e.active) for (e.was) |at| {
            if (!deeper(refused, at) or lookup(opts, at) == null) continue;
            refused = .{ .code = "option_moved", .at = at, .text = std.fmt.allocPrint(
                h.A(),
                "has moved: set {s} instead",
                .{moved_to(at)},
            ) catch at };
        };
        if (e.retired) |reason| {
            if (deeper(refused, e.path) and lookup(opts, e.path) != null) refused = .{
                .code = "option_retired",
                .at = e.path,
                .text = std.fmt.allocPrint(h.A(), "is retired{s}{s}", .{ if (reason.len == 0) "" else ": ", reason }) catch reason,
            };
        }
        if (e.unused) |reason| {
            // A former path an active option lists has moved instead.
            const text = std.fmt.allocPrint(h.A(), "is not used: {s}", .{reason}) catch reason;
            if (unused_at(refused, opts, e.path)) refused = .{ .code = "option_unused", .at = e.path, .text = text };
            for (e.was) |at| {
                if (unused_at(refused, opts, at)) refused = .{ .code = "option_unused", .at = at, .text = text };
            }
        }
    }
    return refused;
}

fn unused_at(refused: ?Refusal, opts: Value, at: []const u8) bool {
    return deeper(refused, at) and lookup(opts, at) != null and 0 == moved_to(at).len;
}

fn deeper(refused: ?Refusal, at: []const u8) bool {
    const named = refused orelse return true;
    return depth(named.at) < depth(at);
}

fn depth(dotted: []const u8) usize {
    return std.mem.count(u8, dotted, ".") + 1;
}

// Whether a value has the JSON kind an option took before.
fn former(val: Value, earlier: OptionEarlier) bool {
    const from = earlier.from;
    if (std.mem.eql(u8, from, "null")) return val == .null;
    if (std.mem.eql(u8, from, "list")) return val == .array;
    if (std.mem.eql(u8, from, "string")) return val == .string;
    if (std.mem.eql(u8, from, "boolean")) return val == .bool;
    if (std.mem.eql(u8, from, "number")) return val == .integer or val == .float or val == .number_string;
    if (!std.mem.eql(u8, from, "map") or val != .object) return false;
    // Under a path that holds options, a map is the former one where a key
    // begins none of their paths.
    var it = val.object.iterator();
    while (it.next()) |kv| {
        if (!begins_path(earlier.at, kv.key_ptr.*)) return true;
    }
    return false;
}

fn begins_path(at: []const u8, key: []const u8) bool {
    const under = std.fmt.allocPrint(h.A(), "{s}.{s}", .{ at, key }) catch return false;
    for (&schema.OPTION) |*e| {
        if (!e.active or !std.mem.startsWith(u8, e.path, under)) continue;
        if (e.path.len == under.len or '.' == e.path[under.len]) return true;
    }
    return false;
}

// The paths of every option an earlier path became, sorted.
fn moved_to(at: []const u8) []const u8 {
    var paths: std.ArrayList([]const u8) = .empty;
    for (&schema.OPTION) |*e| {
        if (!e.active) continue;
        for (e.was) |was| {
            if (std.mem.eql(u8, was, at)) paths.append(h.A(), e.path) catch {};
        }
    }
    std.mem.sort([]const u8, paths.items, {}, path_less);
    return std.mem.join(h.A(), " or ", paths.items) catch at;
}

fn path_less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// The names an allow option lists, trimmed and upper-cased.
pub fn allow_set(list: Value) Value {
    const set = h.omap();
    if (list != .array) return set;
    for (list.array.data.items) |item| {
        if (item != .string) continue;
        const name = std.mem.trim(u8, item.string, &std.ascii.whitespace);
        if (0 == name.len) continue;
        h.setp(set, std.ascii.allocUpperString(h.A(), name) catch name, h.vbool(true));
    }
    return set;
}

/// A list option as a message prints it: its items joined by commas.
pub fn listed(list: Value) []const u8 {
    if (list != .array) return "";
    var names: std.ArrayList([]const u8) = .empty;
    for (list.array.data.items) |item| names.append(h.A(), h.scalar_str(item)) catch {};
    return std.mem.join(h.A(), ",", names.items) catch "";
}

pub fn allows(set: Value, item: []const u8) bool {
    if (set != .object or item.len == 0) return false;
    const upper = std.ascii.allocUpperString(h.A(), item) catch return false;
    return set.object.get(upper) != null;
}

/// The value at a dotted path through nested maps; a stored null stays null.
pub fn walk(node: Value, at: []const u8) Value {
    return lookup(node, at) orelse h.vnull();
}

/// Sets a value at a dotted path, making the maps absent on the way. A value
/// on the way that is not a map is left for validation to refuse.
pub fn place(node: Value, at: []const u8, value: Value) void {
    var cur = node;
    var keys = std.mem.splitScalar(u8, at, '.');
    var key = keys.next() orelse return;
    while (keys.next()) |next| {
        var inner = child(cur, key);
        if (inner != .object) {
            if (inner != .null) return;
            inner = h.omap();
            h.setp(cur, key, inner);
        }
        cur = inner;
        key = next;
    }
    h.setp(cur, key, value);
}

/// The value at a dotted path, where it is set, null included.
pub fn lookup(node: Value, at: []const u8) ?Value {
    var cur = node;
    var it = std.mem.splitScalar(u8, at, '.');
    while (it.next()) |key| {
        cur = switch (cur) {
            .object => |m| m.get(key) orelse return null,
            else => return null,
        };
    }
    return cur;
}

fn child(node: Value, key: []const u8) Value {
    return switch (node) {
        .object => |m| m.get(key) orelse h.vnull(),
        else => h.vnull(),
    };
}
