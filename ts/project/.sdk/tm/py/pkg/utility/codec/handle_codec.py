# ProjectName SDK body codec: an entity's binary handle

from __future__ import annotations
from typing import Any, cast

from projectname_sdk.utility.media import RAW_BODY


# An entity's named bytes. Each call is one run of the entity's own
# operation on the slot's point. In core only whole, in-memory bodies move;
# with the binary feature active, every call is the feature's, given
# `{entity, slot, op, select, direction}`. A slot, as the entity component
# derived it from the model, is the action whose points move its bytes (''
# for the entity's own) and the operations that read and write them:
# `{"action", "read"?, "write"?}`. Cancellation is an event in the control,
# `ctrl["signal"]`, set to cancel.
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

    # Sends a source as the slot's body; answers the entity.
    def put(self, source: Any, opts: Any = None, ctrl: Any = None) -> Any:
        call = self._call("write")
        feature = self._feature()
        if feature is not None:
            return feature.put(call, source, opts, ctrl)
        transfer = {"slot": self._slot, "direction": "write"}
        getattr(self._entity, call["op"])(dict(call["select"], **{RAW_BODY: source}),
                                          dict(ctrl or {}, transfer=transfer))
        return self._entity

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

    # The resume token of this slot's last download kept partial, if any.
    def token(self) -> Any:
        self._known()
        feature = self._feature()
        return None if feature is None else feature.token(self._entity, self._slot)

    def _feature(self, what: str | None = None) -> Any:
        feature = getattr(getattr(self._entity, "_client", None), "_binary", None)
        if feature is None and what is not None:
            raise self._inactive(what)
        return feature

    def _call(self, way: str) -> dict[str, Any]:
        slot = self._direction(way)
        return {
            "entity": self._entity,
            "slot": self._slot,
            "op": slot[way],
            "select": {} if "" == slot.get("action", "") else {"$action": slot["action"]},
            "direction": way,
        }

    # An unknown slot is refused, never answered empty.
    def _known(self) -> None:
        if self._def is None:
            raise self._error("binary_slot_unknown", 'Entity "' + self._entity.get_name() +
                              '" has no binary slot "' + self._slot + '".')

    def _direction(self, way: str) -> dict[str, Any]:
        self._known()
        slot = cast(dict[str, Any], self._def)
        name = self._entity.get_name()
        if slot.get(way) is None:
            raise self._error("binary_slot_direction", 'The binary slot "' + self._slot +
                              '" of entity "' + name + '" cannot be ' +
                              ("read" if "read" == way else "written") + ".")
        return slot

    def _inactive(self, what: str) -> Exception:
        return self._error("binary_feature_inactive", 'The binary slot "' + self._slot +
                           '" of entity "' + self._entity.get_name() + '" cannot ' +
                           ("read a range" if "a range" == what else what) +
                           " without the binary feature; in core it answers bytes() and put().")

    def _error(self, code: str, msg: str) -> Exception:
        return cast(Exception, self._entity._entctx.make_error(code, msg))
