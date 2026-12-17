// ProjectName SDK utility: option

const std = @import("std");
const h = @import("../core/helpers.zig");
const ctxmod = @import("../core/context.zig");
const schema = @import("../core/schema.zig");
const jsonparse = @import("jsonparse.zig");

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
    /// The value of an option that is off, as JSON.
    default: ?[]const u8 = null,
    feature: ?[]const u8 = null,
    key: ?[]const u8 = null,
    derive: ?*const fn (Value) Value = null,

    pub fn default_value(self: *const OptionEntry) Value {
        const text = self.default orelse return h.vnull();
        return jsonparse.json_parse(text) catch @panic("an option default is JSON");
    }
};

/// Every option record, in slot order.
pub const OPTION: []const OptionEntry = &schema.OPTION;

const SIZE = schema.OPTION.len;

/// What make_options derives, in the slots after the options.
pub const DERIVED = struct {
    pub const featureorder = OptionEntry{ .slot = SIZE };
    pub const testmode = OptionEntry{ .slot = SIZE + 1 };
    pub const scheme = OptionEntry{ .slot = SIZE + 2 };
    pub const allowmethod = OptionEntry{ .slot = SIZE + 3, .derive = derive_allowmethod };
    pub const allowop = OptionEntry{ .slot = SIZE + 4, .derive = derive_allowop };
};

fn derive_allowmethod(options: Value) Value {
    return allow_set(walk(options, path("allow.method")));
}

fn derive_allowop(options: Value) Value {
    return allow_set(walk(options, path("allow.op")));
}

/// The derived values, as make_options gives them to the table.
pub const OptionDerived = struct {
    featureorder: Value,
    testmode: bool,
    scheme: Value,
    allowmethod: Value,
    allowop: Value,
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
            options = client.options_map();
        }
    }
    if (e.derive) |derive| return derive(options);
    if (!e.active) return e.default_value();
    return walk(options, e.path);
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

/// One predicate for the constructor's credential check and the mark a call carries.
pub fn secrets_active(ctx: *Context) bool {
    return h.veq(feature_option(ctx, "secrets", "active"), h.vbool(true));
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
        if (val != .null) h.setp(out, key, val);
    }
    return out;
}

/// Each option read once at its path, or its default where it is off, then the derived values.
pub fn make_option_table(opts: Value, derived: OptionDerived) []const Value {
    const table = h.A().alloc(Value, SIZE + 5) catch @panic("out of memory");
    for (&schema.OPTION) |*e| {
        table[e.slot] = if (e.active) walk(opts, e.path) else e.default_value();
    }
    table[DERIVED.featureorder.slot] = derived.featureorder;
    table[DERIVED.testmode.slot] = h.vbool(derived.testmode);
    table[DERIVED.scheme.slot] = derived.scheme;
    table[DERIVED.allowmethod.slot] = derived.allowmethod;
    table[DERIVED.allowop.slot] = derived.allowop;
    return table;
}

pub const Refusal = struct {
    entry: *const OptionEntry,
    at: []const u8,
    moved: bool,
};

/// Where a caller set a moved or retired option: the first, by id.
pub fn refused_option(opts: Value) ?Refusal {
    for (&schema.OPTION) |*e| {
        for (e.was) |at| {
            if (lookup(opts, at) != null) return .{ .entry = e, .at = at, .moved = true };
        }
        if (e.retired != null and lookup(opts, e.path) != null) {
            return .{ .entry = e, .at = e.path, .moved = false };
        }
    }
    return null;
}

/// The names a comma-separated allow option lists, upper-cased.
pub fn allow_set(list: Value) Value {
    const set = h.omap();
    if (list != .string) return set;
    var it = std.mem.splitScalar(u8, list.string, ',');
    while (it.next()) |raw| {
        const name = std.mem.trim(u8, raw, " \t\r\n");
        if (name.len == 0) continue;
        h.setp(set, std.ascii.allocUpperString(h.A(), name) catch name, h.vbool(true));
    }
    return set;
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

/// Sets a value at a dotted path, making the maps on the way.
pub fn place(node: Value, at: []const u8, value: Value) void {
    var cur = node;
    var keys = std.mem.splitScalar(u8, at, '.');
    var key = keys.next() orelse return;
    while (keys.next()) |next| {
        var inner = child(cur, key);
        if (inner != .object) {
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
