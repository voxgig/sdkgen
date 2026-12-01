// An entity's named bytes (the zig port of tm/ts/src/utility/codec/HandleCodec.ts).
// Each call is one run of the entity's own operation on the slot's point; in
// core only whole, in-memory bodies move.

const std = @import("std");
const h = @import("../../core/helpers.zig");
const errmod = @import("../../core/error.zig");
const binary = @import("../../core/binary.zig");
const control_mod = @import("../../core/control.zig");

const Value = h.Value;
const SdkError = errmod.ProjectNameError;

// A slot the entity component derived from the model: the action whose
// points move its bytes ('' for the entity's own), and the operations that
// read and write them.
pub const BinarySlot = struct {
    name: []const u8,
    action: []const u8,
    read: ?[]const u8 = null,
    write: ?[]const u8 = null,
};

pub const BytesResult = union(enum) {
    ok: []const u8,
    err: *SdkError,
};

pub const StreamResult = union(enum) {
    ok: *binary.BinaryReadStream,
    err: *SdkError,
};

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}

// An entity's match as text pairs, sorted by key.
fn matchedOf(mtch: Value) []const control_mod.MatchPair {
    var out: std.ArrayList(control_mod.MatchPair) = .empty;
    if (mtch == .object) {
        var it = mtch.object.iterator();
        while (it.next()) |kv| {
            const v = kv.value_ptr.*;
            if (v == .null) continue;
            out.append(h.A(), .{ .key = kv.key_ptr.*, .value = if (v == .string) v.string else h.jsonify_compact(v) }) catch {};
        }
    }
    control_mod.sortPairs(out.items);
    return out.items;
}

