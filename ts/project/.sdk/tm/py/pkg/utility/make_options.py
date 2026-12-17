# ProjectName SDK utility: make_options

from __future__ import annotations
import re
from types import SimpleNamespace
from typing import TYPE_CHECKING, Any
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.schema import OPTSPEC
from projectname_sdk.utility.clean import (
    clean_util, clean_add_util, clean_add_sensitive, make_clean_config, split_values)
from projectname_sdk.utility.option import (
    OPTION, allow_set, feature_path, make_option_table, present, refused_option,
    secrets_active as secrets_place)

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


_CLEAN = ["active", "keys", "values", "mask", "hint", "min"]

# The auth options a scheme sets, by the key after `auth.` in each option's id.
_SCHEME_AUTH = ["prefix", "basic", "in", "name"]

# A credential is one by its record, wherever the model moves it.
_SECRETS = [entry for entry in OPTION.values() if entry["active"] is True and entry["secret"] is True]

# Registration skips these: entity blocks hold settings and seeded records, the
# clean settings are no credential, and each feature block is registered alone.
_UNREGISTERED = [OPTION[id]["path"] for id in ["entity", "feature", "test.entity"] if id in OPTION] + \
    [OPTION["clean." + key]["path"] for key in _CLEAN if "clean." + key in OPTION]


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


