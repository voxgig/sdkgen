package binary

import (
	"encoding/base64"
	"encoding/hex"
	"hash"
	"io"
	"maps"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/utility"
)

const partsBuffer = 16777216

// The answers after which the same request can succeed, beside a 5xx and none.
var passingStatus = []int{408, 425, 429}

// The refusals of a completion that no list of parts explains.
var unexplained = []int{401, 403, 404, 410}

var writeOps = []string{"create", "update", "patch"}

var partHashes = []string{"md5", "sha1", "sha256", "sha512"}

// The values that the model names in braces. One alone is sent as the number it is.
var partValue = regexp.MustCompile(`\{(\w+)(:hex)?\}`)
var loneValue = regexp.MustCompile(`^\{(number|offset|size)\}$`)

var statedCount = regexp.MustCompile(`^[0-9]+$`)

var argumentKinds = []string{"params", "query", "header", "cookie"}

type checksumPlugin interface {
	Checksum(name string) hash.Hash
}

// One operation of a session, as the generated config resolves it.
type partsOp struct {
	role   string
	entity string
	op     string
	action string
	args   []string
	text   []string
	fields map[string]any
	// Of the operation that takes a part: the number of the first, and where its
	// bytes go.
	first int64
	bytes map[string]any
	// Of the completion: the argument that lists the parts, and what it holds of each.
	list string
	item any
}

// What the braces stand for: of one part, or of the whole file.
type partValues struct {
	number int64
	offset int64
	size   int64
	ranged string
	sums   map[string]hash.Hash
}

func (v *partValues) filled(text string) any {
	if lone := loneValue.FindStringSubmatch(text); nil != lone {
		return map[string]int64{"number": v.number, "offset": v.offset, "size": v.size}[lone[1]]
	}
	return partValue.ReplaceAllStringFunc(text, func(found string) string {
		name, hexed := strings.CutSuffix(strings.Trim(found, "{}"), ":hex")
		if sum := v.sums[name]; nil != sum && hexed {
			return hex.EncodeToString(sum.Sum(nil))
		} else if nil != sum {
			return base64.StdEncoding.EncodeToString(sum.Sum(nil))
		}
		return map[string]string{"number": strconv.FormatInt(v.number, 10), "range": v.ranged,
			"offset": strconv.FormatInt(v.offset, 10), "size": strconv.FormatInt(v.size, 10)}[name]
	})
}

// A count, which an API can state as text.
func countOf(value any) (int64, bool) {
	if text, ok := value.(string); ok && statedCount.MatchString(text) {
		count, err := strconv.ParseInt(text, 10, 64)
		return count, nil == err && count <= core.MaxSafeInteger
	}
	return wholeOf(value)
}

func braced(text string) bool {
	return partValue.MatchString(text)
}

// The texts of an entry that is one, or that is a list or a map of them.
func textsOf(item any) []string {
	if text, ok := item.(string); ok {
		return []string{text}
	}
	out := []string{}
	for _, key := range vs.KeysOf(item) {
		if text, ok := vs.GetProp(item, key).(string); ok {
			out = append(out, text)
		}
	}
	return out
}

func hashesIn(texts []string) []string {
	names := []string{}
	for _, text := range texts {
		for _, found := range partValue.FindAllStringSubmatch(text, -1) {
			names = append(names, found[1])
		}
	}
	return slices.DeleteFunc(slices.Clone(partHashes), func(name string) bool {
		return !slices.Contains(names, name)
	})
}

// The paths of the values that operations take from the session's record.
func recordPaths(ops []*partsOp) []string {
	out := []string{}
	for _, op := range ops {
		if nil != op {
			out = append(out, textsOf(op.fields)...)
		}
	}
	return slices.DeleteFunc(out, braced)
}

// The size of the parts that an upload has begun with, which the rest of it keeps.
func begun(state *sessionState) int64 {
	if state.resumed || 0 < state.offset {
		return state.part
	}
	return 0
}

// Whether another request can be answered otherwise: none answered this one, or
// its answer says so.
func passing(err error) bool {
	status := statusOf(err)
	return slices.Contains(passingStatus, status) || 500 <= status ||
		(status < 300 && !ownRefusal.MatchString(codeOf(err)))
}

// A value as it is compared: an entity tag without its quotes or its mark as weak.
func compared(value any) string {
	text := core.WireText(value)
	if vs.IsNode(value) {
		return text
	}
	text = strings.TrimPrefix(text, "W/")
	if 2 <= len(text) && strings.HasPrefix(text, `"`) && strings.HasSuffix(text, `"`) {
		return text[1 : len(text)-1]
	}
	return text
}

