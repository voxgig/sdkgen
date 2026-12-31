# ProjectName SDK

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.utility_type import ProjectNameUtility
from projectname_sdk.core.spec import ProjectNameSpec
from projectname_sdk.core import helpers
from projectname_sdk.utility.option import (
    DERIVED, OPTION, allows, feature_option, feature_path, listed, option)
from projectname_sdk.utility.graphql import graphql_error_code
from projectname_sdk.utility.make_options import named_options
from projectname_sdk.utility.param import direct_params
from projectname_sdk.utility.plain import direct_args, json_number, plain
from projectname_sdk.utility.result_body import body_error, unreadable_body
from projectname_sdk.utility.transfer import cancel_body
from projectname_sdk.utility.media import has_body, header_value, is_binary_response, is_event_stream
from projectname_sdk.utility.origin import bare_guard
from projectname_sdk.utility.prepare_headers import direct_ctrl
from projectname_sdk.utility.ring import own_copy
from projectname_sdk.core.binary_source import BinarySource, ClientBinary, binary

# Load utility registration (populates Utility._registrar)
from projectname_sdk.utility import register

# Load features
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.features import _has_feature, _make_feature


class ProjectNameSDK:
    # The options hold the credential. A slot keeps the map the client reads
    # out of `vars(client)` and every attribute dump; the dict entry keeps the
    # instance open for everything else.
    __slots__ = ("_options", "__dict__")

    def __init__(self, options=None):
        self.mode = "live"
        # Builds the file sources a binary field or a raw body takes, per client:
        # the stream and path sources belong to the binary feature.
        self.binary = ClientBinary(self)
        self.features = []
        self._options = None

        utility = ProjectNameUtility()
        self._utility = utility

        from projectname_sdk.config import shared_config
        config = shared_config()

        self._rootctx = utility.make_context({
            "client": self,
            "utility": utility,
            "config": config,
            "options": options if options is not None else {},
            "shared": {},
        }, None)

        opts = utility.make_options(self._rootctx)
        self._options = opts

        rootctx = self._rootctx

        if feature_option(rootctx, "test", "active") is True:
            self.mode = "test"

        self._rootctx.options = vs.clone(opts)
        self._rootctx.fix_options()

        # Add features in the resolved order (make_options puts an explicit
        # list order first, else defaults to test-first). Ordering matters: the
        # `test` feature installs the base mock transport and the features
        # whose model declares `transport: 'wrap'` wrap whatever is
        # current, so `test` must be added before them to sit at the base.
        # Extension feature INSTANCES are held by the option table as the
        # caller gave them: make_options keeps them out of self.options, as
        # vs.clone flattens arbitrary objects.
        extend = option(rootctx, OPTION.get("extend"))
        if not isinstance(extend, list):
            extend = []
        def fname_of(f):
            return f.get("name") if isinstance(f, dict) else getattr(f, "name", None)

        placed = []
        featureorder = option(rootctx, DERIVED["featureorder"])
        for fname in featureorder if isinstance(featureorder, list) else []:
            if feature_option(rootctx, fname, "active") is True:
                # An active name with no generated feature class is
                # legal when an extend-supplied instance carries that
                # name (station's adopt path): the instance takes the
                # slot the order gives its name.
                carried = None if _has_feature(fname) else next(
                    (f for f in extend if fname == fname_of(f)), None)
                if carried is not None:
                    placed.append(carried)
                    utility.feature_add(self._rootctx, carried)
                    continue
                utility.feature_add(self._rootctx, _make_feature(fname))

        # An extend feature is active by its option, else by its own flag.
        def ext_active(f):
            name = fname_of(f)
            fa = None if name is None else feature_option(rootctx, name, "active")
            if fa is not None:
                return fa is True
            own = f.get("active") if isinstance(f, dict) else getattr(f, "active", None)
            return own is True

        for f in extend:
            if any(f is p for p in placed) or not ext_active(f):
                continue
            if isinstance(f, dict) or (hasattr(f, "get_name") and callable(f.get_name)):
                utility.feature_add(self._rootctx, f)

        # Base features init first, then the check of a bare request wraps their
        # transport, then signers, wherever they sit in the order, then the rest.
        def role(f):
            name = f.get("name") if isinstance(f, dict) else getattr(f, "name", None)
            return None if name is None else vs.getpath(config, ["feature", name, "transport"])
        rest = [f for f in self.features if "sign" != role(f)]
        roles = [role(f) for f in rest]
        at = len(roles) - roles[::-1].index("base") if "base" in roles else 0
        signers = [f for f in self.features if "sign" == role(f)]
        for f in rest[:at]:
            utility.feature_init(self._rootctx, f)
        utility.fetcher = bare_guard(utility.fetcher)
        for f in signers + rest[at:]:
            utility.feature_init(self._rootctx, f)

        utility.feature_hook(self._rootctx, "PostConstruct")

    @property
    def options(self):
        """A copy of the options as construction validated them, made on each
        read; the property takes no assignment. The client reads each one
        once, at construction, from a map of its own, so build another client
        for other options."""
        out = vs.clone(self._options)
        if isinstance(out, dict):
            return out
        return {}

    def __repr__(self):
        return "ProjectNameSDK(mode=" + repr(self.mode) + ")"

    def get_utility(self):
        return ProjectNameUtility.copy(self._utility)

    def get_root_ctx(self):
        return self._rootctx

    # #SecretsAccessor
    def prepare(self, fetchargs=None):
        utility = self._utility
        fetchargs = direct_args(fetchargs)

        ctx = utility.make_context({
            "opname": "prepare",
            "ctrl": direct_ctrl(fetchargs),
        }, self._rootctx)
        if isinstance(fetchargs, ValueError):
            raise ctx.make_error("request_args_invalid", str(fetchargs))
        ctx.out["direct"] = {"query": fetchargs["query"], "path": fetchargs["path"]}

        # #SecretsResolve

        path = fetchargs["path"]
        method = fetchargs["method"].upper()

        if not allows(option(ctx, DERIVED["allowmethod"]), method):
            raise ctx.make_error("spec_method_allow",
                'Method "' + method + '" not allowed by SDK option ' +
                OPTION["allow.method"]["path"] + ' value: "' +
                listed(option(ctx, OPTION["allow.method"])) + '"')

        params = direct_params(ctx, path, fetchargs["params"])
        query = dict(fetchargs["query"] or {})

        headers = utility.prepare_headers(ctx)

        base = option(ctx, OPTION["base"]) or ""
        if not isinstance(base, str):
            base = ""
        prefix = option(ctx, OPTION["path.prefix"]) or ""
        if not isinstance(prefix, str):
            prefix = ""
        suffix = option(ctx, OPTION["path.suffix"]) or ""
        if not isinstance(suffix, str):
            suffix = ""

        ctx.spec = ProjectNameSpec({
            "base": base,
            "prefix": prefix,
            "suffix": suffix,
            "path": path,
            "method": method,
            "params": params,
            "query": query,
            "headers": headers,
            "body": fetchargs.get("body"),
            "step": "start",
        })

        # A raw request has no point to declare its response type, so it asks
        # for the JSON it reads: an API that negotiates on Accept otherwise
        # answers in its own default format. A caller's own accept wins.
        if not any(str(k).lower() == "accept" for k in ctx.spec.headers):
            ctx.spec.headers["accept"] = "application/json"

        _, err = utility.prepare_auth(ctx)
        if err is not None:
            raise err

        fetchdef, err = utility.make_fetch_def(ctx)
        if err is not None:
            raise err

        return fetchdef

    # Raw endpoint access is operator-controllable, like every entity op.
    # Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
    # either one reaches the same endpoint.
    def direct(self, fetchargs=None):
        if not self._op_allowed("direct"):
            return self._op_denied("direct")

        return self._raw_request(fetchargs)

    # Is this raw-access op permitted by the SDK's allow.op option?
    def _op_allowed(self, op):
        return allows(option(self._rootctx, DERIVED["allowop"]), op)

    def _op_denied(self, op):
        allow_op = option(self._rootctx, OPTION["allow.op"])
        return {
            "ok": False,
            "err": Exception(
                "ProjectNameSDK: " + op + ": operation not allowed by"
                " SDK option " + OPTION["allow.op"]["path"] +
                ' value: "' + listed(allow_op) + '"'),
        }

    # Ungated request path shared by direct and graphql, each of which checks
    # its own allow.op token first. Private, rather than a flag on fetchargs:
    # a caller-supplied marker would let anyone opt straight back out of the
    # gate by passing it.
    def _raw_request(self, fetchargs=None):
        utility = self._utility

        try:
            fetchargs = direct_args(fetchargs)
            fetchdef = self.prepare(fetchargs)
        except Exception as err:
            # direct() is the raw-HTTP escape hatch: it never raises, it
            # returns a result object callers branch on via result["ok"].
            # That error never passes through make_error, so it is cleaned.
            return {"ok": False, "err": utility.clean(self._rootctx, err)}

        ctx = utility.make_context({
            "opname": "direct",
            "ctrl": direct_ctrl(fetchargs),
        }, self._rootctx)
        ctx.out["direct"] = {"query": fetchargs["query"], "path": fetchargs["path"]}

        url = fetchdef.get("url", "")
        fetched, fetch_err = utility.fetcher(ctx, url, fetchdef)

        if fetch_err is not None:
            cancel_body(fetched)
            return {"ok": False, "err": utility.clean(ctx, fetch_err)}

        if fetched is None:
            return {
                "ok": False,
                "err": ctx.make_error("direct_no_response", "response: undefined"),
            }

        if isinstance(fetched, dict):
            status = helpers.to_int(vs.getprop(fetched, "status"))
            headers = vs.getprop(fetched, "headers") or {}

            # No-body responses (204, 304) and explicit zero content-length
            # must skip JSON parsing — calling json() on an empty body raises.
            content_length = None
            if isinstance(headers, dict):
                content_length = headers.get("content-length")
            no_body = status in (204, 304) or str(content_length) == "0"
            events = is_event_stream(status, headers)

            json_data = None
            raised = None
            body_err = None
            jf = vs.getprop(fetched, "json")
            reads = not no_body and callable(jf) and has_body(fetched)
            if not no_body:
                if reads:
                    try:
                        json_data = jf()
                    except Exception as err:
                        raised = err
                body = vs.getprop(fetched, "body")
                if (raised is not None or vs.getprop(fetched, "unreadable") is True) and \
                        not (events and isinstance(body, str)):
                    sent = fetchdef.get("headers")
                    failed = None if 200 <= status < 300 else ctx.make_error(
                        "request_status",
                        "request: " + str(status) + ": " + str(vs.getprop(fetched, "statusText")))
                    if raised is None:
                        body_err = unreadable_body(ctx, status, headers, body, sent, failed)
                    else:
                        body_err = body_error(ctx, status, headers, sent, failed, raised)

            # An answer whose body direct() does not read is let go.
            if not reads:
                cancel_body(fetched)

            out = {
                "ok": body_err is None and status >= 200 and status < 300,
                "status": status,
                "headers": headers,
                "data": json_data,
            }
            # Bytes are not text: decoding them would invent characters.
            text = "" if no_body else vs.getprop(fetched, "body")
            if isinstance(text, str) and \
                    not is_binary_response(None, header_value(headers, "content-type")):
                out["text"] = text
                if events and json_data is None:
                    out["data"] = text
            if body_err is not None:
                body_err.status = status
                out["err"] = utility.clean(ctx, body_err)
            return out

        return {
            "ok": False,
            "err": ctx.make_error("direct_invalid", "invalid response type"),
        }

    # Raw GraphQL access: the pressure valve that makes the generated
    # surface's deliberate omissions (per-call selection sets, typed filter
    # builders, batching, subscriptions) livable — the whole schema stays
    # reachable.
    #
    # Thin wrapper over the same prepare/fetch path direct uses, with the one
    # thing raw direct cannot do for GraphQL: a GraphQL failure rides HTTP 200
    # as a top-level `errors` array, so status alone would report a failed
    # query as ok.
    #
    # NOTE: like direct, this bypasses the feature pipeline: no feature
    # hook runs on this path.
    def graphql(self, query, variables=None, ctrl=None):
        if not self._op_allowed("graphql"):
            return self._op_denied("graphql")

        res = self._raw_request({
            "method": "POST",
            "headers": {"content-type": "application/json"},
            "body": {"query": query, "variables": variables or {}},
            "ctrl": ctrl or {},
        })

        # Errors are read BEFORE any status check: a GraphQL parse or
        # validation failure comes back as HTTP 400 carrying the standard
        # { errors: [...] } body, and the raw path represents a non-2xx as
        # ok:False with no err — so returning early on status would discard
        # the server's own diagnostics, which are the only useful part of
        # that response.
        errors = vs.getpath(res, "data.errors")

        if isinstance(errors, list) and 0 < len(errors):
            msg = vs.getprop(errors[0], "message") or "graphql error"
            err = self._rootctx.make_error(graphql_error_code(errors[0]),
                                           "ProjectNameSDK: graphql: " + str(msg))
            err.status = res["status"]
            res["ok"] = False
            res["err"] = self._utility.clean(self._rootctx, err)
            res["graphql"] = errors

        return res

    # <[SLOT]>

    @classmethod
    def test(cls, testopts=None, sdkopts=None) -> "ProjectNameSDK":
        sdkopts = own_copy(named_options(sdkopts))

        if testopts is None:
            testopts = {}
        testopts = own_copy(plain(testopts, json_number))
        if not isinstance(testopts, dict):
            testopts = {}
        testopts["active"] = True

        # Each test option goes where the model puts it.
        vs.setpath(sdkopts, OPTION["feature"]["path"] + ".test", {})
        for key, val in testopts.items():
            vs.setpath(sdkopts, feature_path("test", key), val)

        sdk = cls(sdkopts)
        sdk.mode = "test"

        return sdk
