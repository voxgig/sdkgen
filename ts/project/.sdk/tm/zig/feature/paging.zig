// Pagination support for list operations (mirrors go feature/paging_feature.go
// / rust feature/paging.rs). On the way out (PreRequest) it stamps page/limit
// (or a cursor) into the request query; on the way back (PreResult) it reads
// the server's pagination signals — a `Link: rel="next"` header,
// `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case forms
// too) — and records them on `result.paging` and the caller's ctrl paging. A per-call cursor/page from ctrl takes priority (used by
// auto-iteration). Parameter names (`pageParam`, `limitParam`, `cursorParam`),
// the page size (`limit`) and the start page (`startPage`, default 1) are
// configurable.

const std = @import("std");
const h = @import("../core/helpers.zig");
const types = @import("../core/types.zig");
const sup = @import("support.zig");
const option = @import("../utility/option.zig");

const Value = h.Value;
const Context = types.Context;
const Feature = types.Feature;
const Spec = @import("../core/spec.zig").Spec;

fn lowerAlloc(s: []const u8) []const u8 {
    const buf = h.A().alloc(u8, s.len) catch return s;
    return std.ascii.lowerString(buf, s);
}

// Extract the URL of the `rel="next"` entry from a Link header value.
fn link_next(link: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, link, ',');
    while (it.next()) |seg| {
        const lower = lowerAlloc(seg);
        if (std.mem.indexOf(u8, lower, "rel=\"next\"") != null or std.mem.indexOf(u8, lower, "rel=next") != null) {
            const open = std.mem.indexOfScalar(u8, seg, '<') orelse return null;
            const close = std.mem.indexOfScalar(u8, seg, '>') orelse return null;
            if (open < close) {
                return seg[open + 1 .. close];
            }
        }
    }
    return null;
}

// The length of a URL's scheme and authority, or zero when it has none.
fn origin_len(text: []const u8) usize {
    if (text.len == 0 or !std.ascii.isAlphabetic(text[0])) return 0;
    var i: usize = 1;
    while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '+' or text[i] == '.' or text[i] == '-')) i += 1;
    if (!std.mem.startsWith(u8, text[i..], "://")) return 0;
    var j: usize = i + 3;
    while (j < text.len and text[j] != '/' and text[j] != '?' and text[j] != '#') j += 1;
    return j;
}

// Under the `next` option's default, a URL or an absolute path is a link and
// anything else a cursor; `cursor` and `url` pin the reading.
fn is_link(next: Value, mode: []const u8) bool {
    return switch (next) {
        .string => |s| std.mem.eql(u8, mode, "url") or
            (!std.mem.eql(u8, mode, "cursor") and (origin_len(s) > 0 or (s.len > 0 and s[0] == '/'))),
        else => false,
    };
}

fn foreign(link: []const u8, base: []const u8) bool {
    const n = origin_len(link);
    if (n == 0) return false;
    return n != origin_len(base) or !std.ascii.eqlIgnoreCase(link[0..n], base[0..n]);
}

fn unescape(text: []const u8) []const u8 {
    const buf = h.A().alloc(u8, text.len) catch return text;
    var o: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (c == '+') {
            buf[o] = ' ';
        } else if (c == '%' and i + 2 < text.len) {
            if (std.fmt.parseInt(u8, text[i + 1 .. i + 3], 16)) |b| {
                buf[o] = b;
                i += 2;
            } else |_| {
                buf[o] = c;
            }
        } else {
            buf[o] = c;
        }
        o += 1;
    }
    return buf[0..o];
}

fn has_scheme(text: []const u8) bool {
    if (text.len == 0 or !std.ascii.isAlphabetic(text[0])) return false;
    var i: usize = 1;
    while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '+' or text[i] == '.' or text[i] == '-')) i += 1;
    return i < text.len and text[i] == ':';
}

