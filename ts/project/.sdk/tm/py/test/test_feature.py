# ProjectName SDK feature tests
#
# Behavioural + coverage tests for the enterprise features shipped with
# this SDK. Each block runs only when its feature is present (see
# has_feature), driving the real generated feature class through the
# offline harness pipeline against a simulated network.

import http.server
import importlib.util
import io
import json
import random
import re
import threading
import time
from decimal import Decimal

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.core.operation import ProjectNameOperation
from projectname_sdk.core.spec import ProjectNameSpec
from projectname_sdk.utility.codec import CODEC

from test.runner import at_path
from test.feature_harness import (
    LetGo,
    clean_config,
    has_feature,
    held,
    make_client,
    make_clock,
    make_response,
    make_texted,
    recording_server,
)


# What a feature that lists its records on the client keeps of them. The
# default keeps a thousand.
MAX_CASES = pytest.mark.parametrize("records,kept,options", [
    (3, 2, {"max": 2}),
    (3, 0, {"max": 0}),
    (1001, 1000, {}),
])


def test_at_least_the_test_feature_is_present():
    assert has_feature("test") is True


# --- netsim -----------------------------------------------------------------
@pytest.mark.skipif(not has_feature("netsim"), reason="netsim not in this SDK")
class TestNetsimFeature:

    def test_fixed_latency_then_delegate(self):
        clock = make_clock()
        h = make_client([{"name": "netsim",
                          "options": {"latency": 250, "sleep": clock.sleep}}])
        res = h.op(op="load", ctrl={"explain": {}})
        assert res["ok"] is True
        assert clock.time == 250
        assert h.client._netsim["calls"] == 1

    def test_ranged_latency_samples_within_min_max(self):
        clock = make_clock()
        h = make_client([{"name": "netsim",
                          "options": {"latency": {"min": 100, "max": 300},
                                      "seed": 7, "sleep": clock.sleep}}])
        h.op(op="load")
        assert 100 <= clock.time < 300

    def test_equal_min_max_latency_is_exact(self):
        clock = make_clock()
        h = make_client([{"name": "netsim",
                          "options": {"latency": {"min": 50, "max": 50},
                                      "sleep": clock.sleep}}])
        h.op(op="load")
        assert clock.time == 50

    def test_fail_times_returns_a_retryable_status(self):
        h = make_client([{"name": "netsim",
                          "options": {"failTimes": 2, "failStatus": 503}}])
        assert h.op(op="load")["result"].status == 503
        assert h.op(op="load")["result"].status == 503
        assert h.op(op="load")["ok"] is True

    def test_fail_every_fails_every_nth_call(self):
        h = make_client([{"name": "netsim", "options": {"failEvery": 2}}])
        assert h.op(op="load")["ok"] is True
        assert h.op(op="load")["ok"] is False
        assert h.op(op="load")["ok"] is True

    def test_fail_rate_with_a_seed_is_deterministic(self):
        h = make_client([{"name": "netsim",
                          "options": {"failRate": 1, "seed": 5}}])
        assert h.op(op="load")["ok"] is False

    def test_error_times_yields_a_connection_error(self):
        h = make_client([{"name": "netsim", "options": {"errorTimes": 1}}])
        assert h.op(op="load")["error"].code == "netsim_conn"

    def test_offline_fails_every_call(self):
        h = make_client([{"name": "netsim", "options": {"offline": True}}])
        assert h.op(op="load")["error"].code == "netsim_offline"

    def test_rate_limit_times_returns_429_and_retry_after(self):
        h = make_client([{"name": "netsim",
                          "options": {"rateLimitTimes": 1, "retryAfter": 3}}])
        res = h.op(op="load")
        assert res["result"].status == 429
        assert res["result"].headers["retry-after"] == "3"

    @MAX_CASES
    def test_keeps_the_last_max_records(self, records, kept, options):
        h = make_client([{"name": "netsim",
                          "options": dict(options, errorTimes=1, failTimes=2)}])
        for _ in range(records):
            h.op(op="load")
        track = h.client._netsim
        assert (track["calls"], len(track["applied"])) == (records, kept)
        assert [r.get("failStatus") for r in track["applied"][:1]] == [503] * min(kept, 1)

    def test_inactive_netsim_does_not_wrap(self):
        h = make_client([{"name": "netsim", "options": {"active": False}}])
        assert h.op(op="load")["ok"] is True
        assert getattr(h.client, "_netsim", None) is None

    def test_no_latency_option_delays_nothing(self):
        h = make_client([{"name": "netsim", "options": {}}])
        assert h.op(op="load")["ok"] is True

    def test_real_timer_latency_actually_waits(self):
        h = make_client([{"name": "netsim", "options": {"latency": 15}}])
        start = time.time()
        h.op(op="load")
        assert (time.time() - start) * 1000 >= 8


# --- faults inside a body ----------------------------------------------------
class _FaultCtx:
    ctrl = None

    def make_error(self, code, msg):
        from projectname_sdk.core.error import ProjectNameError
        return ProjectNameError(code, msg, self)


class _Chunks:
    def __init__(self):
        self.parts = [b"abcde", b"fghij"]

    def read(self, size=-1):
        if not self.parts:
            return b""
        part = self.parts[0]
        n = len(part) if size < 0 else min(size, len(part))
        self.parts[0] = part[n:]
        if not self.parts[0]:
            self.parts.pop(0)
        return part[:n]


def _fault_answer(status=200, body=True):
    out = {"status": status, "statusText": "OK", "headers": {}}
    if body:
        out["body"] = _Chunks()
    return out


def _fault_read(res):
    body = res.get("stream") or res.get("body")
    got = b""
    if body is None:
        return got, None
    try:
        while True:
            chunk = body.read(3)
            if not chunk:
                return got, None
            got += chunk
    except Exception as err:
        return got, err


# The wrappers that carry the faults: netsim's, where the SDK has it, and the
# test feature's net.
def _fault_wrappers(opts, inner):
    from types import SimpleNamespace
    from projectname_sdk.feature.test_feature import ProjectNameTestFeature
    out = {}
    if has_feature("netsim"):
        from projectname_sdk.feature.netsim_feature import ProjectNameNetsimFeature
        ctx = SimpleNamespace(client=SimpleNamespace(), utility=SimpleNamespace(fetcher=inner))
        ProjectNameNetsimFeature().init(ctx, dict(opts, active=True))
        out["netsim"] = ctx.utility.fetcher
    out["test"] = ProjectNameTestFeature().make_netsim(opts, inner)
    return out


_MOVING = {"transfer": {"slot": "", "direction": "read"}}


@pytest.mark.parametrize("via", [
    pytest.param("netsim", marks=pytest.mark.skipif(
        not has_feature("netsim"), reason="netsim not in this SDK")),
    "test",
])
class TestBodyFaults:

    def test_a_cut_ends_the_body_after_n_bytes_k_times(self, via):
        f = _fault_wrappers({"body": {"cut": {"after": 4, "times": 1}}},
                            lambda c, u, d: (_fault_answer(), None))[via]
        res, err = f(_FaultCtx(), "u", _MOVING)
        assert err is None and res["status"] == 200
        got, failed = _fault_read(res)
        assert got == b"abcd" and getattr(failed, "code", None) == "netsim_cut"
        assert _fault_read(f(_FaultCtx(), "u", _MOVING)[0]) == (b"abcdefghij", None)

    def test_corrupt_flips_the_byte_at_an_offset(self, via):
        f = _fault_wrappers({"body": {"corrupt": {"at": 6, "times": 2}}},
                            lambda c, u, d: (_fault_answer(), None))[via]
        flipped = b"abcdef" + bytes([ord("g") ^ 0xFF]) + b"hij"
        for want in (flipped, flipped, b"abcdefghij"):
            assert _fault_read(f(_FaultCtx(), "u", _MOVING)[0]) == (want, None)

    def test_a_stall_waits_through_the_injected_sleep(self, via):
        slept = []
        f = _fault_wrappers({"sleep": slept.append,
                             "body": {"stall": {"after": 3, "ms": 250}}},
                            lambda c, u, d: (_fault_answer(), None))[via]
        assert _fault_read(f(_FaultCtx(), "u", _MOVING)[0]) == (b"abcdefghij", None)
        assert slept == [250]

    def test_a_failure_no_body_or_a_record_request_is_untouched(self, via):
        for status, body, fetchdef, want in ((404, True, _MOVING, b"abcdefghij"),
                                             (200, False, _MOVING, b""),
                                             (200, True, {}, b"abcdefghij")):
            f = _fault_wrappers({"body": {"cut": {"after": 1}}},
                                lambda c, u, d, s=status, b=body: (_fault_answer(s, b), None))[via]
            assert _fault_read(f(_FaultCtx(), "u", fetchdef)[0]) == (want, None)
            if 200 == status and body:
                got, failed = _fault_read(f(_FaultCtx(), "u", _MOVING)[0])
                assert getattr(failed, "code", None) == "netsim_cut", \
                    "the fault was spent on an answer it does not touch"

    def test_a_negative_times_counts_as_one(self, via):
        f = _fault_wrappers({"body": {"cut": {"after": 2, "times": -1}}},
                            lambda c, u, d: (_fault_answer(), None))[via]
        got, failed = _fault_read(f(_FaultCtx(), "u", _MOVING)[0])
        assert got == b"ab" and getattr(failed, "code", None) == "netsim_cut"


