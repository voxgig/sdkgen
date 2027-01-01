# ProjectName SDK: the uploads in numbered parts that this SDK has
#
# What a case's requests hold, by the model of an upload and by what the case states in its place.

import json
import re
from contextlib import contextmanager
from functools import reduce

from test.feature.binary.binary_support import CONFIG, PROBE, accessors, action, call_args, has
from test.feature.binary.corpus_case import ABSENT, changed
from test.feature.binary.corpus_support import ORIGIN, World
from test.runner import place


ACCESSOR = accessors(PROBE)

# Whether the API's own signature holds a hash of the body, which a form has none of.
SIGNER = ((CONFIG.get("schemes") or [{}])[0] or {}).get("hmac") or {}
HASHES = any("bodyhash" in str(SIGNER.get(part)) for part in ("sign", "value"))

ROLES = ("part", "complete", "abort", "held")


class PartsWorld(World):
    def __init__(self, kase, kind, entity, opening):
        super().__init__(kase, kind, entity=entity, opening=opening, open=HASHES and "form" == kind_of(entity)["bytes"])
        # How many uploads the API has opened, its record of each by its key, and of the
        # one that the entity stands for.
        self.uploads, self.records, self.record = 0, {}, None
        # What a completion is to list of each part that the API was sent.
        self.entries = []
        # How many parts were asked for, and the link of the last.
        self.asked, self.url = 0, ""
        # What the upload's entity held before a send, and what it is to hold, or answer,
        # after it.
        self.before = self.made = None


def facts_of(entity):
    return CONFIG["entity"][entity].get("session") or {}


def texts_of(item):
    return [item] if isinstance(item, str) else list((item or {}).values())


def inside(node, path):
    return reduce(lambda at, name: at.get(name) if isinstance(at, dict) else None, path.split("."), node)


def part_size(kase):
    file = kase["file"]
    return file["parts"][0] if file.get("part") is None else file["part"]


def arguments_of(point):
    args = point.get("args") or {}
    return [arg for kind in ("params", "query", "header", "cookie") for arg in args.get(kind) or []]


# The names of what a load is to be given, which the model's facts leave out.
def arguments_for(entity, role):
    return [arg["name"] for point in points_of(entity, {"op": role}) for arg in arguments_of(point)] \
        if "load" == role else []


# The name of an entity's key in a match, and its field in a record.
def key_of(entity):
    key = CONFIG["entity"][entity].get("id") or {}
    name = key.get("name") or "id"
    return name, key.get("field") or name


def operations(entity):
    return [facts_of(entity)[role] for role in ROLES if facts_of(entity).get(role) is not None]


def points_of(own, op):
    ops = (CONFIG["entity"].get(op.get("entity") or own) or {}).get("op") or {}
    return [point for point in (ops.get(op["op"]) or {}).get("points") or []
            if (op.get("action") or "") == (action(point) or "")]


def kind_of(entity):
    facts = facts_of(entity)
    part, complete = facts["part"], facts.get("complete") or {}
    stated = ",".join(text for texts in (part.get("fields"), complete.get("item"), complete.get("fields"))
                      for text in texts_of(texts))
    return {
        "bytes": part["bytes"]["kind"], "reads": "load" == part["op"], "loads": facts.get("loads") is True,
        "apart": part.get("entity") is not None or part["op"] not in ("create", "load"),
        "complete": bool(complete), "made": complete.get("entity") is not None,
        "list": complete.get("list") is not None, "held": facts.get("held") is not None,
        "abort": facts.get("abort") is not None, "ranged": "{range}" in stated,
        "plugins": [*(["digest"] if re.search(r"\{(md5|sha\d+)", stated) else []),
                    *(["indirect"] if "link" == part["bytes"]["kind"] else [])],
    }


# What the words of a case stand for, beside a signature.
def word_of(entity, word, n):
    facts = facts_of(entity)
    part, complete, abort = facts["part"], facts.get("complete"), facts.get("abort") or {}

    def key(op):
        name = op.get("action")
        return (op.get("entity") or entity) + "." + op["op"] + (":" + name if name else "")
    return {
        "API": ORIGIN["api"], "FAR": ORIGIN["far"], "NO": str(part.get("first", 1) + n),
        "MADE": (complete or {}).get("entity") or entity, "PARTOP": key(part),
        "WRITEOP": key({**part, "op": "update"} if "load" == part["op"] else part),
        "ENDOP": key(complete or {"op": "create"}), "OPENOP": key({"op": "create"}),
        "LOADOP": key({"op": "load"}), "GIVEUP": abort.get("op"), "GIVEACT": abort.get("action") or "",
        "KEY": key_of(entity)[0], "FIELD": key_of(entity)[1],
    }.get(word)


# What opens an upload: what its endpoint needs, the size of its parts where the API
# says that, and what of this body another operation requires as well.
def opening_of(entity, kase):
    size, ops = facts_of(entity).get("size") or {}, operations(entity)
    declared = [arg["name"] for op in ops for point in points_of(entity, op) for arg in arguments_of(point)]
    owed = [name for op in ops for name in op.get("args") or [] if name not in declared]
    opening = {**call_args(points_of(entity, {"op": "create"})[0]), **{name: name + "-1" for name in owed}}
    if isinstance(size.get("part"), str):
        place(opening, size["part"], part_size(kase))
    return opening