def make_options_util(ctx: ProjectNameContext) -> dict[str, Any]:
    options = ctx.options if isinstance(ctx.options, dict) else {}
    utility = ctx.utility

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

    # `auth: None` is the documented way to disable auth outright, and
    # prepare_auth honours it before it ever reads the apikey. It cannot
    # survive validate: depending on the struct port a stored null is either
    # REPLACED by the optspec default — transmitting the credential the
    # caller withheld — or REJECTED outright. Withhold the key for validate,
    # then put the null back. Same fix as ts/js/go make_options.
    #
    # Suppliedness cannot be recovered after validate, hence here, and it
    # must tell an ABSENT auth from a present None: only the latter is a
    # suppression.
    authpath = OPTION["auth"]["path"]
    authsuppressed = present(options, authpath) and _walk(options, authpath) is None

    opts = vs.clone(options)
    if not isinstance(opts, dict):
        opts = {}

    config = ctx.config if isinstance(ctx.config, dict) else {}
    co = config.get("options")
    cfgopts: dict[str, Any] = co if isinstance(co, dict) else {}

    sdkname = "SDK"
    mn = vs.getpath(config, "main.name")
    if isinstance(mn, str) and mn != "":
        sdkname = mn
    given = options

    # The secret registry exists BEFORE validation, fed from the raw input,
    # so the constructor's own rejection of a mistyped credential is clean
    # too. An absent setting is left out, or merge would erase the defaults.
    cleancfg = make_clean_config(vs.merge([
        {}, _clean_layer(OPTSPEC), vs.clone(_clean_layer(cfgopts)), _clean_layer(opts)]))
    cleanctx = _CleanCtx(cleancfg)
    _clean_add_options(cleanctx, opts)
    for raw in split_values(_read(cfgopts, "clean.values")) + \
            split_values(_read(opts, "clean.values")):
        clean_add_util(cleanctx, raw)

    if authsuppressed:
        _drop(opts, authpath)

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

    # Refused before validation: a moved or retired option, naming where it is set now.
    refused = refused_option(opts)
    if refused is not None:
        rentry, where, moved = refused
        retired = rentry.get("retired")
        err = ctx.make_error(
            "option_moved", sdkname + ": the " + where + " option has moved: set " +
            rentry["path"] + " instead") if moved else ctx.make_error(
            "option_retired", sdkname + ": the " + where + " option is retired" +
            ("" if "" == retired else ": " + str(retired)))
        clean_util(cleanctx, err)
        raise err

    cfgfeature = config.get("feature")
    fdefaults = _feature_defaults(cfgfeature, _walk(opts, fpath))
    if fdefaults is not None:
        _place(opts, fpath, fdefaults)

    # The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    scheme = _auth_scheme(ctx, cleanctx, config, given, sdkname)
    if isinstance(scheme, dict) and isinstance(scheme.get("auth"), dict):
        cfgopts = _scheme_auth(cfgopts, scheme["auth"])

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

    # Clone the config side before merging: `config` is a process-wide
    # singleton (see config.shared_config), and merge would otherwise use its
    # nested dicts as merge TARGETS — one instance's options (server, headers,
    # ...) would contaminate every instance constructed after it.
    merged = vs.merge([{}, vs.clone(cfgopts), opts])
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

    # Restore the suppression the optspec default would otherwise erase.
    if authsuppressed:
        _place(opts, authpath, None)

    testmode = _read(opts, "test.active") is True or _read(opts, "feature.test.active") is True

    unset = None if testmode else next(
        (entry for entry in OPTION.values() if entry["required"] is True
         and _walk(opts, entry["path"]) in (None, "")), None)
    if unset is not None:
        err = ctx.make_error(
            "option_required", sdkname + ": the " + unset["path"] + " option is required")
        clean_util(cleanctx, err)
        raise err

    # A server named by the caller gives the base URL, unless the caller gave
    # one, and its own variables' defaults.
    basepath = OPTION["base"]["path"]
    named = _read(given, "server.name")
    givenbase = _read(given, "base")
    server = _read(opts, "server.name")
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
        server = found.get("variables")

    # Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
    # Every placeholder must resolve to a non-empty value: from the server
    # option (user), else the config default. A placeholder that resolves
    # to "" is a construction ERROR in live mode — the URL cannot work — but
    # in test mode substitutes the deterministic value "test-<name>" so
    # offline tests need no configuration.
    base = _read(opts, "base")
    if isinstance(base, str) and "{" in base:
        variables = server if isinstance(server, dict) else {}

        def _sub(m: re.Match[str]) -> str:
            name = m.group(1)
            val = variables.get(name)
            val = val if isinstance(val, str) else ""
            if val == "":
                if testmode:
                    return "test-" + name
                err = ctx.make_error(
                    "server_var_required",
                    sdkname + ": the server variable '" + name + "' is required: "
                    "the API base URL is '" + base + "' — pass " +
                    _passed(OPTION["server.name"]["path"], '{"' + name + '": "..."}') +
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

    # Refused without the credential the scheme needs, unless auth is off,
    # the client is in test mode, or the secrets feature supplies it later.
    credential = config.get("credential")
    if isinstance(scheme, dict) and isinstance(scheme.get("credential"), list):
        credential = scheme["credential"]
    missing = [path for path in (credential if isinstance(credential, list) else [])
               if not isinstance(_walk(opts, path), str) or _walk(opts, path) == ""]
    if missing and not authsuppressed and not testmode and not secrets_active(opts):
        err = ctx.make_error(
            "auth_required", sdkname + ": the API requires a credential: set the " +
            " and ".join(missing) + " option" + ("s" if 1 < len(missing) else "") +
            ", or, for a client that calls only endpoints needing no credential, "
            'pass "' + authpath + '": None')
        clean_util(cleanctx, err)
        raise err

    if scheme is not None and not authsuppressed:
        _place(opts, OPTION["auth.scheme"]["path"], scheme.get("name"))
        if "hmac" == scheme.get("kind") and not testmode \
                and _read(opts, "feature.hmac.active") is not True:
            err = ctx.make_error(
                "hmac_inactive", sdkname + ": the auth scheme '" + str(scheme.get("name")) +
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
        "scheme": None if scheme is None or authsuppressed else vs.clone(scheme),
        "allowmethod": allow_set(_read(opts, "allow.method")),
        "allowop": allow_set(_read(opts, "allow.op")),
    })
    if xentry is not None and xentry["active"] is True:
        table[xentry["slot"]] = extend
    ctx.optable = table

    return opts


# The secrets feature supplies the credential at the transport, after the
# construction check and the auth step.
def secrets_active(options: Any) -> bool:
    return secrets_place(SimpleNamespace(options=options))


# A copy of the config's options with the primary's auth options replaced by
# the scheme's, each at its option's path.
def _scheme_auth(cfgopts: dict[str, Any], auth: dict[str, Any]) -> dict[str, Any]:
    out: dict[str, Any] = vs.clone(cfgopts)
    _place(out, OPTION["auth"]["path"], {})
    for key in _SCHEME_AUTH:
        path = OPTION["auth." + key]["path"]
        if key in auth:
            _place(out, path, auth[key])
        else:
            _drop(out, path)
    return out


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


