// An upload session entity's send(), token() and resume(). Kept apart from
// the slot handle, which ships only where the model declares a slot.

const std = @import("std");
const h = @import("../core/helpers.zig");
const errmod = @import("../core/error.zig");
const binary = @import("../core/binary.zig");
const control_mod = @import("../core/control.zig");

const Value = h.Value;
const SdkError = errmod.ProjectNameError;

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}

pub const SessionTokenResult = union(enum) { ok: control_mod.SessionToken, err: *SdkError };

// An upload session entity's send(), token() and resume(), delegating to the
// binary feature as the handle does. The record of the session is the
// entity's own field, so it goes with the instance.
pub fn Session(comptime Ent: type) type {
    return struct {
        fn inactive(entity: *Ent) *SdkError {
            return SdkError.make("binary_feature_inactive", fmt("Entity \"{s}\" is an upload session: send(), token() " ++
                "and resume() need the binary feature.", .{entity.name}));
        }

        const Run = struct {
            fn call(p: *anyopaque, op: []const u8, ctrl: Value, opwith: binary.OpWith) ?*SdkError {
                const entity: *Ent = @ptrCast(@alignCast(p));
                const res = if (std.mem.eql(u8, op, "load"))
                    entity.load_with(h.omap(), ctrl, opwith)
                else if (std.mem.eql(u8, op, "create"))
                    entity.create_with(h.omap(), ctrl, opwith)
                else if (std.mem.eql(u8, op, "patch"))
                    entity.patch_with(h.omap(), ctrl, opwith)
                else
                    entity.update_with(h.omap(), ctrl, opwith);
                return switch (res) {
                    .err => |e| e,
                    .ok => null,
                };
            }
        };

        fn call(entity: *Ent, def: *const binary.SessionDef) binary.SessionCall {
            return .{
                .state = &entity.binary_session,
                .def = def.*,
                .entity_name = entity.name,
                .ctx = entity.entctx.?,
                .entity = entity.asEntity(),
                .run_ptr = @ptrCast(entity),
                .run = Run.call,
            };
        }

        pub fn send(entity: *Ent, def: *const binary.SessionDef, source: binary.BinarySource, opts: Value, ctrl: control_mod.BinaryCtrl) Ent.Result {
            const ext = entity.client.binaryExt orelse return .{ .err = inactive(entity) };
            if (ext.sessionSend(ext.ptr, call(entity, def), source, opts, ctrl)) |e| return .{ .err = e };
            return .{ .ok = entity };
        }

        pub fn token(entity: *Ent, def: *const binary.SessionDef, a: std.mem.Allocator) SessionTokenResult {
            const ext = entity.client.binaryExt orelse return .{ .err = inactive(entity) };
            const view = ext.sessionToken(ext.ptr, call(entity, def));
            return .{ .ok = view.clone(a) catch return .{ .err = SdkError.make("binary_resume_invalid", "The resume token cannot be copied.") } };
        }

        pub fn @"resume"(entity: *Ent, def: *const binary.SessionDef, from: *const control_mod.SessionToken) Ent.Result {
            const ext = entity.client.binaryExt orelse return .{ .err = inactive(entity) };
            const next = Ent.new(entity.client, h.clone(entity.entopts));
            if (ext.sessionResume(ext.ptr, call(next, def), from)) |e| return .{ .err = e };
            return .{ .ok = next };
        }
    };
}
