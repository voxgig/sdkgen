package entity

import (
	// #SessionImport
	// #StdImport
	"GOMODULE/core"
	// #BinaryImport
	// #StructImport
)

type EntyClass struct {
	entityBase
	// #SessionField
}

func NewEntyClass(client *core.ProjectNameSDK, entarg map[string]any) *EntyClass {
	e := &EntyClass{}
	e.construct(e, "entityname", "EntityName", client, entarg)
	return e
}

func (e *EntyClass) Make() core.Entity {
	return NewEntyClass(e.client, e.cloneOpts())
}

// #BinarySlot

// #SessionDriver

// DataTyped is the statically-typed accessor for this entity's data. With no
// argument it returns the current data as an EntityName; with an argument it
// sets the data and returns the stored value. It delegates to the untyped Data
// (identical runtime) and converts at the typed boundary.
func (e *EntyClass) DataTyped(data ...EntityName) EntityName {
	if len(data) > 0 {
		return typedFrom[EntityName](e.Data(asMap(data[0])))
	}
	return typedFrom[EntityName](e.Data())
}

// MatchTyped mirrors DataTyped for the entity's match: a field of the record or
// a path parameter of a route, each optional, as EntyMatchType declares them.
func (e *EntyClass) MatchTyped(match ...EntyMatchType) EntyMatchType {
	if len(match) > 0 {
		return typedFrom[EntyMatchType](e.Match(asMap(match[0])))
	}
	return typedFrom[EntyMatchType](e.Match())
}

// #LoadOp

// #ListOp

// #CreateOp

// #UpdateOp

// #PatchOp

// #RemoveOp

// The base cannot name the entity that embeds it, so the entity hands itself on.
func (e *EntyClass) runOp(ctx *core.Context, postDone func()) (any, error) {
	return e.entityBase.runOp(e, ctx, postDone)
}
