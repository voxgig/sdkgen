# ProjectName SDK binary feature: the digest plugin, the hashers for
# verifying a download and sending Repr-Digest with an upload.

from __future__ import annotations
import base64
import hashlib


# Digest field algorithm names, as the platform's hash names. MD5 is not one.
_ALGORITHMS = {
    "sha-256": "sha256",
    "sha-512": "sha512",
}


# A hash that an upload in parts states. SHA-1 and MD5 are for an API that asks for
# one, and verify no file.
class _Checksum:
    def __init__(self, name):
        self._hash = hashlib.new(name, usedforsecurity=False)

    def update(self, chunk):
        self._hash.update(chunk)

    def digest(self, hexed=False):
        return self._hash.hexdigest() if hexed else base64.b64encode(self._hash.digest()).decode("ascii")


class _DigestPlugin:
    name = "digest"

    # A hash fed chunk by chunk, read once as base64; None for another name.
    def hasher(self, algorithm):
        name = _ALGORITHMS.get(algorithm)
        return None if name is None else hashlib.new(name)

    # The same by the name that the model gives it.
    def checksum(self, name):
        return _Checksum(name)


binary_digest = _DigestPlugin()
