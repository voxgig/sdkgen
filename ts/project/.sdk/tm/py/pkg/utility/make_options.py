# ProjectName SDK utility: make_options

from __future__ import annotations
import re
from types import SimpleNamespace
from typing import TYPE_CHECKING, Any, Callable
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.schema import OPTSPEC
from projectname_sdk.utility.clean import (
    clean_util, clean_add_util, clean_add_sensitive, clean_defaults, clean_values, make_clean_config)
from projectname_sdk.utility.prepare_headers import drop_headers
from projectname_sdk.utility.plain import name_map, plain, wire_text
from projectname_sdk.utility.option import (
    OPTION, allow_set, feature_option, feature_path, is_map, kind_of, make_option_table, present,
    refused_option, secrets_active as secrets_place)
from projectname_sdk.utility.ring import ring_at

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


# The auth options a scheme sets, by the key after `auth.` in each option's id.
_SCHEME_AUTH = ["prefix", "name"]

# A credential is one by its record, wherever the model moves it.
_SECRETS = [entry for entry in OPTION.values() if entry["active"] is True and entry["secret"] is True]

# The options that hold names of the caller's own, which may come as a map of any type.
_NAMED = ["headers", "params", "server.variable"]

# The options whose type the spec cannot default: lists and integers.
_TYPED = [entry for entry in OPTION.values() if entry["active"] is True and "default" in entry]

_CLEAN_DEFAULTS = clean_defaults()

# Registration skips the clean settings, wherever the model places them, and
# the feature map, whose blocks are registered one by one.
_UNREGISTERED = ["clean", OPTION["feature"]["path"]] + \
    [(OPTION.get("clean." + key) or {}).get("path", "clean." + key) for key in _CLEAN_DEFAULTS]


# A context carrying only the clean registry, which exists before the real
# options do.
class _CleanCtx:
    def __init__(self, cleancfg: dict[str, Any]) -> None:
        self.cleancfg = cleancfg



def _util_member(key: str) -> str | None:
    """Public camelCase option key -> snake_case utility member name.

    Returns None for a key that is NOT a public name. Public utility names are
    camelCase and contain no underscore, so an underscore means the caller
    named something of their own - possibly the INTERNAL spelling of a real
    member. `make_error` must stay an extension in `custom`; replacing the
    pipeline function with it (ts, js and go all keep it) would break the
    error path on the next request, silently.
    """
    if "_" in key:
        return None
    out = []
    for ch in key:
        if ch.isupper():
            out.append("_")
            out.append(ch.lower())
        else:
            out.append(ch)
    return "".join(out)


# The caller's options with each of those as a dict, which is all that vs.clone
# copies. The caller's own maps stay as they are, and so does one that holds
# itself, for make_options to refuse.
def named_options(options: Any) -> dict[str, Any]:
    out = dict(options) if isinstance(options, dict) else {}
    for id in _NAMED:
        given = _read(out, id)
        names = name_map(given) if ring_at(given) is None else None
        if names is None:
            continue
        node = out
        *above, last = _option_path(id).split(".")
        for key in above:
            node[key] = dict(node[key])
            node = node[key]
        node[last] = plain(names, wire_text)
    return out


