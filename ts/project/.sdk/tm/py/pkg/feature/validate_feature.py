# ProjectName SDK validate feature

from __future__ import annotations

from projectname_sdk.core.binary_source import is_bytes, is_source, read_once
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.schema import ENTITYSPEC
from projectname_sdk.utility.param import declared_args, handle_arg, param_value, through_handle
from projectname_sdk.utility.plain import json_number, plain, sent_form
from projectname_sdk.utility.transform_request import canonical_request
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs


# Built rather than written, so the backticks cannot be lost in an edit.
_OPEN = chr(96) + "$OPEN" + chr(96)


# Payload validation against the model's own field types. The python port of
# tm/ts/src/feature/validate/ValidateFeature.ts.
#
# The specs are NOT written here and not written in the model either: every
# entity field already carries a canonical type sentinel (`$STRING`,
# `$INTEGER`, a union for an OpenAPI multi-type). The generator maps them once
# (helpers/canonSpec) into the vocabulary struct.validate speaks and emits
# `ENTITYSPEC` into schema.py, so a field whose type changes in the API spec
# changes what this feature enforces with no edit anywhere.
#
# WHAT IS CHECKED
#   outbound (PreSpec)  the payload the caller asked to send, against
#                       `spec["op"][opname]` - the operation's request shape.
#   inbound  (PreDone)  each record the operation returned, against
#                       `spec["data"]` - the entity's own field types.
#
# WHAT IS NOT. The model carries no array element types, no nested object
# schemas, no enums, formats or bounds, so this checks the shape the model
# knows and nothing more.
class ProjectNameValidateFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "validate"
        self.active = True
        self.client = None
        self.options = {}
        self.spec = {}
        self.request = True
        self.response = False
        self.mode = "throw"

    def init(self, ctx, options):
        self.client = ctx.client
        self.options = options if isinstance(options, dict) else {}
        self.active = self.options.get("active") is True

        # DEFAULTS ARE APPLIED HERE, not by the option spec. The model's
        # `config.options` documents them and types them; it does not inject
        # them, because each feature entry in the spec is optional and struct
        # fills in nothing through an optional union.
        self.request = self.options.get("request") is not False
        self.response = self.options.get("response") is True

        # FAIL CLOSED. Only the exact string "report" selects report mode, so
        # a typo (`mode: "thow"`) still rejects rather than silently turning
        # enforcement off. The option spec rejects the typo outright; this is
        # what happens if it ever does not.
        self.mode = "report" if self.options.get("mode") == "report" else "throw"

        # `strict` is applied ONCE, here, by rebuilding the spec tree without
        # the `$OPEN` markers - rather than per call, which would clone a spec
        # for every request an SDK ever makes.
        self.spec = _close(ENTITYSPEC) if self.options.get("strict") is True else ENTITYSPEC

    # Outbound. make_spec short-circuits on a `ctx.out["spec"]` that is
    # already set, so assigning the error here rejects the operation before
    # the request is built - the same seam rbac uses one stage earlier.
    def PreSpec(self, ctx):
        # A link that the entity's record holds is used with no request of its own.
        if not self.active or not self.request or \
                (getattr(ctx, "transfer", None) or {}).get("held") is True:
            return

        opname = self._opname(ctx)
        opspec = self._op_spec(ctx, opname)

        if opspec is None:
            return

        payload = self._payload(ctx, opname, opspec)
        checked, prior = _lifted_content(ctx, opspec, payload)
        errs = self._check(ctx, payload, checked, "request", prior)
        if len(errs) == 0 or self.mode == "report":
            return

        err = ctx.make_error("validate_failed",
            "Invalid " + opname + ' request for entity "' + _entname(ctx) + '": ' +
            "; ".join(errs))
        ctx.out["spec"] = err
        return err

    # Inbound. PreDone rather than PreResult: the records are extracted from
    # the response body by make_result, which runs between the two, so at
    # PreResult there is nothing to check but the envelope.
    #
    # HOOK ORDER MATTERS HERE, and the default order is not the one you want.
    # PreDone hooks fire in feature ADD order, which defaults to `test` first
    # and then names sorted - and `validate` sorts last, after audit, cost,
    # debug, metrics and telemetry. Those observers therefore record the
    # operation as a success before this hook has looked at it. Activating
    # features as an ORDERED LIST fixes it.
    def PreDone(self, ctx):
        if not self.active or not self.response:
            return

        espec = self._entity_spec(ctx)
        if not isinstance(espec, dict):
            return

        dataspec = espec.get("data")
        if dataspec is None:
            return

        result = getattr(ctx, "result", None)
        resdata = getattr(result, "resdata", None) if result is not None else None
        if resdata is None:
            return

        # A list op returns many records and a load returns one; both are
        # checked against the same record spec, because they are the same
        # entity.
        records = resdata if isinstance(resdata, list) else [resdata]

        errs = []
        for record in records:
            if record is None:
                continue

            # A NON-OBJECT IS A FAILURE, not something to skip. A load that
            # answered `42` where the entity's spec wants a record must not
            # pass this feature silently - struct rejects it with the field it
            # could not find.
            errs.extend(self._check(ctx, _unwrap(record), dataspec, "response"))

        if len(errs) == 0 or self.mode == "report":
            return

        err = ctx.make_error("validate_failed",
            'Invalid response for entity "' + _entname(ctx) + '": ' + "; ".join(errs))

        # BOTH, and `ok` is the load-bearing half: done returns resdata
        # whenever result.ok is true and never looks at err, so setting the
        # error alone would hand the caller the very records that failed the
        # spec.
        result.ok = False
        result.err = err

        # AND THE DATA GOES. The load/update paths copy result.resdata into
        # the entity's own state on any non-None value, BEFORE done raises -
        # so rejecting the operation while leaving the records in place would
        # leave the caller holding an entity populated from a payload this
        # feature had just declared invalid.
        result.resdata = None

        return err

    # The payload an operation is about to send.
    #
    # TWO SLOTS, AND THE OP PICKS. A body op (create/update/patch) carries the
    # caller's argument in `reqdata` over the entity's `data`; a match op
    # (load/list/remove) carries it in `reqmatch` over `match`. That is what
    # the entity operations pass to make_context and what make_point reads -
    # so reading `reqdata` for every op would check a `load({id})` against the
    # entity's STALE stored match and reject it for the id the caller had just
    # supplied.
    def _payload(self, ctx, opname, opspec):
        body = opname in ("create", "update", "patch")

        base = getattr(ctx, "data", None) if body else getattr(ctx, "match", None)
        req = getattr(ctx, "reqdata", None) if body else getattr(ctx, "reqmatch", None)

        out = {}
        if isinstance(base, dict):
            out.update(base)
        if isinstance(req, dict):
            out.update(req)
        if through_handle(ctx):
            _handle_payload(ctx, opspec, out)

        # `$action` SELECTS A CUSTOM ENDPOINT; it is not a field of the
        # record. make_point reads it off this same argument and the request
        # transformer drops it before the body is built, so a spec built from
        # the API's own fields will never name it - and under `strict` every
        # custom-action call would be rejected for the one key that made it
        # reachable.
        out.pop("$action", None)
        # Nor is `$body`, the raw request body.
        out.pop("$body", None)

        if body:
            return canonical_request(getattr(ctx, "point", None), plain(out, json_number, True))
        return plain(out, sent_form)

    def _entity_spec(self, ctx):
        if not isinstance(self.spec, dict):
            return None
        return self.spec.get(_entname(ctx))

    # An operation's spec, and for a call that selects an action what that
    # action's own route takes laid over it.
    def _op_spec(self, ctx, opname):
        espec = self._entity_spec(ctx)
        plain = vs.getprop(vs.getprop(espec, "op"), opname)
        action = vs.getprop(vs.getprop(getattr(ctx, "point", None), "select"), "$action")
        own = vs.getprop(vs.getprop(vs.getprop(espec, "action"), opname), action)
        return plain if plain is None or own is None else {**plain, **own}

    def _opname(self, ctx):
        op = getattr(ctx, "op", None)
        name = getattr(op, "name", None) if op is not None else None
        return name if isinstance(name, str) else ""

    # One validate call. Errors are COLLECTED, never raised: struct raises on
    # the first failure unless given an `errs` list, and a caller fixing a
    # payload wants every problem with it, not the first one.
    def _check(self, ctx, data, spec, direction, prior=None):
        errs = []

        try:
            vs.validate(data, spec, {"errs": errs})
        except Exception as e:  # noqa: BLE001
            # A spec this port cannot run at all (rather than a payload that
            # fails it) must not take the operation down with it: report it
            # like any other failure and let `mode` decide.
            if len(errs) == 0:
                errs.append(str(e))

        errs = list(prior or []) + [str(e) for e in errs]

        if len(errs) > 0:
            on_invalid = self.options.get("onInvalid")
            if callable(on_invalid):
                try:
                    on_invalid(ctx.utility.clean(ctx, {
                        "entity": _entname(ctx),
                        "op": self._opname(ctx),
                        "direction": direction,
                        "errs": errs,
                        "data": data,
                    }))
                except Exception:  # noqa: BLE001
                    pass

        return errs


