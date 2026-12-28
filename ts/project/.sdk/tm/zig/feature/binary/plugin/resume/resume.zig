// The binary feature's resume plugin: a save() that survives a broken body,
// asked again from the verified offset with If-Range, and its token. It takes
// only types from the feature, and the values the feature hands it. A request
// again goes through the utility's fetcher, whatever system.fetch is supplied;
// a broken body is let go through the fetch's `cancel`, or else dropped.

const std = @import("std");
const h = @import("../../../../core/helpers.zig");
const errmod = @import("../../../../core/error.zig");
const binary = @import("../../../../core/binary.zig");
const control = @import("../../../../core/control.zig");
const transfer = @import("../../../../core/transfer.zig");
const types = @import("../../../../core/types.zig");
const response_mod = @import("../../../../core/response.zig");
const feature = @import("../../../binary.zig");
const option = @import("../../../../utility/option.zig");

const Value = h.Value;
const Context = types.Context;
const SdkError = errmod.ProjectNameError;
const Response = response_mod.Response;
const Transfer = control.Transfer;
const ResumeToken = control.ResumeToken;
const Res = binary.Res;

const ATTEMPTS: u64 = 5;

// Failures another attempt cannot mend.
const FINAL = [_][]const u8{
    "binary_truncated", "binary_too_large",     "binary_digest_mismatch", "binary_type_unexpected",
    "binary_changed",   "binary_range_ignored", "binary_resume_invalid",  "binary_path_refused",
    "binary_exists",    "request_aborted",
};

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}

fn mk(code: []const u8, msg: []const u8) *SdkError {
    return SdkError.make(code, msg);
}

fn invalid(why: []const u8) *SdkError {
    return mk("binary_resume_invalid", fmt("The resume token does not fit this download: {s}.", .{why}));
}

fn notBase64(algorithm: []const u8) *SdkError {
    return mk("binary_digest_mismatch", fmt("The server's {s} digest is not a base64 value.", .{algorithm}));
}

// Only a strong validator names one version of a file.
fn strong(etag: []const u8) bool {
    const t = std.mem.trim(u8, etag, " \t");
    return 2 <= t.len and t[0] == '"' and t[t.len - 1] == '"' and
        std.mem.indexOfScalar(u8, t[1 .. t.len - 1], '"') == null;
}

fn etagOf(res: *const Response) []const u8 {
    return std.mem.trim(u8, transfer.header(res.headers, "etag"), " \t");
}

// A partial answer that continues a partial file: the same strong validator,
// from the offset, to the end of the file. The file's length, or null where
// it does not continue; one not yet known is the answer's. The token's first
// answer and a resume inside one save() are both held to it.
fn continues(res: *const Response, offset: u64, total: ?u64, etag: []const u8) ?u64 {
    const range = transfer.contentRange(transfer.header(res.headers, "content-range")) orelse return null;
    if (206 != res.status or !strong(etag) or !std.mem.eql(u8, etagOf(res), etag) or range.first != offset) return null;
    const end = total orelse range.total orelse range.last + 1;
    if (total != null and range.total != total) return null;
    return if (range.last == end - 1) end else null;
}

fn sha256Form(text: []const u8) bool {
    if (44 != text.len or text[43] != '=') return false;
    for (text[0..43]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '/') return false;
    }
    return true;
}

fn sameMatch(a: []const control.MatchPair, b: []const control.MatchPair) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!std.mem.eql(u8, x.key, y.key) or !std.mem.eql(u8, x.value, y.value)) return false;
    }
    return true;
}

// A token the caller kept, checked against the call that would use it.
fn check(token: *const ResumeToken, call: binary.BinaryCall, cleaned: []const control.MatchPair) Res(*ResumeToken) {
    if (!std.mem.eql(u8, token.entity, call.entity_name) or !std.mem.eql(u8, token.slot, call.slot)) {
        return .{ .err = invalid("it is for another entity or slot") };
    }
    const given = h.A().dupe(control.MatchPair, token.match) catch unreachable;
    control.sortPairs(given);
    if (!sameMatch(given, call.matched) and !sameMatch(given, cleaned)) return .{ .err = invalid("it is for another record") };
    if (!strong(token.etag)) return .{ .err = invalid("it holds no strong validator") };
    if (token.offset < 1 or token.size <= token.offset) return .{ .err = invalid("its offset is not within its size") };
    if (!sha256Form(token.sha256)) return .{ .err = invalid("it does not bind its partial file's content") };
    const out = h.A().create(ResumeToken) catch unreachable;
    out.* = token.clone(h.A()) catch unreachable;
    out.match = given;
    return .{ .ok = out };
}

// A failure, and whether another attempt can mend it.
const Failure = struct {
    err: *SdkError,
    resumable: bool,
};

