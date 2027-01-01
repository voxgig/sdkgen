# ProjectName SDK context

from __future__ import annotations
import random
from typing import Any, overload

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.control import HEARD, ProjectNameControl
from projectname_sdk.core.operation import ProjectNameOperation
from projectname_sdk.core.spec import ProjectNameSpec
from projectname_sdk.core.result import ProjectNameResult
from projectname_sdk.core.response import ProjectNameResponse
from projectname_sdk.core.error import ProjectNameError
from projectname_sdk.core.helpers import get_ctx_prop, to_map
from projectname_sdk.utility.plain import header_map, plain, record


class _OpMap:
    # An operation's map, made when first read: an entity's context, made
    # for every listed record, reads none of them.
    def __set_name__(self, owner: type, name: str) -> None:
        self.held = "_" + name

    @overload
    def __get__(self, ctx: None, owner: type | None = None) -> _OpMap: ...

    @overload
    def __get__(self, ctx: object, owner: type | None = None) -> dict[str, Any]: ...

    def __get__(self, ctx: object | None, owner: type | None = None) -> _OpMap | dict[str, Any]:
        if ctx is None:
            return self
        val: dict[str, Any] | None = getattr(ctx, self.held)
        if val is None:
            val = {}
            setattr(ctx, self.held, val)
        return val

    def __set__(self, ctx: object, val: dict[str, Any] | None) -> None:
        setattr(ctx, self.held, val)


