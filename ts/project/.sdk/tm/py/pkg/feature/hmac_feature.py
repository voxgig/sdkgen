# ProjectName SDK hmac feature

from __future__ import annotations
import base64
import binascii
import hashlib
import hmac as _hmac
import re
import secrets
import threading
import time
from datetime import datetime, timezone
from urllib.parse import urlsplit

from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.core.binary_source import read_once
from projectname_sdk.utility.media import header_value
from projectname_sdk.utility.option import (
    DERIVED, OPTION, auth_set, held_option, option, slot_id)
from projectname_sdk.utility.origin import bare_of
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs


# Each attempt that reaches the base transport is signed afresh, with a new
# nonce and timestamp, so a retry is never a replay; a response that never
# reaches the transport is never signed.
class ProjectNameHmacFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "hmac"
        self.active = True
        self._client = None
        self._options = {}
        self._format = None
        self._lock = threading.Lock()

    def init(self, ctx, options):
        self._client = ctx.client
        self._options = options if isinstance(options, dict) else {}
        self.active = self._options.get("active") is True

        if not self.active:
            return

        client = self._client
        if getattr(client, "_hmac", None) is None:
            client._hmac = {"signed": 0, "refused": 0}

        self._format = _signing_format(ctx)
        if self._format is None:
            return

        # The signature's header is masked by its name, as a credential header is.
        cfg = getattr(ctx, "cleancfg", None)
        header = self._format["header"]
        if cfg is not None and not ctx.utility.clean_secret(ctx, header, ""):
            cfg["keys"].append(re.sub(r"[-_]", "", header.lower()))

        utility = ctx.utility
        inner = utility.fetcher

        def hmac_fetcher(fctx, fullurl, fetchdef):
            signed, err = self._sign(fctx, fullurl, fetchdef)
            if err is not None:
                return None, err
            return inner(fctx, fullurl, signed)

        utility.fetcher = hmac_fetcher

        # The base transport asks it to sign each redirect hop it follows itself.
        client._signer = self._sign

    def _sign(self, ctx, url, fetchdef):
        if bare_of(ctx, url, fetchdef) is not None:
            return fetchdef, None
        fmt = self._format
        testmode = option(ctx, DERIVED["testmode"]) is True
        scheme = _signing_scheme(ctx)
        # Each read as the secrets feature resolved it, where it is on.
        secret = held_option(ctx, slot_id(scheme, "secret"))
        ident = held_option(ctx, slot_id(scheme, "id"))
        if not _filled(ident) or not _filled(secret):
            if testmode:
                return fetchdef, None
            return None, self._refuse(
                ctx, "hmac_credential",
                "the hmac scheme signs with the " + _slot_path(scheme, "id") + " and " +
                _slot_path(scheme, "secret") + " options, and " +
                _slot_path(scheme, "secret" if _filled(ident) else "id") + " is not set")

        key = _key_bytes(secret, fmt["decode"])
        if key is None:
            return None, self._refuse(
                ctx, "hmac_secret", "the " + _slot_path(scheme, "secret") + " option is not " +
                fmt["decode"])

        hashed = "bodyhash" in fmt["sign"] or "bodyhash" in fmt["value"]
        body = _body_bytes(ctx, fetchdef) if hashed else b""
        if isinstance(body, str):
            return None, self._refuse(
                ctx, "hmac_body", "the hmac scheme hashes the body it signs, and a " +
                body + " body cannot be hashed without buffering it")

        seam = {"now": option(ctx, OPTION["system.now"]),
                "nonce": option(ctx, OPTION["system.nonce"])} if testmode else {}
        # Without a base, as in a test, the URL is a path alone.
        at = urlsplit(url)
        nonce = seam.get("nonce")
        if not isinstance(nonce, str):
            nonce = _encode(secrets.token_bytes(fmt["nonce"]["bytes"]), fmt["nonce"]["output"])
        now = seam.get("now")
        ms = now * 1000 if isinstance(now, (int, float)) and not isinstance(now, bool) \
            else time.time() * 1000
        values = {
            "method": str(fetchdef.get("method") or "GET").upper(),
            "path": at.path + ("?" + at.query if "path+query" == fmt["path"] and at.query else ""),
            "query": at.query,
            "host": at.netloc,
            "contenttype": header_value(fetchdef.get("headers"), "content-type") or "",
            "nonce": nonce,
            "timestamp": _stamp(ms, fmt["time"]),
            "bodyhash": _encode(_digest(fmt["body"]["digest"], body), fmt["body"]["output"])
            if hashed else "",
            "id": str(ident),
        }
        values["signature"] = _encode(
            hmac(fmt["digest"], key, _fill(fmt["sign"], values).encode("utf-8")), fmt["output"])

        self._track("signed")
        return dict(fetchdef, headers=_with_header(
            fetchdef.get("headers"), fmt["header"], _fill(fmt["value"], values))), None

    def _refuse(self, ctx, code, why):
        self._track("refused")
        return ctx.make_error(code, why)

    def _track(self, outcome):
        with self._lock:
            self._client._hmac[outcome] += 1