def make_options_util(ctx: ProjectNameContext) -> dict[str, Any]:
    options = named_options(ctx.options)
    utility = ctx.utility

    config = ctx.config if isinstance(ctx.config, dict) else {}
    sdkname = "SDK"
    mn = vs.getpath(config, "main.name")
    if isinstance(mn, str) and mn != "":
        sdkname = mn

    circular = ring_at(options)
    if circular is not None:
        raise ctx.make_error(
            "options_invalid", sdkname + ": the " + circular + " option is a circular reference")

    # Feature INSTANCES supplied at construction (the station adopt path)
    # are consumed by the constructor's feature-add loop from the option
    # table, which holds them as given. They are kept out of the cloned
    # option map, since vs.clone flattens arbitrary objects. A retired
    # extend stays, to be refused below.
    extend = None
    xentry = OPTION.get("extend")
    if xentry is not None and xentry["active"] is True:
        extend = _walk(options, xentry["path"])
        if extend is not None:
            options = _without(options, xentry["path"].split("."))
    extended = [f.get("name") if isinstance(f, dict) else getattr(f, "name", None)
                for f in (extend if isinstance(extend, list) else [])]

    opts = vs.clone(options)
    if not isinstance(opts, dict):
        opts = {}

    co = config.get("options")
    cfgopts: dict[str, Any] = co if isinstance(co, dict) else {}
    given = options

    # Registered BEFORE validation, so refusing a mistyped credential is clean too.
    cleanopts = dict(_CLEAN_DEFAULTS)
    for layer in (cfgopts, opts):
        for key, dflt in _CLEAN_DEFAULTS.items():
            val = _read(layer, "clean." + key)
            if val is not None and kind_of(val) == kind_of(dflt):
                cleanopts[key] = val
    cleancfg = make_clean_config(cleanopts)
    cleanctx = _CleanCtx(cleancfg)
    _clean_add_options(cleanctx, opts)
    for raw in clean_values(_read(cfgopts, "clean.values")) + \
            clean_values(_read(opts, "clean.values")):
        clean_add_util(cleanctx, raw)

    # Feature add-order. The feature option may be given as an ordered LIST of
    # {name, active, ...opts} entries (the list position IS the order in which
    # features are added), or as a {name: {opts}} map. Normalize a list to a
    # map (so merge/validate/init are unchanged) and remember the explicit
    # order; a map defaults to test-first so the `test` mock transport is
    # installed as the base of the transport wrapper chain.
    fpath = OPTION["feature"]["path"]
    featureorder: list[str] = []
    flist = _walk(opts, fpath)
    if isinstance(flist, list):
        fmap: Any = {}
        for entry in flist:
            if not isinstance(entry, dict):
                continue
            name = entry.get("name")
            if name is None:
                continue
            fopts = {k: v for k, v in entry.items() if k != "name"}
            fmap[name] = fopts
            featureorder.append(name)
        _place(opts, fpath, fmap)
    _add_secrets(cleanctx, opts)

    # Refused before validation: an option in a former form, at a former path,
    # retired, or a credential no scheme reads, saying why.
    refused = refused_option(opts)
    if refused is not None:
        err = ctx.make_error(
            refused["code"], sdkname + ": the " + refused["at"] + " option " + refused["text"])
        clean_util(cleanctx, err)
        raise err

    cfgfeature = config.get("feature")

    # Either switch puts the client in test mode; the mock transport is on
    # unless the caller switched the feature off itself.
    testpath = feature_path("test", "active")
    if _read(opts, "test.active") is True and isinstance(cfgfeature, dict) and \
            cfgfeature.get("test") is not None and not present(opts, testpath):
        _place(opts, testpath, True)

    # The chosen set's auth options and exchange sit beneath the caller's, as
    # the primary's do. A set of several schemes places each where the API
    # declares it. `authset`, not `set`, which is Python's own.
    authset, chosenby = _auth_set(ctx, cleanctx, config, given, opts, cfgopts, sdkname)
    if authset is not None:
        schemes = authset.get("scheme") or []
        lone = schemes[0] if 1 == len(schemes) else None
        placed = None if lone is not None else next(
            (key for key in _SCHEME_AUTH if _read(given, "auth." + key) not in (None, "")), None)
        if placed is not None:
            err = ctx.make_error(
                "set_placement", sdkname + ": the auth set '" + str(authset.get("name")) +
                "' places each of its schemes where the API declares it, so it takes no " +
                OPTION["auth." + placed]["path"] + " option")
            clean_util(cleanctx, err)
            raise err
        secretname = _walk(opts, feature_path("secrets", "name"))
        if lone is None and isinstance(cfgfeature, dict) and cfgfeature.get("secrets") is not None \
                and isinstance(secretname, str) and "" != secretname:
            err = ctx.make_error(
                "secrets_name", sdkname + ": the auth set '" + str(authset.get("name")) +
                "' asks the secrets feature for each of its credentials by its option's id, "
                "so it takes no " + feature_path("secrets", "name") + " option")
            clean_util(cleanctx, err)
            raise err
        if lone is None or isinstance(lone.get("auth"), dict):
            cfgopts = _scheme_auth(cfgopts, (lone or {}).get("auth") or {})
        config, cfgopts = _set_exchange(config, cfgopts, authset)
        cfgfeature = config.get("feature")

    fdefaults = _feature_defaults(cfgfeature, _walk(opts, fpath), [opts, cfgopts])
    if fdefaults is not None:
        _place(opts, fpath, fdefaults)

    # A key naming a real utility member REPLACES it; anything else is
    # attached as a custom extra. This mirrors ts, where the utility is an
    # open object and one setprop does both. Option keys are camelCase, as
    # ts spells them; members here are snake_case, converted by one rule.
    # Read from the caller's map: vs.clone flattens a callable object.
    custom_utils = _read(given, "utility")
    if isinstance(custom_utils, dict) and utility is not None:
        for key, val in custom_utils.items():
            member = _util_member(key)
            if member is not None and member != "custom" and hasattr(utility, member):
                setattr(utility, member, val)
            else:
                utility.custom[key] = val

    # THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE: `schema.OPTSPEC` is
    # built from the option records and each feature's own options, so an
    # option is added to the model, never here. NOT MUTATED: it is shared by
    # every client this process constructs.
    optspec = OPTSPEC

    # Preserve system.fetch before merge/validate.
    sys_fetch = _read(opts, "system.fetch")

    # Cloned: the process-wide config must not carry one client's options into the next.
    beneath = vs.clone(cfgopts)
    # A header of the caller's replaces the default of its name in any case.
    own = _read(opts, "headers")
    if isinstance(own, dict):
        drop_headers(_read(beneath, "headers"), [str(name).lower() for name in own])
    merged = _overlay(beneath, opts)
    for entry in _TYPED:
        if not present(merged, entry["path"]):
            _place(merged, entry["path"], vs.clone(entry["default"]))
    _add_secrets(cleanctx, merged)
    invalid: str | None = None
    try:
        validated = vs.validate(merged, _given_optspec(optspec, merged))
    except Exception as failed:
        invalid = str(failed)
    if invalid is not None:
        # The message quotes the offending value.
        err = ctx.make_error("options_invalid", invalid)
        clean_util(cleanctx, err)
        raise err
    opts = validated if isinstance(validated, dict) else {}

    if sys_fetch is not None:
        _place(opts, OPTION["system.fetch"]["path"], sys_fetch)

    authoff = _read(opts, "auth.active") is False

    testmode = _read(opts, "test.active") is True or _read(opts, "feature.test.active") is True

    # A feature's option is required only where that feature is active.
    unset = None if testmode else next(
        (entry for entry in OPTION.values() if entry["required"] is True
         and _walk(opts, entry["path"]) in (None, "")
         and (entry.get("feature") is None or _feature_active(opts, entry["feature"]))), None)
    if unset is not None:
        err = ctx.make_error(
            "option_required", sdkname + ": the " + unset["path"] + " option is required")
        clean_util(cleanctx, err)
        raise err

    # A server named by the caller gives the base URL, unless the caller gave
    # one, and its variables' defaults, beneath the caller's.
    basepath = OPTION["base"]["path"]
    named = _read(given, "server.name")
    givenbase = _read(given, "base")
    variables = _read(opts, "server.variable")
    if isinstance(named, str):
        declared = config.get("servers")
        servers = [s for s in declared if isinstance(s, dict)] if isinstance(declared, list) else []
        found = next((s for s in servers if named == s.get("name")), None)
        if found is None:
            names = [str(s.get("name")) for s in servers]
            err = ctx.make_error(
                "server_unknown", sdkname + ": no server is named '" + named +
                "': the API declares " + (", ".join(names) if names else "none"))
            clean_util(cleanctx, err)
            raise err
        if not isinstance(givenbase, str) or givenbase == "":
            _place(opts, basepath, found.get("url"))
        own = found.get("variables")
        variables = vs.clone(own if isinstance(own, dict) else {})
        caller = _read(given, "server.variable")
        if caller is not None:
            variables = _overlay(variables, caller)
        _place(opts, OPTION["server.variable"]["path"], variables)

    # A templated base URL (e.g. https://{tenant_id}.hanko.io) takes each
    # variable from the caller, else the server's default. One left empty
    # refuses a live client; test mode fills "test-<name>".
    base = _read(opts, "base")
    if isinstance(base, str) and "{" in base:
        values = variables if isinstance(variables, dict) else {}

        def _sub(m: re.Match[str]) -> str:
            name = m.group(1)
            val = values.get(name)
            val = val if isinstance(val, str) else ""
            if val == "":
                if testmode:
                    return "test-" + name
                err = ctx.make_error(
                    "server_var_required",
                    sdkname + ": the server variable '" + name + "' is required: "
                    "the API base URL is '" + base + "' — pass " +
                    _passed(OPTION["server.variable"]["path"], "{ " + name + ": '...' }") +
                    " in the SDK options")
                clean_util(cleanctx, err)
                raise err
            return val

        _place(opts, basepath, re.sub(r"\{([A-Za-z0-9_]+)\}", _sub, base))

    # An active feature is one this SDK generates, or one an extend instance
    # carries (station's adopt path): the constructor can add no other.
    generated = sorted(cfgfeature.keys()) if isinstance(cfgfeature, dict) else []
    fmap = _walk(opts, fpath)
    fmap = fmap if isinstance(fmap, dict) else {}
    for fname in sorted(fmap.keys()):
        fopts = fmap.get(fname)
        if isinstance(fopts, dict) and fopts.get("active") is True \
                and fname not in generated and fname not in extended:
            err = ctx.make_error(
                "feature_unknown", sdkname + ": no feature is named '" + fname +
                "': the SDK generates " + (", ".join(generated) if generated else "none"))
            clean_util(cleanctx, err)
            raise err

    # Where the project requires its credential, a client is refused without
    # the chosen set's, unless auth is off, the client is in test mode, or the
    # secrets or station feature supplies it later. With none chosen, every set
    # is named.
    sets = config.get("sets")
    required = [s for s in (sets if isinstance(sets, list) else [])
                if isinstance(s, dict) and s.get("credential")]
    credential = config.get("credential")
    if authset is not None:
        credential = [_option_path(id) for id in authset.get("credential") or []]
    missing = [path for path in (credential if isinstance(credential, list) else [])
               if not isinstance(_walk(opts, path), str) or _walk(opts, path) == ""]
    if missing and not authoff and not testmode and not secrets_active(opts):
        words = "set " + ", or ".join(
            " and ".join("`" + _option_path(id) + "`" for id in s["credential"]) for s in required) \
            if "first" == chosenby and 1 < len(required) else \
            "set the " + " and ".join(missing) + " option" + ("s" if 1 < len(missing) else "")
        err = ctx.make_error(
            "auth_required", sdkname + ": the API requires a credential: " + words +
            ", or, for a client that calls only endpoints needing no credential, set " +
            OPTION["auth.active"]["path"] + " to false")
        clean_util(cleanctx, err)
        raise err

    if authset is not None and not authoff:
        _place(opts, OPTION["auth.scheme"]["path"], authset.get("name"))
        signs = next((s for s in authset.get("scheme") or [] if "hmac" == s.get("kind")), None)
        if authset.get("credential") and signs is not None and not testmode \
                and _read(opts, "feature.hmac.active") is not True:
            err = ctx.make_error(
                "hmac_inactive", sdkname + ": the auth scheme '" + str(signs.get("name")) +
                "' signs every request, and the hmac feature that signs " +
                ("is not active: set " + feature_path("hmac", "active") + ", or"
                 if "hmac" in generated else "is not in this SDK:") +
                " choose another scheme with " + OPTION["auth.scheme"]["path"])
            clean_util(cleanctx, err)
            raise err

    # Resolve the feature add-order: an explicit list order (above) wins, and
    # the names it leaves out follow it test-first, then sorted, so the outcome
    # is deterministic and `test` is the base transport of a map. A feature
    # this SDK generates is placed too where its switch sits outside the map.
    listed = list(fmap.keys())
    names = sorted(n for n in listed + [g for g in generated if g not in listed and
                                         _read(opts, "feature." + g + ".active") is True]
                   if n not in featureorder)
    if "test" in names:
        rest = ["test"] + [n for n in names if n != "test"]
    else:
        rest = names
    # Station special case, mirroring test's: its transport wrap must
    # sit immediately outside the base transport (inside every other
    # transport wrap), so map-form activation hoists it to just after
    # test - or first, when no test entry exists. Without this the
    # sorted default would init station last and wrap OUTSIDE the
    # recording features, turning its wire-truth events into fiction.
    if "station" in rest:
        rest = [n for n in rest if n != "station"]
        at = rest.index("test") + 1 if "test" in rest else 0
        rest.insert(at, "station")
    featureorder = featureorder + rest

    # The registry stays MUTABLE, as features register what they resolve after
    # construction, and sits beside the options: callers read those back.
    ctx.cleancfg = cleancfg

    # Again over the merged result: the config's own defaults can carry one.
    _clean_add_options(cleanctx, opts)

    # Last, once the options are final: each is read here, once, by its path.
    table = make_option_table(opts, {
        "featureorder": featureorder, "testmode": testmode,
        "set": None if authset is None or authoff else vs.clone(authset),
        "allowmethod": allow_set(_read(opts, "allow.method")),
        "allowop": allow_set(_read(opts, "allow.op")),
        "server": {"base": isinstance(givenbase, str) and "" != givenbase,
                   "variable": vs.clone(_own_variables(given))},
    })
    if xentry is not None and xentry["active"] is True:
        table[xentry["slot"]] = extend
    ctx.optable = table

    return opts