# The clean settings a map holds, by key, each read at its option's path.
def _clean_layer(node: Any) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for key in _CLEAN:
        val = _read(node, "clean." + key)
        if val is not None:
            out[key] = val
    return out


# A value as a caller passes it at a path: `{"a": {"b": value}}`.
def _passed(path: str, value: str) -> str:
    for key in reversed(path.split(".")):
        value = '{"' + key + '": ' + value + '}'
    return value


# Sets a value at a path, making the maps on the way.
def _place(node: dict[str, Any], path: str, value: Any) -> None:
    keys = path.split(".")
    for key in keys[:-1]:
        if not isinstance(node.get(key), dict):
            node[key] = {}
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


# The caller's scheme, else the named server's, else the default server's
# where the caller gave no base, else the primary.
def _auth_scheme(ctx: ProjectNameContext, cleanctx: _CleanCtx, config: Any, given: dict[str, Any],
                 sdkname: str) -> dict[str, Any] | None:
    declared = config.get("schemes") if isinstance(config, dict) else None
    schemes: list[dict[str, Any]] = \
        [s for s in declared if isinstance(s, dict)] if isinstance(declared, list) else []
    authpath = OPTION["auth"]["path"]
    if (present(given, authpath) and _walk(given, authpath) is None) or 0 == len(schemes):
        return None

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
    name = asked if isinstance(asked, str) and "" != asked else \
        (server or {}).get("scheme")
    if name is None or "" == name:
        return schemes[0]

    # A declared name, else a kind exactly one scheme has.
    kinded = [s for s in schemes if name == s.get("kind")]
    found: dict[str, Any] | None = next((s for s in schemes if name == s.get("name")), None)
    if found is None and 1 == len(kinded):
        found = kinded[0]
    names = [str(s.get("name")) for s in schemes if "" != s.get("name")]
    if found is None and 1 < len(kinded):
        err = ctx.make_error(
            "scheme_ambiguous", sdkname + ": the API declares " + str(len(kinded)) + " '" +
            name + "' schemes: name one of " + ", ".join(str(s.get("name")) for s in kinded))
        clean_util(cleanctx, err)
        raise err
    if found is None:
        err = ctx.make_error(
            "scheme_unknown", sdkname + ": no auth scheme is named '" + name +
            "': the API declares " + (", ".join(names) if names else "none"))
        clean_util(cleanctx, err)
        raise err

    # prepare_auth places a credential where the primary scheme does, and nowhere else.
    def where(auth: Any) -> str:
        return (auth.get("in") if isinstance(auth, dict) else None) or "header"
    primary = _read(config.get("options"), "auth.in") or "header"
    if "hmac" != found.get("kind") and where(found.get("auth")) != primary:
        err = ctx.make_error(
            "scheme_placement", sdkname + ": the auth scheme '" + name +
            "' sends its credential in the " + where(found.get("auth")) +
            ", and this client places one in the " + str(primary))
        clean_util(cleanctx, err)
        raise err

    return found


# The model's options for a feature sit beneath the caller's, key by key: a
# key the caller sets replaces the default whole, so a list is never merged.
def _feature_defaults(cfgfeature: Any, feature: Any) -> dict[str, Any] | None:
    if feature is not None and not isinstance(feature, dict):
        return None
    out = dict(feature or {})
    for name, fdef in (cfgfeature if isinstance(cfgfeature, dict) else {}).items():
        dflt = fdef.get("options") if isinstance(fdef, dict) else None
        given = out.get(name)
        if not isinstance(dflt, dict) or (given is None and dflt.get("active") is not True) \
                or (given is not None and not isinstance(given, dict)):
            continue
        merged = vs.clone(dflt)
        merged.update(given or {})
        out[name] = merged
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
# settings count, so `secrets` does not make every setting a secret. Entity
# blocks (per-entity settings, seeded records) hold no credential, and nor do
# rbac's rules, keyed by entity and operation names.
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
