package binary

import (
	"maps"
	"slices"
	"strconv"
	"strings"
	"sync"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/utility"
)

// How large the parts are of an upload whose create says nothing of it.
const farPartSize = 8388608

// The API where a file goes in parts, as the mock of test mode stands for it. Its
// lock is never held while it calls the mock, which has locks of its own.
type partsFar struct {
	mu      sync.Mutex
	uploads map[string]*farUpload
}

type farUpload struct {
	ended bool
	parts map[int64]*farPart
}

// A part has no bytes while only its link has been asked for.
type farPart struct {
	record map[string]any
	data   []byte
	here   bool
}

// What the way says of its call, with what the mock has of the upload.
type farCall struct {
	*core.HeardOf
	at      string
	record  map[string]any
	session map[string]any
	upload  *farUpload
}

func uploadKey(entity string, key any) string {
	return entity + "\x00" + core.WireText(key)
}

// The session that the config says an entity opens, and the name and the field of its key.
func sessionFact(ctx *core.Context, entity string) (fact map[string]any, name string, field string) {
	held := vs.GetPath(ctx.Config, []any{"entity", entity})
	id := vs.GetProp(held, "id")
	name, _ = vs.GetProp(id, "name", "id").(string)
	field, _ = vs.GetProp(id, "field", "id").(string)
	return core.ToMapAny(vs.GetProp(held, "session")), name, field
}

func heardOf(ctx *core.Context) *core.HeardOf {
	if nil == ctx.Ctrl || nil == ctx.Ctrl.Heard {
		return nil
	}
	return ctx.Ctrl.Heard.Of
}

// None where the upload has ended, or its record is gone.
func (p *partsFar) callOf(mock core.PartsMock, ctx *core.Context, of *core.HeardOf) *farCall {
	session, _, field := sessionFact(ctx, of.Entity)
	at, record := uploadKey(of.Entity, of.Key), mock.RecordBy(of.Entity, field, of.Key)
	p.mu.Lock()
	defer p.mu.Unlock()
	upload := p.uploads[at]
	if nil == upload {
		upload = &farUpload{parts: map[int64]*farPart{}}
		p.uploads[at] = upload
	}
	if nil == record || upload.ended {
		return nil
	}
	return &farCall{HeardOf: of, at: at, record: record, session: session, upload: upload}
}

func (p *partsFar) there(call *farCall) []*farPart {
	p.mu.Lock()
	defer p.mu.Unlock()
	out := []*farPart{}
	for index := int64(0); index < call.Count; index++ {
		if part := call.upload.parts[index]; nil != part && part.here {
			out = append(out, part)
		}
	}
	return out
}

// The paths that an operation, or an entry of a list, takes its values from.
func pathsIn(texts any) []string {
	return slices.DeleteFunc(textsOf(texts), func(path string) bool { return strings.Contains(path, "{") })
}

// Puts a value at each of these paths where the record has none, as the API would.
func fillPaths(record map[string]any, paths []string, value any) {
	for _, path := range paths {
		if strings.HasPrefix(path, headerPath) || nil != vs.GetPath(record, path) {
			continue
		}
		if nil == value {
			vs.SetPath(record, path, core.WireText(record["id"])+"-"+path)
		} else {
			vs.SetPath(record, path, value)
		}
	}
}

// Answers a call of the way's. Any other is the mock's to answer.
func (p *partsFar) Answer(mock core.PartsMock, ctx *core.Context,
	fetchdef map[string]any) (map[string]any, error) {
	of := heardOf(ctx)
	if nil == of {
		p.end(ctx)
		return nil, nil
	}
	call := p.callOf(mock, ctx, of)
	if nil == call {
		return mock.Respond(ctx, 404, nil, map[string]any{"statusText": "Not found"}), nil
	}
	switch of.Role {
	case "part":
		return p.part(mock, ctx, call, fetchdef)
	case "complete":
		return p.complete(mock, ctx, call), nil
	case "held":
		records := []any{}
		for _, part := range p.there(call) {
			records = append(records, vs.Clone(part.record))
		}
		return mock.Respond(ctx, 200, records, nil), nil
	}
	return nil, nil
}

// The call with which the model gives an upload up is the caller's own.
func (p *partsFar) end(ctx *core.Context) {
	if nil == ctx.Op {
		return
	}
	session, name, _ := sessionFact(ctx, ctx.Op.Entity)
	abort := core.ToMapAny(session["abort"])
	action, _ := abort["action"].(string)
	if ctx.Op.Name != abort["op"] || action != actionOf(ctx.Point) || nil != abort["entity"] {
		return
	}
	key := utility.ParamValue(ctx, ctx.Point, name)
	p.mu.Lock()
	defer p.mu.Unlock()
	p.uploads[uploadKey(ctx.Op.Entity, key)] = &farUpload{ended: true}
}