func valuesIn(record any) []string {
	out := []string{}
	for _, name := range vs.KeysOf(record) {
		value := vs.GetProp(record, name)
		out = append(out, compared(value))
		if vs.IsMap(value) {
			out = append(out, valuesIn(value)...)
		}
	}
	return out
}

// Whether a record of the API's own list is of the part that an entry names.
func lists(record any, entry any) bool {
	values := valuesIn(record)
	if !vs.IsMap(entry) {
		return slices.Contains(values, compared(entry))
	}
	return !slices.ContainsFunc(vs.KeysOf(entry), func(name string) bool {
		value, told := vs.GetProp(entry, name), vs.GetProp(record, name)
		if nil == value {
			return false
		}
		if nil == told {
			return !slices.Contains(values, compared(value))
		}
		return compared(told) != compared(value)
	})
}

// The entity that an upload is, with what the config says of its session.
type partsUpload struct {
	ctx     *core.Context
	entity  core.ProjectNameEntityBase
	state   stateHolder
	session map[string]any
	// Its key: the name in a match, and the field in a record.
	name  string
	field string
}

func uploadOf(ctx *core.Context, entity core.ProjectNameEntityBase) *partsUpload {
	fact := vs.GetPath(ctx.Config, []any{"entity", entity.GetName()})
	id := vs.GetProp(fact, "id")
	u := &partsUpload{ctx: ctx, entity: entity, state: entity.(stateHolder),
		session: core.ToMapAny(vs.GetProp(fact, "session"))}
	u.name, _ = vs.GetProp(id, "name", "id").(string)
	u.field, _ = vs.GetProp(id, "field", u.name).(string)
	return u
}

// The operation that has this role in the upload, else nil.
func (u *partsUpload) op(role string) *partsOp {
	fact := core.ToMapAny(u.session[role])
	if nil == fact {
		return nil
	}
	op := &partsOp{role: role, args: textsOf(fact["args"]), text: textsOf(fact["text"]),
		fields: core.ToMapAny(fact["fields"]), bytes: core.ToMapAny(fact["bytes"]), item: fact["item"]}
	op.entity, _ = fact["entity"].(string)
	op.op, _ = fact["op"].(string)
	op.action, _ = fact["action"].(string)
	op.list, _ = fact["list"].(string)
	first, stated := wholeOf(fact["first"])
	if !stated {
		first = 1
	}
	op.first = first
	return op
}

// The arguments of an operation's endpoints.
func (u *partsUpload) argsOf(op *partsOp) []any {
	owner := op.entity
	if "" == owner {
		owner = u.entity.GetName()
	}
	out := []any{}
	for _, point := range pointsOf(u.ctx, owner, op.op) {
		if op.action != actionOf(point) {
			continue
		}
		for _, kind := range argumentKinds {
			out = append(out, utility.DeclaredArgs(point, kind)...)
		}
	}
	return out
}

// The plain load of the entity, with those of its arguments that are kept.
func (u *partsUpload) load(keeps func(arg any) bool) *partsOp {
	op := &partsOp{role: "load", op: "load"}
	for _, arg := range u.argsOf(op) {
		if name, ok := vs.GetProp(arg, "name").(string); ok && keeps(arg) {
			op.args = append(op.args, name)
		}
	}
	return op
}

func needed(arg any) bool {
	return true == vs.GetProp(arg, "reqd")
}

// The operations of an upload, and the plain load of its entity with what that requires.
func (u *partsUpload) operations() []*partsOp {
	out := []*partsOp{}
	for _, role := range []string{"part", "complete", "abort", "held"} {
		if op := u.op(role); nil != op {
			out = append(out, op)
		}
	}
	return append(out, u.load(needed))
}

// The key of the record that an entity stands for, which its match names first.
func (u *partsUpload) key() any {
	for _, key := range []any{u.state.HeldMatch()[u.name], vs.GetProp(u.state.HeldData(), u.field)} {
		if nil != key && scalar(key) {
			return key
		}
	}
	return nil
}

// The record that an entity holds, unless its match names another.
func (u *partsUpload) record() any {
	record := u.state.HeldData()
	key := vs.GetProp(record, u.field)
	if nil == key || !scalar(key) || core.WireText(key) == core.WireText(u.key()) {
		return record
	}
	return nil
}

// The value at a path of the session's record, from the entity or else from what a load
// told. A token holds each under the whole of its path.
func (u *partsUpload) value(path string, told any) any {
	if path == u.field {
		if key := u.key(); nil != key {
			return key
		}
	}
	for _, from := range []any{u.record(), told} {
		if value := vs.GetProp(from, path, valueAt(path, from, nil)); nil != value {
			return value
		}
	}
	return nil
}

