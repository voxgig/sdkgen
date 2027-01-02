# ProjectName SDK binary feature: the session-rufh plugin
#
# "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16
# (interop version 11): appends carry Upload-Offset and Upload-Complete, the
# last one true, and a server's Upload-Limit max-append-size bounds each.
#
# Its folder is spelled with an underscore: a Python module path holds no hyphen.

from __future__ import annotations
import re

from projectname_sdk.feature.binary.BinarySession import reading
from projectname_sdk.utility.media import header_value
from projectname_sdk.utility.plain import digits_number
from projectname_sdk.utility.transfer import MAX_SAFE_INTEGER, header_integer


REVISION = "draft-ietf-httpbis-resumable-upload-16"

INTEROP_VERSION = "11"

APPEND_TYPE = "application/partial-upload"

_LIMIT = re.compile(r"\s*max-append-size\s*=\s*([0-9]+)\s*(?:;.*)?")


# A header's value without the parameters a structured field may carry.
def _bare_item(headers, name):
    return header_value(headers, name).split(";")[0].strip()


# (value, unfit): digits only, (None, True) past a safe integer.
def _integer_of(headers, name):
    return header_integer({name: _bare_item(headers, name)}, name)


# The far end of a session, which the test mock plays.
class _RufhFar:
    def asked(self, method, headers):
        return {"phase": "append", "offset": reading(_integer_of(headers, "upload-offset"))} \
            if "PATCH" == method else {"phase": "offset" if "HEAD" == method else "abandon"}

    def answer(self, held):
        phase, size, complete = held["phase"], held["size"], held["complete"]
        headers = {"upload-draft-interop-version": INTEROP_VERSION}
        if "abandon" != phase:
            headers["upload-offset"] = str(held["offset"])
            headers["upload-complete"] = "?1" if complete else "?0"
        if "offset" == phase and size is not None:
            headers["upload-length"] = str(size)
        return {"status": 200 if "append" == phase and complete else 204, "headers": headers}


# The dialect at a URL that an answer hands out.
class _RufhLink:
    signals = True
    far = _RufhFar()

    def __init__(self, plugin):
        self._plugin = plugin

    def offset(self, _size):
        return {"method": "HEAD", "headers": self._plugin.offset_headers()}

    def append(self, offset, length, _size, last):
        return {"method": "PATCH", "headers": self._plugin.append_headers(offset, length, last)}

    def abandon(self):
        return {"method": "DELETE", "headers": self._plugin.offset_headers()}

    def told(self, answer):
        plugin, headers = self._plugin, answer["headers"]
        return {"offset": reading(plugin.offset_of(headers)), "size": reading(plugin.size_of(headers)),
                "limit": plugin.limit_of(headers), "complete": plugin.complete_of(headers)}


class _RufhPlugin:
    name = "session-rufh"
    dialect = "ietf"
    revision = REVISION

    def __init__(self):
        self.link = _RufhLink(self)

    def offset_headers(self):
        return {"upload-draft-interop-version": INTEROP_VERSION}

    def append_headers(self, offset, _length, last):
        return {"upload-draft-interop-version": INTEROP_VERSION, "upload-offset": str(offset),
                "upload-complete": "?1" if last else "?0", "content-type": APPEND_TYPE}

    def offset_of(self, headers):
        return _integer_of(headers, "upload-offset")

    def size_of(self, headers):
        return _integer_of(headers, "upload-length")

    # Upload-Complete is a structured boolean; anything else says nothing.
    def complete_of(self, headers):
        text = _bare_item(headers, "upload-complete")
        return True if "?1" == text else False if "?0" == text else None

    # Upload-Limit is a structured dictionary; only max-append-size bounds an append.
    def limit_of(self, headers):
        for item in header_value(headers, "upload-limit").split(","):
            m = _LIMIT.fullmatch(item)
            most = 0 if m is None else digits_number(m.group(1))
            if 0 < most <= MAX_SAFE_INTEGER:
                return most
        return None


binary_session_rufh = _RufhPlugin()
