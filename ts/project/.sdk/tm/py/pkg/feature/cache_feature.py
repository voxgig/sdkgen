# ProjectName SDK cache feature

from __future__ import annotations
import hashlib
import hmac
import json
import marshal
import re
import secrets
import threading
import time

from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.core.helpers import copy_value
from projectname_sdk.utility.media import TextJson, has_body, header_value, is_json_media, json_text
from projectname_sdk.utility.origin import bare_of
from projectname_sdk.utility.plain import digits_number, header_text
from projectname_sdk.utility.transfer import cancel_body


SAFE_METHODS = ("GET", "HEAD")
UNSTORED = ("no-store", "private", "no-cache")
MAX_AGE = re.compile(r'^max-age\s*=\s*"?(\d+)"?$')


# Response caching for safe (read) requests, per client: see the features
# reference for the key, the write invalidation and the Cache-Control rules.
class ProjectNameCacheFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "cache"
        self.active = True
        self.client = None
        self.options = {}
        # The store, the total of its entries' sizes and the activity tracking
        # (mirrors the ts client._cache record) change under the lock.
        self._lock = threading.Lock()
        self.store = {}
        self._size = 0
        self.secret = b""

    def init(self, ctx, options):
        self.client = ctx.client
        self.options = options if isinstance(options, dict) else {}

        if self.options.get("active") is True:
            self.active = True
        else:
            self.active = False

        if not self.active:
            return

        self.store = {}
        self._size = 0
        self.secret = secrets.token_bytes(32)

        utility = ctx.utility
        inner = utility.fetcher

        # A request to another origin is not the API's to keep.
        def cache_fetcher(fctx, fullurl, fetchdef):
            if bare_of(fctx, fullurl, fetchdef) is not None:
                return inner(fctx, fullurl, fetchdef)
            return self._through(fctx, fullurl, fetchdef, inner)

        utility.fetcher = cache_fetcher

    def _through(self, ctx, url, fetchdef, inner):
        method = "GET"
        if isinstance(fetchdef, dict) and fetchdef.get("method") is not None:
            method = str(fetchdef.get("method")).upper()
        methods = self.options.get("methods")
        if methods is None:
            methods = ["GET"]

        if method not in methods:
            if method in SAFE_METHODS:
                return inner(ctx, url, fetchdef)
            try:
                return inner(ctx, url, fetchdef)
            finally:
                self._invalidate(url)

        # A link to a file is good for a while, and may be good once: a stored
        # one would answer the call that asks for a fresh one.
        if (getattr(ctx, "point", None) or {}).get("links") is not None:
            self._track("bypass")
            return inner(ctx, url, fetchdef)

        headers = fetchdef.get("headers") if isinstance(fetchdef, dict) else None
        key = method + " " + url + " " + self._digest(ctx, headers)
        now = self._now()
        with self._lock:
            hit = self.store.get(key)
            if hit is not None and hit["expiry"] <= now:
                self._drop(key)
                hit = None

        if hit is not None:
            self._track("hit")
            return self._replay(hit["snapshot"], self._body(hit["snapshot"])), None

        res, err = inner(ctx, url, fetchdef)

        ttl = 0
        if err is None and self._cacheable(res):
            ttl = cache_lifetime(res.get("headers"),
                                 5000 if self.options.get("ttl") is None else self.options.get("ttl"))

        if ttl > 0:
            given, read = None, res.get("json")
            told = isinstance(read, TextJson) and read.reads(res.get("body"))
            if callable(read) and has_body(res):
                try:
                    given = read()
                except Exception as failed:
                    # Not stored: the operation meets the failure.
                    self._track("bypass")
                    return {**res, "json": raiser(failed)}, None
            else:
                cancel_body(res)
            snapshot, data = self._snapshot(res, given, told)
            size = snapshot_size(snapshot)
            if size > self._size_max():
                self._track("bypass")
                return self._replay(snapshot, data), None
            with self._lock:
                self._put(key, {"expiry": now + ttl, "scope": url_scope(url),
                                "size": size, "snapshot": snapshot})
            self._track("miss")
            return self._replay(snapshot, data), None

        self._track("bypass")
        return res, err

    # A header that a feature writes anew for each call is no part of the request.
    def _digest(self, ctx, headers):
        percall = ctx.out.get("percall") or []
        pairs = []
        if isinstance(headers, dict):
            for name, val in headers.items():
                if val is not None and name not in percall:
                    pairs.append((str(name).lower(), header_text(name, val)))
        text = "".join(name + ":" + val + "\n" for name, val in sorted(pairs))
        return hmac.new(self.secret, text.encode("utf-8"), hashlib.sha256).hexdigest()

    def _invalidate(self, url):
        path = url_scope(url)
        collection = url_parent(path)
        with self._lock:
            for key in [k for k, e in self.store.items()
                        if scope_under(e["scope"], path) or e["scope"] == collection]:
                self._drop(key)

    # A body the transport could not read as JSON passes through, for the operation to report.
    def _cacheable(self, res):
        if not isinstance(res, dict) or res.get("unreadable") is True:
            return False
        status = res.get("status")
        if not isinstance(status, (int, float)) or isinstance(status, bool):
            return False
        text = res.get("body")
        if isinstance(text, str) and len(text) > self._size_max():
            return False
        # An answer that says when to ask again is none for the request that does.
        if 202 == status and "" != header_value(res.get("headers"), "retry-after"):
            return False
        return 200 <= status < 300 and self._json(res)

    # A body that declares another type than JSON passes by, unread.
    def _json(self, res):
        ctype = header_value(res.get("headers"), "content-type")
        return ctype == "" or is_json_media(ctype)

    # What the store keeps of a response, and the body of this answer. It keeps
    # the text where reading it gives what the answer's json gave, as a
    # transport may have told, else a copy of those values.
    def _snapshot(self, res, given, told):
        headers = {}
        raw = res.get("headers")
        if isinstance(raw, dict):
            for key, val in raw.items():
                headers[str(key).lower()] = val
        body = res.get("body")
        snapshot = {
            "status": res.get("status"),
            "statusText": res.get("statusText"),
            "headers": headers,
            "text": body if isinstance(body, str) else None,
            "url": res.get("url"),
            "empty": not has_body(res),
            "valued": False,
            "data": None,
        }
        if snapshot["text"] is not None:
            data = given if told else self._body(snapshot)
            if told or same_body(data, given):
                return snapshot, data
        snapshot["valued"], snapshot["data"] = True, copy_value(given)
        return snapshot, self._body(snapshot)

    # A body of one answer's own.
    def _body(self, snapshot):
        if snapshot["valued"]:
            return copy_value(snapshot["data"])
        try:
            return json.loads(json_text(snapshot["text"]))
        except Exception:
            return None

    # The text the transport read, or bytes when it read none: a replay offers
    # no text the original did not.
    def _replay(self, snapshot, data):
        text = snapshot["text"]
        replay = {
            "status": snapshot["status"],
            "statusText": snapshot["statusText"],
            "body": None if snapshot["empty"] else b"not-used" if text is None else text,
            "json": lambda: data,
            "headers": dict(snapshot["headers"]),
        }
        # Where the answer came from, which the cost feature checks before it reads a price.
        if isinstance(snapshot["url"], str):
            replay["url"] = snapshot["url"]
        return replay

    # _put and _drop run under the lock.
    def _put(self, key, entry):
        self._drop(key)
        mx = 256 if self.options.get("max") is None else self.options.get("max")
        while self.store and (len(self.store) >= mx or
                              self._size + entry["size"] > self._size_max()):
            self._drop(next(iter(self.store)))
        self.store[key] = entry
        self._size += entry["size"]

    def _drop(self, key):
        entry = self.store.pop(key, None)
        if entry is not None:
            self._size -= entry["size"]

    # No text where the store may hold no entry.
    def _size_max(self):
        if self.options.get("max") is not None and self.options.get("max") < 1:
            return -1
        size = self.options.get("size")
        mx = size.get("max") if isinstance(size, dict) else None
        return 33554432 if mx is None else mx

    def _now(self):
        now = self.options.get("now")
        if callable(now):
            return now()
        return time.time() * 1000

    def _track(self, kind):
        client = self.client
        with self._lock:
            track = getattr(client, "_cache", None)
            if track is None:
                track = {"hit": 0, "miss": 0, "bypass": 0}
                client._cache = track
            track[kind] += 1