// The size of each part that the API fixes, by a number or in the session's record,
// else 0.
func (u *partsUpload) fixed(told any) int64 {
	stated := vs.GetPath(u.session, []any{"size", "part"})
	if path, ok := stated.(string); ok {
		stated = u.value(path, told)
	}
	if size, whole := countOf(stated); whole {
		return size
	}
	return 0
}

// The endpoints' arguments of one name.
func (u *partsUpload) named(op *partsOp, name string) []any {
	return slices.DeleteFunc(u.argsOf(op), func(arg any) bool { return name != vs.GetProp(arg, "name") })
}

// What the caller gave for an argument that the session leaves open. One that the
// operation requires can also stand in the record, or in what opened the upload.
func (u *partsUpload) arg(state *sessionState, op *partsOp, name string) any {
	if name == u.name {
		return u.key()
	}
	if given := u.state.HeldMatch()[name]; nil != given {
		return given
	}
	if given := state.given[name]; nil != given {
		return given
	}
	takes := u.named(op, name)
	if 0 < len(takes) && !slices.ContainsFunc(takes, needed) {
		return nil
	}
	return vs.GetProp(u.record(), name, state.sent[name])
}

// A record without its link, which is a secret that no receipt holds.
func (u *partsUpload) unlinked(op *partsOp, record any) any {
	owner := op.entity
	if "" == owner {
		owner = u.entity.GetName()
	}
	out := vs.Clone(record)
	for _, point := range pointsOf(u.ctx, owner, op.op) {
		links, _ := point["links"].([]any)
		for _, link := range links {
			paths := []string{}
			for _, name := range []string{"url", "expires", "method", "headers", "fields", "digest"} {
				paths = append(paths, textsOf(vs.GetProp(link, name))...)
			}
			for _, path := range paths {
				names := strings.Split(path, ".")
				last := len(names) - 1
				at := out
				for _, name := range names[:last] {
					at = vs.GetProp(at, name)
				}
				if at, ok := at.(map[string]any); ok {
					delete(at, names[last])
				}
			}
		}
	}
	return out
}

// An instance to run an operation of the upload on, from which the caller's entity
// learns nothing.
func (u *partsUpload) instance(op *partsOp) core.ProjectNameEntityBase {
	if "" == op.entity {
		return copyOf(u.entity)
	}
	return u.entity.(interface {
		SessionEntity(name string) core.ProjectNameEntityBase
	}).SessionEntity(op.entity)
}

// An entity whose upload goes in parts: each append is one part, run as an
// operation of its own, and the last is followed by the operation that
// completes the file.
type partsWay struct {
	*partsSending
	upload   *partsUpload
	part     *partsOp
	complete *partsOp
	most     int64
	size     int64
	// The session's record as a load told it, for what the entity does not hold.
	record any
	ready  bool
	// The hashes of the whole file, once the first append has begun them.
	sums     map[string]hash.Hash
	heard    *core.Heard
	failures int
	emptied  bool
	last     core.ProjectNameEntityBase
	// The parts that the API does not hold, and those of them that are still to go again.
	lacked []int64
	owed   []int64
}

// How far the SDK itself has counted: no request asks the API for it.
func (w *partsWay) offset() (*sessionRead, error) {
	total, _ := vs.GetPath(w.upload.session, []any{"size", "total"}).(string)
	if !w.ready {
		if err := w.plugins(); nil != err {
			return nil, err
		}
		paths := recordPaths([]*partsOp{w.part, w.complete})
		if 0 == begun(w.state) {
			paths = append(paths, textsOf(vs.GetPath(w.upload.session, []any{"size", "part"}))...)
		}
		if _, sized := w.source.SourceSize(); !sized && !w.state.hasSize {
			paths = append(paths, textsOf(vs.GetPath(w.upload.session, []any{"size", "total"}))...)
		}
		if err := w.reach(paths); nil != err {
			return nil, err
		}
		w.ready = true
	}
	read := &sessionRead{offset: w.state.offset, own: true}
	if "" != total {
		read.size, read.hasSize = countOf(w.upload.value(total, w.record))
	}
	return read, nil
}

// The size of each part but the last: the token's, the one that the API fixes, or
// one that its limits allow.
func (w *partsWay) cut(size int64, chunk int64) (int64, error) {
	part := begun(w.state)
	if 0 == part {
		part = w.upload.fixed(w.record)
	}
	if 0 == part {
		chosen, err := w.chosen(size, chunk)
		if nil != err {
			return 0, err
		}
		part = chosen
	}
	if w.most < min(part, size-w.state.offset) && !w.source.Replayable() {
		return 0, w.ctx.MakeError("binary_source_refused", "A stream is sent in parts that "+
			core.OptionPath("limit.buffer")+" ("+strconv.FormatInt(w.most, 10)+" bytes) can hold, and each "+
			"of this upload has "+strconv.FormatInt(part, 10)+": raise it, or give a source that can be "+
			"read again (bytes or a file).")
	}
	if 0 == size && slices.ContainsFunc(w.stated(), func(text string) bool {
		return strings.Contains(text, "{range}")
	}) {
		return 0, w.ctx.MakeError("binary_source_refused", "This upload states the range of each part, "+
			"and an empty file has none.")
	}
	w.size = size
	w.state.part = part
	return part, nil
}