# A call through a handle takes its arguments from the entity's match, which may
# hold one under the name it is sent by. One the spec does not name is the
# slot's own: it is left out, for strict to find no unknown key.
def _handle_payload(ctx, spec, out):
    point = ctx.point
    for kind in ("query", "header", "cookie"):
        for arg in declared_args(point, kind):
            name = vs.getprop(arg, "name")
            val = handle_arg(ctx, point, kind, arg)
            if val is not None:
                out.pop(vs.getprop(arg, "orig"), None)
                out.pop(name, None)
                if name in spec:
                    out[name] = val
    for arg in declared_args(point, "params"):
        name = vs.getprop(arg, "name")
        val = param_value(ctx, point, name)
        if val is not None:
            out[name] = val


# A RESULT RECORD AS DATA.
#
# make_result turns every record of a LIST into an entity instance, so what
# reaches PreDone for a list is wrappers, not records - and a wrapper checked
# against a field spec fails on every required field while its actual data
# goes unchecked. A load returns the record itself, so this handles both.
def _unwrap(record):
    data_fn = getattr(record, "data_get", None)
    if callable(data_fn):
        try:
            data = data_fn()
        except Exception:  # noqa: BLE001
            return record
        if data is not None:
            return data
    return record


def _entname(ctx):
    entity = getattr(ctx, "entity", None)
    name = getattr(entity, "name", None) if entity is not None else None
    if isinstance(name, str) and name != "":
        return name

    op = getattr(ctx, "op", None)
    entname = getattr(op, "entity", None) if op is not None else None
    return entname if isinstance(entname, str) else ""


