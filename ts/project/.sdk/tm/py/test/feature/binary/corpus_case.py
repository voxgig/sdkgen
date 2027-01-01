# ProjectName SDK: what a shared case writes as data, and how what is sent differs from it

import email.utils
import json
import math
import re
from datetime import datetime, timezone

from test.feature.binary.binary_support import signature


# A value that a case does not state, where None is one that it states as null.
ABSENT = object()

BLOCK = bytes((i * 7 + (i >> 8)) & 255 for i in range(65536))


def _plain_time(at):
    return datetime.fromtimestamp(at, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S")


TIME_AS = {
    "iso": lambda at: _plain_time(at) + ".000Z",
    "seconds": lambda at: at,
    "millis": lambda at: at * 1000,
    "local": _plain_time,
    "offset": lambda at: _plain_time(at + 7200) + "+02:00",
    "http": lambda at: email.utils.formatdate(at, usegmt=True),
}


# A case with each word replaced, as `#SIG1` by the signature of the first link, and
# `{ in: 60 }` by a time so many seconds from `now`.
def filled_in(node, now, word_of):
    if isinstance(node, str):
        def worded(m):
            word = signature(int(m[2] or 0)) if "SIG" == m[1] else word_of(m[1], int(m[2] or 0))
            return m[0] if word is None else word
        return re.sub(r"#([A-Z]+)([0-9]?)", worded, node)
    if isinstance(node, list):
        return [filled_in(one, now, word_of) for one in node]
    if not isinstance(node, dict):
        return node
    if node.get("in") is not None:
        return TIME_AS[node.get("as") or "iso"](now + node["in"])
    return {filled_in(name, now, word_of): filled_in(value, now, word_of) for name, value in node.items()}


# Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
# `from` where and how many, else to the file's end.
def bytes_of(world, body):
    if body is None or isinstance(body, str):
        return (body or "").encode()
    if "json" in body:
        return (" " * (body.get("pad") or 0) + json.dumps(body["json"])).encode()
    start = body.get("from") or 0
    end = world.kase["file"]["size"] if body.get("size") is None else start + body["size"]
    return (BLOCK * math.ceil(end / len(BLOCK)))[start:end]


# How a value differs from what a case says of it, if anything: a map names only
# what the case is about, null is nothing, and `#ANY` is anything else.
def differs(got, want, at):
    if want is ABSENT:
        return []
    if isinstance(want, (dict, list)):
        named = want.items() if isinstance(want, dict) else enumerate(want)
        return [what for name, one in named for what in differs(_member(got, name), one, at + "." + str(name))]
    same = got is not None if "#ANY" == want else got == want and isinstance(got, bool) == isinstance(want, bool)
    return [] if same else [at + " is " + json.dumps(got, default=str) + ", not " + json.dumps(want)]


def _member(node, name):
    if isinstance(node, list):
        return node[name] if isinstance(name, int) and name < len(node) else None
    return node.get(name) if isinstance(node, dict) else getattr(node, str(name), None)


# A map with what a case states in place of its members, deep within it, where null
# takes one out.
def changed(held, given):
    if not isinstance(given, dict):
        return given
    own = dict(held) if isinstance(held, dict) else {}
    for name, value in given.items():
        own[name] = changed(own.get(name), value)
        if own[name] is None:
            del own[name]
    return own


# The words that a text does not have in their order, and those it is to lack.
def misses(text, want, at):
    start, lost = 0, []
    for word in want.get("has") or []:
        found = text.find(word, start)
        start = max(start, found + len(word))
        if found < 0:
            lost.append(word)
    return [at + " lacks " + word for word in lost] + \
        [at + " has " + word for word in want.get("lacks") or [] if word in text]