class ProjectNameContext:
    out = _OpMap()
    data = _OpMap()
    reqdata = _OpMap()
    match = _OpMap()
    reqmatch = _OpMap()

    id: str
    unexpected_fired: bool
    client: Any
    utility: Any
    ctrl: ProjectNameControl
    meta: dict[str, Any]
    config: dict[str, Any] | None
    entopts: dict[str, Any] | None
    optable: list[Any] | None
    cleancfg: dict[str, Any] | None
    entity: Any
    shared: dict[str, Any] | None
    opmap: dict[str, ProjectNameOperation]
    sources: dict[str, Any] | None
    point: dict[str, Any] | None
    spec: ProjectNameSpec | None
    result: ProjectNameResult | None
    response: ProjectNameResponse | None
    op: ProjectNameOperation

    _options: dict[str, Any] | None = None
    _fixed: bool = False

    @property
    def options(self) -> dict[str, Any] | None:
        """A built client's root context holds a copy of its options and takes
        no other map. The client reads its option table, so a write into this
        one changes no request."""
        return self._options

    @options.setter
    def options(self, value: dict[str, Any] | None) -> None:
        if self._fixed:
            raise AttributeError("the client's options are fixed at construction: "
                                 "build another client for other options")
        self._options = value

    def fix_options(self) -> None:
        self._fixed = True

    def __init__(self, ctxmap: dict[str, Any] | None = None,
                 basectx: ProjectNameContext | None = None) -> None:
        self.id = "C" + str(random.randint(10000000, 99999999))
        self.out = None
        # Set by make_error as it fires PreUnexpected, which fires once per
        # operation.
        self.unexpected_fired = False

        if ctxmap is None:
            ctxmap = {}

        # Client
        c = get_ctx_prop(ctxmap, "client")
        if c is not None:
            self.client = c
        elif basectx is not None:
            self.client = basectx.client
        else:
            self.client = None

        # Utility
        u = get_ctx_prop(ctxmap, "utility")
        if u is not None:
            self.utility = u
        elif basectx is not None:
            self.utility = basectx.utility
        else:
            self.utility = None

        # Ctrl
        self.ctrl = ProjectNameControl()
        ctrl_raw = get_ctx_prop(ctxmap, "ctrl")
        if isinstance(ctrl_raw, dict):
            if ctrl_raw.get("throw_err") is not None:
                self.ctrl.throw_err = ctrl_raw["throw_err"]
            elif isinstance(ctrl_raw.get("throw"), bool):
                self.ctrl.throw_err = ctrl_raw["throw"]
            if isinstance(ctrl_raw.get("explain"), dict):
                self.ctrl.explain = ctrl_raw["explain"]
            if ctrl_raw.get("actor") is not None:
                self.ctrl.actor = ctrl_raw["actor"]
            if isinstance(ctrl_raw.get("accept"), str):
                self.ctrl.accept = ctrl_raw["accept"]
            self.ctrl.headers = header_map(ctrl_raw.get("headers"))
            if isinstance(ctrl_raw.get("paging"), dict):
                self.ctrl.paging = ctrl_raw["paging"]
            if isinstance(ctrl_raw.get("transfer"), dict):
                self.ctrl.transfer = ctrl_raw["transfer"]
            if callable(ctrl_raw.get("progress")):
                self.ctrl.progress = ctrl_raw["progress"]
            if ctrl_raw.get("signal") is not None:
                self.ctrl.signal = ctrl_raw["signal"]
            self.ctrl._heard = ctrl_raw.get(HEARD)
        elif (basectx is not None and basectx.ctrl is not None
              and get_ctx_prop(ctxmap, "opname") is None):
            self.ctrl = basectx.ctrl

        # Meta
        self.meta = {}
        m = get_ctx_prop(ctxmap, "meta")
        if isinstance(m, dict):
            self.meta = m
        elif basectx is not None and basectx.meta is not None:
            self.meta = basectx.meta

        # Config
        cfg = get_ctx_prop(ctxmap, "config")
        if isinstance(cfg, dict):
            self.config = cfg
        elif basectx is not None:
            self.config = basectx.config
        else:
            self.config = None

        # Entopts
        eo = get_ctx_prop(ctxmap, "entopts")
        if isinstance(eo, dict):
            self.entopts = eo
        elif basectx is not None:
            self.entopts = basectx.entopts
        else:
            self.entopts = None

        # Options
        o = get_ctx_prop(ctxmap, "options")
        if isinstance(o, dict):
            self.options = o
        elif basectx is not None:
            self.options = basectx.options
        else:
            self.options = None

        # The option table make_options builds; read it through utility/option.
        ot = get_ctx_prop(ctxmap, "optable")
        self.optable = ot if ot is not None else getattr(basectx, "optable", None)

        # The clean registry, beside the options rather than in them.
        cc = get_ctx_prop(ctxmap, "cleancfg")
        self.cleancfg = cc if cc is not None else getattr(basectx, "cleancfg", None)

        # Entity
        e = get_ctx_prop(ctxmap, "entity")
        if e is not None:
            self.entity = e
        elif basectx is not None:
            self.entity = basectx.entity
        else:
            self.entity = None

        # Shared
        s = get_ctx_prop(ctxmap, "shared")
        if isinstance(s, dict):
            self.shared = s
        elif basectx is not None:
            self.shared = basectx.shared
        else:
            self.shared = None

        # Opmap
        om = get_ctx_prop(ctxmap, "opmap")
        if isinstance(om, dict):
            self.opmap = om
        elif basectx is not None and basectx.opmap is not None:
            self.opmap = basectx.opmap
        else:
            self.opmap = {}

        # Data
        self.data = to_map(get_ctx_prop(ctxmap, "data")) or None
        self.reqdata = record(get_ctx_prop(ctxmap, "reqdata")) or None
        self.match = to_map(get_ctx_prop(ctxmap, "match")) or None
        self.reqmatch = plain(record(get_ctx_prop(ctxmap, "reqmatch"))) or None

        # The values of the point's binary fields, lifted out of reqdata;
        # None until the lift has run.
        self.sources = None

        # A binary handle's transfer: the control's own record, counted in place.
        self.transfer = getattr(self.ctrl, "transfer", None)

        # Point
        pt = get_ctx_prop(ctxmap, "point")
        if isinstance(pt, dict):
            self.point = pt
        elif basectx is not None:
            self.point = basectx.point
        else:
            self.point = None

        # Spec
        sp = get_ctx_prop(ctxmap, "spec")
        if isinstance(sp, ProjectNameSpec):
            self.spec = sp
        elif basectx is not None:
            self.spec = basectx.spec
        else:
            self.spec = None

        # Result
        r = get_ctx_prop(ctxmap, "result")
        if isinstance(r, ProjectNameResult):
            self.result = r
        elif basectx is not None:
            self.result = basectx.result
        else:
            self.result = None

        # Response
        rp = get_ctx_prop(ctxmap, "response")
        if isinstance(rp, ProjectNameResponse):
            self.response = rp
        elif basectx is not None:
            self.response = basectx.response
        else:
            self.response = None

        # Resolve operation
        opname = get_ctx_prop(ctxmap, "opname") or ""
        self.op = self.resolve_op(opname)

    def resolve_op(self, opname: str) -> ProjectNameOperation:
        # Cache key is `<entity>:<opname>` so two entities with the same op
        # (e.g. both have a "list") get distinct cached Operations. Keying
        # on opname alone caused the first-resolved entity's points to be
        # served to every subsequent entity's call.
        entname = "_"
        if self.entity is not None and hasattr(self.entity, "get_name") and callable(self.entity.get_name):
            entname = self.entity.get_name()
        cache_key = entname + ":" + opname

        if cache_key in self.opmap:
            return self.opmap[cache_key]

        if opname == "":
            return ProjectNameOperation({})

        opcfg = vs.getpath(self.config, "entity." + entname + ".op." + opname)

        inpt = "match"
        if opname == "update" or opname == "create" or opname == "patch":
            inpt = "data"

        points = []
        if isinstance(opcfg, dict):
            t = vs.getprop(opcfg, "points")
            if isinstance(t, list):
                points = t

        op = ProjectNameOperation({
            "entity": entname,
            "name": opname,
            "input": inpt,
            "points": points,
        })

        # Every request racing to build this Operation gets the one stored first.
        return self.opmap.setdefault(cache_key, op)

    def make_error(self, code: str, msg: str) -> ProjectNameError:
        return ProjectNameError(code, msg, self)

    # The serialised context leaves the pipeline (a logger, an error dump),
    # so it is cleaned; the live fields stay raw for the pipeline's own use.
    def to_json(self) -> Any:
        record = {
            "id": self.id,
            "op": self.op,
            "spec": self.spec,
            "result": self.result,
            "response": self.response,
            "meta": self.meta,
        }
        clean = getattr(self.utility, "clean", None) if self.utility is not None else None
        return clean(self, record) if callable(clean) else record

    def __repr__(self) -> str:
        return self.__class__.__name__ + "(" + repr(self.to_json()) + ")"