// RFC 3986 section 5.2.4.
fn remove_dots(path: []const u8) []const u8 {
    const abs = path.len > 0 and path[0] == '/';
    const segs = h.A().alloc([]const u8, path.len + 1) catch return path;
    var ns: usize = 0;
    var it = std.mem.splitScalar(u8, path[(if (abs) @as(usize, 1) else 0)..], '/');
    while (it.next()) |seg| {
        const last = it.peek() == null;
        if (std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) {
            if (std.mem.eql(u8, seg, "..") and ns > 0) ns -= 1;
            if (last) {
                segs[ns] = "";
                ns += 1;
            }
        } else {
            segs[ns] = seg;
            ns += 1;
        }
    }
    const joined = std.mem.join(h.A(), "/", segs[0..ns]) catch return path;
    if (!abs) return joined;
    return std.mem.concat(h.A(), u8, &.{ "/", joined }) catch path;
}

// RFC 3986 reference resolution against the URL of the request that returned
// the link, by hand: the standard library has no resolver. A link on that
// URL's origin comes back as its path and query; an absolute link is left as
// it is.
fn resolve(link0: []const u8, url: []const u8) []const u8 {
    if (url.len == 0 or has_scheme(link0)) return link0;
    const link = link0[0..(std.mem.indexOfScalar(u8, link0, '#') orelse link0.len)];
    const on = origin_len(url);
    if (std.mem.startsWith(u8, link, "//")) {
        if (on == 0) return link;
        const colon = std.mem.indexOfScalar(u8, url, ':') orelse return link;
        return std.mem.concat(h.A(), u8, &.{ url[0 .. colon + 1], link }) catch link;
    }
    const rest = url[on..];
    const from = rest[0..(std.mem.indexOfScalar(u8, rest, '#') orelse rest.len)];
    const bq = std.mem.indexOfScalar(u8, from, '?');
    const bpath = if (bq) |k| from[0..k] else from;
    const rq = std.mem.indexOfScalar(u8, link, '?');
    const rpath = if (rq) |k| link[0..k] else link;
    const query: ?[]const u8 = if (rq) |k| link[k + 1 ..] else if (rpath.len == 0 and bq != null) from[bq.? + 1 ..] else null;
    const path: []const u8 = if (rpath.len == 0) bpath else if (rpath[0] == '/') remove_dots(rpath) else blk: {
        const dir = if (std.mem.lastIndexOfScalar(u8, bpath, '/')) |k| bpath[0 .. k + 1] else "";
        break :blk remove_dots(std.mem.concat(h.A(), u8, &.{ dir, rpath }) catch rpath);
    };
    const lead: []const u8 = if (path.len > 0 and path[0] == '/') "" else "/";
    if (query) |q| return std.mem.concat(h.A(), u8, &.{ lead, path, "?", q }) catch link;
    return std.mem.concat(h.A(), u8, &.{ lead, path }) catch link;
}

// The request goes to the link's path and query, on the SDK's own origin.
fn follow(sp: *Spec, next: []const u8) void {
    var rest = next[origin_len(next)..];
    if (std.mem.indexOfScalar(u8, rest, '#')) |hash| rest = rest[0..hash];
    const asks = std.mem.indexOfScalar(u8, rest, '?');
    const path = if (asks) |m| rest[0..m] else rest;
    const rawquery = if (asks) |m| rest[m + 1 ..] else "";

    const query = h.omap();
    var it = std.mem.splitScalar(u8, rawquery, '&');
    while (it.next()) |pair| {
        if (pair.len == 0) continue;
        if (std.mem.indexOfScalar(u8, pair, '=')) |eq| {
            h.setp(query, unescape(pair[0..eq]), h.vstr(unescape(pair[eq + 1 ..])));
        } else {
            h.setp(query, unescape(pair), h.vstr(""));
        }
    }
    for (sp.authquery) |key| {
        h.setp(query, key, h.getp(sp.query, key));
    }

    sp.base = sp.base[0..origin_len(sp.base)];
    sp.prefix = "";
    sp.path = path;
    sp.suffix = "";
    sp.followed = true;
    sp.query = query;
}