# The secrets and station features supply the credential at the transport,
# after the construction check and the auth step.
def secrets_active(options: Any) -> bool:
    return secrets_place(SimpleNamespace(options=options))


# Whether the constructor turns a feature on, asked before there is a table.
def _feature_active(options: Any, name: str) -> bool:
    return feature_option(SimpleNamespace(options=options), name, "active") is True


# A copy of the config's options with the primary's auth options replaced by
# the scheme's, each at its option's path.
def _scheme_auth(cfgopts: dict[str, Any], auth: dict[str, Any]) -> dict[str, Any]:
    out: dict[str, Any] = vs.clone(cfgopts)
    for key in _SCHEME_AUTH:
        path = OPTION["auth." + key]["path"]
        if key in auth:
            _place(out, path, auth[key])
        else:
            _drop(out, path)
    return out


# The caller's own variables, else the option's own default; never the base URL's.
def _own_variables(given: Any) -> Any:
    own = _read(given, "server.variable")
    entry = OPTION.get("server.variable") or {}
    return entry.get("default") if own is None and entry.get("active") is True else own


# An option's value at its path in a map, by its id.
def _read(node: Any, id: str) -> Any:
    entry = OPTION.get(id)
    return _walk(node, entry["path"] if entry is not None else id)


def _walk(node: Any, path: str) -> Any:
    for key in path.split("."):
        if not isinstance(node, dict):
            return None
        node = node.get(key)
    return node


