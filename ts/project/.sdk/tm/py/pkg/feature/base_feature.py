# ProjectName SDK base feature

from __future__ import annotations
import time

from projectname_sdk.core.control import signal_set


class ProjectNameBaseFeature:
    def __init__(self):
        self.version = "0.0.1"
        self.name = "base"
        self.active = True

    def get_version(self):
        return self.version

    def get_name(self):
        return self.name

    def get_active(self):
        return self.active

    def init(self, ctx, options):
        pass

    # Waits `ms` as `sleep` would, ending early once the call's signal is set;
    # True when it was.
    def _wait(self, ms, sleep=None, signal=None):
        if signal_set(signal):
            return True
        if ms is None or ms <= 0:
            return False
        if callable(sleep):
            sleep(ms)
        elif callable(getattr(signal, "wait", None)):
            signal.wait(ms / 1000.0)
        else:
            end = time.monotonic() + ms / 1000.0
            while not signal_set(signal) and time.monotonic() < end:
                time.sleep(min(0.01, max(0.0, end - time.monotonic())))
        return signal_set(signal)

    def _aborted(self, ctx):
        return ctx.make_error("request_aborted", "request aborted")

    def PostConstruct(self, ctx):
        pass

    def PostConstructEntity(self, ctx):
        pass

    def SetData(self, ctx):
        pass

    def GetData(self, ctx):
        pass

    def GetMatch(self, ctx):
        pass

    def SetMatch(self, ctx):
        pass

    def PrePoint(self, ctx):
        pass

    def PreSpec(self, ctx):
        pass

    def PreRequest(self, ctx):
        pass

    def PreResponse(self, ctx):
        pass

    def PreResult(self, ctx):
        pass

    def PreDone(self, ctx):
        pass

    def PreUnexpected(self, ctx):
        pass
