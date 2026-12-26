# ProjectName SDK paging feature

from __future__ import annotations
import re
from urllib.parse import unquote_plus, urljoin, urlsplit, urlunsplit

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.utility.option import OPTION, option

from projectname_sdk.feature.base_feature import ProjectNameBaseFeature


# Pagination support for list operations. On the way out (PreRequest) it
# stamps page/limit (or a cursor) into the request query; on the way back
# (PreResult) it reads the server's pagination signals — a `Link:
# rel="next"` header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
# `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case forms
# too) — and records them on `ctx.result.paging` and the caller's ctrl paging. A per-call cursor/page supplied via ctrl
# paging takes priority (used by auto-iteration). Parameter names
# (`pageParam`/`limitParam`/`cursorParam`), `startPage` and page size
# (`limit`) are configurable.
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


def _foreign(link, base):
    origin = _origin(link)
    return "" != origin and origin != _origin(base)


_SCHEME = re.compile(r"^[a-z][a-z0-9+.-]*:", re.IGNORECASE)


# RFC 3986 reference resolution against the URL of the request that
# returned the link. A link on that URL's origin comes back as its path and
# query; an absolute link is left as the server wrote it.
def _resolve(link, url):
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
    if (out.scheme, out.netloc) == (frm.scheme, frm.netloc):
        return out.path + ("?" + out.query if out.query else "")
    return urlunsplit((out.scheme, out.netloc, out.path, out.query, ""))


# The request goes to the link's path and query, on the SDK's own origin.
def _follow(spec, nxt):
    link = _ORIGIN.match(nxt)
    rest = nxt[link.end():] if link else nxt
    rest = rest.split("#", 1)[0]
    path, _, rawquery = rest.partition("?")

    query = {}
    for pair in rawquery.split("&"):
        if "" == pair:
            continue
        key, _, val = pair.partition("=")
        query[unquote_plus(key)] = unquote_plus(val)
    for key in (spec.authquery or []):
        query[key] = spec.query.get(key)

    origin = _ORIGIN.match(str(spec.base or ""))
    spec.base = origin.group(0) if origin else ""
    spec.prefix = ""
    spec.path = path
    spec.suffix = ""
    spec.followed = True
    spec.query = query


# Where the model says a list on this point puts the parts of a page.
def _form(point):
    form = vs.getpath(point, "transform.page")
    return form if isinstance(form, dict) else {}


# What the answer holds at a path the model writes between backticks.
def _at(result, path):
    if not isinstance(path, str):
        return None
    return vs.getpath({"headers": result.headers, "body": result.body}, path.replace("`", ""))


# A cursor, a link or a count is text or a number. An empty text is none, as a
# last page's cursor often is.
def _mark(val):
    if isinstance(val, bool) or not isinstance(val, (int, float, str)) or "" == val:
        return None
    return val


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
    query = vs.getpath(point, "args.query")
    return _in_body(point, name) or any(
        name in (vs.getprop(arg, "name"), vs.getprop(arg, "orig"))
        for arg in (query if isinstance(query, list) else []))


# A route that takes or answers a cursor and declares no page number starts
# without one, since its server may refuse a parameter it does not declare.
def _by_cursor(point, cursor_param, page_param):
    return not _declares(point, page_param) and (
        _form(point).get("cursor") is not None or _declares(point, cursor_param))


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

        page_param = self.options.get("pageParam") or "page"
        limit_param = self.options.get("limitParam") or "limit"
        cursor_param = self.options.get("cursorParam") or "cursor"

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

        if paging.get("cursor") is not None:
            _place(ctx, cursor_param)[cursor_param] = paging["cursor"]
        elif isinstance(paging.get("next"), str) and not _foreign(paging["next"], spec.base):
            _follow(spec, paging["next"])
        else:
            # A record written back by PreResult holds the page just fetched
            # as "page" and the one to fetch as "nextPage", so nextPage wins.
            page = paging.get("nextPage")
            if page is None:
                page = paging.get("page")
            if page is None and not _by_cursor(ctx.point, cursor_param, page_param):
                page = self.options.get("startPage") or 1
            _fill(ctx, page_param, page)

        _fill(ctx, limit_param, self.options.get("limit"))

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
            "nextPage": self._num(self._header(headers, "x-next-page")),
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
                paging["next"] = m.group(1)

        # Set when the response states hasMore outright, rather than leaving
        # it to be inferred from the presence of a cursor.
        explicit_more = False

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
                cursor = vs.getpath(conn, cursorpath)
                if cursor is not None:
                    paging["cursor"] = cursor

            morepath = page.get("more")
            if isinstance(morepath, str) and "" != morepath:
                more = vs.getpath(conn, morepath)
                if isinstance(more, bool):
                    paging["hasMore"] = more
                    explicit_more = True

        mode = self.options.get("next") or "auto"
        nxt = _mark(_at(result, form.get("next")))
        if nxt is not None:
            paging["next" if _is_link(nxt, mode) else "cursor"] = nxt
        if form.get("cursor") is not None:
            paging["cursor"] = _mark(_at(result, form["cursor"]))
        more = _at(result, form.get("more"))
        if isinstance(more, bool):
            paging["hasMore"] = more
            explicit_more = True

        # Body-level signals; snake_case forms are read first so camelCase wins.
        if isinstance(body, dict):
            if form.get("next") is None and body.get("next") is not None:
                if _is_link(body["next"], mode):
                    paging["next"] = paging["next"] or body["next"]
                elif form.get("cursor") is None:
                    paging["cursor"] = body["next"]
            if form.get("cursor") is None:
                for name in ("next_cursor", "cursor", "nextCursor"):
                    if body.get(name) is not None:
                        paging["cursor"] = body[name]
            if paging["nextPage"] is None:
                np = body.get("nextPage")
                if np is None:
                    np = body.get("next_page")
                if isinstance(np, (int, float, str)) and not isinstance(np, bool):
                    paging["nextPage"] = np
            for name in ("has_more", "hasMore"):
                if form.get("more") is None and isinstance(body.get(name), bool):
                    paging["hasMore"] = body[name]
                    explicit_more = True

        # A link to another origin is recorded, never followed, and ends the walk.
        spec = ctx.spec
        base = spec.base if spec is not None else option(ctx, OPTION["base"])
        if paging["next"] is not None and spec is not None:
            paging["next"] = _resolve(paging["next"], getattr(spec, "url", None))
        if paging["next"] is not None and _foreign(paging["next"], base):
            paging["foreign"] = paging["next"]
            paging["next"] = None

        # Cursor presence only INFERS another page. When the server stated
        # the answer outright — relay's `hasNextPage: false`, or a body
        # `hasMore` — that wins: a final page normally carries both an end
        # cursor and hasNextPage false, and inferring from the cursor there
        # would send the caller back for a page that does not exist, forever.
        if not explicit_more:
            paging["hasMore"] = (paging["hasMore"]
                                 or paging["next"] is not None
                                 or paging["cursor"] is not None
                                 or paging["nextPage"] is not None)

        if (paging["foreign"] is not None and paging["cursor"] is None
                and paging["nextPage"] is None):
            paging["hasMore"] = False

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
        if val is None:
            return None
        try:
            n = float(val)
        except (TypeError, ValueError):
            return None
        return int(n) if n.is_integer() else n
