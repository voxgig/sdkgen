package codec

import (
	"context"

	"GOMODULE/core"
)

// What an entity's slot moves: the action whose points carry its bytes, empty
// for the entity's own, and the operations that read and write them.
type BinarySlot struct {
	Action string
	Read   string
	Write  string
}

// An entity's named bytes. Each call is one run of the entity's own
// operation on the slot's point. In core only whole, in-memory bodies move;
// with the binary feature active, every call is the feature's. The
// context.Context is the call's cancellation, Go's idiom for it; ctrl is the
// caller's control (progress, explain, throw).
type BinaryHandle struct {
	entity core.ProjectNameEntityBase
	client *core.ProjectNameSDK
	entctx *core.Context
	slot   string
	def    *BinarySlot
}

func NewBinaryHandle(entity core.ProjectNameEntityBase, client *core.ProjectNameSDK,
	entctx *core.Context, slots map[string]BinarySlot, slot string) *BinaryHandle {
	handle := &BinaryHandle{entity: entity, client: client, entctx: entctx, slot: slot}
	if def, ok := slots[slot]; ok {
		handle.def = &def
	}
	return handle
}

func (h *BinaryHandle) Name() string {
	return h.slot
}

// The whole body, or one range of it, within maxBuffer.
func (h *BinaryHandle) Bytes(gctx context.Context, opts map[string]any,
	ctrl map[string]any) ([]byte, error) {
	call, err := h.call("read")
	if err != nil {
		return nil, err
	}
	if seam := h.seam(); nil != seam {
		return seam.Bytes(background(gctx), call, opts, ctrl)
	}
	if _, ranged := opts["range"]; ranged {
		return nil, h.inactive("read a range")
	}
	transfer := &core.Transfer{Slot: h.slot, Direction: "read"}
	if _, err := h.run(gctx, call.Op, call.Select, ctrl, transfer); err != nil {
		return nil, err
	}
	if nil == transfer.Bytes {
		return []byte{}, nil
	}
	return transfer.Bytes, nil
}

// Sends a source as the slot's body; answers the entity.
func (h *BinaryHandle) Put(gctx context.Context, source any, opts map[string]any,
	ctrl map[string]any) (core.ProjectNameEntityBase, error) {
	call, err := h.call("write")
	if err != nil {
		return nil, err
	}
	if seam := h.seam(); nil != seam {
		if err := seam.Put(background(gctx), call, source, opts, ctrl); err != nil {
			return nil, err
		}
		return h.entity, nil
	}
	reqdata := map[string]any{}
	for k, v := range call.Select {
		reqdata[k] = v
	}
	reqdata["$body"] = source
	transfer := &core.Transfer{Slot: h.slot, Direction: "write"}
	if _, err := h.run(gctx, call.Op, reqdata, ctrl, transfer); err != nil {
		return nil, err
	}
	return h.entity, nil
}

// The body as it arrives, at constant memory.
func (h *BinaryHandle) Stream(gctx context.Context, opts map[string]any,
	ctrl map[string]any) (core.BinaryReader, error) {
	call, seam, err := h.feature("read", "stream")
	if err != nil {
		return nil, err
	}
	return seam.Stream(background(gctx), call, opts, ctrl)
}

// As Stream: an io.ReadCloser of the body, which the caller closes.
func (h *BinaryHandle) Open(gctx context.Context, opts map[string]any,
	ctrl map[string]any) (core.BinaryReader, error) {
	call, seam, err := h.feature("read", "open")
	if err != nil {
		return nil, err
	}
	return seam.Stream(background(gctx), call, opts, ctrl)
}

// The body copied into an io.Writer or a func([]byte) error; answers the entity.
func (h *BinaryHandle) Pipe(gctx context.Context, sink any, opts map[string]any,
	ctrl map[string]any) (core.ProjectNameEntityBase, error) {
	call, seam, err := h.feature("read", "pipe")
	if err != nil {
		return nil, err
	}
	if err := seam.Pipe(background(gctx), call, sink, opts, ctrl); err != nil {
		return nil, err
	}
	return h.entity, nil
}

// The body written to the caller's path; answers the entity.
func (h *BinaryHandle) Save(gctx context.Context, path string, opts map[string]any,
	ctrl map[string]any) (core.ProjectNameEntityBase, error) {
	call, seam, err := h.feature("read", "save")
	if err != nil {
		return nil, err
	}
	if err := seam.Save(background(gctx), call, path, opts, ctrl); err != nil {
		return nil, err
	}
	return h.entity, nil
}