# --- retry ------------------------------------------------------------------
@pytest.mark.skipif(not has_feature("retry"), reason="retry not in this SDK")
class TestRetryFeature:

    # Drives netsim as the simulated network: runnable only when this
    # SDK was generated with it (the harness skips absent features).
    @pytest.mark.skipif(not has_feature("netsim"),
                        reason="netsim not in this SDK")
    def test_retries_transient_failures_then_succeeds(self):
        clock = make_clock()
        h = make_client([
            {"name": "netsim", "options": {"failTimes": 2, "failStatus": 503}},
            {"name": "retry", "options": {"retries": 3, "minDelay": 10,
                                          "jitter": False, "sleep": clock.sleep}},
        ])
        assert h.op(op="load")["ok"] is True
        assert h.client._retry["attempts"] == 2

    # Drives netsim as the simulated network: runnable only when this
    # SDK was generated with it (the harness skips absent features).
    @pytest.mark.skipif(not has_feature("netsim"),
                        reason="netsim not in this SDK")
    def test_gives_up_after_the_budget(self):
        clock = make_clock()
        h = make_client([
            {"name": "netsim", "options": {"failTimes": 9, "failStatus": 500}},
            {"name": "retry", "options": {"retries": 2, "minDelay": 1,
                                          "jitter": False, "sleep": clock.sleep}},
        ])
        assert h.op(op="load")["result"].status == 500

    @MAX_CASES
    def test_keeps_the_last_max_records(self, records, kept, options):
        clock = make_clock()
        server, _calls = recording_server(
            lambda n, _fd: make_response(503 if n <= records else 200, {}))
        h = make_client([{"name": "retry",
                          "options": dict(options, retries=records, minDelay=1, factor=1,
                                          jitter=False, sleep=clock.sleep)}],
                        server=server)
        assert h.op(op="load")["ok"] is True
        track = h.client._retry
        assert (track["attempts"], len(track["retries"])) == (records, kept)
        assert [r["attempt"] for r in track["retries"][:1]] == [2] * min(kept, 1)

    def test_does_not_retry_a_non_retryable_status(self):
        server, calls = recording_server(lambda _n, _fd: make_response(404))
        h = make_client([{"name": "retry",
                          "options": {"retries": 3, "minDelay": 0}}],
                        server=server)
        h.op(op="load")
        assert len(calls) == 1

    def test_retries_a_raised_transport_error_then_reraises(self):
        clock = make_clock()
        state = {"n": 0}

        def server(_ctx, _url, _fetchdef):
            state["n"] += 1
            raise RuntimeError("boom")

        h = make_client([{"name": "retry",
                          "options": {"retries": 2, "minDelay": 1,
                                      "jitter": False, "sleep": clock.sleep}}],
                        server=server)
        res = h.op(op="load")
        assert res["ok"] is False
        assert state["n"] == 3

    @pytest.mark.parametrize("raised", [True, False])
    @pytest.mark.parametrize("code, want", [
        ("fetch_getonly_block", [1, 0, 0]), ("fetch_tls", [1, 0, 0]),
        ("hmac_secret", [1, 0, 0]), ("request_aborted", [1, 0, 0]), ("request_body_encode", [1, 0, 0]),
        ("timeout", [3, 2, 3]), ("netsim_conn", [3, 2, 3]), (None, [3, 2, 3])])
    def test_a_refusal_of_the_sdks_own_is_not_repeated_a_failure_is(self, code, want, raised):
        clock = make_clock()
        calls = []

        def server(ctx, _url, _fetchdef):
            calls.append(code)
            err = RuntimeError("no answer") if code is None else ctx.make_error(code, "no answer")
            if raised:
                raise err
            return None, err

        h = make_client([{"name": "retry",
                          "options": {"retries": 2, "minDelay": 1,
                                      "jitter": False, "sleep": clock.sleep}}],
                        server=server)
        assert h.op(op="load")["ok"] is False
        records = getattr(h.client, "_retry", {"retries": []})["retries"]
        assert [len(calls), len(records), clock.time] == want

    def test_a_fingerprint_that_is_none_is_refused_once(self):
        from projectname_sdk import ProjectNameSDK
        clock = make_clock()
        client = ProjectNameSDK(at_path({
            "base": "https://127.0.0.1:1", "auth": {"active": False}, "tls": {"fingerprint": "none"},
            "feature": {"retry": {"active": True, "sleep": clock.sleep}}}))
        res = client.direct({"path": "/w"})
        assert (res["err"].code, clock.time) == ("fetch_tls", 0)

    def test_retries_a_transport_error_result(self):
        state = {"n": 0}

        def server(ctx, _url, _fetchdef):
            state["n"] += 1
            if state["n"] < 2:
                return None, ctx.make_error("conn", "connection lost")
            return make_response(200, {"ok": True}), None

        h = make_client([{"name": "retry",
                          "options": {"retries": 3, "minDelay": 0}}],
                        server=server)
        assert h.op(op="load")["ok"] is True
        assert state["n"] == 2

    # Drives netsim as the simulated network: runnable only when this
    # SDK was generated with it (the harness skips absent features).
    @pytest.mark.skipif(not has_feature("netsim"),
                        reason="netsim not in this SDK")
    def test_honours_a_server_retry_after(self):
        clock = make_clock()
        h = make_client([
            {"name": "netsim", "options": {"rateLimitTimes": 1, "retryAfter": 2}},
            {"name": "retry", "options": {"retries": 2, "minDelay": 10,
                                          "maxDelay": 60000, "jitter": False,
                                          "sleep": clock.sleep}},
        ])
        assert h.op(op="load")["ok"] is True
        assert clock.time == 2000

    # Drives netsim as the simulated network: runnable only when this
    # SDK was generated with it (the harness skips absent features).
    @pytest.mark.skipif(not has_feature("netsim"),
                        reason="netsim not in this SDK")
    def test_default_jitter_path_still_succeeds(self):
        h = make_client([
            {"name": "netsim", "options": {"failTimes": 1}},
            {"name": "retry", "options": {"retries": 2, "minDelay": 0}},
        ])
        assert h.op(op="load")["ok"] is True

    def test_non_numeric_status_is_not_retryable(self):
        server, calls = recording_server(lambda _n, _fd: {
            "status": "weird", "json": lambda: {}, "headers": {}})
        h = make_client([{"name": "retry",
                          "options": {"retries": 3, "minDelay": 0}}],
                        server=server)
        h.op(op="load")
        assert len(calls) == 1

    def test_inactive_retry_does_not_wrap(self):
        server, calls = recording_server(lambda _n, _fd: make_response(503))
        h = make_client([{"name": "retry", "options": {"active": False}}],
                        server=server)
        h.op(op="load")
        assert len(calls) == 1

    def test_an_answer_retry_tries_again_after_is_let_go_once(self):
        clock = make_clock()
        bodies = []

        def server(_ctx, _url, _fetchdef):
            bodies.append(LetGo())
            return held(503 if len(bodies) < 3 else 200, bodies[-1]), None

        h = make_client([{"name": "retry",
                          "options": {"retries": 3, "minDelay": 1,
                                      "jitter": False, "sleep": clock.sleep}}],
                        server=server)
        assert h.op(op="load")["ok"] is True
        released = [body.released for body in bodies]
        assert [1, 1, 0] == released, "the answers were let go %s time(s)" % released

    def test_an_answer_a_spent_stream_is_not_sent_again_for_is_let_go_once(self):
        body = LetGo()
        h = make_client([{"name": "retry",
                          "options": {"retries": 3, "minDelay": 0}}],
                        server=lambda _ctx, _url, _fd: (held(503, body), None))
        res, err = h.utility.fetcher(h.rootctx, "http://api.test/widget",
                                     {"method": "PUT", "body": io.BytesIO(b"\x01")})
        assert res is None and "binary_source_spent" == getattr(err, "code", None), err
        assert 1 == body.released, "the answer was let go %d time(s)" % body.released

    def test_an_answer_in_hand_as_the_wait_is_aborted_is_let_go_once(self):
        body = LetGo()
        signal = threading.Event()
        h = make_client([{"name": "retry",
                          "options": {"retries": 3, "minDelay": 1, "jitter": False,
                                      "sleep": lambda _ms: signal.set()}}],
                        server=lambda _ctx, _url, _fd: (held(503, body), None))
        res = h.op(op="load", fetchdef={"signal": signal})
        assert "request_aborted" == getattr(res["error"], "code", None), res["error"]
        assert 1 == body.released, "the answer was let go %d time(s)" % body.released


# --- timeout ----------------------------------------------------------------
@pytest.mark.skipif(not has_feature("timeout"), reason="timeout not in this SDK")
class TestTimeoutFeature:

    # Drives netsim as the simulated network: runnable only when this
    # SDK was generated with it (the harness skips absent features).
    @pytest.mark.skipif(not has_feature("netsim"),
                        reason="netsim not in this SDK")
    def test_a_slow_request_times_out(self):
        clock = make_clock()
        h = make_client([
            {"name": "netsim", "options": {"latency": 80, "sleep": clock.sleep}},
            {"name": "timeout", "options": {"ms": 10, "now": clock.now}},
        ])
        res = h.op(op="load")
        assert res["error"].code == "timeout"
        assert h.client._timeout["count"] == 1

    def test_a_fast_request_passes_through(self):
        h = make_client([{"name": "timeout", "options": {"ms": 1000}}])
        assert h.op(op="load")["ok"] is True

    def test_ms_zero_or_less_disables_the_timeout(self):
        h = make_client([{"name": "timeout", "options": {"ms": 0}}])
        assert h.op(op="load")["ok"] is True

    def test_annotates_the_fetch_definition_with_a_timeout(self):
        server, calls = recording_server()
        h = make_client([{"name": "timeout", "options": {"ms": 5000}}],
                        server=server)
        h.op(op="load")
        assert calls[0]["fetchdef"]["timeout"] == 5.0

    def test_inactive_timeout_does_not_wrap(self):
        server, calls = recording_server()
        h = make_client([{"name": "timeout", "options": {"active": False}}],
                        server=server)
        h.op(op="load")
        assert "timeout" not in calls[0]["fetchdef"]

    def test_an_answer_that_comes_after_the_deadline_is_let_go_once(self):
        clock = make_clock()
        body = LetGo()

        def server(_ctx, _url, _fetchdef):
            clock.advance(80)
            return held(200, body), None

        h = make_client([{"name": "timeout", "options": {"ms": 10, "now": clock.now}}],
                        server=server)
        res = h.op(op="load")
        assert "timeout" == getattr(res["error"], "code", None), res["error"]
        assert 1 == body.released, "the late answer was let go %d time(s)" % body.released

    @pytest.mark.skipif(not has_feature("retry"), reason="retry not in this SDK")
    def test_a_deadline_ends_the_retry_beneath_it(self):
        asked = []

        def server(_ctx, url, fetchdef):
            asked.append(url)
            fetchdef["signal"].wait(5)
            return None, Exception("the request was ended")

        h = make_client([{"name": "retry", "options": {"minDelay": 1}},
                         {"name": "timeout", "options": {"ms": 30}}], server=server)
        res = h.op(op="load")
        assert "timeout" == getattr(res["error"], "code", None), res["error"]
        assert 1 == len(asked), "requests"


_FILL = "x" * 20
_FILE = {"kind": "raw", "media": "image/png", "binary": True}

# An answer's status, type and text, what its point declares, and the body
# the pipeline gives.
_BODIES = {
    "json": (200, "application/json", '{"why": "%s"}' % _FILL, {"kind": "json"}, {"why": _FILL}),
    "events": (200, "text/event-stream", _FILL, {"kind": "json"}, {"$body": _FILL}),
    "error": (500, "application/json", '{"why": "%s"}' % _FILL, _FILE, {"why": _FILL}),
}
if "raw" in CODEC:
    _BODIES["text"] = (200, "text/csv", _FILL, {"kind": "raw", "media": "text/csv"}, {"$body": _FILL})
_TEXT = _BODIES.get("text", _BODIES["events"])


# The client options of each transport: the default, and the opt-in requests
# transport where requests is installed.
def _transports():
    if importlib.util.find_spec("requests") is None:
        return [{}]
    from projectname_sdk.utility.requests_fetch import requests_fetch
    return [{}, {"fetch": requests_fetch}]


# A server whose nth answer is a body in parts, one at once and one after
# each wait.
class _SlowServer:
    def __init__(self, body, reply):
        self.sent = 0
        self._quit = threading.Event()
        status, ctype, text = body[:3]
        outer = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                outer.sent += 1
                parts, wait = reply(outer.sent)
                size = (len(text) + parts - 1) // parts
                self.send_response(status)
                self.send_header("content-type", ctype)
                self.end_headers()
                try:
                    for at in range(0, len(text), size):
                        if 0 < at and outer._quit.wait(wait):
                            return
                        self.wfile.write(text[at:at + size].encode("utf-8"))
                        self.wfile.flush()
                except OSError:
                    pass

            def log_message(self, *_args):
                pass

        self._http = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.base = "http://127.0.0.1:%d" % self._http.server_port

    def __enter__(self):
        threading.Thread(target=self._http.serve_forever, args=(0.01,), daemon=True).start()
        return self

    def __exit__(self, *_exc):
        self._quit.set()
        self._http.shutdown()
        self._http.server_close()


# A caller's body in tens of characters, the second after a wait or an error.
class _Source(LetGo):
    def __init__(self, text, wait=0, after=None):
        super().__init__()
        self.text = text
        self.wait = wait
        self.after = after
        self.sent = 0

    def read(self, _size=-1):
        if 0 < self.sent:
            time.sleep(self.wait)
            if self.after is not None:
                raise self.after
        part = self.text[self.sent:self.sent + 10].encode("utf-8")
        self.sent += len(part)
        return part


