// Shared feature-test harness (mirrors the fh* helpers in tm/go/test/
// feature_test.go and tm/rust/tests/common/mod.rs). Feature behaviour is
// unit-tested by driving each feature through a faithful miniature of the
// real operation pipeline against a configurable mock transport — the same
// hook order and short-circuit rules as the generated entity op code, but
// with no live server and no API-specific fixtures.
//
// This file holds NO `test {}` blocks: it is `@import`ed by the behaviour
// suites (feature_test.zig, pipeline_test.zig, primary_utility_test.zig), so
// it must not add test cases of its own. Everything allocates from the
// process arena (h.A()) exactly like the rest of the SDK, so the zig test
// allocator's leak checks never see harness data.

const std = @import("std");
const sdk = @import("sdk");

pub const h = sdk.h;
pub const Value = sdk.Value;
pub const Fetcher = sdk.Fetcher;
pub const Context = sdk.Context;
pub const SdkError = sdk.h.SdkError;
pub const E = sdk.h.E;

fn vnull() Value {
    return Value{ .null = {} };
}

// A live client over `opts`, given a plain base where they name none, so a
// server variable of the API's own URL cannot refuse it, and auth switched off
// where they set no credential, so neither can the credential its scheme needs.
pub fn live_client(opts: Value) *sdk.SDK {
    const o: Value = if (opts == .object) opts else h.omap();
    if (h.getp(o, "base") != .string) h.setp(o, "base", h.vstr("http://localhost:8080"));
    if (!credentialed(o) and h.getp(o, "auth") == .null) h.setp(o, "auth", auth_off());
    return switch (sdk.SDK.new(at_path(o))) {
        .ok => |client| client,
        .err => |e| std.debug.panic("{s}", .{e.msg}),
    };
}

/// The auth option of a client that sends no credential.
pub fn auth_off() Value {
    return h.jo(&.{.{ "active", h.vbool(false) }});
}

/// Whether the options set a credential any scheme of the API binds.
pub fn credentialed(opts: Value) bool {
    for (every_slot()) |id| {
        const set = sdk.option.walk(opts, id_home(id));
        if (set == .string and 0 < set.string.len) return true;
    }
    return false;
}

/// The API's sets of schemes, none where it declares no auth.
pub fn sets() []const Value {
    const list = h.getp(sdk.make_config(), "sets");
    return if (list == .array) list.array.data.items else &.{};
}

pub fn schemes_of(set: Value) []const Value {
    const list = h.getp(set, "scheme");
    return if (list == .array) list.array.data.items else &.{};
}

// Each option a slot of a scheme of the API binds, once.
fn every_slot() []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const schemes = h.getp(sdk.make_config(), "schemes");
    var lists: std.ArrayList([]const Value) = .empty;
    if (schemes == .array) lists.append(h.A(), schemes.array.data.items) catch {};
    for (sets()) |set| lists.append(h.A(), schemes_of(set)) catch {};
    for (lists.items) |list| {
        for (list) |scheme| {
            const slots = h.getp(scheme, "slot");
            if (slots != .object) continue;
            var it = slots.object.iterator();
            while (it.next()) |kv| {
                if (kv.value_ptr.* == .string and !among(kv.value_ptr.string, out.items)) {
                    out.append(h.A(), kv.value_ptr.string) catch {};
                }
            }
        }
    }
    return out.items;
}

/// The set a client of these options sends, were its auth on: the one they
/// name, else their server's, else the first whose every credential they set,
/// else the first; null where the API declares none. Unlike the ts helper it
/// ignores auth.active, which the cases here check themselves.
pub fn set_of(opts: Value) Value {
    const scope = h.omap();
    var ids: std.ArrayList([]const u8) = .empty;
    ids.appendSlice(h.A(), &.{ "auth.scheme", "server.name", "base" }) catch {};
    for (every_slot()) |id| ids.append(h.A(), id) catch {};
    for (ids.items) |id| {
        const at = id_home(id);
        if (sdk.option.lookup(opts, at)) |val| place(scope, at, h.clone(val), false);
    }
    const chosen = sdk.option.declared_set(sdk.test_sdk(vnull(), as_given(scope)).get_root_ctx());
    for (sets()) |set| {
        if (h.veq(h.getp(set, "name"), h.getp(chosen, "name"))) return set;
    }
    return vnull();
}

/// The scheme of the set a client of these options sends, where that set
/// holds one, as the config's schemes list it; null otherwise.
pub fn scheme_of(opts: Value) Value {
    const members = schemes_of(set_of(opts));
    if (1 != members.len) return vnull();
    const schemes = h.getp(sdk.make_config(), "schemes");
    if (schemes == .array) {
        for (schemes.array.data.items) |s| {
            if (h.veq(h.getp(s, "name"), h.getp(members[0], "name"))) return s;
        }
    }
    return members[0];
}

pub fn kind_of(scheme: Value) []const u8 {
    return h.get_str(scheme, "kind") orelse "";
}

/// These options with `key` at the first option of the set they send and
/// `pass` at the second: a Basic password, a signing secret, or a second key.
pub fn bound(opts: Value, key: ?[]const u8, pass: ?[]const u8) Value {
    const out = h.omap();
    if (opts == .object) {
        var it = opts.object.iterator();
        while (it.next()) |kv| h.setp(out, kv.key_ptr.*, kv.value_ptr.*);
    }
    const ids = set_ids(set_of(out));
    if (key) |k| {
        if (0 < ids.len) sdk.option.place(out, id_home(ids[0]), h.vstr(k));
    }
    if (pass) |p| {
        if (1 < ids.len) sdk.option.place(out, id_home(ids[1]), h.vstr(p));
    }
    return out;
}

/// Where a test sets the option of an id: the generator's path for it.
pub fn id_home(id: []const u8) []const u8 {
    return home_of(sdk.option.path(id));
}

// ---- options ----------------------------------------------------------------

const Move = struct { from: []const u8, to: []const u8 };

fn deeper(_: void, a: Move, b: Move) bool {
    return std.mem.count(u8, a.from, ".") > std.mem.count(u8, b.from, ".");
}

// Each option the model sets elsewhere than the generator: from where, to
// where, deepest first.
fn moves(to_path: bool) []const Move {
    var out: std.ArrayList(Move) = .empty;
    for (sdk.option.OPTION) |*entry| {
        const home = entry.home orelse continue;
        out.append(h.A(), if (to_path) .{ .from = home, .to = entry.path } else .{ .from = entry.path, .to = home }) catch {};
    }
    std.mem.sort(Move, out.items, {}, deeper);
    return out.items;
}

/// Options a test writes at the generator's paths, at this SDK's model paths,
/// with each one this SDK requires that the test leaves out.
pub fn at_path(opts: Value) Value {
    return filled(cleared(as_given(opts)));
}

/// The same with nothing added: for a test whose subject is an option left out.
pub fn as_given(opts: Value) Value {
    return moved(opts, moves(true));
}

// Options less each retired one they only clear, which this SDK refuses in any form.
fn cleared(opts: Value) Value {
    if (opts != .object) return opts;
    for (sdk.option.OPTION) |*entry| {
        if (null != entry.retired) return changed(opts, {}, clear);
    }
    return opts;
}

fn clear(_: void, out: Value) void {
    for (sdk.option.OPTION) |*entry| {
        if (null == entry.retired) continue;
        const val = sdk.option.walk(out, entry.path);
        if (h.veq(val, h.vbool(false)) or h.veq(val, h.vstr(""))) _ = take(out, entry.path);
    }
}

/// Options this SDK hands back, where the generator sets them.
pub fn at_home(opts: Value) Value {
    return moved(opts, moves(false));
}

