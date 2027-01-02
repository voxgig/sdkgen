# ProjectName SDK paging feature

from __future__ import annotations
import re
from urllib.parse import unquote_plus, urljoin, urlsplit, urlunsplit

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.utility.origin import api_origin, origin_of
from projectname_sdk.utility.plain import digits_number, wire_text

from projectname_sdk.feature.base_feature import ProjectNameBaseFeature


_ORIGIN = re.compile(r"^[a-z][a-z0-9+.-]*://[^/?#]*", re.IGNORECASE)


# Under the `next` option's default, a URL or an absolute path is a link and
# anything else a cursor; `cursor` and `url` pin the reading.
def _is_link(nxt, mode):
    if not isinstance(nxt, str):
        return False
    return "url" == mode or ("cursor" != mode and (
        _ORIGIN.match(nxt) is not None or nxt.startswith("/")))


def _origin(text):
    m = _ORIGIN.match(text) if isinstance(text, str) else None
    return m.group(0).lower() if m else ""


def _foreign(ctx, link):
    return "" != _origin(link) and not api_origin(ctx, link)


_SCHEME = re.compile(r"^[a-z][a-z0-9+.-]*:", re.IGNORECASE)


# RFC 3986 reference resolution against the URL of the request that
# returned the link. A link on the operation's own origin, which a followed
# request passes as own, comes back as its path and query, any other whole;
# an absolute link is left as the server wrote it.
def _resolve(link, url, own=None):
    if not isinstance(url, str) or "" == url or _SCHEME.match(link):
        return link
    try:
        frm = urlsplit(url)
        # urljoin drops the empty segments of a path it merges, so it is given the whole path.
        whole = link if link[:1] in ("", "/", "?", "#") else \
            "/." + frm.path.rpartition("/")[0] + "/" + link
        out = urlsplit(urljoin(url, whole))
    except ValueError:
        return link
    whole = urlunsplit((out.scheme, out.netloc, out.path, out.query, ""))
    home = (out.scheme, out.netloc) == (frm.scheme, frm.netloc)
    if "" != frm.netloc and own:
        home = origin_of(whole) == own
    if home:
        return out.path + ("?" + out.query if out.query else "")
    return whole


# A URL's path as it is written, and the pairs of its query decoded.
def _split(url):
    origin = _ORIGIN.match(url)
    rest = url[origin.end():] if origin else url
    path, _, rawquery = rest.split("#", 1)[0].partition("?")

    query = []
    for pair in rawquery.split("&"):
        if "" == pair:
            continue
        key, _, val = pair.partition("=")
        query.append((unquote_plus(key), unquote_plus(val)))
    return path, query


# The request goes to the link's path and query, on the SDK's own origin. A
# name that the link repeats holds a list.
def _follow(spec, nxt):
    path, pairs = _split(nxt)
    query: dict = {}
    for key, val in pairs:
        held = query.get(key)
        if isinstance(held, list):
            held.append(val)
        else:
            query[key] = val if held is None else [held, val]
    for key in (spec.authquery or []):
        query[key] = spec.query.get(key)

    origin = _ORIGIN.match(str(spec.base or ""))
    other = origin_of(nxt)
    spec.base = other if "" != other and other != origin_of(str(spec.base or "")) else \
        origin.group(0) if origin else ""
    spec.prefix = ""
    spec.path = path
    spec.suffix = ""
    spec.followed = True
    spec.query = query


# Where the model says a list on this point puts the parts of a page.
def _form(point):
    form = vs.getpath(point, "transform.page")
    return form if isinstance(form, dict) else {}


# What the answer holds at a path the model writes between backticks. The last
# name can hold dots, as `@odata.nextLink` does.
def _at(result, path):
    if not isinstance(path, str):
        return None
    held = {"headers": result.headers, "body": result.body}
    rest = path.replace("`", "")
    while vs.getprop(held, rest, None) is None and "." in rest:
        name, _, rest = rest.partition(".")
        held = vs.getprop(held, name, None)
    return vs.getprop(held, rest, None)


# A last page often holds blank text where the others hold a cursor.
def _none(val):
    return val is None or (isinstance(val, str) and "" == val.strip())


