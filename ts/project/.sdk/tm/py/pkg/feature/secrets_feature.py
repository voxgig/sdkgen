# ProjectName SDK secrets feature

from __future__ import annotations
import base64
import json
import threading
import time
import urllib.parse

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.feature.secrets.voxgig_sekreto import Sekreto
from projectname_sdk.utility.fetcher import _getonly_refusal, fetcher_util
from projectname_sdk.utility.make_url import part_url
from projectname_sdk.utility.media import json_text
from projectname_sdk.utility.option import (
    OPTION, config_option, declared_set, feature_path, held_option, option, slot_id)
from projectname_sdk.utility.origin import bare_of
from projectname_sdk.utility.prepare_headers import (
    drop_headers, own_names, scheme_names, sent_cookies, set_cookies)
from projectname_sdk.utility.transfer import body_spent, cancel_body, resend_body, transfer_of
from projectname_sdk.core.error import ProjectNameError
# The plugin DEFINITIONS the model selected for this feature, emitted by
# config generically from the catalogue's active `plugin.def` entries.
# Upstream sekreto's contract since the registry was retired: a kind not
# passed in `plugins` is unknown to that Sekreto, so the model's choice of
# plugin groups IS the SDK's provider vocabulary.
from projectname_sdk.config import FEATURE_PLUGINS


class _LiveProvider:
    """A custom provider given as a MAP of callables, adapted to the
    object shape sekreto's live-provider check reads.

    ts accepts `{ lookup() {...}, describe() {...} }` verbatim because a
    JS object literal survives the options clone with its functions
    intact. python's vs.clone flattens a class INSTANCE to a plain dict of
    its instance attributes (methods lost), so the dict-of-callables IS
    the shape that reaches this feature - the exact parallel of the ts
    contract - and this adapter turns it back into a provider."""

    def __init__(self, spec):
        self._spec = spec

    def lookup(self, name):
        return self._spec["lookup"](name)

    def describe(self):
        describe = self._spec.get("describe")
        return describe() if callable(describe) else "custom"


def _provider_entry(p):
    if isinstance(p, dict) and callable(p.get("lookup")):
        return _LiveProvider(p)
    return p


class _Shared:
    """A lookup or a refresh, and what each request that waits for it gets."""

    def __init__(self, what):
        self.done = threading.Event()
        self.value = None
        # Stands where its thread ends without a result or an error of its own.
        self.err = Exception("secrets: the " + what + " did not finish")

    def result(self):
        self.done.wait()
        if self.err is not None:
            raise self.err
        return self.value