/// Where this SDK sets an option a test names by its id or by a path it was
/// set at. A name no option has, beneath one that has, follows it.
pub fn path_of(name: []const u8) []const u8 {
    const table = option_names();
    var head: ?[]const u8 = null;
    for (table.by_name.keys()) |n| {
        if (!std.mem.eql(u8, name, n) and !below(name, n)) continue;
        if (head == null or n.len > head.?.len) head = n;
    }
    const found = head orelse return renamed(name, moves(true));
    const e = table.by_name.get(found).?;
    return std.mem.concat(h.A(), u8, &.{ e.path, name[found.len..] }) catch name;
}

pub fn home_of(path: []const u8) []const u8 {
    return renamed(path, moves(false));
}

/// A client with features of a test's own: zig takes them beside the
/// options, so only the options move.
pub fn extended_client(opts: Value, extend: []const sdk.Feature) sdk.NewResult {
    return sdk.SDK.new_with(at_path(opts), extend);
}

fn renamed(path: []const u8, list: []const Move) []const u8 {
    var found: ?Move = null;
    for (list) |m| {
        const under = std.mem.startsWith(u8, path, m.from) and path.len > m.from.len and path[m.from.len] == '.';
        if (!std.mem.eql(u8, path, m.from) and !under) continue;
        if (found == null or m.from.len > found.?.from.len) found = m;
    }
    const m = found orelse return path;
    return std.mem.concat(h.A(), u8, &.{ m.to, path[m.from.len..] }) catch path;
}

fn named(item: Value) ?[]const u8 {
    const name = h.getp(item, "name");
    return if (name == .string) name.string else null;
}

fn str_less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

// Deepest first, each value leaves the maps it emptied and merges into a map
// already at its new path.
fn moved(opts: Value, list: []const Move) Value {
    if (list.len == 0 or opts != .object) return opts;
    return changed(opts, list, move_each);
}

fn move_each(list: []const Move, out: Value) void {
    for (list) |m| {
        if (take(out, m.from)) |val| put(out, m.to, val);
    }
}

// The options the model requires, each with the value a test that leaves it out gives.
fn asked() []const *const Entry {
    var out: std.ArrayList(*const Entry) = .empty;
    for (sdk.option.OPTION) |*entry| {
        if (null != entry.example) out.append(h.A(), entry) catch {};
    }
    return out.items;
}

/// Options at their paths, with the example of each required one a live client
/// lacks: a feature's only where they, or the model, turn the feature on, and
/// for the scheme the set their own credential chooses.
pub fn filled(opts: Value) Value {
    const entries = asked();
    if (0 == entries.len) return opts;
    return changed(if (opts == .object) opts else h.omap(), entries, fill);
}

fn fill(entries: []const *const Entry, out: Value) void {
    for ([_][]const u8{ "test.active", "feature.test.active" }) |id| {
        if (h.veq(sdk.option.walk(out, path_of(id)), h.vbool(true))) return;
    }
    for (entries) |entry| {
        if (!vacant(out, entry.path)) continue;
        if (entry.feature) |feature| {
            if (!turned_on(out, feature)) continue;
        }
        const set = if (std.mem.eql(u8, entry.id, "auth.scheme")) set_of(at_home(out)) else vnull();
        const name = h.getp(set, "name");
        put(out, entry.path, if (name == .string and 0 < name.string.len) name else entry.example_value());
    }
}

// Whether a value put at a path would replace none.
fn vacant(opts: Value, path: []const u8) bool {
    var node = opts;
    var keys = std.mem.splitScalar(u8, path, '.');
    while (keys.next()) |key| {
        if (node != .object) return false;
        node = node.object.get(key) orelse return true;
    }
    return false;
}

// The options of a client that sets none, read once.
var started_options: ?Value = null;

fn turned_on(opts: Value, feature: []const u8) bool {
    const at = path_of(std.mem.concat(h.A(), u8, &.{ "feature.", feature, ".active" }) catch return false);
    const own = sdk.option.walk(opts, at);
    if (own != .null) return h.veq(own, h.vbool(true));
    if (null == started_options) started_options = sdk.test_sdk(vnull(), vnull()).options();
    return h.veq(sdk.option.walk(started_options.?, at), h.vbool(true));
}

// A copy of options, changed while a feature list is the map it names.
fn changed(opts: Value, context: anytype, comptime change: fn (@TypeOf(context), Value) void) Value {
    const out = h.clone(opts);
    const flist = h.getp(out, "feature");
    if (flist == .array) {
        const fmap = h.omap();
        for (flist.array.data.items) |item| {
            const name = named(item) orelse continue;
            const rest = h.clone(item);
            h.del_prop(rest, h.vstr("name"));
            h.setp(fmap, name, rest);
        }
        h.setp(out, "feature", fmap);
    }
    change(context, out);
    if (flist == .array) {
        const fmap = h.to_map(h.getp(out, "feature"));
        const items = h.olist();
        var listed: std.ArrayList([]const u8) = .empty;
        for (flist.array.data.items) |item| {
            const name = named(item) orelse {
                items.array.append(item) catch {};
                continue;
            };
            listed.append(h.A(), name) catch {};
            items.array.append(held(fmap, name)) catch {};
        }
        var rest: std.ArrayList([]const u8) = .empty;
        if (fmap == .object) {
            var it = fmap.object.iterator();
            outer: while (it.next()) |kv| {
                for (listed.items) |name| {
                    if (std.mem.eql(u8, name, kv.key_ptr.*)) continue :outer;
                }
                rest.append(h.A(), kv.key_ptr.*) catch {};
            }
        }
        std.mem.sort([]const u8, rest.items, {}, str_less);
        for (rest.items) |name| items.array.append(held(fmap, name)) catch {};
        h.setp(out, "feature", items);
    }
    return out;
}

fn held(fmap: Value, name: []const u8) Value {
    const item = h.jo(&.{.{ "name", h.vstr(name) }});
    const given = h.getp(fmap, name);
    if (given == .object) {
        var it = given.object.iterator();
        while (it.next()) |kv| h.setp(item, kv.key_ptr.*, kv.value_ptr.*);
    }
    return item;
}

// The value at a path, removed with every map that held only it; null is a value.
fn take(node: Value, path: []const u8) ?Value {
    var keys: std.ArrayList([]const u8) = .empty;
    var split = std.mem.splitScalar(u8, path, '.');
    while (split.next()) |key| keys.append(h.A(), key) catch {};
    var chain: std.ArrayList(Value) = .empty;
    chain.append(h.A(), node) catch {};
    for (keys.items[0 .. keys.items.len - 1]) |key| {
        const at = chain.items[chain.items.len - 1];
        const next = if (at == .object) at.object.get(key) else null;
        if (next == null or next.? != .object) return null;
        chain.append(h.A(), next.?) catch {};
    }
    const last = chain.items[chain.items.len - 1];
    if (last != .object) return null;
    const removed = last.object.fetchOrderedRemove(keys.items[keys.items.len - 1]) orelse return null;
    var i = chain.items.len - 1;
    while (0 < i and chain.items[i].object.count() == 0) : (i -= 1) {
        _ = chain.items[i - 1].object.fetchOrderedRemove(keys.items[i - 1]);
    }
    return removed.value;
}

fn put(node: Value, path: []const u8, val: Value) void {
    var keys: std.ArrayList([]const u8) = .empty;
    var split = std.mem.splitScalar(u8, path, '.');
    while (split.next()) |key| keys.append(h.A(), key) catch {};
    var at = node;
    for (keys.items[0 .. keys.items.len - 1]) |key| {
        var next = h.getp(at, key);
        if (next != .object) {
            next = h.omap();
            h.setp(at, key, next);
        }
        at = next;
    }
    const last = keys.items[keys.items.len - 1];
    const here = h.getp(at, last);
    if (here == .object and val == .object) {
        const merged = h.omap();
        var git = val.object.iterator();
        while (git.next()) |kv| h.setp(merged, kv.key_ptr.*, kv.value_ptr.*);
        var hit = here.object.iterator();
        while (hit.next()) |kv| h.setp(merged, kv.key_ptr.*, kv.value_ptr.*);
        h.setp(at, last, merged);
        return;
    }
    h.setp(at, last, val);
}

