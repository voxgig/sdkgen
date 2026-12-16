# VENDORED: @voxgig/omni 0.1.0 (python/voxgig_omni/__init__.py)
# Source: https://github.com/voxgig/omni @ f9c0720177a8c52ee5316ea1f1afca81b2d2e097  [tag: sdk-20261216-1154-0]
# License: MIT (c) voxgig - see repository LICENSE. Do not edit: resync from upstream.
"""voxgig_omni - shared multi-language test runner."""

from .runner import (
    CAPABILITIES,
    EXISTSMARK,
    NULLMARK,
    SPECVERSION,
    UNDEFMARK,
    OmniError,
    errify,
    fixjson,
    loadspec,
    makeRunner,
    match,
    matchval,
    nullmodifier,
    resolvespec,
)
from .util import (
    ABSENT,
    clone,
    deepequal,
    getpath,
    islist,
    ismap,
    isnode,
    jsonstr,
    pathify,
    stringify,
    walk,
)

__all__ = [
    'ABSENT',
    'CAPABILITIES',
    'EXISTSMARK',
    'NULLMARK',
    'SPECVERSION',
    'UNDEFMARK',
    'OmniError',
    'clone',
    'deepequal',
    'errify',
    'fixjson',
    'getpath',
    'islist',
    'ismap',
    'isnode',
    'jsonstr',
    'loadspec',
    'makeRunner',
    'match',
    'matchval',
    'nullmodifier',
    'pathify',
    'resolvespec',
    'stringify',
    'walk',
]
