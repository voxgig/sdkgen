package entity

import (
	"encoding/json"
	"fmt"
	"sync"

	"GOMODULE/core"

	vs "github.com/voxgig/struct"
)

// entityBase is what the entities share: their state, the operation runner
// and the stream. An entity embeds it, so its methods are the entity's own.
type entityBase struct {
	name     string
	typeName string
	client   *core.ProjectNameSDK
	utility  *core.Utility
	entopts  map[string]any
	data     any
	held     sync.Mutex // for data where another goroutine reads it: a stream's, or a late attempt's
	match    map[string]any
	entctx   *core.Context
	deleted  bool
	// What the last transfer of each binary slot recorded, and the token of
	// the last that left one.
	binaryInfo  map[string]map[string]any
	binaryToken map[string]any
}

// `active` is the one entity option; any other member of the accessor's
// argument starts the match, so `client.Moon(map[string]any{"planet_id": ...})`
// names the parent. `entity` is the one that embeds this base.
func (e *entityBase) construct(entity core.Entity, name string, typeName string,
	client *core.ProjectNameSDK, entarg map[string]any) {
	entopts := map[string]any{}
	match := map[string]any{}
	for k, v := range entarg {
		if k == "active" {
			entopts[k] = v
		} else {
			match[k] = v
		}
	}
	if _, ok := entopts["active"]; !ok {
		entopts["active"] = true
	} else if entopts["active"] == false {
		// keep false
	} else {
		entopts["active"] = true
	}

	e.name = name
	e.typeName = typeName
	e.client = client
	// The client's own utility, as every context of the client holds it.
	e.utility = client.GetRootCtx().Utility
	e.entopts = entopts
	e.data = map[string]any{}
	e.match = match
	if cloned := core.ToMapAny(vs.Clone(core.MatchForm(match))); cloned != nil {
		e.match = cloned
	}

	e.entctx = e.utility.MakeContext(map[string]any{
		"entity":  entity,
		"entopts": entopts,
	}, client.GetRootCtx())

	e.utility.FeatureHook(e.entctx, "PostConstructEntity")
}

func (e *entityBase) cloneOpts() map[string]any {
	opts := map[string]any{}
	for k, v := range e.entopts {
		opts[k] = v
	}
	return opts
}

func (e *entityBase) GetName() string { return e.name }

// An entity prints and serialises as its data, as ts's toString and toJSON
// do: the client it holds carries the options.
func (e *entityBase) String() string {
	return e.typeName + " " + vs.Jsonify(e.data, map[string]any{"indent": 0})
}

func (e *entityBase) GoString() string {
	return e.String()
}

func (e *entityBase) MarshalJSON() ([]byte, error) {
	data, ok := e.data.(map[string]any)
	if !ok {
		return json.Marshal(e.data)
	}
	out := map[string]any{}
	for k, v := range data {
		out[k] = v
	}
	out["voxgig$entity"] = e.typeName
	return json.Marshal(out)
}

// HeldData is the record as it is held, for the SDK's own use: no hook runs,
// and nothing is copied.
func (e *entityBase) HeldData() any {
	e.held.Lock()
	defer e.held.Unlock()
	return e.data
}

// HeldMatch is the match as it is held, for the SDK's own use.
func (e *entityBase) HeldMatch() map[string]any {
	return e.match
}

// Hold sets the record and the match for the SDK's own use: no hook runs.
func (e *entityBase) Hold(data any, match map[string]any) {
	e.hold(data)
	e.match = match
}

func (e *entityBase) hold(data any) {
	e.held.Lock()
	defer e.held.Unlock()
	e.data = data
}

func (e *entityBase) MarkDeleted() {
	e.deleted = true
}

// Deleted reports whether a remove has marked this instance deleted.
func (e *entityBase) Deleted() bool {
	return e.deleted
}

func (e *entityBase) BinaryInfo(slot string) map[string]any {
	return e.binaryInfo[slot]
}

func (e *entityBase) SetBinaryInfo(slot string, info map[string]any) {
	if nil == e.binaryInfo {
		e.binaryInfo = map[string]map[string]any{}
	}
	e.binaryInfo[slot] = info
}

func (e *entityBase) BinaryToken(slot string) any {
	return e.binaryToken[slot]
}

func (e *entityBase) SetBinaryToken(slot string, token any) {
	if nil == token {
		delete(e.binaryToken, slot)
		return
	}
	if nil == e.binaryToken {
		e.binaryToken = map[string]any{}
	}
	e.binaryToken[slot] = token
}