// ---- options by id or former path ------------------------------------------

const SLOTS = [_][]const u8{ "key", "token", "user", "id", "pass", "secret" };

/// The options a scheme's slots bind, a key or user slot before a secret.
pub fn slot_ids(scheme: Value) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const slots = h.getp(scheme, "slot");
    for (SLOTS) |slot| {
        const id = h.getp(slots, slot);
        if (id == .string) out.append(h.A(), id.string) catch {};
    }
    return out.items;
}

/// A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
pub fn set_ids(set: Value) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (schemes_of(set)) |scheme| {
        const kind = kind_of(scheme);
        const refreshes = std.mem.eql(u8, kind, "client") or std.mem.eql(u8, kind, "refresh");
        const token = h.getp(h.getp(scheme, "slot"), "token");
        const each: []const []const u8 = if (refreshes)
            (if (token == .string) h.A().dupe([]const u8, &.{token.string}) catch &.{} else &.{})
        else
            slot_ids(scheme);
        for (each) |id| {
            if (!among(id, out.items)) out.append(h.A(), id) catch {};
        }
    }
    return out.items;
}

const Entry = sdk.option.OptionEntry;

const Names = struct {
    by_name: std.StringArrayHashMapUnmanaged(*const Entry) = .empty,
    quoted: []const []const u8 = &.{},
    by_key: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
};

var OPTION_NAMES: ?Names = null;

fn among(item: []const u8, list: []const []const u8) bool {
    for (list) |one| {
        if (std.mem.eql(u8, one, item)) return true;
    }
    return false;
}

fn longer(_: void, a: []const u8, b: []const u8) bool {
    return a.len > b.len;
}

// Each option by its id and by each path it was set at, a former path several
// options list naming the one the first scheme binds, else the first; the
// earlier names a message can quote, camel-cased or dotted, longest first; and
// a feature's option by the key its source reads, where nothing else names it.
fn option_names() *const Names {
    if (OPTION_NAMES) |*table| return table;
    const a = h.A();
    var table: Names = .{};
    const schemes = h.getp(sdk.make_config(), "schemes");
    const bound_ids: []const []const u8 = if (0 < sets().len)
        set_ids(sets()[0])
    else if (schemes == .array and 0 < schemes.array.data.items.len)
        slot_ids(schemes.array.data.items[0])
    else
        &.{};
    for (sdk.option.OPTION) |*e| table.by_name.put(a, e.id, e) catch {};
    for ([_]bool{ true, false }) |claimed| {
        for (sdk.option.OPTION) |*e| {
            if (among(e.id, bound_ids) != claimed) continue;
            for (e.was) |was| {
                if (table.by_name.get(was)) |held_by| {
                    if (held_by.active) continue;
                }
                table.by_name.put(a, was, e) catch {};
            }
        }
    }
    var quoted: std.ArrayList([]const u8) = .empty;
    for (table.by_name.keys(), table.by_name.values()) |name, e| {
        if (std.mem.eql(u8, name, e.id)) continue;
        for (name) |c| {
            if (c == '.' or std.ascii.isUpper(c)) {
                quoted.append(a, name) catch {};
                break;
            }
        }
    }
    std.mem.sort([]const u8, quoted.items, {}, longer);
    table.quoted = quoted.items;
    for (sdk.option.OPTION) |*e| {
        if (!e.active) continue;
        const feature = e.feature orelse continue;
        const key = e.key orelse continue;
        const at = std.mem.concat(a, u8, &.{ "feature.", feature, ".", key }) catch continue;
        if (!table.by_name.contains(at)) table.by_key.put(a, at, e.id) catch {};
    }
    OPTION_NAMES = table;
    return &OPTION_NAMES.?;
}

/// A value at a dotted path, merged with a map already there unless it replaces it.
pub fn place(node: Value, at: []const u8, value: Value, replace: bool) void {
    var here = node;
    var keys = std.mem.splitScalar(u8, at, '.');
    var key = keys.next() orelse return;
    while (keys.next()) |next| {
        var inner = h.getp(here, key);
        if (inner != .object) {
            inner = h.omap();
            h.setp(here, key, inner);
        }
        here = inner;
        key = next;
    }
    const was = h.getp(here, key);
    if (!replace and was == .object and value == .object) {
        const merged = h.omap();
        var wit = was.object.iterator();
        while (wit.next()) |kv| h.setp(merged, kv.key_ptr.*, kv.value_ptr.*);
        var vit = value.object.iterator();
        while (vit.next()) |kv| h.setp(merged, kv.key_ptr.*, kv.value_ptr.*);
        h.setp(here, key, merged);
        return;
    }
    h.setp(here, key, value);
}

fn value_kind(v: Value) []const u8 {
    return switch (v) {
        .null => "null",
        .array => "list",
        .object => "map",
        .string => "string",
        .integer, .float, .number_string => "number",
        .bool => "boolean",
        .function => "function",
    };
}

// Where a translated option goes: its own entry in the array form of
// `feature`, where it is one of that feature's, else the options.
const Into = struct {
    out: Value,
    entry: ?Value = null,
    own: []const u8 = "",

    fn call(self: Into, name: []const u8, value: Value) void {
        const path = path_of(option_names().by_key.get(name) orelse name);
        if (self.entry) |entry| {
            if (std.mem.startsWith(u8, path, self.own)) {
                place(entry, path[self.own.len..], value, false);
                return;
            }
        }
        place(self.out, path, value, false);
    }
};

// A string option's value as a number, as JavaScript's Number reads it.
fn number(value: Value) Value {
    if (value != .string) return value;
    const text = std.mem.trim(u8, value.string, " \t\r\n");
    if (0 == text.len) return h.vnum(0);
    if (std.fmt.parseInt(i64, text, 10)) |n| return h.vnum(n) else |_| {}
    if (std.fmt.parseFloat(f64, text)) |f| return h.vfloat(f) else |_| {}
    return h.vfloat(std.math.nan(f64));
}

// A corpus value in a former form, given to `into` in today's; true where it was one.
// A map holding keys no option has replaced a scalar: a number sets each leaf; a string
// sets a list of its comma-separated parts, or a number; null switches it off.
fn former(name: []const u8, value: Value, into: Into) bool {
    const kind = value_kind(value);
    if (value == .object) {
        var unknown = false;
        var it = value.object.iterator();
        while (it.next()) |kv| {
            const under = std.mem.concat(h.A(), u8, &.{ name, ".", kv.key_ptr.* }) catch continue;
            var known = false;
            for (option_names().by_name.keys()) |n| {
                if (std.mem.eql(u8, n, under) or below(n, under)) known = true;
            }
            if (!known) unknown = true;
        }
        if (!unknown) return false;
    }
    const at = path_of(name);
    const e = for (sdk.option.OPTION) |*cand| {
        const earlier = cand.earlier orelse continue;
        if ((std.mem.eql(u8, earlier.at, name) or std.mem.eql(u8, earlier.at, at)) and
            std.mem.eql(u8, earlier.from, kind)) break cand;
    } else return false;
    if (std.mem.eql(u8, e.earlier.?.code, "option_moved")) {
        into.call(e.id, value);
    } else if (value == .null) {
        into.call(std.mem.concat(h.A(), u8, &.{ name, ".active" }) catch name, h.vbool(false));
    } else if (!std.mem.eql(u8, e.id, name)) {
        for (sdk.option.OPTION) |*leaf| {
            if (leaf.active and below(leaf.id, name)) into.call(leaf.id, value);
        }
    } else if (e.default_value() == .array) {
        const list = h.olist();
        var parts = std.mem.splitScalar(u8, h.scalar_str(value), ',');
        while (parts.next()) |part| {
            const item = std.mem.trim(u8, part, " \t\r\n");
            if (0 < item.len) list.array.append(h.vstr(item)) catch {};
        }
        into.call(e.id, list);
    } else {
        into.call(e.id, number(value));
    }
    return true;
}