def _add_secrets(cleanctx: _CleanCtx, opts: dict[str, Any]) -> None:
    for entry in _SECRETS:
        clean_add_sensitive(cleanctx, _walk(opts, entry["path"]), True)


# The over values on base, which it changes: maps merge at every depth, and
# anything else, a list among them, replaces what is beneath it.
def _overlay(base: Any, over: Any) -> Any:
    if not is_map(base) or not is_map(over):
        return over
    for key, val in over.items():
        base[key] = _overlay(base.get(key), val)
    return base


# A value as a caller passes it at a path: `{ a: { b: value } }`.
def _passed(path: str, value: str) -> str:
    for key in reversed(path.split(".")):
        value = "{ " + key + ": " + value + " }"
    return value


# Sets a value at a path, making the maps absent on the way. A value on the
# way that is not a map is left for validation to refuse.
def _place(node: dict[str, Any], path: str, value: Any) -> None:
    keys = path.split(".")
    for key in keys[:-1]:
        if node.get(key) is None:
            node[key] = {}
        elif not isinstance(node[key], dict):
            return
        node = node[key]
    node[keys[-1]] = value


def _drop(node: Any, path: str) -> None:
    keys = path.split(".")
    for key in keys[:-1]:
        node = node.get(key) if isinstance(node, dict) else None
    if isinstance(node, dict):
        node.pop(keys[-1], None)


