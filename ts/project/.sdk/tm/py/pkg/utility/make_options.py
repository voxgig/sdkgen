# ProjectName SDK utility: make_options

from __future__ import annotations
from typing import TYPE_CHECKING, Any
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.schema import OPTSPEC
from projectname_sdk.utility.clean import (
    clean_util, clean_add_util, clean_add_sensitive, make_clean_config, split_values)

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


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
    options = ctx.options or {}

    # Merge custom utility overrides.
    #
    # A key naming a real utility member REPLACES it; anything else is
    # attached as a custom extra. This mirrors ts, where the utility is an
    # open object and one setprop does both.
    #
    # Without the replace half this was a no-op: every entry went to
    # `utility.custom`, which nothing reads, so a caller passing
    # `utility={"fetcher": my_transport}` - the documented way to script the
    # transport, and the seam the shared feature corpus runs on - was
    # silently ignored while ts and js honoured it.
    #
    # Option keys are camelCase, as ts spells them; members here are
    # snake_case. Converting rather than listing keeps the mapping to one
    # rule, so a utility added later is overridable without touching this.
    custom_utils = vs.getprop(options, "utility")
    if isinstance(custom_utils, dict):
        utility = ctx.utility
        if utility is not None:
            for key, val in custom_utils.items():
                member = _util_member(key)
                if member is not None and member != "custom" and hasattr(utility, member):
                    setattr(utility, member, val)
                else:
                    utility.custom[key] = val

    # Feature INSTANCES supplied at construction (the station adopt path)
    # are consumed by the constructor's feature-add loop straight from the
    # RAW construction options - extend is consumed exactly once, at
    # construction. They are stripped here so they never enter the cloned
    # option map: vs.clone flattens arbitrary objects, and options_map()
    # re-clones self.options on every request.
    extend = options.get("extend") if isinstance(options, dict) else None
    extended = [f.get("name") if isinstance(f, dict) else getattr(f, "name", None)
                for f in (extend if isinstance(extend, list) else [])]
    if isinstance(options, dict) and options.get("extend") is not None:
        options = {k: v for k, v in options.items() if k != "extend"}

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
    authsuppressed = (
        isinstance(options, dict) and "auth" in options and options["auth"] is None)

    opts = vs.clone(options)
    if not isinstance(opts, dict):
        opts = {}

    config = ctx.config or {}
    cfgopts = {}
    co = config.get("options") if isinstance(config, dict) else None
    if isinstance(co, dict):
        cfgopts = co

    # The secret registry exists BEFORE validation, fed from the raw input,
    # so the constructor's own rejection of a mistyped credential is clean
    # too.
    cfgclean: dict[str, Any] = cfgopts["clean"] if isinstance(cfgopts.get("clean"), dict) else {}
    rawclean: dict[str, Any] = opts["clean"] if isinstance(opts.get("clean"), dict) else {}
    cleancfg = make_clean_config(vs.merge([
        {}, vs.clone(OPTSPEC.get("clean")), vs.clone(cfgclean), rawclean]))
    cleanctx = _CleanCtx(cleancfg)
    _clean_add_options(cleanctx, {k: v for k, v in opts.items() if k != "clean"})
    for raw in split_values(cfgclean.get("values")) + split_values(rawclean.get("values")):
        clean_add_util(cleanctx, raw)

    if authsuppressed:
        opts.pop("auth", None)

    # Feature add-order. options["feature"] may be given as an ordered LIST of
    # {name, active, ...opts} entries (the list position IS the order in which
    # features are added), or as a {name: {opts}} map. Normalize a list to a
    # map (so merge/validate/init are unchanged) and remember the explicit
    # order; a map defaults to test-first so the `test` mock transport is
    # installed as the base of the transport wrapper chain.
    featureorder: list[str] = []
    if isinstance(opts.get("feature"), list):
        fmap: Any = {}
        for entry in opts["feature"]:
            if not isinstance(entry, dict):
                continue
            name = entry.get("name")
            if name is None:
                continue
            fopts = {k: v for k, v in entry.items() if k != "name"}
            fmap[name] = fopts
            featureorder.append(name)
        opts["feature"] = fmap

    fdefaults = _feature_defaults(
        config.get("feature") if isinstance(config, dict) else None, opts.get("feature"))
    if fdefaults is not None:
        opts["feature"] = fdefaults

    sdkname = "SDK"
    if isinstance(config, dict):
        mn = vs.getpath(config, "main.name")
        if isinstance(mn, str) and mn != "":
            sdkname = mn
    given = options if isinstance(options, dict) else {}

    # The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    scheme = _auth_scheme(ctx, cleanctx, config, given, sdkname)
    if isinstance(scheme, dict) and isinstance(scheme.get("auth"), dict):
        cfgopts = {**cfgopts, "auth": scheme["auth"]}

    # THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
    #
    # `schema.OPTSPEC` is built from the model: `main.kit.optspec` for the
    # standard options, plus one entry per feature this target carries, taken
    # from that feature's own `config.options` / `config.optspec`. Editing
    # this file to add an option would put it back where it was — one of
    # twenty hand-maintained copies of a schema nothing cross-checked — so
    # add it to the model instead and every ported target validates it.
    #
    # NOT MUTATED. It is a module-level dict shared by every client this
    # process constructs; anything this function defaults is applied to the
    # RESULT, never to the spec.
    optspec = OPTSPEC

    # Preserve system.fetch before merge/validate.
    sys_fetch = vs.getpath(opts, "system.fetch")

    # Clone the config side before merging: `config` is a process-wide
    # singleton (see config.shared_config), and merge would otherwise use its
    # nested dicts as merge TARGETS — one instance's options (server, headers,
    # ...) would contaminate every instance constructed after it.
    merged = vs.merge([{}, vs.clone(cfgopts), opts])
    try:
        validated = vs.validate(merged, _given_optspec(optspec, merged))
    except Exception as failed:
        # The message quotes the offending value.
        clean_util(cleanctx, failed)
        raise
    if not isinstance(validated, dict):
        validated = {}
    opts = validated

    # Restore the suppression the optspec default would otherwise erase.
    if authsuppressed:
        opts["auth"] = None

    testmode = (
        vs.getpath(opts, "test.active") is True
        or vs.getpath(opts, "feature.test.active") is True
    )
    # A server named by the caller gives the base URL, unless the caller gave
    # one, and its own variables' defaults.
    server = opts.get("server")
    if isinstance(given.get("server"), str):
        servers = config.get("servers") if isinstance(config, dict) else None
        servers = [s for s in servers if isinstance(s, dict)] if isinstance(servers, list) else []
        named = next((s for s in servers if given["server"] == s.get("name")), None)
        if named is None:
            names = [str(s.get("name")) for s in servers]
            err = ctx.make_error(
                "server_unknown", sdkname + ": no server is named '" + given["server"] +
                "': the API declares " + (", ".join(names) if names else "none"))
            clean_util(cleanctx, err)
            raise err
        if not isinstance(given.get("base"), str) or given.get("base") == "":
            opts["base"] = named.get("url")
        server = named.get("variables")

    # Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
    # Every placeholder must resolve to a non-empty value: from
    # options["server"] (user), else the config default. A placeholder that
    # resolves to "" is a construction ERROR in live mode — the URL cannot
    # work — but in test mode substitutes the deterministic value
    # "test-<name>" so offline tests need no configuration.
    base = opts.get("base")
    if isinstance(base, str) and "{" in base:
        import re as _re
        server = server if isinstance(server, dict) else {}

        def _sub(m: _re.Match[str]) -> str:
            name = m.group(1)
            val = server.get(name)
            val = val if isinstance(val, str) else ""
            if val == "":
                if testmode:
                    return "test-" + name
                raise ValueError(
                    sdkname + ": the server variable '" + name + "' is required: "
                    "the API base URL is '" + base + "' — pass "
                    '{"server": {"' + name + '": "..."}} in the SDK options')
            return val

        opts["base"] = _re.sub(r"\{([A-Za-z0-9_]+)\}", _sub, base)

    # An active feature is one this SDK generates, or one an extend instance
    # carries (station's adopt path): the constructor can add no other.
    cfgfeature = config.get("feature") if isinstance(config, dict) else None
    generated = sorted(cfgfeature.keys()) if isinstance(cfgfeature, dict) else []
    fmap = opts.get("feature") if isinstance(opts.get("feature"), dict) else {}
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
    credential = config.get("credential") if isinstance(config, dict) else None
    if isinstance(scheme, dict) and isinstance(scheme.get("credential"), list):
        credential = scheme["credential"]
    missing = [name for name in (credential if isinstance(credential, list) else [])
               if not isinstance(opts.get(name), str) or opts.get(name) == ""]
    if missing and not authsuppressed and not testmode and not secrets_active(opts):
        err = ctx.make_error(
            "auth_required", sdkname + ": the API requires a credential: set the " +
            " and ".join(missing) + " option" + ("s" if 1 < len(missing) else "") +
            ", or, for a client that calls only endpoints needing no credential, "
            'pass "auth": None')
        clean_util(cleanctx, err)
        raise err

    if scheme is not None and not authsuppressed:
        if isinstance(opts.get("auth"), dict):
            opts["auth"]["scheme"] = scheme.get("name")
        if "hmac" == scheme.get("kind") and not testmode \
                and vs.getpath(opts, "feature.hmac.active") is not True:
            has = isinstance(cfgfeature, dict) and "hmac" in cfgfeature
            err = ctx.make_error(
                "hmac_inactive", sdkname + ": the auth scheme '" + str(scheme.get("name")) +
                "' signs every request, and the hmac feature that signs " +
                ("is not active: set feature.hmac.active, or" if has else "is not in this SDK:") +
                " choose another scheme with auth.scheme")
            clean_util(cleanctx, err)
            raise err

    # Restore system.fetch.
    if sys_fetch is not None:
        if isinstance(opts.get("system"), dict):
            opts["system"]["fetch"] = sys_fetch
        else:
            opts["system"] = {"fetch": sys_fetch}

    # Resolve the feature add-order: an explicit list order (above) wins, and
    # the names it leaves out follow it test-first, then sorted, so the outcome
    # is deterministic and `test` is the base transport of a map.
    fmap = opts.get("feature")
    names = sorted(n for n in fmap.keys() if n not in featureorder) \
        if isinstance(fmap, dict) else []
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

    opts["__derived__"] = {
        "featureorder": featureorder, "testmode": testmode,
        "scheme": None if scheme is None or authsuppressed else vs.clone(scheme),
    }

    # The registry stays MUTABLE, as features register what they resolve after
    # construction, and sits beside the options: callers read those back.
    ctx.cleancfg = cleancfg

    # Again over the merged result: the config's own defaults can carry one.
    _clean_add_options(cleanctx, {
        k: v for k, v in opts.items() if k not in ("clean", "__derived__")})

    return opts


