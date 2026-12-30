# ProjectName SDK retry feature

from __future__ import annotations
import calendar
import random
import re
import threading
import time

from projectname_sdk.core.binary_source import read_once
from projectname_sdk.core.control import signal_set
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.utility.option import feature_option
from projectname_sdk.utility.transfer import cancel_body


# The SDK's own refusals: another attempt would be refused the same way.
_REFUSED = ("binary_redirect_refused", "binary_source_refused", "binary_source_spent",
            "fetch_getonly_block", "fetch_invalid", "fetch_mode_block", "fetch_test_block",
            "fetch_tls", "hmac_body", "hmac_credential", "hmac_secret", "request_aborted",
            "request_body_encode")

_MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
           "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

_IMF_FIXDATE = re.compile(
    r"(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) "
    r"([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT")


# RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else None.
def retry_after_ms(value, now):
    s = value.strip(" \t")
    if re.fullmatch(r"[0-9]+", s):
        return int(s) * 1000
    m = _IMF_FIXDATE.fullmatch(s)
    if m is None or m.group(2) not in _MONTHS:
        return None
    day, year, hour, minute, sec = (int(m.group(i)) for i in (1, 3, 4, 5, 6))
    if day < 1 or day > 31 or hour > 23 or minute > 59 or sec > 60:
        return None
    month = _MONTHS.index(m.group(2)) + 1
    at = calendar.timegm((year, month, day, hour, minute, sec, 0, 0, 0)) * 1000
    return max(0, at - now)


