// The offline `test` feature (mirrors go feature/test_feature.go / rust
// feature/test.rs): an in-memory mock transport that serves entity CRUD from
// a fixture, so generated tests run with no live server. An optional `net`
// block wraps the mock with simulated network conditions.

const std = @import("std");
const vs = @import("voxgig-struct");
const h = @import("../core/helpers.zig");
const err = @import("../core/error.zig");
const types = @import("../core/types.zig");
const utilmod = @import("../core/utility.zig");
const sup = @import("support.zig");
const transfer = @import("../core/transfer.zig");
pub const store = @import("test/store.zig");

const Value = h.Value;
const Allocator = std.mem.Allocator;
const Context = types.Context;
const Feature = types.Feature;
const Fetcher = types.Fetcher;

pub const TestFeature = struct {
    name: []const u8 = "test",
    active: bool = true,
    add_opts: Value = .{ .null = {} },
    options: Value = .{ .null = {} },
    store: *store.ByteStore = undefined,

    pub fn make() Feature {
        const self = h.A().create(TestFeature) catch unreachable;
        self.* = .{};
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    fn self_of(p: *anyopaque) *TestFeature {
        return @ptrCast(@alignCast(p));
    }

    fn vname(p: *anyopaque) []const u8 {
        return self_of(p).name;
    }
    fn vactive(p: *anyopaque) bool {
        return self_of(p).active;
    }
    fn vaddopts(p: *anyopaque) Value {
        return self_of(p).add_opts;
    }
    fn vinit(p: *anyopaque, ctx: *Context, options: Value) void {
        const self = self_of(p);
        self.options = options;

        const entity: Value = switch (h.to_map(h.getp(options, "entity"))) {
            .object => h.to_map(h.getp(options, "entity")),
            else => h.omap(),
        };

        if (ctx.client) |client| client.mode = "test";

        // Ensure entity ids are correct.
        _ = vs.walk(h.A(), entity, fixIds, null, vs.MAXDEPTH) catch {};
        seedOwnIds(entity, ctx.config);

        self.store = store.ByteStore.make();
        self.store.seed(h.getp(options, "binary"));
        // The store, reached from a test through the client's utility.
        h.setp(ctx.util().custom, "testSeedSlots", h.callable(@ptrCast(self.store), seedCall));
        h.setp(ctx.util().custom, "testSlots", h.callable(@ptrCast(self.store), viewCall));

        const tw = h.A().create(TestWrap) catch unreachable;
        tw.* = .{ .entity = entity, .store = self.store };
        const test_fetcher = Fetcher{ .ctx = @ptrCast(tw), .call = testFetchCall };

        const net = h.to_map(h.getp(options, "net"));
        const util = ctx.util();
        if (h.is_noval(net)) {
            util.fetcher = test_fetcher;
        } else {
            const nw = h.A().create(NetWrap) catch unreachable;
            const counter = h.A().create(i64) catch unreachable;
            counter.* = 0;
            nw.* = .{ .net = net, .inner = test_fetcher, .calls = counter, .faults = transfer.BodyFaults.make(h.getp(net, "body"), net) };
            util.fetcher = .{ .ctx = @ptrCast(nw), .call = netCall };
        }
    }
    fn vdispatch(p: *anyopaque, name: []const u8, ctx: *Context) void {
        _ = p;
        _ = name;
        _ = ctx;
    }

    const vtable = Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};

fn fixIds(_: Allocator, key: ?[]const u8, val: Value, _: Value, path: []const []const u8) anyerror!Value {
    if (path.len == 2 and val == .object) {
        if (key) |k| h.setp(val, "id", h.vstr(k));
    }
    return val;
}

// The entity's declared identity field (`entity.id.field`), where it names
// one other than the `id` every record already carries.
fn declaredIdField(config: Value, entname: []const u8) ?[]const u8 {
    const field = h.getpath(&.{ "entity", entname, "id", "field" }, config);
    if (field != .string or field.string.len == 0 or std.mem.eql(u8, field.string, "id")) return null;
    return field.string;
}

// The keys besides `id` a record is found by: declared field, then route
// parameter.
fn ownIdFields(config: Value, entname: []const u8) Value {
    const out = h.olist();
    if (declaredIdField(config, entname)) |field| out.array.append(h.vstr(field)) catch {};
    const route = routeIdField(config, entname);
    if (!std.mem.eql(u8, route, "id") and !names_has(out, route)) out.array.append(h.vstr(route)) catch {};
    return out;
}

// The parameter the entity's own route ends in, else the one query parameter
// it requires. A route that ends in a literal gives its last parameter, where
// no operation has a better answer.
fn routeIdField(config: Value, entname: []const u8) []const u8 {
    var fallback: ?[]const u8 = null;
    for ([_][]const u8{ "load", "remove", "update", "patch" }) |opname| {
        const best = pick_point(h.getpath(&.{ "entity", entname, "op", opname, "points" }, config));
        if (best != .object) continue;
        const names = store.pathParams(best);
        if (0 < names.len and point_terminal(best)) return names[names.len - 1];

        const reqd = reqd_names(best, "query").array.data.items;
        if (1 == reqd.len) return reqd[0].string;
        if (fallback == null and 0 < names.len) fallback = names[names.len - 1];
    }
    return fallback orelse "id";
}

// fixIds has no closure to read the config from, so these are a second pass
// over the same seed records.
fn seedOwnIds(entity: Value, config: Value) void {
    for (h.items_vec(entity)) |ent| {
        const declared = declaredIdField(config, ent.k) orelse "";
        for (ownIdFields(config, ent.k).array.data.items) |field| {
            for (h.items_vec(ent.v)) |rec| {
                if (rec.v != .object) continue;
                // A seed that says what its route's parameter holds keeps it.
                if (std.mem.eql(u8, declared, field.string) or h.is_noval(h.getp(rec.v, field.string))) {
                    h.setp(rec.v, field.string, h.vstr(rec.k));
                }
            }
        }
    }
}

// The key a list's response transform
// ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record
// under; null for any other transform.
fn item_envelope_key(restf: Value) ?[]const u8 {
    if (restf != .array) return null;
    const spec = restf.array.data.items;
    if (spec.len != 3) return null;
    if (spec[0] != .string or !std.mem.eql(u8, spec[0].string, "`$EACH`")) return null;
    if (spec[1] != .string or !std.mem.eql(u8, spec[1].string, "body")) return null;
    const merge = h.getp(spec[2], "`$MERGE`");
    if (merge != .string) return null;
    const m = merge.string;
    if (m.len < 4 or !std.mem.startsWith(u8, m, "`.") or !std.mem.endsWith(u8, m, "`")) return null;
    const key = m[2 .. m.len - 1];
    if (std.mem.indexOfAny(u8, key, ".`$") != null) return null;
    return key;
}

// THE MOCK HAS TO AGREE WITH THE MODEL.
//
// A point carrying `transform.res: `body.item`` describes an API that answers
// {"item": {...}}, and the response transform unwraps that key on the way
// back. Handing back the bare payload means the transform unwraps a property
// that is not there and the caller gets nothing — a mock that only ever
// simulates APIs whose responses happen to be unwrapped.
//
// univec's list op declares `body.data`, so every list returned zero items
// while the fixture plainly held two. Mirrors the go/ts/lua/php mocks, which
// already wrap; rust, c and zig were the three that did not.
fn envelope(ctx: *Context, data: Value) Value {
    if (data == .null) return data;
    const restf = h.getpath(&.{ "transform", "res" }, ctx.point);
    if (item_envelope_key(restf)) |key| {
        if (data == .array) {
            const out = h.olist();
            for (data.array.data.items) |item| out.array.append(h.jo(&.{.{ key, item }})) catch {};
            return out;
        }
    }
    if (restf != .string) return data;
    const spec = restf.string;
    // Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
    // GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
    if (spec.len < 8) return data;
    if (!std.mem.startsWith(u8, spec, "`body.")) return data;
    if (!std.mem.endsWith(u8, spec, "`")) return data;
    const inner = spec[6 .. spec.len - 1];
    if (inner.len == 0) return data;
    var out = data;
    var end: usize = inner.len;
    while (true) {
        const cut = std.mem.lastIndexOfScalar(u8, inner[0..end], '.');
        const start = if (cut) |c| c + 1 else 0;
        out = h.jo(&.{.{ inner[start..end], out }});
        if (cut) |c| end = c else break;
    }
    return out;
}

fn respond(ctx: *Context, status: i64, data: Value, extra: []const h.Pair) Value {
    const out = h.jo(&.{
        .{ "status", h.vnum(status) },
        .{ "statusText", h.vstr("OK") },
        .{ "json", h.json_thunk(envelope(ctx, data)) },
        // Chunks, not text: the mock offers no text.
        .{ "body", h.ja(&.{h.vstr("not-used")}) },
    });
    for (extra) |kv| h.setp(out, kv[0], kv[1]);
    return out;
}

fn held(src: Value, key: []const u8) bool {
    const v = h.getp(src, key);
    return !h.is_noval(v) and !h.veq(v, h.vstr("__UNDEFINED__"));
}

fn names_has(names: Value, key: []const u8) bool {
    for (names.array.data.items) |n| {
        if (n == .string and std.mem.eql(u8, n.string, key)) return true;
    }
    return false;
}

fn point_terminal(p: Value) bool {
    const parts = h.getp(p, "parts");
    if (parts != .array) return false;
    const items = parts.array.data.items;
    if (items.len == 0) return false;
    const last = items[items.len - 1];
    return last == .string and std.mem.startsWith(u8, last.string, "{");
}

fn point_depth(p: Value) usize {
    const parts = h.getp(p, "parts");
    return if (parts == .array) parts.array.data.items.len else 0;
}

fn action_of(point: Value) ?[]const u8 {
    return h.get_str(h.getp(point, "select"), "$action");
}

// The entity's own endpoint: one that no action names, then a terminal
// `{param}`, which marks a record route, then the shallower path (the same
// rule as make_point).
fn pick_point(points: Value) Value {
    if (points != .array) return h.vnull();
    const items = points.array.data.items;
    if (items.len == 0) return h.vnull();
    var point = items[0];
    for (items[1..]) |cand| {
        if ((action_of(cand) == null) != (action_of(point) == null)) {
            if (action_of(cand) == null) point = cand;
        } else if (point_terminal(cand) != point_terminal(point)) {
            if (point_terminal(cand)) point = cand;
        } else if (point_depth(cand) < point_depth(point)) {
            point = cand;
        }
    }
    return point;
}

fn reqd_names(point: Value, kind: []const u8) Value {
    const names = h.olist();
    const asked = h.getpath(&.{ "args", kind }, point);
    if (asked != .array) return names;
    for (asked.array.data.items) |arg| {
        const name = h.getp(arg, "name");
        if (name == .string and (h.get_bool(arg, "reqd") orelse false)) names.array.append(name) catch {};
    }
    return names;
}

// The record the mock keeps: the request data without `$body`, which only the
// wire carries, and `$action`.
fn kept_record(ctx: *Context) Value {
    const out = if (ctx.reqdata == .object) h.clone(ctx.reqdata) else h.omap();
    h.del_prop(out, h.vstr("$body"));
    h.del_prop(out, h.vstr("$action"));
    return out;
}

// Merges what a call gives into a stored record. A list takes the stored one's
// place, where struct's merge joins the two item by item.
fn takeOver(stored: Value, given: Value) Value {
    clearLists(stored, given);
    return h.merge(h.ja(&.{ stored, given }));
}

fn clearLists(stored: Value, given: Value) void {
    var it = given.object.iterator();
    while (it.next()) |e| {
        const val = e.value_ptr.*;
        const old = h.getp(stored, e.key_ptr.*);
        if (val == .array and old == .array) {
            h.setp(stored, e.key_ptr.*, h.olist());
        } else if (val == .object and old == .object) {
            clearLists(old, val);
        }
    }
}

// The stored records a call means. The route it took may ask for more than the
// one `build_args` reads, or take it from the entity. Most seeds name no parent,
// so that rules out only a record that holds another value.
fn matching(ctx: *Context, entmap: Value, args: Value) Value {
    const found = vs.select(h.A(), entmap, build_args(ctx, args)) catch h.olist();
    const point = ctx.point;
    if (found != .array or point != .object) return found;
    if (action_of(point) != null) return found;

    const out = h.olist();
    for (found.array.data.items) |ent| {
        if (agrees(ctx, args, ent)) out.array.append(ent) catch {};
    }
    return out;
}

fn agrees(ctx: *Context, args: Value, ent: Value) bool {
    const idfrom = h.getpath(&.{ "entity", ctx.op.entity, "id", "from" }, ctx.config);
    for ([_][]const u8{ "params", "query" }) |kind| {
        const asked = h.getpath(&.{ "args", kind }, ctx.point);
        if (asked != .array) continue;
        for (asked.array.data.items) |arg| {
            const name = h.get_str(arg, "name") orelse continue;
            if (!(h.get_bool(arg, "reqd") orelse false) or std.mem.eql(u8, name, "id")) continue;
            const want = if (std.mem.eql(u8, kind, "query"))
                h.getp(args, name)
            else
                utilmod.param_value(ctx, ctx.point, name);
            if (h.is_noval(want)) continue;

            const from = h.getp(idfrom, name);
            const nested = if (from == .string) vs.getpath(h.A(), from, ent) catch h.vnull() else h.vnull();
            var other = false;
            const agreed = for ([_]Value{ h.getp(ent, name), nested }) |one| {
                if (h.is_noval(one) or h.ismap(one) or h.islist(one)) continue;
                if (std.mem.eql(u8, h.scalar_str(one), h.scalar_str(want))) break true;
                other = true;
            } else !other;
            if (!agreed) return false;
        }
    }
    return true;
}

// An id is compared as text: the call or the record may hold it as a number.
fn id_forms(val: Value) Value {
    const text = h.scalar_str(val);
    const other = for (text) |c| {
        if (!std.ascii.isDigit(c)) break true;
    } else text.len == 0;
    if (!other) {
        const like = std.mem.concat(h.A(), u8, &.{ "^", text, "$" }) catch text;
        return h.ja(&.{h.jo(&.{.{ "`$LIKE`", h.vstr(like) }})});
    }
    return if (val == .integer or val == .float) h.ja(&.{ val, h.vstr(text) }) else h.ja(&.{val});
}

fn build_args(ctx: *Context, args: Value) Value {
    const op = ctx.op;
    const opname = op.name;
    const entname: []const u8 = if (ctx.entity) |e| e.get_name() else op.entity;

    const points = h.getpath(&.{ "entity", entname, "op", opname, "points" }, ctx.config);
    const point = pick_point(points);

    // Path AND query: a path-only read misses a query-addressed record
    // (e.g. GET /result?trace_id=), which has no path param at all.
    const reqd_params = reqd_names(point, "params");
    const reqd_query = reqd_names(point, "query");

    const qand = h.olist();
    const q = h.jo(&.{.{ "`$AND`", qand }});

    const idfrom = h.getpath(&.{ "entity", entname, "id", "from" }, ctx.config);

    const names = h.olist();
    if (args == .object) {
        for (h.keysof_vec(args)) |key| names.array.append(h.vstr(key)) catch {};
    }

    // With no id in the call, the entity's held id (or composite parts) stands in.
    if (!held(args, "id")) {
        var parts = h.getpath(&.{ "entity", entname, "id", "parts" }, ctx.config);
        if (parts != .array) {
            parts = if (std.mem.eql(u8, opname, "list")) h.olist() else h.ja(&.{h.vstr("id")});
        }
        for (parts.array.data.items) |part| {
            if (part != .string) continue;
            if (!names_has(names, part.string) and (held(ctx.mtch, part.string) or held(ctx.data, part.string))) {
                names.array.append(part) catch {};
            }
        }
    }

    for (names.array.data.items) |name| {
        const key = name.string;
        if (std.mem.eql(u8, key, "id") or names_has(reqd_params, key) or names_has(reqd_query, key)) {
            const v = utilmod.param_value(ctx, ctx.point, key);
            const ka = h.getp(op.alias, key);

            const kf = h.getp(idfrom, key);

            const qor = h.olist();
            for (id_forms(v).array.data.items) |form| {
                qor.array.append(h.jo(&.{.{ key, form }})) catch {};
                if (ka == .string) qor.array.append(h.jo(&.{.{ ka.string, form }})) catch {};

                // An alternative, never a replacement: a seed keeping the
                // parameter flat is still found.
                if (kf == .string and !std.mem.eql(u8, kf.string, key)) {
                    var nest = form;
                    var segs = std.mem.splitBackwardsScalar(u8, kf.string, '.');
                    while (segs.next()) |seg| nest = h.jo(&.{.{ seg, nest }});
                    qor.array.append(nest) catch {};
                }
            }

            qand.array.append(h.jo(&.{.{ "`$OR`", qor }})) catch {};
        }
    }

    const c = ctx.ctrl;
    if (c.has_explain()) h.setp(c.explain, "test", h.jo(&.{.{ "query", q }}));

    return q;
}

const TestWrap = struct {
    entity: Value,
    store: *store.ByteStore,
};

fn seedCall(p: *anyopaque, _: Allocator, seeds: Value) anyerror!Value {
    const s: *store.ByteStore = @ptrCast(@alignCast(p));
    s.seed(seeds);
    return h.vnull();
}

fn viewCall(p: *anyopaque, _: Allocator, _: Value) anyerror!Value {
    const s: *store.ByteStore = @ptrCast(@alignCast(p));
    return s.view();
}

fn testFetchCall(p: *anyopaque, ctx: *Context, url: []const u8, fetchdef: Value) err.E!Value {
    const w: *TestWrap = @ptrCast(@alignCast(p));
    return test_fetch(w.entity, w.store, ctx, url, fetchdef);
}

// The record a slot point names by its path parameters. A point with none
// names the entity's one record: the first by key, where more are held.
fn slotRecord(ctx: *Context, entmap: Value) Value {
    const names = store.pathParams(ctx.point);
    const ent = if (0 == names.len) firstRecord(entmap) else blk: {
        const args = h.omap();
        for (names) |name| h.setp(args, name, utilmod.param_value(ctx, ctx.point, name));
        break :blk h.get_elem(matching(ctx, entmap, args), h.vnum(0), h.vnull());
    };
    if (ent != .object) return h.vnull();
    h.del_prop(ent, h.vstr("$KEY"));
    return ent;
}

fn firstRecord(entmap: Value) Value {
    var first: ?[]const u8 = null;
    for (h.keysof_vec(entmap)) |key| {
        if (first == null or std.mem.lessThan(u8, key, first.?)) first = key;
    }
    return if (first) |key| h.getp(entmap, key) else h.vnull();
}

// A multipart write fills its slots after the record it names is written.
fn withParts(bs: *store.ByteStore, ctx: *Context, kind: ?store.SlotKind, id: Value, fetchdef: Value, out: Value) Value {
    if (kind == .parts and !bs.fillParts(ctx, ctx.op.entity, id, fetchdef)) return store.badRequest();
    return out;
}

fn test_fetch(entity: Value, bs: *store.ByteStore, ctx: *Context, _: []const u8, fetchdef: Value) err.E!Value {
    const op = ctx.op;
    // A record created for an entity nothing seeded is kept for the next call.
    const entmap: Value = switch (h.to_map(h.getp(entity, op.entity))) {
        .object => h.to_map(h.getp(entity, op.entity)),
        else => blk: {
            const made = h.omap();
            h.setp(entity, op.entity, made);
            break :blk made;
        },
    };

    const kind = store.slotKind(ctx.config, op.entity, ctx.point, op.name);
    if (kind == .read or kind == .write) {
        const ent = slotRecord(ctx, entmap);
        if (ent != .object) return respond(ctx, 404, h.vnull(), &.{.{ "statusText", h.vstr("Not found") }});
        return bs.answerSlot(ctx, op.entity, ent, fetchdef, kind.?);
    }

    if (std.mem.eql(u8, op.name, "load")) {
        const found = matching(ctx, entmap, ctx.reqmatch);
        const ent = h.get_elem(found, h.vnum(0), h.vnull());
        if (h.is_noval(ent)) {
            return respond(ctx, 404, h.vnull(), &.{.{ "statusText", h.vstr("Not found") }});
        }
        h.del_prop(ent, h.vstr("$KEY"));
        return respond(ctx, 200, h.clone(ent), &.{});
    } else if (std.mem.eql(u8, op.name, "list")) {
        const found = matching(ctx, entmap, ctx.reqmatch);
        if (h.is_noval(found)) {
            return respond(ctx, 404, h.vnull(), &.{.{ "statusText", h.vstr("Not found") }});
        }
        if (found == .array) {
            for (found.array.data.items) |item| h.del_prop(item, h.vstr("$KEY"));
        }
        return respond(ctx, 200, h.clone(found), &.{});
    } else if (std.mem.eql(u8, op.name, "update") or std.mem.eql(u8, op.name, "patch")) {
        const rec = kept_record(ctx);
        const found = matching(ctx, entmap, rec);
        var ent = h.get_elem(found, h.vnum(0), h.vnull());
        if (h.is_noval(ent)) {
            // update miss: 404, never another record
            return respond(ctx, 404, h.vnull(), &.{.{ "statusText", h.vstr("Not found") }});
        }
        // This port's merge answers a new record, where the others write into
        // the first one.
        const key = h.scalar_str(h.getp(ent, "$KEY"));
        if (ent == .object and ctx.reqdata == .object) {
            ent = takeOver(ent, rec);
            h.setp(entmap, key, ent);
        }
        h.del_prop(ent, h.vstr("$KEY"));
        return withParts(bs, ctx, kind, h.getp(ent, "id"), fetchdef, respond(ctx, 200, h.clone(ent), &.{}));
    } else if (std.mem.eql(u8, op.name, "remove")) {
        const found = matching(ctx, entmap, ctx.reqmatch);
        const ent = h.get_elem(found, h.vnum(0), h.vnull());
        // An action has an endpoint of its own, which leaves the record.
        if (ent == .object and action_of(ctx.point) == null) {
            h.del_prop(entmap, h.vstr(h.scalar_str(h.getp(ent, "id"))));
        }
        return respond(ctx, 200, h.vnull(), &.{});
    } else if (std.mem.eql(u8, op.name, "create")) {
        _ = build_args(ctx, ctx.reqdata);
        var id = utilmod.param_value(ctx, ctx.point, "id");
        if (h.is_noval(id)) {
            id = h.vstr(std.fmt.allocPrint(h.A(), "{x:0>4}{x:0>4}{x:0>4}{x:0>4}", .{
                @as(u64, @intCast(h.rand_int(0x10000))),
                @as(u64, @intCast(h.rand_int(0x10000))),
                @as(u64, @intCast(h.rand_int(0x10000))),
                @as(u64, @intCast(h.rand_int(0x10000))),
            }) catch "id");
        }
        if (ctx.reqdata != .object) return respond(ctx, 200, h.clone(ctx.reqdata), &.{});
        var ent = kept_record(ctx);
        const had = if (action_of(ctx.point) == null) h.vnull() else h.getp(entmap, h.scalar_str(id));
        if (had == .object) ent = takeOver(had, ent);
        h.setp(ent, "id", id);
        for (ownIdFields(ctx.config, op.entity).array.data.items) |field| {
            if (h.is_noval(h.getp(ent, field.string))) h.setp(ent, field.string, id);
        }
        h.setp(entmap, h.scalar_str(id), ent);
        h.del_prop(ent, h.vstr("$KEY"));
        return withParts(bs, ctx, kind, id, fetchdef, respond(ctx, 200, h.clone(ent), &.{}));
    }

    return respond(ctx, 404, h.vnull(), &.{.{ "statusText", h.vstr("Unknown operation") }});
}

// make_netsim (test-local): counter-driven latency / first-N failures /
// connection errors / offline. pick_latency is deterministic ((min+max)/2).
const NetWrap = struct {
    net: Value,
    inner: Fetcher,
    calls: *i64,
    faults: *transfer.BodyFaults,
};

fn netCall(p: *anyopaque, ctx: *Context, url: []const u8, fetchdef: Value) err.E!Value {
    const w: *NetWrap = @ptrCast(@alignCast(p));
    const net = w.net;
    w.calls.* += 1;
    const call = w.calls.*;

    const latency = pick_latency_net(net);

    if (sup.fopt_bool(net, "offline", false)) {
        if (sup.fwait(net, fetchdef, latency)) return ctx.fail("request_aborted", "request aborted");
        return ctx.fail("netsim_offline", std.fmt.allocPrint(h.A(), "Simulated network offline (URL was: \"{s}\")", .{url}) catch "offline");
    }
    if (call <= sup.fopt_int(net, "errorTimes", 0)) {
        if (sup.fwait(net, fetchdef, latency)) return ctx.fail("request_aborted", "request aborted");
        return ctx.fail("netsim_conn", std.fmt.allocPrint(h.A(), "Simulated connection error (call {d})", .{call}) catch "conn");
    }
    if (call <= sup.fopt_int(net, "failTimes", 0)) {
        if (sup.fwait(net, fetchdef, latency)) return ctx.fail("request_aborted", "request aborted");
        const status = sup.fopt_int(net, "failStatus", 503);
        return h.jo(&.{
            .{ "status", h.vnum(status) },
            .{ "statusText", h.vstr("Simulated Failure") },
            .{ "body", h.ja(&.{h.vstr("not-used")}) },
            .{ "json", h.json_thunk(h.vnull()) },
            .{ "headers", h.omap() },
        });
    }
    if (sup.fwait(net, fetchdef, latency)) return ctx.fail("request_aborted", "request aborted");
    return w.faults.apply(ctx, try w.inner.invoke(ctx, url, fetchdef));
}

fn pick_latency_net(net: Value) i64 {
    const l = h.getp(net, "latency");
    if (h.is_noval(l)) return 0;
    if (l == .object) {
        const min = sup.fopt_int(l, "min", 0);
        const max = sup.fopt_int(l, "max", min);
        if (max <= min) return min;
        return min + ((max - min) >> 1);
    }
    return @max(sup.fopt_int(net, "latency", 0), 0);
}
