# ProjectName Data — a slot's bytes saved to files, one row per record.
#
# Bytes never become a cell. A save hands the directory to the SDK's own fs
# plugin (save_into), which names the file safely, never replaces one the
# server named, and leaves no partial file; the frame describes what landed.

from __future__ import annotations

import os
from typing import Any, Callable, Iterable

import pandas as pd

from .options import OPTION, feature_path, keyword, option_at, with_option


FILE_COLUMNS = ["id", "slot", "path", "size", "type", "etag", "digest", "error"]
ERRORS = ("record", "raise")


def files_client(data: Any) -> Any:
    """The client that moves files: the wrapped one when its binary feature
    is on, else one built once from data()'s options with it switched on, so
    the accessors keep running on a client exactly as configured."""
    if getattr(data.sdk, "_binary", None) is not None:
        return data.sdk
    made = getattr(data, "_files", None)
    if made is not None:
        return made
    options = getattr(data, "_options", None)
    feature = None if options is None else option_at(options, OPTION["feature"]["path"])
    active = feature_path("binary", "active")
    if options is None or not (feature is None or isinstance(feature, dict)):
        raise ValueError(
            "Saving a file needs the SDK's binary feature: build this object "
            "with data(), or pass a client built with "
            + keyword(active, True) + ".")
    data._files = type(data.sdk)(with_option(options, active, True))
    return data._files


def id_values(ids: Any, id_field: str) -> list:
    """The ids a save runs over: an iterable of ids, a Series of them, or a
    DataFrame holding them in its id column."""
    if isinstance(ids, pd.DataFrame):
        if id_field not in ids.columns:
            raise ValueError(f"the frame has no {id_field!r} column to name records by")
        ids = ids[id_field]
    if isinstance(ids, (str, bytes)) or not isinstance(ids, Iterable):
        ids = [ids]
    out = []
    for value in ids:
        if value is None or (not isinstance(value, str) and pd.isna(value)):
            raise ValueError(f"an {id_field!r} value is missing")
        out.append(value)
    return out


def pick_slot(entity: str, readable: list, slot: str | None) -> str:
    """The slot asked for, refused before any request when the entity has no
    such slot to read. With none asked for, the entity's only one."""
    shown = ", ".join("its own" if "" == s else repr(s) for s in readable)
    if slot is None:
        if 1 == len(readable):
            return readable[0]
        raise ValueError(f"{entity} has more than one slot to read; name one with slot= ({shown})")
    if slot not in readable:
        raise ValueError(f"{entity} has no slot {slot!r} to read (its slots: {shown})")
    return slot


def save_slots(
    data: Any,
    entity: str,
    handle: Callable[[Any, Any, str, dict], Any],
    safe_name: Callable[[Any], Any],
    id_field: str,
    readable: list,
    ids: Any,
    directory: str,
    slot: str | None,
    overwrite: bool,
    errors: str,
    asked: dict,
    link_args: dict,
) -> pd.DataFrame:
    if errors not in ERRORS:
        raise ValueError(f"errors is one of {', '.join(map(repr, ERRORS))}")
    slot = pick_slot(entity, readable, slot)
    values = id_values(ids, id_field)
    if not os.path.isdir(directory):
        raise ValueError(f"directory {directory!r} is not an existing directory")

    # What goes in the body of the operation that hands out the slot's link.
    args = {key: asked[key] for key in link_args.get(slot, []) if key in asked}
    match = {key: val for key, val in asked.items() if key not in args}
    options = {"overwrite": overwrite, **({"args": args} if args else {})}

    client = files_client(data)
    rows = []
    for value in values:
        row = {"id": value, "slot": slot}
        bound = handle(client, value, slot, match)
        try:
            bound.save_into(directory, {"name": str(value), **options})
        except Exception as err:
            if "raise" == errors:
                raise
            row["error"] = getattr(err, "code", None) or type(err).__name__
            rows.append(row)
            continue
        info = bound.info() or {}
        name = info.get("name") or safe_name(str(value))
        row["path"] = os.path.join(directory, name)
        for key in ("size", "type", "etag", "digest"):
            row[key] = info.get(key)
        rows.append(row)

    frame = pd.DataFrame(rows, columns=FILE_COLUMNS)
    return frame.astype({"size": "Int64"})


def slot_frame(slots: list) -> pd.DataFrame:
    """The slots this package can save, described: never their bytes."""
    return pd.DataFrame(slots, columns=["entity", "slot", "type", "method"])
