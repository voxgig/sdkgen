# ProjectName SDK rbac feature

from __future__ import annotations
import threading

from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.utility.op_key import op_action, op_keys, ops_held


# Client-side role/permission enforcement. Before an operation resolves its
# endpoint, the required permission for that entity+operation is checked
# against the permissions the client holds; a disallowed call is
# short-circuited with an `rbac_denied` error placed in ctx.out["point"]
# (the pipeline's make_point surfaces it) and never touches the network.
# Required permissions come from `rules` (keyed by `<entity>.<op>:<action>`,
# `<entity>.<op>`, `<op>` or `*`, most specific first); the default when no rule matches is controlled by `deny`
# (default: allow when unspecified). Held permissions are the `permissions`
# list (a `*` grants everything).
class ProjectNameRbacFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "rbac"
        self.active = True
        self.client = None
        self.options = {}
        self._lock = threading.Lock()
        self.granted = {}

    def init(self, ctx, options):
        self.client = ctx.client
        self.options = options if isinstance(options, dict) else {}

        if self.options.get("active") is True:
            self.active = True
        else:
            self.active = False

        self.granted = {}
        perms = self.options.get("permissions") or []
        for perm in perms:
            self.granted[perm] = True

    def PrePoint(self, ctx):
        if not self.active:
            return

        asked = self._required(ctx)
        # No rule: honour the default policy.
        if self.options.get("deny") is True and None in asked:
            return self._reject(ctx, "<default-deny>")
        required = [permission for permission in asked if permission is not None]
        if not required:
            return

        missing = None if self.granted.get("*") is True else \
            next((permission for permission in required if self.granted.get(permission) is not True), None)
        if missing is None:
            self._track(ctx, required[0], True)
            return

        return self._reject(ctx, missing)

    # What the rules ask of each operation, None for one that has no rule.
    def _required(self, ctx):
        rules = self.options.get("rules") or {}

        return [next((rules[key] for key in op_keys(ctx, held) if rules.get(key) is not None), None)
                for held in ops_held(ctx)]

    def _reject(self, ctx, required):
        self._track(ctx, required, False)
        err = ctx.make_error("rbac_denied",
            'Permission "' + required + '" required for operation "' +
            self._opname(ctx) + '"')
        # Short-circuit endpoint resolution; the pipeline surfaces this error.
        ctx.out["point"] = err
        return err

    def _track(self, ctx, required, allowed):
        last = {
            "required": required,
            "allowed": allowed,
            "op": ctx.op.name if ctx.op is not None else None,
        }
        action = op_action(ctx)
        if action is not None:
            last["action"] = action
        cleaned = ctx.utility.clean(ctx, last)

        client = self.client
        with self._lock:
            track = getattr(client, "_rbac", None)
            if track is None:
                track = {"allowed": 0, "denied": 0, "last": None}
                client._rbac = track
            track["allowed" if allowed else "denied"] += 1
            track["last"] = cleaned

    def _opname(self, ctx):
        name = "?"
        if ctx.op is not None and isinstance(ctx.op.name, str) and ctx.op.name != "":
            name = ctx.op.name
        action = op_action(ctx)
        return name if action is None else name + ":" + action