# The caller's scheme, else the named server's, else the default server's
# where the caller gave no base, else the primary.
# The secrets feature supplies the credential at the transport, after the
# construction check and the auth step.
def secrets_active(options: Any) -> bool:
    return vs.getpath(options, "feature.secrets.active") is True


def _auth_scheme(ctx: ProjectNameContext, cleanctx: _CleanCtx, config: Any, given: dict[str, Any],
                 sdkname: str) -> dict[str, Any] | None:
    declared = config.get("schemes") if isinstance(config, dict) else None
    schemes: list[dict[str, Any]] = \
        [s for s in declared if isinstance(s, dict)] if isinstance(declared, list) else []
    if ("auth" in given and given["auth"] is None) or 0 == len(schemes):
        return None

    servers = config.get("servers")
    servers = [s for s in servers if isinstance(s, dict)] if isinstance(servers, list) else []
    if isinstance(given.get("server"), str):
        server = next((s for s in servers if given["server"] == s.get("name")), None)
    elif not isinstance(given.get("base"), str) or "" == given.get("base"):
        server = servers[0] if servers else None
    else:
        server = None
    asked = vs.getpath(given, "auth.scheme")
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
    cfgauth = vs.getpath(config, "options.auth")
    if "hmac" != found.get("kind") and where(found.get("auth")) != where(cfgauth):
        err = ctx.make_error(
            "scheme_placement", sdkname + ": the auth scheme '" + name +
            "' sends its credential in the " + where(found.get("auth")) +
            ", and this client places one in the " + where(cfgauth))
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
    top = _unused_optional(optspec, opts)
    named = _unused_optional(vs.getprop(optspec, "feature", None),
                             vs.getprop(opts, "feature", None))
    if not top and not named:
        return optspec
    key = (tuple(top), tuple(named))
    spec = _GIVEN_OPTSPEC.get(key)
    if spec is None:
        spec = vs.clone(optspec)
        for name in top:
            vs.delprop(spec, name)
        for name in named:
            vs.delprop(vs.getprop(spec, "feature"), name)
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
    top = {k: v for k, v in opts.items() if k not in ("feature", "entity")}
    if "test" in top:
        top["test"] = _plain(top["test"], None)
    clean_add_sensitive(cleanctx, top)
    feature = opts.get("feature")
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