// Where the model says a list on this point puts the parts of a page.
fn form(point: Value) Value {
    return h.getpath(&.{ "transform", "page" }, point);
}

// What the answer holds at a path the model writes between backticks.
fn at(answer: Value, path: Value) Value {
    if (path != .string) return h.vnull();
    const bare = std.mem.replaceOwned(u8, h.A(), path.string, "`", "") catch return h.vnull();
    return PagingFeature.getpath_dotted(bare, answer);
}

// A cursor or a link is text or a number. An empty text is none, as a last
// page's cursor often is.
fn mark(val: Value) Value {
    return switch (val) {
        .string => |s| if (s.len > 0) val else h.vnull(),
        .integer, .float => val,
        else => h.vnull(),
    };
}

// Where a name travels: in the body where the route's body declares it, else
// in the query.
fn place(sp: *Spec, point: Value, name: []const u8) Value {
    if (in_body(point, name)) {
        if (h.is_noval(sp.body)) sp.body = h.omap();
        if (sp.body == .object) return sp.body;
    }
    if (sp.query != .object) sp.query = h.omap();
    return sp.query;
}

fn fill(sp: *Spec, point: Value, name: []const u8, val: Value) void {
    const to = place(sp, point, name);
    if (!h.is_noval(val) and h.is_noval(h.getp(to, name))) h.setp(to, name, val);
}

fn in_body(point: Value, name: []const u8) bool {
    const fields = h.getp(point, "fields");
    if (fields != .array) return false;
    for (fields.array.data.items) |field| {
        if (field == .string and std.mem.eql(u8, field.string, name)) return true;
    }
    return false;
}

fn declares(point: Value, name: []const u8) bool {
    if (in_body(point, name)) return true;
    const query = h.getpath(&.{ "args", "query" }, point);
    if (query != .array) return false;
    for (query.array.data.items) |arg| {
        for ([_][]const u8{ "name", "orig" }) |key| {
            const said = h.get_str(arg, key) orelse continue;
            if (std.mem.eql(u8, said, name)) return true;
        }
    }
    return false;
}

// A route that takes or answers a cursor and declares no page number starts
// without one, since its server may refuse a parameter it does not declare.
fn by_cursor(point: Value, cursor_param: []const u8, page_param: []const u8) bool {
    return !declares(point, page_param) and
        (!h.is_noval(h.getp(form(point), "cursor")) or declares(point, cursor_param));
}

fn header_num(headers: Value, name: []const u8, paging: Value, key: []const u8) void {
    const v = sup.fheader_get(headers, name) orelse return;
    num(v, paging, key);
}

fn num(v: Value, paging: Value, key: []const u8) void {
    switch (v) {
        .string => |s| {
            const n = sup.fparse_int(s, -1);
            if (n >= 0) h.setp(paging, key, h.vnum(n));
        },
        .integer => |n| h.setp(paging, key, h.vnum(n)),
        .float => |f| h.setp(paging, key, h.vfloat(f)),
        else => {},
    }
}