# The spec tree with every `$OPEN` marker removed, so an undeclared key is an
# error rather than a pass. Rebuilt rather than mutated: ENTITYSPEC is a
# module constant shared by every client in the process.
def _close(node):
    if isinstance(node, list):
        return [_close(n) for n in node]

    if isinstance(node, dict):
        return {k: _close(v) for k, v in node.items() if k != _OPEN}

    return node


# A binary field's value was lifted out of the data before this hook: it is
# checked as file content and described in the payload, never typed as text.
def _lifted_content(ctx, opspec, payload):
    names = sorted(name for name in (getattr(ctx, "sources", None) or {}) if name != "$body")
    if not names or not isinstance(opspec, dict):
        return opspec, []
    spec = dict(opspec)
    errs = []
    for name in names:
        value = ctx.sources[name]
        desc, ok = _describe(value)
        if not ok:
            errs.append("Expected field " + name + " to be file content (a binary source, bytes "
                        "or a string), but found " + type(value).__name__ + ".")
        spec[name] = chr(96) + "$ANY" + chr(96)
        payload[name] = desc
    return spec, errs


def _describe(value):
    if isinstance(value, list):
        items = []
        for item in value:
            if item is None:
                continue
            desc, ok = _describe(item)
            if not ok:
                return None, False
            items.append(desc)
        return items, True
    if is_source(value):
        return value.to_json(), True
    if is_bytes(value) or isinstance(value, str):
        return {"binary$": "bytes", "size": len(value)}, True
    if read_once(value):
        return {"binary$": "stream"}, True
    return None, False
