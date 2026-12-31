# ProjectName SDK test runner

from __future__ import annotations
import functools
import os
import json
import re

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.schema import OPTION

_ENV_LOCAL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "SDKREL", ".env.local")


class ProjectNameTestRunner:
    _env = {}

    @staticmethod
    def load_env_local():
        try:
            with open(_ENV_LOCAL, "r", encoding="utf-8") as f:
                content = f.read()
        except (FileNotFoundError, IOError):
            return

        for line in content.splitlines():
            line = line.strip()
            if line == "" or line.startswith("#"):
                continue
            eq_idx = line.find("=")
            if eq_idx < 0:
                continue
            key = line[:eq_idx].strip()
            val = line[eq_idx + 1:].strip()
            ProjectNameTestRunner._env[key] = val

    @staticmethod
    def getenv(key):
        val = ProjectNameTestRunner._env.get(key)
        if val is not None:
            return val
        return os.environ.get(key)

    @staticmethod
    def env_override(m):
        live = ProjectNameTestRunner.getenv("PROJECTENV_TEST_LIVE")
        override = ProjectNameTestRunner.getenv("PROJECTENV_TEST_OVERRIDE")

        if live == "TRUE" or override == "TRUE":
            for key in list(m.keys()):
                envval = ProjectNameTestRunner.getenv(key)
                if envval is not None and envval != "":
                    envval = envval.strip()
                    if envval.startswith("{"):
                        try:
                            parsed = json.loads(envval)
                            if parsed is not None:
                                m[key] = parsed
                                continue
                        except Exception:
                            pass
                    m[key] = envval

        explain = ProjectNameTestRunner.getenv("PROJECTENV_TEST_EXPLAIN")
        if explain is not None and explain != "":
            m["PROJECTENV_TEST_EXPLAIN"] = explain

        return m

    _test_control = None

    @staticmethod
    def load_test_control():
        """Load sdk-test-control.json from this test dir; cache after first read.
        Returns a dict with the empty-skip default if the file is missing or invalid
        so tests never crash on a bad config.
        """
        if ProjectNameTestRunner._test_control is not None:
            return ProjectNameTestRunner._test_control
        ctrl_path = os.path.join(os.path.dirname(__file__), "sdk-test-control.json")
        try:
            with open(ctrl_path, "r", encoding="utf-8") as f:
                ProjectNameTestRunner._test_control = json.load(f)
        except (FileNotFoundError, IOError, ValueError):
            ProjectNameTestRunner._test_control = {
                "version": 1,
                "test": {"skip": {
                    "live": {"direct": [], "entityOp": []},
                    "unit": {"direct": [], "entityOp": []},
                }},
            }
        return ProjectNameTestRunner._test_control

    @staticmethod
    def is_control_skipped(kind, name, mode):
        """Check sdk-test-control.json for a skip entry. Returns (skip, reason)."""
        ctrl = ProjectNameTestRunner.load_test_control()
        skip = ctrl.get("test", {}).get("skip", {}).get(mode, {}) or {}
        items = skip.get(kind, []) or []
        for item in items:
            if kind == "direct" and item.get("test") == name:
                return True, item.get("reason")
            if kind == "entityOp":
                key = (item.get("entity") or "") + "." + (item.get("op") or "")
                if key == name:
                    return True, item.get("reason")
        return False, None

    @staticmethod
    def live_client_options():
        """Extra SDK options every LIVE client is constructed with, from
        sdk-test-control.json `test.client.options`.

        The generated live client knows two things: the base URL (from the
        spec) and the credential (from the environment). Everything else
        about how a particular API wants to be talked to - which features to
        switch on, and with what settings - is a property of THAT API, known
        to the project and to nothing in the toolchain.

        Merged UNDER the generated fields, so the suite's own
        base/credential/server values win: this ADDS to the live client, it does
        not redirect it.

        Reserved fields are stripped HERE rather than at each merge site:
        the generated dict only names a field when the model calls for one,
        so a "base" in this block would face no competing value and would
        silently redirect the whole suite - credential included - to another
        host.
        """
        ctrl = ProjectNameTestRunner.load_test_control()
        opts = ctrl.get("test", {}).get("client", {}).get("options")
        if not isinstance(opts, dict):
            return {}
        reserved = ("base", "path", "server", "apikey", "token", "username", "password", "key",
                    "prefix", "suffix", "secret")
        return {k: v for k, v in opts.items() if k not in reserved}

    @staticmethod
    def live_delay_ms():
        """Per-test live pacing delay (ms); default 500."""
        ctrl = ProjectNameTestRunner.load_test_control()
        v = ctrl.get("test", {}).get("live", {}).get("delayMs")
        if isinstance(v, int) and v >= 0:
            return v
        return 500

    @staticmethod
    def entity_data(v):
        """Extract the data map from an op result.

        Every entity operation resolves to the ENTITY, so a flow test that
        wants the record takes this hop. A plain dict passes through
        unchanged.
        """
        if hasattr(v, "data_get") and callable(v.data_get):
            return v.data_get()
        return v

    def entity_list_to_data(lst):
        out = []
        for item in lst:
            if isinstance(item, dict):
                out.append(item)
            elif hasattr(item, "data_get") and callable(item.data_get):
                d = item.data_get()
                if isinstance(d, dict):
                    out.append(d)
            else:
                out.append(item)
        return out


