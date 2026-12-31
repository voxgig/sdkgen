// Operation context (mirrors go core/context.go / rust core/context.rs).
// Contexts are heap-allocated (*Context) and mutated in place through the
// pointer — Zig needs no RefCell, and the Value fields are already
// reference-stable via *MapRef / *ListRef.

const std = @import("std");
const h = @import("helpers.zig");
const err = @import("error.zig");
const control_mod = @import("control.zig");
const operation_mod = @import("operation.zig");
const spec_mod = @import("spec.zig");
const response_mod = @import("response.zig");
const result_mod = @import("result.zig");
const types = @import("types.zig");
const utility_mod = @import("utility.zig");
const sdk = @import("sdk.zig");
const binary = @import("binary.zig");
const ring = @import("ring.zig");

const Value = h.Value;
const Control = control_mod.Control;
const Operation = operation_mod.Operation;
const Spec = spec_mod.Spec;
const Response = response_mod.Response;
const SdkResult = result_mod.SdkResult;
const Entity = types.Entity;
const OutVal = types.OutVal;
const Utility = utility_mod.Utility;
const SdkError = err.ProjectNameError;

pub const OpMap = std.StringHashMap(*Operation);

// Construction spec for a Context.
pub const CtxSpec = struct {
    opname: ?[]const u8 = null,
    client: ?*sdk.ProjectNameSDK = null,
    utility: ?*Utility = null,
    ctrl: ?Value = null,
    ctrl_obj: ?*Control = null,
    meta: ?Value = null,
    config: ?Value = null,
    entopts: ?Value = null,
    options: ?Value = null,
    cleancfg: ?Value = null,
    // The option table make_options builds; a child context reads its base's.
    optable: ?[]const Value = null,
    entity: ?Entity = null,
    shared: ?Value = null,
    opmap: ?*OpMap = null,
    data: ?Value = null,
    reqdata: ?Value = null,
    mtch: ?Value = null,
    reqmatch: ?Value = null,
    point: ?Value = null,
    spec: ?*Spec = null,
    result: ?*SdkResult = null,
    response: ?*Response = null,
    // The sources the call passes beside its data, by field name.
    sources: binary.Sources = &.{},
    // The transfer record of a binary handle's call.
    transfer: ?*control_mod.Transfer = null,
};