def raiser(failed):
    def json_func():
        raise failed
    return json_func


# marshal writes plain values alone, each with its kind and a dict in its own
# order, so equal bytes are equal bodies. Version 2 marks no shared value.
def same_body(a, b):
    try:
        return marshal.dumps(a, 2) == marshal.dumps(b, 2)
    except ValueError:
        return False


def snapshot_size(snapshot):
    size = len(snapshot["text"] or "")
    if snapshot["valued"]:
        size += len(json.dumps(snapshot["data"], separators=(",", ":"), ensure_ascii=False,
                               default=str, skipkeys=True))
    return size


# The configured ttl capped by the response's Cache-Control; zero when the
# response may not be stored.
def cache_lifetime(headers, ttl):
    control = ""
    for name, val in (headers if isinstance(headers, dict) else {}).items():
        if str(name).lower() == "cache-control":
            control = str(val)
    life = ttl
    for part in control.lower().split(","):
        directive = part.strip()
        if directive in UNSTORED:
            return 0
        age = MAX_AGE.match(directive)
        if age is not None:
            life = min(life, digits_number(age.group(1)) * 1000)
    return life


def url_scope(url):
    return re.split(r"[?#]", str(url), maxsplit=1)[0].rstrip("/")


def url_parent(scope):
    scheme = scope.find("://")
    root = 0 if scheme < 0 else scope.find("/", scheme + 3)
    if root < 0:
        return scope
    cut = scope.rfind("/")
    return scope[:max(cut, root)]


def scope_under(scope, prefix):
    return scope == prefix or scope.startswith(prefix + "/")
