# ProjectName SDK binary feature: the session-tus plugin
#
# tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
# request, appends with Upload-Offset, and reads the offset back from the
# answer. No extension is asked for.
#
# Its folder is spelled with an underscore: a Python module path holds no hyphen.

from __future__ import annotations

from projectname_sdk.feature.binary.BinarySession import reading
from projectname_sdk.utility.transfer import header_integer


TUS_VERSION = "1.0.0"

APPEND_TYPE = "application/offset+octet-stream"


# The far end of a session, which the test mock plays.
class _TusFar:
    def asked(self, method, headers):
        return {"phase": "append", "offset": reading(header_integer(headers, "upload-offset"))} \
            if "PATCH" == method else {"phase": "offset" if "HEAD" == method else "abandon"}

    def answer(self, held):
        phase, size = held["phase"], held["size"]
        headers = {"tus-resumable": TUS_VERSION}
        if "abandon" != phase:
            headers["upload-offset"] = str(held["offset"])
        if "offset" == phase and size is not None:
            headers["upload-length"] = str(size)
        return {"status": 200 if "offset" == phase else 204, "headers": headers}


# The dialect at a URL that an answer hands out.
class _TusLink:
    signals = False
    far = _TusFar()

    def __init__(self, plugin):
        self._plugin = plugin

    def offset(self, _size):
        return {"method": "HEAD", "headers": self._plugin.offset_headers()}

    def append(self, offset, length, _size, last):
        return {"method": "PATCH", "headers": self._plugin.append_headers(offset, length, last)}

    def abandon(self):
        return {"method": "DELETE", "headers": self._plugin.offset_headers()}

    def told(self, answer):
        headers = answer["headers"]
        return {"offset": reading(self._plugin.offset_of(headers)),
                "size": reading(self._plugin.size_of(headers))}


class _TusPlugin:
    name = "session-tus"
    dialect = "tus"
    revision = "tus 1.0.0"

    def __init__(self):
        self.link = _TusLink(self)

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