func (w *partsWay) append(cursor *sourceCursor, offset int64, length int64, final bool) sessionSaid {
	w.heard = &core.Heard{}
	if err := w.move(cursor, offset, length, final); nil != err {
		return w.failed(err)
	}
	return sessionSaid{offset: offset + length, hasOffset: true, complete: final, hasComplete: true}
}

func (w *partsWay) move(cursor *sourceCursor, offset int64, length int64, final bool) error {
	if err := w.sum(cursor, offset); nil != err {
		return err
	}
	if 0 < length || (0 == w.size && !w.emptied && 0 == len(w.state.parts)) {
		if err := w.send(cursor, offset/w.state.part); nil != err {
			return err
		}
	} else if !cursor.again(offset) {
		if _, err := cursor.hold(offset, 0); nil != err {
			return err
		}
	}
	if final {
		return w.finish(cursor)
	}
	return nil
}

// A failure that another request can mend goes to the loop, as does a session that
// is gone. Any other ends the call, and the token stays as good as it was.
func (w *partsWay) failed(err error) sessionSaid {
	status := statusOf(err)
	link := strings.HasPrefix(codeOf(err), "binary_link_")
	if !w.heard.Sent || !(passing(err) || (!link && (404 == status || 410 == status))) {
		return sessionSaid{err: err, ends: true}
	}
	w.failures++
	return sessionSaid{err: err, after: core.HeaderValue(w.heard.Headers, "retry-after")}
}

// What the model says of one part, to its own operation and to the completion.
func (w *partsWay) stated() []string {
	out := textsOf(w.part.fields)
	if nil != w.complete {
		out = append(out, textsOf(w.complete.item)...)
	}
	return out
}

func (w *partsWay) plugins() error {
	call, texts := &core.BinaryCall{Ctx: w.ctx}, w.stated()
	if nil != w.complete {
		texts = append(texts, textsOf(w.complete.fields)...)
	}
	if 0 < len(hashesIn(texts)) && nil == w.f.plugins["digest"] {
		return w.f.inactive(call, "An upload in parts that states a hash", "digest")
	}
	if "link" == w.part.bytes["kind"] && nil == w.f.indirect() {
		return w.f.inactive(call, "An upload whose parts go to a link", "indirect")
	}
	return nil
}

// Loads the session once where the entity lacks one of these values.
func (w *partsWay) reach(paths []string) error {
	if true != w.upload.session["loads"] || !slices.ContainsFunc(paths, func(path string) bool {
		return nil == w.upload.value(path, nil)
	}) {
		return nil
	}
	load := w.upload.load(func(any) bool { return true })
	told, _, err := w.ask(load, w.args(load, nil), w.control(), nil, 0)
	if nil != err {
		return err
	}
	w.record = told.(stateHolder).HeldData()
	return nil
}

func (w *partsWay) chosen(size int64, chunk int64) (int64, error) {
	stated := core.ToMapAny(w.upload.session["size"])
	limit := func(name string, dflt int64) int64 {
		if limit, whole := wholeOf(stated[name]); whole {
			return limit
		}
		return dflt
	}
	least, multiple, most := max(limit("min", 1), 1), max(limit("multiple", 1), 1), limit("max", core.MaxSafeInteger)
	if count := limit("count", 0); 0 < count {
		least = max(least, (size+count-1)/count)
	}
	least = (least + multiple - 1) / multiple * multiple
	if least <= most/multiple*multiple {
		return min(most/multiple*multiple, max(least, chunk-chunk%multiple)), nil
	}
	if size <= most {
		return max(size, 1), nil
	}
	limits := []string{}
	for _, one := range [][3]string{{"min", "at least ", " bytes"}, {"max", "at most ", " bytes"},
		{"multiple", "a multiple of ", " bytes"}, {"count", "at most ", " of them"}} {
		if value := stated[one[0]]; nil != value {
			limits = append(limits, one[1]+core.WireText(value)+one[2])
		}
	}
	return 0, w.ctx.MakeError("binary_source_refused", "No size of a part suits a file of "+
		strconv.FormatInt(size, 10)+" bytes here: this upload takes parts of "+strings.Join(limits, ", ")+".")
}

func (w *partsWay) checksums(names []string) map[string]hash.Hash {
	digest, _ := w.f.plugins["digest"].(checksumPlugin)
	out := map[string]hash.Hash{}
	for _, name := range names {
		out[name] = digest.Checksum(name)
	}
	return out
}

