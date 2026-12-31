# ProjectName SDK concurrency test
#
# Requests in flight at once on one client. Each resolves its operation
# through the cache the client's root context shares with every request,
# registers and cleans secrets through the one registry the client holds, and
# updates what each active feature keeps for the client. Those that need an
# access token share one refresh of it.

import base64
import sys
import threading
import time

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config
from projectname_sdk.schema import OPTION

from test.runner import UNKEYED, at_home, at_path, credential, keyed


ROUNDS = 50
WIDTH = 8
OPS = 32
MASKED = "a [redacted] b [redacted] c"

# A feature's requests and what it keeps for the client: options set beside
# active, the transport's answer ("fail" with a 503, "slow" after the
# deadline), the path in its record that counts each request once, and the
# one holding the records, or the last record's number, that numbers each once.
FEATURE_RUNS = {
    "audit": {"count": "records", "seq": "records"},
    "clienttrack": {"count": "requests"},
    "cost": {"count": "total.calls", "seq": "last.seq"},
    "idempotency": {"options": {"methods": ["GET", "POST"]}, "count": "issued"},
    "log": {"options": {"logger": {}}},
    "metrics": {"count": "total.count"},
    "netsim": {"count": "calls"},
    "proxy": {"options": {"url": "http://proxy.concurrency.test:3128"}, "count": "routed"},
    "ratelimit": {"options": {"rate": 1000000}},
    "rbac": {"options": {"rules": {"*": "read"}, "permissions": ["read"]}, "count": "allowed"},
    "retry": {"options": {"count": 1, "delay": {"min": 0, "max": 0}}, "answer": "fail",
              "count": "attempts"},
    "streaming": {"count": "opened"},
    "telemetry": {"count": "spans"},
    "timeout": {"options": {"ms": 1}, "answer": "slow", "count": "count"},
}
FEATURE_ROUNDS = 50
# A project may start these for every client: a cache would answer some of
# these requests, and a rate limit would hold them.
BARE = {"cache": {"active": False}, "ratelimit": {"active": False}}
STALE = "CONCURRENCY-STALE"