// Whether some option is named beneath this name.
fn holds(name: []const u8) bool {
    for (option_names().by_name.keys()) |n| {
        if (below(n, name)) return true;
    }
    return false;
}

fn visit(node: Value, prefix: []const u8, into: Into) void {
    if (node != .object) return;
    var it = node.object.iterator();
    while (it.next()) |kv| {
        const name = if (0 == prefix.len) kv.key_ptr.* else std.mem.concat(h.A(), u8, &.{ prefix, ".", kv.key_ptr.* }) catch continue;
        const value = kv.value_ptr.*;
        if (former(name, value, into)) continue;
        if (value == .object and 0 < value.object.count() and holds(name)) {
            visit(value, name, into);
        } else if (option_names().by_name.get(name)) |e| {
            if (e.active) into.call(name, value);
        } else {
            into.call(name, value);
        }
    }
}

/// The options a corpus case writes, where this SDK sets them: by id or former
/// path, in today's form, less any it does not take, a retired one among them.
/// A feature's options in the array form of `feature` stay in its entry.
pub fn translated(opts: Value) Value {
    const out = h.omap();
    if (opts != .object) return out;
    const feature = h.getp(opts, "feature");
    const top = h.omap();
    var it = opts.object.iterator();
    while (it.next()) |kv| {
        if (feature == .array and std.mem.eql(u8, kv.key_ptr.*, "feature")) continue;
        h.setp(top, kv.key_ptr.*, kv.value_ptr.*);
    }
    visit(top, "", .{ .out = out });
    if (feature == .array) {
        const block = std.mem.concat(h.A(), u8, &.{ path_of("feature"), "." }) catch "feature.";
        const items = h.olist();
        for (feature.array.data.items) |item| {
            const fname = named(item) orelse {
                items.array.append(item) catch {};
                continue;
            };
            const entry = h.jo(&.{.{ "name", h.vstr(fname) }});
            const rest = h.omap();
            var iit = item.object.iterator();
            while (iit.next()) |kv| {
                if (!std.mem.eql(u8, kv.key_ptr.*, "name")) h.setp(rest, kv.key_ptr.*, kv.value_ptr.*);
            }
            const own = std.mem.concat(h.A(), u8, &.{ block, fname, "." }) catch block;
            const prefix = std.mem.concat(h.A(), u8, &.{ "feature.", fname }) catch "feature";
            visit(rest, prefix, .{ .out = out, .entry = entry, .own = own });
            items.array.append(entry) catch {};
        }
        place(out, path_of("feature"), items, true);
    }
    return out;
}

fn word(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '$';
}

/// A message naming an option by a former name, renamed as this SDK sets it.
pub fn renamed_text(text: []const u8) []const u8 {
    const table = option_names();
    var out = text;
    for (table.quoted) |name| {
        const into = table.by_name.get(name).?.path;
        var buf: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (i < out.len) {
            if (i + name.len <= out.len and std.mem.eql(u8, out[i .. i + name.len], name) and
                (i == 0 or !(word(out[i - 1]) or out[i - 1] == '.')) and
                (i + name.len == out.len or !word(out[i + name.len])))
            {
                buf.appendSlice(h.A(), into) catch {};
                i += name.len;
            } else {
                buf.append(h.A(), out[i]) catch {};
                i += 1;
            }
        }
        out = buf.items;
    }
    return out;
}

fn below(path: []const u8, at: []const u8) bool {
    return path.len > at.len and std.mem.startsWith(u8, path, at) and '.' == path[at.len];
}

// ---- feature presence guard (mirrors rust fh_present) -------------------

// Whether a client of these options would sign: its set holds a scheme the
// hmac feature signs with.
pub fn signs(opts: Value) bool {
    for (schemes_of(set_of(opts))) |scheme| {
        if (std.mem.eql(u8, kind_of(scheme), "hmac")) return true;
    }
    return false;
}

// Why a test of where the credential goes skips: no scheme places one alone where
// the client signs or sends several, or each encodes the key a raw case sends as given.
pub const UNKEYED = "a client of these options signs or sends several credentials, and this SDK declares no scheme " ++
    "placing one alone where its primary does";
pub const UNRAW = "this SDK declares no scheme sending a key as given where its primary places one";

/// The kinds of scheme that place a credential, and those that send it as given.
pub const PLACING: []const []const u8 = &.{ "apikey", "bearer", "basic" };
pub const RAW: []const []const u8 = &.{ "apikey", "bearer" };

pub fn placement(auth: Value) []const u8 {
    const in = h.get_str(auth, "in") orelse "";
    return if (0 == in.len) "header" else in;
}

/// Where a scheme sends its credential, and under what name, a header's in lower case.
pub const SentAt = struct { where: []const u8, name: []const u8 };

pub fn sent_at(scheme: Value) SentAt {
    const auth = h.getp(scheme, "auth");
    const given = h.get_str(auth, "name") orelse "";
    const name: []const u8 = if (0 == given.len) "Authorization" else given;
    const where = placement(auth);
    return .{ .where = where, .name = if (std.mem.eql(u8, where, "header")) lowerAlloc(name) else name };
}

pub fn scheme_at(where: []const u8, name: []const u8) Value {
    return h.jo(&.{.{ "auth", h.jo(&.{ .{ "in", h.vstr(where) }, .{ "name", h.vstr(name) } }) }});
}

/// The schemes of a set that place a credential, where a signer signs.
pub fn placers(set: Value) []const Value {
    var out: std.ArrayList(Value) = .empty;
    for (schemes_of(set)) |scheme| {
        if (!std.mem.eql(u8, kind_of(scheme), "hmac")) out.append(h.A(), scheme) catch {};
    }
    return out.items;
}

/// Whether a scheme of each of these lists sends its credential under one name.
pub fn shares_name(ours: []const Value, others: []const Value) bool {
    for (ours) |scheme| {
        const at = sent_at(scheme);
        for (others) |other| {
            const its = sent_at(other);
            if (std.mem.eql(u8, at.where, its.where) and std.mem.eql(u8, at.name, its.name)) return true;
        }
    }
    return false;
}

/// The options that set a value under a scheme's name for every call: a header
/// or a cookie, in lower case and with its first letter upper case, or a
/// parameter's default.
pub fn ways(scheme: Value, value: []const u8) []const h.Pair {
    const at = sent_at(scheme);
    var out: std.ArrayList(h.Pair) = .empty;
    if (std.mem.eql(u8, at.where, "query")) {
        out.append(h.A(), .{ "params", h.jo(&.{.{ at.name, h.vstr(value) }}) }) catch {};
        return out.items;
    }
    const cookie = std.mem.eql(u8, at.where, "cookie");
    const text = if (cookie) std.fmt.allocPrint(h.A(), "theme=dark; {s}={s}", .{ at.name, value }) catch value else value;
    const lower: []const u8 = if (cookie) "cookie" else at.name;
    const upper = h.A().dupe(u8, lower) catch return out.items;
    upper[0] = std.ascii.toUpper(upper[0]);
    for ([_][]const u8{ lower, upper }) |own| {
        out.append(h.A(), .{ "headers", h.jo(&.{.{ own, h.vstr(text) }}) }) catch {};
    }
    return out.items;
}