// Begins the hashes of the whole file, of which another call can have sent the first parts.
func (w *partsWay) sum(cursor *sourceCursor, offset int64) error {
	if nil != w.sums {
		return nil
	}
	names := []string{}
	if nil != w.complete {
		names = hashesIn(textsOf(w.complete.fields))
	}
	w.sums = w.checksums(names)
	for _, sum := range w.sums {
		cursor.taps = append(cursor.taps, sum)
	}
	if 0 == len(names) || 0 == offset {
		return nil
	}
	return w.through(cursor.slice(0, offset), io.Discard)
}

func (w *partsWay) through(source core.BinarySourceBase, into io.Writer) error {
	reader, err := source.Open()
	if nil != err {
		return core.BinaryError(w.ctx, err)
	}
	defer reader.Close()
	_, err = io.Copy(into, reader)
	return core.BinaryError(w.ctx, err)
}

// Sends one part, from memory where it fits there. What it counts as it lands is
// set at once, so that a token taken at any time is whole.
func (w *partsWay) send(cursor *sourceCursor, index int64) error {
	state, transfer := w.state, w.transfer
	offset := index * state.part
	size := min(state.part, w.size-offset)
	end := offset + size
	w.heard = &core.Heard{}
	var piece core.BinarySourceBase = cursor.slice(offset, size)
	if size <= w.most {
		data, err := cursor.hold(offset, size)
		if nil != err {
			return err
		}
		piece = &core.BinarySource{Data: data, Name: w.source.SourceName(), Type: w.source.SourceType()}
	}
	values := &partValues{number: w.part.first + index, offset: offset, size: size,
		sums: w.checksums(hashesIn(w.stated())), ranged: "bytes " + strconv.FormatInt(offset, 10) + "-" +
			strconv.FormatInt(end-1, 10) + "/" + strconv.FormatInt(w.size, 10)}
	if 0 < len(values.sums) {
		into := []io.Writer{}
		for _, sum := range values.sums {
			into = append(into, sum)
		}
		if err := w.through(piece, io.MultiWriter(into...)); nil != err {
			return err
		}
	}
	transfer.Part, transfer.HasPart = values.number, true
	transfer.Count, transfer.Total, transfer.HasTotal = state.offset, w.size, true
	transfer.Attempt = 1 + w.failures
	transfer.Report(true)

	told, _, err := w.ask(w.part, w.args(w.part, values), w.control(), piece, index)
	if nil != err {
		return err
	}
	var entry any
	if nil != w.complete && "" != w.complete.list {
		if entry, err = w.entry(values); nil != err {
			return err
		}
	}
	if state.offset < end {
		sum, err := cursor.settled(end)
		if nil != err {
			return err
		}
		state.offset, state.hasOffset, state.sha256 = end, true, sum
	}
	if nil != entry {
		for int64(len(state.parts)) <= index {
			state.parts = append(state.parts, nil)
		}
		state.parts[index] = entry
	}
	transfer.HasPart = false
	w.last = told
	w.emptied = 0 == w.size
	return nil
}

// What the completion will list of the part that has just been answered.
func (w *partsWay) entry(values *partValues) (any, error) {
	item, record := w.complete.item, w.heard.Record
	lacks := func(what string) error {
		return sessionConflict(w.ctx, "answered part "+strconv.FormatInt(values.number, 10)+" without "+
			what+", which the completion lists")
	}
	at := func(path string) (any, error) {
		value := valueAt(path, record, w.heard.Headers)
		if braced(path) {
			value = values.filled(path)
		}
		if nil == value {
			return nil, lacks("its " + path)
		}
		return value, nil
	}
	if path, ok := item.(string); ok {
		return at(path)
	}
	if nil == item && nil == record {
		return nil, lacks("a record")
	}
	if nil == item {
		return w.upload.unlinked(w.part, record), nil
	}
	out := map[string]any{}
	for _, name := range vs.KeysOf(item) {
		path, _ := vs.GetProp(item, name).(string)
		value, err := at(path)
		if nil != err {
			return nil, err
		}
		out[name] = value
	}
	return out, nil
}

// What an operation is given: what found the upload, then what the model names.
func (w *partsWay) args(op *partsOp, values *partValues) map[string]any {
	out := map[string]any{}
	for _, name := range op.args {
		if value := w.upload.arg(w.state, op, name); nil != value {
			out[name] = value
		}
	}
	for name, text := range op.fields {
		text, _ := text.(string)
		value := any(nil)
		if nil != values && braced(text) {
			value = values.filled(text)
		} else {
			value = w.upload.value(text, w.record)
		}
		if nil != value && slices.Contains(op.text, name) {
			value = core.WireText(value)
		}
		if nil != value {
			out[name] = value
		}
	}
	return out
}