fn final(e: *SdkError) Failure {
    return .{ .err = e, .resumable = false };
}

// Anything coded as final is final; any other failure a request again may mend.
fn coded(e: *SdkError) Failure {
    for (FINAL) |code| {
        if (std.mem.eql(u8, e.code, code)) return final(e);
    }
    return .{ .err = e, .resumable = true };
}

// A continuation's own digest: of its part, never of the file.
const Part = struct {
    digest: feature.Offered,
    hash: ?feature.Hasher,
};

const Run = struct {
    env: *const feature.ResumeEnv,
    ctx: *Context,
    t: *Transfer,
    out: feature.ChunkSink,
    ops: *const feature.KeptOps,
    res: *Response,
    etag: []const u8,
    total: ?u64,
    offset: u64 = 0,
    expect: feature.Expect,
    digest: ?feature.Offered,
    hash: ?feature.Hasher = null,
    part: ?Part = null,

    fn hasher(self: *Run, d: ?feature.Offered) ?feature.Hasher {
        const offered = d orelse return null;
        const digests = self.env.digest orelse return null;
        return digests.hasher(offered.algorithm);
    }

    // The supplied fetch lets go of the answer's body, once.
    fn letGo(self: *Run) void {
        const cancel = self.res.cancel;
        self.res.cancel = h.vnull();
        self.res.stream = h.vnull();
        if (cancel == .function) _ = h.call_vfn(cancel, h.vnull());
    }

    // Takes the answer in place of the one being read, which is let go.
    fn answered(self: *Run, next: *Response) void {
        self.letGo();
        self.res = next;
    }

    // A final failure: the partial kept with its token where the call asked
    // and a resume could mend it, else removed.
    fn fail(self: *Run, failure: *SdkError) *SdkError {
        const e = transfer.bodyFailure(failure, self.offset, self.total);
        self.letGo();
        // A partial is kept only while it holds exactly the bytes its token binds.
        const keep = self.t.keep_partial and 0 < self.offset and self.offset == self.ops.size(self.out.ptr) and
            strong(self.etag) and self.total != null and self.offset < self.total.? and
            !std.mem.eql(u8, e.code, "binary_digest_mismatch");
        if (keep) {
            self.ops.keep(self.out.ptr);
            const token: ResumeToken = .{
                .entity = self.env.entity,
                .match = self.env.matched,
                .slot = self.t.slot,
                .part = self.ops.part(self.out.ptr),
                .offset = self.offset,
                .size = self.total.?,
                .etag = self.etag,
                .sha256 = self.ops.sha256(self.out.ptr),
            };
            self.env.keepToken(token);
            e.@"resume" = token;
        } else {
            self.out.abort(self.out.ptr);
            self.env.dropToken(self.t.slot, self.ops.part(self.out.ptr));
        }
        return e;
    }

    // A token's partial left as it was: the answer let go, the partial closed
    // without a write, and no token touched.
    fn leave(self: *Run, e: *SdkError) *SdkError {
        self.letGo();
        self.ops.keep(self.out.ptr);
        return e;
    }

    // The Content-Digest a continuation offers, checked over its own bytes.
    fn partOf(self: *Run, answer: *const Response) ?*SdkError {
        self.part = null;
        if (0 < transfer.contentCoding(answer.headers).len or self.env.digest == null) return null;
        const offered = feature.offered_digest(transfer.header(answer.headers, "content-digest")) orelse return null;
        if (offered.invalid) return self.fail(notBase64(offered.algorithm));
        self.part = .{ .digest = offered, .hash = self.hasher(offered) };
        return null;
    }

    // A whole answer (a 200) replaces whatever the partial held.
    fn whole(self: *Run, answer: *Response, ex: feature.Expect) ?*SdkError {
        if (self.ops.truncate(self.out.ptr)) |e| return e;
        self.offset = 0;
        self.total = ex.length;
        self.digest = ex.digest;
        self.expect = ex;
        self.etag = etagOf(answer);
        return null;
    }

    // One answer's body appended to the partial: null when it is whole. The
    // answer is let go however its body ends, before the rest is asked for.
    fn drain(self: *Run) ?Failure {
        const failure = self.append();
        self.letGo();
        return failure;
    }

    fn append(self: *Run) ?Failure {
        const res = self.res;
        var rest: []const u8 = switch (res.body) {
            .string => |s| if (res.stream == .function) "" else s,
            else => "",
        };
        var spent = res.stream != .function;
        while (true) {
            if (self.t.cancelled()) return final(binary.aborted());
            var chunk: []const u8 = undefined;
            if (spent) {
                chunk = rest;
                rest = "";
                if (0 == chunk.len) break;
            } else {
                const got = h.call_vfn(res.stream, h.vnull());
                if (got != .string) {
                    if (self.t.cancelled()) return final(binary.aborted());
                    return .{ .err = transfer.bodyFailure(self.t.lapse, self.offset, self.total), .resumable = true };
                }
                chunk = got.string;
                if (0 == chunk.len) {
                    spent = true;
                    continue;
                }
            }
            if (self.total) |total| {
                if (total < self.offset + chunk.len) {
                    return final(mk("binary_truncated", fmt("The server sent more than the {d} bytes it declared.", .{total})));
                }
            }
            if (self.expect.cap) |cap| {
                if (cap < self.offset + chunk.len) {
                    return final(mk("binary_too_large", fmt("response: body is longer than {s} ({d} bytes)", .{ self.expect.cap_name, cap })));
                }
            }
            if (self.hash) |hs| hs.update(hs.ptr, chunk);
            if (self.part) |p| {
                if (p.hash) |hs| hs.update(hs.ptr, chunk);
            }
            if (self.out.write(self.out.ptr, chunk)) |e| return final(e);
            self.offset += chunk.len;
            self.t.count = self.offset;
            self.t.tickNow(false);
        }
        if (self.total) |total| {
            if (self.offset != total) {
                return .{ .err = mk("binary_truncated", fmt("The server sent {d} of the {d} bytes it declared.", .{ self.offset, total })), .resumable = true };
            }
        }
        return null;
    }

    fn resumable(self: *Run, f: Failure) bool {
        return f.resumable and !self.t.cancelled();
    }

    const Again = union(enum) { answer: *Response, failure: Failure };

    // The rest of the file asked again, from what is verified so far.
    fn again(self: *Run) Again {
        const ctx = self.ctx;
        const def = ctx.util().make_fetch_def(ctx) catch
            return .{ .failure = coded(ctx.take_err() orelse mk("request_no_response", "response: undefined")) };
        const headers = h.omap();
        const given = h.getp(def, "headers");
        if (given == .object) {
            var it = given.object.iterator();
            while (it.next()) |kv| {
                if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, "range") or std.ascii.eqlIgnoreCase(kv.key_ptr.*, "if-range")) continue;
                h.setp(headers, kv.key_ptr.*, kv.value_ptr.*);
            }
        }
        h.setp(headers, "range", h.vstr(if (self.total) |t| fmt("bytes={d}-{d}", .{ self.offset, t - 1 }) else fmt("bytes={d}-", .{self.offset})));
        h.setp(headers, "if-range", h.vstr(self.etag));
        h.setp(def, "headers", headers);
        if (ctx.ctrl.cancelled()) return .{ .failure = final(binary.aborted()) };
        const url = h.get_str(def, "url") orelse "";
        const got = ctx.util().fetch(ctx, url, def) catch
            return .{ .failure = coded(ctx.take_err() orelse mk("request_no_response", "response: undefined")) };
        if (got != .object) return .{ .failure = coded(mk("request_no_response", "response: undefined")) };
        return .{ .answer = Response.make(got) };
    }
};

