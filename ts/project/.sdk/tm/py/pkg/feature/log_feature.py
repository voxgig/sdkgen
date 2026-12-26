# ProjectName SDK log feature

from __future__ import annotations
import sys

from projectname_sdk.feature.base_feature import ProjectNameBaseFeature


LEVELS = ["trace", "debug", "info", "warn", "error", "fatal", "silent"]


class ProjectNameLogFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "log"
        self.active = True
        self.client = None
        self.options = None
        self.logger = None

    def init(self, ctx, options):
        self.client = ctx.client
        self.options = options

        if options.get("active") is True:
            self.active = True
        else:
            self.active = False

        if self.active:
            if isinstance(options.get("logger"), dict):
                self.logger = options["logger"]
            else:
                self.logger = stderr_logger(options.get("level"))

    def _loghook(self, hook, ctx, level="info"):
        if self.logger is None:
            return

        log_fn = self.logger.get(level)
        if not callable(log_fn):
            return

        opname = ""
        if ctx.op is not None:
            opname = ctx.op.name

        # A log line leaves the pipeline, so it is cleaned like any record.
        log_fn(ctx.utility.clean(ctx, "hook=" + hook + " op=" + opname))

    def PostConstruct(self, ctx):
        self._loghook("PostConstruct", ctx)

    def PostConstructEntity(self, ctx):
        self._loghook("PostConstructEntity", ctx)

    def SetData(self, ctx):
        self._loghook("SetData", ctx)

    def GetData(self, ctx):
        self._loghook("GetData", ctx)

    def SetMatch(self, ctx):
        self._loghook("SetMatch", ctx)

    def GetMatch(self, ctx):
        self._loghook("GetMatch", ctx)

    def PrePoint(self, ctx):
        self._loghook("PrePoint", ctx)

    def PreSpec(self, ctx):
        self._loghook("PreSpec", ctx)

    def PreRequest(self, ctx):
        self._loghook("PreRequest", ctx)

    def PreResponse(self, ctx):
        self._loghook("PreResponse", ctx)

    def PreResult(self, ctx):
        self._loghook("PreResult", ctx)


# A function for each level the built-in logger writes, and none for one below
# the level configured. An unknown name is read as info.
def stderr_logger(level):
    floor = LEVELS.index(level if level in LEVELS else "info")
    return {
        name: lambda msg, *a, tag=name.upper(): sys.stderr.write("[" + tag + "] " + msg + "\n")
        for name in LEVELS[floor:-1]
    }
