# ProjectName SDK concurrency test
#
# Requests in flight at once on one client. Each resolves its operation
# through the cache the client's root context shares with every request,
# registers and cleans secrets through the one registry the client holds, and
# updates what each active feature keeps for the client.

import sys
import threading
import time

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config

from test.runner import at_path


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