# Runs body on WIDTH threads released together, and returns what they raised.
def _at_once(body):
    start = threading.Barrier(WIDTH)
    raised = []

    def run(n):
        try:
            start.wait()
            body(n)
        except BaseException as err:
            raised.append(err)

    threads = [threading.Thread(target=run, args=(n,)) for n in range(WIDTH)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    return raised


# A live client whose transport answers at once.
def _live_client():
    def fetch(url, fetchdef):
        return {
            "status": 200,
            "statusText": "OK",
            "headers": {},
            "json": lambda: {"ok": True},
        }, None

    return ProjectNameSDK(at_path({
        "auth": {"active": False},
        "base": "http://concurrency.test/api",
        "allow": {"op": ["direct"]},
        "system": {"fetch": fetch},
        "feature": BARE,
    }))


def _added_secret(rnd, n, k):
    return "ADDED-SECRET-%d-%d-%d" % (rnd, n, k)


# Half the threads register their secrets; the rest run body(n) until those
# are done or body returns False. Returns what the threads raised.
def _while_registering(utility, root, rnd, body):
    lock = threading.Lock()
    registering = [WIDTH // 2]
    registered = threading.Event()

    def work(n):
        if n < WIDTH // 2:
            try:
                for k in range(OPS):
                    utility.clean_add(root, _added_secret(rnd, n, k))
            finally:
                with lock:
                    registering[0] -= 1
                    if 0 == registering[0]:
                        registered.set()
            return
        while not registered.is_set():
            if not body(n):
                return

    return _at_once(work)


# Answers each request with a list of one record, or as answer says.
def _feature_fetch(answer):
    def fetch(url, fetchdef):
        if "slow" == answer:
            time.sleep(0.05)
        failed = "fail" == answer
        return {
            "status": 503 if failed else 200,
            "statusText": "Service Unavailable" if failed else "OK",
            "headers": {"content-type": "application/json"},
            "json": lambda: [{"id": "c1"}],
        }, None

    return fetch


# A live client with the named feature active, or with none where name is None.
def _feature_client(name, run):
    options = {
        "auth": {"active": False},
        "base": "http://concurrency.test/api",
        "system": {"fetch": _feature_fetch(run.get("answer"))},
        "feature": dict(BARE),
    }
    if name is not None:
        options["feature"][name] = dict(run.get("options") or {}, active=True)
    return ProjectNameSDK(at_path(options))


# The client's entity accessors, by entity name.
def _accessors(client):
    found = {}
    for attr in dir(client):
        acc = getattr(client, attr, None) if attr[:1].isupper() else None
        if not callable(acc):
            continue
        try:
            name = acc().get_name()
        except Exception:
            continue
        if isinstance(name, str):
            found[name] = attr
    return found


# The accessor of the first of the SDK's entities, by name, whose list
# succeeds on client.
def _lister(client):
    for _, accessor in sorted(_accessors(client).items()):
        try:
            getattr(client, accessor)().list()
        except Exception:
            continue
        return accessor
    return None


# The value at a dotted path in what the named feature keeps for the client.
def _kept(client, name, path):
    at = getattr(client, "_" + name, None)
    for key in path.split("."):
        at = at.get(key) if isinstance(at, dict) else None
    return at


# What is wrong with what the named feature kept after total requests, if anything.
def _miscounted(client, name, run, total):
    count = run.get("count")
    if count is not None:
        counted = _kept(client, name, count)
        got = len(counted) if isinstance(counted, list) else counted
        if total != got:
            return "%s: %s is %r after %d requests" % (name, count, got, total)
    seq = run.get("seq")
    if seq is not None:
        numbered = _kept(client, name, seq)
        if isinstance(numbered, list):
            distinct = len({rec.get("seq") for rec in numbered})
            if len(numbered) != distinct:
                return "%s: %d records carry %d distinct sequence numbers" % (
                    name, len(numbered), distinct)
        elif total != numbered:
            return "%s: %s is %r after %d requests" % (name, seq, numbered, total)
    return None


# A token endpoint, and an API that refuses STALE. A refresh answers the next
# token, the first of which lives `expires` seconds where that is given; while
# `failing` is set it is a 503, after 300 ms. With a `gap`, no request that
# carries STALE is refused before all have arrived, and each that much later
# than the last.
class _RefreshApi:

    def __init__(self, gap=0, expires=None):
        self.refreshed = 0
        self.refused = 0
        self.failing = False
        self._gap = gap
        self._expires = expires
        self._arrived = threading.Barrier(WIDTH)
        self._lock = threading.Lock()

    def __call__(self, url, fetchdef):
        if url.endswith("/auth/token"):
            with self._lock:
                self.refreshed += 1
                nth = self.refreshed
            if self.failing:
                time.sleep(0.3)
                return _answer(503, {})
            time.sleep(0.01)
            token = {"access_token": "ACCESS%02d" % nth}
            if 1 == nth and self._expires is not None:
                token["expires_in"] = self._expires
            return _answer(200, token)

        if _carries(url, fetchdef, STALE):
            with self._lock:
                self.refused += 1
                nth = self.refused
            if 0 < self._gap:
                self._arrived.wait(10)
                time.sleep(nth * self._gap)
            return _answer(401, {})

        return _answer(200, [{"id": "c1"}])


def _answer(status, body):
    return {
        "status": status,
        "statusText": {200: "OK", 401: "Unauthorized", 503: "Service Unavailable"}[status],
        "headers": {"content-type": "application/json"},
        "json": lambda: body,
    }, None


# Whether a request carries the token: in its URL, in a header, or as the user
# of a Basic pair.
def _carries(url, fetchdef, token):
    for text in [url] + [str(value) for value in (fetchdef.get("headers") or {}).values()]:
        if token in text:
            return True
        if text.lower().startswith("basic "):
            try:
                pair = base64.b64decode(text[6:]).decode("utf-8")
            except ValueError:
                continue
            if pair.startswith(token + ":"):
                return True
    return False


# The accessor the refresh tests list with. Where one cannot run on this SDK it
# skips, saying why after label.
def _refresh_lister(label):
    config = shared_config()
    accessor = None
    if "secrets" not in (config.get("feature") or {}):
        why = "this SDK lacks the secrets feature"
    elif "auth" not in at_home(config.get("options") or {}):
        why = "this SDK's config declares no auth"
    elif keyed() is None:
        why = UNKEYED
    else:
        why = "no entity of this SDK lists"
        accessor = _lister(_feature_client(None, {}))
    if accessor is None:
        print("%s: skipped, %s" % (label, why))
        pytest.skip(why)
    return accessor


# A live client whose secrets feature refreshes its token at api, holding one to
# start with where token is given. A project may start retry, which would send
# another request.
def _refreshing_client(api, token=None):
    exchange = {
        "active": True, "grant": "refresh_token",
        "url": "http://concurrency.test/api/auth/token",
        "request": "refresh_token", "response": "access_token",
        "statuses": [401], "retries": 1,
    }
    return ProjectNameSDK(keyed(at_path({
        **credential(token),
        "refresh": "CONCURRENCY-REFRESH",
        "base": "http://concurrency.test/api",
        "system": {"fetch": api},
        "feature": {**BARE, "retry": {"active": False},
                    "secrets": {"active": True, "exchange": exchange}},
    })))


# Lists on WIDTH threads released together, the nth after n times gap, and
# returns what they raised.
def _lists(client, accessor, gap=0):
    def lists(n):
        time.sleep(n * gap)
        getattr(client, accessor)().list()

    return _at_once(lists)


# The first secret registered in the round that a clean leaves raw.
def _unmasked_secret(utility, root, rnd):
    for n in range(WIDTH // 2):
        for k in range(OPS):
            added = _added_secret(rnd, n, k)
            if "[redacted]" != utility.clean(root, added):
                return added
    return None


class TestConcurrency:

    # Threads switch as often as the interpreter allows, so a race a few
    # bytecodes wide has room to show.
    def setup_method(self):
        self._interval = sys.getswitchinterval()
        sys.setswitchinterval(1e-6)

    def teardown_method(self):
        sys.setswitchinterval(self._interval)

    def test_concurrent_resolutions_share_one_cached_operation(self):
        for rnd in range(ROUNDS):
            client = ProjectNameSDK.test(None, None)
            utility = client.get_utility()
            root = client.get_root_ctx()
            ops = [[None] * OPS for _ in range(WIDTH)]

            def resolve(n):
                for k in range(OPS):
                    ops[n][k] = utility.make_context({"opname": "op%d" % k}, root).op

            raised = _at_once(resolve)

            assert [] == raised, "round %d raised: %r" % (rnd, raised)
            for k in range(OPS):
                cached = utility.make_context({"opname": "op%d" % k}, root).op
                for n in range(WIDTH):
                    assert ops[n][k] is cached, \
                        "round %d: op%d resolved to more than one Operation" % (rnd, k)

    # Secrets registered on some threads while others clean: every clean
    # masks what was registered before it, the longer secret whole, and no
    # registration is lost.
    def test_concurrent_registration_keeps_every_secret_masked(self):
        for rnd in range(ROUNDS // 4):
            client = ProjectNameSDK.test(None, None)
            utility = client.get_utility()
            root = client.get_root_ctx()
            inner = "INNER-SECRET-%d" % rnd
            utility.clean_add(root, inner)
            utility.clean_add(root, "OUTER-" + inner + "-TAIL")
            text = "a " + inner + " b OUTER-" + inner + "-TAIL c"
            assert MASKED == utility.clean(root, text)

            wrong = []

            def clean(n):
                got = utility.clean(root, text)
                if MASKED != got:
                    wrong.append(got)
                    return False
                return True

            raised = _while_registering(utility, root, rnd, clean)

            assert [] == raised, "round %d raised: %r" % (rnd, raised)
            assert [] == wrong, "round %d cleaned to: %r" % (rnd, wrong)
            added = _unmasked_secret(utility, root, rnd)
            assert added is None, "round %d: %s was registered but not masked" % (rnd, added)

    # Requests on one client while secrets register on it: each request
    # copies the client's options, the registry among them.
    def test_concurrent_requests_survive_registration(self):
        for rnd in range(ROUNDS // 4):
            client = _live_client()
            utility = client.get_utility()
            root = client.get_root_ctx()
            failed = []

            def request(n):
                res = client.direct({"path": "p%d" % n})
                if True is not res.get("ok"):
                    failed.append(res)
                    return False
                return True

            raised = _while_registering(utility, root, rnd, request)

            assert [] == raised, "round %d raised: %r" % (rnd, raised)
            assert [] == failed, "round %d, a request failed: %r" % (rnd, failed)
            added = _unmasked_secret(utility, root, rnd)
            assert added is None, "round %d: %s was registered but not masked" % (rnd, added)

    # A file transfer given up at its limit can still be sent on, to a link
    # that its call, ended by then, is not told.
    def test_abandoned_transfer_keeps_its_link_from_its_call(self):
        for id in ("feature.binary.connect", "system.fetch"):
            entry = OPTION.get(id)
            if entry is None or entry.get("retired") is not None:
                pytest.skip("this SDK takes no %s option" % id)

        for rnd in range(ROUNDS // 5):
            link = "https://files.example.test/e1?sig=" + _added_secret(rnd, 0, 0)
            released, followed = threading.Event(), threading.Event()

            def fetch(url, fetchdef):
                if link == url:
                    followed.set()
                    return {"status": 200, "headers": {}}, None
                released.wait(10)
                return {"status": 302, "headers": {"location": link}}, None

            client = ProjectNameSDK(at_path({
                "auth": {"active": False},
                "base": "https://api.example.test",
                # A project may start retry, which would send it again.
                "feature": {**BARE, "binary": {"connect": 5}, "retry": {"active": False}},
                "system": {"fetch": fetch},
            }))
            utility = client.get_utility()
            call = utility.make_context({"opname": "load", "ctrl": {}}, client.get_root_ctx())
            _res, err = utility.fetcher(call, "https://api.example.test/e1", {
                "method": "GET", "headers": {}, "transfer": {"slot": "file", "direction": "read"}})
            assert "timeout" == getattr(err, "code", None), "round %d: %r is no timeout" % (rnd, err)

            released.set()
            assert followed.wait(10), "round %d: the transfer was not sent on" % rnd
            assert utility.clean_secret(call, "x-note", link) is False, \
                "round %d: the call masks the link that the transfer was sent on to" % rnd

    # Requests at once on one client with each of the SDK's features active:
    # what a feature keeps for the client is shared by every request, and
    # counts each request once.
    def test_concurrent_features_count_each_request_once(self):
        accessor = _lister(_feature_client(None, {}))
        if accessor is None:
            pytest.skip("no entity of this SDK lists")

        # The test feature answers in place of the transport.
        names = sorted(name for name in (shared_config().get("feature") or {}) if "test" != name)

        total = FEATURE_ROUNDS * WIDTH
        wrong = []
        ran = 0
        for name in names:
            run = FEATURE_RUNS.get(name, {})
            client = _feature_client(name, run)
            # A feature can refuse a request by its shape, as validate refuses
            # a list missing a required parameter: list an entity it accepts.
            # The limit of a slow run is left out, as a busy machine passes it.
            probed = {} if "slow" == run.get("answer") else run.get("options")
            lister = _lister(_feature_client(name, {"options": probed}))
            if lister is None:
                print("features: no entity lists with %s active" % name)
                continue
            outcomes = []

            def request(n):
                try:
                    getattr(client, lister)().list()
                    outcomes.append(None)
                except Exception as err:
                    outcomes.append(err)

            raised = []
            for _ in range(FEATURE_ROUNDS):
                raised += _at_once(request)

            failed = [err for err in outcomes if err is not None]
            answer = run.get("answer")
            if [] != raised:
                wrong.append("%s: raised %r" % (name, raised[0]))
            elif answer is None and [] != failed:
                wrong.append("%s: %d request(s) failed: %r" % (name, len(failed), failed[0]))
            elif answer is not None and len(failed) != total:
                wrong.append("%s: %d request(s) succeeded against a %s transport" % (
                    name, total - len(failed), answer))
            else:
                problem = _miscounted(client, name, run, total)
                if problem is None:
                    ran += 1
                else:
                    wrong.append(problem)

        print("features: ran %d of %d" % (ran, len(names)))
        assert [] == wrong

    # Requests at once on one test-mode client: the mock serves each from the
    # records it holds, which a list marks as it reads them.
    def test_concurrent_test_mode_requests_succeed(self):
        def seeded(name):
            return ProjectNameSDK.test({"entity": {name: {"c1": {}}}}, at_path({"feature": BARE}))

        found = None
        for name, accessor in sorted(_accessors(ProjectNameSDK.test(None, None)).items()):
            try:
                listed = getattr(seeded(name), accessor)().list()
            except Exception:
                continue
            if 1 == len(listed):
                found = (name, accessor)
                break
        if found is None:
            pytest.skip("no entity of this SDK lists in test mode")

        name, accessor = found
        client = seeded(name)
        wrong = []

        def lists(n):
            for i in range(ROUNDS * 4):
                listed = [ent.data_get() for ent in getattr(client, accessor)().list()]
                if 1 != len(listed) or "c1" != listed[0].get("id") or "$KEY" in listed[0]:
                    wrong.append("list %d answered %r" % (i, listed))
                    return

        raised = _at_once(lists)

        assert [] == raised, "raised: %r" % raised
        assert [] == wrong

    # First requests at once on one client while its token endpoint fails: they
    # make one refresh between them and each fails with its error, and the first
    # request after it refreshes again.
    def test_concurrent_first_requests_share_one_failed_refresh(self):
        accessor = _refresh_lister("refresh")
        api = _RefreshApi()
        api.failing = True
        client = _refreshing_client(api)
        raised = _lists(client, accessor)
        first = api.refreshed
        shared = sum("token exchange failed: 503" in str(err) for err in raised)

        print("refresh: %d of %d first requests shared %d failed refresh(s)"
              % (shared, WIDTH, first))
        assert 1 == first
        assert WIDTH == shared, "raised: %r" % raised

        api.failing = False
        getattr(client, accessor)().list()
        assert 2 == api.refreshed

    # Requests at once whose token the API refuses, each refusal answered later
    # than the last: they make one refresh between them.
    def test_concurrent_refused_requests_share_one_refresh(self):
        accessor = _refresh_lister("refusal")
        api = _RefreshApi(gap=0.005)
        raised = _lists(_refreshing_client(api, STALE), accessor)

        print("refusal: %d of %d refused requests shared %d refresh(s)"
              % (WIDTH - len(raised), api.refused, api.refreshed))
        assert [] == raised
        assert WIDTH == api.refused
        assert 1 == api.refreshed

    # Requests begun one after another while a token is refreshed, each carrying
    # the token held when it began: one refused for its token takes the one
    # refreshed since, rather than refreshing again.
    def test_concurrent_requests_compare_the_token_they_sent(self):
        accessor = _refresh_lister("placement")
        api = _RefreshApi()
        raised = _lists(_refreshing_client(api, STALE), accessor, 0.005)

        print("placement: %d of %d requests made while a token was refreshed shared %d refresh(s)"
              % (WIDTH - len(raised), WIDTH, api.refreshed))
        assert [] == raised
        assert 1 == api.refreshed

    # Requests begun one after another once the token is past its life: they
    # make one renewal between them.
    def test_concurrent_renewals_share_one_refresh(self):
        accessor = _refresh_lister("renewal")
        api = _RefreshApi(expires=1)
        client = _refreshing_client(api)
        getattr(client, accessor)().list()
        time.sleep(1.1)
        raised = _lists(client, accessor, 0.005)
        renewed = api.refreshed - 1

        print("renewal: %d of %d requests past their token's life shared %d refresh(s)"
              % (WIDTH - len(raised), WIDTH, renewed))
        assert [] == raised
        assert 1 == renewed
