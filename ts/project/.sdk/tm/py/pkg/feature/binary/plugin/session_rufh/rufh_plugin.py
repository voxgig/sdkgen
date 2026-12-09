# ProjectName SDK binary feature: the session-rufh plugin
#
# "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-15
# (interop version 10): appends carry Upload-Offset and Upload-Complete, the
# last one true, and a server's Upload-Limit max-append-size bounds each.
#
# Its folder is spelled with an underscore: a Python module path holds no hyphen.

from __future__ import annotations
import re

from projectname_sdk.utility.media import header_value
from projectname_sdk.utility.transfer import MAX_SAFE_INTEGER, header_integer


REVISION = "draft-ietf-httpbis-resumable-upload-15"

INTEROP_VERSION = "10"

APPEND_TYPE = "application/partial-upload"

_LIMIT = re.compile(r"\s*max-append-size\s*=\s*([0-9]+)\s*")


class _RufhPlugin:
    name = "session-rufh"
    dialect = "ietf"
    revision = REVISION

    def offset_headers(self):
        return {"upload-draft-interop-version": INTEROP_VERSION}

    def append_headers(self, offset, _length, last):
        return {"upload-draft-interop-version": INTEROP_VERSION, "upload-offset": str(offset),
                "upload-complete": "?1" if last else "?0", "content-type": APPEND_TYPE}

    # Each of these is (value, unfit): digits only, (None, True) past a safe integer.
    def offset_of(self, headers):
        return header_integer(headers, "upload-offset")

    def size_of(self, headers):
        return header_integer(headers, "upload-length")

    # Upload-Complete is a structured boolean; anything else says nothing.
    def complete_of(self, headers):
        text = header_value(headers, "upload-complete").strip()
        return True if "?1" == text else False if "?0" == text else None

    # Upload-Limit is a structured dictionary; only max-append-size bounds an append.
    def limit_of(self, headers):
        for item in header_value(headers, "upload-limit").split(","):
            m = _LIMIT.fullmatch(item)
            if m is not None and 0 < int(m.group(1)) <= MAX_SAFE_INTEGER:
                return int(m.group(1))
        return None


binary_session_rufh = _RufhPlugin()