/// What a request carries under a scheme's name where the scheme sends it, every
/// copy joined, so one still holding a refused credential fails.
pub fn found_at(url: []const u8, headers: Value, scheme: Value) ?[]const u8 {
    const at = sent_at(scheme);
    var found: std.ArrayList([]const u8) = .empty;
    if (std.mem.eql(u8, at.where, "query")) {
        const mark = std.mem.indexOfScalar(u8, url, '?') orelse url.len;
        var pairs = std.mem.splitScalar(u8, url[@min(mark + 1, url.len)..], '&');
        while (pairs.next()) |pair| {
            const eq = std.mem.indexOfScalar(u8, pair, '=') orelse pair.len;
            if (std.mem.eql(u8, unescaped(pair[0..eq]), at.name)) {
                found.append(h.A(), unescaped(pair[@min(eq + 1, pair.len)..])) catch {};
            }
        }
    }
    for (h.items_vec(headers)) |kv| {
        const text = if (kv.v == .string) kv.v.string else "";
        if (std.mem.eql(u8, at.where, "header") and std.ascii.eqlIgnoreCase(kv.k, at.name)) {
            found.append(h.A(), text) catch {};
        }
        if (!std.mem.eql(u8, at.where, "cookie") or !std.ascii.eqlIgnoreCase(kv.k, "cookie")) continue;
        var pieces = std.mem.splitScalar(u8, text, ';');
        while (pieces.next()) |piece| {
            const pair = std.mem.trim(u8, piece, " ");
            const eq = std.mem.indexOfScalar(u8, pair, '=') orelse pair.len;
            if (std.mem.eql(u8, pair[0..eq], at.name)) found.append(h.A(), pair[@min(eq + 1, pair.len)..]) catch {};
        }
    }
    if (0 == found.items.len) return null;
    return std.mem.join(h.A(), ", ", found.items) catch null;
}

fn unescaped(text: []const u8) []const u8 {
    return std.Uri.percentDecodeInPlace(h.A().dupe(u8, text) catch return text);
}

/// `keyed_by` the kinds that place a credential: zig has no default argument.
pub fn keyed(opts: Value) ?Value {
    return keyed_by(opts, PLACING);
}

// Whether one of these options holds a value.
fn holds_any(opts: Value, ids: []const []const u8) bool {
    for (ids) |id| {
        const v = sdk.option.walk(opts, id_home(id));
        if (v != .null) return true;
    }
    return false;
}

/// A test of where the credential goes needs a scheme of one of `kinds`, sent
/// alone. Where the options give no credential of the client's set, the first
/// scheme of one of `kinds` whose credential they do give is the one they
/// mean. Options whose client would use another scheme are pinned to the
/// first such scheme placing it where the primary does, each credential at
/// the option of the same slot; null where there is none.
pub fn keyed_by(opts: Value, kinds: []const []const u8) ?Value {
    const given = if (opts == .object) h.clone(opts) else h.omap();
    const off = sdk.option.walk(given, id_home("auth.active"));
    const set = if (off == .bool and !off.bool) vnull() else set_of(given);
    if (set != .object) return given;
    const chosen = scheme_of(given);
    const own = if (chosen == .object) slot_ids(chosen) else set_ids(set);
    var meant: Value = vnull();
    if (!holds_any(given, own)) {
        find: for (sets()) |each| {
            for (schemes_of(each)) |s| {
                if (among(kind_of(s), kinds) and holds_any(given, slot_ids(s))) {
                    meant = s;
                    break :find;
                }
            }
        }
    }
    if (chosen == .object and among(kind_of(chosen), kinds) and meant != .object) return given;
    const schemes = h.getp(sdk.make_config(), "schemes");
    if (schemes != .array or 0 == schemes.array.data.items.len) return null;
    var alone: std.ArrayList([]const u8) = .empty;
    for (sets()) |each| {
        const members = schemes_of(each);
        if (1 == members.len) alone.append(h.A(), h.get_str(members[0], "name") orelse "") catch {};
    }
    const primary = placement(h.getp(schemes.array.data.items[0], "auth"));
    for (schemes.array.data.items) |s| {
        if (!among(kind_of(s), kinds) or !among(h.get_str(s, "name") orelse "", alone.items)) continue;
        if (!std.mem.eql(u8, placement(h.getp(s, "auth")), primary)) continue;
        const from = if (meant == .object) slot_ids(meant) else own;
        const to = slot_ids(s);
        var values: std.ArrayList(?Value) = .empty;
        for (from) |id| values.append(h.A(), take(given, id_home(id))) catch {};
        put(given, id_home("auth.scheme"), h.getp(s, "name"));
        for (values.items, 0..) |value, i| {
            const v = value orelse continue;
            if (i < to.len) put(given, id_home(to[i]), v);
        }
        return given;
    }
    return null;
}

// A client that would sign is refused while the signer is off, so where this
// SDK carries the signer these options switch it on, as a caller would.
pub fn signed(opts: Value) Value {
    const given = h.omap();
    if (opts == .object) {
        var it = opts.object.iterator();
        while (it.next()) |kv| h.setp(given, kv.key_ptr.*, kv.value_ptr.*);
    }
    if (!fh_has_feature("hmac") or !signs(given)) return given;
    const feature = h.omap();
    const was = h.getp(given, "feature");
    if (was == .object) {
        var it = was.object.iterator();
        while (it.next()) |kv| h.setp(feature, kv.key_ptr.*, kv.value_ptr.*);
    }
    const hmac = h.omap();
    const had = h.getp(feature, "hmac");
    if (had == .object) {
        var it = had.object.iterator();
        while (it.next()) |kv| h.setp(hmac, kv.key_ptr.*, kv.value_ptr.*);
    }
    h.setp(hmac, "active", h.vbool(true));
    h.setp(feature, "hmac", hmac);
    h.setp(given, "feature", feature);
    return given;
}

// ---- a value that holds itself ---------------------------------------------

pub fn ring_value() Value {
    const out = h.jo(&.{.{ "list", h.ja(&.{h.vnum(1)}) }});
    h.setp(out, "self", out);
    return out;
}

pub fn no_form(at: []const u8) []const u8 {
    return std.fmt.allocPrint(h.A(), "request body: the value of \"{s}\" has no JSON form (a circular reference)", .{at}) catch "";
}

pub fn no_text(at: []const u8) []const u8 {
    return std.fmt.allocPrint(h.A(), "the value of \"{s}\" has no text (a circular reference)", .{at}) catch "";
}

// ---- calling the SDK's own operations ------------------------------------

/// Why a test that calls an operation skips.
pub const UNCALLED = "this SDK declares no operation to call";

// What this SDK can be asked: its lists and loads, or its writes where it
// declares neither.
const READS = [_][]const u8{ "list", "load" };
const WRITES = [_][]const u8{ "remove", "update", "patch", "create" };

// Enough for a loop over the client's declarations where the API has thousands of entities.
const EVAL_BRANCHES = 100_000;

/// A call of an operation the config declares, with what its endpoint needs.
pub const Call = struct {
    accessor: []const u8,
    op: []const u8,
    args: Value,

    /// The operation's error, or null when it completed.
    pub fn run(self: Call, client: *sdk.SDK) ?*SdkError {
        @setEvalBranchQuota(EVAL_BRANCHES);
        inline for (@typeInfo(sdk.SDK).@"struct".decls) |d| {
            if (comptime is_accessor(d.name)) {
                if (std.mem.eql(u8, d.name, self.accessor)) {
                    const ent = @field(sdk.SDK, d.name)(client, vnull());
                    const Ent = @typeInfo(@TypeOf(ent)).pointer.child;
                    inline for (READS ++ WRITES) |op| {
                        if (@hasDecl(Ent, op) and std.mem.eql(u8, op, self.op)) {
                            return switch (@field(Ent, op)(ent, h.clone(self.args), vnull())) {
                                .err => |e| e,
                                .ok => null,
                            };
                        }
                    }
                }
            }
        }
        return SdkError.make("no_op", "no such op");
    }
};

/// The calls of a client that can reach the API, each to be run with what its
/// endpoint needs. An operation the config declares and no accessor answers
/// is an error.
pub fn calls(client: *sdk.SDK) ![]const Call {
    var out: std.ArrayList(Call) = .empty;
    try endpoints(client, &READS, &out);
    if (0 == out.items.len) try endpoints(client, &WRITES, &out);
    return out.items;
}