// A record never holds a binary source: setting one panics with the SDK's
// binary_source_refused, Go's form of the throw, and leaves the record as it was.
func (e *entityBase) Data(args ...any) any {
	if len(args) > 0 && args[0] != nil {
		if at, found := core.SourceAt(args[0]); found {
			panic(e.entctx.MakeError("binary_source_refused", "A binary source was passed to "+
				"Data() in \""+at+"\": a record never holds one. Send it with the operation that "+
				"declares the field, or with entity.Binary(slot).Put()."))
		}
		e.hold(vs.Clone(args[0]))
		e.utility.FeatureHook(e.entctx, "SetData")
	}

	e.utility.FeatureHook(e.entctx, "GetData")
	out := vs.Clone(e.data)
	return out
}

func (e *entityBase) Match(args ...any) any {
	if len(args) > 0 && args[0] != nil {
		e.match = core.ToMapAny(vs.Clone(core.MatchForm(args[0])))
		if e.match == nil {
			e.match = map[string]any{}
		}
		e.utility.FeatureHook(e.entctx, "SetMatch")
	}

	e.utility.FeatureHook(e.entctx, "GetMatch")
	out := vs.Clone(e.match)
	return out
}

func (e *entityBase) Stream(action string, args map[string]any, callopts map[string]any) <-chan core.StreamItem {
	out := make(chan core.StreamItem)

	if callopts == nil {
		callopts = map[string]any{}
	}

	var signal <-chan struct{}
	switch s := callopts["signal"].(type) {
	case <-chan struct{}:
		signal = s
	case chan struct{}:
		signal = s
	}

	ctrl := map[string]any{}
	if c := core.ToMapAny(callopts["ctrl"]); c != nil {
		for k, v := range c {
			ctrl[k] = v
		}
	}

	ctxmap := map[string]any{
		"opname": action,
		"ctrl":   ctrl,
		"match":  e.match,
		"data":   e.data,
	}
	for k, v := range args {
		ctxmap[k] = v
	}

	utility := e.utility
	ctx := utility.MakeContext(ctxmap, e.entctx)

	// The meta it takes is the map every context of the client shares, so
	// the call's options go in a copy of its own.
	meta := make(map[string]any, len(ctx.Meta)+1)
	for k, v := range ctx.Meta {
		meta[k] = v
	}
	meta["stream"] = callopts
	ctx.Meta = meta

	send := func(item core.StreamItem) bool {
		select {
		case <-signal:
			return false
		case out <- item:
			return true
		}
	}

	// What MakeError or Done hands back: the error, as the last value, or
	// under `throw: false` the data there is.
	sendData := func(data any, err error) {
		if err != nil {
			send(core.StreamItem{Err: err})
			return
		}
		switch d := data.(type) {
		case []any:
			for _, item := range d {
				if !send(core.StreamItem{Item: item}) {
					return
				}
			}
		case nil:
			// nothing to yield
		default:
			send(core.StreamItem{Item: d})
		}
	}

	go func() {
		defer close(out)

		predone := false

		// A panicking hook or stream function leaves through MakeError, as
		// runOp's does. A goroutine the stream function starts is out of reach.
		defer func() {
			if r := recover(); r != nil {
				sendData(e.recovered(ctx, r))
			}
			if !predone {
				if herr := e.lateDone(ctx); herr != nil {
					send(core.StreamItem{Err: herr})
				}
			}
		}()

		// A failed step leaves through MakeError, as an operation's does.
		if err := e.streamSteps(ctx); err != nil {
			sendData(utility.MakeError(ctx, err))
			return
		}

		predone = true
		utility.FeatureHook(ctx, "PreDone")

		// Inbound: prefer the streaming feature's incremental iterator; else
		// fall back to the materialised items so Stream always yields.
		if ctx.Result != nil && ctx.Result.Stream != nil {
			// Done does not run on this path, so its record is cleaned here.
			utility.CleanExplain(ctx)
			for item := range ctx.Result.Stream() {
				if !send(core.StreamItem{Item: item}) {
					return
				}
			}
			return
		}

		sendData(utility.Done(ctx))
	}()

	return out
}