# A copy of the map with the value at the path left out; the given map is untouched.
def _without(node: Any, keys: list[str]) -> Any:
    if not isinstance(node, dict) or keys[0] not in node:
        return node
    out = dict(node)
    if 1 == len(keys):
        del out[keys[0]]
    else:
        out[keys[0]] = _without(node[keys[0]], keys[1:])
    return out


# The set the caller names, else the server in use's, else the first whose
# every credential has a value, else the first; and which of those it was.
def _auth_set(ctx: ProjectNameContext, cleanctx: _CleanCtx, config: Any, given: dict[str, Any],
              opts: dict[str, Any], cfgopts: dict[str, Any],
              sdkname: str) -> tuple[dict[str, Any] | None, str | None]:
    declared = config.get("sets") if isinstance(config, dict) else None
    sets: list[dict[str, Any]] = \
        [s for s in declared if isinstance(s, dict)] if isinstance(declared, list) else []
    if _read(given, "auth.active") is False or 0 == len(sets):
        return None, None

    servers = config.get("servers")
    servers = [s for s in servers if isinstance(s, dict)] if isinstance(servers, list) else []
    named = _read(given, "server.name")
    givenbase = _read(given, "base")
    if isinstance(named, str):
        server = next((s for s in servers if named == s.get("name")), None)
    elif not isinstance(givenbase, str) or "" == givenbase:
        server = servers[0] if servers else None
    else:
        server = None
    asked = _read(given, "auth.scheme")
    served = server or {}
    name = asked if isinstance(asked, str) and "" != asked else \
        served.get("set") if served.get("set") is not None else served.get("scheme")
    if isinstance(name, str) and "" != name:
        return _named_set(ctx, cleanctx, sets, name, sdkname), "name"

    def value(id: Any) -> bool:
        if not isinstance(id, str):
            return False
        val = _walk(opts, _option_path(id))
        if val is None:
            val = _walk(cfgopts, _option_path(id))
        return isinstance(val, str) and "" != val

    met = next((s for s in sets if all(_scheme_met(scheme, value)
                                       for scheme in s.get("scheme") or [])), None)
    return (met, "met") if met is not None else (sets[0], "first")


