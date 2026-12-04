// Request/response capture for debugging (mirrors go feature/debug_feature.go
// and rust feature/debug.rs): a bounded ring buffer (`max`) of per-operation
// traces, cleaned whole, with header names in `redact` masked on top. With
// `trace` on, each entry also holds the context, the spec and the fetch
// definition, by step. `onEntry` receives each finished entry.

const std = @import("std");
const h = @import("../core/helpers.zig");
const types = @import("../core/types.zig");
const sup = @import("support.zig");

const Value = h.Value;
const Context = types.Context;
const Feature = types.Feature;
const OutVal = types.OutVal;

const DEBUG_ENTRY_KEY: []const u8 = "debug_entry";

pub const DebugFeature = struct {
    name: []const u8 = "debug",
    active: bool = true,
    add_opts: Value = .{ .null = {} },
    options: Value = .{ .null = {} },

    // Activity tracking (mirrors the ts client._debug record).
    entries: std.ArrayList(Value),

    pub fn make() Feature {
        const self = h.A().create(DebugFeature) catch unreachable;
        self.* = .{ .entries = .empty };
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    fn self_of(p: *anyopaque) *DebugFeature {
        return @ptrCast(@alignCast(p));
    }

    // The core clean rules apply (clean.keys, every registered value); the
    // feature's own `redact` list ADDS header names on top of them.
    fn redact(self: *DebugFeature, ctx: *Context, headers: Value) Value {
        const out = h.omap();
        const patterns: [][]const u8 = sup.fopt_str_list(self.options, "redact") orelse &.{};
        if (headers == .object) {
            var it = headers.object.iterator();
            while (it.next()) |kv| {
                const key = kv.key_ptr.*;
                const lower = std.ascii.allocLowerString(h.A(), key) catch key;
                var masked = false;
                for (patterns) |p| {
                    const plower = std.ascii.allocLowerString(h.A(), p) catch p;
                    if (std.mem.eql(u8, lower, plower)) {
                        masked = true;
                        break;
                    }
                }
                if (masked) {
                    h.setp(out, key, h.vstr("[redacted]"));
                } else {
                    h.setp(out, key, kv.value_ptr.*);
                }
            }
        }
        return ctx.util().clean(ctx, out);
    }

    fn finish(self: *DebugFeature, ctx: *Context, ok: bool) void {
        // Finish once per operation: the marker in ctx.out is consumed here.
        const taken = ctx.out.fetchRemove(DEBUG_ENTRY_KEY) orelse return;
        const entry: Value = switch (taken.value) {
            .val => |v| if (v == .object) v else return,
            else => return,
        };

        const result_ok = if (ctx.result) |r| r.ok else true;
        h.setp(entry, "ok", h.vbool(ok and result_ok));
        const start = h.get_i64(entry, "start") orelse 0;
        const dur = @max(sup.fopt_now(self.options) - start, 0);
        h.setp(entry, "durationMs", h.vnum(dur));
        if (h.is_noval(h.getp(entry, "status"))) {
            if (ctx.result) |r| h.setp(entry, "status", h.vnum(r.status));
        }

        // The whole entry leaves through the buffer and the callback: the url
        // and the error message can carry a query credential the header mask
        // above never saw.
        const out = ctx.util().clean(ctx, entry);

        self.entries.append(h.A(), out) catch {};
        const max: usize = @intCast(@max(sup.fopt_int(self.options, "max", 100), 0));
        while (self.entries.items.len > max) {
            _ = self.entries.orderedRemove(0);
        }

        const on_entry = h.getp(self.options, "onEntry");
        if (on_entry == .function) {
            _ = h.call_vfn(on_entry, out);
        }
    }

    fn tracing(self: *DebugFeature) bool {
        return sup.fopt_bool(self.options, "trace", false);
    }

    fn open(self: *DebugFeature, ctx: *Context) Value {
        const prior = ctx.out_val(DEBUG_ENTRY_KEY);
        if (prior == .object) return prior;

        const entity = ctx.op.entity;
        const opname = ctx.op.name;

        const entry = h.omap();
        h.setp(entry, "op", h.vstr(std.fmt.allocPrint(h.A(), "{s}.{s}", .{ entity, opname }) catch ""));
        h.setp(entry, "correlationId", h.vstr(ctx.id));
        h.setp(entry, "start", h.vnum(sup.fopt_now(self.options)));
        if (self.tracing()) h.setp(entry, "trace", h.omap());
        ctx.out_set(DEBUG_ENTRY_KEY, OutVal{ .val = entry });
        return entry;
    }

    fn name_less(_: void, a: []const u8, b: []const u8) bool {
        return std.mem.lessThan(u8, a, b);
    }

    // Names, never values: bounded whatever the call carries.
    fn key_names(val: Value) Value {
        const out = h.olist();
        if (val != .object) return out;
        var names: std.ArrayList([]const u8) = .empty;
        var it = val.object.iterator();
        while (it.next()) |kv| names.append(h.A(), kv.key_ptr.*) catch {};
        std.mem.sort([]const u8, names.items, {}, name_less);
        for (names.items) |n| out.array.append(h.vstr(n)) catch {};
        return out;
    }

    fn context_summary(ctx: *Context) Value {
        const out = h.omap();
        h.setp(out, "op", h.vstr(ctx.op.name));
        h.setp(out, "entity", h.vstr(ctx.op.entity));
        h.setp(out, "match", key_names(ctx.mtch));
        h.setp(out, "data", key_names(ctx.data));
        h.setp(out, "reqmatch", key_names(ctx.reqmatch));
        h.setp(out, "reqdata", key_names(ctx.reqdata));
        return out;
    }

    fn copy_map(val: Value) Value {
        const out = h.omap();
        if (val == .object) {
            var it = val.object.iterator();
            while (it.next()) |kv| h.setp(out, kv.key_ptr.*, kv.value_ptr.*);
        }
        return out;
    }

    // A trace opens the entry with the call, so a call that stops before its
    // request is recorded too.
    fn pre_point(self: *DebugFeature, ctx: *Context) void {
        if (!self.active or !self.tracing()) return;
        const trace = h.getp(self.open(ctx), "trace");
        if (trace == .object) h.setp(trace, "context", context_summary(ctx));
    }

    fn pre_request(self: *DebugFeature, ctx: *Context) void {
        if (!self.active) return;

        const entry = self.open(ctx);
        if (ctx.spec) |sp| {
            h.setp(entry, "method", h.vstr(sp.method));
            if (sp.url.len != 0) {
                h.setp(entry, "url", h.vstr(sp.url));
            } else {
                h.setp(entry, "url", h.vstr(sp.path));
            }
            const headers = self.redact(ctx, sp.headers);
            h.setp(entry, "headers", headers);

            // Copied now: a later hook adds to the live spec.
            const trace = h.getp(entry, "trace");
            if (trace == .object) {
                const snap = h.omap();
                h.setp(snap, "method", h.vstr(sp.method));
                if (sp.url.len != 0) h.setp(snap, "url", h.vstr(sp.url));
                h.setp(snap, "path", h.vstr(sp.path));
                h.setp(snap, "params", copy_map(sp.params));
                h.setp(snap, "query", copy_map(sp.query));
                h.setp(snap, "headers", headers);
                if (!h.is_noval(sp.body)) h.setp(snap, "body", sp.body);
                h.setp(trace, "spec", snap);
            }
        }
    }

    fn pre_response(self: *DebugFeature, ctx: *Context) void {
        if (!self.active) return;

        const entry = ctx.out_val(DEBUG_ENTRY_KEY);
        if (entry != .object) return;
        if (ctx.response) |resp| {
            h.setp(entry, "status", h.vnum(resp.status));
            const url = h.get_str(entry, "url") orelse "";
            if (url.len == 0) {
                if (ctx.spec) |sp| h.setp(entry, "url", h.vstr(sp.url));
            }
        }

        // The body is serialised here, where clean cannot mask a field by its
        // name, so only its size is kept; trace.spec.body holds the payload.
        const trace = h.getp(entry, "trace");
        const fetchdef = ctx.out_val("fetchdef");
        if (trace == .object and fetchdef == .object) {
            const sent = h.omap();
            h.setp(sent, "url", h.getp(fetchdef, "url"));
            h.setp(sent, "method", h.getp(fetchdef, "method"));
            h.setp(sent, "headers", self.redact(ctx, h.getp(fetchdef, "headers")));
            const body = h.getp(fetchdef, "body");
            if (body == .string) h.setp(sent, "bodySize", h.vnum(@intCast(body.string.len)));
            h.setp(trace, "fetchdef", sent);
        }
    }

    fn pre_done(self: *DebugFeature, ctx: *Context) void {
        self.finish(ctx, true);
    }

    fn pre_unexpected(self: *DebugFeature, ctx: *Context) void {
        const entry = ctx.out_val(DEBUG_ENTRY_KEY);
        if (entry == .object) {
            if (ctx.ctrl.err) |e| {
                h.setp(entry, "error", h.vstr(e.msg));
            }
        }
        self.finish(ctx, false);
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
        _ = ctx;
        const self = self_of(p);
        self.options = options;
        self.active = sup.fopt_bool(options, "active", false);
    }
    fn vdispatch(p: *anyopaque, name: []const u8, ctx: *Context) void {
        const self = self_of(p);
        if (std.mem.eql(u8, name, "PrePoint")) {
            self.pre_point(ctx);
        } else if (std.mem.eql(u8, name, "PreRequest")) {
            self.pre_request(ctx);
        } else if (std.mem.eql(u8, name, "PreResponse")) {
            self.pre_response(ctx);
        } else if (std.mem.eql(u8, name, "PreDone")) {
            self.pre_done(ctx);
        } else if (std.mem.eql(u8, name, "PreUnexpected")) {
            self.pre_unexpected(ctx);
        }
    }

    const vtable = Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};