// An upload begins with its record, which has what its operations take from it.
func (p *partsFar) Opened(ctx *core.Context, record map[string]any) {
	session, _, field := sessionFact(ctx, ctx.Op.Entity)
	if partsDialect != session["dialect"] || "" != actionOf(ctx.Point) {
		return
	}
	p.mu.Lock()
	delete(p.uploads, uploadKey(ctx.Op.Entity, record[field]))
	p.mu.Unlock()
	for _, role := range []string{"part", "complete", "abort", "held"} {
		fillPaths(record, pathsIn(vs.GetPath(session, []any{role, "fields"})), nil)
	}
	if path, ok := vs.GetPath(session, []any{"size", "part"}).(string); ok {
		size := int64(farPartSize)
		if most, whole := wholeOf(vs.GetPath(session, []any{"size", "max"})); whole {
			size = min(size, most)
		}
		fillPaths(record, []string{path}, int(size))
	}
}

func (p *partsFar) part(mock core.PartsMock, ctx *core.Context, call *farCall,
	fetchdef map[string]any) (map[string]any, error) {
	fact, complete := core.ToMapAny(call.session["part"]), core.ToMapAny(call.session["complete"])
	number, stated := wholeOf(fact["first"])
	if !stated {
		number = 1
	}
	number += call.Index
	told := call.record
	if nil != complete || nil != fact["entity"] {
		told = map[string]any{"id": core.WireText(call.record["id"]) + "-" + strconv.FormatInt(number, 10)}
	}
	fillPaths(told, pathsIn(complete["item"]), nil)
	record := map[string]any{"number": number}
	maps.Copy(record, told)
	p.mu.Lock()
	call.upload.parts[call.Index] = &farPart{record: record}
	p.mu.Unlock()

	bytes := core.ToMapAny(fact["bytes"])
	if "link" == bytes["kind"] {
		headers := mock.Linked(ctx, told)
		return mock.Respond(ctx, 200, told, map[string]any{"headers": headers}), nil
	}
	field, _ := bytes["field"].(string)
	data, etag, err := mock.FileSent(fetchdef, field)
	if nil != err {
		return nil, err
	}
	return mock.Respond(ctx, 200, told, map[string]any{"headers": p.keep(mock, call, data, etag)}), nil
}

// Takes the bytes of a part at its link. False where they are of no part.
func (p *partsFar) Takes(mock core.PartsMock, ctx *core.Context, data []byte,
	etag string) (map[string]any, bool) {
	of := heardOf(ctx)
	if nil == of {
		return nil, false
	}
	call := p.callOf(mock, ctx, of)
	if nil == call {
		return nil, true
	}
	return p.keep(mock, call, data, etag), true
}

// The last part ends an upload that no operation completes.
func (p *partsFar) keep(mock core.PartsMock, call *farCall, data []byte, etag string) map[string]any {
	complete := core.ToMapAny(call.session["complete"])
	headers := map[string]any{}
	for _, path := range pathsIn(complete["item"]) {
		if name, in := strings.CutPrefix(path, headerPath); in {
			headers[strings.ToLower(name)] = etag
		}
	}
	record := map[string]any{}
	p.mu.Lock()
	if part := call.upload.parts[call.Index]; nil != part {
		maps.Copy(record, part.record)
	}
	maps.Copy(record, headers)
	call.upload.parts[call.Index] = &farPart{record: record, data: data, here: true}
	p.mu.Unlock()
	if nil == complete && call.Index+1 == call.Count && call.Count == int64(len(p.there(call))) {
		p.join(mock, call)
		p.mu.Lock()
		delete(p.uploads, call.at)
		p.mu.Unlock()
	}
	return headers
}

func (p *partsFar) complete(mock core.PartsMock, ctx *core.Context, call *farCall) map[string]any {
	made, has := call.record, int64(len(p.there(call)))
	entity, other := vs.GetPath(call.session, []any{"complete", "entity"}).(string)
	if other {
		made = mock.RecordOr(entity, call.record[entity+"_id"])
	}
	why := ""
	if nil == made {
		why = "The mock has no " + entity + " for the upload to go to"
	}
	if has < call.Count {
		why = "The upload has " + strconv.FormatInt(has, 10) + " of its " +
			strconv.FormatInt(call.Count, 10) + " parts"
	}
	if "" != why {
		return mock.Respond(ctx, 400, nil, map[string]any{"statusText": why})
	}
	p.join(mock, call)
	p.mu.Lock()
	p.uploads[call.at] = &farUpload{ended: true}
	p.mu.Unlock()
	return mock.Respond(ctx, 200, made, nil)
}

// Gives the slot that the upload is for its file, where the mock has the record.
func (p *partsFar) join(mock core.PartsMock, call *farCall) {
	slot := core.ToMapAny(call.session["slot"])
	to, made := call.Entity, call.record
	if entity, ok := slot["entity"].(string); ok && to != entity {
		to, made = entity, mock.RecordOr(entity, call.record[entity+"_id"])
	}
	if nil == slot || nil == made {
		return
	}
	data := []byte{}
	for _, part := range p.there(call) {
		data = append(data, part.data...)
	}
	action, _ := slot["action"].(string)
	mock.Fill(to, made["id"], action, data)
}
