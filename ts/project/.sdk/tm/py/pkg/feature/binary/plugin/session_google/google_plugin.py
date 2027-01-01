# ProjectName SDK binary feature: the session-google plugin
#
# Google's resumable upload: ranges put to the URL that opening one answers.
# Its status says whether the file is there, and a header how much of it is
# until then.
#
# Its folder is spelled with an underscore: a Python module path holds no hyphen.

from __future__ import annotations
import re

from projectname_sdk.feature.binary.BinarySession import UNFIT, reading, whole
from projectname_sdk.utility.media import header_value
from projectname_sdk.utility.transfer import header_integer


REVISION = "google resumable upload"

PARTIAL = 308

# Each append but the last is a multiple of this.
GRAIN = 262144

_RANGE = re.compile(r"\s*bytes=0-([0-9]+)\s*", re.I)

_SENT = re.compile(r"\s*bytes ([0-9]+)")


# How many bytes are held: none where the answer names no range.
def _offset_of(headers):
    text = header_value(headers, "range")
    if "" == text:
        return 0
    m = _RANGE.fullmatch(text)
    last = None if m is None else reading(header_integer({"range": m.group(1)}, "range"))
    return last + 1 if whole(last) else UNFIT


# The far end of a session, which the test mock plays.
class _GoogleFar:
    def asked(self, method, headers):
        text = header_value(headers, "content-range").strip()
        m = _SENT.match(text)
        if "DELETE" == method:
            return {"phase": "abandon"}
        if m is None and not text.endswith("/0"):
            return {"phase": "offset"}
        return {"phase": "append", "offset": 0 if m is None else
                reading(header_integer({"at": m.group(1)}, "at"))}

    def answer(self, held):
        if "abandon" == held["phase"]:
            return {"status": 499}
        if held["complete"]:
            return {"status": 200, "json": held["record"]}
        offset = held["offset"]
        return {"status": PARTIAL,
                "headers": {} if 0 == offset else {"range": "bytes=0-" + str(offset - 1)}}


# The dialect at a URL that an answer hands out.
class _GoogleLink:
    signals = True
    grain = GRAIN
    sized = True
    partial = (PARTIAL,)
    far = _GoogleFar()

    def offset(self, size):
        return {"method": "PUT", "headers": {"content-length": "0",
                                             "content-range": "bytes */" + str(size)}}

    def append(self, offset, length, size, _last):
        part = "*" if 0 == length else str(offset) + "-" + str(offset + length - 1)
        return {"method": "PUT", "headers": {"content-range": "bytes " + part + "/" + str(size)}}

    def abandon(self):
        return {"method": "DELETE", "headers": {"content-length": "0"}}

    def told(self, answer):
        if PARTIAL == answer["status"]:
            return {"offset": _offset_of(answer["headers"]), "complete": False}
        if answer["status"] in (200, 201):
            return {"offset": answer["size"] if "offset" == answer["phase"] else None,
                    "complete": True}
        return {}


class _GooglePlugin:
    name = "session-google"
    dialect = "google"
    revision = REVISION
    link = _GoogleLink()


binary_session_google = _GooglePlugin()
