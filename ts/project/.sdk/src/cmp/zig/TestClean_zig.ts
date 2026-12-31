import {
  cleanSkips,
  cmp,
  configDefinition,
  each,
  File,
  Content,
  entityClassName,
  entityCollection,
  entitySlots,
  fact,
  slotMedia,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'

import { zigAccessor } from './Language_zig'
import { zigElems } from './utility_zig'


// The canary sweep, the zig port of TestClean_ts.ts: see that component.
// Each operation carries the path parameters its config points declare, and
// its name, which the second sweep finds a binary body's operation by.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const { target } = props

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  const entityColl = entityCollection(model)
  const rank: Record<string, number> = { list: 0, load: 1 }
  const configEntity = configDefinition(model, target.name).def.entity || {}

  const candidates: Candidate[] = []
  each(entityColl)
    .filter((e: any) => false !== e.active)
    .forEach((e: any) => {
      const method = zigAccessor(e.name)
      const cls = entityClassName(e, entityColl)
      Object.keys(e.op || {})
        .filter((op) => ['list', 'load', 'create', 'update', 'patch', 'remove'].includes(op))
        .sort((a, b) => ((rank[a] ?? 2) - (rank[b] ?? 2)) || a.localeCompare(b))
        .forEach((op) => candidates.push({
          name: e.name + '.' + op, method, mod: method, cls, op,
          params: pointParams(configEntity[e.name]?.op?.[op]),
        }))
    })

  // Every transfer this SDK can make, a slot's read and a slot's write: zig
  // dispatches statically, so each is a function generated beside the table.
  const transfers: Transfer[] = []
  each(entityColl)
    .filter((e: any) => false !== e.active)
    .forEach((e: any) => {
      for (const slot of entitySlots(e)) {
        for (const way of ['read', 'write'] as const) {
          const op = slot[way]
          if (null == op) continue
          transfers.push({
            name: e.name + '.' + ('' === slot.name ? '$body' : slot.name) + '.' + way,
            method: zigAccessor(e.name), slot: slot.name, way,
            media: slotMedia(e, slot)[way],
            params: slotParams(configEntity[e.name]?.op?.[op], slot.action),
          })
        }
      }
    })

  File({ name: 'clean_test.' + target.ext }, () =>
    Content(render(auth, candidates, transfers, cleanSkips(model))))
})


type Candidate = {
  name: string, method: string, mod: string, cls: string, op: string, params: string[]
}


type Transfer = {
  name: string, method: string, slot: string, way: 'read' | 'write', media?: string,
  params: string[]
}


// What a call on the points that move a slot's bytes must carry: their path
// parameters, and the fields their selector requires.
function slotParams(opdef: any, action: string): string[] {
  const points = (opdef?.points || []).filter((p: any) => (p?.select?.$action ?? '') === action)
  const chosen = 0 < points.length ? points : (opdef?.points || [])
  const names = pointParams({ points: chosen })
  for (const point of chosen) {
    for (const f of point?.select?.exist || []) {
      if ('string' === typeof f && !names.includes(f)) names.push(f)
    }
  }
  return names
}


// Every path parameter an operation's points declare, as the generated
// config carries them (points[].args.params[].name).
function pointParams(opdef: any): string[] {
  const names: string[] = []
  for (const point of opdef?.points || []) {
    for (const p of point?.args?.params || []) {
      if ('string' === typeof p?.name && !names.includes(p.name)) names.push(p.name)
    }
  }
  return names
}


function zigbool(b: boolean): string {
  return b ? 'true' : 'false'
}


function zigstr(s: string): string {
  return '"' + String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"'
}


function candidateFn(c: Candidate): string {
  const name = 'try_' + c.method + '_' + c.op
  if ('list' === c.op) {
    return `
fn ${name}(client: *sdk.SDK, mtch: Value, ctrl: Value) Outcome {
    const ent = client.${c.method}(vnull());
    switch (ent.list(mtch, ctrl)) {
        .ok => |ents| {
            const records = h.olist();
            for (ents) |e| records.array.append(e.asEntity().data(null)) catch {};
            return .{ .ok = true, .err = null, .result = records, .match = ent.asEntity().matchv(null) };
        },
        .err => |e| return .{ .ok = false, .err = e, .result = vnull(), .match = ent.asEntity().matchv(null) },
    }
}
`
  }
  return `
fn ${name}(client: *sdk.SDK, mtch: Value, ctrl: Value) Outcome {
    const ent = client.${c.method}(vnull());
    switch (ent.${c.op}(mtch, ctrl)) {
        .ok => |res| return .{ .ok = true, .err = null, .result = res.asEntity().data(null), .match = ent.asEntity().matchv(null) },
        .err => |e| return .{ .ok = false, .err = e, .result = vnull(), .match = ent.asEntity().matchv(null) },
    }
}
`
}


function streamFn(c: Candidate): string {
  return `
fn stream_${c.method}_${c.op}(client: *sdk.SDK, mtch: Value, callopts: Value) sdk.StreamResult {
    return client.${c.method}(vnull()).stream("${c.op}", mtch, callopts);
}
`
}


function transferFn(t: Transfer, i: number): string {
  const ids = 0 === t.params.length ? 'h.omap()' :
    'h.jo(&.' + zigElems(t.params.map((p) => '.{ ' + zigstr(p) + ', h.vstr("p1") }')) + ')'
  const call = 'read' === t.way ? `switch (handle.bytes(vnull(), .{ .ctrl = ctrl })) {
        .ok => |b| return .{ .err = null, .result = h.vstr(b), .match = ent.asEntity().matchv(null) },` :
    `switch (handle.put(sdk.BinarySource.bytes(CONTENT, null, ${null == t.media ? 'null' : zigstr(t.media)}), vnull(), .{ .ctrl = ctrl })) {
        .ok => |r| return .{ .err = null, .result = r.asEntity().data(null), .match = ent.asEntity().matchv(null) },`
  return `
fn transfer_${i}(client: *sdk.SDK, ctrl: Value) Moved {
    const ent = client.${t.method}(vnull());
    const ids = ${ids};
    _ = ent.asEntity().data(h.clone(ids));
    _ = ent.asEntity().matchv(h.clone(ids));
    const handle = ent.binary(${zigstr(t.slot)});
    ${call}
        .err => |e| return .{ .err = e, .result = vnull(), .match = ent.asEntity().matchv(null) },
    }
}
`
}


