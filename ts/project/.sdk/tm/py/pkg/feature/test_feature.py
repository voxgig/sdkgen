# ProjectName SDK test feature

from __future__ import annotations
import re
import random

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.utility.param import param_value


# The `body.<key>` form of an op's response transform: the mock wraps its
# payload in <key> so the transform can unwrap it again.
ENVELOPE_RES_RE = re.compile(r"^`body\.(.+)`$")

# The key a list's response transform
# ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
ITEM_ENVELOPE_RE = re.compile(r"^`\.([^.`$]+)`$")


def item_envelope_key(restf):
    if not isinstance(restf, list) or 3 != len(restf) or \
            "`$EACH`" != restf[0] or "body" != restf[1]:
        return None
    merge = restf[2].get("`$MERGE`") if isinstance(restf[2], dict) else None
    m = ITEM_ENVELOPE_RE.match(merge) if isinstance(merge, str) else None
    return None if m is None else m.group(1)


# The entity's declared identity field (`entity.id.field`), where it names
# one other than the `id` every record already carries.
def _declared_id_field(config, entity_name):
    field = vs.getpath(config, ["entity", entity_name, "id", "field"])
    return field if isinstance(field, str) and field not in ("", "id") else None


def _seed_id(config, key, val, path):
    if len(path) == 2 and isinstance(val, dict) and key is not None:
        val["id"] = key
        id_field = _declared_id_field(config, path[0])
        if id_field is not None:
            val[id_field] = key
    return val


# The record the mock keeps: the request data without `$body`, which only the
# wire carries.
def _record(reqdata):
    if not isinstance(reqdata, dict):
        return reqdata
    return {k: v for k, v in reqdata.items() if k != "$body"}


class ProjectNameTestFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "test"
        self.active = True
        self.client = None
        self.options = None

    def init(self, ctx, options):
        self.client = ctx.client
        self.options = options

        entity = vs.getprop(options, "entity")
        if not isinstance(entity, dict):
            entity = {}

        self.client.mode = "test"

        # Ensure entity ids are correct.
        vs.walk(entity, lambda key, val, parent, path: _seed_id(ctx.config, key, val, path))

        test_self = self

        def test_fetcher(fctx, _fullurl, _fetchdef):
            # Shape the mock payload the way the real API would, so the op's
            # response transform recovers the entity from it. A point carrying
            # transform.res of `body.item` describes an API that answers
            # {"item": {...}}; handing back the bare entity means the transform
            # unwraps a property that is not there and the caller gets None.
            # The mock has to agree with the model, or it only ever simulates
            # APIs whose responses happen to be unwrapped. Mirrors the ts mock.
            def envelope(data):
                point = getattr(fctx, "point", None)
                if data is None or not isinstance(point, dict):
                    return data
                transform = point.get("transform")
                if not isinstance(transform, dict):
                    return data
                restf = transform.get("res")
                key = item_envelope_key(restf)
                if key is not None and isinstance(data, list):
                    return [{key: item} for item in data]
                if not isinstance(restf, str):
                    return data
                m = ENVELOPE_RES_RE.match(restf)
                if m is None:
                    return data
                # Multi-segment on purpose: GraphQL ops unwrap body.data.<field>
                # (and body.data.<field>.<entity> for mutations), not just one level.
                out = data
                for seg in reversed(m.group(1).split(".")):
                    out = {seg: out}
                return out

            def respond(status, data, extra=None):
                payload = envelope(data)
                out = {
                    "status": status,
                    "statusText": "OK",
                    "json": lambda: payload,
                    # Bytes, not text: the mock offers no text.
                    "body": b"not-used",
                }
                if isinstance(extra, dict):
                    for k, v in extra.items():
                        out[k] = v
                return out, None

            op = fctx.op
            entmap = vs.getprop(entity, op.entity)
            if not isinstance(entmap, dict):
                entmap = {}

            if op.name == "load":
                args = test_self.build_args(fctx, op, fctx.reqmatch)
                found = vs.select(entmap, args)
                ent = vs.getelem(found, 0)
                if ent is None:
                    return respond(404, None, {"statusText": "Not found"})
                vs.delprop(ent, "$KEY")
                out = vs.clone(ent)
                return respond(200, out)

            elif op.name == "list":
                args = test_self.build_args(fctx, op, fctx.reqmatch)
                found = vs.select(entmap, args)
                if found is None:
                    return respond(404, None, {"statusText": "Not found"})
                if isinstance(found, list):
                    for item in found:
                        vs.delprop(item, "$KEY")
                out = vs.clone(found)
                return respond(200, out)

            elif op.name == "update" or op.name == "patch":
                args = test_self.build_args(fctx, op, _record(fctx.reqdata))
                found = vs.select(entmap, args)
                ent = vs.getelem(found, 0)
                if ent is None:
                    # update miss: 404, never another record
                    return respond(404, None, {"statusText": "Not found"})
                if isinstance(ent, dict) and isinstance(fctx.reqdata, dict):
                    vs.merge([ent, _record(fctx.reqdata)])
                vs.delprop(ent, "$KEY")
                out = vs.clone(ent)
                return respond(200, out)

            elif op.name == "remove":
                args = test_self.build_args(fctx, op, fctx.reqmatch)
                found = vs.select(entmap, args)
                ent = vs.getelem(found, 0)
                # Remove only the first matched entity. If nothing matches,
                # succeed as a no-op rather than erroring.
                if isinstance(ent, dict):
                    eid = vs.getprop(ent, "id")
                    vs.delprop(entmap, eid)
                return respond(200, None)

            elif op.name == "create":
                test_self.build_args(fctx, op, fctx.reqdata)
                eid = param_value(fctx, fctx.point, "id")
                if eid is None:
                    eid = "%04x%04x%04x%04x" % (
                        random.randint(0, 0xFFFF), random.randint(0, 0xFFFF),
                        random.randint(0, 0xFFFF), random.randint(0, 0xFFFF))

                ent = vs.clone(_record(fctx.reqdata))
                if isinstance(ent, dict):
                    ent["id"] = eid
                    id_field = _declared_id_field(fctx.config, op.entity)
                    if id_field is not None and ent.get(id_field) is None:
                        ent[id_field] = eid
                    if isinstance(eid, str):
                        entmap[eid] = ent
                    vs.delprop(ent, "$KEY")
                    out = vs.clone(ent)
                    return respond(200, out)
                return respond(200, ent)

            return respond(404, None, {"statusText": "Unknown operation"})

        # Optional network behaviour simulation over the mock transport.
        # Enable per test via SDK.test({"net": {"latency": ..., ...}}). When
        # "net" is absent the mock behaves exactly as before (no wrapping),
        # so existing generated tests are unaffected.
        net = vs.getprop(options, "net")
        if isinstance(net, dict):
            ctx.utility.fetcher = self.make_netsim(net, test_fetcher)
        else:
            ctx.utility.fetcher = test_fetcher

    # Wrap a transport with simulated network conditions: latency (fixed or
    # {min,max}), a budget of first-N failures (failTimes -> failStatus),
    # first-N connection errors (errorTimes), or a hard offline outage.
    # Counter-driven, so simulations are deterministic across a test.
    def make_netsim(self, net, inner):
        self._netcalls = 0

        def pick_latency():
            latency = vs.getprop(net, "latency")
            if latency is None:
                return 0
            if isinstance(latency, (int, float)) and not isinstance(latency, bool):
                return 0 if latency < 0 else latency
            if not isinstance(latency, dict):
                return 0
            mn = int(vs.getprop(latency, "min") or 0)
            mx = vs.getprop(latency, "max")
            mx = mn if mx is None else int(mx)
            return mn if mx <= mn else mn + ((mx - mn) >> 1)

        def sleep(ms, fetchdef):
            signal = fetchdef.get("signal") if isinstance(fetchdef, dict) else None
            return self._wait(ms, vs.getprop(net, "sleep"), signal)

        def netsim_fetcher(fctx, url, fetchdef):
            self._netcalls += 1
            call = self._netcalls

            if vs.getprop(net, "offline") is True:
                if sleep(pick_latency(), fetchdef):
                    return None, self._aborted(fctx)
                return None, fctx.make_error("netsim_offline",
                    'Simulated network offline (URL was: "' + url + '")')

            if call <= int(vs.getprop(net, "errorTimes") or 0):
                if sleep(pick_latency(), fetchdef):
                    return None, self._aborted(fctx)
                return None, fctx.make_error("netsim_conn",
                    "Simulated connection error (call " + str(call) + ")")

            if call <= int(vs.getprop(net, "failTimes") or 0):
                if sleep(pick_latency(), fetchdef):
                    return None, self._aborted(fctx)
                status = vs.getprop(net, "failStatus")
                status = 503 if status is None else status
                return {
                    "status": status,
                    "statusText": "Simulated Failure",
                    "body": b"not-used",
                    "json": lambda: None,
                    "headers": {},
                }, None

            if sleep(pick_latency(), fetchdef):
                return None, self._aborted(fctx)
            return inner(fctx, url, fetchdef)

        return netsim_fetcher

    # The entity's own endpoint: a terminal `{param}` marks a record route,
    # and among equals the shallower path wins (the same rule as make_point).
    @staticmethod
    def pick_point(points):
        if not isinstance(points, list) or len(points) == 0:
            return None

        def terminal(p):
            parts = vs.getprop(p, "parts")
            return isinstance(parts, list) and len(parts) > 0 and \
                isinstance(parts[-1], str) and parts[-1].startswith("{")

        def depth(p):
            parts = vs.getprop(p, "parts")
            return len(parts) if isinstance(parts, list) else 0

        point = points[0]
        for cand in points[1:]:
            if terminal(cand) != terminal(point):
                if terminal(cand):
                    point = cand
            elif depth(cand) < depth(point):
                point = cand
        return point

    def build_args(self, ctx, op, args):
        opname = op.name

        points = vs.getpath(ctx.config, "entity." + ctx.entity.get_name() + ".op." + opname + ".points")
        point = self.pick_point(points)

        # Path AND query: a path-only read misses a query-addressed record
        # (e.g. GET /result?trace_id=), which has no path param at all.
        params_path = vs.getpath(point, "args.params")
        reqd_params = vs.select(params_path, {"reqd": True})
        query_path = vs.getpath(point, "args.query")
        reqd_query = vs.select(query_path, {"reqd": True})
        reqd = (vs.transform(reqd_params, ["`$EACH`", "", "`$KEY.name`"]) or []) + \
            (vs.transform(reqd_query, ["`$EACH`", "", "`$KEY.name`"]) or [])

        qand = []
        q = {"`$AND`": qand}

        ename = ctx.entity.get_name()
        idfrom = vs.getpath(ctx.config, "entity." + ename + ".id.from")
        if not isinstance(idfrom, dict):
            idfrom = {}

        names = list(vs.keysof(args) or []) if args is not None else []

        # With no id in the call, the entity's held id (or composite parts) stands in.
        if vs.getprop(args, "id") is None:
            parts = vs.getpath(ctx.config, "entity." + ename + ".id.parts")
            if not isinstance(parts, list):
                parts = [] if opname == "list" else ["id"]
            for part in parts:
                pname = str(part)
                if pname not in names and (_held(getattr(ctx, "match", None), pname) or
                                           _held(getattr(ctx, "data", None), pname)):
                    names.append(pname)

        for key in names:
            is_id = (key == "id")
            selected = vs.select(reqd, key)
            is_reqd = not vs.isempty(selected)

            if is_id or is_reqd:
                v = param_value(ctx, ctx.point, key)
                ka = None
                if op.alias is not None:
                    ka = vs.getprop(op.alias, key)

                qor = [{key: v}]
                if ka is not None and isinstance(ka, str):
                    qor.append({ka: v})

                # An alternative, never a replacement: a seed keeping the
                # parameter flat is still found.
                kf = idfrom.get(key)
                if isinstance(kf, str) and kf != key:
                    qor.append(_nest(kf, v))

                qand.append({"`$OR`": qor})

        q["`$AND`"] = qand

        if ctx.ctrl.explain is not None:
            ctx.ctrl.explain["test"] = {"query": q}

        return q


def _held(src, key):
    v = vs.getprop(src, key) if src is not None else None
    return v is not None and v != "__UNDEFINED__"


# The value under a dotted record path, as a nested dict.
def _nest(path, value):
    out = value
    for key in reversed(path.split(".")):
        out = {key: out}
    return out