pub const PagingFeature = struct {
    name: []const u8 = "paging",
    active: bool = true,
    add_opts: Value = .{ .null = {} },
    options: Value = .{ .null = {} },

    // Activity tracking (mirrors the ts client._paging record).
    last: Value = .{ .null = {} },

    pub fn make() Feature {
        const self = h.A().create(PagingFeature) catch unreachable;
        self.* = .{};
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    fn self_of(p: *anyopaque) *PagingFeature {
        return @ptrCast(@alignCast(p));
    }

    fn is_list(self: *PagingFeature, ctx: *Context) bool {
        const opname = ctx.op.name;
        const ops: []const []const u8 = sup.fopt_str_list(self.options, "ops") orelse &[_][]const u8{"list"};
        for (ops) |o| {
            if (std.mem.eql(u8, o, opname)) return true;
        }
        return false;
    }

    fn pre_request(self: *PagingFeature, ctx: *Context) void {
        if (!self.active or !self.is_list(ctx)) return;
        const sp = ctx.spec orelse return;

        const page_param = sup.fopt_str(self.options, "pageParam", "page");
        const limit_param = sup.fopt_str(self.options, "limitParam", "limit");
        const cursor_param = sup.fopt_str(self.options, "cursorParam", "cursor");

        // A per-call cursor/page from ctrl takes priority (auto-iteration).
        const paging = ctx.ctrl.paging;

        // GraphQL paginates through operation VARIABLES, not the query
        // string. This hook runs after make_spec, so spec.body already holds
        // the { query, variables } envelope, and before make_fetch_def
        // serialises it.
        const kind: []const u8 = switch (h.getp(ctx.point, "kind")) {
            .string => |k| k,
            else => "",
        };
        if (std.mem.eql(u8, kind, "graphql")) {
            self.graphql_pre_request(ctx, paging);
            return;
        }

        const cursor = h.getp(paging, "cursor");
        const next = h.getp(paging, "next");
        if (!h.is_noval(cursor)) {
            h.setp(place(sp, ctx.point, cursor_param), cursor_param, cursor);
        } else if (next == .string and !foreign(next.string, sp.base)) {
            follow(sp, next.string);
        } else {
            // A record written back by pre_result holds the page just fetched
            // as "page" and the one to fetch as "nextPage", so nextPage wins.
            var page = h.getp(paging, "nextPage");
            if (h.is_noval(page)) page = h.getp(paging, "page");
            if (h.is_noval(page) and !by_cursor(ctx.point, cursor_param, page_param)) {
                page = h.vnum(sup.fopt_int(self.options, "startPage", 1));
            }
            fill(sp, ctx.point, page_param, page);
        }

        if (!h.is_noval(h.getp(self.options, "limit"))) {
            fill(sp, ctx.point, limit_param, h.vnum(sup.fopt_int(self.options, "limit", 0)));
        }
    }

    // Relay pagination: the cursor is the `after` variable (or whatever the
    // model named it), and the page size is `first`.
    fn graphql_pre_request(self: *PagingFeature, ctx: *Context, paging: Value) void {
        const sp = ctx.spec orelse return;
        if (sp.body != .object) return;

        const variables: Value = if (h.getp(sp.body, "variables") == .object)
            h.getp(sp.body, "variables")
        else blk: {
            const nv = h.omap();
            h.setp(sp.body, "variables", nv);
            break :blk nv;
        };

        const after_var = sup.fopt_str(self.options, "afterVar", "after");
        const first_var = sup.fopt_str(self.options, "firstVar", "first");

        // Only bind variables the operation actually declares, or the server
        // rejects the document.
        var after_declared = false;
        var first_declared = false;
        const varlist = h.getpath(&.{ "graphql", "vars" }, ctx.point);
        if (varlist == .array) {
            for (varlist.array.data.items) |v| {
                const name: []const u8 = switch (h.getp(v, "name")) {
                    .string => |n| n,
                    else => continue,
                };
                if (std.mem.eql(u8, name, after_var)) after_declared = true;
                if (std.mem.eql(u8, name, first_var)) first_declared = true;
            }
        }

        const cursor = h.getp(paging, "cursor");
        if (after_declared and !h.is_noval(cursor) and !h.is_null(cursor)) {
            h.setp(variables, after_var, cursor);
        }

        // `limit: null` reads as unset, matching the reference's `null !=
        // limit`: fopt_int would otherwise coerce it to 0 and bind `first: 0`,
        // which relay servers reject or answer with an empty page.
        const limit = h.getp(self.options, "limit");
        if (first_declared and !h.is_noval(limit) and !h.is_null(limit) and
            h.is_noval(h.getp(variables, first_var)))
        {
            h.setp(variables, first_var, h.vnum(sup.fopt_int(self.options, "limit", 0)));
        }
    }

    // The model records connection/cursor/more as dot paths; core getpath
    // takes pre-split segments.
    fn getpath_dotted(path: []const u8, store: Value) Value {
        // Segment count is bounded by dots + 1, so one pass sizes the slice
        // exactly. A fixed array would silently stop splitting and look up a
        // truncated path, which reads as "no cursor" — indistinguishable from
        // a genuine end of pagination. splitScalar yields slices into `path`,
        // so unlike the C port there is nothing to copy.
        var nseg: usize = 1;
        for (path) |c| {
            if (c == '.') nseg += 1;
        }

        const segs = h.A().alloc([]const u8, nseg) catch return h.vnull();

        var n: usize = 0;
        var it = std.mem.splitScalar(u8, path, '.');
        while (it.next()) |seg| {
            segs[n] = seg;
            n += 1;
        }

        return h.getpath(segs[0..n], store);
    }

    fn pre_result(self: *PagingFeature, ctx: *Context) void {
        if (!self.active or !self.is_list(ctx)) return;
        const result = ctx.result orelse return;

        const headers = result.headers;
        const body = result.body;

        // The parts of a page the model finds in the answer. Each is read at
        // its path alone, and the others under their usual names in the body.
        const parts = form(ctx.point);
        const own_cursor = !h.is_noval(h.getp(parts, "cursor"));
        const answer = h.jo(&.{ .{ "headers", headers }, .{ "body", body } });

        const paging = h.omap();
        h.setp(paging, "hasMore", h.vbool(false));
        header_num(headers, "x-page", paging, "page");
        num(at(answer, h.getp(parts, "total")), paging, "totalCount");
        header_num(headers, "x-total-count", paging, "totalCount");
        header_num(headers, "x-next-page", paging, "nextPage");

        // Link: <...>; rel="next"
        if (sup.fheader_get(headers, "link")) |lv| {
            if (lv == .string) {
                if (link_next(lv.string)) |next| {
                    h.setp(paging, "next", h.vstr(next));
                }
            }
        }

        // Set when the response states hasMore outright, rather than leaving
        // it to be inferred from the presence of a cursor.
        var explicit_more = false;

        // Relay connections carry the cursor in pageInfo, at the path the
        // model recorded for this op.
        const page = h.getpath(&.{ "graphql", "page" }, ctx.point);
        if (page == .object and body == .object) {
            // `connpath` locates the connection object inside the response
            // envelope (data.<field>); the cursor/more paths are relative
            // to it.
            var conn = body;
            const connpath = h.get_str(page, "connpath") orelse "";
            if (connpath.len != 0) {
                const sub = getpath_dotted(connpath, body);
                if (!h.is_noval(sub) and !h.is_null(sub)) conn = sub;
            }

            const cursorpath = h.get_str(page, "cursor") orelse "";
            if (cursorpath.len != 0) {
                const c = getpath_dotted(cursorpath, conn);
                if (!h.is_noval(c) and !h.is_null(c)) h.setp(paging, "cursor", c);
            }

            const morepath = h.get_str(page, "more") orelse "";
            if (morepath.len != 0) {
                const mv = getpath_dotted(morepath, conn);
                if (mv == .bool) {
                    h.setp(paging, "hasMore", h.vbool(mv.bool));
                    explicit_more = true;
                }
            }
        }

        const mode = sup.fopt_str(self.options, "next", "auto");
        const onward = mark(at(answer, h.getp(parts, "next")));
        if (!h.is_noval(onward)) {
            h.setp(paging, if (is_link(onward, mode)) "next" else "cursor", onward);
        }
        if (own_cursor) {
            h.setp(paging, "cursor", mark(at(answer, h.getp(parts, "cursor"))));
        }
        const more = at(answer, h.getp(parts, "more"));
        if (more == .bool) {
            h.setp(paging, "hasMore", more);
            explicit_more = true;
        }

        // Body-level signals; snake_case forms are read first so camelCase wins.
        if (body == .object) {
            const next = h.getp(body, "next");
            if (h.is_noval(h.getp(parts, "next")) and !h.is_noval(next)) {
                if (!is_link(next, mode)) {
                    if (!own_cursor) h.setp(paging, "cursor", next);
                } else if (h.is_noval(h.getp(paging, "next"))) {
                    h.setp(paging, "next", next);
                }
            }
            if (!own_cursor) {
                for ([_][]const u8{ "next_cursor", "cursor", "nextCursor" }) |key| {
                    const cursor = h.getp(body, key);
                    if (!h.is_noval(cursor)) h.setp(paging, "cursor", cursor);
                }
            }
            if (h.is_noval(h.getp(paging, "nextPage"))) {
                var np = h.getp(body, "nextPage");
                if (h.is_noval(np)) np = h.getp(body, "next_page");
                switch (np) {
                    .integer, .float, .string => h.setp(paging, "nextPage", np),
                    else => {},
                }
            }
            if (h.is_noval(h.getp(parts, "more"))) {
                for ([_][]const u8{ "has_more", "hasMore" }) |key| {
                    const has_more = h.get_bool(body, key) orelse continue;
                    h.setp(paging, "hasMore", h.vbool(has_more));
                    explicit_more = true;
                }
            }
        }

        // A link to another origin is recorded, never followed, and ends the walk.
        const base: []const u8 = if (ctx.spec) |sp| sp.base else switch (option.option(ctx, option.entry("base"))) {
            .string => |b| b,
            else => "",
        };
        if (ctx.spec) |sp| {
            const raw = h.getp(paging, "next");
            if (raw == .string) h.setp(paging, "next", h.vstr(resolve(raw.string, sp.url)));
        }
        const link = h.getp(paging, "next");
        if (link == .string and foreign(link.string, base)) {
            h.setp(paging, "foreign", link);
            h.setp(paging, "next", h.vnull());
        }

        // Cursor presence only INFERS another page. When the server stated
        // the answer outright — relay's `hasNextPage: false`, or a body
        // `hasMore` — that wins: a final page normally carries both an end
        // cursor and hasNextPage false, and inferring from the cursor there
        // would send the caller back for a page that does not exist, forever.
        if (!explicit_more and (h.get_bool(paging, "hasMore") orelse false) != true and
            (!h.is_noval(h.getp(paging, "next")) or
                !h.is_noval(h.getp(paging, "cursor")) or
                !h.is_noval(h.getp(paging, "nextPage"))))
        {
            h.setp(paging, "hasMore", h.vbool(true));
        }

        if (!h.is_noval(h.getp(paging, "foreign")) and h.is_noval(h.getp(paging, "cursor")) and
            h.is_noval(h.getp(paging, "nextPage")))
        {
            h.setp(paging, "hasMore", h.vbool(false));
        }

        result.paging = paging;
        self.last = paging;

        // `.object` is a *MapRef, so the caller's map is refilled in place; a
        // fresh map on ctrl never reaches the caller.
        if (ctx.ctrl.paging == .object) {
            const shared = ctx.ctrl.paging.object;
            shared.data.clearRetainingCapacity();
            var it = paging.object.iterator();
            while (it.next()) |kv| h.setp(ctx.ctrl.paging, kv.key_ptr.*, kv.value_ptr.*);
        } else {
            ctx.ctrl.paging = paging;
        }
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
        if (std.mem.eql(u8, name, "PreRequest")) {
            self.pre_request(ctx);
        } else if (std.mem.eql(u8, name, "PreResult")) {
            self.pre_result(ctx);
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