# Automatic retry of transient failures with exponential backoff and
# jitter. Wraps the active transport so a single operation call may make
# several HTTP attempts. A failure is retryable when the transport returns
# an error (or raises), or responds with a status in `statuses`
# (default: 408, 425, 429, 500, 502, 503, 504). An HTTP 429/503 with a
# `Retry-After` header overrides the computed backoff.
class ProjectNameRetryFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "retry"
        self.active = True
        self.client = None
        self.options = {}
        self._lock = threading.Lock()

    def init(self, ctx, options):
        self.client = ctx.client
        self.options = options if isinstance(options, dict) else {}

        if self.options.get("active") is True:
            self.active = True
        else:
            self.active = False

        if not self.active:
            return

        utility = ctx.utility
        inner = utility.fetcher

        def retry_fetcher(fctx, fullurl, fetchdef):
            return self._with_retry(fctx, fullurl, fetchdef, inner)

        utility.fetcher = retry_fetcher

    def _with_retry(self, ctx, url, fetchdef, inner):
        opts = self.options
        retries = 2 if opts.get("retries") is None else int(opts.get("retries"))
        min_delay = 50 if opts.get("minDelay") is None else opts.get("minDelay")
        max_delay = 2000 if opts.get("maxDelay") is None else opts.get("maxDelay")
        factor = 2 if opts.get("factor") is None else opts.get("factor")

        attempt = 0
        streamed = read_once(fetchdef.get("body"))
        reopen = fetchdef.get("reopen")
        fdef = fetchdef

        while True:
            res = None
            err = None
            raised = None
            try:
                res, err = inner(ctx, url, fdef)
            except Exception as e:
                raised = e

            signal = fetchdef.get("signal") if isinstance(fetchdef, dict) else None
            cancelled = signal_set(signal)

            # A stream body is sent again only from a fresh one, on a method
            # that may be repeated; nothing buffers it to make it re-sendable.
            if (not cancelled and streamed and self._retryable(res, err, raised)
                    and attempt < retries):
                if not _repeatable(ctx, fetchdef):
                    if raised is not None:
                        raise raised
                    return res, err
                if not callable(reopen):
                    cancel_body(res)
                    return None, _spent(ctx, res, err, raised)

            if cancelled or not self._retryable(res, err, raised) or attempt >= retries:
                # Out of attempts: re-raise a raised error to preserve
                # pipeline semantics, otherwise return the last response.
                if raised is not None:
                    raise raised
                return res, err

            wait = self._backoff(res, attempt, min_delay, max_delay, factor)
            self._track(ctx, attempt + 1, res, err, raised, wait)
            cancel_body(res)
            if self._sleep(wait, fetchdef):
                return None, self._aborted(ctx)
            attempt += 1
            if streamed:
                fdef = dict(fetchdef, body=reopen())

    def _retryable(self, res, err, raised):
        failure = raised if raised is not None else err
        if failure is not None:
            return getattr(failure, "code", None) not in _REFUSED
        if res is None:
            return True
        status = res.get("status") if isinstance(res, dict) else None
        if not isinstance(status, (int, float)) or isinstance(status, bool):
            return False
        statuses = self.options.get("statuses")
        if statuses is None:
            statuses = [408, 425, 429, 500, 502, 503, 504]
        return int(status) in statuses

    def _backoff(self, res, attempt, min_delay, max_delay, factor):
        # A server-provided Retry-After wins over the computed backoff.
        ra = self._retry_after(res)
        if ra is not None:
            return min(max_delay, ra)
        base = min_delay * (factor ** attempt)
        jitter = 0 if self.options.get("jitter") is False else int(random.random() * min_delay)
        return min(max_delay, base + jitter)

    def _retry_after(self, res):
        if not isinstance(res, dict):
            return None
        headers = res.get("headers")
        if not isinstance(headers, dict):
            return None
        val = None
        for key in headers:
            if str(key).lower() == "retry-after":
                val = headers[key]
                break
        if val is None:
            return None
        return retry_after_ms(str(val), time.time() * 1000)

    def _sleep(self, ms, fetchdef=None):
        signal = fetchdef.get("signal") if isinstance(fetchdef, dict) else None
        return self._wait(ms, self.options.get("sleep"), signal)

    def _track(self, ctx, attempt, res, err, raised, wait):
        status = res.get("status") if isinstance(res, dict) else None
        error = None
        if raised is not None:
            error = ctx.utility.clean(ctx, str(raised))
        elif err is not None:
            error = ctx.utility.clean(ctx, str(err))

        client = self.client
        with self._lock:
            track = getattr(client, "_retry", None)
            if track is None:
                track = {"attempts": 0, "retries": []}
                client._retry = track
            track["attempts"] += 1
            retries = track["retries"]
            retries.append({
                "attempt": attempt,
                "status": status,
                "error": error,
                "wait": wait,
            })
            mx = 1000 if self.options.get("max") is None else self.options.get("max")
            while retries and mx < len(retries):
                retries.pop(0)


_REPEATABLE = ("GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE")


# A method whose request may be sent again with the same effect, or one the
# idempotency feature keyed.
def _repeatable(ctx, fetchdef):
    if str(fetchdef.get("method") or "GET").upper() in _REPEATABLE:
        return True
    name = feature_option(ctx, "idempotency", "header")
    name = name.lower() if isinstance(name, str) and name else "idempotency-key"
    headers = fetchdef.get("headers")
    return isinstance(headers, dict) and any(
        str(k).lower() == name and v not in (None, "") for k, v in headers.items())


# The first retryable failure of a stream that cannot be sent again; the
# failure is its cause.
def _spent(ctx, res, err, raised):
    failure = raised if raised is not None else err
    status = res.get("status") if isinstance(res, dict) else None
    why = str(failure) if failure is not None else "status " + str(status)
    spent = ctx.make_error("binary_source_spent", "The request failed (" + why + ") and is not "
                           "retried: its body is a stream, which cannot be sent again.")
    spent.__cause__ = failure if isinstance(failure, BaseException) else _FailedStatus(res, why)
    return spent


# A failure that was an answer, not an error: its status, as the cause.
class _FailedStatus(Exception):
    def __init__(self, res, why):
        super().__init__(why)
        self.status = res.get("status") if isinstance(res, dict) else None