# The headers of an answer come at once and its body later: the deadline
# holds until the body has been read.
@pytest.mark.skipif(not has_feature("timeout"), reason="timeout not in this SDK")
class TestTimeoutBody:

    # One request through the pipeline's own steps, under a deadline of ms.
    def _read(self, body, ms, base="http://h", fetch=None, **options):
        if fetch is not None:
            options["system"] = {"fetch": fetch}
        client = ProjectNameSDK(at_path({
            "base": base, "auth": {"active": False}, "feature": {
                "timeout": {"active": True, "ms": ms}, "retry": {"active": False}}, **options}))
        utility = client.get_utility()
        ctx = utility.make_context({"opname": "load"}, client.get_root_ctx())
        ctx.op = ProjectNameOperation({"entity": "thing", "name": "load"})
        ctx.point = {"response": body[3]}
        ctx.spec = ProjectNameSpec({
            "base": base, "path": "thing", "method": "GET", "headers": {}, "step": "s"})
        utility.make_request(ctx)
        utility.make_response(ctx)
        return ctx.result

    # A transport of the caller's that answers so.
    def _answers(self, kind, **more):
        return lambda _url, _fetchdef: ({
            "status": kind[0], "statusText": "OK", "headers": {"content-type": kind[1]}, **more}, None)

    @pytest.mark.parametrize("fetch", _transports())
    @pytest.mark.parametrize("name", _BODIES)
    def test_a_body_that_comes_before_the_deadline_is_read_as_ever(self, name, fetch):
        body = _BODIES[name]
        with _SlowServer(body, lambda _n: (5, 0.005)) as server:
            result = self._read(body, 20000, server.base, **fetch)
        assert (400 <= body[0]) == (result.err is not None), result.err
        assert body[4] == result.body

    @pytest.mark.parametrize("fetch", _transports())
    @pytest.mark.parametrize("name", _BODIES)
    def test_a_body_that_stalls_or_trickles_fails_at_the_deadline(self, name, fetch):
        for parts, wait in ((2, 3), (20, 0.15)):
            with _SlowServer(_BODIES[name], lambda _n: (parts, wait)) as server:
                began = time.monotonic()
                result = self._read(_BODIES[name], 200, server.base, **fetch)
                took = time.monotonic() - began
            assert "timeout" == getattr(result.err, "code", None), (parts, result.err)
            assert took < 2, (parts, took)

    @pytest.mark.parametrize("fetch", _transports())
    def test_a_raw_request_is_held_to_it_too(self, fetch):
        with _SlowServer(_BODIES["json"], lambda _n: (20, 0.15)) as server:
            client = ProjectNameSDK(at_path({
                "base": server.base, "auth": {"active": False}, **({"system": fetch} if fetch else {}),
                "feature": {"timeout": {"active": True, "ms": 200}, "retry": {"active": False}}}))
            began = time.monotonic()
            res = client.direct({"path": "thing"})
            took = time.monotonic() - began
        assert "timeout" == getattr(res.get("err"), "code", None), res
        assert took < 2, took

    # On Windows the clock of a deadline moves in steps of 16 ms. Here it is
    # made to, and a wait that ends with the deadline can end before a step.
    @pytest.mark.parametrize("fetch", _transports())
    def test_a_deadline_is_a_timeout_where_the_clock_moves_in_steps(self, fetch, monkeypatch):
        if time.get_clock_info("monotonic").resolution < 0.001:
            from projectname_sdk.utility import fetcher
            clock, step = time.monotonic, 0.016
            monkeypatch.setattr(time, "monotonic", lambda: clock() // step * step)
            monkeypatch.setattr(fetcher, "_CLOCK_STEP", step, raising=False)
        body = _BODIES["json"]
        for reply in (lambda _n: (2, 1), lambda _n: time.sleep(1) or (1, 0)):
            with _SlowServer(body, reply) as server:
                for _ in range(8):
                    err = self._read(body, 40, server.base, **fetch).err
                    assert "timeout" == getattr(err, "code", None), err

    # The caller's own read cannot be ended, so it is late once it returns.
    def test_a_transport_whose_answer_reads_its_body_late_is_held_to_it(self):
        body = _BODIES["json"]
        fetch = self._answers(body, body="late", json=lambda: time.sleep(0.05))
        assert "timeout" == getattr(self._read(body, 10, fetch=fetch).err, "code", None)

    def test_an_answer_is_let_go_once_whether_it_is_late_or_read(self):
        for body in (_TEXT, _BODIES["error"]):
            for ms, wait, code in ((20, 0.05, "timeout"),
                                   (20000, 0, "request_status" if 400 <= body[0] else None)):
                source = _Source(body[2], wait)
                result = self._read(body, ms, fetch=self._answers(body, body=source))
                assert (code, 1) == (getattr(result.err, "code", None), source.released), result.err

    def test_a_body_that_breaks_off_is_a_failed_read(self):
        cut = OSError("cut")
        source = _Source(_FILL, after=cut)
        err = self._read(_TEXT, 20000, fetch=self._answers(_TEXT, body=source)).err
        assert ("response_body_read", cut, 1) == (err.code, err.__cause__, source.released)

    # A long text stops at the bound, and a file is not the pipeline's to read.
    def test_a_body_is_read_no_further_than_the_pipeline_reads_it(self):
        cases = [(_TEXT, "", 70, "response_too_large"), (_TEXT, "1000", 0, "response_too_large")]
        if "raw" in CODEC:
            cases.append(((200, "image/png", "", _FILE), "", 0, None))
        for body, length, most, code in cases:
            source = _Source("x" * 1000)
            headers = {"content-type": body[1], "content-length": length}
            result = self._read(body, 20000, limit={"buffer": 64},
                                fetch=self._answers(body, headers=headers, body=source))
            assert (code, most, 1) == (getattr(result.err, "code", None), source.sent, source.released)

    @pytest.mark.skipif(not has_feature("retry"), reason="retry not in this SDK")
    def test_retry_tries_an_attempt_again_whose_body_stalls(self):
        with _SlowServer(_TEXT, lambda n: (2 if 1 == n else 1, 3)) as server:
            result = self._read(_TEXT, 0, server.base, feature=[
                {"name": "timeout", "active": True, "ms": 200},
                {"name": "retry", "active": True, "count": 1, "delay": {"min": 0}}])
        assert (None, _FILL, 2) == (result.err, result.text, server.sent)


# --- ratelimit ----------------------------------------------------------------
@pytest.mark.skipif(not has_feature("ratelimit"),
                    reason="ratelimit not in this SDK")
class TestRatelimitFeature:

    def test_throttles_once_the_burst_is_spent(self):
        clock = make_clock()
        h = make_client([{"name": "ratelimit",
                          "options": {"rate": 1, "burst": 2,
                                      "now": clock.now, "sleep": clock.sleep}}])
        h.op(op="load")
        h.op(op="load")
        h.op(op="load")
        assert h.client._ratelimit["throttled"] == 1
        assert clock.time > 0

    def test_burst_defaults_to_rate_and_refills_over_time(self):
        clock = make_clock()
        h = make_client([{"name": "ratelimit",
                          "options": {"rate": 2,
                                      "now": clock.now, "sleep": clock.sleep}}])
        h.op(op="load")
        h.op(op="load")
        clock.advance(1000)  # refill
        h.op(op="load")
        track = getattr(h.client, "_ratelimit", None)
        assert (0 if track is None else track["throttled"]) == 0

    def test_inactive_ratelimit_does_not_wrap(self):
        h = make_client([{"name": "ratelimit", "options": {"active": False}}])
        assert h.op(op="load")["ok"] is True
        assert getattr(h.client, "_ratelimit", None) is None


# --- cache --------------------------------------------------------------------
@pytest.mark.skipif(not has_feature("cache"), reason="cache not in this SDK")
class TestCacheFeature:

    def test_serves_a_repeated_read_from_cache(self):
        server, calls = recording_server()
        h = make_client([{"name": "cache", "options": {"ttl": 10000}}],
                        server=server)
        a = h.op(op="load", path="/w/1")
        b = h.op(op="load", path="/w/1")
        assert len(calls) == 1
        assert a["data"] == b["data"]
        assert h.client._cache["hit"] == 1

    def test_does_not_cache_non_get(self):
        server, calls = recording_server()
        h = make_client([{"name": "cache"}], server=server)
        h.op(op="create", path="/w")
        h.op(op="create", path="/w")
        assert len(calls) == 2

    def test_an_empty_methods_list_caches_nothing(self):
        server, calls = recording_server()
        h = make_client([{"name": "cache", "options": {"methods": []}}],
                        server=server)
        h.op(op="load", path="/w")
        h.op(op="load", path="/w")
        assert len(calls) == 2

    def test_does_not_cache_a_non_2xx(self):
        server, calls = recording_server(lambda _n, _fd: make_response(500))
        h = make_client([{"name": "cache"}], server=server)
        h.op(op="load", path="/w")
        h.op(op="load", path="/w")
        assert len(calls) == 2
        assert h.client._cache["bypass"] == 2

    def test_does_not_cache_an_answer_that_says_to_ask_again(self):
        server, _calls = recording_server(
            lambda n, _fd: make_response(202, {"n": n}, {} if 2 == n else {"Retry-After": "1"}))
        h = make_client([{"name": "cache"}], server=server)
        assert [h.op(op="load", path="/w")["data"]["n"] for _ in range(3)] == [1, 2, 2]
        assert h.client._cache == {"hit": 1, "miss": 1, "bypass": 1}

    def test_asks_each_time_for_the_answer_of_a_point_that_hands_out_a_link_to_a_file(self):
        server, calls = recording_server(
            lambda n, _fd: make_texted('{"url":"https://files.example.test/e1?sig=%d"}' % n))
        h = make_client([{"name": "cache", "options": {"ttl": 10000}}], server=server)

        def load(point):
            return h.op(op="load", path="/episode/e1/audio-link", point=point)["data"]["url"]

        linked = {"links": [{"url": "url", "slot": "audio", "dir": "read"}]}
        assert load(linked) == "https://files.example.test/e1?sig=1"
        assert load(linked) == "https://files.example.test/e1?sig=2"
        assert h.client._cache == {"hit": 0, "miss": 0, "bypass": 2}
        assert len(h.feature("cache").store) == 0

        # Another point's answer is stored as before.
        assert load({}) == load({})
        assert len(calls) == 3

    def test_refetches_after_the_ttl(self):
        clock = make_clock()
        server, calls = recording_server()
        h = make_client([{"name": "cache",
                          "options": {"ttl": 1000, "now": clock.now}}],
                        server=server)
        h.op(op="load", path="/w")
        clock.advance(1500)
        h.op(op="load", path="/w")
        assert len(calls) == 2

    def test_evicts_the_oldest_entry_past_max(self):
        server, calls = recording_server()
        h = make_client([{"name": "cache",
                          "options": {"ttl": 10000, "max": 1}}],
                        server=server)
        h.op(op="load", path="/a")
        h.op(op="load", path="/b")  # evicts /a
        h.op(op="load", path="/a")  # miss again
        assert len(calls) == 3

    def test_replayed_body_is_rereadable(self):
        server, calls = recording_server(
            lambda _n, _fd: make_response(200, {"v": 1}))
        h = make_client([{"name": "cache", "options": {"ttl": 10000}}],
                        server=server)
        res = h.op(op="load", path="/w")
        json_func = res["ctx"].response["json"]
        assert json_func() == {"v": 1}
        assert json_func() == {"v": 1}

    def test_each_answer_has_a_body_of_its_own(self):
        text = ('{"id":"w1","list":[1,{"deep":true}],"whole":3,"part":1.5,'
                '"none":null,"empty":[],"bare":{}}')
        server, calls = recording_server(lambda _n, _fd: make_texted(text))
        h = make_client([{"name": "cache", "options": {"ttl": 10000}}],
                        server=server)
        want = json.loads(text)
        miss = h.op(op="load", path="/w/1")
        hit = h.op(op="load", path="/w/1")
        for seen in (miss["data"], hit["data"]):
            assert repr(seen) == repr(want)
            seen["list"][1]["deep"] = "changed"
            seen["id"] = "changed"
            later = h.op(op="load", path="/w/1")["data"]
            assert later == want, "a change to one answer reached a later one"
        assert len(calls) == 1
        assert hit["ctx"].response["body"] == text
        for entry in h.feature("cache").store.values():
            assert entry["snapshot"]["data"] is None, "the entry holds a parsed body beside the text"
            assert entry["size"] == len(text)

    def test_a_byte_order_mark_stays_in_the_text_alone(self):
        text = '\ufeff{"id":"w1"}'
        server, calls = recording_server(lambda _n, _fd: {**make_texted('{"id":"w1"}'), "body": text})
        h = make_client([{"name": "cache", "options": {"ttl": 10000}}],
                        server=server)
        for _ in range(2):
            res = h.op(op="load", path="/w/1")
            assert res["data"] == {"id": "w1"}
            assert res["ctx"].response["body"] == text
        assert len(calls) == 1
        assert [entry["size"] for entry in h.feature("cache").store.values()] == [len(text)]

    # Read from its text, the price would be a float.
    @pytest.mark.parametrize("text", ["not-used", '{"id":"w1","price":1.5,"list":[1,{"deep":true}]}'])
    def test_values_come_back_as_the_transport_gave_them(self, text):
        def made():
            return {"id": "w1", "price": Decimal("1.5"), "list": [1, {"deep": True}]}

        seed = made()
        server, calls = recording_server(
            lambda _n, _fd: dict(make_response(200, seed), body=text))
        h = make_client([{"name": "cache", "options": {"ttl": 10000}}],
                        server=server)
        for _ in range(2):
            seen = h.op(op="load", path="/w/1")["data"]
            assert repr(seen) == repr(made())
            seen["list"][1]["deep"] = "changed"
            seen["id"] = "changed"
            assert seed == made(), "a change reached the transport's own value"
        seed["id"] = "theirs"
        assert repr(h.op(op="load", path="/w/1")["data"]) == repr(made())
        assert len(calls) == 1

    @pytest.mark.parametrize("how", ["in place", "its own json"])
    def test_keeps_what_a_wrapper_beneath_it_changed(self, how):
        def reply(_n, _fd):
            res = make_texted('{"id":"w1","name":"theirs"}')
            if how == "in place":
                res["json"]()["name"] = "ours"
            else:
                res["json"] = lambda: {"id": "w1", "name": "ours"}
            return res

        server, calls = recording_server(reply)
        h = make_client([{"name": "cache", "options": {"ttl": 10000}}],
                        server=server)
        for _ in range(2):
            assert h.op(op="load", path="/w/1")["data"] == {"id": "w1", "name": "ours"}
        assert len(calls) == 1

    @pytest.mark.parametrize("make,reads", [
        pytest.param(lambda: make_texted('"' + "x" * 99 + '"'), 0, id="a-text-over-the-bound"),
        pytest.param(lambda: make_texted('"x"', {"cache-control": "no-store"}), 0, id="no-lifetime"),
        # How long values are shows only once they are read.
        pytest.param(lambda: make_response(200, "x" * 99), 1, id="values-over-the-bound"),
    ])
    def test_hands_on_unread_what_it_will_not_store(self, make, reads):
        res, seen = make(), []
        want = res["json"]()
        res["json"] = lambda: seen.append(want) or want
        h = make_client([{"name": "cache", "options": {"ttl": 10000, "size": {"max": 100}}}],
                        server=lambda _ctx, _url, _fd: (res, None))
        out, err = h.utility.fetcher(h.rootctx, "http://api.test/w/1", {"method": "GET"})
        assert err is None and len(seen) == reads
        assert out["json"]() == want
        assert h.client._cache["bypass"] == 1
        assert len(h.feature("cache").store) == 0

    @pytest.mark.parametrize("bound", [0, -1])
    def test_a_max_of_zero_or_below_stores_nothing(self, bound):
        server, _calls = recording_server(lambda n, _fd: make_texted('"' + str(n) + '"'))
        h = make_client([{"name": "cache", "options": {"max": bound}}], server=server)
        assert [h.op(op="load")["data"] for _ in range(2)] == ["1", "2"]
        assert h.client._cache == {"hit": 0, "miss": 0, "bypass": 2}
        assert len(h.feature("cache").store) == 0

    def test_bounds_the_text_of_the_store(self):
        sizes = {"/a": 40, "/b": 40, "/c": 40, "/large": 90, "/over": 101}
        calls = []

        def server(_ctx, url, _fd):
            calls.append(url)
            return make_texted('"' + "x" * (sizes[url.replace("http://api.test", "")] - 2) + '"'), None

        h = make_client([{"name": "cache", "options": {"ttl": 10000, "size": {"max": 100}}}],
                        server=server)
        steps = [
            ("/a", 1, 40), ("/b", 2, 80),
            # The oldest goes, and the two newest stay.
            ("/c", 3, 80), ("/b", 3, 80), ("/c", 3, 80),
            # Longer than the bound by itself: handed on whole, and nothing goes.
            ("/over", 4, 80), ("/b", 4, 80),
            ("/large", 5, 90), ("/large", 5, 90), ("/b", 6, 40),
        ]
        for n, (path, wanted, total) in enumerate(steps):
            data = h.op(op="load", path=path)["data"]
            assert (n, len(data)) == (n, sizes[path] - 2)
            assert (n, len(calls), h.feature("cache")._size) == (n, wanted, total)
        assert h.client._cache["bypass"] == 1

    def test_an_entry_gives_its_text_back(self):
        clock = make_clock()
        server, _calls = recording_server(
            lambda n, _fd: make_response(500) if n == 9 else make_texted('"' + str(n) + '"'))
        h = make_client([{"name": "cache",
                          "options": {"ttl": 10000, "max": 2, "now": clock.now}}],
                        server=server)
        steps = [
            ("load", "/a", 0, 3),
            ("load", "/a", 20000, 3),  # replaces the expired one
            ("load", "/b", 0, 6),
            ("load", "/c", 0, 6),  # evicts /a
            ("update", "/b", 0, 3),
            ("update", "/c", 0, 0),
            ("load", "/d", 0, 3),
            ("load", "/e", 20000, 6),
            ("load", "/d", 0, 3),  # expired, and the read then failed
        ]
        for op, path, wait, total in steps:
            clock.advance(wait)
            h.op(op=op, path=path)
            assert (op, path, h.feature("cache")._size) == (op, path, total)

    def test_a_body_that_declares_another_type_than_json_passes_by_unread(self):
        sent = []

        def reply(_n, _fd):
            res = make_response(200, None, {"content-type": "audio/wav"})
            res["body"] = b"RIFF"
            sent.append(res)
            return res

        server, calls = recording_server(reply)
        h = make_client([{"name": "cache"}], server=server)
        a = h.op(op="load", path="/w/1/audio")
        b = h.op(op="load", path="/w/1/audio")
        assert len(calls) == 2, "the body was stored"
        assert a["ctx"].response is sent[0], "the cache handed on a copy it had read"
        assert b["ctx"].response is sent[1]
        assert h.client._cache["bypass"] == 2

    def test_an_answer_the_replay_stands_in_for_its_body_unread_is_let_go_once(self):
        shapes = {}
        for shape, reads, mtype in (("no reader", False, None), ("a null body", True, None),
                                    ("read by its json", True, None),
                                    ("another type than json", False, "audio/wav")):
            body = LetGo()
            answer = held(200, body)
            if not reads:
                del answer["json"]
            if "a null body" == shape:
                answer.update(stream=body, body=None)
            if mtype is not None:
                answer["headers"] = {"content-type": mtype}
            server, _calls = recording_server(lambda _n, _fd, answer=answer: answer)
            h = make_client([{"name": "cache"}], server=server)
            h.op(op="load", path="/w/1")
            shapes[shape] = body.released
        assert {"no reader": 1, "a null body": 1, "read by its json": 0,
                "another type than json": 0} == shapes, "the answers were let go %s time(s)" % shapes

    def test_keys_on_the_request_headers(self):
        server, calls = recording_server()
        h = make_client([{"name": "cache", "options": {"ttl": 10000}}],
                        server=server)
        h.op(op="load", path="/w/1", headers={"x-tenant": "tenant-a"})
        h.op(op="load", path="/w/1", headers={"X-Tenant": "tenant-b"})
        assert len(calls) == 2
        h.op(op="load", path="/w/1", headers={"x-tenant": "tenant-b"})
        assert len(calls) == 2
        cache = [f for f in h.client.features if f.name == "cache"][0]
        assert "tenant-" not in "\n".join(cache.store.keys())

    # A feature, the names it gives its headers, and a header of the caller's.
    @pytest.mark.parametrize("name,headers,own", [
        ("clienttrack", {}, "X-Client-Id"),
        ("clienttrack", {"request": "X-Call"}, "X-Request-Id"),
        ("telemetry", {}, "X-Mine"),
        ("telemetry", {"trace": "X-A", "span": "X-B", "parent": "X-C"}, "traceparent"),
    ])
    def test_a_header_written_anew_for_each_call_stays_out_of_the_key(self, name, headers, own):
        if not has_feature(name):
            pytest.skip(name + " not in this SDK")
        server, calls = recording_server()
        h = make_client([{"name": "cache", "options": {"ttl": 10000}},
                         {"name": name, "options": {"headers": headers}}], server=server)
        sent = []
        for mine in [{}, {}, {own: "a"}, {own: "b"}, {own: "b"}]:
            h.op(op="load", path="/w/1", headers=mine)
            sent.append(len(calls))
        assert sent == [1, 1, 2, 3, 3]

    @pytest.mark.skipif(not has_feature("idempotency"), reason="idempotency not in this SDK")
    def test_idempotency_keys_keep_two_equal_writes_apart(self):
        server, calls = recording_server()
        h = make_client([{"name": "cache", "options": {"methods": ["GET", "POST"]}},
                         {"name": "idempotency"}], server=server)
        h.op(op="create", path="/w")
        h.op(op="create", path="/w")
        assert len(calls) == 2

    def test_a_write_drops_its_collection(self):
        server, calls = recording_server()
        h = make_client([{"name": "cache", "options": {"ttl": 10000}}],
                        server=server)
        paths = ["/w/1", "/w", "/w/1/part", "/other/1", "/w/2"]
        for path in paths:
            h.op(op="load", path=path)
        h.op(op="update", method="PUT", path="/w/1")
        for path in paths:
            h.op(op="load", path=path)
        assert len(calls) == 9
        assert h.client._cache["hit"] == 2

    def test_cache_control_prevents_storing(self):
        for control in ["no-store", "private", "No-Cache", "max-age=60, private"]:
            server, calls = recording_server(
                lambda _n, _fd: make_response(200, {"ok": True}, {"Cache-Control": control}))
            h = make_client([{"name": "cache", "options": {"ttl": 10000}}],
                            server=server)
            h.op(op="load", path="/w")
            h.op(op="load", path="/w")
            assert len(calls) == 2, control

    def test_max_age_caps_the_ttl(self):
        clock = make_clock()
        server, calls = recording_server(
            lambda _n, _fd: make_response(200, {"ok": True}, {"cache-control": "max-age=1"}))
        h = make_client([{"name": "cache",
                          "options": {"ttl": 10000, "now": clock.now}}],
                        server=server)
        h.op(op="load", path="/w")
        clock.advance(500)
        h.op(op="load", path="/w")
        assert len(calls) == 1
        clock.advance(600)
        h.op(op="load", path="/w")
        assert len(calls) == 2

    def test_a_max_age_of_thousands_of_digits_leaves_the_ttl_as_it_is(self):
        from projectname_sdk.feature.cache_feature import cache_lifetime
        assert 7 == cache_lifetime({"cache-control": "max-age=" + "9" * 5000}, 7)

    def test_inactive_cache_does_not_wrap(self):
        server, calls = recording_server()
        h = make_client([{"name": "cache", "options": {"active": False}}],
                        server=server)
        h.op(op="load", path="/x")
        h.op(op="load", path="/x")
        assert len(calls) == 2


# --- idempotency ----------------------------------------------------------------
@pytest.mark.skipif(not has_feature("idempotency"),
                    reason="idempotency not in this SDK")
class TestIdempotencyFeature:

    def test_adds_a_key_to_mutating_ops(self):
        server, calls = recording_server()
        h = make_client([{"name": "idempotency"}], server=server)
        h.op(op="create", path="/w")
        assert calls[0]["fetchdef"]["headers"].get("Idempotency-Key") is not None

    def test_adds_a_key_based_on_http_method(self):
        server, calls = recording_server()
        h = make_client([{"name": "idempotency"}], server=server)
        h.op(op="act", method="PUT", path="/w")
        assert calls[0]["fetchdef"]["headers"].get("Idempotency-Key") is not None

    def test_leaves_reads_untouched(self):
        server, calls = recording_server()
        h = make_client([{"name": "idempotency"}], server=server)
        h.op(op="load", path="/w/1")
        assert calls[0]["fetchdef"]["headers"].get("Idempotency-Key") is None

    def test_an_empty_methods_or_ops_list_names_none(self):
        for options, keyed in [({"methods": [], "ops": []}, False),
                               ({"methods": []}, True), ({"ops": []}, True)]:
            server, calls = recording_server()
            h = make_client([{"name": "idempotency", "options": options}],
                            server=server)
            h.op(op="create", path="/w")
            assert keyed is ("Idempotency-Key" in calls[0]["fetchdef"]["headers"])

    def test_preserves_a_caller_key_and_honours_a_custom_header(self):
        server, calls = recording_server()
        h = make_client([{"name": "idempotency",
                          "options": {"header": "X-Idem"}}], server=server)
        h.op(op="create", path="/w", headers={"X-Idem": "caller-1"})
        assert calls[0]["fetchdef"]["headers"]["X-Idem"] == "caller-1"

    def test_injectable_keygen_and_stat_tracking(self):
        server, calls = recording_server()
        h = make_client([{"name": "idempotency",
                          "options": {"keygen": lambda: "fixed-key"}}],
                        server=server)
        h.op(op="create", path="/w")
        assert calls[0]["fetchdef"]["headers"]["Idempotency-Key"] == "fixed-key"
        assert h.client._idempotency["issued"] == 1
        assert h.client._idempotency["last"] == "fixed-key"

    @pytest.mark.skipif(not has_feature("clienttrack"),
                        reason="clienttrack not in this SDK")
    def test_keys_and_ids_do_not_follow_a_seed(self):
        before = random.getstate()
        seen = []
        try:
            for _ in range(2):
                random.seed(42)
                server, calls = recording_server()
                h = make_client([{"name": "idempotency"}, {"name": "clienttrack"}],
                                server=server)
                h.op(op="create", path="/w")
                headers = calls[0]["fetchdef"]["headers"]
                seen += [headers[name] for name in
                         ("Idempotency-Key", "X-Client-Id", "X-Request-Id")]
        finally:
            random.setstate(before)
        assert len(set(seen)) == 6, seen
        assert re.fullmatch(r"[0-9a-f]{24}", seen[0])
        assert re.fullmatch(r"s-[0-9a-f]{18}", seen[1])
        assert re.fullmatch(r"r-[0-9a-f]{18}", seen[2])

    def test_inactive_idempotency_is_a_no_op(self):
        server, calls = recording_server()
        h = make_client([{"name": "idempotency", "options": {"active": False}}],
                        server=server)
        h.op(op="create", path="/w")
        assert calls[0]["fetchdef"]["headers"].get("Idempotency-Key") is None


# --- rbac ---------------------------------------------------------------------
@pytest.mark.skipif(not has_feature("rbac"), reason="rbac not in this SDK")
class TestRbacFeature:

    def test_denies_before_any_call(self):
        server, calls = recording_server()
        h = make_client([{"name": "rbac",
                          "options": {"rules": {"widget.remove": "admin"},
                                      "permissions": []}}], server=server)
        res = h.op(op="remove", path="/w/1")
        assert res["error"].code == "rbac_denied"
        assert len(calls) == 0
        assert h.client._rbac["denied"] == 1

    def test_allows_a_held_permission(self):
        h = make_client([{"name": "rbac",
                          "options": {"rules": {"widget.remove": "admin"},
                                      "permissions": ["admin"]}}])
        assert h.op(op="remove", path="/w/1")["ok"] is True
        assert h.client._rbac["allowed"] == 1

    def test_rule_by_op_name_and_wildcard_grant(self):
        h = make_client([{"name": "rbac",
                          "options": {"rules": {"load": "read"},
                                      "permissions": ["*"]}}])
        assert h.op(op="load")["ok"] is True

    def test_no_rule_allows_by_default_and_deny_true_blocks(self):
        allow = make_client([{"name": "rbac", "options": {"permissions": []}}])
        assert allow.op(op="load")["ok"] is True
        deny = make_client([{"name": "rbac",
                             "options": {"deny": True, "permissions": []}}])
        assert deny.op(op="load")["error"].code == "rbac_denied"

    def test_inactive_rbac_is_a_no_op(self):
        h = make_client([{"name": "rbac",
                          "options": {"active": False, "deny": True,
                                      "permissions": []}}])
        assert h.op(op="load")["ok"] is True


# --- metrics --------------------------------------------------------------------
@pytest.mark.skipif(not has_feature("metrics"), reason="metrics not in this SDK")
class TestMetricsFeature:

    # Drives netsim as the simulated network: runnable only when this
    # SDK was generated with it (the harness skips absent features).
    @pytest.mark.skipif(not has_feature("netsim"),
                        reason="netsim not in this SDK")
    def test_counts_ok_and_err_per_op(self):
        h = make_client([
            {"name": "netsim", "options": {"failTimes": 1, "failStatus": 500}},
            {"name": "metrics", "options": {}},
        ])
        h.op(op="load")
        h.op(op="load")
        h.op(op="list")
        metrics = h.client._metrics
        assert metrics["total"]["count"] == 3
        assert metrics["total"]["ok"] == 2
        assert metrics["total"]["err"] == 1
        assert metrics["ops"]["widget.load"]["count"] == 2

    def test_sink_gets_the_counters_once_per_operation(self):
        seen = []
        h = make_client([{"name": "metrics", "options": {"sink": seen.append}}])
        h.op(op="load")
        h.op(op="list")
        assert [m["total"]["count"] for m in seen] == [1, 2]
        assert seen[1]["ops"]["widget.list"]["count"] == 1

    def test_injected_clock_records_duration(self):
        clock = make_clock()

        def server(_ctx, _url, _fetchdef):
            clock.advance(25)
            return make_response(200, {"ok": True}), None

        h = make_client([{"name": "metrics", "options": {"now": clock.now}}],
                        server=server)
        h.op(op="load")
        assert h.client._metrics["total"]["totalMs"] == 25
        assert h.client._metrics["total"]["maxMs"] == 25

    def test_inactive_metrics_records_nothing(self):
        h = make_client([{"name": "metrics", "options": {"active": False}}])
        h.op(op="load")
        assert h.client._metrics["total"]["count"] == 0


# --- sensitive names --------------------------------------------------------------
# clean masks a value by the name of its field, and an operation or an actor is
# no field: a name holding a sensitive word reaches the sink in full.
class TestSensitiveNames:

    @pytest.mark.skipif(not has_feature("metrics"), reason="metrics not in this SDK")
    def test_metrics_the_sink_gets_the_counters_of_each_such_operation(self):
        seen = []
        h = make_client([{"name": "metrics", "options": {"sink": seen.append}}])
        h.op(entity="api_key_scope", op="list")
        h.op(entity="token", op="load")
        assert len(seen) == 2
        assert seen[1]["ops"]["api_key_scope.list"]["count"] == 1
        assert seen[1]["ops"]["token.load"]["count"] == 1
        assert seen[1]["total"]["count"] == 2

    @pytest.mark.skipif(not has_feature("cost"), reason="cost not in this SDK")
    def test_cost_the_sink_gets_each_such_actor_and_operation(self):
        sink = []
        h = make_client([{"name": "cost", "options": {"unit": 1, "sink": sink.append}}])
        h.op(entity="api_key_scope", op="list", ctrl={"actor": "token-bot"})
        assert sink[0]["entity"] == "api_key_scope"
        assert sink[0]["actor"] == "token-bot"
        assert h.client._cost["ops"]["api_key_scope.list"] == {"calls": 1, "amount": 1}
        assert h.client._cost["actors"]["token-bot"] == {"calls": 1, "amount": 1}


# --- telemetry --------------------------------------------------------------------
@pytest.mark.skipif(not has_feature("telemetry"),
                    reason="telemetry not in this SDK")
class TestTelemetryFeature:

    def test_opens_spans_and_propagates_trace_headers(self):
        server, calls = recording_server()
        spans = []
        h = make_client([{"name": "telemetry",
                          "options": {"exporter": spans.append}}],
                        server=server)
        res = h.op(op="load")
        assert res["ok"] is True
        assert len(h.client._telemetry["spans"]) == 1
        assert len(spans) == 1
        sent = calls[0]["fetchdef"]["headers"]
        assert sent["X-Trace-Id"] == h.client._telemetry["spans"][0]["traceId"]
        assert re.match(r"^00-.+-.+-01$", sent["traceparent"])

    # Drives netsim as the simulated network: runnable only when this
    # SDK was generated with it (the harness skips absent features).
    @pytest.mark.skipif(not has_feature("netsim"),
                        reason="netsim not in this SDK")
    def test_records_a_failed_span_on_error(self):
        h = make_client([
            {"name": "netsim", "options": {"failTimes": 1, "failStatus": 500}},
            {"name": "telemetry", "options": {}},
        ])
        h.op(op="load")
        assert h.client._telemetry["spans"][0]["ok"] is False

    # Drives netsim as the simulated network: runnable only when this
    # SDK was generated with it (the harness skips absent features).
    @pytest.mark.skipif(not has_feature("netsim"),
                        reason="netsim not in this SDK")
    def test_closes_each_span_exactly_once(self):
        h = make_client([
            {"name": "netsim", "options": {"failTimes": 1, "failStatus": 500}},
            {"name": "telemetry", "options": {}},
        ])
        h.op(op="load")
        assert len(h.client._telemetry["spans"]) == 1
        assert h.client._telemetry["active"] == 0

    def test_injected_idgen_and_clock(self):
        h = make_client([{"name": "telemetry",
                          "options": {"idgen": lambda kind: kind + "-X",
                                      "now": lambda: 5}}])
        h.op(op="load")
        span = h.client._telemetry["spans"][0]
        assert span["traceId"] == "trace-X"
        assert span["durationMs"] == 0

    def test_default_id_generation_and_no_exporter(self):
        h = make_client([{"name": "telemetry"}])
        h.op(op="load")
        span = h.client._telemetry["spans"][0]
        assert re.fullmatch(r"[0-9a-f]{32}", span["traceId"]) and span["traceId"].strip("0")
        assert re.fullmatch(r"[0-9a-f]{16}", span["spanId"]) and span["spanId"].strip("0")

    @MAX_CASES
    def test_keeps_the_last_max_spans(self, records, kept, options):
        exported = []
        h = make_client([{"name": "telemetry",
                          "options": dict(options, exporter=exported.append)}])
        for n in range(1, records + 1):
            h.op(op="load", entity="w" + str(n))
        track = h.client._telemetry
        assert (len(exported), len(track["spans"]), track["active"]) == (records, kept, 0)
        assert [s["name"] for s in track["spans"][:1]] == ["w2.load"] * min(kept, 1)

    def test_inactive_telemetry_records_nothing(self):
        h = make_client([{"name": "telemetry", "options": {"active": False}}])
        h.op(op="load")
        assert len(h.client._telemetry["spans"]) == 0


# --- debug ---------------------------------------------------------------------
@pytest.mark.skipif(not has_feature("debug"), reason="debug not in this SDK")
class TestDebugFeature:

    def test_captures_a_redacted_trace_and_honours_on_entry_and_max(self):
        seen = []
        h = make_client([{"name": "debug",
                          "options": {"max": 1, "onEntry": seen.append}}])
        h.op(op="load", headers={"authorization": "Bearer secret"})
        h.op(op="list")
        entries = h.client._debug["entries"]
        assert len(entries) == 1  # ring buffer capped at max
        assert len(seen) == 2
        assert seen[0]["headers"]["authorization"] == "[redacted]"

    @pytest.mark.parametrize("bound", [0, -1])
    def test_a_max_of_zero_or_below_keeps_nothing(self, bound):
        seen = []
        h = make_client([{"name": "debug", "options": {"max": bound, "onEntry": seen.append}}])
        h.op(op="load")
        h.op(op="list")
        assert (len(h.client._debug["entries"]), len(seen)) == (0, 2)

    # Drives netsim as the simulated network: runnable only when this
    # SDK was generated with it (the harness skips absent features).
    @pytest.mark.skipif(not has_feature("netsim"),
                        reason="netsim not in this SDK")
    def test_captures_failures(self):
        h = make_client([
            {"name": "netsim", "options": {"failTimes": 1, "failStatus": 500}},
            {"name": "debug", "options": {}},
        ])
        h.op(op="load")
        assert h.client._debug["entries"][0]["ok"] is False
        assert h.client._debug["entries"][0]["status"] == 500

    def test_injected_clock_and_custom_redact(self):
        h = make_client([{"name": "debug",
                          "options": {"now": lambda: 7,
                                      "redact": ["x-secret"]}}])
        h.op(op="load", headers={"x-secret": "hide", "x-ok": "show"})
        entry = h.client._debug["entries"][0]
        assert entry["headers"]["x-secret"] == "[redacted]"
        assert entry["headers"]["x-ok"] == "show"
        assert entry["durationMs"] == 0

    def test_inactive_debug_records_nothing(self):
        h = make_client([{"name": "debug", "options": {"active": False}}])
        h.op(op="load")
        assert len(h.client._debug["entries"]) == 0

    def test_trace_off_by_default_and_on_records_context_spec_fetchdef(self):
        off = make_client([{"name": "debug"}])
        off.op(op="load")
        assert "trace" not in off.client._debug["entries"][0]

        h = make_client([{"name": "debug", "options": {"trace": True}}])
        h.op(op="create", reqdata={"name": "w1"}, query={"q": "x"},
             body={"name": "w1"},
             headers={"authorization": "Bearer secret", "x-plain": "kept"})
        trace = h.client._debug["entries"][0]["trace"]
        assert trace["context"]["op"] == "create"
        assert trace["context"]["reqdata"] == ["name"]
        assert trace["spec"]["method"] == "POST"
        assert trace["spec"]["query"] == {"q": "x"}
        assert trace["spec"]["body"] == {"name": "w1"}
        assert trace["spec"]["headers"]["authorization"] == "[redacted]"
        assert trace["fetchdef"]["method"] == "POST"
        assert "q=x" in trace["fetchdef"]["url"]
        assert trace["fetchdef"]["headers"]["x-plain"] == "kept"

    def test_trace_keeps_the_body_size_never_a_sensitive_field(self):
        field = "CANARY-PW-j4k8m2n6p0"
        seen = []
        server, calls = recording_server()
        h = make_client([{"name": "debug",
                          "options": {"trace": True, "onEntry": seen.append}}],
                        server=server)
        data = {"name": "w1", "password": field}
        h.op(op="create", reqdata=data, body=data)
        sent = calls[0]["fetchdef"]["body"]
        assert isinstance(sent, str) and field in sent
        for out in [h.client._debug["entries"], *seen]:
            assert field not in json.dumps(out, default=str)
        fetchdef = h.client._debug["entries"][0]["trace"]["fetchdef"]
        assert fetchdef["bodySize"] == len(sent)
        assert "body" not in fetchdef


# --- audit ---------------------------------------------------------------------
@pytest.mark.skipif(not has_feature("audit"), reason="audit not in this SDK")
class TestAuditFeature:

    @pytest.mark.parametrize("bound", [0, -1])
    def test_a_max_of_zero_or_below_keeps_nothing(self, bound):
        sink = []
        h = make_client([{"name": "audit", "options": {"max": bound, "sink": sink.append}}])
        h.op(op="load")
        h.op(op="list")
        assert (len(h.client._audit["records"]), len(sink)) == (0, 2)

    # Drives netsim as the simulated network: runnable only when this
    # SDK was generated with it (the harness skips absent features).
    @pytest.mark.skipif(not has_feature("netsim"),
                        reason="netsim not in this SDK")
    def test_one_record_per_op_with_sink_and_actor(self):
        sink = []
        h = make_client([
            {"name": "netsim", "options": {"failTimes": 1, "failStatus": 500}},
            {"name": "audit", "options": {"actor": "svc",
                                          "sink": sink.append, "max": 5}},
        ])
        h.op(op="remove", path="/w/1")
        h.op(op="load", ctrl={"actor": "per-call"})
        records = h.client._audit["records"]
        assert len(records) == 2
        assert records[0]["outcome"] == "error"
        assert records[0]["actor"] == "svc"
        assert records[1]["actor"] == "per-call"
        assert records[1]["outcome"] == "ok"
        assert len(sink) == 2

    def test_default_actor_and_injected_clock(self):
        h = make_client([{"name": "audit", "options": {"now": lambda: 42}}])
        h.op(op="load")
        record = h.client._audit["records"][0]
        assert record["actor"] == "anonymous"
        assert record["ts"] == 42
        assert record["entity"] == "widget"
        assert record["op"] == "load"
        assert record["seq"] == 1
        assert record["correlationId"] is not None

    def test_max_bounds_the_record_list(self):
        h = make_client([{"name": "audit", "options": {"max": 2}}])
        h.op(op="load")
        h.op(op="load")
        h.op(op="load")
        assert len(h.client._audit["records"]) == 2

    def test_inactive_audit_records_nothing(self):
        h = make_client([{"name": "audit", "options": {"active": False}}])
        h.op(op="load")
        assert len(h.client._audit["records"]) == 0


# --- action keys -----------------------------------------------------------------
# A custom action is `$action` in the request argument, and its keys name it:
# `<entity>.<op>:<action>`, most specific first.
class TestActionKeys:
    AUDIO = {"$action": "audio", "id": "e1"}
    RECORD = {"id": "e1"}
    RULES = {"episode.load": "read", "episode.load:audio": "audio"}

    @pytest.mark.skipif(not has_feature("rbac"), reason="rbac not in this SDK")
    def test_rbac_the_record_is_granted_and_the_action_refused(self):
        server, calls = recording_server()
        h = make_client([{"name": "rbac", "options": {
            "rules": self.RULES, "permissions": ["read"]}}], server=server)
        assert h.op(entity="episode", op="load", reqmatch=self.RECORD)["ok"] is True
        res = h.op(entity="episode", op="load", reqmatch=self.AUDIO)
        assert res["error"].code == "rbac_denied"
        assert 'operation "load:audio"' in str(res["error"])
        assert len(calls) == 1
        assert h.client._rbac["last"]["action"] == "audio"

    @pytest.mark.skipif(not has_feature("rbac"), reason="rbac not in this SDK")
    def test_rbac_the_action_is_granted_and_the_record_refused(self):
        h = make_client([{"name": "rbac", "options": {
            "rules": self.RULES, "permissions": ["audio"]}}])
        assert h.op(entity="episode", op="load",
                    reqmatch=self.RECORD)["error"].code == "rbac_denied"
        assert h.op(entity="episode", op="load", reqmatch=self.AUDIO)["ok"] is True

    @pytest.mark.skipif(not has_feature("rbac"), reason="rbac not in this SDK")
    def test_rbac_with_no_action_rule_an_action_falls_back_to_its_operation(self):
        h = make_client([{"name": "rbac", "options": {
            "rules": {"episode.load": "read"}, "permissions": []}}])
        assert h.op(entity="episode", op="load",
                    reqmatch=self.AUDIO)["error"].code == "rbac_denied"

    @pytest.mark.skipif(not has_feature("rbac"), reason="rbac not in this SDK")
    def test_rbac_a_data_operation_reads_its_action_from_reqdata(self):
        h = make_client([{"name": "rbac", "options": {
            "rules": {"episode.create:upload": "write"}, "permissions": []}}])
        upload = {"$action": "upload"}
        assert h.op(entity="episode", op="create",
                    reqdata=upload)["error"].code == "rbac_denied"
        assert h.op(entity="episode", op="create", reqmatch=upload)["ok"] is True

    @pytest.mark.skipif(not has_feature("metrics"), reason="metrics not in this SDK")
    def test_metrics_an_action_is_counted_apart_from_its_operation(self):
        h = make_client([{"name": "metrics", "options": {}}])
        h.op(entity="episode", op="load", reqmatch=self.RECORD)
        h.op(entity="episode", op="load", reqmatch=self.AUDIO)
        h.op(entity="episode", op="load", reqmatch=self.AUDIO)
        metrics = h.client._metrics
        assert metrics["total"]["count"] == 3
        assert metrics["ops"]["episode.load"]["count"] == 1
        assert metrics["ops"]["episode.load:audio"]["count"] == 2

    @pytest.mark.skipif(not has_feature("audit"), reason="audit not in this SDK")
    def test_audit_a_record_names_its_action_and_a_plain_one_has_none(self):
        h = make_client([{"name": "audit", "options": {}}])
        h.op(entity="episode", op="load", reqmatch=self.RECORD)
        h.op(entity="episode", op="load", reqmatch=self.AUDIO)
        records = h.client._audit["records"]
        assert "action" not in records[0]
        assert records[0]["op"] == "load"
        assert records[1]["action"] == "audio"
        assert records[1]["op"] == "load"

    @pytest.mark.skipif(not has_feature("cost"), reason="cost not in this SDK")
    def test_cost_an_action_is_priced_and_attributed_apart_from_its_operation(self):
        sink = []
        h = make_client([{"name": "cost", "options": {
            "rates": {"episode.load": 1, "episode.load:audio": 5},
            "sink": sink.append}}])
        h.op(entity="episode", op="load", reqmatch=self.RECORD)
        h.op(entity="episode", op="load", reqmatch=self.AUDIO)
        cost = h.client._cost
        assert cost["total"]["amount"] == 6
        assert cost["ops"]["episode.load"] == {"calls": 1, "amount": 1}
        assert cost["ops"]["episode.load:audio"] == {"calls": 1, "amount": 5}
        assert "action" not in sink[0]
        assert sink[1]["action"] == "audio"
        assert cost["last"]["action"] == "audio"

    @pytest.mark.skipif(not has_feature("cost"), reason="cost not in this SDK")
    def test_cost_an_action_with_no_rate_of_its_own_takes_its_operation_rate(self):
        h = make_client([{"name": "cost", "options": {
            "rates": {"episode.load": 2, "*": 9}}}])
        h.op(entity="episode", op="load", reqmatch=self.AUDIO)
        assert h.client._cost["ops"]["episode.load:audio"] == {"calls": 1, "amount": 2}

    # A sensitive key named `action` masks a plain action where it is read.
    @pytest.mark.skipif(not has_feature("rbac"), reason="rbac not in this SDK")
    def test_rbac_an_action_under_a_sensitive_key_is_masked_in_the_record(self):
        h = make_client([{"name": "rbac", "options": {
            "rules": {"episode.load:audio": "held"}, "permissions": []}}],
            cleancfg=clean_config(keys=["action"]))
        res = h.op(entity="episode", op="load", reqmatch=self.AUDIO)
        assert res["error"].code == "rbac_denied"
        assert h.client._rbac["last"]["action"] == "[redacted]"

    @pytest.mark.skipif(not has_feature("metrics"), reason="metrics not in this SDK")
    def test_metrics_an_action_under_a_sensitive_key_is_masked_in_the_bucket_name(self):
        h = make_client([{"name": "metrics", "options": {}}],
                        cleancfg=clean_config(keys=["action"]))
        h.op(entity="episode", op="load", reqmatch=self.AUDIO)
        assert list(h.client._metrics["ops"].keys()) == ["episode.load:[redacted]"]

    @pytest.mark.skipif(not has_feature("cost"), reason="cost not in this SDK")
    def test_cost_an_action_under_a_sensitive_key_is_masked_in_the_bucket_name(self):
        h = make_client([{"name": "cost", "options": {
            "rates": {"episode.load:audio": 5, "*": 1}}}],
            cleancfg=clean_config(keys=["action"]))
        h.op(entity="episode", op="load", reqmatch=self.AUDIO)
        assert h.client._cost["ops"] == {
            "episode.load:[redacted]": {"calls": 1, "amount": 5}}

    # An action holding a registered secret is matched raw and read cleaned.
    SECRET = "sk-action-secret-0123456789"

    def _secret_call(self, h):
        return h.op(entity="episode", op="load",
                    reqmatch={"$action": self.SECRET, "id": "e1"})

    @pytest.mark.skipif(not has_feature("rbac"), reason="rbac not in this SDK")
    def test_rbac_a_secret_action_is_cleaned_in_the_record(self):
        h = make_client([{"name": "rbac", "options": {
            "rules": {"episode.load:" + self.SECRET: "held"}, "permissions": []}}],
            cleancfg=clean_config(self.SECRET))
        assert self._secret_call(h)["error"].code == "rbac_denied"
        action = h.client._rbac["last"]["action"]
        assert isinstance(action, str) and action != ""
        assert self.SECRET not in action

    @pytest.mark.skipif(not has_feature("metrics"), reason="metrics not in this SDK")
    def test_metrics_a_secret_action_is_cleaned_in_the_bucket_name(self):
        h = make_client([{"name": "metrics", "options": {}}],
                        cleancfg=clean_config(self.SECRET))
        self._secret_call(h)
        keys = list(h.client._metrics["ops"].keys())
        assert len(keys) == 1
        assert keys[0].startswith("episode.load:")
        assert self.SECRET not in keys[0]

    @pytest.mark.skipif(not has_feature("cost"), reason="cost not in this SDK")
    def test_cost_a_secret_action_is_cleaned_in_the_bucket_name(self):
        h = make_client([{"name": "cost", "options": {
            "rates": {"episode.load:" + self.SECRET: 7, "*": 1}}}],
            cleancfg=clean_config(self.SECRET))
        self._secret_call(h)
        assert h.client._cost["total"]["amount"] == 7
        keys = list(h.client._cost["ops"].keys())
        assert len(keys) == 1
        assert keys[0].startswith("episode.load:")
        assert self.SECRET not in keys[0]


# --- one call, one id -------------------------------------------------------
@pytest.mark.skipif(not (has_feature("telemetry") and has_feature("debug")
                         and has_feature("audit")),
                    reason="telemetry, debug or audit not in this SDK")
class TestOneCallOneId:

    def test_telemetry_debug_and_audit_carry_one_calls_context_id(self):
        h = make_client([{"name": "telemetry"}, {"name": "debug"},
                         {"name": "audit"}])
        h.op(op="load")
        h.op(op="list")

        def ids(recs):
            return [rec.get("correlationId") for rec in recs]

        calls = ids(h.client._audit["records"])
        assert len(calls) == 2
        assert all(isinstance(cid, str) and cid != "" for cid in calls), calls
        assert calls[0] != calls[1]
        assert ids(h.client._telemetry["spans"]) == calls
        assert ids(h.client._debug["entries"]) == calls


# --- clienttrack ------------------------------------------------------------------
@pytest.mark.skipif(not has_feature("clienttrack"),
                    reason="clienttrack not in this SDK")
class TestClienttrackFeature:

    def test_stable_client_id_unique_request_ids_and_ua(self):
        server, calls = recording_server()
        h = make_client([{"name": "clienttrack",
                          "options": {"clientName": "Acme",
                                      "clientVersion": "2.0.0"}}],
                        server=server)
        h.op(op="load")
        h.op(op="load")
        h0 = calls[0]["fetchdef"]["headers"]
        h1 = calls[1]["fetchdef"]["headers"]
        assert h0["User-Agent"] == "Acme/2.0.0"
        assert h0["X-Client-Id"] == h1["X-Client-Id"]
        assert h0["X-Request-Id"] != h1["X-Request-Id"]
        assert h.client._clienttrack["requests"] == 2

    def test_does_not_clobber_a_caller_user_agent(self):
        server, calls = recording_server()
        h = make_client([{"name": "clienttrack"}], server=server)
        h.op(op="load", headers={"User-Agent": "mine"})
        assert calls[0]["fetchdef"]["headers"]["User-Agent"] == "mine"

    def test_injected_idgen_and_fixed_session(self):
        server, calls = recording_server()
        h = make_client([{"name": "clienttrack",
                          "options": {"sessionId": "S1",
                                      "idgen": lambda kind: kind + "-1"}}],
                        server=server)
        h.op(op="load")
        assert calls[0]["fetchdef"]["headers"]["X-Client-Id"] == "S1"
        assert calls[0]["fetchdef"]["headers"]["X-Request-Id"] == "request-1"

    def test_inactive_clienttrack_stamps_nothing(self):
        server, calls = recording_server()
        h = make_client([{"name": "clienttrack", "options": {"active": False}}],
                        server=server)
        h.op(op="load")
        assert calls[0]["fetchdef"]["headers"].get("X-Client-Id") is None


# --- paging ---------------------------------------------------------------------

# What the config says of a list's paging, the answer the list gets, the
# requests it sends and the record it leaves. One with "answers" gets them in
# turn, and its record is that of the last one.
PAGING_CASES = json.loads("""[
  {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
    "res": {"cursor": "c1", "meta": {"after": "c2"}},
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
  {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
    "res": {"cursor": "c1", "meta": {"after": ""}},
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
    "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
    "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
    "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
  {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
    "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "a more flag that wins over a cursor",
    "page": {"cursor": "body.page.end", "more": "body.page.more"},
    "res": {"has_more": true, "page": {"end": "c9", "more": false}},
    "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
  {"name": "a total", "page": {"total": "body.meta.count"},
    "res": {"meta": {"count": 240}},
    "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
  {"name": "a total the header states", "page": {"total": "body.meta.count"},
    "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
    "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
  {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
    "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
    "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
  {"name": "a route that takes a cursor", "query": ["cursor"],
    "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
  {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
    "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
  {"name": "a blank cursor",
    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
    "urls": ["/w", "/w?cursor=c2"],
    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "a blank header",
    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
      {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
    "urls": ["/w", "/w?page=2"],
    "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
  {"name": "a cursor of 0", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
    "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a next page of 0",
    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
      {"res": {}, "headers": {"x-next-page": "0"}}],
    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a next page of false",
    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "more pages by their number", "query": ["page"],
    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
      {"res": {"has_more": false}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "more pages by their number in the body", "fields": ["page"],
    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "more pages and nothing to ask with",
    "answers": [{"res": {"has_more": true}}],
    "urls": ["/w"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
  {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
    "answers": [{"res": {"next": "/w?page=1"}}],
    "urls": ["/w?limit=5&page=1"],
    "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
  {"name": "the page number just asked for", "query": ["page"],
    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
    "urls": ["/w?page=1", "/w?page=2"],
    "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
  {"name": "a cursor that comes back",
    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
    "urls": ["/w", "/w?cursor=c2"],
    "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
  {"name": "a scroll until a page is empty", "query": ["cursor"],
    "page": {"cursor": "headers.x-cursor"},
    "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
      {"res": [2], "headers": {"x-cursor": "s1"}},
      {"res": [], "headers": {"x-cursor": "s1"}}],
    "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "an empty page with a new cursor", "query": ["cursor"],
    "page": {"cursor": "headers.x-cursor"},
    "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link beside the cursor just asked for", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": "c2"}},
      {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
    "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
    "paging": {"cursor": null, "hasMore": false}},
  {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
    "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
  {"name": "a cursor beside an empty next cursor",
    "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link to another origin",
    "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
    "urls": ["/w"],
    "paging": {"next": null, "foreign": "https://other.test/w?page=2",
      "hasMore": false, "unreachable": true}},
  {"name": "a URL for the next page",
    "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
  {"name": "a path for the next page",
    "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
    "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
  {"name": "a page number where a next is a link", "options": {"next": "url"},
    "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
  {"name": "a next that is a page number", "query": ["page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
  {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
    "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link inside a next",
    "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
      {"res": {"next": {"page": 4}}}],
    "urls": ["/w", "/w?after=2", "/w?after=3"],
    "paging": {"next": null, "cursor": null, "hasMore": false}},
  {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
    "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
  {"name": "a next that is a flag", "query": ["page"],
    "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
  {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
    "answers": [{"res": {"meta": {"after": true}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "an object where a cursor goes in the query", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": {"id": 5}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
    "body": {"about": "x"},
    "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
      {"res": {"next_cursor": {}}}],
    "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
    "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
  {"name": "a page count", "query": ["page"],
    "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
    "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
    "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
      {"res": {"pages": [3], "limit": 2, "total": 4}}],
    "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
  {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
    "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
      {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
    "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "a page size of 0", "query": ["page"],
    "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
    "urls": ["/w?page=1", "/w?page=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next link whose URL holds a comma", "query": ["page"],
    "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
    "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next page given as an object", "query": ["page"],
    "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
      {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
    "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
    "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
    "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a link that is not next", "query": ["page"],
    "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside an empty header", "query": ["page"],
    "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a next of null", "query": ["page"],
    "answers": [{"res": {"totalPages": 3, "next": null}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
    "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count on a route that takes no page",
    "answers": [{"res": {"totalPages": 3}}],
    "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
      {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
    "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
      {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a cursor under the name the model records", "query": ["marker"],
    "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
    "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
    "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
    "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
    "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
    "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
    "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a first page an option sets over the one the model records", "query": ["page"],
    "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
    "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
    "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
  {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
    "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
    "answers": [{"res": {"next_page": 2}}, {"res": {}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
    "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
      {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
    "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
    "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
  {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
    "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
]""")


# A point as the generated config writes it.
def paging_point(case):
    if "vars" in case:
        return {"kind": "graphql", "method": "POST", "graphql": {
            "vars": [{"name": name} for name in case["vars"]],
            "page": {"connpath": "data.w", "cursor": "pageInfo.endCursor",
                     "more": "pageInfo.hasNextPage"}}}
    query = [{"name": name, "orig": name, "kind": "query"} for name in case.get("query", [])]
    transform = {"res": "`body.items`"}
    if "page" in case:
        transform["page"] = {part: "`" + held + "`" if isinstance(held, str) else held
                             for part, held in case["page"].items()}
    point = {"kind": "http", "method": "GET", "args": {"query": query}, "transform": transform}
    if "fields" in case:
        point.update(method="POST", fields=case["fields"])
    return point


NUMBERED = paging_point({"query": ["page"]})


@pytest.mark.skipif(not has_feature("paging"), reason="paging not in this SDK")
class TestPagingFeature:

    @pytest.mark.parametrize("case", PAGING_CASES, ids=[case["name"] for case in PAGING_CASES])
    def test_follows_what_the_config_says(self, case):
        answers = case.get("answers", [case])

        def reply(n, _fd):
            answer = answers[min(n, len(answers)) - 1]
            return make_response(200, answer["res"], answer.get("headers"))

        server, calls = recording_server(reply)
        h = make_client([{"name": "paging", "options": case.get("options")}],
                        server=server)
        pg = {}
        for n, url in enumerate(case["urls"]):
            point = paging_point(case)
            body = dict(case["body"]) if "body" in case else None
            h.op(op="list", method=point["method"], path="/w", point=point, body=body,
                 ctrl={"paging": pg})
            assert calls[n]["url"] == "http://api.test" + url
            if "bodies" in case:
                assert json.loads(calls[n]["fetchdef"]["body"]) == case["bodies"][n]
            if n < len(answers) - 1:
                assert pg["hasMore"] is True
            if n == len(answers) - 1:
                assert {part: pg.get(part) for part in case["paging"]} == case["paging"]

    def test_stamps_page_limit_and_reads_header_signals(self):
        server, calls = recording_server(lambda _n, _fd: make_response(
            200, {"items": [1, 2]},
            {"x-next-page": "2", "x-total-count": "5",
             "link": '</w?page=2>; rel="next"'}))
        h = make_client([{"name": "paging", "options": {"limit": 2}}],
                        server=server)
        res = h.op(op="list", path="/w", point=NUMBERED)
        assert re.search(r"[?&]page=1(&|$)", calls[0]["url"])
        assert re.search(r"[?&]limit=2(&|$)", calls[0]["url"])
        assert res["result"].paging["nextPage"] == 2
        assert res["result"].paging["totalCount"] == 5
        assert res["result"].paging["next"] == "/w?page=2"
        assert res["result"].paging["hasMore"] is True

    def test_body_cursor_and_explicit_cursor_request(self):
        server, calls = recording_server(lambda _n, _fd: make_response(
            200, {"nextCursor": "abc", "hasMore": True}))
        h = make_client([{"name": "paging"}], server=server)
        res = h.op(op="list", path="/w", ctrl={"paging": {"cursor": "xyz"}})
        assert re.search(r"[?&]cursor=xyz(&|$)", calls[0]["url"])
        assert res["result"].paging["cursor"] == "abc"
        assert res["result"].paging["hasMore"] is True

    def test_snake_case_signals_and_ctrl_write_back(self):
        server, calls = recording_server(lambda n, _fd: make_response(
            200, {"has_more": True, "next_cursor": "c2"} if n == 1
            else {"has_more": False}))
        h = make_client([{"name": "paging"}], server=server)
        pg = {}
        ctrl = {"paging": pg}
        res = h.op(op="list", path="/w", ctrl=ctrl)
        assert res["result"].paging["hasMore"] is True
        assert res["result"].paging["cursor"] == "c2"
        assert pg["cursor"] == "c2" and pg["hasMore"] is True
        h.op(op="list", path="/w", ctrl=ctrl)
        assert re.search(r"[?&]cursor=c2(&|$)", calls[1]["url"])
        assert pg["hasMore"] is False and pg["cursor"] is None

    def test_continues_from_written_back_next_page(self):
        server, calls = recording_server(lambda n, _fd: make_response(
            200, {"next_page": 2} if n == 1 else {}, {"x-page": str(n)}))
        h = make_client([{"name": "paging"}], server=server)
        pg = {}
        ctrl = {"paging": pg}
        h.op(op="list", path="/w", ctrl=ctrl)
        assert pg["page"] == 1 and pg["nextPage"] == 2 and pg["hasMore"] is True
        h.op(op="list", path="/w", ctrl=ctrl)
        assert re.search(r"[?&]page=2(&|$)", calls[1]["url"])
        assert pg["hasMore"] is False

    def test_non_list_op_is_not_paged(self):
        server, calls = recording_server()
        h = make_client([{"name": "paging"}], server=server)
        h.op(op="load", path="/w/1", point=NUMBERED)
        assert not re.search(r"[?&]page=", calls[0]["url"])

    def test_an_empty_ops_list_pages_nothing(self):
        server, calls = recording_server()
        h = make_client([{"name": "paging", "options": {"ops": []}}],
                        server=server)
        h.op(op="list", path="/w", point=NUMBERED)
        assert not re.search(r"[?&]page=", calls[0]["url"])

    def test_inactive_paging_stamps_nothing(self):
        server, calls = recording_server()
        h = make_client([{"name": "paging", "options": {"active": False}}],
                        server=server)
        h.op(op="list", path="/w", point=NUMBERED)
        assert not re.search(r"[?&]page=", calls[0]["url"])

    def test_a_link_to_a_server_the_operation_declares_is_followed_there(self):
        point = {"servers": [{"url": "https://files.api.test/v1"}]}
        link = '<https://files.api.test/v1/widget?after=b3>; rel="next"'
        server, calls = recording_server(lambda n, _fd: make_response(
            200, [1], {"link": link}) if 1 == n else make_response(200, [2]))
        h = make_client([{"name": "paging"}], server=server)
        pg = {}
        ctrl = {"paging": pg}
        h.op(op="list", path="/widget", ctrl=ctrl, point=point)
        assert pg["foreign"] is None and pg["hasMore"] is True, pg
        h.op(op="list", path="/widget", ctrl=ctrl, point=point)
        assert [call["url"] for call in calls] == [
            "http://api.test/widget", "https://files.api.test/v1/widget?after=b3"]
        assert pg["hasMore"] is False

        other, _calls = recording_server(lambda _n, _fd: make_response(200, [1], {"link": link}))
        alone = {}
        make_client([{"name": "paging"}], server=other).op(
            op="list", path="/widget", ctrl={"paging": alone})
        assert alone["foreign"] == "https://files.api.test/v1/widget?after=b3"
        assert alone["hasMore"] is False

    def test_a_path_in_a_link_from_a_declared_server_it_followed_stays_on_that_server(self):
        point = {"servers": [{"url": "https://files.api.test/v1"}]}
        links = ['<https://files.api.test/v1/widget?after=b3>; rel="next"',
                 '</v1/widget?after=c4>; rel="next"']
        server, calls = recording_server(lambda n, _fd: make_response(
            200, [n], {"link": links[n - 1]}) if n <= len(links) else make_response(200, [n]))
        h = make_client([{"name": "paging"}], server=server)
        pg = {}
        ctrl = {"paging": pg}
        h.op(op="list", path="/widget", ctrl=ctrl, point=point)
        h.op(op="list", path="/widget", ctrl=ctrl, point=point)
        assert pg["next"] == "https://files.api.test/v1/widget?after=c4"
        h.op(op="list", path="/widget", ctrl=ctrl, point=point)
        assert [call["url"] for call in calls] == [
            "http://api.test/widget", "https://files.api.test/v1/widget?after=b3",
            "https://files.api.test/v1/widget?after=c4"]
        assert pg["hasMore"] is False


# --- streaming --------------------------------------------------------------------
@pytest.mark.skipif(not has_feature("streaming"),
                    reason="streaming not in this SDK")
class TestStreamingFeature:

    def test_streams_list_items(self):
        clock = make_clock()
        server, _calls = recording_server(
            lambda _n, _fd: make_response(200, ["a", "b", "c"]))
        h = make_client([{"name": "streaming",
                          "options": {"chunkDelay": 5, "sleep": clock.sleep}}],
                        server=server)
        res = h.op(op="list", path="/w")
        assert res["result"].streaming is True
        seen = list(res["result"].stream())
        assert seen == ["a", "b", "c"]
        assert clock.time == 15

    def test_batches_with_chunk_size(self):
        server, _calls = recording_server(
            lambda _n, _fd: make_response(200, [1, 2, 3, 4, 5]))
        h = make_client([{"name": "streaming", "options": {"chunkSize": 2}}],
                        server=server)
        res = h.op(op="list", path="/w")
        batches = list(res["result"].stream())
        assert batches == [[1, 2], [3, 4], [5]]

    def test_non_list_op_is_not_streamed(self):
        h = make_client([{"name": "streaming"}])
        res = h.op(op="load")
        assert getattr(res["result"], "streaming", None) is None

    def test_an_empty_ops_list_streams_nothing(self):
        server, _calls = recording_server(
            lambda _n, _fd: make_response(200, ["a"]))
        h = make_client([{"name": "streaming", "options": {"ops": []}}],
                        server=server)
        res = h.op(op="list", path="/w")
        assert getattr(res["result"], "streaming", None) is None

    def test_inactive_streaming_attaches_nothing(self):
        server, _calls = recording_server(
            lambda _n, _fd: make_response(200, ["a"]))
        h = make_client([{"name": "streaming", "options": {"active": False}}],
                        server=server)
        res = h.op(op="list", path="/w")
        assert getattr(res["result"], "streaming", None) is None


# --- proxy ---------------------------------------------------------------------
@pytest.mark.skipif(not has_feature("proxy"), reason="proxy not in this SDK")
class TestProxyFeature:

    def test_routes_through_the_proxy_and_invokes_an_agent_factory(self):
        server, calls = recording_server()
        state = {"agent_url": ""}

        def agent(proxy_url, _url):
            state["agent_url"] = proxy_url
            return {"a": 1}

        h = make_client([{"name": "proxy",
                          "options": {"url": "http://proxy:8080",
                                      "agent": agent}}], server=server)
        h.op(op="load")
        assert calls[0]["fetchdef"]["proxy"] == "http://proxy:8080"
        assert calls[0]["fetchdef"]["proxies"]["https"] == "http://proxy:8080"
        assert calls[0]["fetchdef"]["dispatcher"]["a"] == 1
        assert state["agent_url"] == "http://proxy:8080"
        assert h.client._proxy["routed"] == 1

    def test_bypasses_no_proxy_hosts(self):
        server, calls = recording_server()
        h = make_client([{"name": "proxy",
                          "options": {"url": "http://proxy:8080",
                                      "noProxy": ["api.test"]}}],
                        server=server, base="http://api.test")
        h.op(op="load")
        assert calls[0]["fetchdef"].get("proxy") is None

    def test_no_url_set_is_a_no_op(self):
        server, calls = recording_server()
        h = make_client([{"name": "proxy", "options": {}}], server=server)
        h.op(op="load")
        assert calls[0]["fetchdef"].get("proxy") is None

    def test_from_env_reads_https_proxy(self, monkeypatch):
        monkeypatch.setenv("HTTPS_PROXY", "http://env-proxy:8080")
        server, calls = recording_server()
        h = make_client([{"name": "proxy", "options": {"fromEnv": True}}],
                        server=server)
        h.op(op="load")
        assert calls[0]["fetchdef"]["proxy"] == "http://env-proxy:8080"

    @pytest.mark.parametrize("no_proxy, expected", [
        ([], None), (["other.test"], "http://env-proxy:8080")])
    def test_from_env_fills_an_empty_option(self, monkeypatch, no_proxy, expected):
        monkeypatch.setenv("HTTPS_PROXY", "http://env-proxy:8080")
        monkeypatch.setenv("NO_PROXY", "api.test")
        server, calls = recording_server()
        h = make_client([{"name": "proxy",
                          "options": {"fromEnv": True, "url": "",
                                      "noProxy": no_proxy}}],
                        server=server, base="http://api.test")
        h.op(op="load")
        assert calls[0]["fetchdef"].get("proxy") == expected

    def test_an_empty_url_is_no_url(self):
        server, calls = recording_server()
        h = make_client([{"name": "proxy", "options": {"url": "", "noProxy": []}}],
                        server=server)
        h.op(op="load")
        assert "proxy" not in calls[0]["fetchdef"]

    def test_inactive_proxy_does_not_wrap(self):
        server, calls = recording_server()
        h = make_client([{"name": "proxy",
                          "options": {"active": False,
                                      "url": "http://proxy:8080"}}],
                        server=server)
        h.op(op="load")
        assert calls[0]["fetchdef"].get("proxy") is None


# --- composition ------------------------------------------------------------------
@pytest.mark.skipif(not (has_feature("cache") and has_feature("netsim")),
                    reason="cache+netsim not in this SDK")
def test_cache_plus_netsim_a_hit_skips_the_simulated_failure():
    h = make_client([
        {"name": "netsim", "options": {"failEvery": 2}},
        {"name": "cache", "options": {"ttl": 10000}},
    ])
    assert h.op(op="load", path="/w")["ok"] is True
    assert h.op(op="load", path="/w")["ok"] is True
    assert h.client._netsim["calls"] == 1


# --- file transfers ------------------------------------------------------

# A body read whole by the transport, as a server would.
def _sent(fetchdef):
    body = fetchdef.get("body")
    if callable(getattr(body, "read", None)):
        return body.read()
    return body


def _statuses(*statuses):
    sent = []
    defs = []

    def server(_ctx, _url, fetchdef):
        defs.append(fetchdef)
        sent.append(_sent(fetchdef))
        status = statuses[min(len(defs), len(statuses)) - 1]
        return make_response(status, {}), None
    return server, sent, defs


def _retry():
    return {"name": "retry", "options": {"retries": 3, "minDelay": 0, "jitter": False,
                                         "sleep": lambda _ms: None}}


@pytest.mark.skipif(not has_feature("retry"), reason="retry not in this SDK")
class TestRetryStream:

    def test_d1_a_stream_with_reopen_is_sent_again_from_a_fresh_body(self):
        import io
        server, sent, defs = _statuses(503, 503, 200)
        reopened = []

        def reopen():
            reopened.append(1)
            return io.BytesIO(b"STREAM")
        res = make_client([_retry()], server=server).op(
            op="update", method="PUT", body=io.BytesIO(b"STREAM"), fetchdef={"reopen": reopen})
        assert res["ok"] is True and 2 == len(reopened) and 3 == len(defs)
        assert [b"STREAM"] * 3 == sent
        assert len({id(d["body"]) for d in defs}) == 3

    def test_d2_a_stream_with_no_reopen_is_spent(self):
        import io
        for body in (io.BytesIO(b"STREAM"), iter([b"STREAM"])):
            server, _sent_, defs = _statuses(503)
            res = make_client([_retry()], server=server).op(op="update", method="PUT", body=body)
            err = res["error"]
            assert 1 == len(defs) and "binary_source_spent" == getattr(err, "code", None), err
            assert "status 503" in str(err) and "cannot be sent again" in str(err)
            assert 503 == getattr(err.__cause__, "status", None)

    def test_d3_a_stream_on_a_method_that_may_not_repeat_is_not_retried(self):
        import io
        server, _sent_, defs = _statuses(503)
        res = make_client([_retry()], server=server).op(
            op="create", method="POST", body=io.BytesIO(b"STREAM"),
            fetchdef={"reopen": lambda: io.BytesIO(b"STREAM")})
        assert 1 == len(defs) and 503 == res["result"].status

    def test_d4_an_idempotency_key_makes_a_post_repeatable(self):
        import io
        server, _sent_, defs = _statuses(503, 200)
        res = make_client([_retry()], server=server).op(
            op="create", method="POST", body=io.BytesIO(b"STREAM"),
            headers={"Idempotency-Key": "k1"}, fetchdef={"reopen": lambda: io.BytesIO(b"STREAM")})
        assert res["ok"] is True and 2 == len(defs)

    def test_d5_a_body_that_is_not_a_stream_keeps_its_retry(self):
        server, _sent_, defs = _statuses(503, 503, 200)
        res = make_client([_retry()], server=server).op(op="create", method="POST", body=b"BYTES")
        assert res["ok"] is True and 3 == len(defs)

    def test_d6_a_download_failing_inside_its_body_is_not_requested_again(self):
        calls = []

        class Broken:
            def __init__(self):
                self.first = True

            def read(self, _size=-1):
                if self.first:
                    self.first = False
                    return b"half"
                raise OSError("the body broke")
        body = Broken()

        def server(_ctx, _url, _fetchdef):
            calls.append(1)
            res = make_response(200, None)
            res["body"] = body
            return res, None
        res = make_client([_retry()], server=server).op(
            op="load", ctrl={"transfer": {"slot": "audio", "direction": "read"}})
        assert res["ok"] is True and 1 == len(calls)
        body.read()
        with pytest.raises(OSError):
            body.read()


def _transfer_ops(h):
    audio = {"$action": "audio", "id": "e1"}
    h.op(op="load", entity="episode", reqmatch=audio,
         ctrl={"transfer": {"slot": "audio", "direction": "read", "count": 5}})
    h.op(op="load", entity="episode", reqmatch=audio,
         ctrl={"transfer": {"slot": "audio", "direction": "read", "bytes": b"abc"}})
    h.op(op="update", entity="episode", reqdata=audio, body=b"abcd",
         ctrl={"transfer": {"slot": "audio", "direction": "write"}})
    h.op(op="list", entity="episode")


class TestTransferBytes:

    @pytest.mark.skipif(not has_feature("metrics"), reason="metrics not in this SDK")
    def test_e1_metrics_counts_the_bytes_a_transfer_moved(self):
        h = make_client([{"name": "metrics", "options": {}}])
        _transfer_ops(h)
        metrics = h.client._metrics
        assert {"read": 8, "written": 4} == metrics["total"]["bytes"]
        assert {"read": 8, "written": 0} == metrics["ops"]["episode.load:audio"]["bytes"]
        assert "bytes" not in metrics["ops"]["episode.list"]
        assert "abc" not in json.dumps(metrics, default=str)

    @pytest.mark.skipif(not has_feature("audit"), reason="audit not in this SDK")
    def test_e1_audit_records_the_slot_and_bytes_of_a_transfer(self):
        h = make_client([{"name": "audit", "options": {}}])
        _transfer_ops(h)
        records = h.client._audit["records"]
        assert [["load", "audio", 5], ["load", "audio", 3], ["update", "audio", 4]] == \
            [[r["op"], r.get("slot"), r.get("bytes")] for r in records[:3]]
        assert "list" == records[3]["op"] and "slot" not in records[3] and "bytes" not in records[3]
        assert "abc" not in json.dumps(records, default=str)

    @pytest.mark.skipif(not (has_feature("metrics") and has_feature("audit")),
                        reason="metrics or audit not in this SDK")
    def test_a6_a_streamed_transfer_is_recorded_as_handed_over_with_no_byte_count(self):
        h = make_client([{"name": "metrics", "options": {}}, {"name": "audit", "options": {}}])
        h.op(op="load", entity="episode", reqmatch={"$action": "audio", "id": "e1"},
             ctrl={"transfer": {"slot": "audio", "direction": "read", "count": 0, "streamed": True}})
        assert "bytes" not in h.client._metrics["total"]
        record = h.client._audit["records"][0]
        assert True is record.get("streamed") and "bytes" not in record and "audio" == record["slot"]


@pytest.mark.skipif(not has_feature("validate"), reason="validate not in this SDK")
class TestValidateContent:

    @pytest.fixture(autouse=True)
    def spec(self, monkeypatch):
        import projectname_sdk.feature.validate_feature as validate
        monkeypatch.setattr(validate, "ENTITYSPEC", {"episode": {"op": {"create": {
            chr(96) + "$OPEN" + chr(96): True,
            "title": chr(96) + "$STRING" + chr(96), "audio": chr(96) + "$STRING" + chr(96)}}}})

    def _create(self, options=None, sources=None, reqdata=None):
        return make_client([{"name": "validate", "options": options or {}}]).op(
            op="create", entity="episode", reqdata=reqdata or {"title": "t"}, sources=sources)

    def _source(self):
        from projectname_sdk import ProjectNameSDK
        return ProjectNameSDK.test().binary.bytes(b"SECRET-CONTENT")

    def test_f1_a_lifted_source_is_file_content(self):
        for options in ({}, {"strict": True}):
            res = self._create(options, {"audio": self._source()})
            assert res["ok"] is True, (options, res["error"])

    def test_f2_a_list_of_content_is_file_content(self):
        res = self._create(None, {"audio": [self._source(), b"\x01\x02", "text"]})
        assert res["ok"] is True, res["error"]

    def test_f3_anything_else_is_not(self):
        res = self._create(None, {"audio": 7})
        assert "validate_failed" == getattr(res["error"], "code", None), res["error"]
        assert "audio to be file content" in str(res["error"])

    def test_f4_a_required_binary_field_left_out_still_fails(self):
        res = self._create()
        assert "validate_failed" == getattr(res["error"], "code", None), res["error"]
        assert "audio" in str(res["error"])

    def test_f5_on_invalid_never_receives_the_content(self):
        seen = []
        res = self._create({"onInvalid": seen.append}, {"audio": b"SECRET-CONTENT"}, {"title": 5})
        assert res["ok"] is False and 1 == len(seen)
        assert {"binary$": "bytes", "size": 14} == seen[0]["data"]["audio"]
        assert "SECRET" not in json.dumps(seen, default=str) and "SECRET" not in repr(seen)

    def test_f6_on_invalid_hears_of_a_wrong_file_once_and_masked(self):
        for mode in ("throw", "report"):
            for title, count in (("t", 1), (5, 2)):
                seen = []
                self._create({"mode": mode, "onInvalid": seen.append}, {"audio": 7},
                             {"title": title, "password": "hunter22"})
                assert [count] == [len(r["errs"]) for r in seen], (mode, seen)
                assert "audio to be file content" in seen[0]["errs"][0]
                assert "[redacted]" == seen[0]["data"]["password"]

    def test_f7_a_decimal_is_the_number_its_body_sends(self, monkeypatch):
        import projectname_sdk.feature.validate_feature as validate
        monkeypatch.setattr(validate, "ENTITYSPEC", {"episode": {"op": {"create": {
            "cost": chr(96) + "$NUMBER" + chr(96)}}}})
        res = self._create(None, None, {"cost": Decimal("1.50")})
        assert res["ok"] is True, res["error"]

    def test_f8_an_action_is_held_to_what_its_own_route_takes(self, monkeypatch):
        import projectname_sdk.feature.validate_feature as validate
        text, every = chr(96) + "$STRING" + chr(96), chr(96) + "$ANY" + chr(96)
        monkeypatch.setattr(validate, "ENTITYSPEC", {"episode": {
            "op": {"create": {chr(96) + "$OPEN" + chr(96): True, "title": text}},
            "action": {"create": {"publish": {"title": every, "shelf": text}}}}})
        client = make_client([{"name": "validate", "options": {}}])
        for action, given, lacks in (("publish", "shelf", None), ("publish", "title", "shelf"),
                                     (None, "shelf", "title"), ("copy", "title", None)):
            res = client.op(op="create", entity="episode", reqdata={given: "a"},
                            point={"select": {"$action": action}} if action else None)
            assert res["ok"] is (lacks is None), (action, given, res["error"])
            assert lacks is None or "field " + lacks in str(res["error"])


@pytest.mark.skipif(not has_feature("timeout"), reason="timeout not in this SDK")
def test_l7_a_transfer_is_timed_by_its_limits_not_the_deadline():
    import http.server
    import threading
    from projectname_sdk import ProjectNameSDK

    quit = threading.Event()

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if "/silent" == self.path:
                quit.wait(5)
                return
            if "/late" == self.path:
                time.sleep(0.12)
            self.send_response(200)
            self.send_header("content-type", "application/octet-stream")
            self.end_headers()
            if "/late" == self.path:
                self.wfile.write(b"late")
            elif "/trickle" == self.path:
                for _ in range(8):
                    self.wfile.write(b"x")
                    self.wfile.flush()
                    time.sleep(0.025)
            else:
                self.wfile.write(b"abc")
                self.wfile.flush()
                quit.wait(5)
            self.close_connection = True

        def log_message(self, *args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = "http://127.0.0.1:" + str(server.server_address[1])
    # An idle limit well above the trickle's pace, so a loaded machine cannot
    # read a slow tick as a stall.
    client = ProjectNameSDK(at_path({"base": base, "auth": {"active": False}, "feature": {
        "timeout": {"active": True, "ms": 50}, "binary": {"idle": 400}}}))

    def fetch(path, transfer):
        ctx = client.get_utility().make_context({"opname": "load", "ctrl": {}}, client.get_root_ctx())
        fetchdef = {"method": "GET", "headers": {}}
        if transfer:
            fetchdef["transfer"] = {"slot": "file", "direction": "read"}
            ctx.point = {"response": {"kind": "raw", "binary": True}}
        return ctx.utility.fetcher(ctx, base + path, fetchdef)

    def read_all(res):
        body = res["body"]
        if callable(getattr(body, "read", None)):
            return b"".join(iter(lambda: body.read(65536), b""))
        return body.encode("utf-8")

    try:
        for path, want in (("/trickle", b"xxxxxxxx"), ("/late", b"late")):
            res, err = fetch(path, True)
            assert err is None, (path, err)
            assert want == read_all(res)
        res, err = fetch("/stall-body", True)
        if err is None:
            with pytest.raises(Exception) as stalled:
                read_all(res)
            err = stalled.value
        assert "timeout" == getattr(err, "code", None) and "idle" == err.timeout["kind"], err
        _res, err = fetch("/silent", False)
        assert "timeout" == getattr(err, "code", None) and getattr(err, "timeout", None) is None, err
    finally:
        quit.set()
        server.shutdown()
        server.server_close()
