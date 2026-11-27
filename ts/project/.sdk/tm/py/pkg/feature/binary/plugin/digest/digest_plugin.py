# ProjectName SDK binary feature: the digest plugin, the hashers for
# verifying a download and sending Repr-Digest with an upload.

from __future__ import annotations
import hashlib


# Digest field algorithm names, as the platform's hash names. MD5 is not one.
_ALGORITHMS = {
    "sha-256": "sha256",
    "sha-512": "sha512",
}


class _DigestPlugin:
    name = "digest"

    # A hash fed chunk by chunk, read once as base64; None for another name.
    def hasher(self, algorithm):
        name = _ALGORITHMS.get(algorithm)
        return None if name is None else hashlib.new(name)


binary_digest = _DigestPlugin()