function render(auth: {
  suppressed: boolean, where: string, name: string, basic: boolean
}, candidates: Candidate[], transfers: Transfer[],
  skips: { body: string, raw: string[], answer: string }): string {
  return `// The canary sweep: every credential slot holds a distinctive value, every
// diagnostic feature this SDK ships is switched on with a capturing sink, a
// real operation runs through every outcome, and every string that leaves
// is searched for the canaries and their encoded forms; a second sweep does
// the same for a body of bytes. With clean off the canary MUST show.

const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh.zig");
const h = sdk.h;
const Value = sdk.Value;
const testing = std.testing;

fn vnull() Value {
    return Value{ .null = {} };
}

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}

// Generated: the credential's wire placement is fixed when the SDK is built.
const AUTH = .{
    .suppressed = ${zigbool(auth.suppressed)},
    .where = ${zigstr(auth.where)},
    .name = ${zigstr(auth.name)},
    .basic = ${zigbool(auth.basic)},
};

const CANARY_CREDENTIAL = "CANARY-APIKEY-k9x2m7q4p1";
const CANARY_SECRET = "CANARY-SECRET-w3e8r5t2y6";
const CANARY_HEADER = "CANARY-HEADER-z1x4c7v0b3";
const CANARY_VALUE = "CANARY-VALUE-n5m8b2v9c4";

const MASK = "[redacted]";

// The marker a body of bytes carries.
const CONTENT = "CANARY-CONTENT-b7n3v9x1c5";

// The marker a response of bytes carries, read into text and marked
// unreadable, as a transport answering through the fetch seam hands it on.
const RESPONSE = "CANARY-RESPONSE-k2m8q4w6z0";

// A secret that the SDK is never told of, which only its field's name gives away.
const FIELD = "CANARY-FIELD-h4g7j2k9l1";

fn base64_std(text: []const u8) []const u8 {
    const enc = std.base64.standard.Encoder;
    const buf = h.A().alloc(u8, enc.calcSize(text.len)) catch return "";
    return enc.encode(buf, text);
}

// Every form a canary can travel in.
fn forms() [][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var canaries: std.ArrayList([]const u8) = .empty;
    canaries.appendSlice(h.A(), &.{ CANARY_CREDENTIAL, CANARY_SECRET, CANARY_HEADER, CANARY_VALUE }) catch {};
    for (canaryRecords()) |r| canaries.append(h.A(), r.value) catch {};
    for (canaries.items) |v| {
        out.append(h.A(), v) catch {};
        out.append(h.A(), base64_std(v)) catch {};
        out.append(h.A(), h.esc_url(v)) catch {};
    }
    out.append(h.A(), base64_std(fmt("{s}:{s}", .{ CANARY_CREDENTIAL, CANARY_SECRET }))) catch {};
    return out.toOwnedSlice(h.A()) catch &.{};
}

const Record = struct { id: []const u8, value: []const u8 };

var CANARY_RECORDS: ?[]const Record = null;

// Every other credential record holds a canary of its own, which the client
// registers by the record's secret flag, wherever the model moves it.
fn canaryRecords() []const Record {
    if (CANARY_RECORDS) |memo| return memo;
    const filled = credential(h.omap(), true);
    var out: std.ArrayList(Record) = .empty;
    for (sdk.option.OPTION) |*e| {
        if (!e.active or !e.secret or null != sdk.option.lookup(filled, fh.id_home(e.id))) continue;
        var alnum: std.ArrayList(u8) = .empty;
        for (e.id) |c| {
            if (std.ascii.isAlphanumeric(c)) alnum.append(h.A(), c) catch {};
        }
        out.append(h.A(), .{ .id = e.id, .value = fmt("CANARY-RECORD{d}-{s}-q7w3e1", .{ out.items.len, alnum.items }) }) catch {};
    }
    CANARY_RECORDS = out.items;
    return out.items;
}

const Surface = struct { name: []const u8, text: []const u8 };

const Sinks = struct {
    items: std.ArrayList(Surface) = .empty,

    fn push(self: *Sinks, name: []const u8, text: []const u8) void {
        self.items.append(h.A(), .{ .name = name, .text = text }) catch {};
    }

    // A record's JSON, and its stringified form.
    fn value(self: *Sinks, name: []const u8, v: Value) void {
        self.push(fmt("{s}:json", .{name}), h.jsonify_compact(v));
        self.push(fmt("{s}:string", .{name}), h.stringify(v));
    }

    fn err(self: *Sinks, name: []const u8, e: *sdk.h.SdkError) void {
        self.push(fmt("{s}:msg", .{name}), e.msg);
        self.push(fmt("{s}:format", .{name}), fmt("{f}", .{e.*}));
        self.push(fmt("{s}:json", .{name}), e.to_json());
        self.push(fmt("{s}:spec", .{name}), h.jsonify_compact(e.spec));
        self.push(fmt("{s}:result", .{name}), h.jsonify_compact(e.result));
    }

    fn ctx(self: *Sinks, name: []const u8, c: *sdk.Context) void {
        self.push(fmt("{s}:json", .{name}), c.to_json());
        self.push(fmt("{s}:format", .{name}), fmt("{f}", .{c.*}));
    }
};

// A sink callback (logger, audit sink, telemetry exporter, debug sink, cost sink)
// that records each record's forms under its name.
const Capture = struct {
    sinks: *Sinks,
    name: []const u8,

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Capture = @ptrCast(@alignCast(p));
        self.sinks.value(self.name, arg);
        return vnull();
    }

    fn make(sinks: *Sinks, name: []const u8) Value {
        const s = h.A().create(Capture) catch unreachable;
        s.* = .{ .sinks = sinks, .name = name };
        return h.callable(@ptrCast(s), call);
    }
};

// Captures the serialised context from inside the pipeline: what a hook
// author would hand to a logger.
const CaptureFeature = struct {
    name: []const u8 = "capture",
    sinks: *Sinks,

    fn make(sinks: *Sinks) sdk.Feature {
        const self = h.A().create(CaptureFeature) catch unreachable;
        self.* = .{ .sinks = sinks };
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }
    fn self_of(p: *anyopaque) *CaptureFeature {
        return @ptrCast(@alignCast(p));
    }
    fn vname(p: *anyopaque) []const u8 {
        return self_of(p).name;
    }
    fn vactive(_: *anyopaque) bool {
        return true;
    }
    fn vaddopts(_: *anyopaque) Value {
        return vnull();
    }
    fn vinit(_: *anyopaque, _: *sdk.Context, _: Value) void {}
    fn vdispatch(p: *anyopaque, hook: []const u8, c: *sdk.Context) void {
        const self = self_of(p);
        if (std.mem.eql(u8, hook, "PreRequest") or
            std.mem.eql(u8, hook, "PreResponse") or
            std.mem.eql(u8, hook, "PreUnexpected"))
        {
            self.sinks.ctx(fmt("ctx@{s}", .{hook}), c);
        }
    }
    const vtable = sdk.Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};

// A feature that fails the operation from inside the pipeline, quoting the
// request it saw. A zig hook has no error return, so it fails the result:
// an error make_error receives from a hook, not from the pipeline. For the
// same reason there is no variant failing in PreUnexpected: make_error has
// built and cleaned the error it returns before that hook runs.
const ThrowFeature = struct {
    var instance: u8 = 0;

    fn make() sdk.Feature {
        return .{ .ptr = @ptrCast(&instance), .vtable = &vtable };
    }
    fn vname(_: *anyopaque) []const u8 {
        return "throwhook";
    }
    fn vactive(_: *anyopaque) bool {
        return true;
    }
    fn vaddopts(_: *anyopaque) Value {
        return vnull();
    }
    fn vinit(_: *anyopaque, _: *sdk.Context, _: Value) void {}
    fn vdispatch(_: *anyopaque, hook: []const u8, c: *sdk.Context) void {
        if (!std.mem.eql(u8, hook, "PreResponse")) return;
        const res = c.result orelse return;
        const spec: Value = if (c.spec) |sp| sp.to_value() else vnull();
        res.err = c.make_error("hook", fmt("hook saw {s}", .{h.jsonify_compact(spec)}));
    }
    const vtable = sdk.Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};

// A stream that succeeds, so the pipeline's terminal step never runs. A zig
// stream producer has no error channel; a stream fails only at a step.
const StreamOkFeature = struct {
    var instance: u8 = 0;

    fn make() sdk.Feature {
        return .{ .ptr = @ptrCast(&instance), .vtable = &vtable };
    }
    fn vname(_: *anyopaque) []const u8 {
        return "streamok";
    }
    fn vactive(_: *anyopaque) bool {
        return true;
    }
    fn vaddopts(_: *anyopaque) Value {
        return vnull();
    }
    fn vinit(_: *anyopaque, _: *sdk.Context, _: Value) void {}
    fn items(p: *anyopaque) []Value {
        const res: *sdk.SdkResult = @ptrCast(@alignCast(p));
        return switch (res.resdata) {
            .array => |l| l.data.items,
            .null => &.{},
            else => blk: {
                const one = h.A().alloc(Value, 1) catch break :blk &.{};
                one[0] = res.resdata;
                break :blk one;
            },
        };
    }
    fn vdispatch(_: *anyopaque, hook: []const u8, c: *sdk.Context) void {
        if (!std.mem.eql(u8, hook, "PreDone")) return;
        const res = c.result orelse return;
        res.stream = .{ .ctx = @ptrCast(res), .call = items };
    }
    const vtable = sdk.Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};

// A feature that refuses the operation with the SDK's own error, as rbac
// does, whose code quotes a registered value; it records the error
// PreUnexpected hands a hook.
const DenyFeature = struct {
    sinks: *Sinks,

    fn make(sinks: *Sinks) sdk.Feature {
        const self = h.A().create(DenyFeature) catch unreachable;
        self.* = .{ .sinks = sinks };
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }
    fn self_of(p: *anyopaque) *DenyFeature {
        return @ptrCast(@alignCast(p));
    }
    fn vname(_: *anyopaque) []const u8 {
        return "denyhook";
    }
    fn vactive(_: *anyopaque) bool {
        return true;
    }
    fn vaddopts(_: *anyopaque) Value {
        return vnull();
    }
    fn vinit(_: *anyopaque, _: *sdk.Context, _: Value) void {}
    fn vdispatch(p: *anyopaque, hook: []const u8, c: *sdk.Context) void {
        if (std.mem.eql(u8, hook, "PrePoint")) {
            const e = c.make_error(fmt("denied:{s}", .{CANARY_VALUE}), "denied");
            c.out_set("point", sdk.OutVal{ .err = e });
        } else if (std.mem.eql(u8, hook, "PreUnexpected")) {
            if (c.ctrl.err) |e| self_of(p).sinks.err("error", e);
        }
    }
    const vtable = sdk.Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};

// ---- scenarios: what the transport answers ------------------------------

// The bytes scenarios answer with a body of bytes at their status, and the
// last one with what \`HANDED\` holds.
const Scenario = enum { ok, notfound, server, transport, notjson, bytes200, bytes404, bytes500, handed };

var HANDED: Value = .{ .null = {} };

fn response(status: i64, data: Value, headers: Value) Value {
    const hh = h.omap();
    h.setp(hh, "content-type", h.vstr("application/json"));
    if (headers == .object) {
        var it = headers.object.iterator();
        while (it.next()) |kv| h.setp(hh, kv.key_ptr.*, kv.value_ptr.*);
    }
    return h.jo(&.{
        .{ "status", h.vnum(status) },
        .{ "statusText", h.vstr(if (status < 400) "OK" else "ERR") },
        .{ "headers", hh },
        .{ "json", h.json_thunk(data) },
        .{ "body", h.vstr(h.jsonify_compact(data)) },
    });
}

// A response under the type it declares, as a transport hands one on: read
// into text, and marked where it did not read as JSON.
fn textResponse(status: i64, ctype: []const u8, text: []const u8) Value {
    const parsed: ?std.json.Value = std.json.parseFromSliceLeaky(std.json.Value, h.A(), text, .{}) catch null;
    const data = if (parsed) |found| sdk.vs.fromStdJson(h.A(), found) catch vnull() else vnull();
    return h.jo(&.{
        .{ "status", h.vnum(status) },
        .{ "statusText", h.vstr(if (status < 400) "OK" else "ERR") },
        .{ "headers", h.jo(&.{.{ "content-type", h.vstr(ctype) }}) },
        .{ "json", h.json_thunk(data) },
        .{ "body", h.vstr(text) },
        .{ "unreadable", h.vbool(null == parsed) },
    });
}

fn bytesResponse(status: i64, ctype: []const u8) Value {
    return textResponse(status, ctype, RESPONSE);
}

fn notJsonThunk(_: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
    return error.NotJson;
}
var notjson_dummy: u8 = 0;

// The body the transport was last handed: where the bytes are meant to
// arrive, whole.
var sent: Value = .{ .null = {} };

// The system.fetch seam: (url, fetchdef) -> transport-shaped response, or a
// map carrying __err__ for a transport failure.
const Transport = struct {
    scenario: Scenario,

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Transport = @ptrCast(@alignCast(p));
        const url = h.scalar_str(h.get_elem(arg, h.vnum(0), vnull()));
        sent = h.getp(h.get_elem(arg, h.vnum(1), vnull()), "body");
        return switch (self.scenario) {
            .ok => response(
                200,
                h.jo(&.{ .{ "id", h.vstr("i1") }, .{ "name", h.vstr("n1") } }),
                h.jo(&.{.{ "x-session-token", h.vstr("RESP-TOKEN-a1b2c3d4e5") }}),
            ),
            .notfound => response(404, h.jo(&.{.{ "error", h.vstr("no such record") }}), vnull()),
            .server => response(500, h.jo(&.{.{ "error", h.vstr("boom") }}), vnull()),
            .transport => h.jo(&.{.{ "__err__", h.vstr(fmt("socket hang up (URL was: \\"{s}\\")", .{url})) }}),
            .notjson => h.jo(&.{
                .{ "status", h.vnum(200) },
                .{ "statusText", h.vstr("OK") },
                .{ "headers", h.omap() },
                .{ "json", h.callable(@ptrCast(&notjson_dummy), notJsonThunk) },
                .{ "body", h.vstr("<html>") },
            }),
            .bytes200 => bytesResponse(200, "audio/wav"),
            .bytes404 => bytesResponse(404, "audio/wav"),
            .bytes500 => bytesResponse(500, "audio/wav"),
            .handed => HANDED,
        };
    }

    fn make(scenario: Scenario) Value {
        const s = h.A().create(Transport) catch unreachable;
        s.* = .{ .scenario = scenario };
        return h.callable(@ptrCast(s), call);
    }
};

// A signing scheme places no credential in the request: its signature is
// written on the transport's own copy, which no diagnostic reads.
fn signs() bool {
    const client = sdk.SDK.new(fh.at_path(credential(offline(h.omap()), true))).ok;
    const name = h.getpath(&.{ "auth", "scheme" }, fh.at_home(client.options()));
    if (name != .string) return false;
    for (fh.sets()) |set| {
        if (!h.veq(h.getp(set, "name"), name)) continue;
        const members = fh.schemes_of(set);
        for (members) |s| {
            if (!std.mem.eql(u8, fh.kind_of(s), "hmac")) return false;
        }
        return 0 < members.len;
    }
    return false;
}

// Offline, as every generated suite is: test mode resolves a required server
// variable to test-<name>, and the mock transport stays off unless the caller
// set feature.test.active, so the scenario's own transport answers.
fn offline(options: Value) Value {
    if (fh.fh_has_feature("test") and null == sdk.option.lookup(options, "feature.test.active")) {
        sdk.option.place(options, "feature.test.active", h.vbool(false));
    }
    h.setp(options, "test", h.jo(&.{.{ "active", h.vbool(true) }}));
    return options;
}

// These options with the canary credential at the option the client's scheme
// binds it to, and, where \`secret\` is set, the canary secret at its second.
fn credential(options: Value, secret: bool) Value {
    return fh.bound(options, CANARY_CREDENTIAL, if (secret) CANARY_SECRET else null);
}

// The first option the client's set binds.
fn credentialId() ?[]const u8 {
    const ids = fh.set_ids(fh.set_of(h.omap()));
    return if (0 < ids.len) ids[0] else null;
}

// The values a sweep's client registers. Where the client takes no
// credential, nothing else registers the credential canary the scenarios quote.
fn sweepValues() Value {
    if (null != credentialId()) return h.ja(&.{h.vstr(CANARY_VALUE)});
    return h.ja(&.{ h.vstr(CANARY_VALUE), h.vstr(CANARY_CREDENTIAL) });
}

fn makeSdk(scenario: Scenario, sinks: *Sinks, clean_active: bool, extra: ?sdk.Feature) *sdk.SDK {
    return makeSdkWith(scenario, sinks, clean_active, extra, vnull());
}

// Every diagnostic feature this SDK ships, switched on with a capturing sink.
fn diagnostics(sinks: *Sinks) Value {
    const feature = h.omap();
    if (fh.fh_has_feature("log")) h.setp(feature, "log", h.jo(&.{
        .{ "active", h.vbool(true) },
        .{ "logger", Capture.make(sinks, "log") },
    }));
    if (fh.fh_has_feature("debug")) h.setp(feature, "debug", h.jo(&.{
        .{ "active", h.vbool(true) },
        .{ "sink", Capture.make(sinks, "debug") },
        .{ "trace", h.vbool(true) },
    }));
    if (fh.fh_has_feature("audit")) h.setp(feature, "audit", h.jo(&.{
        .{ "active", h.vbool(true) },
        .{ "sink", Capture.make(sinks, "audit") },
    }));
    if (fh.fh_has_feature("telemetry")) h.setp(feature, "telemetry", h.jo(&.{
        .{ "active", h.vbool(true) },
        .{ "exporter", Capture.make(sinks, "telemetry") },
    }));
    if (fh.fh_has_feature("cost")) h.setp(feature, "cost", h.jo(&.{
        .{ "active", h.vbool(true) },
        .{ "sink", Capture.make(sinks, "cost") },
    }));
    if (fh.fh_has_feature("metrics")) h.setp(feature, "metrics", h.jo(&.{.{ "active", h.vbool(true) }}));
    if (fh.fh_has_feature("clienttrack")) h.setp(feature, "clienttrack", h.jo(&.{.{ "active", h.vbool(true) }}));
    return feature;
}

fn makeSdkWith(scenario: Scenario, sinks: *Sinks, clean_active: bool, extra: ?sdk.Feature, auth: Value) *sdk.SDK {
    const feature = diagnostics(sinks);
    const clean = h.jo(&.{.{ "values", sweepValues() }});
    if (!clean_active) h.setp(clean, "active", h.vbool(false));

    const options = offline(h.jo(&.{
        .{ "headers", h.jo(&.{.{ "X-Custom-Token", h.vstr(CANARY_HEADER) }}) },
        .{ "clean", clean },
        .{ "feature", feature },
        .{ "system", h.jo(&.{.{ "fetch", Transport.make(scenario) }}) },
    }));
    if (auth == .object) h.setp(options, "auth", auth);
    const withcred = credential(options, true);
    for (canaryRecords()) |r| sdk.option.place(withcred, fh.id_home(r.id), h.vstr(r.value));

    if (extra) |f| return fh.extended_client(withcred, &.{ CaptureFeature.make(sinks), f }).ok;
    return fh.extended_client(withcred, &.{CaptureFeature.make(sinks)}).ok;
}

// ---- the candidate operations, from the model ---------------------------

const Outcome = struct {
    ok: bool,
    err: ?*sdk.h.SdkError,
    result: Value,
    // The match the entity holds once the operation returns.
    match: Value,
};

const Candidate = *const fn (client: *sdk.SDK, mtch: Value, ctrl: Value) Outcome;
const Streamer = *const fn (client: *sdk.SDK, mtch: Value, callopts: Value) sdk.StreamResult;
${candidates.map(candidateFn).join('')}${candidates.map(streamFn).join('')}
const CandidateDef = struct { name: []const u8, run: Candidate, stream: Streamer, params: []const []const u8 };

// Generated: every CRUD operation of every active entity, with the path
// parameters its points declare.
const CANDIDATES = [_]CandidateDef{${candidates.map((c) => '\n    .{ .name = ' + zigstr(c.name) +
    ', .run = try_' + c.method + '_' + c.op +
    ', .stream = stream_' + c.method + '_' + c.op +
    ', .params = &.{' + c.params.map(zigstr).join(', ') + '} },').join('')}
};

const Target = struct { name: []const u8, run: Candidate, stream: Streamer, mtch: Value };

// The points a candidate's operation has in a client's config.
fn opPoints(client: *sdk.SDK, name: []const u8) []const Value {
    const dot = std.mem.indexOfScalar(u8, name, '.') orelse return &.{};
    const entity = h.getp(h.getp(client.get_root_ctx().config, "entity"), name[0..dot]);
    const points = h.getp(h.getp(h.getp(entity, "op"), name[dot + 1 ..]), "points");
    if (points != .array) return &.{};
    return points.array.data.items;
}

// Generated: the operations that answer a plain call with text or bytes.
const RAW_ANSWERS = [_][]const u8{${skips.raw.map((name) => ' ' + zigstr(name)).join(',')}${0 < skips.raw.length ? ' ' : ''}};

fn answersRaw(name: []const u8) bool {
    for (RAW_ANSWERS) |raw| {
        if (std.mem.eql(u8, raw, name)) return true;
    }
    return false;
}

// The first operation that completes against a plain 200: with no
// arguments, else with every path parameter its points declare filled in.
// With data asked for, the first whose answer the SDK reads.
fn usableOp(data: bool) ?Target {
    for (CANDIDATES) |cand| {
        if (data and answersRaw(cand.name)) continue;
        const filled = h.omap();
        for (cand.params) |p| h.setp(filled, p, h.vstr("p1"));
        for ([_]Value{ h.omap(), filled }) |mtch| {
            const plain = sdk.SDK.new(fh.at_path(credential(offline(h.jo(&.{
                .{ "system", h.jo(&.{.{ "fetch", Transport.make(.ok) }}) },
            })), false))).ok;
            if (cand.run(plain, h.clone(mtch), h.omap()).ok) {
                return .{ .name = cand.name, .run = cand.run, .stream = cand.stream, .mtch = mtch };
            }
        }
    }
    return null;
}

const NOTHING_TO_SWEEP = "SKIP: no operation of this SDK completes against a plain 200; nothing to sweep\\n";

// Generated: why no body of bytes is swept, "" where a write sends one, and
// why no answer is.
const NO_BODY = ${zigstr(skips.body)};
const NO_ANSWER = ${zigstr(skips.answer)};

// Skips a sweep of a body of bytes, where no write sends one.
fn skipBody() anyerror!void {
    if (0 == NO_BODY.len) {
        std.debug.print("a write of this SDK sends a binary body, and no accessor reaches it\\n", .{});
        return error.TestUnexpectedResult;
    }
    std.debug.print("SKIP: {s}\\n", .{NO_BODY});
    return error.SkipZigTest;
}

const NO_LINK = "SKIP: no answer of this SDK hands out a link to a file; nothing to sweep\\n";

const PointTarget = struct { target: Target, point: Value };

// The first operation with a point that is wanted, with every path parameter
// of that point filled in, and that point.
fn pointOp(wanted: *const fn (Value, []const u8) bool) ?PointTarget {
    const plain = sdk.SDK.new(fh.at_path(credential(offline(h.omap()), false))).ok;
    for (CANDIDATES) |cand| {
        for (opPoints(plain, cand.name)) |point| {
            if (!wanted(point, cand.name)) continue;
            const mtch = h.omap();
            const params = h.getp(h.getp(point, "args"), "params");
            if (params == .array) {
                for (params.array.data.items) |p| {
                    if (h.get_str(p, "name")) |pname| h.setp(mtch, pname, h.vstr("p1"));
                }
            }
            const exist = h.getp(h.getp(point, "select"), "exist");
            if (exist == .array) {
                for (exist.array.data.items) |f| {
                    if (f == .string and h.is_noval(h.getp(mtch, f.string))) h.setp(mtch, f.string, h.vstr("p1"));
                }
            }
            const action = h.getp(h.getp(point, "select"), "$action");
            if (!h.is_noval(action)) h.setp(mtch, "$action", action);
            return .{
                .target = .{ .name = cand.name, .run = cand.run, .stream = cand.stream, .mtch = mtch },
                .point = point,
            };
        }
    }
    return null;
}

// A write that sends a raw body the model marks binary.
fn sendsBytes(point: Value, name: []const u8) bool {
    const written = for ([_][]const u8{ ".create", ".patch", ".update" }) |suffix| {
        if (std.mem.endsWith(u8, name, suffix)) break true;
    } else false;
    const body = h.getp(point, "body");
    const kind = h.get_str(body, "kind") orelse return false;
    return written and std.mem.eql(u8, kind, "raw") and (h.get_bool(body, "binary") orelse false);
}

// One whose answer hands out a link to a file.
fn handsLink(point: Value, _: []const u8) bool {
    return h.getp(point, "links") == .array;
}

fn drive(client: *sdk.SDK, target: Target, ctrl: Value, sinks: *Sinks) ?*sdk.h.SdkError {
    return driveWith(client, target, ctrl, sinks, vnull());
}

// The same call with a raw body beside the match, when one is given.
fn driveWith(client: *sdk.SDK, target: Target, ctrl: Value, sinks: *Sinks, body: Value) ?*sdk.h.SdkError {
    // A caller may keep the record it passed rather than read ctrl.explain.
    const held = h.getp(ctrl, "explain");
    const args = h.clone(target.mtch);
    if (body != .null) h.setp(args, "$body", body);
    const out = target.run(client, args, ctrl);
    if (out.err) |e| sinks.err("error", e);
    if (out.ok) sinks.value("result", out.result);
    // Raw, as a caller copying the match into another query reads it.
    sinks.value("match", out.match);
    const explain = h.getp(ctrl, "explain");
    if (explain == .object) sinks.value("explain", explain);
    if (held == .object and (explain != .object or held.object != explain.object)) {
        sinks.value("explain:held", held);
    }
    return out.err;
}

fn leaks(text: []const u8) [][]const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    for (forms()) |f| {
        if (std.mem.indexOf(u8, text, f) != null) found.append(h.A(), f) catch {};
    }
    return found.toOwnedSlice(h.A()) catch &.{};
}

// The forms bytes travel in once copied: the text, and with the whitespace
// of a pretty print dropped, a list of byte values, hex, base64.
fn contentLeaks(text: []const u8, marker: []const u8) [][]const u8 {
    var flat: std.ArrayList(u8) = .empty;
    for (text) |c| {
        if (!std.ascii.isWhitespace(c)) flat.append(h.A(), c) catch {};
    }
    var values: std.ArrayList(u8) = .empty;
    var hex: std.ArrayList(u8) = .empty;
    for (marker, 0..) |c, i| {
        if (0 < i) values.append(h.A(), ',') catch {};
        values.appendSlice(h.A(), fmt("{d}", .{c})) catch {};
        hex.appendSlice(h.A(), fmt("{x:0>2}", .{c})) catch {};
    }
    var found: std.ArrayList([]const u8) = .empty;
    if (std.mem.indexOf(u8, text, marker) != null) found.append(h.A(), "text") catch {};
    if (std.mem.indexOf(u8, flat.items, values.items) != null) found.append(h.A(), "byte values") catch {};
    if (std.ascii.indexOfIgnoreCase(flat.items, hex.items) != null) found.append(h.A(), "hex") catch {};
    if (std.mem.indexOf(u8, flat.items, base64_std(marker)) != null) found.append(h.A(), "base64") catch {};
    return found.toOwnedSlice(h.A()) catch &.{};
}

// Header maps keep the caller's spelling; the assertion should not care.
fn header(map: Value, name: []const u8) ?[]const u8 {
    if (map != .object) return null;
    var it = map.object.iterator();
    while (it.next()) |kv| {
        if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name)) {
            return switch (kv.value_ptr.*) {
                .string => |s| s,
                else => null,
            };
        }
    }
    return null;
}

const Variant = enum { throw, explain, nothrow };

fn ctrlFor(v: Variant) Value {
    return switch (v) {
        .throw => h.omap(),
        .explain => h.jo(&.{.{ "explain", h.omap() }}),
        .nothrow => h.jo(&.{ .{ "throw", h.vbool(false) }, .{ "explain", h.omap() } }),
    };
}

// ---- a capability URL: the Location of a redirect to another origin -----

// Another origin's presigned address, with a marker in its path and in a
// query value.
const CAP_HOST = "files.example.net";
const CAP_PATH = "CANARY-CAPPATH-r6t1y8u3i5";
const CAP_SIG = "CANARY-CAPSIG-o2p7a4s9d3";
const CAPABILITY = "https://" ++ CAP_HOST ++ "/" ++ CAP_PATH ++ "/object.bin?sig=" ++ CAP_SIG ++
    "&x0=host&x1=3600&x2=application%2Fx-canary-plain&x3=attachment%3B%20filename%3Dplain.bin";

// What a signed URL states beside its signature, which no mask may hide.
const PLAIN = [_][]const u8{ "host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin" };

fn capabilityLeaks(text: []const u8) [][]const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ CAP_PATH, CAP_SIG }) |v| {
        for ([_][]const u8{ v, base64_std(v), h.esc_url(v) }) |f| {
            if (std.mem.indexOf(u8, text, f) != null) found.append(h.A(), f) catch {};
        }
    }
    return found.toOwnedSlice(h.A()) catch &.{};
}

// How many of the texts a client masks are ones that the capability URL holds.
fn capabilityKept(client: *sdk.SDK) usize {
    const values = h.getp(client.get_root_ctx().cleancfg, "values");
    if (values != .array) return 0;
    var kept: usize = 0;
    for (values.array.data.items) |value| {
        const text = if (value == .string) value.string else continue;
        var holds = null != std.mem.indexOf(u8, CAPABILITY, text);
        for (PLAIN) |word| holds = holds or null != std.mem.indexOf(u8, word, text);
        if (holds) kept += 1;
    }
    return kept;
}

// Asks each call, once it has its answer, whether it hides the plain words.
const PlainFeature = struct {
    seen: usize = 0,
    hid: usize = 0,

    fn feature(self: *PlainFeature) sdk.Feature {
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }
    fn vname(_: *anyopaque) []const u8 {
        return "plain";
    }
    fn vactive(_: *anyopaque) bool {
        return true;
    }
    fn vaddopts(_: *anyopaque) Value {
        return vnull();
    }
    fn vinit(_: *anyopaque, _: *sdk.Context, _: Value) void {}
    fn vdispatch(p: *anyopaque, hook: []const u8, c: *sdk.Context) void {
        if (!std.mem.eql(u8, hook, "PreResponse")) return;
        const self: *PlainFeature = @ptrCast(@alignCast(p));
        const words = std.mem.join(h.A(), " ", &PLAIN) catch "";
        const shown = sdk.utilmod.clean_str_util(c, words);
        self.seen += 1;
        if (std.mem.eql(u8, words, shown)) return;
        self.hid += 1;
        std.debug.print("clean: a call hides plain words: {s}\\n", .{shown});
    }
    const vtable = sdk.Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};

const Moved = struct { err: ?*sdk.h.SdkError, result: Value, match: Value };

const TransferDef = struct {
    name: []const u8,
    read: bool,
    media: []const u8,
    run: *const fn (client: *sdk.SDK, ctrl: Value) Moved,
};
${transfers.map(transferFn).join('')}
// Generated: every slot's read and write, each made through the entity's own
// handle with the slot's path parameters set on the entity.
const TRANSFERS = [_]TransferDef{${transfers.map((t, i) => '\n    .{ .name = ' + zigstr(t.name) +
    ', .read = ' + zigbool('read' === t.way) + ', .media = ' + zigstr(t.media || 'application/octet-stream') +
    ', .run = transfer_' + i + ' },').join('')}${0 < transfers.length ? '\n' : ''}};

const NO_SLOT = "SKIP: no slot of this SDK moves bytes; nothing to sweep\\n";

// What the other origin answers once the redirect is followed.
const Far = enum { ok, denied, transport };

// Every URL the scripted fetch was asked for.
var hops: std.ArrayList([]const u8) = .empty;

const Chunks = struct {
    data: []const u8,
    done: bool = false,

    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Chunks = @ptrCast(@alignCast(p));
        if (self.done) return h.vstr("");
        self.done = true;
        return h.vstr(self.data);
    }
};

// An answer from that origin, as a transport hands one on: it says where it
// came from.
fn farAnswer(status: i64, ctype: []const u8, url: []const u8, data: Value) Value {
    return h.jo(&.{
        .{ "status", h.vnum(status) },
        .{ "statusText", h.vstr(if (status < 400) "OK" else "ERR") },
        .{ "headers", h.jo(&.{ .{ "content-type", h.vstr(ctype) }, .{ "content-location", h.vstr(url) } }) },
        .{ "json", h.json_thunk(data) },
        .{ "url", h.vstr(url) },
    });
}

// The fetch seam, scripted: the API redirects every transfer to the
// capability URL, and that origin answers as far says. The SDK's own hop rule
// decides whether the redirect is followed.
const CapTransport = struct {
    far: Far,
    def: TransferDef,

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *CapTransport = @ptrCast(@alignCast(p));
        const url = h.scalar_str(h.get_elem(arg, h.vnum(0), vnull()));
        const fetchdef = h.get_elem(arg, h.vnum(1), vnull());
        hops.append(h.A(), url) catch {};
        if (!std.mem.startsWith(u8, url, "https://" ++ CAP_HOST ++ "/")) {
            const get = std.ascii.eqlIgnoreCase(h.get_str(fetchdef, "method") orelse "GET", "GET");
            return h.jo(&.{
                .{ "status", h.vnum(if (get) 302 else 307) },
                .{ "statusText", h.vstr("Found") },
                .{ "headers", h.jo(&.{.{ "location", h.vstr(CAPABILITY) }}) },
                .{ "json", h.json_thunk(vnull()) },
                .{ "body", h.vstr("") },
            });
        }
        switch (self.far) {
            .ok => {
                if (self.def.read) {
                    const out = farAnswer(200, self.def.media, url, vnull());
                    const c = h.A().create(Chunks) catch unreachable;
                    c.* = .{ .data = CONTENT };
                    h.setp(out, "stream", h.callable(@ptrCast(c), Chunks.call));
                    return out;
                }
                const out = farAnswer(200, "application/json", url, h.jo(&.{.{ "id", h.vstr("p1") }}));
                h.setp(out, "body", h.vstr("{\\"id\\":\\"p1\\"}"));
                return out;
            },
            .denied => {
                const out = farAnswer(403, "application/json", url, h.jo(&.{
                    .{ "error", h.vstr("signature expired") },
                    .{ "url", h.vstr(url) },
                }));
                // Written unescaped: the URL stands in the body exactly as it is.
                h.setp(out, "body", h.vstr(fmt("{{\\"error\\":\\"signature expired\\",\\"url\\":\\"{s}\\"}}", .{url})));
                return out;
            },
            .transport => return h.jo(&.{.{ "__err__", h.vstr(fmt("fetch failed (URL was: \\"{s}\\")", .{url})) }}),
        }
    }

    fn make(far: Far, def: TransferDef) Value {
        const s = h.A().create(CapTransport) catch unreachable;
        s.* = .{ .far = far, .def = def };
        return h.callable(@ptrCast(s), call);
    }
};

// A live client: no test feature, the fetch seam scripted, a plain base. The
// other origin is one a write may follow to where listed.
fn capabilitySdk(sinks: *Sinks, listed: bool, clean_active: bool, fetch: Value, extra: ?sdk.Feature) *sdk.SDK {
    const feature = diagnostics(sinks);
    h.setp(feature, "binary", h.jo(&.{
        .{ "active", h.vbool(false) },
        .{ "hosts", if (listed) h.ja(&.{h.vstr(CAP_HOST)}) else h.olist() },
    }));
    const clean = h.jo(&.{.{ "values", sweepValues() }});
    if (!clean_active) h.setp(clean, "active", h.vbool(false));
    const options = credential(offline(h.jo(&.{
        .{ "base", h.vstr("https://api.example.test") },
        .{ "clean", clean },
        .{ "feature", feature },
        .{ "system", h.jo(&.{.{ "fetch", fetch }}) },
    })), true);
    if (extra) |f| return fh.extended_client(options, &.{ CaptureFeature.make(sinks), f }).ok;
    return fh.extended_client(options, &.{CaptureFeature.make(sinks)}).ok;
}

fn transfer(client: *sdk.SDK, def: TransferDef, ctrl: Value, sinks: *Sinks) ?*sdk.h.SdkError {
    const held = h.getp(ctrl, "explain");
    const out = def.run(client, ctrl);
    if (out.err) |e| sinks.err("error", e);
    if (out.result != .null) sinks.value("result", out.result);
    sinks.value("match", out.match);
    const explain = h.getp(ctrl, "explain");
    if (explain == .object) sinks.value("explain", explain);
    if (held == .object and (explain != .object or held.object != explain.object)) {
        sinks.value("explain:held", held);
    }
    sinks.value("sdk:options", client.options());
    sinks.ctx("sdk:root", client.get_root_ctx());
    return out.err;
}

test "clean: no credential leaves the SDK in any form" {
    const target = usableOp(false) orelse {
        std.debug.print(NOTHING_TO_SWEEP, .{});
        return error.SkipZigTest;
    };

    var sinks = Sinks{};
    var notfound: ?*sdk.h.SdkError = null;
    var explained: Value = vnull();

    for ([_]Scenario{ .ok, .notfound, .server, .transport, .notjson }) |scenario| {
        for ([_]Variant{ .throw, .explain, .nothrow }) |variant| {
            const client = makeSdk(scenario, &sinks, true, null);
            const ctrl = ctrlFor(variant);
            const err = drive(client, target, ctrl, &sinks);
            if (scenario == .notfound and variant == .throw) notfound = err;
            if (scenario == .ok and variant == .explain) explained = h.getp(ctrl, "explain");
        }
    }

    // A name given at run time replaces the declared one: the match leaves
    // out whichever name prepare_auth placed. A set of several schemes takes
    // no name.
    if (fh.schemes_of(fh.set_of(h.omap())).len < 2) {
        _ = drive(
            makeSdkWith(.ok, &sinks, true, null, h.jo(&.{.{ "name", h.vstr("zzcred") }})),
            target,
            h.omap(),
            &sinks,
        );
    }

    // A credential mistyped as a map is rejected by validation, whose message
    // quotes the value it rejected.
    if (credentialId()) |id| {
        const mistyped = offline(h.jo(&.{.{ "clean", h.jo(&.{.{ "values", h.ja(&.{h.vstr(CANARY_VALUE)}) }}) }}));
        sdk.option.place(mistyped, fh.id_home(id), h.jo(&.{.{ "value", h.vstr(CANARY_CREDENTIAL) }}));
        switch (sdk.SDK.new(fh.at_path(mistyped))) {
            .ok => try testing.expect(false),
            .err => |e| sinks.push("rejected", e.msg),
        }
    }

    // An error a feature hook raises, quoting the request, with explain on.
    const hooked = makeSdk(.ok, &sinks, true, ThrowFeature.make());
    const hookerr = drive(hooked, target, h.jo(&.{.{ "explain", h.omap() }}), &sinks);
    try testing.expect(hookerr != null);

    // The explain record a stream call is passed is cleaned however the
    // stream ends: from a feature's producer, materialised by done, or
    // failed, when the error it returns is swept as well.
    for (
        [_]?sdk.Feature{ StreamOkFeature.make(), null, null },
        [_]Scenario{ .ok, .ok, .notfound },
        [_][]const u8{ "stream-ok", "stream-plain", "stream-fail" },
    ) |extra, scenario, name| {
        const explain = h.omap();
        const callopts = h.jo(&.{.{ "ctrl", h.jo(&.{.{ "explain", explain }}) }});
        switch (target.stream(makeSdk(scenario, &sinks, true, extra), h.clone(target.mtch), callopts)) {
            .ok => try testing.expect(scenario == .ok),
            .err => |e| {
                try testing.expect(scenario != .ok);
                sinks.err(fmt("{s}:error", .{name}), e);
            },
        }
        try testing.expect(0 < explain.object.count());
        sinks.value(fmt("{s}:explain", .{name}), explain);
    }

    // A feature's own error keeps its code, which is cleaned like the
    // message: returned, and handed to a hook.
    const denied = drive(makeSdk(.ok, &sinks, true, DenyFeature.make(&sinks)), target, h.omap(), &sinks);
    try testing.expect(denied != null);

    // A client given no clean block at all masks by the schema defaults.
    const bare = sdk.SDK.new(fh.at_path(credential(offline(h.jo(&.{
        .{ "headers", h.jo(&.{.{ "X-Custom-Token", h.vstr(CANARY_HEADER) }}) },
        .{ "system", h.jo(&.{.{ "fetch", Transport.make(.notfound) }}) },
    })), true))).ok;
    const barerr = drive(bare, target, h.omap(), &sinks);
    try testing.expect(barerr != null);

    // The raw path returns its failure rather than an error.
    const direct = makeSdk(.transport, &sinks, true, null).direct(h.jo(&.{.{ "path", h.vstr("raw") }}));
    try testing.expect(h.getp(direct, "ok") == .bool and !h.getp(direct, "ok").bool);
    sinks.value("direct", direct);

    // The clean registry holds every credential in plain form, and is no option.
    const held = fh.at_home(sdk.SDK.new(fh.at_path(credential(offline(h.jo(&.{
        .{ "system", h.jo(&.{.{ "fetch", Transport.make(.ok) }}) },
    })), false))).ok.options());
    const heldjson = h.jsonify_compact(held);
    const heldcred = if (credentialId()) |id| sdk.option.walk(held, fh.id_home(id)) else vnull();
    try testing.expectEqualStrings(
        if (null != credentialId()) CANARY_CREDENTIAL else "",
        if (heldcred == .string) heldcred.string else "",
    );
    const heldat = std.mem.indexOf(u8, heldjson, CANARY_CREDENTIAL) orelse heldjson.len;
    const heldrest = fmt("{s}{s}", .{ heldjson[0..heldat], heldjson[@min(heldjson.len, heldat + CANARY_CREDENTIAL.len)..] });
    if (0 < leaks(heldrest).len) std.debug.print("clean: options() carries {s}\\n", .{heldjson});
    try testing.expect(0 == leaks(heldrest).len);

    var leaked: usize = 0;
    for (sinks.items.items) |s| {
        const found = leaks(s.text);
        if (0 < found.len) {
            leaked += 1;
            std.debug.print("clean: credential leaked through {s}: {s}\\n", .{ s.name, found[0] });
        }
    }

    std.debug.print("clean: swept {d} surface(s), {d} leak(s)\\n", .{ sinks.items.items.len, leaked });
    var paths: std.ArrayList([]const u8) = .empty;
    for (canaryRecords()) |r| paths.append(h.A(), fh.path_of(r.id)) catch {};
    std.debug.print("clean: {d} other credential record(s) carried a canary{s}{s}\\n", .{
        paths.items.len,
        if (0 < paths.items.len) ": " else "",
        std.mem.join(h.A(), ", ", paths.items) catch "",
    });

    try testing.expect(0 < sinks.items.items.len);
    try testing.expect(leaked == 0);

    // The positive half: the slot the credential travelled in is masked, and
    // an unregistered token in a response header is masked by name.
    const nf = notfound orelse {
        std.debug.print("clean: the 404 scenario must fail\\n", .{});
        try testing.expect(false);
        return;
    };
    try testing.expect(h.to_int(h.getp(nf.result, "status")) == 404);
    const spec = nf.spec;
    if (!AUTH.suppressed and !signs()) {
        if (std.mem.eql(u8, AUTH.where, "query")) {
            try testing.expect(std.mem.eql(u8, header(h.getp(spec, "query"), AUTH.name) orelse "", MASK));
        } else if (std.mem.eql(u8, AUTH.where, "cookie")) {
            const cookie = header(h.getp(spec, "headers"), "cookie") orelse "";
            try testing.expect(std.mem.indexOf(u8, cookie, MASK) != null);
        } else {
            const cred = header(h.getp(spec, "headers"), AUTH.name) orelse "";
            try testing.expect(std.mem.endsWith(u8, cred, MASK));
        }
    }
    try testing.expect(std.mem.eql(u8, header(h.getp(spec, "headers"), "x-custom-token") orelse "", MASK));
    try testing.expectEqualStrings("denied:" ++ MASK, denied.?.code);
    try testing.expectEqualStrings(MASK, header(h.getp(barerr.?.spec, "headers"), "x-custom-token") orelse "");

    try testing.expect(h.getp(explained, "result") == .object);
    try testing.expect(std.mem.eql(u8, header(h.getp(h.getp(explained, "result"), "headers"), "x-session-token") orelse "", MASK));
}

test "clean: the sweep can see a leak: clean switched off shows the credential" {
    const target = usableOp(false) orelse {
        std.debug.print(NOTHING_TO_SWEEP, .{});
        return error.SkipZigTest;
    };

    var sinks = Sinks{};
    const client = makeSdk(.notfound, &sinks, false, null);
    const err = drive(client, target, h.omap(), &sinks);
    try testing.expect(err != null);

    var seen: usize = 0;
    for (sinks.items.items) |s| {
        if (0 < leaks(s.text).len) seen += 1;
    }
    try testing.expect(0 < seen);

    if (!AUTH.suppressed and !signs()) {
        const text = h.jsonify_compact(err.?.spec);
        const basic = base64_std(fmt("{s}:{s}", .{ CANARY_CREDENTIAL, CANARY_SECRET }));
        // Of two schemes that share a name, only the later one's value goes out.
        var given = false;
        for ([_][]const u8{ CANARY_CREDENTIAL, CANARY_SECRET, basic }) |v| {
            if (std.mem.indexOf(u8, text, v) != null) given = true;
        }
        for (canaryRecords()) |r| {
            if (std.mem.indexOf(u8, text, r.value) != null) given = true;
        }
        try testing.expect(given);
    }

    // Explaining a failure must not cost it its error.
    var quiet = Sinks{};
    const explained = drive(
        makeSdk(.notfound, &quiet, false, null),
        target,
        h.jo(&.{.{ "explain", h.omap() }}),
        &quiet,
    );
    try testing.expect(explained != null);
    try testing.expectEqualStrings(err.?.msg, explained.?.msg);
}

test "clean: a registered value used as a property name is masked, collisions kept" {
    const client = sdk.SDK.new(fh.at_path(offline(h.jo(&.{
        .{ "clean", h.jo(&.{.{ "values", h.ja(&.{ h.vstr("ZZVAL-abc123"), h.vstr("ZZVAL-xyz789") }) }}) },
    })))).ok;
    const out = sdk.utilmod.clean_util(client.get_root_ctx(), h.jo(&.{
        .{ "ZZVAL-abc123", h.vnum(1) },
        .{ "ZZVAL-xyz789", h.vnum(2) },
        .{ "plain", h.vnum(3) },
    }));
    try testing.expect(out == .object);
    var keys: std.ArrayList([]const u8) = .empty;
    var it = out.object.iterator();
    while (it.next()) |kv| keys.append(h.A(), kv.key_ptr.*) catch {};
    try testing.expectEqual(@as(usize, 3), keys.items.len);
    try testing.expectEqualStrings(MASK, keys.items[0]);
    try testing.expectEqualStrings(MASK ++ "#1", keys.items[1]);
    try testing.expectEqualStrings("plain", keys.items[2]);
}

// In test mode, where a required option is not asked for.
test "clean: the generated config's own clean block is honoured" {
    const utility = sdk.test_sdk(vnull(), vnull()).get_utility();
    const config = h.jo(&.{.{ "options", fh.at_path(h.jo(&.{.{ "clean", h.jo(&.{
        .{ "keys", h.ja(&.{h.vstr("zzsens")}) },
        .{ "values", h.ja(&.{h.vstr("CONFIG-SEEDED-1")}) },
    }) }})) }});
    const ctx = utility.make_context(sdk.CtxSpec{
        .utility = utility,
        .options = fh.at_path(h.jo(&.{
            .{ "clean", h.jo(&.{.{ "values", h.ja(&.{h.vstr("CALLER-SEEDED-2")}) }}) },
            .{ "test", h.jo(&.{.{ "active", h.vbool(true) }}) },
        })),
        .config = config,
    }, null);
    ctx.options = try utility.make_options(ctx);
    try testing.expectEqualStrings(
        "a " ++ MASK ++ " b " ++ MASK,
        sdk.utilmod.clean_str_util(ctx, "a CONFIG-SEEDED-1 b CALLER-SEEDED-2"),
    );
    const out = sdk.utilmod.clean_util(ctx, h.jo(&.{ .{ "my_zzsens", h.vstr("x") }, .{ "other", h.vstr("y") } }));
    try testing.expectEqualStrings(MASK, h.get_str(out, "my_zzsens") orelse "");
    try testing.expectEqualStrings("y", h.get_str(out, "other") orelse "");
    const cfgclean = h.getp(fh.at_home(h.getp(config, "options")), "clean");
    try testing.expectEqualStrings("[\\"zzsens\\"]", h.jsonify_compact(h.getp(cfgclean, "keys")));
    try testing.expectEqualStrings("[\\"CONFIG-SEEDED-1\\"]", h.jsonify_compact(h.getp(cfgclean, "values")));
}

test "clean: a clean setting registers nothing, wherever the model places it" {
    const utility = sdk.test_sdk(vnull(), vnull()).get_utility();
    const ctx = utility.make_context(sdk.CtxSpec{
        .utility = utility,
        .options = fh.at_path(h.jo(&.{.{ "clean", h.jo(&.{.{ "keys", h.ja(&.{ h.vstr("key"), h.vstr("pass") }) }}) }})),
        .config = h.jo(&.{.{ "options", h.omap() }}),
    }, null);
    ctx.options = try utility.make_options(ctx);
    try testing.expectEqualStrings("a key,pass b", sdk.utilmod.clean_str_util(ctx, "a key,pass b"));
    const out = sdk.utilmod.clean_util(ctx, h.jo(&.{.{ "pass", h.vstr("v") }}));
    try testing.expectEqualStrings(MASK, h.get_str(out, "pass") orelse "");
}

// A feature's name is not a field name: a feature called secrets does not
// make its settings secret, though a sensitive field inside it still is.
// Seeded records keyed by entity name and id are not read at all, and nor
// are rbac's rules, keyed by entity and operation names.
test "clean: a feature's name is read as a name" {
    const client = sdk.SDK.new(fh.at_path(credential(offline(h.jo(&.{
        .{ "feature", h.jo(&.{
            .{ "secrets", h.jo(&.{
                .{ "active", h.vbool(false) },
                .{ "providers", h.ja(&.{h.jo(&.{
                    .{ "name", h.vstr("ZZNAME-feat123") },
                    .{ "token", h.vstr("ZZTOKEN-feat456") },
                })}) },
            }) },
            .{ "rbac", h.jo(&.{
                .{ "active", h.vbool(false) },
                .{ "rules", h.jo(&.{.{ "zztoken.load", h.vstr("PLAINRULE-k7j5h3g1") }}) },
            }) },
            .{ "test", h.jo(&.{
                .{ "active", h.vbool(false) },
                .{ "entity", h.jo(&.{.{ "zztoken", h.jo(&.{.{ "ZZTOKEN01", h.jo(&.{
                    .{ "note", h.vstr("PLAINRECORD-t5r3e1w9") },
                }) }}) }}) },
            }) },
        }) },
    })), false))).ok;
    const ctx = client.get_root_ctx();
    try testing.expectEqualStrings(
        "ZZNAME-feat123 " ++ MASK,
        sdk.utilmod.clean_str_util(ctx, "ZZNAME-feat123 ZZTOKEN-feat456"),
    );
    try testing.expectEqualStrings(
        "record PLAINRECORD-t5r3e1w9",
        sdk.utilmod.clean_str_util(ctx, "record PLAINRECORD-t5r3e1w9"),
    );
    try testing.expectEqualStrings(
        "rule PLAINRULE-k7j5h3g1",
        sdk.utilmod.clean_str_util(ctx, "rule PLAINRULE-k7j5h3g1"),
    );
}

test "clean: no body of bytes leaves the SDK in any form" {
    const binary = pointOp(sendsBytes) orelse return skipBody();

    var sinks = Sinks{};
    var handed: Value = vnull();
    var failed: ?*sdk.h.SdkError = null;
    var explained: Value = vnull();

    // A string value holding the bytes is the one raw body this SDK accepts.
    for ([_]Scenario{ .ok, .notfound, .server, .transport }) |scenario| {
        for ([_]Variant{ .throw, .explain, .nothrow }) |variant| {
            const client = makeSdk(scenario, &sinks, true, null);
            const ctrl = ctrlFor(variant);
            sent = vnull();
            const err = driveWith(client, binary.target, ctrl, &sinks, h.vstr(CONTENT));
            if (scenario == .notfound and variant == .throw) {
                failed = err;
                handed = sent;
            }
            if (scenario == .ok and variant == .explain) explained = h.getp(ctrl, "explain");
        }
    }

    var leaked: usize = 0;
    for (sinks.items.items) |s| {
        const found = contentLeaks(s.text, CONTENT);
        if (0 < found.len) {
            leaked += 1;
            std.debug.print("clean: a body of bytes leaked through {s}: {s}\\n", .{ s.name, found[0] });
        }
    }

    std.debug.print("clean: content swept {d} surface(s), {d} leak(s)\\n", .{ sinks.items.items.len, leaked });

    try testing.expect(0 < sinks.items.items.len);
    try testing.expect(leaked == 0);

    // The request itself is untouched: what the transport was handed is the body.
    try testing.expectEqualStrings(CONTENT, if (handed == .string) handed.string else "");

    // The positive half: where the body was, what describes it now is.
    const desc = h.jo(&.{ .{ "binary$", h.vstr("bytes") }, .{ "size", h.vnum(CONTENT.len) } });
    const media = h.getp(h.getp(binary.point, "body"), "media");
    if (media == .string) h.setp(desc, "type", media);
    const nf = failed orelse {
        std.debug.print("clean: the 404 scenario must fail\\n", .{});
        try testing.expect(false);
        return;
    };
    try testing.expect(h.veq(h.getp(nf.spec, "body"), desc));
    try testing.expect(h.veq(h.getp(h.getp(explained, "spec"), "body"), desc));
}

test "clean: the sweep can see a body: clean switched off shows the bytes" {
    const binary = pointOp(sendsBytes) orelse return skipBody();

    var sinks = Sinks{};
    const client = makeSdk(.notfound, &sinks, false, null);
    const err = driveWith(client, binary.target, h.omap(), &sinks, h.vstr(CONTENT));
    try testing.expect(err != null);

    var seen: usize = 0;
    for (sinks.items.items) |s| {
        if (0 < contentLeaks(s.text, CONTENT).len) seen += 1;
    }
    try testing.expect(0 < seen);
}

test "clean: no response of bytes leaves the SDK in any form" {
    const target = usableOp(true) orelse {
        std.debug.print("SKIP: {s}\\n", .{NO_ANSWER});
        return error.SkipZigTest;
    };

    var sinks = Sinks{};
    var failed: ?*sdk.h.SdkError = null;

    for ([_]Scenario{ .bytes200, .bytes404, .bytes500 }) |scenario| {
        for ([_]Variant{ .throw, .explain, .nothrow }) |variant| {
            const client = makeSdk(scenario, &sinks, true, null);
            const err = drive(client, target, ctrlFor(variant), &sinks);
            if (scenario == .bytes200 and variant == .throw) failed = err;
        }
    }

    var leaked: usize = 0;
    for (sinks.items.items) |s| {
        const found = contentLeaks(s.text, RESPONSE);
        if (0 < found.len) {
            leaked += 1;
            std.debug.print("clean: a response of bytes leaked through {s}: {s}\\n", .{ s.name, found[0] });
        }
    }

    std.debug.print("clean: response swept {d} surface(s), {d} leak(s)\\n", .{ sinks.items.items.len, leaked });

    try testing.expect(0 < sinks.items.items.len);
    try testing.expect(leaked == 0);

    // The failure still names what it could not read.
    const f = failed orelse {
        std.debug.print("clean: a response of bytes must fail the operation\\n", .{});
        try testing.expect(false);
        return;
    };
    try testing.expectEqualStrings("response_content_type", f.code);
    try testing.expect(std.mem.indexOf(u8, f.msg, "audio/wav") != null);
}

test "clean: the sweep can see a response: clean switched off shows the bytes" {
    const target = usableOp(true) orelse {
        std.debug.print("SKIP: {s}\\n", .{NO_ANSWER});
        return error.SkipZigTest;
    };

    var sinks = Sinks{};
    const client = makeSdk(.bytes200, &sinks, false, null);
    const err = drive(client, target, h.omap(), &sinks);
    try testing.expect(err != null);

    var seen: usize = 0;
    for (sinks.items.items) |s| {
        if (0 < contentLeaks(s.text, RESPONSE).len) seen += 1;
    }
    try testing.expect(0 < seen);
}

const AnswerText = struct { name: []const u8, ctype: []const u8, text: []const u8 };

// Each text states the canary in a field that a cleaned structure masks by name.
const ANSWERS = [_]AnswerText{
    .{
        .name = "json",
        .ctype = "application/json",
        .text = "{ \\"id\\":\\"i1\\", \\"access_token\\" : \\"" ++ FIELD ++ "\\", \\"size\\": 12345678901234567890 }",
    },
    .{
        .name = "nested",
        .ctype = "application/json",
        .text = "{\\"id\\":\\"i1\\",\\"note\\":\\"{\\\\\\"password\\\\\\":\\\\\\"" ++ FIELD ++ "\\\\\\"}\\"}",
    },
    .{
        .name = "events",
        .ctype = "text/event-stream",
        .text = "data: {\\"token\\":\\"" ++ FIELD ++ "\\"}\\n\\ndata: {\\"id\\":\\"i1\\"}\\n",
    },
    .{
        .name = "lines",
        .ctype = "application/json",
        .text = "{\\"id\\":\\"i1\\"}\\n{\\"apikey\\":\\"" ++ FIELD ++ "\\"}\\n",
    },
    .{
        .name = "cut",
        .ctype = "application/json",
        .text = "{\\"id\\":\\"i1\\",\\"access_token\\":\\"" ++ FIELD,
    },
};

const Diagnosed = struct { swept: usize = 0, leaks: usize = 0 };

// How many surfaces were swept, and how many of them show what is looked for,
// each named where it is a leak. The entity that a call resolves to is the
// caller's data, not a diagnostic.
fn diagnosed(sinks: *Sinks, shows: *const fn ([]const u8) [][]const u8, leak: ?[]const u8) Diagnosed {
    var out: Diagnosed = .{};
    for (sinks.items.items) |s| {
        if (std.mem.startsWith(u8, s.name, "result:")) continue;
        out.swept += 1;
        const found = shows(s.text);
        if (0 == found.len) continue;
        out.leaks += 1;
        if (leak) |what| std.debug.print("clean: {s} leaked through {s}: {s}\\n", .{ what, s.name, found[0] });
    }
    return out;
}

fn fieldLeaks(text: []const u8) [][]const u8 {
    return contentLeaks(text, FIELD);
}

test "clean: no field of an answer leaves the SDK in its text" {
    const target = usableOp(true) orelse {
        std.debug.print("SKIP: {s}\\n", .{NO_ANSWER});
        return error.SkipZigTest;
    };

    var sinks = Sinks{};
    var texts: std.ArrayList(Value) = .empty;

    for (ANSWERS, 0..) |answer, at| {
        for ([_]i64{ 200, 404 }) |status| {
            for ([_]Variant{ .throw, .explain, .nothrow }) |variant| {
                HANDED = textResponse(status, answer.ctype, answer.text);
                const ctrl = ctrlFor(variant);
                _ = drive(makeSdk(.handed, &sinks, true, null), target, ctrl, &sinks);
                if (0 == at and .throw != variant) {
                    try texts.append(h.A(), h.getpath(&.{ "explain", "result", "text" }, ctrl));
                }
            }
        }
    }

    const found = diagnosed(&sinks, fieldLeaks, "a field of an answer");
    std.debug.print("clean: answer swept {d} surface(s), {d} leak(s)\\n", .{ found.swept, found.leaks });
    try testing.expectEqual(0, found.leaks);

    // The rest of the text is kept as the server wrote it.
    const kept = std.mem.replaceOwned(u8, h.A(), ANSWERS[0].text, FIELD, MASK) catch "";
    for (texts.items) |text| try testing.expectEqualStrings(kept, if (text == .string) text.string else "");
}

test "clean: the sweep can see a field: clean switched off shows it" {
    const target = usableOp(true) orelse {
        std.debug.print("SKIP: {s}\\n", .{NO_ANSWER});
        return error.SkipZigTest;
    };

    for (ANSWERS) |answer| {
        var sinks = Sinks{};
        HANDED = textResponse(404, answer.ctype, answer.text);
        _ = drive(makeSdk(.handed, &sinks, false, null), target, ctrlFor(.explain), &sinks);
        const blind = 0 == diagnosed(&sinks, fieldLeaks, null).leaks;
        if (blind) std.debug.print("clean: {s}: with clean off, nothing showed the field: the sweep is blind\\n", .{answer.name});
        try testing.expect(!blind);
    }
}

// An answer that holds the link wherever the point says one stands, in the
// record its response transform takes.
fn handedBy(to: PointTarget, status: i64) Value {
    const record = h.jo(&.{.{ "id", h.vstr("i1") }});
    const headers = h.omap();
    for (h.getp(to.point, "links").array.data.items) |link| {
        const url = h.get_str(link, "url") orelse continue;
        if (std.mem.startsWith(u8, url, "header:")) {
            const name = std.ascii.allocLowerString(h.A(), url["header:".len..]) catch continue;
            // Another URL than the record's, which its mask would hide.
            const other = std.mem.replaceOwned(u8, h.A(), CAPABILITY, CAP_HOST, "other.example.net") catch continue;
            h.setp(headers, name, h.vstr(other));
        } else {
            sdk.option.place(record, url, h.vstr(CAPABILITY));
        }
    }
    var body = if (std.mem.endsWith(u8, to.target.name, ".list")) h.ja(&.{record}) else record;
    const res = h.get_str(h.getp(to.point, "transform"), "res") orelse "";
    if (std.mem.startsWith(u8, res, "\`body.") and std.mem.endsWith(u8, res, "\`")) {
        const whole = h.omap();
        sdk.option.place(whole, res["\`body.".len .. res.len - 1], body);
        body = whole;
    }
    return response(status, body, headers);
}

test "clean: no link to a file leaves the SDK in any form" {
    const linked = pointOp(handsLink) orelse {
        std.debug.print("clean: link skipped, no answer of this SDK hands out a link to a file\\n", .{});
        std.debug.print("clean: link swept 0 surface(s), 0 leak(s)\\n", .{});
        return error.SkipZigTest;
    };

    var sinks = Sinks{};
    var kept: usize = 0;
    for ([_]i64{ 200, 404 }) |status| {
        for ([_]Variant{ .throw, .explain, .nothrow }) |variant| {
            HANDED = handedBy(linked, status);
            const client = makeSdk(.handed, &sinks, true, null);
            _ = drive(client, linked.target, ctrlFor(variant), &sinks);
            sinks.ctx("sdk:root", client.get_root_ctx());
            kept += capabilityKept(client);
        }
    }

    const found = diagnosed(&sinks, capabilityLeaks, "a link to a file");
    std.debug.print("clean: link swept {d} surface(s), {d} leak(s)\\n", .{ found.swept, found.leaks });
    try testing.expectEqual(0, found.leaks);
    if (0 < kept) std.debug.print("clean: clients kept {d} value(s) of a link after its call\\n", .{kept});
    try testing.expectEqual(0, kept);
}

test "clean: the sweep can see a link: clean switched off shows it" {
    const linked = pointOp(handsLink) orelse {
        std.debug.print(NO_LINK, .{});
        return error.SkipZigTest;
    };

    var sinks = Sinks{};
    HANDED = handedBy(linked, 200);
    _ = drive(makeSdk(.handed, &sinks, false, null), linked.target, ctrlFor(.explain), &sinks);
    const blind = 0 == diagnosed(&sinks, capabilityLeaks, null).leaks;
    if (blind) std.debug.print("clean: with clean off, nothing showed the link: the sweep is blind\\n", .{});
    try testing.expect(!blind);
}

test "clean: no capability URL leaves the SDK in any form" {
    if (0 == TRANSFERS.len) {
        std.debug.print("clean: capability skipped, this SDK declares no binary slot\\n", .{});
        std.debug.print("clean: capability swept 0 surface(s), 0 leak(s)\\n", .{});
        return error.SkipZigTest;
    }

    var sinks = Sinks{};
    hops = .empty;
    var refused: usize = 0;
    var writes: usize = 0;
    var kept: usize = 0;
    var plain = PlainFeature{};

    for (TRANSFERS) |def| {
        // A write follows to another origin only where its host is listed.
        const listings: []const bool = if (def.read) &.{false} else &.{ true, false };
        for (listings) |listed| {
            for ([_]Far{ .ok, .denied, .transport }) |far| {
                for ([_]Variant{ .throw, .explain, .nothrow }) |variant| {
                    const client = capabilitySdk(&sinks, listed, true, CapTransport.make(far, def), plain.feature());
                    const err = transfer(client, def, ctrlFor(variant), &sinks);
                    kept += capabilityKept(client);
                    if (!def.read and !listed and far == .ok and variant == .throw) {
                        writes += 1;
                        if (err) |e| {
                            if (std.mem.eql(u8, e.code, "binary_redirect_refused")) refused += 1;
                        }
                    }
                }
            }
        }
    }

    var leaked: usize = 0;
    for (sinks.items.items) |s| {
        const found = capabilityLeaks(s.text);
        if (0 < found.len) {
            leaked += 1;
            std.debug.print("clean: a capability URL leaked through {s}: {s}\\n", .{ s.name, found[0] });
        }
    }

    std.debug.print("clean: capability swept {d} surface(s), {d} leak(s)\\n", .{ sinks.items.items.len, leaked });

    try testing.expect(0 < sinks.items.items.len);
    try testing.expect(leaked == 0);

    // The URL is a secret of its call: the client keeps none of it, and the
    // plain words beside its signature stay readable.
    std.debug.print("clean: capability left {d} value(s) with the client, hid plain words in {d} call(s)\\n", .{ kept, plain.hid });
    try testing.expectEqual(0, kept);
    try testing.expect(0 < plain.seen);
    try testing.expectEqual(0, plain.hid);

    // The positive half: the redirect was followed, and what was refused says so.
    var reached = false;
    for (hops.items) |u| {
        if (std.mem.eql(u8, u, CAPABILITY)) reached = true;
    }
    if (!reached) std.debug.print("clean: no transfer reached the other origin: the sweep followed nothing\\n", .{});
    try testing.expect(reached);
    try testing.expectEqual(writes, refused);
}

test "clean: the sweep can see a capability URL: clean switched off shows it" {
    if (0 == TRANSFERS.len) {
        std.debug.print(NO_SLOT, .{});
        return error.SkipZigTest;
    }

    var sinks = Sinks{};
    const def = TRANSFERS[0];
    const client = capabilitySdk(&sinks, true, false, CapTransport.make(.transport, def), null);
    const err = transfer(client, def, h.jo(&.{.{ "explain", h.omap() }}), &sinks);
    try testing.expect(err != null);

    var seen: usize = 0;
    for (sinks.items.items) |s| {
        if (0 < capabilityLeaks(s.text).len) seen += 1;
    }
    if (0 == seen) std.debug.print("clean: with clean off, nothing showed the capability URL: the sweep is blind\\n", .{});
    try testing.expect(0 < seen);
}
`
}


export {
  TestClean
}