// A download into a file that survives a broken body: asked again from the
// verified offset with If-Range, appended where the answer is the same
// version, restarted from zero where it is not, and never a file that joins
// one version to another. Runs in the receive step, so the operation is still one.
fn receive(env: *const feature.ResumeEnv, ctx: *Context, response: *Response, t: *Transfer, expect: feature.Expect, out: feature.ChunkSink) ?*SdkError {
    const opts = env.options;
    const from = t.resume_from;
    // A range the caller asked for is one answer, never resumed.
    const attempts: u64 = if (t.range != null and from == null) 1 else transfer.numericOption(h.getp(opts, "attempts"), ATTEMPTS, 1);
    const restart = !(h.getp(opts, "restart") == .bool and !h.getp(opts, "restart").bool);
    const identity = !(h.getp(opts, "identity") == .bool and !h.getp(opts, "identity").bool);
    const require = h.getp(opts, "requireDigest") == .bool and h.getp(opts, "requireDigest").bool;

    var run: Run = .{
        .env = env,
        .ctx = ctx,
        .t = t,
        .out = out,
        .ops = out.kept.?,
        .res = response,
        .etag = etagOf(response),
        .total = expect.length,
        .expect = expect,
        .digest = expect.digest,
    };

    // A token's partial takes only its continuation, or a whole file where a
    // restart is allowed; anything else leaves it as it was.
    if (from) |tok| {
        if (continues(response, tok.offset, tok.size, tok.etag) != null) {
            run.offset = tok.offset;
            run.total = tok.size;
            run.digest = if (0 < transfer.contentCoding(response.headers).len) null else feature.offered_digest(transfer.header(response.headers, "repr-digest"));
            if (run.digest) |d| {
                if (d.invalid) return run.fail(notBase64(d.algorithm));
            }
            if (env.digest == null) run.digest = null;
            // Only a digest of the whole file can stand for it.
            if (run.digest == null and require) {
                return run.leave(mk("binary_digest_required", fmt("The server offered no digest of the whole file with the " ++
                    "rest of it, and this SDK requires one (option {s}).", .{option.feature_path("binary", "requireDigest")})));
            }
            if (run.partOf(response)) |e| return e;
            t.restarted = false;
        } else if (206 == response.status or !restart) {
            return run.leave(if (206 == response.status)
                invalid("the server answered a range other than the rest of the file")
            else if (!std.mem.eql(u8, run.etag, tok.etag))
                mk("binary_changed", "The file changed since the partial was kept.")
            else
                invalid("the server answered the whole file where the rest was asked for"));
        } else {
            if (run.whole(response, expect)) |e| return run.fail(e);
            t.restarted = true;
        }
    }

    run.hash = run.hasher(run.digest);
    if (run.hash) |hs| {
        if (0 < run.offset) {
            if (run.ops.read(out.ptr, hs)) |e| return run.fail(e);
        }
    }
    t.total = run.total;
    t.count = run.offset;

    var attempt: u64 = 1;
    t.attempt = 1;
    var failed = run.drain();
    while (failed) |failure| : (failed = run.drain()) {
        if (!run.resumable(failure) or 0 == run.offset or !strong(run.etag) or attempts <= attempt) return run.fail(failure.err);

        while (true) {
            attempt += 1;
            t.attempt = @intCast(@min(attempt, std.math.maxInt(u32)));
            const next = switch (run.again()) {
                .failure => |f| {
                    if (attempts <= attempt or !run.resumable(f)) return run.fail(f.err);
                    continue;
                },
                .answer => |a| a,
            };

            if (206 == next.status) {
                const end = continues(next, run.offset, run.total, run.etag);
                run.answered(next);
                if (end == null) return run.fail(mk("binary_truncated", "The server answered a resume with a range other than the rest of the file."));
                run.total = end;
                t.total = end;
                switch (transfer.answeredFile(ctx.point, next.headers, identity)) {
                    .err => |e| return run.fail(e),
                    .ok => {},
                }
                if (run.partOf(next)) |e| return e;
                t.restarted = false;
                break;
            }

            if (200 == next.status) {
                run.answered(next);
                if (!restart and !std.mem.eql(u8, etagOf(next), run.etag)) {
                    return run.fail(mk("binary_changed", "The file changed during the download, and this SDK does not " ++
                        "restart one (option restart: false)."));
                }
                const asked = t.range;
                t.range = null;
                const checked = env.expect(env.core, ctx, next, t);
                t.range = asked;
                const ex = switch (checked) {
                    .err => |e| return run.fail(e),
                    .ok => |x| x,
                };
                run.part = null;
                if (run.whole(next, ex)) |e| {
                    // Raised as it is, past fail(): the answer in hand and
                    // the partial are still let go.
                    run.letGo();
                    out.abort(out.ptr);
                    env.dropToken(t.slot, run.ops.part(out.ptr));
                    return e;
                }
                run.hash = run.hasher(run.digest);
                t.total = run.total;
                t.count = 0;
                t.restarted = true;
                break;
            }

            run.answered(next);
            return run.fail(mk("binary_truncated", if (run.total) |tot|
                fmt("The download broke at {d} of {d} bytes, and a resume was answered with status {d}.", .{ run.offset, tot, next.status })
            else
                fmt("The download broke at {d} bytes, and a resume was answered with status {d}.", .{ run.offset, next.status })));
        }
    }

    if (run.part) |p| {
        if (p.hash) |hs| {
            if (!std.mem.eql(u8, hs.digest(hs.ptr), p.digest.value)) {
                return run.fail(mk("binary_digest_mismatch", fmt("The rest of the file does not match its {s} digest.", .{p.digest.algorithm})));
            }
        }
    }

    if (run.hash) |hs| {
        const d = run.digest.?;
        if (!std.mem.eql(u8, hs.digest(hs.ptr), d.value)) {
            return run.fail(mk("binary_digest_mismatch", fmt("The file does not match its {s} digest.", .{d.algorithm})));
        }
        setDigest(t, d.algorithm, true);
    } else if (run.digest) |d| {
        setDigest(t, d.algorithm, false);
    }

    if (out.commit(out.ptr)) |e| {
        out.abort(out.ptr);
        return e;
    }
    env.dropToken(t.slot, run.ops.part(out.ptr));
    return null;
}

fn setDigest(t: *Transfer, algorithm: []const u8, verified: bool) void {
    var info = t.info orelse control.TransferInfo{};
    info.digest = .{ .algorithm = algorithm, .verified = verified };
    t.info = info;
}

pub fn plugin() feature.ResumePlugin {
    return .{ .check = check, .receive = receive };
}
