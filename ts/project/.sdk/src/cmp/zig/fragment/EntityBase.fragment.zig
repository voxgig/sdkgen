// What the entities share: the operation runner, the stream, and the reads and
// writes of an entity's state. The state is each entity's own fields: a
// function here takes the ones it needs.

const std = @import("std");
const h = @import("helpers.zig");
const types = @import("types.zig");
const ctxmod = @import("context.zig");
const utility_mod = @import("utility.zig");
const sdk = @import("sdk.zig");

const Value = h.Value;
const Context = ctxmod.Context;
const CtxSpec = ctxmod.CtxSpec;
const Utility = utility_mod.Utility;
const OpResult = types.OpResult;
const StreamResult = types.StreamResult;
const OutVal = types.OutVal;
const Entity = types.Entity;

pub const Start = struct { entopts: Value, mtch: Value };

// `active` is the one entity option; any other member of the accessor's
// argument starts the match, so an argument holding `planet_id` names the parent.
pub fn split_arg(entarg: Value) Start {
    const entopts = h.omap();
    const mtch = h.omap();
    if (entarg == .object) {
        var it = entarg.object.iterator();
        while (it.next()) |kv| {
            const into = if (std.mem.eql(u8, kv.key_ptr.*, "active")) entopts else mtch;
            h.setp(into, kv.key_ptr.*, h.clone(kv.value_ptr.*));
        }
    }
    const act = h.get_bool(entopts, "active");
    if (act == null) {
        h.setp(entopts, "active", h.vbool(true));
    } else if (act.? != false) {
        h.setp(entopts, "active", h.vbool(true));
    }
    return .{ .entopts = entopts, .mtch = mtch };
}

// The context of a new entity, which holds the entity.
pub fn construct(client: *sdk.ProjectNameSDK, utility: *Utility, entity: Entity, entopts: Value) *Context {
    const entctx = utility.make_context(CtxSpec{
        .entity = entity,
        .entopts = entopts,
    }, client.get_root_ctx());

    utility.feature_hook(entctx, "PostConstructEntity");
    return entctx;
}

pub fn clone_opts(entopts: Value) Value {
    const opts = h.omap();
    if (entopts == .object) {
        var it = entopts.object.iterator();
        while (it.next()) |kv| h.setp(opts, kv.key_ptr.*, kv.value_ptr.*);
    }
    return opts;
}

pub fn data_impl(utility: *Utility, entctx: *Context, data: *Value, args: ?Value) Value {
    if (args) |arg| {
        if (!h.is_noval(arg)) {
            data.* = if (arg == .null) h.omap() else h.clone(arg);
            utility.feature_hook(entctx, "SetData");
        }
    }
    utility.feature_hook(entctx, "GetData");
    return h.clone(data.*);
}

pub fn matchv_impl(utility: *Utility, entctx: *Context, mtch: *Value, args: ?Value) Value {
    if (args) |arg| {
        if (!h.is_noval(arg)) {
            const cloned = h.to_map(h.clone(arg));
            mtch.* = switch (cloned) {
                .object => cloned,
                else => h.omap(),
            };
            utility.feature_hook(entctx, "SetMatch");
        }
    }
    utility.feature_hook(entctx, "GetMatch");
    return h.clone(mtch.*);
}

// What an operation keeps of its result: the match, then the record.
pub fn store_match(mtch: *Value, ctx: *Context) void {
    const result = ctx.result orelse return;
    if (result.resmatch == .object) mtch.* = result.resmatch;
}

pub fn store_data(data: *Value, ctx: *Context) void {
    const result = ctx.result orelse return;
    if (h.is_noval(result.resdata)) return;
    const cm = h.to_map(h.clone(result.resdata));
    data.* = if (cm == .object) cm else h.omap();
}

fn opError(utility: *Utility, ctx: *Context) OpResult {
    const v = utility.make_error(ctx) catch return .{ .err = ctx.pending_err.? };
    return .{ .ok = v };
}

pub fn doneResult(utility: *Utility, ctx: *Context) OpResult {
    const v = utility.done(ctx) catch return .{ .err = ctx.pending_err.? };
    return .{ .ok = v };
}

// A failed step leaves through make_error, then PreDone, which it skipped.
fn opFailed(utility: *Utility, ctx: *Context) OpResult {
    const res = opError(utility, ctx);
    utility.feature_hook(ctx, "PreDone");
    return res;
}