# A scheme has what it sends with: every slot's credential, or for a kind
# that refreshes its token, the token or what refreshes it.
def _scheme_met(scheme: dict[str, Any], value: Callable[[Any], bool]) -> bool:
    found = scheme.get("slot")
    slot: dict[str, Any] = found if isinstance(found, dict) else {}
    if "client" == scheme.get("kind"):
        return value(slot.get("token")) or (value(slot.get("id")) and value(slot.get("secret")))
    if "refresh" == scheme.get("kind"):
        return value(slot.get("token")) or value(slot.get("refresh"))
    return all(value(id) for id in slot.values())


# A set by its name, its schemes' names joined by + in any order, else the
# set a declared scheme, or a kind only one scheme has, is sent alone in.
def _named_set(ctx: ProjectNameContext, cleanctx: _CleanCtx, sets: list[dict[str, Any]], name: str,
               sdkname: str) -> dict[str, Any]:
    def key(n: Any) -> str:
        return "+".join(sorted(str(n).split("+")))

    found = next((s for s in sets if key(name) == key(s.get("name"))), None)
    if found is not None:
        return found

    schemes = [scheme for s in sets for scheme in s.get("scheme") or []]
    kinded = list(dict.fromkeys(str(s.get("name")) for s in schemes if name == s.get("kind")))
    scheme = name if any(name == s.get("name") for s in schemes) else \
        kinded[0] if 1 == len(kinded) else None

    def holding(names: list[str]) -> list[str]:
        return [str(s.get("name")) for s in sets
                if any(x.get("name") in names for x in s.get("scheme") or [])]

    if scheme is not None:
        alone = next((s for s in sets if 1 == len(s.get("scheme") or [])
                      and scheme == s["scheme"][0].get("name")), None)
        if alone is not None:
            return alone
        sending = holding([scheme])
        err = ctx.make_error(
            "scheme_unknown", sdkname + ": no set sends the auth scheme '" + scheme +
            "' alone: name " + ("the set " if 1 == len(sending) else "one of the sets ") +
            ", ".join("'" + n + "'" for n in sending))
        clean_util(cleanctx, err)
        raise err

    if 1 < len(kinded):
        err = ctx.make_error(
            "scheme_ambiguous", sdkname + ": the API declares " + str(len(kinded)) + " '" +
            name + "' schemes: name one of " + ", ".join(holding(kinded)))
        clean_util(cleanctx, err)
        raise err

    names = [str(s.get("name")) for s in sets if "" != s.get("name")]
    err = ctx.make_error(
        "scheme_unknown", sdkname + ": no auth scheme is named '" + name +
        "': the API declares " + (", ".join(names) if names else "none"))
    clean_util(cleanctx, err)
    raise err