// Under the server's name, once made safe; answers the entity.
func (h *BinaryHandle) SaveInto(gctx context.Context, dir string, opts map[string]any,
	ctrl map[string]any) (core.ProjectNameEntityBase, error) {
	call, seam, err := h.feature("read", "saveInto")
	if err != nil {
		return nil, err
	}
	if err := seam.SaveInto(background(gctx), call, dir, opts, ctrl); err != nil {
		return nil, err
	}
	return h.entity, nil
}

// What the server said of the last completed transfer of this slot, a copy.
// An unknown slot is refused, never answered empty.
func (h *BinaryHandle) Info() (map[string]any, error) {
	if nil == h.def {
		return nil, h.unknown()
	}
	if seam := h.seam(); nil != seam {
		return seam.Info(h.entity, h.slot), nil
	}
	return nil, nil
}

// The resume token of this slot's last download kept partial, a copy, or
// nil. An unknown slot is refused, as Info() refuses it.
func (h *BinaryHandle) Token() (map[string]any, error) {
	if nil == h.def {
		return nil, h.unknown()
	}
	if seam := h.seam(); nil != seam {
		return seam.Token(h.entity, h.slot), nil
	}
	return nil, nil
}

func (h *BinaryHandle) unknown() error {
	return h.error("binary_slot_unknown", "Entity \""+h.entity.GetName()+"\" has no binary slot \""+
		h.slot+"\".")
}

func background(gctx context.Context) context.Context {
	if nil == gctx {
		return context.Background()
	}
	return gctx
}

func (h *BinaryHandle) seam() core.BinarySeam {
	if nil == h.client {
		return nil
	}
	return h.client.BinarySeam()
}

func (h *BinaryHandle) feature(way string, what string) (*core.BinaryCall, core.BinarySeam, error) {
	call, err := h.call(way)
	if err != nil {
		return nil, nil, err
	}
	seam := h.seam()
	if nil == seam {
		return nil, nil, h.inactive(what)
	}
	return call, seam, nil
}

func (h *BinaryHandle) call(way string) (*core.BinaryCall, error) {
	def, err := h.direction(way)
	if err != nil {
		return nil, err
	}
	op := def.Read
	if "write" == way {
		op = def.Write
	}
	return &core.BinaryCall{
		Entity:    h.entity,
		Ctx:       h.entctx,
		Slot:      h.slot,
		Op:        op,
		Direction: way,
		Select:    h.selector(def),
	}, nil
}

func (h *BinaryHandle) run(gctx context.Context, opname string, args map[string]any,
	ctrl map[string]any, transfer *core.Transfer) (any, error) {
	withTransfer := map[string]any{}
	for k, v := range ctrl {
		withTransfer[k] = v
	}
	withTransfer["transfer"] = transfer
	if nil != gctx {
		withTransfer["signal"] = gctx
	}
	return core.RunBinaryOp(h.entity, opname, args, withTransfer)
}

func (h *BinaryHandle) selector(def *BinarySlot) map[string]any {
	if "" == def.Action {
		return map[string]any{}
	}
	return map[string]any{"$action": def.Action}
}

func (h *BinaryHandle) direction(way string) (*BinarySlot, error) {
	if nil == h.def {
		return nil, h.unknown()
	}
	if ("read" == way && "" == h.def.Read) || ("write" == way && "" == h.def.Write) {
		what := "read"
		if "write" == way {
			what = "written"
		}
		return nil, h.error("binary_slot_direction", "The binary slot \""+
			h.slot+"\" of entity \""+h.entity.GetName()+"\" cannot be "+what+".")
	}
	return h.def, nil
}

func (h *BinaryHandle) inactive(what string) error {
	return h.error("binary_feature_inactive", "The binary slot \""+h.slot+
		"\" of entity \""+h.entity.GetName()+"\" cannot "+what+
		" without the binary feature; in core it answers Bytes() and Put().")
}

func (h *BinaryHandle) error(code string, msg string) error {
	if nil != h.entctx {
		return h.entctx.MakeError(code, msg)
	}
	return core.NewProjectNameError(code, msg, nil)
}