// Runs an operation of the upload on an instance of its own, with a part's bytes
// where it takes one, and hears what it was answered.
func (w *partsWay) ask(op *partsOp, args map[string]any, control map[string]any,
	piece core.BinarySourceBase, index int64) (core.ProjectNameEntityBase, any, error) {
	told := w.upload.instance(op)
	choice := map[string]any{}
	if "" != op.action {
		choice["$action"] = op.action
	}
	w.heard = control["heard"].(*core.Heard)
	w.heard.Of = &core.HeardOf{Entity: w.entity.GetName(), Key: w.upload.key(), Role: op.role,
		Index: index, Count: w.count()}
	given := maps.Clone(args)
	maps.Copy(given, choice)
	if nil == piece {
		answer, err := core.RunBinaryOp(told, op.op, given, control)
		return told, answer, err
	}
	transfer := w.f.transfer(&core.BinaryCall{Direction: "write"}, nil, nil)
	transfer.Total, transfer.HasTotal = piece.SourceSize()
	if "link" == op.bytes["kind"] {
		filed := &core.Filed{Op: "update", Action: op.action}
		if slices.Contains(writeOps, op.op) {
			filed.Op = op.op
		}
		slot, _ := op.bytes["slot"].(string)
		call := &core.BinaryCall{Entity: told, Ctx: w.ctx, Slot: slot, Op: op.op, Direction: "write",
			Select: choice, Filed: filed, Parts: true}
		err := w.f.indirect().Write(w.gctx, w.f, call, piece, map[string]any{"args": args}, control, transfer)
		return told, nil, err
	}
	field, form := op.bytes["field"].(string)
	if !form {
		field = "$body"
	}
	given[field] = piece
	control["transfer"] = transfer
	answer, err := core.RunBinaryOp(told, op.op, given, control)
	return told, answer, err
}

// How many parts the file has. An empty one is a part.
func (w *partsWay) count() int64 {
	part := max(1, w.state.part)
	return max(1, (w.size+part-1)/part)
}

func (w *partsWay) control() map[string]any {
	out := w.f.innerControl(w.gctx, w.ctx, w.ctrl)
	delete(out, "paging")
	out["throw"], out["heard"] = true, &core.Heard{}
	if explain := w.ctrl["explain"]; nil != explain {
		out["explain"] = explain
	}
	return out
}

// The end of the upload: its completion where it has one, else its last part.
func (w *partsWay) finish(cursor *sourceCursor) error {
	told, ends := w.last, w.part
	if nil != w.complete {
		told, ends = nil, w.complete
	}
	for nil != w.complete && nil == told {
		for 0 < len(w.owed) {
			if err := w.send(cursor, w.owed[0]); nil != err {
				return err
			}
			w.owed = w.owed[1:]
		}
		done, err := w.completed()
		if nil != err {
			err = w.lack(cursor, err)
		}
		if nil != err {
			return err
		}
		told = done
	}
	w.state.answer = w.entity
	if "" != ends.entity && nil != w.complete {
		w.state.answer = told
	}
	if "" == ends.entity && nil != told {
		match := map[string]any{}
		maps.Copy(match, w.upload.state.HeldMatch())
		if key := w.upload.key(); nil != key {
			match[w.upload.name] = key
		}
		w.upload.state.Hold(told.(stateHolder).HeldData(), match)
	}
	return nil
}

// An API that still puts the parts together says when to ask again.
func (w *partsWay) completed() (core.ProjectNameEntityBase, error) {
	options, _ := w.f.options["session"].(map[string]any)
	attempts := core.NumericOption(options["attempts"], sessionAttempts, 1)
	args := w.args(w.complete, &partValues{size: w.size, sums: w.sums})
	if "" != w.complete.list {
		args[w.complete.list] = append([]any{}, w.state.parts...)
	}
	for asked := int64(1); ; asked++ {
		told, _, err := w.ask(w.complete, args, w.control(), nil, 0)
		if nil != err {
			return nil, err
		}
		wait, stated := utility.RetryAfterMs(core.HeaderValue(w.heard.Headers, "retry-after"),
			time.Now().UnixMilli())
		if 202 != w.heard.Status || !stated {
			return told, nil
		}
		if attempts <= asked {
			err := sessionConflict(w.ctx, "holds every part, and the API still works on them: "+
				"send again later, with the token, to ask it once more")
			err.(*core.ProjectNameError).Status = w.heard.Status
			return nil, err
		}
		w.f.pause(w.ctx, wait, w.gctx)
	}
}