pub fn BinaryHandle(comptime Ent: type) type {
    return struct {
        const Self = @This();

        entity: *Ent,
        slot: []const u8,
        def: ?BinarySlot,

        pub fn make(entity: *Ent, slots: []const BinarySlot, slot: []const u8) Self {
            var def: ?BinarySlot = null;
            for (slots) |s| {
                if (std.mem.eql(u8, s.name, slot)) def = s;
            }
            return .{ .entity = entity, .slot = slot, .def = def };
        }

        // The whole body, or one range of it, within maxBuffer.
        pub fn bytes(self: Self, opts: Value, ctrl: control_mod.BinaryCtrl) BytesResult {
            const featured = self.featureExt();
            if (featured == null and h.getp(opts, "range") != .null) return .{ .err = self.inactive("read a range") };
            const def = switch (self.direction(true)) {
                .err => |e| return .{ .err = e },
                .ok => |d| d,
            };
            if (featured) |ext| {
                return switch (ext.bytes(ext.ptr, self.call(def, "read"), opts, ctrl)) {
                    .ok => |b| .{ .ok = b },
                    .err => |e| .{ .err = e },
                };
            }
            const transfer = control_mod.Transfer.make(self.slot, "read");
            switch (self.entity.load_with(self.select(def), ctrl.ctrl, .{ .transfer = transfer })) {
                .err => |e| return .{ .err = e },
                .ok => {},
            }
            return .{ .ok = transfer.bytes orelse "" };
        }

        // Sends a source as the slot's body; resolves to the entity.
        pub fn put(self: Self, source: binary.BinarySource, opts: Value, ctrl: control_mod.BinaryCtrl) Ent.Result {
            const def = switch (self.direction(false)) {
                .err => |e| return .{ .err = e },
                .ok => |d| d,
            };
            if (self.featureExt()) |ext| {
                if (ext.put(ext.ptr, self.call(def, "write"), source, opts, ctrl)) |e| return .{ .err = e };
                return .{ .ok = self.entity };
            }
            const sources = h.A().alloc(binary.SourceEntry, 1) catch unreachable;
            sources[0] = .{ .name = binary.RAW_BODY, .source = source };
            const opwith = binary.OpWith{ .sources = sources, .transfer = control_mod.Transfer.make(self.slot, "write") };
            if (runOp(self.entity, def.write orelse "update", self.select(def), ctrl.ctrl, opwith)) |e| return .{ .err = e };
            return .{ .ok = self.entity };
        }

        // The body as it arrives, at constant memory.
        pub fn stream(self: Self, opts: Value, ctrl: control_mod.BinaryCtrl) StreamResult {
            return self.reader("stream", opts, ctrl);
        }

        // The body as a reader, as stream() gives it.
        pub fn open(self: Self, opts: Value, ctrl: control_mod.BinaryCtrl) StreamResult {
            return self.reader("open", opts, ctrl);
        }

        // The body handed to a callback per chunk; resolves to the entity.
        pub fn pipe(self: Self, sink: binary.Sink, opts: Value, ctrl: control_mod.BinaryCtrl) Ent.Result {
            const ext = self.featureExt() orelse return .{ .err = self.inactive("pipe") };
            const def = switch (self.direction(true)) {
                .err => |e| return .{ .err = e },
                .ok => |d| d,
            };
            if (ext.pipe(ext.ptr, self.call(def, "read"), sink, opts, ctrl)) |e| return .{ .err = e };
            return .{ .ok = self.entity };
        }

        // The body written to the caller's path; resolves to the entity.
        pub fn save(self: Self, path: []const u8, opts: Value, ctrl: control_mod.BinaryCtrl) Ent.Result {
            const ext = self.featureExt() orelse return .{ .err = self.inactive("save") };
            const def = switch (self.direction(true)) {
                .err => |e| return .{ .err = e },
                .ok => |d| d,
            };
            if (ext.save(ext.ptr, self.call(def, "read"), path, opts, ctrl)) |e| return .{ .err = e };
            return .{ .ok = self.entity };
        }

        // A save that continues the partial a failed save kept, from its
        // token; checked before any request. Resolves to the entity.
        pub fn save_resume(self: Self, path: []const u8, from: *const control_mod.ResumeToken, opts: Value, ctrl: control_mod.BinaryCtrl) Ent.Result {
            const ext = self.featureExt() orelse return .{ .err = self.inactive("save") };
            const def = switch (self.direction(true)) {
                .err => |e| return .{ .err = e },
                .ok => |d| d,
            };
            if (ext.saveResume(ext.ptr, self.call(def, "read"), path, from, opts, ctrl)) |e| return .{ .err = e };
            return .{ .ok = self.entity };
        }

        // Under the server's name, once made safe; resolves to the entity.
        pub fn save_into(self: Self, dir: []const u8, opts: Value, ctrl: control_mod.BinaryCtrl) Ent.Result {
            const ext = self.featureExt() orelse return .{ .err = self.inactive("saveInto") };
            const def = switch (self.direction(true)) {
                .err => |e| return .{ .err = e },
                .ok => |d| d,
            };
            if (ext.saveInto(ext.ptr, self.call(def, "read"), dir, opts, ctrl)) |e| return .{ .err = e };
            return .{ .ok = self.entity };
        }

        pub const InfoResult = union(enum) { ok: ?control_mod.TransferInfo, err: *SdkError };

        // What the server said of the last completed transfer of this slot.
        // An unknown slot is refused, not answered empty.
        pub fn info(self: Self) InfoResult {
            if (self.def == null) return .{ .err = SdkError.make("binary_slot_unknown",
                fmt("Entity \"{s}\" has no binary slot \"{s}\".", .{ self.entity.name, self.slot })) };
            return .{ .ok = self.entity.binary_info.get(self.slot) };
        }

        pub const TokenResult = union(enum) { ok: ?control_mod.ResumeToken, err: *SdkError };

        // The resume token of this slot's last download kept partial, as a
        // copy owned by `a` (free it with deinit), or null. An unknown slot
        // is refused.
        pub fn token(self: Self, a: std.mem.Allocator) TokenResult {
            if (self.def == null) return .{ .err = SdkError.make("binary_slot_unknown",
                fmt("Entity \"{s}\" has no binary slot \"{s}\".", .{ self.entity.name, self.slot })) };
            const kept = self.entity.binary_tokens.get(self.slot) orelse return .{ .ok = null };
            return .{ .ok = kept.clone(a) catch return .{ .err = SdkError.make("binary_resume_invalid", "The resume token cannot be copied.") } };
        }

        fn reader(self: Self, what: []const u8, opts: Value, ctrl: control_mod.BinaryCtrl) StreamResult {
            const ext = self.featureExt() orelse return .{ .err = self.inactive(what) };
            const def = switch (self.direction(true)) {
                .err => |e| return .{ .err = e },
                .ok => |d| d,
            };
            return switch (ext.stream(ext.ptr, self.call(def, "read"), opts, ctrl)) {
                .ok => |r| .{ .ok = r },
                .err => |e| .{ .err = e },
            };
        }

        fn featureExt(self: Self) ?*const binary.BinaryExt {
            return self.entity.client.binaryExt;
        }

        const Run = struct {
            entity: *Ent,
            op: []const u8,

            fn call(p: *anyopaque, select_: Value, ctrl: Value, opwith: binary.OpWith) ?*SdkError {
                const run: *Run = @ptrCast(@alignCast(p));
                return runOp(run.entity, run.op, select_, ctrl, opwith);
            }
        };

        fn call(self: Self, def: BinarySlot, way: []const u8) binary.BinaryCall {
            const read = std.mem.eql(u8, way, "read");
            const run = h.A().create(Run) catch unreachable;
            run.* = .{ .entity = self.entity, .op = (if (read) def.read else def.write) orelse "update" };
            return .{
                .infos = &self.entity.binary_info,
                .tokens = &self.entity.binary_tokens,
                .matched = matchedOf(self.entity.mtch),
                .entity_name = self.entity.name,
                .slot = self.slot,
                .direction = way,
                .select = self.select(def),
                .run_ptr = @ptrCast(run),
                .run = Run.call,
            };
        }

        fn runOp(entity: *Ent, op: []const u8, select_: Value, ctrl: Value, opwith: binary.OpWith) ?*SdkError {
            const res = if (std.mem.eql(u8, op, "load"))
                entity.load_with(select_, ctrl, opwith)
            else if (std.mem.eql(u8, op, "create"))
                entity.create_with(select_, ctrl, opwith)
            else if (std.mem.eql(u8, op, "patch"))
                entity.patch_with(select_, ctrl, opwith)
            else
                entity.update_with(select_, ctrl, opwith);
            return switch (res) {
                .err => |e| e,
                .ok => null,
            };
        }

        fn select(_: Self, def: BinarySlot) Value {
            if (0 == def.action.len) return h.omap();
            return h.jo(&.{.{ "$action", h.vstr(def.action) }});
        }

        const Direction = union(enum) {
            ok: BinarySlot,
            err: *SdkError,
        };

        fn direction(self: Self, read: bool) Direction {
            const def = self.def orelse return .{ .err = SdkError.make("binary_slot_unknown",
                fmt("Entity \"{s}\" has no binary slot \"{s}\".", .{ self.entity.name, self.slot })) };
            if ((if (read) def.read else def.write) == null) {
                return .{ .err = SdkError.make("binary_slot_direction", fmt("The binary slot \"{s}\" of entity " ++
                    "\"{s}\" cannot be {s}.", .{ self.slot, self.entity.name, if (read) "read" else "written" })) };
            }
            return .{ .ok = def };
        }

        fn inactive(self: Self, what: []const u8) *SdkError {
            return SdkError.make("binary_feature_inactive", fmt("The binary slot \"{s}\" of entity \"{s}\" " ++
                "cannot {s} without the binary feature; in core it answers bytes() and put().", .{ self.slot, self.entity.name, what }));
        }
    };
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