// Every endpoint of these operations, entity by entity.
fn endpoints(client: *sdk.SDK, ops: []const []const u8, out: *std.ArrayList(Call)) !void {
    const entities = h.getp(sdk.make_config(), "entity");
    if (entities != .object) return;
    const opened = try accessors(client);
    var names: std.ArrayList([]const u8) = .empty;
    var it = entities.object.iterator();
    while (it.next()) |kv| try names.append(h.A(), kv.key_ptr.*);
    std.mem.sort([]const u8, names.items, {}, str_less);
    for (names.items) |name| {
        for (ops) |op| {
            for (items_of(h.getpath(&.{ name, "op", op, "points" }, entities))) |point| {
                const accessor = opened.get(name) orelse {
                    std.debug.print("no accessor of this client answers {s}.{s}\n", .{ name, op });
                    return error.NoAccessor;
                };
                try out.append(h.A(), .{ .accessor = accessor, .op = op, .args = needed_args(point) });
            }
        }
    }
}

// Each accessor by the name of the entity it opens.
fn accessors(client: *sdk.SDK) !std.StringHashMap([]const u8) {
    @setEvalBranchQuota(EVAL_BRANCHES);
    var out = std.StringHashMap([]const u8).init(h.A());
    inline for (@typeInfo(sdk.SDK).@"struct".decls) |d| {
        if (comptime is_accessor(d.name)) try out.put(@field(sdk.SDK, d.name)(client, vnull()).name, d.name);
    }
    return out;
}

fn is_accessor(comptime name: []const u8) bool {
    const F = @TypeOf(@field(sdk.SDK, name));
    const fi = @typeInfo(F);
    if (fi != .@"fn") return false;
    const params = fi.@"fn".params;
    if (params.len != 2 or params[0].type != *sdk.SDK or params[1].type != Value) return false;
    const R = fi.@"fn".return_type orelse return false;
    if (@typeInfo(R) != .pointer) return false;
    const Ent = @typeInfo(R).pointer.child;
    return @typeInfo(Ent) == .@"struct" and @hasDecl(Ent, "asEntity");
}

/// What a call has to give an endpoint: each argument it requires, by its
/// type, any other name that chooses the endpoint but one the client sends,
/// and its action.
pub fn needed_args(point: Value) Value {
    const out = h.omap();
    for (items_of(h.getpath(&.{ "select", "exist" }, point))) |field| {
        if (field == .string and !is_routed(point, field.string)) h.setp(out, field.string, h.vstr("x01"));
    }
    for ([_][]const u8{ "params", "query", "header", "cookie" }) |kind| {
        for (items_of(h.getpath(&.{ "args", kind }, point))) |arg| {
            const name = h.get_str(arg, "name") orelse continue;
            if (h.get_bool(arg, "reqd") orelse false) h.setp(out, name, sample(h.get_str(arg, "type") orelse ""));
        }
    }
    const action = h.getp(h.getp(point, "select"), "$action");
    if (action != .null) h.setp(out, "$action", action);
    return out;
}

fn is_routed(point: Value, name: []const u8) bool {
    for ([_][]const u8{ "query", "header", "cookie" }) |kind| {
        for (items_of(h.getpath(&.{ "args", kind }, point))) |arg| {
            if (std.mem.eql(u8, name, h.get_str(arg, "name") orelse "")) return true;
        }
    }
    return false;
}

fn sample(ty: []const u8) Value {
    const name = std.mem.trim(u8, ty, "`$");
    if (std.mem.eql(u8, name, "INTEGER") or std.mem.eql(u8, name, "NUMBER")) return h.vnum(1);
    if (std.mem.eql(u8, name, "BOOLEAN")) return h.vbool(true);
    return h.vstr("x01");
}

fn items_of(list: Value) []const Value {
    return if (list == .array) list.array.data.items else &.{};
}

pub fn fh_has_feature(name: []const u8) bool {
    const cfg = sdk.make_config();
    const fm = h.getp(cfg, "feature");
    return h.getp(fm, name) == .object;
}

pub fn fh_present(names: []const []const u8) bool {
    for (names) |name| {
        if (!fh_has_feature(name)) {
            std.debug.print("skip: feature not present in this SDK: {s}\n", .{name});
            return false;
        }
    }
    return true;
}

// ---- deterministic virtual clock (mirrors rust FhClock) -----------------

// now() advances only when sleep(ms) is called, so timing-based features can
// be asserted without real delays. Exposed as injectable function Values.
pub const FhClock = struct {
    t: i64 = 0,

    fn nowCall(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *FhClock = @ptrCast(@alignCast(p));
        return h.vnum(self.t);
    }
    fn sleepCall(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *FhClock = @ptrCast(@alignCast(p));
        self.t += h.to_int(arg);
        return vnull();
    }

    pub fn new() *FhClock {
        const c = h.A().create(FhClock) catch unreachable;
        c.* = .{};
        return c;
    }
    pub fn now_fn(self: *FhClock) Value {
        return h.callable(@ptrCast(self), nowCall);
    }
    pub fn sleep_fn(self: *FhClock) Value {
        return h.callable(@ptrCast(self), sleepCall);
    }
    pub fn now(self: *FhClock) i64 {
        return self.t;
    }
    pub fn advance(self: *FhClock, ms: i64) void {
        self.t += ms;
    }
};

// A clock whose now() walks a fixed sequence (each read advances; the last
// value repeats). Used to drive timeout's elapsed check deterministically.
pub const FhSeqClock = struct {
    idx: usize = 0,
    seq: []const i64,

    fn nowCall(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *FhSeqClock = @ptrCast(@alignCast(p));
        const n = self.seq.len;
        const i = if (self.idx >= n) n - 1 else self.idx;
        self.idx += 1;
        return h.vnum(self.seq[i]);
    }

    pub fn new(seq: []const i64) *FhSeqClock {
        const c = h.A().create(FhSeqClock) catch unreachable;
        c.* = .{ .seq = h.A().dupe(i64, seq) catch seq };
        return c;
    }
    pub fn now_fn(self: *FhSeqClock) Value {
        return h.callable(@ptrCast(self), nowCall);
    }
};

// ---- injectable value functions -----------------------------------------

// A function value that ignores its argument and returns a fixed Value.
pub const ConstFn = struct {
    v: Value,
    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *ConstFn = @ptrCast(@alignCast(p));
        return self.v;
    }
    pub fn make(v: Value) Value {
        const s = h.A().create(ConstFn) catch unreachable;
        s.* = .{ .v = v };
        return h.callable(@ptrCast(s), call);
    }
};

pub fn constFn(v: Value) Value {
    return ConstFn.make(v);
}

// A function value that returns `<arg-as-string><suffix>` (arg defaults to
// "x" when not a string). Models the injectable idgen/keygen of the donors.
pub const SuffixFn = struct {
    suffix: []const u8,
    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *SuffixFn = @ptrCast(@alignCast(p));
        const k: []const u8 = switch (arg) {
            .string => |s| s,
            else => "x",
        };
        return h.vstr(std.fmt.allocPrint(h.A(), "{s}{s}", .{ k, self.suffix }) catch k);
    }
    pub fn make(suffix: []const u8) Value {
        const s = h.A().create(SuffixFn) catch unreachable;
        s.* = .{ .suffix = suffix };
        return h.callable(@ptrCast(s), call);
    }
};

pub fn suffixFn(suffix: []const u8) Value {
    return SuffixFn.make(suffix);
}

// ---- collector (exporter / onEntry / sink callback recorder) ------------

pub const Collector = struct {
    items: std.ArrayList(Value),

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Collector = @ptrCast(@alignCast(p));
        self.items.append(h.A(), arg) catch {};
        return vnull();
    }
    pub fn new() *Collector {
        const s = h.A().create(Collector) catch unreachable;
        s.* = .{ .items = .empty };
        return s;
    }
    pub fn fn_val(self: *Collector) Value {
        return h.callable(@ptrCast(self), call);
    }
    pub fn len(self: *Collector) usize {
        return self.items.items.len;
    }
    pub fn at(self: *Collector, i: usize) Value {
        return self.items.items[i];
    }
};

