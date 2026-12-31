// Pagination support for list operations (mirrors go feature/paging_feature.go
// / rust feature/paging.rs). On the way out (PreRequest) it stamps page/limit
// (or a cursor) into the request query; on the way back (PreResult) it reads
// the server's pagination signals — a `Link: rel="next"` header,
// `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case forms
// too) — and records them on `result.paging` and the caller's ctrl paging. A per-call cursor/page from ctrl takes priority (used by
// auto-iteration). Parameter names (`pageParam`, `limitParam`, `cursorParam`)
// and the start page (`startPage`) are the model's where no option sets them.

const std = @import("std");
const h = @import("../core/helpers.zig");
const types = @import("../core/types.zig");
const sup = @import("support.zig");
const origin = @import("../utility/origin.zig");

const Value = h.Value;
const Context = types.Context;
const Feature = types.Feature;
const Spec = @import("../core/spec.zig").Spec;

// What the next page can be asked for with, best first.
const PARTS = [_][]const u8{ "cursor", "next", "nextPage" };

// The places of a next page in a body. A body with one of them, even an empty
// one, says there whether a page follows, and its counts are not read.
const PLACES = [_][]const u8{
    "next",     "cursor",    "nextCursor", "next_cursor",
    "nextPage", "next_page", "hasMore",    "has_more",
};

const PAGES = [_][]const u8{
    "totalPages", "total_pages", "pageCount", "page_count", "lastPage",
    "last_page",  "numPages",    "num_pages", "pages",
};

const SIZES = [_][]const u8{
    "pageSize",     "page_size",      "perPage", "per_page",
    "itemsPerPage", "items_per_page", "limit",
};

fn lowerAlloc(s: []const u8) []const u8 {
    const buf = h.A().alloc(u8, s.len) catch return s;
    return std.ascii.lowerString(buf, s);
}