def record_of(world, id, given):
    entity, record = world.entity, {}
    size = facts_of(entity).get("size") or {}
    for path in [text for op in operations(entity) for text in texts_of(op.get("fields")) if "{" not in text]:
        place(record, path, id + "-" + re.sub(r"[^A-Za-z0-9_]", "-", path))
    if isinstance(size.get("part"), str):
        place(record, size["part"], part_size(world.kase))
    return {**record, key_of(entity)[1]: id, **(given or {})}


# What the braces stand for in the nth part, or in the whole file after the last.
def values_of(world, n):
    file = world.kase["file"]
    size, parts = file["size"], file["parts"]
    start, length = (sum(parts[:n]), parts[n]) if n < len(parts) else (0, size)
    return {"number": facts_of(world.entity)["part"].get("first", 1) + n, "offset": start, "size": length,
            "range": "bytes " + str(start) + "-" + str(start + length - 1) + "/" + str(size),
            **{name: each[n] for name, each in (file.get("hash") or {}).items() if n < len(each)}}


# What a text of the model stands for: a value alone in braces keeps its type, and a
# text without braces is a path.
def value_of(text, values, record):
    if "{" not in text:
        return inside(record, text)
    lone = re.fullmatch(r"\{(\w+)\}", text)
    value = values.get(lone[1]) if lone is not None else \
        re.sub(r"\{([\w:]+)\}", lambda found: str(values.get(found[1], "#ANY")), text)
    return "#ANY" if value is None or "#ANY" in str(value) else value


# What a request is to give its endpoint, by the model's names.
def args_of(world, role, n):
    entity, opening = world.entity, world.opening
    op, (key, field) = facts_of(entity).get(role) or {}, key_of(entity)
    values = values_of(world, n)
    names = list(opening) if "open" == role else arguments_for(entity, role) if op.get("args") is None else op["args"]
    args = {name: opening.get(name) for name in names}
    for name, text in (op.get("fields") or {}).items():
        value = value_of(text, values, world.record)
        args[name] = str(value) if value is not None and name in (op.get("text") or []) else value
    if op.get("entity") is None and "open" != role:
        args[key] = (world.record or {}).get(field)
    if "complete" == role and op.get("list") is not None:
        args[op["list"]] = world.entries[:len(world.kase["file"]["parts"])]
    return {name: value for name, value in args.items() if value is not None}


# The endpoint that a request is for: the one that asks for the most of what it is given.
def point_of(world, role, args):
    op = facts_of(world.entity).get(role) or {"op": "create" if "open" == role else role}

    def asks(point):
        return (point.get("select") or {}).get("exist") or []
    fits = [point for point in points_of(world.entity, op) if all(args.get(name) is not None for name in asks(point))]
    return max(fits, key=lambda point: len(asks(point)), default=None)


# Runs with the facts of a case. An operation takes each value whose name begins with `x-`,
# which only a case gives it, in a header, and there each of the case's own arguments too.
@contextmanager
def stating(entity, kase):
    model, (name, field) = CONFIG["entity"][entity], key_of(entity)
    session, kept = model["session"], {part: model[part] for part in ("session", "id") if part in model}
    given, own = kase.get("session") or {}, (session.get("size") or {}).get("part")
    fixed = session["size"] if isinstance(own, str) else {"part": part_size(kase)}
    facts = {"slot": {"action": "whole"}, **changed(session, given), "size": kase.get("size", fixed)}
    if given.get("slot", ABSENT) is None:
        del facts["slot"]
    points = []
    for role in ("open", "load", *ROLES):
        op = facts.get(role)
        fields = (op or {}).get("fields") or {}
        added = {arg: reqd[role] for arg, reqd in (kase.get("args") or {}).items() if reqd.get(role) is not None}
        # The model names the key of the record, which a case can spell otherwise.
        if op is not None:
            facts[role] = {**op, "args": [*(op.get("args") or []), *added], "fields": {
                arg: (kase.get("key") or field) if text == field else text for arg, text in fields.items()}}
        headers = [*((arg, False) for arg in fields if arg.startswith("x-")), *added.items()]
        for point in points_of(entity, op or {"op": "create" if "open" == role else role}):
            args = point.get("args") or {}
            points.append((point, "args" in point, point.get("args")))
            point["args"] = {**args, "header": [*(args.get("header") or []), *(
                {"name": arg, "orig": arg, "type": "`$STRING`", "kind": "header", "reqd": reqd}
                for arg, reqd in headers)]}
    model.update(session=facts, id={"name": name, "field": kase.get("key") or field})
    try:
        yield
    finally:
        for part in ("session", "id"):
            model.pop(part, None)
        model.update(kept)
        for point, had, args in reversed(points):
            point["args"] = args
            if not had:
                del point["args"]


def uploads_for(kase):
    def fits(entity):
        kind = kind_of(entity)
        return all(has(plugin) for plugin in kind["plugins"]) and all(
            kind[name] in (want if isinstance(want, list) else [want])
            for name, want in (kase.get("upload") or {}).items())
    return [entity for entity in sorted(ACCESSOR) if "parts" == facts_of(entity).get("dialect") and fits(entity)]


def same(value, want):
    return json.dumps(value, sort_keys=True, default=str) == json.dumps(want, sort_keys=True, default=str)