# Secret access via a vendored voxgig_sekreto provider chain, and the
# access-token exchange some APIs require on top of it. A port of the ts
# reference (tm/ts/src/feature/secrets/SecretsFeature.ts) - semantics
# must match, seam for seam.
#
# The SDK's `apikey` option keeps exactly its old meaning: an explicit
# credential given in code. This feature makes it ONE SOURCE among several
# rather than the only one: when active, the apikey is resolved through a
# sekreto chain in which the explicit option (when set) is the FIRST
# provider - a provider named 'options' - so an explicit value
# always wins, by sekreto's own first-hit rule rather than by special-case
# logic. When the option is unset, the remaining providers (env, dotenv, a
# vault) are asked in order, and moving a credential from code to a vault
# becomes a configuration change.
#
# SOME APIs will not take a long-lived credential at all. What the chain
# resolves is then a REFRESH token, which refreshes a short-lived ACCESS token
# from a token endpoint; the access token is what every request carries,
# and it expires. `exchange.active` turns that round trip on: the resolved
# secret is POSTed to `exchange.path` (relative to options.base), the
# access token from the response is held by this feature, and a response
# in `exchange.statuses` (401) refreshes it and retries once. A token past
# the `expires_in` its refresh stated is renewed before it is sent.
#
# The refusal is why this feature wraps the transport. A spent token is
# only ever discovered from a RESPONSE, and the transport is the one place
# a response can be seen before the operation pipeline turns it into a
# result. With the exchange off, nothing is wrapped.
#
# WHERE ts RESOLVES ASYNCHRONOUSLY, PYTHON IS SYNC THROUGHOUT: sekreto's
# python port does blocking IO, so the PreSpec hook resolves in place, and a
# request that needs the lookup or the refresh another thread is making
# waits for its result, as ts's requests share a promise. The observable
# rules are unchanged: one resolution serves every op while caching is on,
# `cache: False` asks the chain again each time, and a provider ERROR raises
# and fails the op - sekreto's miss-vs-error rule: never fall through to an
# unauthenticated request because a store was broken. PreSpec runs before
# make_spec on every entity op, so the credential is held in time for
# prepare_auth, which reads it through credential().
#
# The credential is never written into the options, so client.options
# returns what the caller set. Every value this feature resolves or refreshes is
# still registered with clean, which masks it in whatever the SDK emits.
class ProjectNameSecretsFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.1.0"
        self.name = "secrets"
        self.active = True

        self._client = None
        self._declared = False
        self._target = None
        self._lone = True
        self._basic = False
        self._where = "header"
        self._credname = "Authorization"
        self._prefix = ""
        self._sekreto = None
        self._tokenid = None
        self._names = {}
        self._sends = set()
        self._held = {}
        self._secretname = ""
        self._refreshname = ""
        self._clientnames = [_CLIENT_ID, _CLIENT_SECRET]
        self._cache = True

        # Guards what follows. It is never held across a lookup or an exchange.
        self._lock = threading.Lock()
        self._resolving = None
        self._refreshing = None

        # How many refreshes have ended, and the last of them.
        self._refreshed = 0
        self._last = None

        # The credential prepare_auth places: what the chain resolved or,
        # when exchanging, the access token refreshed; `_replaced` is the one
        # the last refresh took the place of.
        self._cred = None
        self._replaced = None

        # Exchange state. `_exchange` is the resolved config (None when
        # off), `_stored` the credential the chain last gave and `_refresh`
        # the one held, which an answer can replace; the client grant holds
        # the client's pair instead. `_renewat` is when a token that stated
        # its life is refreshed again, in epoch seconds.
        self._exchange = None
        self._stored = None
        self._refresh = None
        self._clientid = None
        self._clientsecret = None
        self._renewat = None

    # Sync by contract: build the chain only, never look anything up here.
    def init(self, ctx, fopts):
        client = ctx.client
        fopts = fopts if isinstance(fopts, dict) else {}

        self._client = client

        # What prepare_auth places: the config declares auth only where it
        # places a credential, and the client's set gives each scheme's kind and
        # placement, with auth on or off. A refreshed token goes to the scheme that
        # refreshes its token, else to the set's first that sends a credential.
        schemes = vs.getprop(declared_set(ctx), "scheme")
        schemes = schemes if isinstance(schemes, list) else []
        target = next((s for s in schemes if self.name == vs.getprop(s, "feature")), None)
        if target is None:
            target = next((s for s in schemes if "hmac" != vs.getprop(s, "kind")), None)
        self._target = target
        self._lone = 1 == len(schemes)
        self._declared = isinstance(config_option(ctx, OPTION["auth"]), dict)
        self._basic = "basic" == vs.getprop(target, "kind")
        auth = vs.getprop(target, "auth")
        where = vs.getprop(auth, "in")
        self._where = where if where in ("query", "cookie") else "header"
        credname = vs.getprop(auth, "name")
        self._credname = credname if isinstance(credname, str) and "" != credname \
            else "Authorization"
        prefix = vs.getprop(auth, "prefix")
        self._prefix = prefix if isinstance(prefix, str) else ""
        self._tokenid = slot_id(target)

        # The provider chain is asked for each credential by its option's id, or
        # for the one of a set of one scheme by the name the caller gives.
        name = fopts.get("name")
        named = name if isinstance(name, str) and "" != name else None

        def name_of(scheme, id):
            return named if self._lone and named is not None and id == slot_id(scheme) else id

        self._secretname = (named or "") if target is None or self._tokenid is None \
            else name_of(target, self._tokenid)
        # A refresh token is asked for by its record's id, else the credential's name.
        refreshid = vs.getprop(vs.getprop(target, "slot"), "refresh") \
            if self.name == vs.getprop(target, "feature") else None
        self._refreshname = self._secretname if not isinstance(refreshid, str) \
            else named if self._lone and named is not None else refreshid

        # Exchange config, normalised once. None when off, so every later
        # decision is a None check rather than a repeated active test. A set
        # with no scheme to place a refreshed token refreshes none.
        xopts = fopts.get("exchange")
        if target is not None and isinstance(xopts, dict) and xopts.get("active") is True:
            self._exchange = {
                "grant": _GRANT_CLIENT
                if _GRANT_CLIENT == xopts.get("grant") else "refresh_token",
                "path": xopts.get("path")
                if isinstance(xopts.get("path"), str) else "auth/token",
                "url": xopts.get("url")
                if isinstance(xopts.get("url"), str) else "",
                "method": xopts.get("method")
                if isinstance(xopts.get("method"), str) else "POST",
                "request": xopts.get("request")
                if isinstance(xopts.get("request"), str) else "refresh_token",
                "response": xopts.get("response")
                if isinstance(xopts.get("response"), str) else "access_token",
                "scope": xopts.get("scope")
                if isinstance(xopts.get("scope"), str) else "",
                "statuses": xopts.get("statuses")
                if isinstance(xopts.get("statuses"), list) else [401],
                "retries": xopts.get("retries")
                if isinstance(xopts.get("retries"), (int, float))
                and not isinstance(xopts.get("retries"), bool) else 1,
                "redirect": "same-origin"
                if "same-origin" == xopts.get("redirect") else "refuse",
            }
        else:
            self._exchange = None

        providers = []

        # The explicit credentials, where set, are the first store in the
        # chain.
        #
        # WHICH option seats there depends on the exchange. Without one, each
        # record of the set is the credential the transport sends. With one,
        # the refreshing scheme's secret is a REFRESH token, or the client grant's
        # id and secret, and its credential option means the opposite thing -
        # an access token the caller already holds - so it is left alone to
        # serve as the starting access token (see _hold below).
        given = {}

        def give(name, value):
            if isinstance(value, str) and "" != value:
                self._register(value)
                if "" != name:
                    given[name] = value

        def value(id):
            return None if id is None else option(ctx, OPTION.get(id))

        # A scheme that refreshes its token is asked for that token alone, and with
        # the exchange on, the chain holds what refreshes it instead.
        for scheme in schemes:
            if self._exchange is not None and scheme is target:
                continue
            ids = [slot_id(scheme)] if self.name == vs.getprop(scheme, "feature") \
                else list((vs.getprop(scheme, "slot") or {}).values())
            for id in ids:
                if isinstance(id, str) and id not in self._names:
                    self._names[id] = name_of(scheme, id)
                    give(name_of(scheme, id), value(id))
                    if id == slot_id(scheme):
                        self._sends.add(id)

        # The exchange reads the records of the scheme it refreshes for, where the
        # set has one, else the feature's own options.
        slot = (vs.getprop(target, "slot") or {}) if self.name == vs.getprop(target, "feature") else {}
        if self._exchange is not None and _GRANT_CLIENT == self._exchange["grant"]:
            self._clientnames = [
                slot["id"] if slot.get("id") is not None else _CLIENT_ID,
                slot["secret"] if slot.get("secret") is not None else _CLIENT_SECRET,
            ]
            give(self._clientnames[0],
                 value(slot["id"]) if slot.get("id") is not None else xopts.get("clientid"))
            give(self._clientnames[1],
                 value(slot["secret"]) if slot.get("secret") is not None else xopts.get("clientsecret"))
            if slot.get("scope") is not None:
                scope = value(slot["scope"])
                self._exchange["scope"] = str("" if scope is None else scope)
        elif self._exchange is not None:
            give(self._refreshname,
                 value(slot["refresh"]) if slot.get("refresh") is not None else xopts.get("refresh"))

        if given:
            providers.append(_LiveProvider({"lookup": given.get, "describe": lambda: "options"}))

        for p in (fopts.get("providers") or []):
            providers.append(_provider_entry(p))

        self._cache = fopts.get("cache") is not False

        self._sekreto = Sekreto({
            "providers": providers,
            "plugins": FEATURE_PLUGINS.get(self.name) or [],
            "cache": self._cache,
            # A vault provider's own requests meet the GET-only guard too.
            "refuse": lambda method, url: _getonly_refusal(url, method),
        })

        # Seam for ProjectNameSDK.prepare() (no feature hooks on that
        # path) and for callers wanting the live Sekreto.
        client._secrets = self

        # Wrap the transport ONLY when there is an exchange to defend. A
        # spent access token is discovered from the response, and this is
        # the one place a response can be seen and the request tried
        # again.
        if self._exchange is not None:
            utility = ctx.utility
            inner = utility.fetcher

            def secrets_fetcher(fctx, fullurl, fetchdef):
                return self._with_refresh(fctx, fullurl, fetchdef, inner)

            utility.fetcher = secrets_fetcher

    # The LIVE Sekreto instance, for callers who want arbitrary secrets or
    # redaction:
    #
    #   sdk._secrets.sekreto().get('db.password')
    #   sdk._secrets.sekreto().redact(logline)
    #
    # Never a clone: sekreto holds provider state (caches, vault leases)
    # that has to stay live to be worth anything.
    def sekreto(self):
        return self._sekreto

    # What the chain resolved for a record, or the token the exchange holds
    # (None when none): prepare_auth places it, so the options keep only what
    # the caller set. Tests and callers read it here.
    def credential(self, id=None):
        return self._cred if id is None or id == self._tokenid else self._held.get(id)

    # prepare_auth's decision: auth the config declares, not switched off by the caller.
    def _authon(self):
        return self._declared and \
            option(self._client._rootctx, OPTION["auth.active"]) is not False

    # Every value this feature resolves or refreshes is a secret the SDK handles,
    # and none arrives under an option key the intake registration saw.
    def _register(self, value):
        ctx = getattr(self._client, "_rootctx", None)
        utility = getattr(ctx, "utility", None)
        if callable(getattr(utility, "clean_add", None)):
            utility.clean_add(ctx, value)

    # A call that passes the client's one credential itself needs none resolved.
    def PreSpec(self, ctx):
        return None if self._lone and self._owns(ctx) else self.resolve()

    def _owns(self, ctx, fetchdef=None):
        target = [] if self._target is None else [self._target]
        own = (transfer_of(ctx, fetchdef) or {}).get("names")
        own = own_names(ctx) if own is None else own
        return any(name in own for name in
                   scheme_names(self._client._rootctx, target, self._lone))

    # Resolve the apikey before the first request. A successful HIT is
    # reused while caching is on; with `cache: False` the chain is asked
    # again on every call - holding the first answer forever would make
    # the documented option a lie. A provider ERROR raises (fails the op)
    # and leaves nothing cached, so a transient vault outage does not
    # poison the client after the vault recovers.
    #
    # A MISS is not marked resolved either, however caching is set. That
    # rule is sekreto's, not this feature's: `A miss is never cached: the
    # next read asks again`, in sekreto's own source. Marking a settled
    # miss here would override that from the layer above, and a secret
    # provisioned after startup - a mounted file, a policy granted a minute
    # late - would never be picked up for the life of the client. `cache`
    # is about caching a HIT; it was never a promise to keep saying no.
    #
    # Requests at once share one resolution, and its error.
    def resolve(self):
        with self._lock:
            resolving = self._resolving
            mine = resolving is None
            if mine:
                resolving = self._resolving = _Shared("credential lookup")

        if mine:
            try:
                resolving.value = self._resolve_once()
                resolving.err = None
            except Exception as err:
                resolving.err = err
            finally:
                with self._lock:
                    if not (self._cache and resolving.err is None and resolving.value):
                        self._resolving = None
                resolving.done.set()

        resolving.result()
        self._renew()

    # A token past the life its refresh stated is replaced before it is
    # placed. A failed refresh leaves it held for the API to judge, as a
    # failed refresh on a refusal does.
    def _renew(self):
        with self._lock:
            expired = self._renewat is not None and time.time() >= self._renewat
            seen = self._refreshed
        if not expired:
            return
        try:
            self._refresh_now(seen)
        except Exception:
            pass

    # Resolve once, reporting whether a credential came out of it. That
    # bool is the whole of what resolve() needs to tell a cacheable HIT
    # from a miss it must not retain.
    def _resolve_once(self):
        if self._sekreto is None or not self._authon():
            return False

        # Miss-vs-error: `try_` answers None for "no store has it" and
        # RAISES for "a store could not answer" - only the miss falls
        # through. An UNCACHED miss after an earlier hit is a revocation:
        # the value given before must not keep going out on the wire. A
        # credential each scheme sends decides the hit.
        hit = True
        for id, name in self._names.items():
            self._held[id] = self._secret(name)
            if id in self._sends and self._held[id] is None:
                hit = False

        # The client-credentials grant asks the chain for the client's pair.
        if self._exchange is not None and _GRANT_CLIENT == self._exchange["grant"]:
            clientid = self._secret(self._clientnames[0])
            clientsecret = self._secret(self._clientnames[1])
            with self._lock:
                self._clientid, self._clientsecret = clientid, clientsecret
            return self._hold() and hit

        if self._exchange is None:
            with self._lock:
                self._cred = None if self._tokenid is None else self._held.get(self._tokenid)
            return hit

        found = self._sekreto.try_(self._refreshname)
        if found is None and "" != self._secretname and self._secretname != self._refreshname:
            found = self._sekreto.try_(self._secretname)
        self._register(found)

        # Exchanging: what the chain resolved is the REFRESH token. A miss is
        # not fatal here - the credential the caller set may already be a
        # usable access token, and the API is what gets to say whether it
        # does. A chain that answers as before leaves the token an exchange
        # gave in place of it.
        stored = None if found is None else str(found)
        with self._lock:
            if stored != self._stored:
                self._stored = self._refresh = stored

        return self._hold() and hit

    def _secret(self, name):
        found = self._sekreto.try_(name)
        self._register(found)
        return None if found is None else str(found)

    def _hold(self):
        # A starting access token was supplied. Spend it: if it is stale
        # the API answers 401 and the transport wrapper refreshes it, which
        # is the same path expiry takes anyway. It is read from the options,
        # and held here, so a token refreshed later never lands in them.
        rootctx = self._client._rootctx
        given = None if self._tokenid is None else option(rootctx, OPTION.get(self._tokenid))
        with self._lock:
            if not _filled(self._cred) and _filled(given):
                self._cred = given
            held, seen = _filled(self._cred), self._refreshed

        if not held:
            self._refresh_now(seen)

        return True

    # Refresh an access token by the exchange's grant, one refresh at a time.
    # `seen` is how many had ended when the caller found that it needed a
    # token: it takes the result of the refresh in flight, or of the last
    # where one has ended since.
    def _refresh_now(self, seen):
        # TEST MODE REFRESHES NOTHING.
        #
        # The test feature replaces the transport so that no request
        # leaves the process; an exchange here would be the one HTTP call
        # it could not stop, and it would need a live token endpoint for a
        # suite whose whole point is not needing one. So test mode gets a
        # deterministic, obviously-fake token instead - the same answer
        # make_options gives a required server variable, for the same
        # reason.
        if "live" != self._client.mode:
            token = "test-" + self._exchange["response"]
            with self._lock:
                self._cred = token
            return token

        with self._lock:
            refreshing = self._refreshing
            if refreshing is None and seen != self._refreshed:
                refreshing = self._last
            mine = refreshing is None
            if mine:
                refreshing = self._refreshing = _Shared("token refresh")

        if mine:
            try:
                refreshing.value = self._refresh_once()
                refreshing.err = None
            except Exception as err:
                refreshing.err = err
            finally:
                with self._lock:
                    self._refreshing, self._last = None, refreshing
                    self._refreshed += 1
                    if refreshing.err is None:
                        self._replaced = self._cred
                        self._cred, self._renewat, sent, reissued = refreshing.value
                        if reissued is not None and sent == self._refresh:
                            self._refresh = reissued
                refreshing.done.set()

        return refreshing.result()[0]

    # The exchange: the token, when to renew it, the refresh token sent, and
    # the one the answer gives in its place.
    def _refresh_once(self):
        x = self._exchange
        client = _GRANT_CLIENT == x["grant"]
        with self._lock:
            refresh = self._refresh
            clientid, clientsecret = self._clientid, self._clientsecret

        # Each named by the option the caller sets it with.
        slot = (vs.getprop(self._target, "slot") or {}) \
            if self.name == vs.getprop(self._target, "feature") else {}

        def path(id, key):
            return OPTION[id]["path"] if id is not None and id in OPTION \
                else feature_path("secrets", key)

        if client:
            for value, name, at in (
                    (clientid, self._clientnames[0],
                     path(slot.get("id"), "exchange.clientid")),
                    (clientsecret, self._clientnames[1],
                     path(slot.get("secret"), "exchange.clientsecret"))):
                if value is None or "" == value:
                    raise Exception(
                        "secrets: no client credentials: the provider chain has no '"
                        + name + "', and " + at + " is unset")
        elif refresh is None or "" == refresh:
            raise Exception(
                "secrets: no refresh token: the provider chain has no '" + self._refreshname
                + ("' or '" + self._secretname
                   if "" != self._secretname and self._secretname != self._refreshname else "")
                + "', and " + path(slot.get("refresh"), "exchange.refresh") + " is unset")

        rootctx = getattr(self._client, "_rootctx", None)

        # Without exchange.url the token endpoint is RELATIVE to the base,
        # which already carries whatever account or tenant segment the
        # server URL declares.
        base = str(option(rootctx, OPTION["base"]) or "").rstrip("/")
        url = x["url"] or base + "/" + str(x["path"]).lstrip("/")

        # The SDK's own transport, beneath every feature's wrapper: it holds
        # the test feature's block and the GET-only guard, and the wrapped
        # one would recurse on the first 401.

        def fetch(at, fd):
            return fetcher_util(rootctx, at, fd)

        fetchdef = {
            "method": x["method"],
            "headers": {
                "content-type": "application/x-www-form-urlencoded",
                "authorization": "Basic " + self._clientpair(clientid, clientsecret),
            } if client else {"content-type": "application/json"},
            "body": self._grantbody() if client
            else json.dumps({x["request"]: refresh}),
            # Never followed by the client: a redirect would carry the
            # refresh token on.
            "redirect": "manual",
            # Seconds; its own bound, as the timeout feature's wrapper is
            # above this call.
            "timeout": 30,
        }

        res, err = fetch(url, fetchdef)

        # By option alone, and only while the exchange stays on its own origin.
        at = url
        hops = 0
        while "same-origin" == x["redirect"] and hops < _REDIRECT_MAX \
                and err is None:
            nxt = _moved(url, at, res)
            if nxt is None:
                break
            at = nxt
            cancel_body(res)
            res, err = fetch(at, fetchdef)
            hops += 1

        if err is not None:
            cancel_body(res)
        if isinstance(err, ProjectNameError):
            raise err
        if err is not None:
            raise Exception(
                "secrets: token exchange failed: " + str(err) + " from " + url)

        status = 0 if not isinstance(res, dict) else (res.get("status") or 0)

        if 200 > status or 300 <= status:
            cancel_body(res)
            raise Exception(
                "secrets: token exchange failed: " + str(status)
                + " from " + url)

        jf = res.get("json")
        if callable(jf):
            body = jf()
        else:
            body = res.get("body")
            if isinstance(body, str):
                try:
                    body = json.loads(json_text(body))
                except Exception:
                    body = None

        token = None if not isinstance(body, dict) else body.get(x["response"])

        if not callable(jf):
            cancel_body(res)

        if not isinstance(token, str) or "" == token:
            raise Exception(
                "secrets: token exchange returned no '" + x["response"]
                + "' field from " + url)

        self._register(token)

        # The endpoint may refuse the token sent from now on, or revoke both.
        reissued = None if client else _reissued(x, body)
        self._register(reissued)

        return token, _expiry(body.get("expires_in")), refresh, reissued

    # RFC 6749 section 2.3.1: each half form-encoded before the pair is joined.
    def _clientpair(self, clientid, clientsecret):
        pair = base64.b64encode(
            (_form_part(clientid) + ":" + _form_part(clientsecret))
            .encode("ascii")).decode("ascii")
        self._register(pair)
        return pair

    def _grantbody(self):
        scope = self._exchange["scope"]
        return "grant_type=" + _GRANT_CLIENT + \
            ("" if "" == scope else "&scope=" + _form_part(scope))

    # Refresh the token and try the request again when the API says the current
    # one is spent. Wraps the transport; installed only when exchanging.
    #
    # The retry places the credential again, because the synchronous
    # prepare_auth placed it before this request left, and it carries the
    # token that just failed. Rebuilt the way prepare_auth builds it, from
    # the same options.auth name and prefix, so the two cannot drift.
    def _with_refresh(self, ctx, url, fetchdef, inner):
        x = self._exchange
        max_retries = 0 if x is None else x["retries"]

        # A refusal of an unauthenticated request is not an expired token,
        # and retrying would transmit the credential that auth off withholds.
        if bare_of(ctx, url, fetchdef) is not None or not self._authon() or \
                self._owns(ctx, fetchdef):
            return inner(ctx, url, fetchdef)

        attempt = 0

        while True:
            # The token a refusal is about is the one this attempt carries,
            # which another request's refresh may have replaced since
            # prepare_auth placed it.
            with self._lock:
                used, replaced = self._cred, self._replaced
            if self._carries(url, fetchdef, replaced):
                used = replaced

            res, err = inner(ctx, url, fetchdef)

            if attempt >= max_retries or not self._spent(res, err):
                return res, err

            # Another request may have refreshed a token while this one was
            # in flight. Use what is current before refreshing: a second
            # exchange for a token that is already current is wasted, and
            # on a provider that invalidates the previous credential on
            # issuance, one that breaks the first request's own retry.
            with self._lock:
                current, seen = self._cred, self._refreshed

            if _filled(current) and current != used:
                token = current
            else:
                try:
                    token = self._refresh_now(seen)
                except Exception:
                    # The refresh failed: answer with the API's own
                    # refusal rather than this one. The caller asked for
                    # data, and the 401 is the more useful of the two -
                    # the exchange error is a symptom.
                    return res, err

            cancel_body(res)
            # The token is renewed for the calls after this one even where its stream is spent.
            body, spent = resend_body(fetchdef)
            if spent:
                return None, body_spent(ctx, res, None, "repeated with the new token")
            if body is not None:
                fetchdef = dict(fetchdef, body=body)
            url = self._reauth(url, fetchdef, token)

            attempt += 1

    def _spent(self, res, err):
        if err is not None or not isinstance(res, dict):
            return False
        return res.get("status") in self._exchange["statuses"]

    def _placename(self):
        given = option(self._client._rootctx, OPTION["auth.name"]) if self._lone else None
        return given if _filled(given) else self._credname

    # What the request carries where _reauth writes the credential.
    def _carried(self, url, fetchdef):
        headers = fetchdef.get("headers") if isinstance(fetchdef, dict) else None
        name = self._placename()

        if "query" == self._where:
            key = vs.escurl(name)
            return next((pair for pair in part_url(url)[1][1:].split("&")
                         if key == pair.split("=", 1)[0]), None)

        if "cookie" == self._where:
            return next((cookie for cookie in sent_cookies(headers, [])
                         if name == cookie.split("=", 1)[0].strip()), None)

        return headers.get(name.lower()) if isinstance(headers, dict) else None

    # Whether the request carries this token there, as _reauth writes it.
    def _carries(self, url, fetchdef, token):
        if not _filled(token):
            return False
        headers = fetchdef.get("headers") if isinstance(fetchdef, dict) else None
        copy = {"headers": dict(headers) if isinstance(headers, dict) else {}}
        return self._carried(url, fetchdef) == self._carried(self._reauth(url, copy, token), copy)

    # Where prepare_auth placed the credential the API refused: a header, the
    # query of the URL sent again, or the cookie.
    def _reauth(self, url, fetchdef, token):
        headers = fetchdef.get("headers") if isinstance(fetchdef, dict) else None
        rootctx = self._client._rootctx
        name = self._placename()

        if "query" == self._where:
            return _requery(url, name, token)

        if not isinstance(headers, dict):
            return url

        if "cookie" == self._where:
            set_cookies(headers, sent_cookies(headers, [name]) + [name + "=" + token])
            return url

        value = self._pair(token) if self._basic else token

        # The header prepare_auth wrote, lower-cased.
        prefix = option(rootctx, OPTION["auth.prefix"]) if self._lone else self._prefix
        drop_headers(headers, [name.lower()])
        headers[name.lower()] = \
            prefix + " " + value if prefix else value
        return url

    # Under Basic the token is the user half: prepare_auth's pair.
    def _pair(self, token):
        rootctx = self._client._rootctx
        secret = held_option(rootctx, vs.getprop(vs.getprop(self._target, "slot"), "pass"))
        pair = base64.b64encode(
            (str(token) + ":" + ("" if secret is None else str(secret))).encode("utf-8")
        ).decode("ascii")
        self._register(pair)
        return pair