// Extract the URL of the `rel="next"` entry from a Link header value. The URL
// may hold a comma.
fn link_next(link: []const u8) ?[]const u8 {
    var rest = link;
    while (std.mem.indexOfScalar(u8, rest, '<')) |open| {
        const close = std.mem.indexOfScalarPos(u8, rest, open, '>') orelse return null;
        const end = std.mem.indexOfScalarPos(u8, rest, close, '<') orelse rest.len;
        const params = lowerAlloc(rest[close..end]);
        if (std.mem.indexOf(u8, params, "rel=\"next\"") != null or std.mem.indexOf(u8, params, "rel=next") != null) {
            return rest[open + 1 .. close];
        }
        rest = rest[end..];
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

fn foreign(ctx: *Context, link: []const u8) bool {
    return origin_len(link) > 0 and !origin.api_origin(ctx, link, h.vnull());
}

// The operation's own origin, on a request that followed a link.
fn home(ctx: *Context) []const u8 {
    return h.get_str(ctx.out_val("paging"), "origin") orelse "";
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
// the link, by hand: the standard library has no resolver. A link on the
// operation's own origin, which a followed request passes as own, comes back as
// its path and query, any other whole; an absolute link is left as it is.
fn resolve(link0: []const u8, url: []const u8, own: []const u8) []const u8 {
    if (url.len == 0 or has_scheme(link0)) return link0;
    var link = link0[0..(std.mem.indexOfScalar(u8, link0, '#') orelse link0.len)];
    const on = origin_len(url);
    var to = url[0..on];
    if (std.mem.startsWith(u8, link, "//")) {
        const scheme = url[0 .. std.mem.indexOfScalar(u8, to, ':') orelse 0];
        const end = std.mem.indexOfAnyPos(u8, link, 2, "/?") orelse link.len;
        to = std.mem.concat(h.A(), u8, &.{ if (scheme.len > 0) scheme else "http", ":", link[0..end] }) catch return link0;
        link = if (end < link.len and link[end] == '/') link[end..] else std.mem.concat(h.A(), u8, &.{ "/", link[end..] }) catch return link0;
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
    const at_home = if (on == 0 or own.len == 0) origin.origin_of(url) else own;
    if (std.mem.eql(u8, at_home, origin.origin_of(to))) to = "";
    if (query) |q| return std.mem.concat(h.A(), u8, &.{ to, lead, path, "?", q }) catch link0;
    return std.mem.concat(h.A(), u8, &.{ to, lead, path }) catch link0;
}

const Split = struct { path: []const u8, pairs: []const [2][]const u8 };

// A URL's path as it is written, and the pairs of its query decoded.
fn split(text: []const u8) Split {
    var rest = text[origin_len(text)..];
    if (std.mem.indexOfScalar(u8, rest, '#')) |hash| rest = rest[0..hash];
    const asks = std.mem.indexOfScalar(u8, rest, '?');
    const path = if (asks) |m| rest[0..m] else rest;
    const rawquery = if (asks) |m| rest[m + 1 ..] else "";

    var pairs: std.ArrayList([2][]const u8) = .empty;
    var it = std.mem.splitScalar(u8, rawquery, '&');
    while (it.next()) |pair| {
        if (pair.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse pair.len;
        const val = if (eq < pair.len) pair[eq + 1 ..] else "";
        pairs.append(h.A(), .{ unescape(pair[0..eq]), unescape(val) }) catch {};
    }
    return .{ .path = path, .pairs = pairs.items };
}

// The request goes to the link's path and query, on its base's origin unless
// the link names another of the API's. A name that the link repeats holds a
// list.
fn follow(sp: *Spec, next: []const u8) void {
    const link = split(next);
    const query = h.omap();
    for (link.pairs) |pair| {
        const held = h.getp(query, pair[0]);
        const text = h.vstr(pair[1]);
        if (held == .array) {
            held.array.append(text) catch {};
        } else {
            h.setp(query, pair[0], if (h.is_noval(held)) text else h.ja(&.{ held, text }));
        }
    }
    for (sp.authquery) |key| {
        h.setp(query, key, h.getp(sp.query, key));
    }

    const other = origin.origin_of(next);
    const same_origin = other.len == 0 or std.mem.eql(u8, other, origin.origin_of(sp.base));
    sp.base = if (same_origin) sp.base[0..origin_len(sp.base)] else other;
    sp.prefix = "";
    sp.path = link.path;
    sp.suffix = "";
    sp.followed = true;
    sp.query = query;
}

// Where the model says a list on this point puts the parts of a page.
fn form(point: Value) Value {
    return h.getpath(&.{ "transform", "page" }, point);
}

// What the answer holds at a path the model writes between backticks. The last
// name can hold dots, as `@odata.nextLink` does.
fn at(answer: Value, path: Value) Value {
    if (path != .string or path.string.len == 0) return h.vnull();
    var rest: []const u8 = std.mem.replaceOwned(u8, h.A(), path.string, "`", "") catch return h.vnull();
    var held = answer;
    while (h.is_noval(h.getp(held, rest))) {
        const dot = std.mem.indexOfScalar(u8, rest, '.') orelse break;
        held = h.getp(held, rest[0..dot]);
        rest = rest[dot + 1 ..];
    }
    return h.getp(held, rest);
}

// A link, a page number or a count is text or a number. A last page often holds
// blank text where the others hold a cursor.
fn mark(val: Value) Value {
    return switch (val) {
        .string => |s| if (std.mem.trim(u8, s, &std.ascii.whitespace).len > 0) val else h.vnull(),
        .integer, .float, .number_string => val,
        else => h.vnull(),
    };
}

fn text_eq(x: Value, y: Value) bool {
    return std.mem.eql(u8, h.scalar_str(x), h.scalar_str(y));
}

// What stands for a next page. A scan that is over holds 0 there.
fn onward(val: Value) Value {
    return if (text_eq(val, h.vstr("0"))) h.vnull() else mark(val);
}

// A whole number, or text of digits alone, else -1.
fn whole(val: Value) i64 {
    const text = h.scalar_str(mark(val));
    if (text.len == 0 or text.len > 18) return -1;
    for (text) |c| {
        if (!std.ascii.isDigit(c)) return -1;
    }
    return std.fmt.parseInt(i64, text, 10) catch -1;
}

// What an answer says of a page after this one, else what was said before.
fn flag(val: Value, before: ?bool) ?bool {
    return if (val == .bool) val.bool else before;
}

// The link a value holds. HAL writes one as an object.
fn link_of(val: Value, mode: []const u8) ?[]const u8 {
    if (val == .object) {
        for ([_][]const u8{ "href", "url", "uri" }) |key| {
            const text = mark(h.getp(val, key));
            if (text == .string) return text.string;
        }
        return null;
    }
    const next = onward(val);
    return if (is_link(next, mode)) next.string else null;
}

fn is_graphql(point: Value) bool {
    return std.mem.eql(u8, h.get_str(point, "kind") orelse "", "graphql");
}

fn has(val: Value, key: []const u8) bool {
    return val == .object and val.object.get(key) != null;
}

// A part that is none leaves no key in the record.
fn put(paging: Value, key: []const u8, val: Value) void {
    if (h.is_noval(val)) h.del_prop(paging, h.vstr(key)) else h.setp(paging, key, val);
}

fn count(parts: Value, answer: Value, part: []const u8, names: []const []const u8) i64 {
    const path = h.getp(parts, part);
    if (!h.is_noval(path)) return whole(at(answer, path));
    for (names) |key| {
        const n = whole(h.getp(h.getp(answer, "body"), key));
        if (n >= 0) return n;
    }
    return -1;
}

fn str_less(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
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
    for ([_]Value{ h.getpath(&.{ "args", "query" }, point), h.getpath(&.{ "graphql", "vars" }, point) }) |args| {
        if (args != .array) continue;
        for (args.array.data.items) |arg| {
            for ([_][]const u8{ "name", "orig" }) |key| {
                const said = h.get_str(arg, key) orelse continue;
                if (std.mem.eql(u8, said, name)) return true;
            }
        }
    }
    return false;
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

        // A per-call cursor/page from ctrl takes priority (auto-iteration).
        const paging = ctx.ctrl.paging;

        // GraphQL paginates through operation VARIABLES, not the query
        // string. This hook runs after make_spec, so spec.body already holds
        // the { query, variables } envelope, and before make_fetch_def
        // serialises it.
        if (is_graphql(ctx.point)) {
            self.graphql_pre_request(ctx, paging);
            return;
        }

        const next = h.getp(paging, "next");
        const linked = next == .string and !foreign(ctx, next.string);
        const part: []const u8 = for (self.order(ctx.point)) |one| {
            const held = if (std.mem.eql(u8, one, "next")) linked else !h.is_noval(h.getp(paging, one));
            if (held) break one;
        } else "";

        if (std.mem.eql(u8, part, "cursor")) {
            const name = self.param(ctx.point, part);
            h.setp(place(sp, ctx.point, name), name, h.getp(paging, "cursor"));
        } else if (std.mem.eql(u8, part, "next")) {
            ctx.out_set("paging", .{ .val = h.jo(&.{.{ "origin", h.vstr(origin.origin_of(sp.base)) }}) });
            follow(sp, next.string);
        } else {
            // A record written back by pre_result holds the page just fetched
            // as "page" and the one to fetch as "nextPage", so nextPage wins.
            const page_param = self.param(ctx.point, "nextPage");
            var page = h.getp(paging, "nextPage");
            if (h.is_noval(page)) page = h.getp(paging, "page");
            if (h.is_noval(page)) page = self.first_page(ctx.point);
            fill(sp, ctx.point, page_param, page);
        }

        if (!h.is_noval(h.getp(self.options, "limit"))) {
            const limit_param = self.param(ctx.point, "limit");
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

    // What a route calls a part: an option's name for it, else the model's.
    fn param(self: *PagingFeature, point: Value, part: []const u8) []const u8 {
        const is_cursor = std.mem.eql(u8, part, "cursor");
        const is_page = std.mem.eql(u8, part, "nextPage");
        if (is_cursor and is_graphql(point)) return sup.fopt_str(self.options, "afterVar", "after");
        const kind: []const u8 = if (is_page) "page" else part;
        const key: []const u8 = if (is_page) "pageParam" else if (is_cursor) "cursorParam" else "limitParam";
        return sup.fopt_str(self.options, key, sup.fopt_str(h.getp(form(point), "param"), kind, kind));
    }

    fn start_page(self: *PagingFeature, point: Value) i64 {
        return sup.fopt_int(self.options, "startPage", sup.fopt_int(form(point), "start", 1));
    }

    // The number that asks for the first page, where the route declares one or
    // an option does. Else none, as a server may refuse what it does not declare.
    fn first_page(self: *PagingFeature, point: Value) Value {
        const cursor = !h.is_noval(h.getp(form(point), "cursor")) or
            declares(point, self.param(point, "cursor"));
        const set = !h.is_noval(h.getp(self.options, "pageParam")) or
            !h.is_noval(h.getp(self.options, "startPage"));
        const asks = declares(point, self.param(point, "nextPage")) or (set and !cursor);
        return if (asks) h.vnum(self.start_page(point)) else h.vnull();
    }

    // The parts a route can be asked with, best first. A link holds its own
    // request, and a server may ignore a name that its route does not declare.
    fn order(self: *PagingFeature, point: Value) []const []const u8 {
        const out = h.A().alloc([]const u8, PARTS.len) catch return &PARTS;
        var n: usize = 0;
        for ([_]bool{ true, false }) |first| {
            for (PARTS) |part| {
                const is_cursor = std.mem.eql(u8, part, "cursor");
                const known = std.mem.eql(u8, part, "next") or declares(point, self.param(point, part));
                if (known != first or (is_graphql(point) and !(is_cursor and known))) continue;
                out[n] = part;
                n += 1;
            }
        }
        return out[0..n];
    }

    // The pairs of a URL's query in order, without the credential and with the
    // page size a followed link is given, then its path and its origin.
    fn own(self: *PagingFeature, sp: *Spec, point: Value, text: []const u8, at_home: []const u8) []const []const u8 {
        const url = split(text);
        const limit_param = self.param(point, "limit");
        const limit = h.vnum(sup.fopt_int(self.options, "limit", 0));
        var sized = h.is_noval(h.getp(self.options, "limit"));
        var out: std.ArrayList([]const u8) = .empty;
        pairs: for (url.pairs) |pair| {
            if (std.mem.eql(u8, pair[0], limit_param)) sized = true;
            for (sp.authquery) |key| {
                if (std.mem.eql(u8, pair[0], key)) continue :pairs;
            }
            out.append(h.A(), std.mem.join(h.A(), "=", &pair) catch "") catch {};
        }
        if (!sized) {
            out.append(h.A(), std.mem.join(h.A(), "=", &.{ limit_param, h.scalar_str(limit) }) catch "") catch {};
        }
        std.mem.sort([]const u8, out.items, {}, str_less);
        out.append(h.A(), std.mem.trimStart(u8, url.path, "/")) catch {};
        const named = origin.origin_of(text);
        out.append(h.A(), if (named.len > 0) named else at_home) catch {};
        return out.items;
    }

    // Whether following a link would send the request just answered once more.
    fn repeats(self: *PagingFeature, ctx: *Context, link: []const u8) bool {
        const sp = ctx.spec orelse return false;
        if (sp.url.len == 0) return false;
        const held = home(ctx);
        const at_home = if (held.len > 0) held else origin.origin_of(sp.url);
        const was = self.own(sp, ctx.point, sp.url, at_home);
        const now = self.own(sp, ctx.point, link, at_home);
        if (was.len != now.len) return false;
        for (was, now) |x, y| {
            if (!std.mem.eql(u8, x, y)) return false;
        }
        return true;
    }

    fn asked(self: *PagingFeature, ctx: *Context, part: []const u8) Value {
        const sp = ctx.spec orelse return h.vnull();
        const key = self.param(ctx.point, part);
        if (is_graphql(ctx.point)) return h.getp(h.getp(sp.body, "variables"), key);
        const inside = sp.body == .object and in_body(ctx.point, key);
        return h.getp(if (inside) sp.body else sp.query, key);
    }

    // Whether a part holds what the request just answered was asked for with.
    fn same(self: *PagingFeature, ctx: *Context, part: []const u8, val: Value) bool {
        if (std.mem.eql(u8, part, "next") and val == .string) return self.repeats(ctx, val.string);
        const was = self.asked(ctx, part);
        return !h.is_noval(was) and !h.is_noval(val) and text_eq(was, val);
    }

    // The walk goes on with the first part that asks for something new, else
    // with the cursor of a scroll. A part that comes before it leaves the
    // record.
    fn advance(self: *PagingFeature, ctx: *Context, paging: Value) void {
        const parts = self.order(ctx.point);
        var found: ?usize = null;
        for (parts, 0..) |part, n| {
            const val = h.getp(paging, part);
            if (found == null and !h.is_noval(val) and !self.same(ctx, part, val)) found = n;
        }
        const scroll = !h.is_noval(h.getp(paging, "cursor")) and
            declares(ctx.point, self.param(ctx.point, "cursor"));
        for (parts, 0..) |part, n| {
            if (found == null and scroll and std.mem.eql(u8, part, "cursor")) found = n;
        }
        h.setp(paging, "hasMore", h.vbool(found != null));
        if (found) |n| {
            for (parts[0..n]) |part| put(paging, part, h.vnull());
        } else {
            h.setp(paging, "unreachable", h.vbool(true));
        }
    }

    // The page after the one asked for, on a route that takes a page number.
    fn page_after(self: *PagingFeature, ctx: *Context) ?i64 {
        if (is_graphql(ctx.point) or !declares(ctx.point, self.param(ctx.point, "nextPage"))) return null;
        const was = h.omap();
        num(self.asked(ctx, "nextPage"), was, "page");
        return (h.get_i64(was, "page") orelse return null) + 1;
    }

    // Whether the counts in an answer leave a page after this one: the number
    // of pages, else a page's size and the total.
    fn counts(self: *PagingFeature, ctx: *Context, answer: Value, paging: Value) bool {
        const parts = form(ctx.point);
        const headers = h.getp(answer, "headers");
        const after = self.page_after(ctx) orelse return false;
        for ([_][]const u8{ "cursor", "next", "more" }) |part| {
            if (!h.is_noval(h.getp(parts, part))) return false;
        }
        for ([_][]const u8{ "link", "x-next-page" }) |key| {
            if (sup.fheader_get(headers, key) != null) return false;
        }
        for (PLACES) |key| {
            if (has(h.getp(answer, "body"), key)) return false;
        }

        const n = after - self.start_page(ctx.point);
        const pages = count(parts, answer, "pages", &PAGES);
        if (pages >= 0) return n < pages;
        const size: f64 = @floatFromInt(count(parts, answer, "size", &SIZES));
        const total = h.get_f64(paging, "totalCount") orelse 0;
        return size > 0 and @as(f64, @floatFromInt(n)) * size < total;
    }

    // Text or a number, and an object or a list too where the body carries it.
    fn cursor_of(self: *PagingFeature, point: Value, val: Value) Value {
        const node = (val == .object or val == .array) and !h.is_empty(val);
        return if (node and in_body(point, self.param(point, "cursor"))) val else onward(val);
    }

    // Whether a number in `next` is that of a page: the route takes one, and no
    // cursor.
    fn by_number(self: *PagingFeature, point: Value) bool {
        return !std.mem.eql(u8, sup.fopt_str(self.options, "next", "auto"), "cursor") and
            declares(point, self.param(point, "nextPage")) and !declares(point, self.param(point, "cursor"));
    }

    fn read(self: *PagingFeature, ctx: *Context, empty: bool) void {
        if (!self.active or !self.is_list(ctx)) return;
        const result = ctx.result orelse return;

        const headers = result.headers;
        const body = result.body;

        // The parts of a page the model finds in the answer. Each is read at
        // its path alone, and the others under their usual names in the body.
        const parts = form(ctx.point);
        const own_cursor = !h.is_noval(h.getp(parts, "cursor"));
        const own_next = !h.is_noval(h.getp(parts, "next"));
        const own_more = !h.is_noval(h.getp(parts, "more"));
        const answer = h.jo(&.{ .{ "headers", headers }, .{ "body", body } });

        const paging = h.omap();
        h.setp(paging, "hasMore", h.vbool(false));
        header_num(headers, "x-page", paging, "page");
        num(at(answer, h.getp(parts, "total")), paging, "totalCount");
        header_num(headers, "x-total-count", paging, "totalCount");
        header_num(headers, "x-next-page", paging, "nextPage");
        put(paging, "nextPage", onward(h.getp(paging, "nextPage")));

        // Link: <...>; rel="next"
        if (sup.fheader_get(headers, "link")) |lv| {
            if (lv == .string) {
                if (link_next(lv.string)) |next| {
                    put(paging, "next", mark(h.vstr(next)));
                }
            }
        }

        // Whether another page follows, where the answer states it.
        var explicit_more: ?bool = null;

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
                put(paging, "cursor", mark(getpath_dotted(cursorpath, conn)));
            }

            const morepath = h.get_str(page, "more") orelse "";
            if (morepath.len != 0) {
                explicit_more = flag(getpath_dotted(morepath, conn), explicit_more);
            }
        }

        // A `next` is a link, the number of a page, a cursor, or whether one
        // follows.
        const mode = sup.fopt_str(self.options, "next", "auto");
        const held = if (own_next) at(answer, h.getp(parts, "next")) else h.getp(body, "next");
        const next = self.cursor_of(ctx.point, held);
        if (link_of(held, mode)) |href| {
            if (own_next or h.is_noval(h.getp(paging, "next"))) h.setp(paging, "next", h.vstr(href));
        } else if (whole(next) >= 0 and self.by_number(ctx.point)) {
            if (h.is_noval(h.getp(paging, "nextPage"))) h.setp(paging, "nextPage", h.vnum(whole(next)));
        } else if (!h.is_noval(next)) {
            h.setp(paging, "cursor", next);
        }
        if (own_cursor) {
            put(paging, "cursor", self.cursor_of(ctx.point, at(answer, h.getp(parts, "cursor"))));
        }
        explicit_more = flag(if (own_more) at(answer, h.getp(parts, "more")) else held, explicit_more);

        // Body-level signals; snake_case forms are read first so camelCase wins.
        if (body == .object) {
            if (!own_cursor) {
                // Beside a next cursor, even an empty one, `cursor` names the
                // page at hand.
                const beside = has(body, "nextCursor") or has(body, "next_cursor");
                const names: []const []const u8 = if (beside) &.{ "next_cursor", "nextCursor" } else &.{"cursor"};
                for (names) |key| {
                    const cursor = self.cursor_of(ctx.point, h.getp(body, key));
                    if (!h.is_noval(cursor)) h.setp(paging, "cursor", cursor);
                }
            }
            var np = onward(h.getp(body, "nextPage"));
            if (h.is_noval(np)) np = onward(h.getp(body, "next_page"));
            const along = if (whole(np) < 0)
                link_of(h.getp(body, "nextPage"), mode) orelse link_of(h.getp(body, "next_page"), mode)
            else
                null;
            if (along) |href| {
                if (!own_next and h.is_noval(h.getp(paging, "next"))) h.setp(paging, "next", h.vstr(href));
            } else if (h.is_noval(h.getp(paging, "nextPage"))) {
                put(paging, "nextPage", np);
            }
            if (!own_more) {
                for ([_][]const u8{ "has_more", "hasMore" }) |key| {
                    explicit_more = flag(h.getp(body, key), explicit_more);
                }
            }
        }

        // A link to an origin that is not the API's is recorded, never
        // followed, and ends the walk.
        if (ctx.spec) |sp| {
            const raw = h.getp(paging, "next");
            if (raw == .string) h.setp(paging, "next", h.vstr(resolve(raw.string, sp.url, home(ctx))));
        }
        const link = h.getp(paging, "next");
        if (link == .string and foreign(ctx, link.string)) {
            h.setp(paging, "foreign", link);
            put(paging, "next", h.vnull());
        }

        // An unchanged cursor is no next one where no record came with it, or
        // where the link that was followed held it.
        const followed = if (ctx.spec) |sp| sp.followed else false;
        if ((empty or followed) and self.same(ctx, "cursor", h.getp(paging, "cursor"))) {
            put(paging, "cursor", h.vnull());
        }

        // What the server states wins over what a cursor implies: a last page
        // normally carries both an end cursor and `hasNextPage: false`.
        var given = has(paging, "foreign");
        for (PARTS) |part| given = given or has(paging, part);
        if (explicit_more orelse (given or (!empty and self.counts(ctx, answer, paging)))) {
            if (!given) {
                if (self.page_after(ctx)) |after| h.setp(paging, "nextPage", h.vnum(after));
            }
            self.advance(ctx, paging);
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
            self.read(ctx, false);
        } else if (std.mem.eql(u8, name, "PreDone")) {
            // Only now are the records of a page unwrapped, and one without
            // any ends a scroll.
            const result = ctx.result orelse return;
            if (!h.is_noval(result.paging) and result.resdata == .array and h.is_empty(result.resdata)) {
                self.read(ctx, true);
            }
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
