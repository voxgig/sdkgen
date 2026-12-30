// ProjectNameError: the SDK error type (mirrors go core/error.go / the rust
// SdkError fragment). The pipeline error discipline is `E!T` (E = error{Sdk})
// with the rich error object stashed on the context's pending_err, then read
// back by makeError. This templated file only needs the project name.

const std = @import("std");
const vs = @import("voxgig-struct");
const mem = @import("mem.zig");
const control = @import("control.zig");
const Value = vs.JsonValue;

pub const ProjectNameError = struct {
    sdk: []const u8 = "ProjectName",
    code: []const u8,
    msg: []const u8,
    // Cleaned snapshots attached by makeError (null until then). The context
    // is not on the error at all, so what prints is what makeError cleaned.
    result: Value = .{ .null = {} },
    spec: Value = .{ .null = {} },
    // The HTTP status, -1 when there was no response.
    status: i64 = -1,
    // A file transfer's lapsed limit: `{ kind, ms }`.
    timeout: Value = .{ .null = {} },
    // What a refused retry failed with, as a record.
    cause: Value = .{ .null = {} },
    // A failed save's kept partial, the token that resumes it. Not named
    // `token`: that is a sensitive key name, which a clean masks whole.
    @"resume": ?control.ResumeToken = null,

    // Heap-allocate a fresh error on the SDK arena (so it can be pointed at
    // from ctx.pending_err / ctrl.err and outlive the call frame).
    pub fn make(code: []const u8, msg: []const u8) *ProjectNameError {
        const e = mem.a().create(ProjectNameError) catch unreachable;
        e.* = .{ .sdk = "ProjectName", .code = code, .msg = msg };
        return e;
    }

    // A GraphQL server says so in its errors, under any status.
    pub fn not_found(self: *const ProjectNameError) bool {
        return 404 == self.status or std.mem.eql(u8, "request_notfound", self.code);
    }

    pub fn to_json(self: *const ProjectNameError) []const u8 {
        const out = Value.makeMap(mem.a()) catch return "{}";
        out.object.put("sdk", .{ .string = self.sdk }) catch {};
        out.object.put("code", .{ .string = self.code }) catch {};
        out.object.put("msg", .{ .string = self.msg }) catch {};
        out.object.put("status", .{ .integer = self.status }) catch {};
        out.object.put("result", self.result) catch {};
        out.object.put("spec", self.spec) catch {};
        if (self.timeout != .null) out.object.put("timeout", self.timeout) catch {};
        if (self.@"resume") |token| {
            const text = token.toJson(mem.a()) catch "null";
            const parsed = @import("../utility/jsonparse.zig").json_parse(text) catch Value{ .null = {} };
            out.object.put("resume", parsed) catch {};
        }
        return vs.jsonifyCompact(mem.a(), out) catch "{}";
    }

    pub fn to_string(self: *const ProjectNameError) []const u8 {
        const spec = vs.jsonifyCompact(mem.a(), self.spec) catch "null";
        return std.fmt.allocPrint(mem.a(), "{s} [{s}] spec={s}", .{ self.msg, self.code, spec }) catch self.msg;
    }

    pub fn format(self: *const ProjectNameError, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.writeAll(self.to_string());
    }
};

// The pipeline error set. The payload travels via ctx.pending_err.
pub const E = error{Sdk};