// The steps before PreDone, with their hooks; the first that fails hands
// back its error.
func (e *entityBase) streamSteps(ctx *core.Context) error {
	utility := e.utility

	utility.FeatureHook(ctx, "PrePoint")
	point, err := utility.MakePoint(ctx)
	ctx.Out["point"] = point
	if err != nil {
		return err
	}

	utility.FeatureHook(ctx, "PreSpec")
	spec, err := utility.MakeSpec(ctx)
	ctx.Out["spec"] = spec
	if err != nil {
		return err
	}

	utility.FeatureHook(ctx, "PreRequest")
	req, err := utility.MakeRequest(ctx)
	ctx.Out["request"] = req
	if err != nil {
		return err
	}

	utility.FeatureHook(ctx, "PreResponse")
	resp, err := utility.MakeResponse(ctx)
	ctx.Out["response"] = resp
	if err != nil {
		return err
	}

	utility.FeatureHook(ctx, "PreResult")
	result, err := utility.MakeResult(ctx)
	ctx.Out["result"] = result
	if err != nil {
		return err
	}

	return nil
}

// runOp drives one operation through the pipeline and resolves it to `entity`,
// the one that embeds this base.
func (e *entityBase) runOp(entity core.Entity, ctx *core.Context, postDone func()) (out any, err error) {
	utility := e.utility

	predone := false

	defer func() {
		if r := recover(); r != nil {
			out, err = e.recovered(ctx, r)
		}
		// A refusal, a failed step or a panic left before PreDone.
		if !predone {
			if herr := e.lateDone(ctx); herr != nil {
				out, err = nil, herr
			}
		}
	}()

	// #PrePoint-Hook

	point, err := utility.MakePoint(ctx)
	ctx.Out["point"] = point
	if err != nil {
		return utility.MakeError(ctx, err)
	}

	// #PreSpec-Hook

	spec, err := utility.MakeSpec(ctx)
	ctx.Out["spec"] = spec
	if err != nil {
		return utility.MakeError(ctx, err)
	}

	// #PreRequest-Hook

	resp, err := utility.MakeRequest(ctx)
	ctx.Out["request"] = resp
	if err != nil {
		return utility.MakeError(ctx, err)
	}

	// #PreResponse-Hook

	resp2, err := utility.MakeResponse(ctx)
	ctx.Out["response"] = resp2
	if err != nil {
		return utility.MakeError(ctx, err)
	}

	// #PreResult-Hook

	result, err := utility.MakeResult(ctx)
	ctx.Out["result"] = result
	if err != nil {
		return utility.MakeError(ctx, err)
	}

	predone = true
	// #PreDone-Hook

	postDone()

	out, err = utility.Done(ctx)
	if err != nil {
		return out, err
	}

	opname := ""
	if ctx.Op != nil {
		opname = ctx.Op.Name
	}

	if ctx.Result != nil && ctx.Result.Ok && opname != "list" {
		if opname == "remove" {
			e.MarkDeleted()
		}
		return entity, nil
	}

	return out, nil
}

// What an operation keeps of its result: the match, then the record.
func (e *entityBase) storeMatch(ctx *core.Context) {
	if ctx.Result != nil && ctx.Result.Resmatch != nil {
		e.match = ctx.Result.Resmatch
	}
}

func (e *entityBase) storeData(ctx *core.Context) {
	if ctx.Result != nil && ctx.Result.Resdata != nil {
		data := core.ToMapAny(ctx.Result.Resdata)
		if data == nil {
			data = map[string]any{}
		}
		e.hold(data)
	}
}

// PreDone on an exit that left before it. What the hook panics with leaves
// cleaned, in place of the error already on its way out; nil under
// `throw: false`.
func (e *entityBase) lateDone(ctx *core.Context) (herr error) {
	defer func() {
		if r := recover(); r != nil {
			var ok bool
			if herr, ok = r.(error); !ok {
				herr = fmt.Errorf("%v", r)
			}
			if cerr, ok := e.utility.Clean(ctx, herr).(error); ok {
				herr = cerr
			}
			if ctx.Ctrl.Throw != nil && !*ctx.Ctrl.Throw {
				herr = nil
			}
		}
	}()
	e.utility.FeatureHook(ctx, "PreDone")
	return nil
}

// A hook, fetcher or parser that panics never reached MakeError, and its
// message can quote the request.
func (e *entityBase) recovered(ctx *core.Context, r any) (any, error) {
	perr, ok := r.(error)
	if !ok {
		perr = fmt.Errorf("%v", r)
	}
	return e.utility.MakeError(ctx, perr)
}
