# ProjectName SDK binary feature: the resume plugin, a save() that survives
# a broken body, and the token that resumes a kept partial in another call.
# The feature hands it what it needs of its own module as plain functions.

from __future__ import annotations
import base64
import copy
import re
from urllib.parse import urlsplit

from projectname_sdk.core.control import signal_set
from projectname_sdk.core.response import ProjectNameResponse
from projectname_sdk.utility.option import feature_path
from projectname_sdk.utility.transfer import (
    MAX_SAFE_INTEGER, answered_file, body_failure, cancel_body, capability_forms, content_coding,
    content_range, numeric_option, same_match, transfer_origin)


ATTEMPTS = 5

# Failures another attempt cannot mend.
FINAL = ("binary_truncated", "binary_too_large", "binary_digest_mismatch",
         "binary_type_unexpected", "binary_changed", "binary_range_ignored", "binary_resume_invalid",
         "binary_path_refused", "binary_exists", "request_aborted", "request_status",
         "binary_link_refused", "binary_link_missing", "binary_link_expired", "binary_link_failed")

_SHA256 = re.compile(r"[A-Za-z0-9+/]{43}=")


# Only a strong validator names one version of a file.
def _strong(etag):
    return isinstance(etag, str) and re.fullmatch(r'"[^"]*"', etag.strip()) is not None


def _whole(n):
    return isinstance(n, int) and not isinstance(n, bool) and 0 <= n <= MAX_SAFE_INTEGER


# A partial answer that continues a partial file: the same strong
# validator, from the offset, to the end of the file. The file's length, or
# None where it does not continue; one not yet known is the answer's.
def _continues(env, res, offset, total, etag):
    headers = getattr(res, "headers", None)
    rng = content_range(env["header_value"](headers, "content-range"))
    if 206 != getattr(res, "status", None) or not _strong(etag) or \
            env["header_value"](headers, "etag").strip() != etag or \
            rng is None or rng["first"] != offset:
        return None
    end = total if total is not None else \
        rng["total"] if rng["total"] is not None else rng["last"] + 1
    return end if (total is None or rng["total"] == total) and rng["last"] == end - 1 else None


def _invalid(ctx, why):
    return ctx.make_error("binary_resume_invalid", "The resume token does not fit this download: " +
                          why + ".")


# A link signed anew names its file by another query. The token an error
# carries holds the masked text of its URL.
def _same_link(ctx, held, url):
    if held is None or url is None:
        return held is None and url is None
    if held in (url, ctx.utility.clean(ctx, url)):
        return True
    try:
        a, b = urlsplit(held), urlsplit(url)
        return transfer_origin(a) == transfer_origin(b) and a.path == b.path
    except (AttributeError, TypeError, ValueError):
        return False


def _b64(hasher):
    return base64.b64encode(hasher.digest()).decode("ascii")


class _ResumePlugin:
    name = "resume"

    # A token the caller kept, checked against the call that would use it.
    def check(self, ctx, token, call):
        if not isinstance(token, dict) or "resume" != token.get("binary$"):
            raise _invalid(ctx, "it is not a resume token")
        if token.get("entity") != call["entity"] or token.get("slot") != call["slot"]:
            raise _invalid(ctx, "it is for another entity or slot")
        if not same_match(ctx, token.get("match"), call["match"]):
            raise _invalid(ctx, "it is for another record")
        if not _same_link(ctx, token.get("url"), call.get("url")):
            raise _invalid(ctx, "it is for a file at another link")
        if not _strong(token.get("etag")):
            raise _invalid(ctx, "it holds no strong validator")
        offset, size = token.get("offset"), token.get("size")
        if not _whole(offset) or not _whole(size) or offset < 1 or size <= offset:
            raise _invalid(ctx, "its offset is not within its size")
        if not isinstance(token.get("sha256"), str) or _SHA256.fullmatch(token["sha256"]) is None:
            raise _invalid(ctx, "it does not bind its partial file's content")
        return {
            "binary$": "resume", "entity": token["entity"],
            "match": copy.deepcopy(token.get("match") or {}), "slot": token["slot"],
            "part": str(token.get("part")), "offset": offset, "size": size,
            "etag": token["etag"], "sha256": token["sha256"],
        }

    # A download into a file that survives a broken body: asked again from
    # the verified offset with If-Range, appended where the answer is the
    # same version, restarted from zero where it is not, and never a file
    # that joins one version to another. Runs in the receive step, so the
    # operation is still one.
    def receive(self, feature, env, ctx, response, transfer, expect, out):
        _Receive(feature, env, ctx, response, transfer, expect, out).run()


