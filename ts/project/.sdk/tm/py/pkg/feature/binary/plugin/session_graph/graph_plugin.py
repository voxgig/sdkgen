# ProjectName SDK binary feature: the session-graph plugin
#
# Microsoft Graph's upload session: ranges put to the URL that
# createUploadSession answers, which says in JSON what it still expects.
#
# Its folder is spelled with an underscore: a Python module path holds no hyphen.

from __future__ import annotations
import re

from projectname_sdk.feature.binary.BinarySession import UNFIT, reading, whole
from projectname_sdk.utility.media import header_value
from projectname_sdk.utility.transfer import header_integer


REVISION = "microsoft graph 1.0"

# Each append but the last is a multiple of this, and each is under 60 MiB.
GRAIN = 327680
MOST = 191 * GRAIN

_RANGE = re.compile(r"\s*([0-9]+)\s*-\s*[0-9]*\s*")

_SENT = re.compile(r"\s*bytes ([0-9]+)")


def _start_of(form, text):
    m = form.match(text)
    return UNFIT if m is None else reading(header_integer({"at": m.group(1)}, "at"))


# The lowest start of the ranges a session expects: its list need not name
# each of them.
def _offset_of(record, size):
    ranges = record.get("nextExpectedRanges") if isinstance(record, dict) else None
    if not isinstance(ranges, list):
        return UNFIT
    starts = [_start_of(_RANGE, str(one)) if _RANGE.fullmatch(str(one)) else UNFIT for one in ranges]
    if not all(whole(start) for start in starts):
        return UNFIT
    return min(starts) if starts else size


# The far end of a session, which the test mock plays.
class _GraphFar:
    def asked(self, method, headers):
        if method in ("GET", "DELETE"):
            return {"phase": "offset" if "GET" == method else "abandon"}
        return {"phase": "append",
                "offset": _start_of(_SENT, header_value(headers, "content-range"))}

    def answer(self, held):
        append = "append" == held["phase"]
        if "abandon" == held["phase"]:
            return {"status": 204}
        if held["complete"]:
            return {"status": 201, "json": held["record"]} if append else {"status": 404}
        return {"status": 202 if append else 200,
                "json": {"expirationDateTime": held["expires"],
                         "nextExpectedRanges": [str(held["offset"]) + "-"]}}


# The dialect at a URL that an answer hands out.
class _GraphLink:
    signals = True
    grain = GRAIN
    most = MOST
    empty = False
    sized = True
    bodied = True
    far = _GraphFar()

    def offset(self, _size):
        return {"method": "GET", "headers": {}}

    def append(self, offset, length, size, _last):
        return {"method": "PUT", "headers": {
            "content-range": "bytes " + str(offset) + "-" + str(offset + length - 1) + "/" + str(size)}}

    def abandon(self):
        return {"method": "DELETE", "headers": {}}

    # An offset read never completes an upload: the URL is gone once one is.
    def told(self, answer):
        status, record = answer["status"], answer["record"]
        if "append" == answer["phase"] and status in (200, 201):
            return {"complete": True}
        if not 200 <= status < 300:
            return {}
        return {"offset": _offset_of(record, answer["size"]), "complete": False,
                "expires": record.get("expirationDateTime") if isinstance(record, dict) else None}


class _GraphPlugin:
    name = "session-graph"
    dialect = "graph"
    revision = REVISION
    link = _GraphLink()


binary_session_graph = _GraphPlugin()