// ---- transport-shaped response (mirrors rust fh_response) ---------------

fn lowerAlloc(s: []const u8) []const u8 {
    const buf = h.A().alloc(u8, s.len) catch return s;
    return std.ascii.lowerString(buf, s);
}

pub fn fh_response(status: i64, data: Value, headers: Value) Value {
    const hh = h.omap();
    if (headers == .object) {
        var it = headers.object.iterator();
        while (it.next()) |kv| h.setp(hh, lowerAlloc(kv.key_ptr.*), kv.value_ptr.*);
    }
    const st: []const u8 = if (status >= 400) "ERR" else "OK";
    return h.jo(&.{
        .{ "status", h.vnum(status) },
        .{ "statusText", h.vstr(st) },
        .{ "body", h.vstr("not-used") },
        .{ "json", h.json_thunk(data) },
        .{ "headers", hh },
    });
}

// fh_texted is fh_response as a transport that reads text answers: the text,
// and the values it parsed from it.
pub fn fh_texted(text: []const u8, headers: Value) Value {
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, h.A(), text, .{}) catch unreachable;
    const data = sdk.vs.fromStdJson(h.A(), parsed) catch unreachable;
    const res = fh_response(200, data, headers);
    h.setp(res, "body", h.vstr(text));
    h.setp(res, "unreadable", h.vbool(false));
    return res;
}

// ---- mock transports -----------------------------------------------------

// Optional reply hook: (call-count, opctx, fetchdef) -> response|error.
pub const ReplyFn = *const fn (n: i64, opctx: *Context, fetchdef: Value) E!Value;

// A mock transport recording every call (url + fetchdef), replying via an
// optional hook (default: 200 with a call counter). Mirrors rust fh_recorder.
pub const Recorder = struct {
    calls: std.ArrayList(Value),
    reply: ?ReplyFn,

    fn call(p: *anyopaque, opctx: *Context, url: []const u8, fetchdef: Value) E!Value {
        const self: *Recorder = @ptrCast(@alignCast(p));
        self.calls.append(h.A(), h.jo(&.{
            .{ "url", h.vstr(url) },
            .{ "fetchdef", fetchdef },
        })) catch {};
        const n: i64 = @intCast(self.calls.items.len);
        if (self.reply) |rf| return rf(n, opctx, fetchdef);
        return fh_response(200, h.jo(&.{
            .{ "ok", h.vbool(true) },
            .{ "n", h.vnum(n) },
        }), vnull());
    }
    pub fn new(reply: ?ReplyFn) *Recorder {
        const s = h.A().create(Recorder) catch unreachable;
        s.* = .{ .calls = .empty, .reply = reply };
        return s;
    }
    pub fn fetcher(self: *Recorder) Fetcher {
        return .{ .ctx = @ptrCast(self), .call = call };
    }
    pub fn count(self: *Recorder) usize {
        return self.calls.items.len;
    }
};

pub fn rec_call(rec: *Recorder, i: usize) Value {
    if (i >= rec.calls.items.len) return vnull();
    return rec.calls.items[i];
}
pub fn rec_fetchdef(rec: *Recorder, i: usize) Value {
    return h.getp(rec_call(rec, i), "fetchdef");
}
pub fn rec_headers(rec: *Recorder, i: usize) Value {
    return h.getp(rec_fetchdef(rec, i), "headers");
}
pub fn rec_url(rec: *Recorder, i: usize) []const u8 {
    return h.get_str(rec_call(rec, i), "url") orelse "";
}

// A transport that always errors at the connection level, counting calls.
pub const ErrServer = struct {
    n: i64 = 0,
    fn call(p: *anyopaque, opctx: *Context, _: []const u8, _: Value) E!Value {
        const self: *ErrServer = @ptrCast(@alignCast(p));
        self.n += 1;
        return opctx.fail("boom", "boom");
    }
    pub fn new() *ErrServer {
        const s = h.A().create(ErrServer) catch unreachable;
        s.* = .{};
        return s;
    }
    pub fn fetcher(self: *ErrServer) Fetcher {
        return .{ .ctx = @ptrCast(self), .call = call };
    }
};

// A transport returning nil (Noval) for the first (threshold-1) calls, then
// a 200. Exercises retry's nil-result handling.
pub const NilThenOkServer = struct {
    n: i64 = 0,
    threshold: i64 = 2,
    fn call(p: *anyopaque, _: *Context, _: []const u8, _: Value) E!Value {
        const self: *NilThenOkServer = @ptrCast(@alignCast(p));
        self.n += 1;
        if (self.n < self.threshold) return vnull();
        return fh_response(200, h.jo(&.{.{ "ok", h.vbool(true) }}), vnull());
    }
    pub fn new(threshold: i64) *NilThenOkServer {
        const s = h.A().create(NilThenOkServer) catch unreachable;
        s.* = .{ .threshold = threshold };
        return s;
    }
    pub fn fetcher(self: *NilThenOkServer) Fetcher {
        return .{ .ctx = @ptrCast(self), .call = call };
    }
};

// ---- the operation-pipeline harness (mirrors rust FhHarness) ------------

pub const FeatSpec = struct {
    feat: sdk.Feature,
    options: Value = .{ .null = {} },
};

pub const FhOpSpec = struct {
    entity: []const u8 = "",
    op: []const u8 = "",
    method: []const u8 = "",
    path: []const u8 = "",
    point: Value = .{ .null = {} },
    query: Value = .{ .null = {} },
    headers: Value = .{ .null = {} },
    body: Value = .{ .null = {} },
    ctrl: Value = .{ .null = {} },
    reqmatch: Value = .{ .null = {} },
    reqdata: Value = .{ .null = {} },
    // A streamed body's fresh copy for another attempt, as makeFetchDef sets it.
    reopen: Value = .{ .null = {} },
};

pub const FhOpResult = struct {
    ok: bool,
    data: Value,
    err: ?*SdkError,
    result: ?*sdk.SdkResult,
    ctx: *Context,
};

pub fn fh_err_code(err: ?*SdkError) []const u8 {
    return if (err) |e| e.code else "";
}

// Which request argument an operation reads, as the generated Context decides.
fn fhOpInput(op: []const u8) []const u8 {
    if (std.mem.eql(u8, op, "create") or std.mem.eql(u8, op, "update") or std.mem.eql(u8, op, "patch")) return "data";
    return "match";
}

fn fhDefaultMethod(op: []const u8) []const u8 {
    if (std.mem.eql(u8, op, "create")) return "POST";
    if (std.mem.eql(u8, op, "update") or std.mem.eql(u8, op, "patch")) return "PATCH";
    if (std.mem.eql(u8, op, "remove")) return "DELETE";
    return "GET";
}