class _Receive:
    def __init__(self, feature, env, ctx, response, transfer, expect, out):
        self.feature = feature
        self.env = env
        self.ctx = ctx
        self.transfer = transfer
        self.owner = transfer.get("owner") or ctx.entity
        self.expect = expect
        self.out = out
        self.opts = feature._options
        self.res = response
        self.etag = env["header_value"](response.headers, "etag").strip()
        self.total = expect["length"]
        self.digest = expect["digest"]
        self.offset = 0
        # A continuation's own digest: of its part, never of the file.
        self.part = None
        self.hash = None
        self.shorts = []
        self.gone = []

    def _hasher(self, digest):
        plugin = self.feature._plugins.get("digest")
        return None if digest is None or plugin is None else plugin.hasher(digest["algorithm"])

    def _signalled(self):
        return signal_set(getattr(getattr(self.ctx, "ctrl", None), "signal", None))

    # An answer is let go once, whoever asks for it first.
    def let_go(self, answer):
        if not any(answer is g for g in self.gone):
            self.gone.append(answer)
            self.env["cancel_body"](answer)

    def fail(self, failure):
        ctx, transfer, out = self.ctx, self.transfer, self.out
        err = body_failure(ctx, failure, self.offset, self.total)
        self.let_go(self.res)
        # A partial is kept only while it holds exactly the bytes its token binds.
        keep = True is transfer.get("keepPartial") and 0 < self.offset and \
            self.offset == out.size() and _strong(self.etag) and \
            self.total is not None and self.offset < self.total and \
            "binary_digest_mismatch" != getattr(err, "code", None)
        if keep:
            out.keep()
            token = {
                "binary$": "resume", "entity": self.owner.get_name(),
                "match": copy.deepcopy(ctx.match or {}),
                "slot": transfer["slot"], "part": out.part, "offset": self.offset,
                "size": self.total, "etag": self.etag, "sha256": out.sha256(),
            }
            # Of a link the caller gave: nothing else could find the file again.
            url = getattr(self.owner, "_url", None)
            if url is not None:
                token["url"] = url
                for form in capability_forms(ctx, url):
                    ctx.utility.clean_add(ctx, form)
            self.feature._keep_token(self.owner, transfer["slot"], token)
            err.resume = copy.deepcopy(token)
        else:
            out.abort()
            self.feature._drop_token(self.owner, transfer["slot"], out.part)
        raise err

    # The Content-Digest a continuation offers, checked over its own bytes.
    def part_of(self, answer):
        offered = None if "" != content_coding(answer.headers) or \
            self.feature._plugins.get("digest") is None else \
            self.env["offered_digest"](self.env["header_value"](answer.headers, "content-digest"))
        if offered is not None and offered.get("invalid"):
            self.fail(self.ctx.make_error("binary_digest_mismatch", "The server's " +
                                          offered["algorithm"] + " digest is not a base64 value."))
        self.part = None if offered is None else {"digest": offered, "hash": self._hasher(offered)}

    # A whole answer (a 200) replaces whatever the partial held.
    def whole(self, answer, ex):
        self.out.truncate()
        self.offset = 0
        self.total = ex["length"]
        self.digest = ex["digest"]
        self.etag = self.env["header_value"](answer.headers, "etag").strip()

    # One answer's body appended to the partial: None when it is whole. The
    # answer is let go however its body ends, before the rest is asked for.
    def drain(self):
        ctx, transfer, out = self.ctx, self.transfer, self.out
        answer = self.res

        def aborted():
            return ctx.make_error("request_aborted", "request: aborted by the caller's signal")
        body = self.env["body_chunks"](answer)
        try:
            while True:
                if self._signalled():
                    return aborted()
                try:
                    chunk = next(body)
                except StopIteration:
                    if self._signalled():
                        return aborted()
                    break
                except Exception as err:
                    return aborted() if self._signalled() else err
                if self.total is not None and self.total < self.offset + len(chunk):
                    return ctx.make_error("binary_truncated", "The server sent more than the " +
                                          str(self.total) + " bytes it declared.")
                cap = self.expect["cap"]
                if cap is not None and cap < self.offset + len(chunk):
                    return ctx.make_error("binary_too_large", "response: body is longer than " +
                                          self.expect["capName"] + " (" + str(cap) + " bytes)")
                if self.hash is not None:
                    self.hash.update(chunk)
                if self.part is not None and self.part["hash"] is not None:
                    self.part["hash"].update(chunk)
                try:
                    out.write(chunk)
                except Exception as err:
                    return err
                self.offset += len(chunk)
                transfer["count"] = self.offset
                transfer["tick"]()
        finally:
            body.close()
            self.let_go(answer)
        if self.total is not None and self.offset != self.total:
            short = ctx.make_error("binary_truncated", "The server sent " + str(self.offset) +
                                   " of the " + str(self.total) + " bytes it declared.")
            self.shorts.append(short)
            return short
        return None

    def resumable(self, err):
        return err is not None and (any(err is s for s in self.shorts) or
                                    getattr(err, "code", None) not in FINAL) and \
            not self._signalled()

    # The rest of the file asked again, from what is verified so far: by its link
    # where it has one.
    def again(self):
        ctx, transfer = self.ctx, self.transfer
        rest = "bytes=" + str(self.offset) + "-" + ("" if self.total is None else str(self.total - 1))
        try:
            if callable(transfer.get("again")):
                return transfer["again"](ctx, {"range": rest, "if-range": self.etag})
            fetchdef, err = ctx.utility.make_fetch_def(ctx)
            if err is not None:
                return err
            headers = {k: v for k, v in (fetchdef.get("headers") or {}).items()
                       if str(k).lower() not in ("range", "if-range")}
            headers["range"] = rest
            headers["if-range"] = self.etag
            fetchdef["headers"] = headers
            fetched, err = self.feature._ready(
                ctx, transfer, fetchdef.get("method"),
                lambda: ctx.utility.fetcher(ctx, fetchdef.get("url", ""), fetchdef))
        except Exception as thrown:
            return thrown
        if err is not None:
            cancel_body(fetched)
            return err
        if not isinstance(fetched, dict):
            return None
        return ProjectNameResponse(fetched)

    def run(self):
        ctx, env, transfer, out, opts = self.ctx, self.env, self.transfer, self.out, self.opts
        frm = transfer.get("resumeFrom")
        # A range the caller asked for is one answer, never resumed.
        attempts = 1 if transfer.get("range") is not None and frm is None else \
            numeric_option(opts.get("attempts"), ATTEMPTS, 1)
        restart = opts.get("restart") is not False

        # A token's partial takes only its continuation, or a whole file
        # where a restart is allowed; anything else leaves it as it was.
        if frm is not None:
            res = self.res
            if _continues(env, res, frm["offset"], frm["size"], frm["etag"]) is not None:
                self.offset = frm["offset"]
                self.total = frm["size"]
                self.digest = None if self.expect.get("coded") else transfer.get("digest") or \
                    env["offered_digest"](env["header_value"](res.headers, "repr-digest"))
                if self.digest is not None and self.digest.get("invalid"):
                    self.fail(ctx.make_error("binary_digest_mismatch", "The server's " +
                                             self.digest["algorithm"] + " digest is not a base64 value."))
                if self.feature._plugins.get("digest") is None:
                    self.digest = None
                # Only a digest of the whole file can stand for it.
                if self.digest is None and True is opts.get("requireDigest"):
                    self.let_go(res)
                    out.keep()
                    raise ctx.make_error("binary_digest_required", "The server offered no digest of "
                                         "the whole file with the rest of it, and this SDK requires "
                                         "one (option " + feature_path("binary", "requireDigest") +
                                         ").")
                self.part_of(res)
                transfer["restarted"] = False
            elif 206 == res.status or not restart:
                self.let_go(res)
                out.keep()
                if 206 == res.status:
                    raise _invalid(ctx, "the server answered a range other than the rest of the file")
                if self.etag != frm["etag"]:
                    raise ctx.make_error("binary_changed", "The file changed since the partial was kept.")
                raise _invalid(ctx, "the server answered the whole file where the rest was asked for")
            else:
                try:
                    self.whole(res, self.expect)
                except Exception as err:
                    self.fail(err)
                transfer["restarted"] = True

        self.hash = self._hasher(self.digest)
        if self.hash is not None and 0 < self.offset:
            try:
                for chunk in out.read():
                    self.hash.update(chunk)
            except BaseException:
                # Raised as it is, past fail(): the answer in hand is still let go.
                self.let_go(self.res)
                raise
        transfer["total"] = self.total
        transfer["count"] = self.offset

        attempt = (transfer.get("attempt") or 0) + 1
        transfer["attempt"] = attempt
        failure = self.drain()
        while failure is not None:
            if not self.resumable(failure) or 0 == self.offset or not _strong(self.etag) or \
                    attempts <= attempt:
                self.fail(failure)

            while True:
                transfer["attempt"] = attempt + 1
                nxt = self.again()
                attempt = transfer["attempt"]
                if nxt is None or isinstance(nxt, BaseException):
                    if attempts <= attempt or (nxt is not None and not self.resumable(nxt)):
                        self.fail(failure if nxt is None else nxt)
                    continue

                if 206 == nxt.status:
                    self.res = nxt
                    end = _continues(env, nxt, self.offset, self.total, self.etag)
                    if end is None:
                        self.fail(ctx.make_error("binary_truncated", "The server answered a resume "
                                                 "with a range other than the rest of the file."))
                    self.total = end
                    transfer["total"] = self.total
                    try:
                        answered_file(ctx, nxt.headers, opts.get("identity") is not False,
                                      transfer.get("media"))
                    except Exception as err:
                        self.fail(err)
                    self.part_of(nxt)
                    transfer["restarted"] = False
                    break

                if 200 == nxt.status:
                    answered = env["header_value"](nxt.headers, "etag").strip()
                    if not restart and answered != self.etag:
                        self.res = nxt
                        self.fail(ctx.make_error("binary_changed", "The file changed during the "
                                                 "download, and this SDK does not restart one "
                                                 "(option restart: false)."))
                    asked = transfer.get("range")
                    transfer["range"] = None
                    try:
                        ex = self.feature._expect(ctx, nxt, transfer, "sink")
                    except Exception as err:
                        self.res = nxt
                        self.fail(err)
                    finally:
                        transfer["range"] = asked
                    self.res = nxt
                    self.part = None
                    try:
                        self.whole(nxt, ex)
                    except BaseException:
                        # Raised as it is, past fail(): the answer in hand and
                        # the partial are still let go.
                        self.let_go(self.res)
                        out.abort()
                        self.feature._drop_token(self.owner, transfer["slot"], out.part)
                        raise
                    self.expect = ex
                    self.hash = self._hasher(self.digest)
                    transfer["total"] = self.total
                    transfer["count"] = 0
                    transfer["restarted"] = True
                    break

                self.res = nxt
                self.fail(ctx.make_error("binary_truncated", "The download broke at " +
                                         str(self.offset) +
                                         ("" if self.total is None else " of " + str(self.total)) +
                                         " bytes, and a resume was answered with status " +
                                         str(nxt.status) + "."))
            failure = self.drain()

        sent = self.part
        if sent is not None and sent["hash"] is not None and _b64(sent["hash"]) != sent["digest"]["value"]:
            self.fail(ctx.make_error("binary_digest_mismatch", "The rest of the file does not match "
                                     "its " + sent["digest"]["algorithm"] + " digest."))

        info = transfer.get("info") or {}
        if self.hash is not None:
            if _b64(self.hash) != self.digest["value"]:
                self.fail(ctx.make_error("binary_digest_mismatch", "The file does not match its " +
                                         self.digest["algorithm"] + " digest."))
            transfer["info"] = dict(info, digest={"algorithm": self.digest["algorithm"],
                                                  "verified": True})
        elif self.digest is not None:
            transfer["info"] = dict(info, digest={"algorithm": self.digest["algorithm"],
                                                  "verified": False})

        try:
            out.commit()
        except BaseException:
            out.abort()
            raise
        self.feature._drop_token(self.owner, transfer["slot"], out.part)


binary_resume = _ResumePlugin()