# A link, a page number or a count is text or a number.
def _mark(val):
    if isinstance(val, bool) or not isinstance(val, (int, float, str)) or _none(val):
        return None
    return val


# What stands for a next page. A scan that is over holds 0 there.
def _next(val):
    mark = _mark(val)
    return None if mark in (0, "0") else mark


def _whole(val):
    return re.fullmatch("[0-9]+", wire_text(_mark(val))) is not None


# The link a value holds. HAL writes one as an object.
def _link(val, mode):
    if isinstance(val, dict):
        return next((text for text in (val.get("href"), val.get("url"), val.get("uri"))
                     if isinstance(text, str) and not _none(text)), None)
    return _next(val) if _is_link(_next(val), mode) else None


# Where a name travels: in the body where the route's body declares it, else
# in the query.
def _place(ctx, name):
    spec = ctx.spec
    if not _in_body(ctx.point, name):
        return spec.query
    if spec.body is None:
        spec.body = {}
    return spec.body if isinstance(spec.body, dict) else spec.query


def _fill(ctx, name, val):
    place = _place(ctx, name)
    if val is not None and place.get(name) is None:
        place[name] = val


def _in_body(point, name):
    fields = vs.getprop(point, "fields")
    return isinstance(fields, list) and name in fields


def _declares(point, name):
    args = [arg for path in ("args.query", "graphql.vars") for arg in vs.getpath(point, path) or []]
    return _in_body(point, name) or any(
        name in (vs.getprop(arg, "name"), vs.getprop(arg, "orig")) for arg in args)


# What the next page can be asked for with, best first.
_PARTS = ("cursor", "next", "nextPage")

# The places of a next page in a body. A body with one of them, even an empty
# one, says there whether a page follows, and its counts are not read.
_PLACES = ("next", "cursor", "nextCursor", "next_cursor", "nextPage", "next_page", "hasMore", "has_more")

_PAGES = ("totalPages", "total_pages", "pageCount", "page_count", "lastPage", "last_page",
          "numPages", "num_pages", "pages")

_SIZES = ("pageSize", "page_size", "perPage", "per_page", "itemsPerPage", "items_per_page", "limit")


