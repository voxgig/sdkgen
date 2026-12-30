
import {
  Content,
  File,
  Folder,
  cmp,
  fact,
} from '@voxgig/sdkgen'


import {
  KIT,
} from '@voxgig/apidef'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(render({
        pkg: model.const.Name.toLowerCase() + '_sdk',
        Name: model.const.Name,
        active: !authFact.suppressed,
        wheres,
        basic,
      }))
    })
  })
})


type AuthSpec = {
  pkg: string
  Name: string
  active: boolean
  wheres: string[]
  basic: boolean
}


function render(spec: AuthSpec): string {
  const head = `# ${spec.Name} SDK utility: prepare_auth

from __future__ import annotations
from typing import TYPE_CHECKING, Any
`

  // NO AUTH AT ALL - the auth fact says it is suppressed. The SDK gets a prepare_auth that is
  // honest about it rather than one that pops a header nobody set;
  // voxgig_struct is not imported, because nothing here reads an option.
  if (!spec.active) {
    return head + typed(spec) + `

# This SDK is configured with authentication off, so there is no credential
# to place. The function stays in the pipeline because make_spec calls it
# unconditionally.
def prepare_auth_util(ctx: ${spec.Name}Context) -> tuple[${spec.Name}Spec | None, Any]:
    spec = ctx.spec
    if spec is None:
        return None, ctx.make_error("auth_no_spec",
            "Expected context spec property to be defined.")

    return spec, None
`
  }

  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  return head + (spec.basic ? `import base64
` : '') + `from ${spec.pkg}.utility.voxgig_struct import voxgig_struct as vs
from ${spec.pkg}.utility.option import (
    OPTION, declared_set, feature_option, held_option, option, option_at, secrets_active, slot_id)
from ${spec.pkg}.utility.prepare_headers import (
    drop_caller, drop_headers, own_names, register_caller, scheme_names, sent_names` + (cookie ? `,
    sent_cookies, set_cookies` : '') + `)
` + typed(spec) + `

def _placement(ctx: ${spec.Name}Context, scheme: Any, lone: bool) -> dict[str, str]:
    """Where a scheme sends its credential, and under what name. A set of one
    scheme takes the client's auth.name and auth.prefix options, beneath which
    make_options sets the scheme's own."""
    auth = scheme.get("auth") if isinstance(scheme, dict) else None
    auth = auth if isinstance(auth, dict) else {}
    where = str(auth.get("in")) if auth.get("in") is not None else "header"

    def fold(name: str) -> str:
        return name.lower() if "header" == where else name

    declared = str(auth.get("name") if auth.get("name") is not None else "")
    asked = option(ctx, OPTION["auth.name"]) if lone else None
    prefix = option(ctx, OPTION["auth.prefix"]) if lone else auth.get("prefix")
    return {
        "where": where,
        "name": fold(asked if isinstance(asked, str) and "" != asked else declared),
        "prefix": prefix if isinstance(prefix, str) else "",
    }


def _place(ctx: ${spec.Name}Context, where: str, name: str, value: Any) -> None:
    """Sets the credential under a name."""
    spec: Any = ctx.spec
` + (query ? `
    if "query" == where:
        spec.query[name] = value
        return
` : '') + (cookie ? `
    # A cookie has no header of its own: its pair sits in the cookie header.
    if "cookie" == where:
        set_cookies(spec.headers, sent_cookies(spec.headers, [name]) + [name + "=" + str(value)])
        return
` : '') + `
    drop_headers(spec.headers, [name.lower()])
    spec.headers[name] = value


def _credential(ctx: ${spec.Name}Context, scheme: Any) -> Any:
    """What a scheme sends: the secrets feature's value for its record, else the option's."""
` + (spec.basic ? `    # HTTP Basic joins the user and the password, base64-encoded. The password
    # may be empty (RFC 7617): Lob, for one, documents the key as the user with
    # a blank password (\`curl -u key:\`).
    if "basic" == vs.getprop(scheme, "kind"):
        slot = vs.getprop(scheme, "slot")
        user = held_option(ctx, vs.getprop(slot, "user"))
        if user is None or "" == user:
            return None
        secret = held_option(ctx, vs.getprop(slot, "pass"))
        b64 = base64.b64encode(
            (str(user) + ":" + ("" if secret is None else str(secret))).encode("utf-8")
        ).decode("ascii")
        # The joined, encoded pair is a wire form neither credential's own
        # registration covers.
        ctx.utility.clean_add(ctx, b64)
        return b64
` : '') + `    return held_option(ctx, slot_id(scheme))


def _credential_mark(ctx: ${spec.Name}Context, authset: Any, lacking: list[Any], carried: list[str],
                     feature: str | None = None) -> None:
    """Whether the set's credential went onto this request, kept on the call's
    context for the error a 401 or 403 becomes, with the feature it needed and
    lacked. A scheme this step did not place counts as sent where what the
    caller set carries it, and with every one so carried there is no mark. None
    where the secrets or station feature places the credential, later and
    perhaps on another thread."""
    if not isinstance(getattr(ctx, "out", None), dict) or secrets_active(ctx):
        return
    schemes = vs.getprop(authset, "scheme")
    lone = 1 == (len(schemes) if isinstance(schemes, list) else 0)
    missing = [scheme for scheme in lacking if not any(
        name in carried for name in scheme_names(ctx, [scheme], lone))]
    if 0 == len(missing):
        if 0 == len(lacking):
            ctx.out["credential"] = {"sent": True}
        return

    def path(id: Any) -> Any:
        entry = OPTION.get(id) if isinstance(id, str) else None
        return entry["path"] if entry is not None else id

    ids = vs.getprop(authset, "option")
    needs = [path(id) for id in ids] if isinstance(ids, list) else []
    theirs = [path(id) for scheme in missing
              for id in (vs.getprop(scheme, "slot") or {}).values()]
    mark: dict[str, Any] = {
        "sent": False, "off": option(ctx, OPTION["auth.active"]) is False, "needs": needs,
        "unset": [need for need in needs if need in theirs and
                  (not isinstance(option_at(ctx, need), str) or "" == option_at(ctx, need))],
    }
    if feature is not None:
        mark["feature"] = feature
    ctx.out["credential"] = mark


def prepare_auth_util(ctx: ${spec.Name}Context) -> tuple[${spec.Name}Spec | None, Any]:
    spec = ctx.spec
    if spec is None:
        return None, ctx.make_error("auth_no_spec",
            "Expected context spec property to be defined.")

    authset = declared_set(ctx)
    schemes = vs.getprop(authset, "scheme")
    schemes = schemes if isinstance(schemes, list) else []
    lone = 1 == len(schemes)
    off = option(ctx, OPTION["auth.active"]) is False
    own = own_names(ctx)

    def own_carries(scheme: Any) -> bool:
        """What a call passes itself under the scheme's name is its credential."""
        return any(name in own for name in scheme_names(ctx, [scheme], lone))

    # A client with auth switched off sends no credential, and is marked
    # before its set is read.
    marked = off
    signed = False
    sends: list[tuple[dict[str, str], Any]] = []
    lacking = [scheme for scheme in schemes if not own_carries(scheme)] if off else []
    feature: str | None = None
    for scheme in [] if off else schemes:
        # The hmac feature writes the signature on each attempt, after this step.
        if "hmac" == vs.getprop(scheme, "kind") and feature_option(ctx, "hmac", "active") is True:
            signed = True
            continue

        marked = True
        if own_carries(scheme):
            continue

        if "hmac" == vs.getprop(scheme, "kind"):
            lacking.append(scheme)
            feature = feature or "hmac"
            continue

        at = _placement(ctx, scheme, lone)
        cred = _credential(ctx, scheme)
        if cred is None or "" == cred:
            lacking.append(scheme)
            # A token is refreshed by the secrets feature where the caller holds none.
            if feature is None and "secrets" == vs.getprop(scheme, "feature"):
                feature = "secrets"
        else:
            # A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
            # only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
            sends.append((at, at["prefix"] + " " + str(cred)
                          if "header" == at["where"] and "" != at["prefix"] else cred))

    if signed or sends:
        for name in drop_caller(ctx, spec.headers, own, lacking):
            spec.query.pop(name, None)
    # What the caller set carries, read before the credentials go in.
    register_caller(ctx)
    carried = sent_names(ctx)
    for at, value in sends:
        _place(ctx, at["where"], at["name"], value)

    if marked:
        _credential_mark(ctx, authset, lacking, carried, feature)
    return spec, None
`
}


function typed(spec: AuthSpec): string {
  return `
if TYPE_CHECKING:
    from ${spec.pkg}.core.context import ${spec.Name}Context
    from ${spec.pkg}.core.spec import ${spec.Name}Spec
`
}


export {
  PrepareAuth
}