# Module-level convenience functions.
def load_env_local():
    ProjectNameTestRunner.load_env_local()


def env_override(m):
    return ProjectNameTestRunner.env_override(m)


def entity_data(v):
    return ProjectNameTestRunner.entity_data(v)


def entity_list_to_data(lst):
    return ProjectNameTestRunner.entity_list_to_data(lst)


def is_control_skipped(kind, name, mode):
    return ProjectNameTestRunner.is_control_skipped(kind, name, mode)


def load_test_control():
    return ProjectNameTestRunner.load_test_control()


def live_client_options():
    return ProjectNameTestRunner.live_client_options()


def live_delay_ms():
    return ProjectNameTestRunner.live_delay_ms()


def live_miss(strict, reason):
    """A live check that did not pass, as main.kit.test.live.strict decides:
    strict fails the test, lenient skips it with the same reason."""
    import pytest
    if strict:
        pytest.fail(reason, pytrace=False)
    pytest.skip(reason)


def live_empty(reason):
    """An account holding no record for the test to read skips either way."""
    import pytest
    pytest.skip(reason)


def live_list(data):
    """A live list response's records: the body, or the first list an
    envelope object holds."""
    if isinstance(data, list):
        return data
    if isinstance(data, dict):
        for value in data.values():
            if isinstance(value, list):
                return value
    return None


def live_describe(result):
    """A live response for a message: the SDK's error, or else its status
    and content type, never its body."""
    err = result.get("err") if isinstance(result, dict) else None
    if err is not None:
        return str(err)
    headers = result.get("headers") if isinstance(result, dict) else None
    ctype = None
    if isinstance(headers, dict):
        ctype = next((v for k, v in headers.items() if str(k).lower() == "content-type"), None)
    return "HTTP " + str(result.get("status") if isinstance(result, dict) else None) + \
        (" " + str(ctype).split(";")[0].strip() if ctype else "")


def live_existing(setup, strict, name, list_call, field, fallback):
    """Finds the record a create-less flow reads live: the first its list
    returns, put where the flow reads the fixture's existing records. A
    record with no value in the identity field takes the fallback identity."""
    try:
        found = list_call()
    except Exception as err:
        live_miss(strict, f"Live list discovery failed: {err}")
    if not isinstance(found, list):
        live_miss(strict, "Live list discovery returned no list")
    if 0 == len(found):
        live_empty(f"The account has no {name} record to load")
    record = entity_data(found[0])
    if not isinstance(record, dict) or record.get(field) is None:
        if fallback is None:
            live_miss(strict, f"Live entity test blocked: the listed {name} record has no {field}, "
                      "and neither *_ENTID nor the load route's example gives one")
        record = {**(record if isinstance(record, dict) else {}), field: fallback}
    existing = setup["data"].setdefault("existing", {})
    existing[name] = {"live01": record}


def live_same_id(a, b):
    """Identities compared by their string forms: a route parameter's
    value is a string where the record may hold a number."""
    if a is None or b is None:
        return a is None and b is None
    return _live_id_str(a) == _live_id_str(b)