pub const Context = struct {
    id: []const u8,
    out: std.StringHashMap(OutVal),
    ctrl: *Control,
    meta: Value,
    client: ?*sdk.ProjectNameSDK,
    utility: ?*Utility,
    op: *Operation,
    point: Value,
    config: Value,
    entopts: Value,
    // The validated options, as a hook sees them. zig cannot stop a write here;
    // a context made from a client reads its option table instead.
    options: Value,
    // The clean registry, beside the options rather than in them.
    cleancfg: Value,
    optable: ?[]const Value = null,
    opmap: *OpMap,
    response: ?*Response,
    result: ?*SdkResult,
    spec: ?*Spec,
    data: Value,
    reqdata: Value,
    mtch: Value,
    reqmatch: Value,
    // One of these maps held itself, and is a copy that ends there.
    circular: bool = false,
    entity: ?Entity,
    shared: Value,
    pending_err: ?*SdkError = null,
    // The sources the call passed, until the lift takes them.
    passed: binary.Sources = &.{},
    // The values of the point's binary fields, lifted out of reqdata.
    sources: ?[]const binary.Lifted = null,
    // A body that streams from its sources, which spec.body describes.
    plan: ?*binary.BodyPlan = null,

    fn mapOrEmpty(v: ?Value) Value {
        if (v) |val| {
            if (h.to_map(val) == .object) return val;
        }
        return h.omap();
    }

    fn endedMap(given: ?Value, circular: *bool) Value {
        const map = mapOrEmpty(given);
        const ended = ring.cut(map);
        if (ended.object != map.object) circular.* = true;
        return ended;
    }

    pub fn new(ctxspec: CtxSpec, basectx: ?*Context) *Context {
        const id = std.fmt.allocPrint(h.A(), "C{d}", .{h.rand_int(90000000) + 10000000}) catch "C0";

        const client = ctxspec.client orelse (if (basectx) |b| b.client else null);
        const utility = ctxspec.utility orelse (if (basectx) |b| b.utility else null);

        // Ctrl
        var ctrl: *Control = undefined;
        if (ctxspec.ctrl) |cm| {
            const c = Control.make();
            if (h.get_bool(cm, "throw")) |t| c.throw = t;
            if (h.getp(cm, "explain") == .object) c.explain = h.getp(cm, "explain");
            if (h.get_str(cm, "actor")) |a| c.actor = a;
            if (h.getp(cm, "paging") == .object) c.paging = ring.cut(h.getp(cm, "paging"));
            const tr = h.getp(cm, "transfer");
            if (tr == .object) {
                c.transfer = control_mod.Transfer.make(
                    h.get_str(tr, "slot") orelse "",
                    h.get_str(tr, "direction") orelse "",
                );
            }
            if (h.getp(cm, "signal") == .function) c.signal = h.getp(cm, "signal");
            if (h.get_str(cm, "accept")) |a| c.accept = a;
            if (h.getp(cm, "headers") == .object) c.headers = ring.cut(h.getp(cm, "headers"));
            ctrl = c;
        } else if (ctxspec.ctrl_obj) |co| {
            ctrl = co;
        } else if (if (ctxspec.opname == null) basectx else null) |b| {
            ctrl = b.ctrl;
        } else {
            ctrl = Control.make();
        }

        // Meta
        const meta: Value = ctxspec.meta orelse blk: {
            if (basectx) |b| {
                if (b.meta == .object) break :blk b.meta;
            }
            break :blk h.omap();
        };

        // Config / Entopts / Options / Entity / Shared: fall back to base.
        const config: Value = ctxspec.config orelse (if (basectx) |b| b.config else h.vnull());
        const entopts: Value = ctxspec.entopts orelse (if (basectx) |b| b.entopts else h.vnull());
        const options: Value = if (ctxspec.options) |given| ring.cut(given) else if (basectx) |b| b.options else h.vnull();
        const cleancfg: Value = ctxspec.cleancfg orelse (if (basectx) |b| b.cleancfg else h.vnull());
        const optable: ?[]const Value = ctxspec.optable orelse (if (basectx) |b| b.optable else null);
        const entity: ?Entity = ctxspec.entity orelse (if (basectx) |b| b.entity else null);
        const shared: Value = ctxspec.shared orelse blk: {
            if (basectx) |b| {
                if (b.shared == .object) break :blk b.shared;
            }
            break :blk h.vnull();
        };

        // Opmap (shared with the base context).
        const opmap: *OpMap = ctxspec.opmap orelse (if (basectx) |b| b.opmap else blk: {
            const m = h.A().create(OpMap) catch unreachable;
            m.* = OpMap.init(h.A());
            break :blk m;
        });

        // Data maps (never inherited).
        var circular = false;
        const data = endedMap(ctxspec.data, &circular);
        const reqdata = endedMap(ctxspec.reqdata, &circular);
        const mtch = endedMap(ctxspec.mtch, &circular);
        const reqmatch = endedMap(ctxspec.reqmatch, &circular);

        // Point / Spec / Result / Response: fall back to base.
        const point: Value = ctxspec.point orelse blk: {
            if (basectx) |b| {
                if (b.point == .object) break :blk b.point;
            }
            break :blk h.vnull();
        };
        const spec: ?*Spec = ctxspec.spec orelse (if (basectx) |b| b.spec else null);
        const result: ?*SdkResult = ctxspec.result orelse (if (basectx) |b| b.result else null);
        const response: ?*Response = ctxspec.response orelse (if (basectx) |b| b.response else null);

        const ctx = h.A().create(Context) catch unreachable;
        ctx.* = .{
            .id = id,
            .out = std.StringHashMap(OutVal).init(h.A()),
            .ctrl = ctrl,
            .meta = meta,
            .client = client,
            .utility = utility,
            .op = Operation.make(h.omap()),
            .point = point,
            .config = config,
            .entopts = entopts,
            .options = options,
            .cleancfg = cleancfg,
            .optable = optable,
            .opmap = opmap,
            .response = response,
            .result = result,
            .spec = spec,
            .data = data,
            .reqdata = reqdata,
            .mtch = mtch,
            .reqmatch = reqmatch,
            .circular = circular,
            .entity = entity,
            .shared = shared,
            .pending_err = null,
            .passed = ctxspec.sources,
            .sources = null,
        };
        if (ctxspec.transfer) |t| ctx.ctrl.transfer = t;

        const opname = ctxspec.opname orelse "";
        ctx.op = ctx.resolve_op(opname);

        return ctx;
    }

    fn resolve_op(self: *Context, opname: []const u8) *Operation {
        const entname: []const u8 = if (self.entity) |e| e.get_name() else "";
        const cache_key = std.fmt.allocPrint(h.A(), "{s}:{s}", .{ entname, opname }) catch opname;

        if (self.opmap.get(cache_key)) |op| return op;

        if (opname.len == 0) {
            return Operation.make(h.omap());
        }

        const opcfg = h.getpath(&.{ "entity", entname, "op", opname }, self.config);

        const input: []const u8 = if (std.mem.eql(u8, opname, "update") or std.mem.eql(u8, opname, "create") or
            std.mem.eql(u8, opname, "patch")) "data" else "match";

        const targets: Value = switch (h.getp(opcfg, "points")) {
            .array => h.getp(opcfg, "points"),
            else => h.olist(),
        };

        const op = Operation.make(h.jo(&.{
            .{ "entity", h.vstr(entname) },
            .{ "name", h.vstr(opname) },
            .{ "input", h.vstr(input) },
            .{ "points", targets },
        }));

        self.opmap.put(cache_key, op) catch {};
        return op;
    }

    pub fn make_error(self: *Context, code: []const u8, msg: []const u8) *SdkError {
        _ = self;
        return SdkError.make(code, msg);
    }

    // Stash a pending error and return the pipeline error sentinel.
    pub fn fail(self: *Context, code: []const u8, msg: []const u8) err.E {
        self.pending_err = SdkError.make(code, msg);
        return error.Sdk;
    }

    pub fn fail_err(self: *Context, e: *SdkError) err.E {
        self.pending_err = e;
        return error.Sdk;
    }

    pub fn take_err(self: *Context) ?*SdkError {
        const e = self.pending_err;
        self.pending_err = null;
        return e;
    }

    // The transfer record, the same object as ctrl.transfer.
    pub fn transfer(self: *Context) ?*control_mod.Transfer {
        return self.ctrl.transfer;
    }

    pub fn util(self: *Context) *Utility {
        return self.utility orelse unreachable;
    }

    // The record a logger or an error dump sees, cleaned; the live fields
    // stay raw for the pipeline's own use.
    pub fn to_value(self: *Context) Value {
        const record = h.omap();
        h.setp(record, "id", h.vstr(self.id));
        h.setp(record, "op", h.jo(&.{
            .{ "entity", h.vstr(self.op.entity) },
            .{ "name", h.vstr(self.op.name) },
            .{ "input", h.vstr(self.op.input) },
        }));
        if (self.spec) |sp| h.setp(record, "spec", sp.to_value());
        if (self.entity) |e| h.setp(record, "entity", h.vstr(e.get_name()));
        if (self.result) |r| h.setp(record, "result", r.to_value());
        if (self.response) |rp| {
            h.setp(record, "response", h.jo(&.{
                .{ "status", h.vnum(rp.status) },
                .{ "statusText", h.vstr(rp.status_text) },
                .{ "headers", rp.headers },
                .{ "body", rp.body },
            }));
        }
        h.setp(record, "meta", self.meta);
        return utility_mod.clean_util(self, record);
    }

    pub fn to_json(self: *Context) []const u8 {
        return h.jsonify_compact(self.to_value());
    }

    pub fn format(self: *const Context, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.writeAll("Context ");
        try writer.writeAll(@constCast(self).to_json());
    }

    // --- ctx.out staging helpers ---

    pub fn out_get(self: *Context, key: []const u8) ?OutVal {
        return self.out.get(key);
    }
    pub fn out_set(self: *Context, key: []const u8, val: OutVal) void {
        self.out.put(key, val) catch {};
    }
    pub fn out_val(self: *Context, key: []const u8) Value {
        if (self.out.get(key)) |ov| {
            switch (ov) {
                .val => |v| return v,
                else => {},
            }
        }
        return h.vnull();
    }
};