# The chosen set's exchange in the feature's options, where the model's hold
# the primary's. A key bound to an option of its own goes to that option.
def _set_exchange(config: dict[str, Any], cfgopts: dict[str, Any],
                  authset: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    scheme = next((s for s in authset.get("scheme") or []
                   if isinstance(s.get("exchange"), dict)), None)
    secrets = vs.getprop(config.get("feature"), "secrets")
    fopts = vs.getprop(secrets, "options")
    if scheme is None or not isinstance(fopts, dict):
        return config, cfgopts
    exchange = scheme["exchange"]
    block = feature_path("secrets", "exchange")
    own: dict[str, Any] = {}
    placed = cfgopts
    for key, val in exchange.items():
        bound = vs.getprop(scheme.get("slot"), "scope") if "scope" == key else None
        at = _option_path(bound) if isinstance(bound, str) else \
            feature_path("secrets", "exchange." + key)
        if block + "." + key == at:
            own[key] = vs.clone(val)
        else:
            if placed is cfgopts:
                placed = vs.clone(cfgopts)
            _place(placed, at, vs.clone(val))
    given = fopts.get("exchange")
    options = dict(fopts, exchange=_overlay(vs.clone(given if isinstance(given, dict) else {}), own))
    feature = dict(config["feature"], secrets=dict(secrets, options=options))
    return dict(config, feature=feature), placed


# Where a caller sets an option, by its id.
def _option_path(id: str) -> str:
    entry = OPTION.get(id)
    return entry["path"] if entry is not None else id


# Whether a feature starts: its switch may sit outside the feature map.
def _starts(name: str, dflt: dict[str, Any], layers: list[Any]) -> bool:
    path = feature_path(name, "active")
    given = [val for val in (_walk(layer, path) for layer in layers) if val is not None]
    return (given[0] if given else dflt.get("active")) is True


# The model's options for a feature sit beneath the caller's.
def _feature_defaults(cfgfeature: Any, feature: Any, layers: list[Any]) -> dict[str, Any] | None:
    if feature is not None and not isinstance(feature, dict):
        return None
    out = dict(feature or {})
    for name, fdef in (cfgfeature if isinstance(cfgfeature, dict) else {}).items():
        dflt = fdef.get("options") if isinstance(fdef, dict) else None
        given = out.get(name)
        if not isinstance(dflt, dict) or (given is None and not _starts(name, dflt, layers)) \
                or (given is not None and not isinstance(given, dict)):
            continue
        out[name] = _overlay(vs.clone(dflt), given) if name in out else vs.clone(dflt)
    return out


# The spec less the optional entries the options leave out, one per set:
# validating their alternatives is the bulk of a client's construction.
_GIVEN_OPTSPEC: dict[tuple[tuple[str, ...], tuple[str, ...]], Any] = {}


def _given_optspec(optspec: Any, opts: Any) -> Any:
    fpath = OPTION["feature"]["path"]
    top = _unused_optional(optspec, opts)
    named = _unused_optional(vs.getpath(optspec, fpath), vs.getpath(opts, fpath))
    if not top and not named:
        return optspec
    key = (tuple(top), tuple(named))
    spec = _GIVEN_OPTSPEC.get(key)
    if spec is None:
        spec = vs.clone(optspec)
        for name in top:
            vs.delprop(spec, name)
        for name in named:
            vs.delprop(vs.getpath(spec, fpath), name)
        _GIVEN_OPTSPEC[key] = spec
    return spec


# An absent value gives no keys. A map spec left with no named key validates
# as open, unless its `$CHILD` names every given key anyway.
def _unused_optional(spec: Any, given: Any) -> list[str]:
    given = {} if given is None else given
    if not vs.ismap(spec) or not vs.ismap(given):
        return []
    names = vs.keysof(given)
    keys = vs.keysof(spec)
    drop = [key for key in keys if "$" not in key and key not in names
            and _optional_entry(vs.getprop(spec, key))]
    named = any("$" not in key and key not in drop for key in keys)
    return drop if named or vs.haskey(spec, "`$CHILD`") else []


# [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
def _optional_entry(spec: Any) -> bool:
    count = vs.getelem(spec, 1)
    least = vs.getprop(count, "min")
    return (vs.islist(spec) and "`$NOF`" == vs.getelem(spec, 0)
            and "`$NIL`" == vs.getelem(spec, -1) and vs.ismap(count)
            and 1 == len(vs.keysof(count)) and type(least) in (int, float) and 1 == least)


# A feature's name is not a field name: only the sensitive names inside its
# settings count, so `secrets` does not make every setting a secret. The test
# feature's entity data holds no credential, and nor do rbac's rules, keyed by
# entity and operation names.
def _clean_add_options(cleanctx: _CleanCtx, opts: dict[str, Any]) -> None:
    top: Any = opts
    for path in _UNREGISTERED:
        top = _without(top, path.split("."))
    clean_add_sensitive(cleanctx, top)
    feature = _walk(opts, OPTION["feature"]["path"])
    if isinstance(feature, dict):
        blocks = list(feature.items())
    elif isinstance(feature, list):
        blocks = [(b.get("name") if isinstance(b, dict) else None, b) for b in feature]
    else:
        blocks = [(None, feature)]
    for name, fopts in blocks:
        clean_add_sensitive(cleanctx, _plain(fopts, name))


def _plain(block: Any, name: Any) -> Any:
    if isinstance(block, dict):
        omit = ("entity", "rules") if "rbac" == name else ("entity",)
        return {k: v for k, v in block.items() if k not in omit}
    return block