# Pagination for list operations. PreRequest asks for the page that the caller's
# `ctrl.paging` names, or for the first one. PreResult reads what the answer says
# of the next page, in its headers and its body, and records it there and on
# `ctx.result.paging`, so that a program can list until `hasMore` is false.
class ProjectNamePagingFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "paging"
        self.active = True
        self.client = None
        self.options = {}

    def init(self, ctx, options):
        self.client = ctx.client
        self.options = options if isinstance(options, dict) else {}

        if self.options.get("active") is True:
            self.active = True
        else:
            self.active = False

    def PreRequest(self, ctx):
        if not self.active:
            return
        if not self._is_list(ctx):
            return
        spec = ctx.spec
        if spec is None:
            return
        if spec.query is None:
            spec.query = {}

        # A per-call cursor/page from ctrl takes priority (auto-iteration).
        paging = getattr(ctx.ctrl, "paging", None) if ctx.ctrl is not None else None
        if not isinstance(paging, dict):
            paging = {}

        # GraphQL paginates through operation VARIABLES, not the query
        # string. This hook runs after make_spec, so spec.body already holds
        # the { query, variables } envelope, and before make_fetch_def
        # serialises it.
        if "graphql" == vs.getprop(ctx.point, "kind"):
            self._graphql_pre_request(ctx, paging)
            return

        linked = isinstance(paging.get("next"), str) and not _foreign(ctx, paging["next"])
        part = next((part for part in self._order(ctx.point) if (
            linked if "next" == part else paging.get(part) is not None)), None)

        if "cursor" == part:
            name = self._name(ctx.point, part)
            _place(ctx, name)[name] = paging["cursor"]
        elif "next" == part:
            ctx.out["paging"] = {"origin": origin_of(str(spec.base or ""))}
            _follow(spec, paging["next"])
        else:
            # A record written back by PreResult holds the page just fetched
            # as "page" and the one to fetch as "nextPage", so nextPage wins.
            page_param = self._name(ctx.point, "nextPage")
            page = paging.get("nextPage")
            if page is None:
                page = paging.get("page")
            if page is None:
                page = self._first(ctx.point)
            _fill(ctx, page_param, page)

        _fill(ctx, self._name(ctx.point, "limit"), self.options.get("limit"))

    # Relay pagination: the cursor is the `after` variable (or whatever the
    # model named it), and the page size is `first`.
    def _graphql_pre_request(self, ctx, paging):
        body = ctx.spec.body
        if not isinstance(body, dict):
            return

        variables = body.get("variables")
        if not isinstance(variables, dict):
            variables = {}
            body["variables"] = variables

        after_var = self.options.get("afterVar") or "after"
        first_var = self.options.get("firstVar") or "first"

        # Only bind variables the operation actually declares, or the server
        # rejects the document.
        declared = set()
        varlist = vs.getpath(ctx.point, "graphql.vars")
        if isinstance(varlist, list):
            for v in varlist:
                name = vs.getprop(v, "name")
                if name is not None:
                    declared.add(name)

        if paging.get("cursor") is not None and after_var in declared:
            variables[after_var] = paging["cursor"]

        limit = self.options.get("limit")
        if (limit is not None and variables.get(first_var) is None
                and first_var in declared):
            variables[first_var] = limit

    def PreResult(self, ctx):
        self._read(ctx, False)

    # Only now are the records of a page unwrapped, and one without any ends a
    # scroll.
    def PreDone(self, ctx):
        result = ctx.result
        if getattr(result, "paging", None) is not None and [] == result.resdata:
            self._read(ctx, True)

    def _read(self, ctx, empty):
        if not self.active:
            return
        if not self._is_list(ctx):
            return
        result = ctx.result
        if result is None:
            return

        headers = result.headers or {}
        body = result.body

        # The parts of a page the model finds in the answer. Each is read at
        # its path alone, and the others under their usual names in the body.
        form = _form(ctx.point)

        paging = {
            "page": self._num(self._header(headers, "x-page")),
            "totalCount": self._num(self._header(headers, "x-total-count")),
            "nextPage": _next(self._num(self._header(headers, "x-next-page"))),
            "next": None,
            "cursor": None,
            "foreign": None,
            "hasMore": False,
        }
        if paging["totalCount"] is None:
            paging["totalCount"] = self._num(_mark(_at(result, form.get("total"))))

        # Link: <...>; rel="next"
        link = self._header(headers, "link")
        if link is not None:
            m = re.search(r'<([^>]+)>\s*;\s*rel="?next"?', str(link), re.IGNORECASE)
            if m:
                paging["next"] = _mark(m.group(1))

        # What states whether another page follows. The last one that does wins.
        explicit_more = []

        # Relay connections carry the cursor in pageInfo, at the path the
        # model recorded for this op.
        page = vs.getpath(ctx.point, "graphql.page")
        if isinstance(page, dict) and isinstance(body, dict):
            # `connpath` locates the connection object inside the response
            # envelope (data.<field>); the cursor/more paths are relative
            # to it.
            connpath = page.get("connpath")
            conn = body
            if isinstance(connpath, str) and "" != connpath:
                sub = vs.getpath(body, connpath)
                if sub is not None:
                    conn = sub

            cursorpath = page.get("cursor")
            if isinstance(cursorpath, str) and "" != cursorpath:
                paging["cursor"] = _mark(vs.getpath(conn, cursorpath))

            morepath = page.get("more")
            if isinstance(morepath, str) and "" != morepath:
                explicit_more.append(vs.getpath(conn, morepath))

        # A `next` is a link, the number of a page, a cursor, or whether one
        # follows.
        mode = self.options.get("next") or "auto"
        named = form.get("next") is not None
        held = _at(result, form["next"]) if named else vs.getprop(body, "next")
        nxt = self._cursor(ctx.point, held)
        href = _link(held, mode)
        if href is not None:
            paging["next"] = href if named else paging["next"] or href
        elif self._by_number(ctx.point, nxt):
            paging["nextPage"] = paging["nextPage"] or digits_number(wire_text(nxt))
        elif nxt is not None:
            paging["cursor"] = nxt
        if form.get("cursor") is not None:
            paging["cursor"] = self._cursor(ctx.point, _at(result, form["cursor"]))
        explicit_more.append(held if form.get("more") is None else _at(result, form["more"]))

        # Body-level signals; camelCase forms win over snake_case ones.
        if isinstance(body, dict):
            if form.get("cursor") is None:
                # Beside a next cursor, even an empty one, `cursor` names the
                # page at hand.
                beside = "nextCursor" in body or "next_cursor" in body
                for name in ("next_cursor", "nextCursor") if beside else ("cursor",):
                    cursor = self._cursor(ctx.point, body.get(name))
                    if cursor is not None:
                        paging["cursor"] = cursor
            page = _next(body.get("nextPage")) or _next(body.get("next_page"))
            href = None if _whole(page) else _link(body.get("nextPage"), mode) or _link(body.get("next_page"), mode)
            if href is None:
                paging["nextPage"] = paging["nextPage"] or page
            elif not named:
                paging["next"] = paging["next"] or href
            if form.get("more") is None:
                explicit_more += [body.get("has_more"), body.get("hasMore")]

        # A link to an origin that is not the API's is recorded, never
        # followed, and ends the walk.
        spec = ctx.spec
        if paging["next"] is not None and spec is not None:
            paging["next"] = _resolve(paging["next"], getattr(spec, "url", None),
                                      vs.getpath(ctx.out, "paging.origin"))
        if paging["next"] is not None and _foreign(ctx, paging["next"]):
            paging["foreign"] = paging["next"]
            paging["next"] = None

        # An unchanged cursor is no next one where no record came with it, or
        # where the link that was followed held it.
        if (empty or getattr(spec, "followed", False)) and self._same(ctx, "cursor", paging["cursor"]):
            paging["cursor"] = None

        # What the server states wins over what a cursor implies: a last page
        # normally carries both an end cursor and `hasNextPage: false`.
        given = any(paging[part] is not None for part in _PARTS + ("foreign",))
        follows = given or (not empty and self._counts(ctx, paging))
        if ([follows] + [flag for flag in explicit_more if isinstance(flag, bool)])[-1]:
            if not given:
                paging["nextPage"] = self._page_after(ctx)
            self._advance(ctx, paging)

        result.paging = paging

        ctrl = ctx.ctrl
        if ctrl is not None:
            # The Context shares the caller's paging dict by reference, so
            # refill it in place; a fresh dict on ctrl never reaches the caller.
            if isinstance(getattr(ctrl, "paging", None), dict):
                ctrl.paging.clear()
                ctrl.paging.update(paging)
            else:
                ctrl.paging = paging

        self.client._paging = {"last": paging}

    # The walk goes on with the first part that asks for something new, else
    # with the cursor of a scroll. A part that comes before it leaves the record.
    def _advance(self, ctx, paging):
        point = ctx.point
        order = self._order(point)
        given = [part for part in order if paging[part] is not None]
        fresh = [part for part in given if not self._same(ctx, part, paging[part])]
        scroll = [part for part in given
                  if "cursor" == part and _declares(point, self._name(point, part))]
        part = next(iter(fresh + scroll), None)
        paging["hasMore"] = part is not None
        if part is None:
            paging["unreachable"] = True
            return
        for before in order[:order.index(part)]:
            paging[before] = None

    # Text or a number, and an object or a list too where the body carries it.
    def _cursor(self, point, val):
        held = isinstance(val, (dict, list)) and 0 < len(val)
        return val if held and _in_body(point, self._name(point, "cursor")) else _next(val)

    # Whether a `next` is the number of a page: the route takes one, and no
    # cursor.
    def _by_number(self, point, nxt):
        return (_whole(nxt) and "cursor" != self.options.get("next")
                and _declares(point, self._name(point, "nextPage"))
                and not _declares(point, self._name(point, "cursor")))

    # The parts a route can be asked with, best first. A link holds its own
    # request, and a server may ignore a name that its route does not declare.
    def _order(self, point):
        def loose(part):
            return "next" != part and not _declares(point, self._name(point, part))
        if "graphql" == vs.getprop(point, "kind"):
            return [] if loose("cursor") else ["cursor"]
        return sorted(_PARTS, key=loose)

    # What a route calls a part: an option's name for it, else the model's.
    def _name(self, point, part):
        if "cursor" == part and "graphql" == vs.getprop(point, "kind"):
            return self.options.get("afterVar") or "after"
        kind = "page" if "nextPage" == part else part
        param = _form(point).get("param") or {}
        return self.options.get(kind + "Param") or param.get(kind) or kind

    def _start(self, point):
        starts = (self.options.get("startPage"), _form(point).get("start"), 1)
        return next(start for start in starts if start is not None)

    # The number that asks for the first page, where the route declares one or
    # an option does. Else none, as a server may refuse what it does not declare.
    def _first(self, point):
        def declares(part):
            return _declares(point, self._name(point, part))
        cursor = _form(point).get("cursor") is not None or declares("cursor")
        chosen = any(self.options.get(name) is not None for name in ("pageParam", "startPage"))
        return self._start(point) if declares("nextPage") or (chosen and not cursor) else None

    # Whether a part holds what the request just answered was asked for with.
    def _same(self, ctx, part, val):
        if "next" == part and val is not None:
            return self._repeats(ctx, val)
        asked = self._asked(ctx, part)
        return asked is not None and val is not None and wire_text(asked) == wire_text(val)

    def _asked(self, ctx, part):
        spec, point = ctx.spec, ctx.point
        if spec is None:
            return None
        name = self._name(point, part)
        body = spec.body if isinstance(spec.body, dict) else {}
        if "graphql" == vs.getprop(point, "kind"):
            return (body.get("variables") or {}).get(name)
        return (body if _in_body(point, name) else spec.query or {}).get(name)

    # The page after the one asked for, on a route that takes a page number.
    def _page_after(self, ctx):
        point = ctx.point
        if "graphql" == vs.getprop(point, "kind") or not _declares(
                point, self._name(point, "nextPage")):
            return None
        page = self._num(self._asked(ctx, "nextPage"))
        return None if page is None else page + 1

    # Whether the counts in an answer leave a page after this one: the number of
    # pages, else a page's size and the total.
    def _counts(self, ctx, paging):
        result = ctx.result
        form = _form(ctx.point)
        held = result.body if isinstance(result.body, dict) else {}
        after = self._page_after(ctx)
        if (after is None or any(form.get(part) is not None for part in ("cursor", "next", "more"))
                or any(name in held for name in _PLACES)
                or any(self._header(result.headers or {}, name) is not None
                       for name in ("link", "x-next-page"))):
            return False

        def count(part, names):
            place = form.get(part)
            vals = [held.get(name) for name in names] if place is None else [_at(result, place)]
            return next((digits_number(wire_text(val)) for val in vals if _whole(val)), None)

        asked = after - self._start(ctx.point)
        pages = count("pages", _PAGES)
        size = count("size", _SIZES) or 0
        return (0 < size and asked * size < (paging["totalCount"] or 0)) if pages is None else asked < pages

    # Whether following a link would send the request just answered once more,
    # with the credential and the page size a followed link is given.
    def _repeats(self, ctx, link):
        spec = ctx.spec
        url = getattr(spec, "url", None)
        if not isinstance(url, str) or "" == url:
            return False
        limit = self.options.get("limit")
        limit_param = self._name(ctx.point, "limit")
        home = vs.getpath(ctx.out, "paging.origin") or origin_of(url)

        def own(text):
            path, query = _split(text)
            if limit is not None and all(key != limit_param for key, _ in query):
                query.append((limit_param, wire_text(limit)))
            return origin_of(text) or home, path.lstrip("/"), sorted(
                pair for pair in query if pair[0] not in (spec.authquery or []))

        return own(link) == own(url)

    def _is_list(self, ctx):
        ops = self.options.get("ops")
        if ops is None:
            ops = ["list"]
        opname = ctx.op.name if ctx.op is not None else None
        return opname in ops

    def _header(self, headers, name):
        lower = name.lower()
        for key in headers:
            if str(key).lower() == lower:
                return headers[key]
        return None

    def _num(self, val):
        if _none(val):
            return None
        try:
            n = float(val)
        except (TypeError, ValueError):
            return None
        return int(n) if n.is_integer() else n
