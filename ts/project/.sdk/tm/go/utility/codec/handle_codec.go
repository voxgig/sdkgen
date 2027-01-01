package codec

import (
	"context"
	"slices"

	"GOMODULE/core"
)

// The operation that hands out a link to a slot's bytes. Session names the kinds
// of upload session that the link to a write can open.
type SlotLink struct {
	Op      string
	Action  string
	Session []string
}

// What an entity's slot moves: the action whose points carry its bytes, empty
// for the entity's own, the operations that read and write them, the most bytes
// that write takes, 0 for no limit, and the links to them by direction.
type BinarySlot struct {
	Action string
	Read   string
	Write  string
	Max    int64
	Link   map[string]SlotLink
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
	call, err := h.call("read", nil, nil)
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

// Sends a source as the slot's body, or the rest of it to the upload session
// of the token given as `resume`; answers the entity.
func (h *BinaryHandle) Put(gctx context.Context, source any, opts map[string]any,
	ctrl map[string]any) (core.ProjectNameEntityBase, error) {
	var call *core.BinaryCall
	var err error
	if nil == opts["resume"] {
		call, err = h.call("write", source, opts)
	} else {
		call, err = h.resumed()
	}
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

// Where the slot's bytes move, for a caller that moves them itself: a
// capability, so a secret. The way is "read" or "write"; the entity's record is
// left as it is.
func (h *BinaryHandle) Link(gctx context.Context, way string, opts map[string]any,
	ctrl map[string]any) (map[string]any, error) {
	call, err := h.linked(way)
	if err != nil {
		return nil, err
	}
	return h.seam().Link(background(gctx), call, opts, ctrl)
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

// What resumes this slot's last partial download or session upload, a copy, or
// nil: a secret. An unknown slot is refused, as Info() refuses it.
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
	call, err := h.call(way, nil, nil)
	if err != nil {
		return nil, nil, err
	}
	seam := h.seam()
	if nil == seam {
		return nil, nil, h.inactive(what)
	}
	return call, seam, nil
}

func (h *BinaryHandle) has(way string) bool {
	_, has := h.def.Link[way]
	return has
}

func (h *BinaryHandle) direct(way string) string {
	if "write" == way {
		return h.def.Write
	}
	return h.def.Read
}

func (h *BinaryHandle) call(way string, source any, opts map[string]any) (*core.BinaryCall, error) {
	if nil == h.def {
		return nil, h.unknown()
	}
	op := h.direct(way)
	if h.has(way) && ("" == op || h.over(source, opts)) {
		return h.linked(way)
	}
	if "" == op {
		return nil, h.refused(way, ".")
	}
	return h.of(way, op, h.def.Action), nil
}

func (h *BinaryHandle) resumed() (*core.BinaryCall, error) {
	if nil == h.def {
		return nil, h.unknown()
	}
	if nil == h.def.Link["write"].Session && ("" != h.def.Write || h.has("write")) {
		return nil, h.error("binary_resume_invalid", "The binary slot \""+h.slot+"\" of entity \""+
			h.entity.GetName()+"\" is not written in an upload session, so no token resumes a write of it.")
	}
	return h.linked("write")
}

// More than the direct write takes, which goes by the link where this SDK can.
func (h *BinaryHandle) over(source any, opts map[string]any) bool {
	if 0 == h.def.Max {
		return false
	}
	size, known := int64(0), false
	if src := core.SourceOf(source); nil != src {
		size, known = src.SourceSize()
	}
	if !known && nil != h.def.Link["write"].Session {
		size = core.NumericOption(opts["size"], 0, 0)
	}
	return h.def.Max < size && h.links()
}

func (h *BinaryHandle) links() bool {
	seam := h.seam()
	return nil != seam && nil != seam.Far()
}

// The call that gets the slot's link, filed as the one it stands for.
func (h *BinaryHandle) linked(way string) (*core.BinaryCall, error) {
	if nil == h.def {
		return nil, h.unknown()
	}
	link, has := h.def.Link[way]
	if !has {
		return nil, h.refused(way, " by a link.")
	}
	if !h.links() {
		return nil, h.unlinked(way)
	}
	call := h.of(way, link.Op, link.Action)
	call.Filed = &core.Filed{Op: h.direct(way), Action: h.slot}
	if "" == call.Filed.Op {
		call.Filed.Op = map[string]string{"read": "load", "write": "update"}[way]
		if "write" == way && slices.Contains([]string{"create", "update", "patch"}, link.Op) {
			call.Filed.Op = link.Op
		}
	}
	return call, nil
}

func (h *BinaryHandle) of(way string, op string, action string) *core.BinaryCall {
	call := &core.BinaryCall{
		Entity: h.entity, Ctx: h.entctx, Slot: h.slot, Op: op, Direction: way, Select: map[string]any{},
	}
	if "" != action {
		call.Select["$action"] = action
	}
	return call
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

func moved(way string) string {
	if "read" == way {
		return "read"
	}
	return "written"
}

func (h *BinaryHandle) refused(way string, why string) error {
	return h.error("binary_slot_direction", "The binary slot \""+h.slot+"\" of entity \""+
		h.entity.GetName()+"\" cannot be "+moved(way)+why)
}

func (h *BinaryHandle) unlinked(way string) error {
	return h.error("binary_feature_inactive", "The binary slot \""+h.slot+"\" of entity \""+
		h.entity.GetName()+"\" is "+moved(way)+" by a link: that needs the binary feature's indirect "+
		"plugin, which this SDK does not have active.")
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