// A completion that was refused goes again after the parts that the API's own list
// lacks. Without one, or where it lacks none, the refusal stands.
func (w *partsWay) lack(cursor *sourceCursor, refusal error) error {
	heard, status := w.heard, statusOf(refusal)
	if status < 400 || 500 <= status || passing(refusal) || slices.Contains(unexplained, status) {
		return refusal
	}
	if 0 < len(w.lacked) {
		return w.incomplete(refusal, "also after they were sent again")
	}
	held := w.upload.op("held")
	if nil == held {
		return refusal
	}
	records, err := w.listed(held)
	if nil != err && w.heard.Sent && passing(err) {
		return err
	}
	w.heard = heard
	if nil != err {
		return refusal
	}
	lacked := []int64{}
	for index := int64(0); index < w.count(); index++ {
		var entry any = w.part.first + index
		if "" != w.complete.list {
			entry = vs.GetProp(w.state.parts, index)
		}
		if !slices.ContainsFunc(records, func(record any) bool { return lists(record, entry) }) {
			lacked = append(lacked, index)
			w.lacked = append(w.lacked, w.part.first+index)
		}
	}
	if 0 == len(lacked) {
		return refusal
	}
	if slices.ContainsFunc(lacked, func(index int64) bool { return !cursor.again(index * w.state.part) }) {
		return w.incomplete(refusal, "and the source, a stream, cannot give them again")
	}
	w.owed = lacked
	return nil
}

// The API's own list of the parts. Each page holds one at least, which bounds how
// many are asked for.
func (w *partsWay) listed(held *partsOp) ([]any, error) {
	paging, control, args := map[string]any{}, w.control(), w.args(held, nil)
	control["paging"] = paging
	records := []any{}
	for asked := int64(0); asked < w.count(); asked++ {
		told, answer, err := w.ask(held, args, control, nil, 0)
		if nil != err {
			return nil, err
		}
		page, many := answer.([]any)
		if !many {
			page = []any{told}
		}
		for _, one := range page {
			records = append(records, one.(core.Entity).Data())
		}
		if true != paging["hasMore"] {
			break
		}
	}
	return records, nil
}

func (w *partsWay) incomplete(refusal error, why string) error {
	numbers := []string{}
	for _, number := range w.lacked {
		numbers = append(numbers, strconv.FormatInt(number, 10))
	}
	status := statusOf(refusal)
	err := w.ctx.MakeError("binary_parts_incomplete", "The API does not hold these parts of the "+
		"upload: "+strings.Join(numbers, ", ")+". It refused to complete it (HTTP "+strconv.Itoa(status)+
		"), "+why+".")
	err.Status, err.Cause = status, refusal
	return err
}

// The body of the session-parts plugin, as the feature reads it.
type partsBody struct{}

func init() {
	parts = partsBody{}
}

func (partsBody) Way(to *partsSending) *sessionWay {
	upload := uploadOf(to.ctx, to.entity)
	way := &partsWay{partsSending: to, upload: upload, part: upload.op("part"),
		complete: upload.op("complete"), heard: &core.Heard{},
		most: core.NumericOption(core.Option(to.ctx, core.OPTION["limit.buffer"]), partsBuffer, 0)}
	return &sessionWay{ctx: to.ctx, call: "send()", signals: true, cut: way.cut, offset: way.offset,
		append: way.append}
}

// An upload begins with a create, or goes on with the record that a load finds, and
// its other operations take what either was given, but for the key of that call.
func (partsBody) Found(ctx *core.Context, state *sessionState) *sessionState {
	entity, ok := ctx.Entity.(core.ProjectNameEntityBase)
	if !ok || nil == ctx.Op || ("create" != ctx.Op.Name && "load" != ctx.Op.Name) || "" != actionOf(ctx.Point) {
		return state
	}
	u := uploadOf(ctx, entity)
	of, key := "", vs.GetProp(ctx.Result.Resdata, u.field)
	if nil != key && scalar(key) {
		of = core.WireText(key)
	}
	given, keys := map[string]any{}, []string{}
	if nil != ctx.Spec {
		maps.Copy(given, ctx.Spec.Params)
	}
	for _, kind := range []string{"query", "header", "cookie"} {
		for _, arg := range utility.CallArgs(ctx, kind) {
			if strings.EqualFold(keyHeader(ctx), arg.Wire) {
				keys = append(keys, arg.Name)
			}
			if nil != arg.Val && scalar(arg.Val) {
				given[arg.Name] = arg.Val
			}
		}
	}
	maps.DeleteFunc(given, func(name string, value any) bool {
		return nil == value || !scalar(value) || slices.Contains(keys, name)
	})
	if "create" == ctx.Op.Name {
		// A match from before this create would name another record.
		if match := u.state.HeldMatch(); "" != of && nil != match[u.name] {
			match = maps.Clone(match)
			match[u.name] = key
			u.state.Hold(u.state.HeldData(), match)
		}
		sent := map[string]any{}
		for _, op := range u.operations() {
			for _, name := range op.args {
				if value := ctx.Reqdata[name]; nil != value && !slices.Contains(keys, name) {
					sent[name] = value
				}
			}
		}
		return &sessionState{of: of, given: given, sent: sent}
	}
	if "" != of && "" != state.of && of != state.of {
		return &sessionState{of: of, given: given}
	}
	if "" == state.of {
		state.of = of
	}
	found := map[string]any{}
	maps.Copy(found, state.given)
	maps.Copy(found, given)
	state.given = found
	return state
}