fn strLess(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn fhBuildUrl(spec: *sdk.Spec) []const u8 {
    var url = std.fmt.allocPrint(h.A(), "{s}{s}", .{ spec.base, spec.path }) catch spec.path;
    if (spec.query == .object) {
        var keys: std.ArrayList([]const u8) = .empty;
        var it = spec.query.object.iterator();
        while (it.next()) |kv| {
            if (!h.is_noval(kv.value_ptr.*)) keys.append(h.A(), kv.key_ptr.*) catch {};
        }
        if (keys.items.len != 0) {
            std.mem.sort([]const u8, keys.items, {}, strLess);
            var qs: std.ArrayList(u8) = .empty;
            for (keys.items) |k| {
                if (qs.items.len != 0) qs.append(h.A(), '&') catch {};
                const v = h.getp(spec.query, k);
                const part = std.fmt.allocPrint(h.A(), "{s}={s}", .{ h.esc_url(k), h.esc_url(h.scalar_str(v)) }) catch "";
                qs.appendSlice(h.A(), part) catch {};
            }
            url = std.fmt.allocPrint(h.A(), "{s}?{s}", .{ url, qs.items }) catch url;
        }
    }
    return url;
}

pub const FhHarness = struct {
    client: *sdk.SDK,
    utility: *sdk.Utility,
    rootctx: *Context,
    base: []const u8,

    fn populate_result(self: *FhHarness, ctx: *Context, had_err: bool, fetch_err: ?*SdkError, fetched_val: Value) void {
        _ = self;
        const result = sdk.SdkResult.make(h.omap());
        ctx.result = result;

        if (had_err) {
            result.err = fetch_err;
            return;
        }
        if (fetched_val != .object) {
            result.err = ctx.make_error("request_no_response", "response: undefined");
            return;
        }

        const resp = sdk.Response.make(fetched_val);
        result.status = resp.status;
        result.status_text = resp.status_text;
        if (resp.headers == .object) result.headers = resp.headers;
        if (resp.json == .function) result.body = h.call_json(resp.json);
        result.resdata = result.body;

        if (result.status >= 400) {
            result.err = ctx.make_error("request_status", std.fmt.allocPrint(h.A(), "request: {d}: {s}", .{ result.status, result.status_text }) catch "request error");
        }
        if (result.err == null) result.ok = true;
    }

    fn fail(self: *FhHarness, ctx: *Context, e: *SdkError) FhOpResult {
        ctx.ctrl.err = e;
        self.utility.feature_hook(ctx, "PreUnexpected");
        return .{ .ok = false, .data = h.vnull(), .err = e, .result = ctx.result, .ctx = ctx };
    }

    // op: one operation through the mini pipeline (mirrors the generated
    // entity op code: hook, short-circuit, make*, hook, ...).
    pub fn op(self: *FhHarness, o: FhOpSpec) FhOpResult {
        const entity = if (o.entity.len == 0) "widget" else o.entity;
        const opname = if (o.op.len == 0) "load" else o.op;
        const method = if (o.method.len == 0) fhDefaultMethod(opname) else o.method;
        const ctrl: Value = if (o.ctrl == .object) o.ctrl else h.omap();

        const ctx = self.utility.make_context(sdk.CtxSpec{
            .opname = opname,
            .ctrl = ctrl,
        }, self.rootctx);
        ctx.op = sdk.Operation.make(h.jo(&.{
            .{ "entity", h.vstr(entity) },
            .{ "name", h.vstr(opname) },
            .{ "input", h.vstr(fhOpInput(opname)) },
        }));
        if (o.point == .object) ctx.point = o.point;
        ctx.reqmatch = if (o.reqmatch == .object) o.reqmatch else h.omap();
        ctx.reqdata = if (o.reqdata == .object) o.reqdata else h.omap();

        self.utility.feature_hook(ctx, "PostConstructEntity");

        self.utility.feature_hook(ctx, "PrePoint");
        if (ctx.out_get("point")) |ov| {
            switch (ov) {
                .err => |e| return self.fail(ctx, e),
                else => {},
            }
        }

        self.utility.feature_hook(ctx, "PreSpec");
        const path: []const u8 = if (o.path.len == 0)
            (std.fmt.allocPrint(h.A(), "/{s}", .{entity}) catch "/x")
        else
            o.path;

        const headers = h.omap();
        if (o.headers == .object) {
            var it = o.headers.object.iterator();
            while (it.next()) |kv| h.setp(headers, kv.key_ptr.*, kv.value_ptr.*);
        }
        const query = h.omap();
        if (o.query == .object) {
            var it = o.query.object.iterator();
            while (it.next()) |kv| h.setp(query, kv.key_ptr.*, kv.value_ptr.*);
        }

        const spec = sdk.Spec.make(h.jo(&.{
            .{ "method", h.vstr(method) },
            .{ "base", h.vstr(self.base) },
            .{ "path", h.vstr(path) },
            .{ "headers", headers },
            .{ "query", query },
            .{ "step", h.vstr("start") },
        }));
        if (!h.is_noval(o.body)) spec.body = o.body;
        ctx.spec = spec;

        self.utility.feature_hook(ctx, "PreRequest");
        const url = fhBuildUrl(spec);
        spec.url = url;

        const fetchdef = h.omap();
        h.setp(fetchdef, "url", h.vstr(url));
        h.setp(fetchdef, "method", h.vstr(spec.method));
        h.setp(fetchdef, "headers", spec.headers);
        // Serialised, as make_fetch_def serialises a structured body.
        if (spec.body == .object or spec.body == .array) {
            h.setp(fetchdef, "body", h.vstr(h.jsonify_compact(spec.body)));
        } else if (!h.is_noval(spec.body)) {
            h.setp(fetchdef, "body", spec.body);
        }
        if (ctx.ctrl.signal == .function) h.setp(fetchdef, "signal", ctx.ctrl.signal);
        if (o.reopen == .function) h.setp(fetchdef, "reopen", o.reopen);
        ctx.out_set("fetchdef", .{ .val = fetchdef });

        var fetched_val: Value = h.vnull();
        var had_err = false;
        var fetch_err: ?*SdkError = null;
        var used_short = false;
        if (ctx.out_get("request")) |ov| {
            switch (ov) {
                .val => |v| {
                    if (!h.is_noval(v)) {
                        fetched_val = v;
                        used_short = true;
                    }
                },
                else => {},
            }
        }
        if (!used_short) {
            if (self.utility.fetch(ctx, url, fetchdef)) |fv| {
                fetched_val = fv;
            } else |_| {
                had_err = true;
                fetch_err = ctx.take_err();
            }
        }

        if (!had_err and fetched_val == .object) {
            ctx.response = sdk.Response.make(fetched_val);
        }

        self.utility.feature_hook(ctx, "PreResponse");
        self.populate_result(ctx, had_err, fetch_err, fetched_val);
        self.utility.feature_hook(ctx, "PreResult");
        self.utility.feature_hook(ctx, "PreDone");

        if (ctx.result) |r| {
            if (r.ok) {
                return .{ .ok = true, .data = r.resdata, .err = null, .result = r, .ctx = ctx };
            }
        }
        const e: *SdkError = blk: {
            if (ctx.result) |r| {
                if (r.err) |re| break :blk re;
            }
            break :blk ctx.make_error("op_failed", "operation failed");
        };
        return self.fail(ctx, e);
    }
};

// fh_make: a real (test-mode) client, an isolated utility whose fetcher is
// the mock server, and the requested features initialised against it. Fires
// PostConstruct once wiring is complete. Mirrors rust fh_make.
pub fn fh_make(server: ?Fetcher, feats: []const FeatSpec) *FhHarness {
    return fh_make_with(server, feats, vnull());
}

// fh_make over a client built from these options.
pub fn fh_make_with(server: ?Fetcher, feats: []const FeatSpec, sdkopts: Value) *FhHarness {
    // The client's base is the origin its requests go to, as ts's harness has it.
    const based = if (sdkopts == .object) h.clone(sdkopts) else h.omap();
    if (vacant(based, sdk.option.path("base"))) put(based, sdk.option.path("base"), h.vstr("http://api.test"));
    const client = sdk.test_sdk(vnull(), based);
    client.features.clearRetainingCapacity();

    const utility = client.get_utility();
    utility.fetcher = server orelse Recorder.new(null).fetcher();

    const rootctx = utility.make_context(sdk.CtxSpec{
        .client = client,
        .utility = utility,
    }, client.get_root_ctx());

    for (feats) |fs| {
        const fopts = h.jo(&.{.{ "active", h.vbool(true) }});
        if (fs.options == .object) {
            var it = fs.options.object.iterator();
            while (it.next()) |kv| h.setp(fopts, kv.key_ptr.*, kv.value_ptr.*);
        }
        fs.feat.callInit(rootctx, fopts);
        client.features.append(h.A(), fs.feat) catch {};
    }

    utility.feature_hook(rootctx, "PostConstruct");

    const hh = h.A().create(FhHarness) catch unreachable;
    hh.* = .{ .client = client, .utility = utility, .rootctx = rootctx, .base = "http://api.test" };
    return hh;
}
