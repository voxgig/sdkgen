# ProjectName SDK: the shared config after test-mode operations.
#
# Every client reads one config, so an operation that writes into it changes
# what each client after it reads. This file calls each operation at each
# endpoint, with every path and query parameter given, then compares.

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import make_config, shared_config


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


def test_test_mode_operations_leave_the_shared_config_as_built():
    entities = make_config().get("entity") or {}
    if not entities:
        pytest.skip("this SDK has no entity")

    client = ProjectNameSDK.test()
    accessor = _accessors(client)
    calls = 0
    for name in sorted(entities):
        if name not in accessor:
            continue
        for opname, op in (entities[name].get("op") or {}).items():
            for point in op.get("points") or []:
                ent = getattr(client, accessor[name])()
                if not callable(getattr(ent, opname, None)):
                    continue
                args = {}
                for kind in ("params", "query"):
                    for arg in (point.get("args") or {}).get(kind) or []:
                        args[arg["name"]] = "p1"
                try:
                    getattr(ent, opname)(args)
                except Exception:
                    pass
                calls += 1

    assert 0 < calls, "no operation was called"
    assert shared_config() == make_config(), \
        "a test-mode operation changed the config every client shares"
