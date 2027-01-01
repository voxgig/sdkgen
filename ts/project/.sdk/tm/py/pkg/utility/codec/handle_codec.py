# ProjectName SDK body codec: an entity's binary handle

from __future__ import annotations
from typing import Any, cast

from projectname_sdk.core.binary_source import as_source
from projectname_sdk.utility.media import RAW_BODY


# An entity's named bytes. Each call is one run of the entity's own
# operation on the slot's point. In core only whole, in-memory bodies move;
# with the binary feature active, every call is the feature's, given
# `{entity, slot, op, select, direction, filed?}`: `filed` is set where a link
# moves the bytes, and is the call that would move them directly. A slot, as
# the entity component derived it from the model, is the action whose points
# move its bytes ('' for the entity's own), the operations that read and write
# them, the most bytes that write takes, and, by direction, the operation that
# hands out a link to them: `{"action", "read"?, "write"?, "max"?, "link"?}`.
# `session` in a write's link names the kinds of upload session that it can
# open. Cancellation is an event in the control, `ctrl["signal"]`, set to
# cancel.
class BinaryHandle:

    def __init__(self, entity: Any, slots: Any, slot: Any = None) -> None:
        self._entity = entity
        self._slot = "" if slot is None else str(slot)
        self._def: dict[str, Any] | None = slots.get(self._slot) if isinstance(slots, dict) else None

    @property
    def name(self) -> str:
        return self._slot

    # The whole body, or one range of it, within maxBuffer.
    def bytes(self, opts: Any = None, ctrl: Any = None) -> Any:
        call = self._call("read")
        feature = self._feature()
        if feature is not None:
            return feature.bytes(call, opts, ctrl)
        if isinstance(opts, dict) and opts.get("range") is not None:
            raise self._inactive("a range")
        transfer: dict[str, Any] = {"slot": self._slot, "direction": "read"}
        getattr(self._entity, call["op"])(call["select"], dict(ctrl or {}, transfer=transfer))
        out = transfer.get("bytes")
        return b"" if out is None else out

    # Sends a source as the slot's body, or the rest of it to the upload session
    # of the token given as `resume`; answers the entity.
    def put(self, source: Any, opts: Any = None, ctrl: Any = None) -> Any:
        resumes = isinstance(opts, dict) and opts.get("resume") is not None
        call = self._resumed() if resumes else self._call("write", source, opts)
        feature = self._feature()
        if feature is not None:
            return feature.put(call, source, opts, ctrl)
        transfer = {"slot": self._slot, "direction": "write"}
        getattr(self._entity, call["op"])(dict(call["select"], **{RAW_BODY: source}),
                                          dict(ctrl or {}, transfer=transfer))
        return self._entity

    # Where the slot's bytes move, for a caller that moves them itself: a
    # capability, so a secret. The entity's record is left as it is.
    def link(self, way: str, opts: Any = None, ctrl: Any = None) -> dict[str, Any]:
        call = self._linked(way)
        return cast(dict[str, Any], self._feature().link(call, opts, ctrl))

    # The body as it arrives, at constant memory.
    def stream(self, opts: Any = None, ctrl: Any = None) -> Any:
        return self._feature("stream").stream(self._call("read"), opts, ctrl)

    # As stream(): a reader to use in a `with` block.
    def open(self, opts: Any = None, ctrl: Any = None) -> Any:
        return self._feature("open").stream(self._call("read"), opts, ctrl)

    # The body copied into a writable object or a callable; answers the entity.
    def pipe(self, sink: Any, opts: Any = None, ctrl: Any = None) -> Any:
        return self._feature("pipe").pipe(self._call("read"), sink, opts, ctrl)

    # The body written to the caller's path; answers the entity.
    def save(self, path: str, opts: Any = None, ctrl: Any = None) -> Any:
        return self._feature("save").save(self._call("read"), path, opts, ctrl)

    # Under the server's name, once made safe; answers the entity.
    def save_into(self, directory: str, opts: Any = None, ctrl: Any = None) -> Any:
        return self._feature("save_into").save_into(self._call("read"), directory, opts, ctrl)

    # What the server said of the last completed transfer of this slot.
    def info(self) -> Any:
        self._known()
        feature = self._feature()
        return None if feature is None else feature.info(self._entity, self._slot)

    # What resumes this slot's last partial download or session upload: a secret.
    def token(self) -> Any:
        self._known()
        feature = self._feature()
        return None if feature is None else feature.token(self._entity, self._slot)

    def _feature(self, what: str | None = None) -> Any:
        feature = getattr(getattr(self._entity, "_client", None), "_binary", None)
        if feature is None and what is not None:
            slot = self._def
            raise self._unlinked("read") if slot is not None and slot.get("read") is None and \
                self._link("read") is not None else self._inactive(what)
        return feature

    def _call(self, way: str, source: Any = None, opts: Any = None) -> dict[str, Any]:
        slot = self._known()
        if self._link(way) is not None and (slot.get(way) is None or self._over(slot, source, opts)):
            return self._linked(way)
        return self._of(way, self._direction(way)[way], slot.get("action", ""))

    def _resumed(self) -> dict[str, Any]:
        slot = self._known()
        link = self._link("write")
        if (link is None or link.get("session") is None) and \
                (slot.get("write") is not None or link is not None):
            raise self._error("binary_resume_invalid", 'The binary slot "' + self._slot +
                              '" of entity "' + self._entity.get_name() + '" is not written in an ' +
                              "upload session, so no token resumes a write of it.")
        return self._linked("write")

    # More than the direct write takes, which goes by the link where this SDK can.
    def _over(self, slot: dict[str, Any], source: Any, opts: Any) -> bool:
        most = slot.get("max")
        src = as_source(source)
        size: Any = None if src is None else src.size
        link = self._link("write")
        if size is None and link is not None and link.get("session") is not None and isinstance(opts, dict):
            size = opts.get("size")
        return most is not None and isinstance(size, (int, float)) and most < size and self._links()

    def _links(self) -> bool:
        source = getattr(self._feature(), "source", None)
        return callable(source) and source("link") is not None

    def _link(self, way: str) -> dict[str, Any] | None:
        links = None if self._def is None else self._def.get("link")
        link = links.get(way) if isinstance(links, dict) else None
        return link if isinstance(link, dict) else None

    # The call that gets the slot's link, filed as the one it stands for.
    def _linked(self, way: str) -> dict[str, Any]:
        slot = self._known()
        link = self._link(way)
        if link is None:
            raise self._refused(way, " by a link.")
        if not self._links():
            raise self._unlinked(way)
        writes = link["op"] if link["op"] in ("create", "update", "patch") else "update"
        filed = slot.get(way)
        if filed is None:
            filed = "load" if "read" == way else writes
        return dict(self._of(way, link["op"], link.get("action", "")),
                    filed={"op": filed, "action": self._slot})

    def _of(self, way: str, op: str, action: str) -> dict[str, Any]:
        return {
            "entity": self._entity,
            "slot": self._slot,
            "op": op,
            "select": {} if "" == action else {"$action": action},
            "direction": way,
        }

    # An unknown slot is refused, never answered empty.
    def _known(self) -> dict[str, Any]:
        if self._def is None:
            raise self._error("binary_slot_unknown", 'Entity "' + self._entity.get_name() +
                              '" has no binary slot "' + self._slot + '".')
        return self._def

    def _direction(self, way: str) -> dict[str, Any]:
        slot = self._known()
        if slot.get(way) is None:
            raise self._refused(way, ".")
        return slot

    def _refused(self, way: str, why: str) -> Exception:
        return self._error("binary_slot_direction", 'The binary slot "' + self._slot +
                           '" of entity "' + self._entity.get_name() + '" cannot be ' +
                           ("read" if "read" == way else "written") + why)

    def _unlinked(self, way: str) -> Exception:
        return self._error("binary_feature_inactive", 'The binary slot "' + self._slot +
                           '" of entity "' + self._entity.get_name() + '" is ' +
                           ("read" if "read" == way else "written") + " by a link: that needs the " +
                           "binary feature's indirect plugin, which this SDK does not have active.")

    def _inactive(self, what: str) -> Exception:
        return self._error("binary_feature_inactive", 'The binary slot "' + self._slot +
                           '" of entity "' + self._entity.get_name() + '" cannot ' +
                           ("read a range" if "a range" == what else what) +
                           " without the binary feature; in core it answers bytes() and put().")

    def _error(self, code: str, msg: str) -> Exception:
        return cast(Exception, self._entity._entctx.make_error(code, msg))