// The count of an upload is that of one record: an entity that stands for another
// begins afresh.
func (partsBody) Counted(entity core.ProjectNameEntityBase, ctx *core.Context,
	state *sessionState) *sessionState {
	of := ""
	if key := uploadOf(ctx, entity).key(); nil != key {
		of = core.WireText(key)
	}
	if "" != of && "" != state.of && of != state.of {
		return &sessionState{of: of}
	}
	if "" == state.of {
		state.of = of
	}
	return state
}

// What another client needs to go on: all that the operations take from this entity.
func (partsBody) Token(entity core.ProjectNameEntityBase, ctx *core.Context,
	state *sessionState) (map[string]any, any) {
	u := uploadOf(ctx, entity)
	ops, key, match := u.operations(), u.key(), map[string]any{}
	for _, op := range ops {
		for _, name := range op.args {
			match[name] = u.arg(state, op, name)
		}
	}
	for _, path := range recordPaths(ops) {
		match[path] = u.value(path, nil)
	}
	match[u.name] = key
	maps.Copy(match, matchOf(entity))
	maps.DeleteFunc(match, func(_ string, value any) bool { return nil == value || !scalar(value) })

	token := map[string]any{"match": match, "offset": state.offset}
	size, sized := state.size, state.hasSize
	if path, ok := vs.GetPath(u.session, []any{"size", "total"}).(string); ok && !sized {
		size, sized = countOf(u.value(path, nil))
	}
	if sized {
		token["size"] = size
	}
	if "" != state.sha256 {
		token["sha256"] = state.sha256
	}
	part := state.part
	if 0 == part {
		part = u.fixed(nil)
	}
	if 0 < part {
		token["part"] = part
	}
	if nil != state.parts {
		token["parts"] = vs.Clone(state.parts)
	}
	return token, key
}

// The entity that a token stands for. Its match takes what found the upload alone, so
// that a value of the record fills no argument that happens to have its name.
func (body partsBody) Resume(entity core.ProjectNameEntityBase, ctx *core.Context, token map[string]any,
	state *sessionState, invalid func(why string) error) (core.Entity, *sessionState, any, error) {
	refused := func(why string) (core.Entity, *sessionState, any, error) {
		return nil, nil, nil, invalid(why)
	}
	u := uploadOf(ctx, entity)
	part, whole := wholeOf(token["part"])
	if nil != token["part"] && !(whole && 0 < part) {
		return refused("holds a size of its parts that is no whole number above 0")
	}
	sent, whole := int64(0), state.hasSize && state.offset == state.size
	if 0 < part {
		sent = (state.offset + part - 1) / part
		whole = whole || 0 == state.offset%part
	} else {
		whole = 0 == state.offset
	}
	if !whole {
		return refused("holds an offset that no part ends at")
	}
	parts, isList := token["parts"].([]any)
	if nil != token["parts"] && (!isList || slices.Contains(parts, nil)) {
		return refused("holds parts that are no list of what each was answered")
	}
	held := int64(len(parts))
	empty := isList && state.hasSize && 0 == state.size && 0 < part && 1 == held
	complete := u.op("complete")
	if listed := nil != complete && "" != complete.list; (isList || listed) && sent != held && !empty {
		return refused("holds another number of parts than its offset says")
	}

	ops := u.operations()
	recorded := recordPaths(ops)
	for _, op := range ops {
		for _, name := range op.args {
			if 0 == len(u.named(op, name)) {
				recorded = append(recorded, name)
			}
		}
	}
	match := core.ToMapAny(token["match"])
	next := entity.Make().(core.ProjectNameEntityBase)
	next.Data(match)
	found := maps.Clone(match)
	maps.DeleteFunc(found, func(name string, _ any) bool {
		return name != u.name && slices.Contains(recorded, name)
	})
	next.Match(found)
	state.part = part
	if isList {
		state.parts = vs.Clone(parts).([]any)
	}
	return next, body.Counted(next, ctx, state), uploadOf(ctx, next).key(), nil
}

func (partsBody) Far() core.PartsFar {
	return &partsFar{uploads: map[string]*farUpload{}}
}
