// EntityName entity client (generated — mirrors the go/rust Entity fragment).

const std = @import("std");
const vs = @import("voxgig-struct");
const h = @import("../core/helpers.zig");
const errmod = @import("../core/error.zig");
const types = @import("../core/types.zig");
const ctxmod = @import("../core/context.zig");
const utility_mod = @import("../core/utility.zig");
const sdk = @import("../core/sdk.zig");
const binmod = @import("../core/binary.zig");
const basemod = @import("../core/entity_base.zig");

const Value = h.Value;
const Context = ctxmod.Context;
const CtxSpec = ctxmod.CtxSpec;
const Utility = utility_mod.Utility;
const OpResult = types.OpResult;
const StreamResult = types.StreamResult;
const OutVal = types.OutVal;
const Entity = types.Entity;

// Every operation resolves to the ENTITY, not the raw data — `list` to a
// slice of them, one per record; the record is reached through `data()`.
//
// `Value` cannot carry an entity (it is a closed data union) and the shared
// `OpResult` cannot name a per-entity type, so each entity declares its own
// result unions and the CONTRACT lives in those signatures.
pub const EntResult = union(enum) {
    ok: *EntyClass,
    err: *errmod.ProjectNameError,
};

pub const EntListResult = union(enum) {
    ok: []*EntyClass,
    err: *errmod.ProjectNameError,
};

pub const EntyClass = struct {
    pub const Result = EntResult;

    name: []const u8 = "entityname",
    client: *sdk.ProjectNameSDK,
    utility: *Utility,
    entopts: Value,
    data: Value,
    mtch: Value,
    entctx: ?*Context = null,
    // Set when a remove marks this instance deleted.
    deleted: bool = false,
    binary_info: binmod.SlotInfos = .empty,
    binary_tokens: binmod.SlotTokens = .empty,
    // #SessionField

    pub fn new(client: *sdk.ProjectNameSDK, entarg: Value) *EntyClass {
        const start = basemod.split_arg(entarg);

        const e = h.A().create(EntyClass) catch unreachable;
        e.* = .{
            .name = "entityname",
            .client = client,
            .utility = client.get_utility(),
            .entopts = start.entopts,
            .data = h.omap(),
            .mtch = start.mtch,
            .entctx = null,
        };

        e.entctx = basemod.construct(client, e.utility, e.asEntity(), e.entopts);
        return e;
    }

    fn ent_ctx(self: *EntyClass) *Context {
        return self.entctx orelse unreachable;
    }

    // Runs the pipeline and hands back THIS entity: run_op has just absorbed
    // the result into it.
    fn run_op_ent(self: *EntyClass, ctx: *Context, post_done: *const fn (*EntyClass, *Context) void) EntResult {
        return switch (self.run_op(ctx, post_done)) {
            .err => |e| EntResult{ .err = e },
            .ok => EntResult{ .ok = self },
        };
    }

    // A remove resolves to the entity, marked deleted. The instance KEEPS the
    // data it held — a caller can still read what was deleted — but it is no
    // longer a live record.
    pub fn mark_deleted(self: *EntyClass) void {
        self.deleted = true;
    }

    pub fn is_deleted(self: *EntyClass) bool {
        return self.deleted;
    }

    fn store_match(self: *EntyClass, ctx: *Context) void {
        basemod.store_match(&self.mtch, ctx);
    }

    fn store_data(self: *EntyClass, ctx: *Context) void {
        basemod.store_data(&self.data, ctx);
    }

    fn store_result(self: *EntyClass, ctx: *Context) void {
        self.store_match(ctx);
        self.store_data(ctx);
    }

    fn run_op(self: *EntyClass, ctx: *Context, post_done: *const fn (*EntyClass, *Context) void) OpResult {
        if (basemod.run_steps(self.utility, ctx)) |failed| return failed;
        post_done(self, ctx);
        return basemod.doneResult(self.utility, ctx);
    }

    /// Streaming operation: runs `action` through the full pipeline and
    /// returns the result items. core/entity_base.zig says what `callopts`
    /// takes.
    pub fn stream(self: *EntyClass, action: []const u8, args: Value, callopts: Value) StreamResult {
        return basemod.stream(self.utility, self.ent_ctx(), self.mtch, self.data, action, args, callopts);
    }

    // ---- Entity interface ----

    fn e_of(p: *anyopaque) *EntyClass {
        return @ptrCast(@alignCast(p));
    }
    fn v_get_name(p: *anyopaque) []const u8 {
        return e_of(p).name;
    }
    fn v_make(p: *anyopaque) Entity {
        const self = e_of(p);
        return EntyClass.new(self.client, basemod.clone_opts(self.entopts)).asEntity();
    }
    fn v_data(p: *anyopaque, args: ?Value) Value {
        return e_of(p).data_impl(args);
    }
    fn v_matchv(p: *anyopaque, args: ?Value) Value {
        return e_of(p).matchv_impl(args);
    }
    fn v_held_data(p: *anyopaque) Value {
        return e_of(p).data;
    }

    const entity_vtable = Entity.VTable{
        .get_name = v_get_name,
        .make = v_make,
        .data = v_data,
        .matchv = v_matchv,
        .held_data = v_held_data,
        // #SessionVtable
    };

    pub fn asEntity(self: *EntyClass) Entity {
        return .{ .ptr = @ptrCast(self), .vtable = &entity_vtable };
    }

    fn data_impl(self: *EntyClass, args: ?Value) Value {
        return basemod.data_impl(self.utility, self.ent_ctx(), &self.data, args);
    }

    fn matchv_impl(self: *EntyClass, args: ?Value) Value {
        return basemod.matchv_impl(self.utility, self.ent_ctx(), &self.mtch, args);
    }

    // ---- CRUD operations ----
    // #LoadOp
    // #ListOp
    // #CreateOp
    // #UpdateOp
    // #PatchOp
    // #RemoveOp
    // #BinarySlot
    // #SessionDriver
};