// Runs an operation as far as PreDone. A failed step is answered here; null
// leaves the entity to store what the operation keeps, then to end through
// doneResult.
pub fn run_steps(utility: *Utility, ctx: *Context) ?OpResult {
    // #PrePoint-Hook

    const point = utility.make_point(ctx) catch return opFailed(utility, ctx);
    ctx.out_set("point", OutVal{ .val = point });

    // #PreSpec-Hook

    const spec = utility.make_spec(ctx) catch return opFailed(utility, ctx);
    ctx.out_set("spec", OutVal{ .spec = spec });

    // #PreRequest-Hook

    const resp = utility.make_request(ctx) catch return opFailed(utility, ctx);
    ctx.out_set("request", OutVal{ .response = resp });

    // #PreResponse-Hook

    const resp2 = utility.make_response(ctx) catch return opFailed(utility, ctx);
    ctx.out_set("response", OutVal{ .response = resp2 });

    // #PreResult-Hook

    const result = utility.make_result(ctx) catch return opFailed(utility, ctx);
    ctx.out_set("result", OutVal{ .result = result });

    // #PreDone-Hook

    return null;
}

// What make_error or done hands back, as a stream: the error, or under
// `throw: false` the data there is.
fn streamItems(res: OpResult) StreamResult {
    const data = switch (res) {
        .err => |e| return .{ .err = e },
        .ok => |v| v,
    };
    if (data == .array) {
        return .{ .ok = data.array.data.items };
    } else if (!h.is_noval(data)) {
        var out: std.ArrayList(Value) = .empty;
        out.append(h.A(), data) catch {};
        return .{ .ok = out.toOwnedSlice(h.A()) catch &.{} };
    }
    return .{ .ok = &.{} };
}

/// An entity's stream(): `entctx`, `mtch` and `data` are that entity's.
/// Runs `action` through the full pipeline and returns the result items, so
/// the `streaming` feature's incremental output, when that feature is active,
/// is reachable from a generated entity (a normal op call materialises the
/// whole result). This runtime is synchronous and zig has no built-in lazy
/// iterators, so the items are a materialised slice the caller walks; a
/// failed operation is `.err`, as an operation's is. `callopts` parameterises
/// the call: inbound yields the streaming feature's items when active, else
/// the materialised items; `ctrl` threads pipeline control.
pub fn stream(
    utility: *Utility,
    entctx: *Context,
    mtch: Value,
    data: Value,
    action: []const u8,
    args: Value,
    callopts: Value,
) StreamResult {
    const stream_opts: Value = switch (callopts) {
        .object => callopts,
        else => h.omap(),
    };

    // A copy: the caller's ctrl gains no key, and explain stays its own record.
    const ctrl = h.omap();
    const given = h.to_map(h.getp(stream_opts, "ctrl"));
    if (given == .object) {
        var it = given.object.iterator();
        while (it.next()) |kv| h.setp(ctrl, kv.key_ptr.*, kv.value_ptr.*);
    }
    h.setp(ctrl, "stream", stream_opts);

    const reqmatch: Value = switch (args) {
        .object => args,
        else => h.omap(),
    };

    const ctx = utility.make_context(CtxSpec{
        .opname = action,
        .ctrl = ctrl,
        .mtch = mtch,
        .data = data,
        .reqmatch = reqmatch,
    }, entctx);

    // Run the same pipeline as run_steps, firing the feature hooks (an
    // active streaming feature attaches result.stream on PreResult). A
    // failed step leaves through make_error, as an operation's does.
    utility.feature_hook(ctx, "PrePoint");
    const point = utility.make_point(ctx) catch return streamItems(opFailed(utility, ctx));
    ctx.out_set("point", OutVal{ .val = point });

    utility.feature_hook(ctx, "PreSpec");
    const spec = utility.make_spec(ctx) catch return streamItems(opFailed(utility, ctx));
    ctx.out_set("spec", OutVal{ .spec = spec });

    utility.feature_hook(ctx, "PreRequest");
    const resp = utility.make_request(ctx) catch return streamItems(opFailed(utility, ctx));
    ctx.out_set("request", OutVal{ .response = resp });

    utility.feature_hook(ctx, "PreResponse");
    const resp2 = utility.make_response(ctx) catch return streamItems(opFailed(utility, ctx));
    ctx.out_set("response", OutVal{ .response = resp2 });

    utility.feature_hook(ctx, "PreResult");
    const result = utility.make_result(ctx) catch return streamItems(opFailed(utility, ctx));
    ctx.out_set("result", OutVal{ .result = result });

    utility.feature_hook(ctx, "PreDone");

    // Inbound: prefer the streaming feature's incremental producer; else
    // fall back to the materialised items so stream always yields.
    if (ctx.result) |res| {
        if (res.stream) |sf| {
            // done() does not run on this path, so its record is cleaned here.
            utility.clean_explain(ctx);
            return .{ .ok = sf.call(sf.ctx) };
        }
    }

    return streamItems(doneResult(utility, ctx));
}
