# ProjectName SDK netsim test

import time

from projectname_sdk import ProjectNameSDK
from test.runner import at_path


# A project may start retry for every client, whose next attempt would succeed.
def once():
    return at_path({"feature": {"retry": {"active": False}}})


# Network-behaviour simulation over the offline mock transport. The `test`
# feature accepts an optional `net` config so unit tests can exercise slow,
# failing and offline conditions without a live server. These checks drive
# the transport through `direct()`, which needs no entity, so they run for
# every generated SDK regardless of its API shape.
class TestNetsim:

    def test_offline_simulation_fails_the_request(self):
        sdk = ProjectNameSDK.test({"net": {"offline": True}})
        res = sdk.direct({"path": "/ping"})
        assert res["ok"] is False, "offline network must fail the call"

    def test_a_simulated_failure_surfaces_its_status(self):
        sdk = ProjectNameSDK.test({"net": {"fail": {"times": 1, "status": 503}}}, once())
        res = sdk.direct({"path": "/ping"})
        assert res["ok"] is False
        assert res["status"] == 503, "simulated failure status is surfaced"

    def test_the_mock_offers_no_text(self):
        for opts in (None, {"net": {"fail": {"times": 1, "status": 503}}}):
            res = ProjectNameSDK.test(opts, once()).direct({"path": "/ping"})
            assert "text" not in res, "a test-mode result has no text"

    def test_error_times_simulation_yields_a_connection_error(self):
        sdk = ProjectNameSDK.test({"net": {"error": {"times": 1}}}, once())
        res = sdk.direct({"path": "/ping"})
        assert res["ok"] is False
        assert res.get("err") is not None
        assert getattr(res["err"], "code", None) == "netsim_conn"

    def test_latency_simulation_delays_the_request(self):
        delay = 60
        sdk = ProjectNameSDK.test({"net": {"latency": {"min": delay, "max": delay}}})
        start = time.time()
        sdk.direct({"path": "/ping"})
        elapsed = (time.time() - start) * 1000
        # Generous lower bound to stay robust on slow CI.
        assert elapsed >= delay - 25, \
            "expected >= {}ms latency, got {}ms".format(delay - 25, elapsed)

    def test_injectable_sleep_keeps_latency_deterministic(self):
        slept = []
        sdk = ProjectNameSDK.test({"net": {"latency": {"min": 250, "max": 250},
                                           "sleep": slept.append}})
        sdk.direct({"path": "/ping"})
        assert slept == [250]

    def test_a_plain_test_sdk_still_works_with_no_net_simulation(self):
        sdk = ProjectNameSDK.test()
        assert sdk is not None