def _live_id_str(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, float) and v.is_integer():
        return str(int(v))
    return str(v)


def live_pace():
    """Sleeps test.live.delayMs before a live request."""
    import time
    time.sleep(live_delay_ms() / 1000.0)


def live_observe(live_env, strict):
    """A flow test decorator: in a lenient live run a failing check skips
    the test, observing the live API rather than failing on it."""
    import functools

    def wrap(fn):
        @functools.wraps(fn)
        def run(*args, **kwargs):
            try:
                return fn(*args, **kwargs)
            except Exception as err:
                if strict or "TRUE" != os.environ.get(live_env):
                    raise
                import pytest
                pytest.skip(f"live run, main.kit.test.live.strict is false: {err!r}")
        return run
    return wrap


# The content a file flow step moves, by apidef's rule: each value twice, so
# a step's content holds the pairs a codec must not touch. Text is returned
# as its bytes.
def file_content(content, size, seed):
    n = 96 if "text" == content else 256
    out = bytearray(size)
    for i in range(size):
        k = (seed + 7 * (i // 2)) % n
        if "text" != content:
            out[i] = k
        else:
            out[i] = 10 if 95 == k else 32 + k
    return bytes(out)


# Each option the model sets elsewhere than the generator: from where, to where.
_MOVED = [entry for entry in OPTION.values() if entry.get("home") is not None]
_TO_PATH = sorted([(entry["home"], entry["path"]) for entry in _MOVED],
                  key=lambda move: -len(move[0].split(".")))
_TO_HOME = sorted([(entry["path"], entry["home"]) for entry in _MOVED],
                  key=lambda move: -len(move[0].split(".")))

# The option ids a scheme binds, a key or user slot before a secret.
_SLOTS = ["key", "token", "user", "id", "pass", "secret"]


def _config():
    from projectname_sdk.config import shared_config
    return shared_config()


def slot_ids(scheme):
    """A scheme's options by slot, the credential's slot first."""
    slots = scheme.get("slot") if isinstance(scheme, dict) else None
    if not isinstance(slots, dict):
        return []
    rank = {name: i for i, name in enumerate(_SLOTS)}
    return [id for _slot, id in sorted(slots.items(), key=lambda item: rank.get(item[0], -1))]


def set_ids(found):
    """A set's options, scheme by scheme; of a scheme that refreshes its token, the token."""
    ids = []
    for scheme in (found.get("scheme") if isinstance(found, dict) else None) or []:
        each = [(scheme.get("slot") or {}).get("token")] \
            if scheme.get("kind") in ("client", "refresh") else slot_ids(scheme)
        for id in each:
            if isinstance(id, str) and id not in ids:
                ids.append(id)
    return ids


def _bound():
    """The option ids the first set binds, a key or user slot before a secret."""
    sets = _config().get("sets") or []
    return set_ids(sets[0]) if sets else slot_ids((_config().get("schemes") or [None])[0])


class _Names:
    """Each option by its id, and each active one by each path it was set at:
    a former path several options list names the one the first set binds,
    else the first. Built on first use, as the config is."""

    def __init__(self):
        bound = _bound()
        self.entries = [dict(entry, id=id) for id, entry in OPTION.items()]
        self.byname = {entry["id"]: entry for entry in self.entries}
        claimed = sorted(self.entries, key=lambda e: (0 if e["id"] in bound else 1, e["slot"]))
        for entry in claimed:
            for was in (entry.get("was") or []) if entry["active"] is True else []:
                if (self.byname.get(was) or {}).get("active") is not True:
                    self.byname[was] = entry
        self.names = list(self.byname.keys())
        # The earlier names a message can quote: camel-cased or dotted, never a word.
        self.quoted = sorted([name for name in self.names if name != self.byname[name]["id"]
                              and re.search(r"[A-Z.]", name)], key=lambda n: -len(n))
        # A feature's option by the key its source reads, where no id or former path names it.
        self.bykey = {}
        for entry in self.entries:
            if entry["active"] is True and entry.get("feature") is not None:
                key = "feature." + entry["feature"] + "." + str(entry.get("key"))
                if key not in self.byname:
                    self.bykey[key] = entry["id"]


_NAMES = []


def _names():
    if not _NAMES:
        _NAMES.append(_Names())
    return _NAMES[0]


def at_path(opts):
    """Options a test writes at the generator's paths, at this SDK's model
    paths, with each one this SDK requires that the test leaves out."""
    return filled(_cleared(as_given(opts)))


def as_given(opts):
    """The same with nothing added: for a test whose subject is an option left out."""
    return _moved(opts, _TO_PATH)


def at_home(opts):
    """Options this SDK hands back, where the generator sets them."""
    return _moved(opts, _TO_HOME)


def path_of(name):
    """Where this SDK sets an option a test names by its id or by a path it
    was set at. A name no option has, beneath one that has, follows it."""
    names = _names()
    heads = sorted([n for n in names.names if name == n or name.startswith(n + ".")],
                   key=lambda n: -len(n))
    return _renamed(name, _TO_PATH) if not heads else \
        names.byname[heads[0]]["path"] + name[len(heads[0]):]


def home_of(path):
    return _renamed(path, _TO_HOME)


def _renamed(path, moves):
    found = sorted([move for move in moves if path == move[0] or path.startswith(move[0] + ".")],
                   key=lambda move: -len(move[0]))
    return path if not found else found[0][1] + path[len(found[0][0]):]


def _moved(opts, moves):
    """Deepest first, each value leaves the maps it emptied and merges into a
    map already at its new path."""
    def change(out):
        for frm, to in moves:
            found, val = _take(out, frm.split("."))
            if found:
                _put(out, to.split("."), val)
    return _changed(opts, change) if moves else opts


# The options the model requires, each with the value a test that leaves it out gives.
_ASKED = [dict(entry, id=id) for id, entry in OPTION.items() if entry.get("example") is not None]

_RETIRED = [entry["path"] for entry in OPTION.values() if entry.get("retired") is not None]


def _cleared(opts):
    """Options less each retired one they only clear, which this SDK refuses in
    any form."""
    def change(out):
        for path in _RETIRED:
            if walk(out, path) in (False, ""):
                _take(out, path.split("."))
    return _changed(opts, change) if _RETIRED else opts


def filled(opts, *left):
    """Options at their paths, with the example of each required one a live
    client lacks but those at `left`: a feature's only where they, or the
    model, turn the feature on, and for the scheme the set their own
    credential chooses."""
    def change(out):
        if any(walk(out, path_of(id)) is True for id in ["test.active", "feature.test.active"]):
            return
        for entry in _ASKED:
            feature = entry.get("feature")
            if entry["path"] not in left and _vacant(out, entry["path"]) and \
                    (feature is None or turned_on(out, feature)):
                chosen = set_of(out) if "auth.scheme" == entry["id"] else None
                example = (chosen or {}).get("name") or entry["example"]
                _put(out, entry["path"].split("."), _copy(example))
    return _changed({} if opts is None else opts, change) if _ASKED else opts


def _vacant(node, path):
    """Whether a value put at a path would replace none."""
    for key in path.split("."):
        if not isinstance(node, dict):
            return False
        if key not in node:
            return True
        node = node[key]
    return False


@functools.cache
def _started():
    """The options of a client that sets none, read once."""
    from projectname_sdk import ProjectNameSDK

    return ProjectNameSDK.test().options


def turned_on(opts, name):
    path = path_of("feature." + name + ".active")
    given = walk(opts, path)
    return True is (walk(_started(), path) if given is None else given)


def _changed(opts, change):
    """A copy of options, changed while a feature list is the map it names."""
    if not isinstance(opts, dict):
        return opts
    out = _copy(opts)
    flist = out.get("feature") if isinstance(out.get("feature"), list) else None

    def named(item):
        return isinstance(item, dict) and isinstance(item.get("name"), str)

    if flist is not None:
        out["feature"] = {item["name"]: _copy({k: v for k, v in item.items() if "name" != k})
                          for item in flist if named(item)}
    change(out)
    if flist is not None:
        fmap = out.get("feature") if isinstance(out.get("feature"), dict) else {}
        out["feature"] = [
            {"name": item["name"], **(fmap.get(item["name"]) or {})} if named(item) else item
            for item in flist
        ] + [{"name": name, **fmap[name]} for name in fmap
             if not any(named(item) and name == item["name"] for item in flist)]
    return out


def _copy(val):
    return {k: _copy(v) for k, v in val.items()} if isinstance(val, dict) else val


# Whether the value was there, even as None, and the value.
def _take(node, keys):
    chain = [node]
    for key in keys[:-1]:
        node = node.get(key)
        if not isinstance(node, dict):
            return False, None
        chain.append(node)
    if keys[-1] not in node:
        return False, None
    val = node.pop(keys[-1])
    i = len(chain) - 1
    while 0 < i and 0 == len(chain[i]):
        del chain[i - 1][keys[i - 1]]
        i -= 1
    return True, val


def _put(node, keys, val):
    for key in keys[:-1]:
        if not isinstance(node.get(key), dict):
            node[key] = {}
        node = node[key]
    last = keys[-1]
    node[last] = {**val, **node[last]} \
        if isinstance(node.get(last), dict) and isinstance(val, dict) else val


def place(node, path, value, replace=False):
    """A value at a dotted path, merged with a map already there unless it replaces it."""
    keys = path.split(".")
    for key in keys[:-1]:
        if not isinstance(node.get(key), dict):
            node[key] = {}
        node = node[key]
    here = node.get(keys[-1])
    node[keys[-1]] = {**here, **value} \
        if not replace and isinstance(here, dict) and isinstance(value, dict) else value


def walk(node, path):
    for key in path.split("."):
        if not isinstance(node, dict):
            return None
        node = node.get(key)
    return node


def credential(value, second=None, scheme=None):
    """The options giving a scheme (the first set's by default) `value` and `second` by slot."""
    ids = _bound() if scheme is None else slot_ids(scheme)
    opts = {}
    for i, id in enumerate(ids[:2]):
        val = value if 0 == i else second
        if val is not None:
            place(opts, setting_path(id), val)
    return opts


def setting_path(id):
    entry = OPTION.get(id) or {}
    return entry.get("home") or entry.get("path") or id


def _kind(val):
    if val is None:
        return "null"
    if isinstance(val, list):
        return "list"
    if isinstance(val, dict):
        return "map"
    if isinstance(val, bool):
        return "boolean"
    if isinstance(val, (int, float)):
        return "number"
    return "string" if isinstance(val, str) else "other"


def _number(val):
    try:
        num = float(val)
    except (TypeError, ValueError):
        return val
    return int(num) if num.is_integer() else num


def _former(name, value, into):
    """A corpus value in a former form, given to `into` in today's; True where
    it was one. A map holding keys no option has replaced a scalar: a number
    sets each leaf; a string sets a list of its comma-separated parts, or a
    number; None switches it off."""
    names = _names()
    kind = _kind(value)
    mapped = "map" != kind or any(
        not any(n == name + "." + key or n.startswith(name + "." + key + ".") for n in names.names)
        for key in value)
    entry = next((e for e in names.entries if isinstance(e.get("earlier"), dict)
                  and e["earlier"]["at"] in (name, path_of(name))
                  and kind == e["earlier"]["from"] and mapped), None)
    if entry is None:
        return False
    if "option_moved" == entry["earlier"]["code"]:
        into(entry["id"], value)
    elif "null" == kind:
        into(name + ".active", False)
    elif entry["id"] != name:
        for e in names.entries:
            if e["active"] is True and e["id"].startswith(name + "."):
                into(e["id"], value)
    else:
        into(entry["id"], [part.strip() for part in str(value).split(",") if "" != part.strip()]
             if isinstance(entry.get("default"), list) else _number(value))
    return True


def translated(opts):
    """The options a corpus case writes, where this SDK sets them: by id or
    former path, in today's form, less any it does not take, a retired one
    among them. A feature's options in the array form of `feature` stay in its
    entry."""
    names = _names()
    out = {}

    def visit(node, prefix, into):
        for key, value in node.items():
            name = key if "" == prefix else prefix + "." + key
            if _former(name, value, into):
                continue
            if isinstance(value, dict) and 0 < len(value) and \
                    any(n.startswith(name + ".") for n in names.names):
                visit(value, name, into)
            elif (names.byname.get(name) or {}).get("active") is not False:
                into(name, value)

    def at(name):
        return path_of(names.bykey.get(name, name))

    opts = opts if isinstance(opts, dict) else {}
    feature = opts.get("feature") if isinstance(opts.get("feature"), list) else None
    visit({k: v for k, v in opts.items() if feature is None or "feature" != k}, "",
          lambda name, value: place(out, at(name), value))
    if feature is not None:
        block = path_of("feature") + "."

        def entry(item):
            if not isinstance(item, dict) or not isinstance(item.get("name"), str):
                return item
            fentry = {"name": item["name"]}
            own = block + item["name"] + "."

            def into(key, value):
                path = at(key)
                if path.startswith(own):
                    place(fentry, path[len(own):], value)
                else:
                    place(out, path, value)

            visit({k: v for k, v in item.items() if "name" != k}, "feature." + item["name"], into)
            return fentry

        place(out, path_of("feature"), [entry(item) for item in feature], True)
    return out


def renamed_text(text):
    """A message naming an option by a former name, renamed as this SDK sets it."""
    names = _names()
    for name in names.quoted:
        path = names.byname[name]["path"]
        text = re.sub(r"(?<![\w.$])" + re.escape(name) + r"(?![\w$])", lambda _m: path, text)
    return text


def extended_client(opts):
    """A client with features of a test's own, given as `extend`. Where this
    SDK retires that option, each active one joins the client after
    construction, at the end of its features, as the constructor would have
    added it."""
    from projectname_sdk import ProjectNameSDK

    placed = at_path(opts)
    extend = placed.get("extend") if isinstance(placed, dict) else None
    if (OPTION.get("extend") or {}).get("retired") is None or not isinstance(extend, list):
        return ProjectNameSDK(placed)
    client = ProjectNameSDK({k: v for k, v in placed.items() if "extend" != k})
    for f in extend:
        active = f.get("active") if isinstance(f, dict) else getattr(f, "active", None)
        if active is True:
            client._utility.feature_add(client._rootctx, f)
    return client


def set_of(opts=None):
    """The set a client of these options (at their paths) uses. A set is
    chosen by the values its schemes' slots hold too."""
    from projectname_sdk import ProjectNameSDK

    opts = {} if opts is None else opts
    scope = {}
    slots = [id for found in _config().get("sets") or [] for s in found.get("scheme") or []
             for id in (s.get("slot") or {}).values()]
    for id in dict.fromkeys(["auth.active", "auth.scheme", "server.name", "base"] + slots):
        path = path_of(id)
        if _present(opts, path):
            place(scope, path, walk(opts, path))
    name = walk(ProjectNameSDK.test(None, scope).options, path_of("auth.scheme"))
    return next((s for s in _config().get("sets") or [] if name == s.get("name")), None)


def scheme_of(opts=None):
    """The scheme of a set of one that a client of these options uses."""
    found = set_of(opts)
    schemes = (found or {}).get("scheme") or []
    if 1 != len(schemes):
        return None
    return next((s for s in _config().get("schemes") or []
                 if schemes[0].get("name") == s.get("name")), None)


def _present(node, path):
    for key in path.split("."):
        if not isinstance(node, dict) or key not in node:
            return False
        node = node[key]
    return True


def signs(opts=None):
    """Whether a client of these options would sign."""
    return any("hmac" == s.get("kind") for s in (set_of(opts) or {}).get("scheme") or [])


# The kinds of scheme that place a credential, and those that send it as given.
PLACING = ["apikey", "bearer", "basic"]
RAW = ["apikey", "bearer"]


def keyed(opts=None, kinds=None):
    """A test of where the credential goes needs a scheme of one of `kinds`,
    sent alone: options whose client would use another set, or that hold the
    credential of another scheme only, are pinned to the first such scheme
    placing it where the primary does, each credential at the option of the
    same slot; None where there is none."""
    opts = {} if opts is None else opts
    kinds = PLACING if kinds is None else kinds
    sets = _config().get("sets") or []
    schemes = _config().get("schemes") or []
    found = set_of(opts)
    if found is None:
        return opts
    chosen = scheme_of(opts)
    own = set_ids(found) if chosen is None else slot_ids(chosen)

    def held(id):
        return _present(opts, OPTION[id]["path"])

    given = None
    if not any(held(id) for id in own):
        given = next((s for each in sets for s in each.get("scheme") or []
                      if s.get("kind") in kinds and any(held(id) for id in slot_ids(s))), None)
    if (chosen or {}).get("kind") in kinds and given is None:
        return opts
    alone = [s["scheme"][0].get("name") for s in sets if 1 == len(s.get("scheme") or [])]

    def where(s):
        return ((s or {}).get("auth") or {}).get("in") or "header"

    scheme = next((s for s in schemes if s.get("name") in alone and s.get("kind") in kinds
                   and where(s) == where(schemes[0])), None)
    if scheme is None:
        return None
    out = _copy(opts)
    frm = own if given is None else slot_ids(given)
    to = slot_ids(scheme)
    values = [_take(out, OPTION[id]["path"].split(".")) for id in frm]
    place(out, path_of("auth.scheme"), scheme.get("name"))
    for i, (present, value) in enumerate(values):
        if present and i < len(to):
            place(out, OPTION[to[i]]["path"], value)
    return out


# Why a test of where the credential goes skips: no scheme places one alone where
# the client signs or sends several, or each encodes the key a raw case sends as given.
UNKEYED = ("a client of these options signs or sends several credentials, and this SDK declares no scheme "
           "placing one alone where its primary does")
UNRAW = ("this SDK declares no scheme sending a key as given where its primary "
         "places one")


def signed(opts=None):
    """A client that would sign is refused while the signer is off, so where
    this SDK carries the signer these options switch it on, as a caller
    would."""
    opts = {} if opts is None else opts
    if "hmac" not in (_config().get("feature") or {}) or not signs(opts):
        return opts
    feature = dict(opts.get("feature") or {})
    feature["hmac"] = {**(feature.get("hmac") or {}), "active": True}
    return {**opts, "feature": feature}


def _endpoints(opnames):
    """Every endpoint of these operations, entity by entity."""
    entities = _config().get("entity") or {}
    return [(entity, op, point) for entity in sorted(entities) for op in opnames
            for point in ((entities[entity].get("op") or {}).get(op) or {}).get("points") or []]


def askable():
    """What this SDK can be asked: its lists and loads, or its writes where it
    declares neither."""
    return _endpoints(("list", "load")) or _endpoints(("remove", "update", "patch", "create"))


# Why a test that calls an operation skips.
UNCALLED = "this SDK declares no operation to call"

_SAMPLE = {"INTEGER": 1, "NUMBER": 1, "BOOLEAN": True}


def needed_args(point):
    """What a call has to give an endpoint: each argument it requires, by its
    type, any other name that chooses the endpoint but one the client sends,
    and its action."""
    declared = point.get("args") or {}
    select = point.get("select") or {}
    routed = [arg for kind in ("query", "header", "cookie") for arg in declared.get(kind) or []]
    args = {name: "x01" for name in select.get("exist") or []
            if all(name != arg["name"] for arg in routed)}
    for arg in [*(declared.get("params") or []), *routed]:
        if arg.get("reqd") is True:
            args[arg["name"]] = _SAMPLE.get(re.sub("[^A-Z]", "", str(arg.get("type"))), "x01")
    if select.get("$action") is not None:
        args["$action"] = select["$action"]
    return args


def calls(client):
    """The calls of a client that can reach the API, each to be run with what
    its endpoint needs. An operation the config declares and no accessor
    answers is an error."""
    found = {}
    for attr in dir(client):
        if not attr[:1].isupper():
            continue
        try:
            found[getattr(client, attr)().get_name()] = attr
        except Exception:
            continue

    def call(entity, op, point):
        assert entity in found and callable(getattr(getattr(client, found[entity])(), op, None)), \
            "no accessor of this client answers " + entity + "." + op
        return lambda: getattr(getattr(client, found[entity])(), op)(needed_args(point))

    return [call(*one) for one in askable()]
