# ProjectName SDK binary feature: the session-tus plugin
#
# tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
# request, appends with Upload-Offset, and reads the offset back from the
# answer. No extension is asked for.
#
# Its folder is spelled with an underscore: a Python module path holds no hyphen.

from __future__ import annotations

from projectname_sdk.utility.transfer import header_integer


TUS_VERSION = "1.0.0"

APPEND_TYPE = "application/offset+octet-stream"


class _TusPlugin:
    name = "session-tus"
    dialect = "tus"
    revision = "tus 1.0.0"

    def offset_headers(self):
        return {"tus-resumable": TUS_VERSION}

    def append_headers(self, offset, _length, _last):
        return {"tus-resumable": TUS_VERSION, "upload-offset": str(offset),
                "content-type": APPEND_TYPE}

    # Each of these is (value, unfit): digits only, (None, True) past a safe integer.
    def offset_of(self, headers):
        return header_integer(headers, "upload-offset")

    def size_of(self, headers):
        return header_integer(headers, "upload-length")


binary_session_tus = _TusPlugin()