_REDIRECT_MAX = 5

_GRANT_CLIENT = "client_credentials"

# An env store holds these as CLIENT_ID and CLIENT_SECRET.
_CLIENT_ID = "client.id"
_CLIENT_SECRET = "client.secret"


def _filled(value):
    return isinstance(value, str) and "" != value


def _reissued(x, body):
    """The refresh token an answer gives in place of the one sent, by the name
    that one had, else `refresh_token`. An exchange can also send a key or a
    password, which it is asked with again whatever the answer holds."""
    if "refresh" not in x["request"].lower():
        return None
    return next((body[name] for name in (x["request"], "refresh_token")
                 if x["response"] != name and _filled(body.get(name))), None)


def _requery(url, name, token):
    """The URL with the credential's pair in its query, as make_url writes
    one, holding the token in place of the one the API refused."""
    key = vs.escurl(name)
    base, query, fragment = part_url(url)
    pairs = query[1:].split("&") if 1 < len(query) else []
    kept = [pair for pair in pairs if key != pair.split("=", 1)[0]]
    first = next((at for at, pair in enumerate(pairs) if key == pair.split("=", 1)[0]), len(kept))
    kept.insert(first, key + "=" + vs.escurl(token))
    return base + "?" + "&".join(kept) + fragment


def _expiry(expires):
    """Renewed a minute early, as sekreto renews its own tokens, and never
    within a second of the refresh. No expires_in sets no expiry."""
    try:
        seconds = float(expires)
    except (TypeError, ValueError):
        return None
    if isinstance(expires, bool) or not 0 < seconds:
        return None
    return time.time() + max(seconds - 60, 1)


def _form_part(value):
    """The form codec's serialisation, repeated: that codec ships only with
    a model whose points send a form body, and the grant is chosen at run
    time."""
    out = []
    for byte in str(value).encode("utf-8"):
        char = chr(byte)
        if char.isascii() and (char.isalnum() or char in "*-._"):
            out.append(char)
        elif 0x20 == byte:
            out.append("+")
        else:
            out.append("%%%02X" % byte)
    return "".join(out)


def _origin(parts):
    port = parts.port or {"http": 80, "https": 443}.get(parts.scheme)
    return (parts.scheme, parts.hostname, port)


def _moved(url, at, res):
    """Where a 307 or 308 points, when that is on the exchange's own
    origin. Any other redirect would drop the body or leave the origin."""
    status = res.get("status") if isinstance(res, dict) else None
    if status not in (307, 308):
        return None

    headers = res.get("headers")
    location = headers.get("location") if isinstance(headers, dict) else None
    if not isinstance(location, str) or "" == location:
        return None

    try:
        nxt = urllib.parse.urljoin(at, location)
        same = _origin(urllib.parse.urlsplit(nxt)) == \
            _origin(urllib.parse.urlsplit(url))
    except ValueError:
        return None
    return nxt if same else None