# The scheme of the client's set that signs, and its format; none where the
# client authenticates some other way.
def _signing_scheme(ctx):
    schemes = vs.getprop(auth_set(ctx), "scheme")
    return next((s for s in (schemes if isinstance(schemes, list) else [])
                 if isinstance(s, dict) and "hmac" == s.get("kind")), None)


def _signing_format(ctx):
    scheme = _signing_scheme(ctx)
    return None if scheme is None else scheme.get("hmac")


# Where a caller sets the option a slot of the scheme reads.
def _slot_path(scheme, slot):
    id = slot_id(scheme, slot) or slot
    entry = OPTION.get(id)
    return entry["path"] if entry is not None else id


def _filled(value):
    return isinstance(value, str) and "" != value


# The bytes the transport sends, or the kind of a body it would have to buffer.
def _body_bytes(ctx, fetchdef):
    body = fetchdef.get("body")
    spec = getattr(ctx, "spec", None)
    if read_once(body) or read_once(getattr(spec, "body", None)):
        return "stream"
    if "multipart" == vs.getpath(getattr(ctx, "point", None), "body.kind") or \
            re.match(r"^multipart/", header_value(fetchdef.get("headers"), "content-type") or "", re.I):
        return "multipart"
    if body is None:
        return b""
    if isinstance(body, (bytes, bytearray, memoryview)):
        return bytes(body)
    return str(body).encode("utf-8")


def _key_bytes(secret, decode):
    if "hex" == decode:
        return bytes.fromhex(secret) if re.fullmatch(r"(?:[0-9a-fA-F]{2})+", secret) else None
    if "base64" == decode:
        try:
            return base64.b64decode(secret, validate=True)
        except (binascii.Error, ValueError):
            return None
    return secret.encode("utf-8")


def _fill(parts, values):
    return "".join(part if 0 == i % 2 else values[part] for i, part in enumerate(parts))


def _encode(data, output):
    if "hex" == output:
        return data.hex()
    if "base64url" == output:
        return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")
    return base64.b64encode(data).decode("ascii")


def _stamp(ms, fmt):
    if "unixms" == fmt:
        return str(int(ms))
    if "iso" == fmt:
        at = datetime.fromtimestamp(int(ms) / 1000, tz=timezone.utc)
        return at.strftime("%Y-%m-%dT%H:%M:%S.") + "%03dZ" % (int(ms) % 1000)
    return str(int(ms // 1000))


def _algorithm(name):
    return hashlib.sha512 if "sha512" == name else hashlib.sha256


def _digest(name, data):
    return _algorithm(name)(data).digest()


def hmac(name, key, data):
    return _hmac.new(key, data, _algorithm(name)).digest()


# A copy, so the signature never lands in the spec a later attempt starts from.
def _with_header(headers, name, value):
    out = {k: v for k, v in (headers or {}).items() if name != k.lower()}
    out[name] = value
    return out
