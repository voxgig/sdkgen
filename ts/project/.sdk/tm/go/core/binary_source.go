package core

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"reflect"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"

	vs "github.com/voxgig/struct"

	"GOMODULE/core/session"
)

// What every source answers: its size when known, whether it can be read
// again for another attempt, and a fresh reader of its content. A source
// serialised anywhere is described, never copied, and never names a path.
// The methods use standard types alone, so a plugin's source satisfies this
// without importing core: Go's config imports the plugins.
type BinarySourceBase interface {
	SourceKind() string
	SourceName() string
	SourceType() string
	SourceSize() (int64, bool)
	Replayable() bool
	Spent() bool
	Open() (io.ReadCloser, error)
	// Its content from an offset, for one attempt: a source that cannot be
	// read again skips to it, once.
	OpenAt(offset int64) (io.ReadCloser, error)
}

// File content a caller hands the SDK, held as given. A string is content,
// sent encoded as UTF-8: nothing here reads a path.
type BinarySource struct {
	Data []byte
	Name string
	Type string
}

func (s *BinarySource) Size() int {
	return len(s.Data)
}

func (s *BinarySource) SourceKind() string { return "bytes" }
func (s *BinarySource) SourceName() string { return s.Name }
func (s *BinarySource) SourceType() string { return s.Type }
func (s *BinarySource) Replayable() bool   { return true }
func (s *BinarySource) Spent() bool        { return false }

func (s *BinarySource) SourceSize() (int64, bool) {
	return int64(len(s.Data)), true
}

func (s *BinarySource) Open() (io.ReadCloser, error) {
	return s.OpenAt(0)
}

func (s *BinarySource) OpenAt(offset int64) (io.ReadCloser, error) {
	if offset < 0 || int64(len(s.Data)) < offset {
		offset = int64(len(s.Data))
	}
	return io.NopCloser(bytes.NewReader(s.Data[offset:])), nil
}

// A source serialised anywhere is described, never copied.
func (s *BinarySource) MarshalJSON() ([]byte, error) {
	return json.Marshal(DescribeSource(s))
}

func (s *BinarySource) String() string {
	desc, _ := s.MarshalJSON()
	return "BinarySource " + string(desc)
}

func (s *BinarySource) GoString() string {
	return s.String()
}

func DescribeSource(src BinarySourceBase) map[string]any {
	desc := map[string]any{"binary$": src.SourceKind()}
	if size, known := src.SourceSize(); known {
		desc["size"] = size
	}
	if "" != src.SourceType() {
		desc["type"] = src.SourceType()
	}
	return desc
}

// What a write was handed, as a source; nil for a bare reader.
func SourceOf(value any) BinarySourceBase {
	if src, ok := AsAnySource(value); ok {
		return src
	}
	switch value.(type) {
	case []byte, string:
		return BinaryMaker{}.Bytes(value, nil)
	}
	return nil
}

// A client's source constructors, the file at a link, and the end of an upload
// session. Those beyond bytes are plugins' of the active binary feature.
type BinaryMaker struct {
	client *ProjectNameSDK
}

func (BinaryMaker) Bytes(data any, opts map[string]any) *BinarySource {
	src := &BinarySource{Data: ToBytes(data)}
	if name, ok := opts["name"].(string); ok {
		src.Name = name
	}
	if mtype, ok := opts["type"].(string); ok {
		src.Type = mtype
	}
	return src
}

// A reader of bytes or strings, read once as it is sent.
func (m BinaryMaker) Stream(stream any, opts map[string]any) (BinarySourceBase, error) {
	return m.make("stream plugin", "stream", stream, opts)
}

// A file named in the caller's code; the fs plugin alone reads it.
func (m BinaryMaker) Path(path string, opts map[string]any) (BinarySourceBase, error) {
	return m.make("fs plugin", "path", path, opts)
}

// The file at a URL the caller holds. Options: method, headers, type, digest,
// expires, and session, the kind of upload session that the URL opens.
func (m BinaryMaker) Link(url string, opts map[string]any) (BinaryFar, error) {
	seam, ctx := m.active()
	if nil != seam {
		if far := seam.Far(); nil != far {
			return far(ctx, url, opts)
		}
	}
	return nil, inactivePlugin(ctx, "indirect plugin", "link")
}

// Ends the upload session that a slot's token names, with what it holds.
func (m BinaryMaker) Abort(gctx context.Context, token any, ctrl map[string]any) error {
	seam, ctx := m.active()
	if nil != seam {
		if abort := seam.Abort(); nil != abort {
			return abort(gctx, ctx, token, ctrl)
		}
	}
	return inactivePlugin(ctx, "indirect plugin", "abort")
}

func (m BinaryMaker) active() (BinarySeam, *Context) {
	if nil == m.client {
		return nil, nil
	}
	return m.client.binarySeam, m.client.rootctx
}

func (m BinaryMaker) make(plugin string, kind string, value any,
	opts map[string]any) (BinarySourceBase, error) {
	seam, ctx := m.active()
	var source func(*Context, any, map[string]any) (BinarySourceBase, error)
	if nil != seam {
		source = seam.Source(kind)
	}
	if nil == source {
		return nil, inactivePlugin(ctx, plugin, kind)
	}
	return source(ctx, value, opts)
}

func inactivePlugin(ctx *Context, plugin string, kind string) error {
	return NewProjectNameError("binary_feature_inactive", "client.Binary."+
		strings.ToUpper(kind[:1])+kind[1:]+"() needs the binary feature's "+plugin+
		", which this SDK does not have active.", ctx)
}

// An error a plugin raises names its own code; it becomes the SDK's error.
// A platform error under it is named by its errno alone, and kept unseen.
func BinaryError(ctx *Context, err error) error {
	coded, ok := err.(interface{ BinaryCode() string })
	if !ok {
		return err
	}
	msg := err.Error()
	var cause error
	if caused, ok := err.(interface{ BinaryCause() error }); ok && nil != caused.BinaryCause() {
		cause = caused.BinaryCause()
		msg += " (" + ErrorName(cause) + ")."
	}
	made := NewProjectNameError(coded.BinaryCode(), msg, ctx)
	made.Cause = cause
	return made
}

// A source of any kind, the bytes source included.
func AsAnySource(value any) (BinarySourceBase, bool) {
	if src, ok := AsSource(value); ok {
		return src, true
	}
	src, ok := value.(BinarySourceBase)
	return src, ok && !isNil(src)
}

// The slot and direction a binary handle moves bytes in, and, with the
// binary feature, what it moved: plain data plus the feature's functions.
// A read without the feature leaves its bytes in Bytes.
type Transfer struct {
	Slot        string
	Direction   string
	Count       int64
	Total       int64
	HasTotal    bool
	Attempt     int
	Status      int
	Range       *BinaryRange
	IfMatch     string
	IfNoneMatch string
	AcceptWhole bool
	// The number of the part under way, where a file goes in parts.
	Part    int64
	HasPart bool
	// A save's resume: the validator its request names in If-Range, the
	// token it continues, whether a final failure keeps its partial, and
	// whether its last answer restarted the file.
	IfRange     string
	ResumeFrom  map[string]any
	KeepPartial bool
	Restarted   *bool
	// A Stream() hands its body to the caller once the headers arrive: the
	// record has no byte count.
	Streamed   bool
	ReprDigest string
	Info       map[string]any
	Bytes      []byte
	Receive    func(ctx *Context, response *Response) error
	// The progress report due now, or nil. Its numbers are taken here; run,
	// it calls the caller.
	Tick func(final bool) func()
	// A stream() read's chunks, taken after the operation completes, and
	// what releases its body unread.
	Chunks func() ([]byte, error)
	Cancel func()
	// The binary feature that made the record, by identity: nothing else
	// keeps a record alive.
	Owner any
	// An upload session's run: the dialect's headers out, the answer's back.
	Session *SessionStep
	// Sends a request again while the API is still making its file.
	Ready func(ctx *Context, method string, ask func() (any, error)) (any, error)
	Waits int

	// "link" where the call is one run of the operation that hands a link out,
	// and the file goes within it. Held says that nothing has to be asked for.
	Via      string
	Filed    *Filed
	Held     bool
	Linking  func(point map[string]any) bool
	Before   func(ctx *Context)
	Answered func(ctx *Context) error
	Again    func(ctx *Context, headers map[string]any) (any, error)
	Source   BinarySourceBase
	// What the link declares of the file, and the link as data.
	Media  string
	Digest *FileDigest
	Stated map[string]any

	// The record of one request at a link's URL, which its fetch definition
	// carries. It never changes, since an attempt given up on reads it still.
	Leg    bool
	Link   map[string]any
	Append bool
	Names  []string

	leg atomic.Pointer[Transfer]
}

type Filed struct {
	Op     string
	Action string
}

// A SHA-256 or SHA-512 of a whole file, in base64.
type FileDigest struct {
	Algorithm string
	Value     string
}

// The request at a link's URL that is on its way, for a wrapper that rebuilt
// the fetch definition without its record. Nil once none is.
func (t *Transfer) SetLeg(leg *Transfer) {
	t.leg.Store(leg)
}

// Its link is a secret.
func (t *Transfer) MarshalJSON() ([]byte, error) {
	shown := map[string]any{"slot": t.Slot, "direction": t.Direction, "count": t.Count,
		"attempt": t.Attempt, "status": t.Status}
	if t.HasTotal {
		shown["total"] = t.Total
	}
	if "" != t.Via {
		shown["via"] = t.Via
	}
	return json.Marshal(shown)
}

// One offset read or append of an upload session.
type SessionStep struct {
	Dialect string
	Phase   string
	Headers map[string]string
	// The answer's headers, names lowercased.
	Answer map[string]string
}

// An upload session's driver: def is the entity's session fact, ctx its own context.
type BinarySessions interface {
	// Answers the entity, or the one that an upload in parts completes.
	SessionSend(gctx context.Context, entity ProjectNameEntityBase, ctx *Context, def map[string]any,
		source any, opts, ctrl map[string]any) (Entity, error)
	SessionToken(entity ProjectNameEntityBase, ctx *Context, def map[string]any) (map[string]any, error)
	SessionResume(entity ProjectNameEntityBase, ctx *Context, def map[string]any, token any) (Entity, error)
}

// One run of the entity's own operation, by name.
func RunBinaryCall(call *BinaryCall, args map[string]any, ctrl map[string]any) (any, error) {
	return RunBinaryOp(call.Entity, call.Op, args, ctrl)
}

func RunBinaryOp(entity ProjectNameEntityBase, opname string, args map[string]any,
	ctrl map[string]any) (any, error) {
	switch opname {
	case "load":
		return entity.Load(args, ctrl)
	case "create":
		return entity.Create(args, ctrl)
	case "update":
		return entity.Update(args, ctrl)
	case "patch":
		return entity.Patch(args, ctrl)
	case "list":
		return entity.List(args, ctrl)
	case "remove":
		return entity.Remove(args, ctrl)
	}
	return UnsupportedOp(opname, entity.GetName())
}

// One range: a start and a length, or the last bytes.
type BinaryRange struct {
	Start  int64
	Length int64
	Last   int64
}

func (r *BinaryRange) Header() string {
	if 0 < r.Last {
		return "bytes=-" + strconv.FormatInt(r.Last, 10)
	}
	return "bytes=" + strconv.FormatInt(r.Start, 10) + "-" + strconv.FormatInt(r.Start+r.Length-1, 10)
}

func (t *Transfer) due(final bool) func() {
	if nil == t || nil == t.Tick {
		return nil
	}
	return t.Tick(final)
}

// Makes the progress report that is due.
func (t *Transfer) Report(final bool) {
	if report := t.due(final); nil != report {
		report()
	}
}

// What an entity's handle hands the binary feature.
type BinaryCall struct {
	Entity    ProjectNameEntityBase
	Ctx       *Context
	Slot      string
	Op        string
	Direction string
	Select    map[string]any
	// Set where a link moves the bytes: the call that would move them directly.
	Filed *Filed
	// The bytes are one part of an upload, for which a link is always asked.
	Parts bool
}

type BinaryFar interface {
	Bytes(gctx context.Context, opts, ctrl map[string]any) ([]byte, error)
	Put(gctx context.Context, source any, opts, ctrl map[string]any) (BinaryFar, error)
	Stream(gctx context.Context, opts, ctrl map[string]any) (BinaryReader, error)
	Open(gctx context.Context, opts, ctrl map[string]any) (BinaryReader, error)
	Pipe(gctx context.Context, sink any, opts, ctrl map[string]any) (BinaryFar, error)
	Save(gctx context.Context, path string, opts, ctrl map[string]any) (BinaryFar, error)
	SaveInto(gctx context.Context, dir string, opts, ctrl map[string]any) (BinaryFar, error)
	Info() (map[string]any, error)
	Token() (map[string]any, error)
}

// A download as it arrives, with what the server said of it.
type BinaryReader interface {
	io.ReadCloser
	Info() map[string]any
}

// The active binary feature, as a client holds it. A context.Context cancels its call.
type BinarySeam interface {
	Bytes(gctx context.Context, call *BinaryCall, opts, ctrl map[string]any) ([]byte, error)
	Put(gctx context.Context, call *BinaryCall, source any, opts, ctrl map[string]any) error
	Stream(gctx context.Context, call *BinaryCall, opts, ctrl map[string]any) (BinaryReader, error)
	Pipe(gctx context.Context, call *BinaryCall, sink any, opts, ctrl map[string]any) error
	Save(gctx context.Context, call *BinaryCall, path string, opts, ctrl map[string]any) error
	SaveInto(gctx context.Context, call *BinaryCall, dir string, opts, ctrl map[string]any) error
	// Where a slot's bytes move, as its link states it; none of them moves.
	Link(gctx context.Context, call *BinaryCall, opts, ctrl map[string]any) (map[string]any, error)
	Info(entity any, slot string) map[string]any
	Token(entity any, slot string) map[string]any
	// What an active plugin adds to the client's Binary, nil without it.
	Source(kind string) func(ctx *Context, value any, opts map[string]any) (BinarySourceBase, error)
	Far() func(ctx *Context, url string, opts map[string]any) (BinaryFar, error)
	Abort() func(gctx context.Context, ctx *Context, token any, ctrl map[string]any) error
	// What a dialect puts on the wire at a session's URL, nil without its plugin.
	Spoken(dialect any) *session.Link
	// The far end of uploads in parts, nil without their plugin.
	PartsFar() PartsFar
}

// A body that streams from its sources, read part by part per attempt. Only
// a source of the binary feature's plugins makes one.
type BodyPlan struct {
	Parts []any
	Type  string

	mu      sync.Mutex
	readers []*planReader
	failure error
	// The attempt whose reads count: one after its request changes nothing.
	attempt int
}

// What a source failed with while the transport read it, else nil.
func (p *BodyPlan) Failure() error {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.failure
}

func (p *BodyPlan) Size() (int64, bool) {
	var size int64
	for _, part := range p.Parts {
		if src, ok := part.(BinarySourceBase); ok {
			n, known := src.SourceSize()
			if !known {
				return 0, false
			}
			size += n
		} else if data, ok := part.([]byte); ok {
			size += int64(len(data))
		}
	}
	return size, true
}

func (p *BodyPlan) Replayable() bool {
	for _, part := range p.Parts {
		if src, ok := part.(BinarySourceBase); ok && !src.Replayable() {
			return false
		}
	}
	return true
}

func (p *BodyPlan) Spent() bool {
	for _, part := range p.Parts {
		if src, ok := part.(BinarySourceBase); ok && src.Spent() {
			return true
		}
	}
	return false
}

func (p *BodyPlan) MarshalJSON() ([]byte, error) {
	desc := map[string]any{"binary$": "stream"}
	if size, known := p.Size(); known {
		desc["size"] = size
	}
	if "" != p.Type {
		desc["type"] = p.Type
	}
	return json.Marshal(desc)
}

// One attempt's body, at constant memory: every chunk of its sources is counted
// into the transfer, not those of a form around them, and a source's failure is
// kept for the transport to report.
func (p *BodyPlan) Open(ctx *Context) io.ReadCloser {
	transfer := ctx.Transfer
	p.mu.Lock()
	defer p.mu.Unlock()
	p.attempt++
	if nil != transfer {
		transfer.Attempt++
		transfer.Count = 0
	}
	reader := &planReader{plan: p, attempt: p.attempt, ctx: ctx, transfer: transfer}
	p.readers = append(p.readers, reader)
	return reader
}

// ReadOut reads to the end, or until the signal: a reader that waits is left
// to its caller to close.
func ReadOut(signal context.Context, reader io.Reader) error {
	if nil == signal {
		signal = context.Background()
	}
	ended := make(chan error, 1)
	go func() {
		_, err := io.Copy(io.Discard, reader)
		ended <- err
	}()
	select {
	case err := <-ended:
		return err
	case <-signal.Done():
		return signal.Err()
	}
}

// Once a request ends, every reader opened for it is closed, and a source
// no reader reached is let go: a caller's stream is closed, read or not.
func (p *BodyPlan) Release() {
	p.mu.Lock()
	p.attempt++
	readers := p.readers
	p.readers = nil
	p.mu.Unlock()
	for _, reader := range readers {
		reader.Close()
	}
	for _, part := range p.Parts {
		if releaser, ok := part.(interface{ Release() }); ok {
			releaser.Release()
		}
	}
}

type planReader struct {
	plan     *BodyPlan
	attempt  int
	ctx      *Context
	transfer *Transfer
	mu       sync.Mutex
	at       int
	current  io.Reader
	closer   io.Closer
	closed   bool
}

func (r *planReader) Read(buf []byte) (int, error) {
	for {
		r.mu.Lock()
		current, sourced, closed := r.current, nil != r.closer, r.closed
		r.mu.Unlock()
		if closed {
			return 0, io.ErrClosedPipe
		}
		if nil != current {
			n, err := current.Read(buf)
			if 0 < n && sourced {
				r.count(n)
			}
			if io.EOF == err {
				r.closeCurrent()
				if 0 < n {
					return n, nil
				}
				continue
			}
			if nil != err {
				return n, r.fail(err)
			}
			return n, nil
		}
		if len(r.plan.Parts) <= r.at {
			return 0, io.EOF
		}
		part := r.plan.Parts[r.at]
		r.at++
		if src, ok := part.(BinarySourceBase); ok {
			rc, err := src.Open()
			if nil != err {
				return 0, r.fail(err)
			}
			r.mu.Lock()
			if r.closed {
				r.mu.Unlock()
				rc.Close()
				return 0, io.ErrClosedPipe
			}
			r.current, r.closer = rc, rc
			r.mu.Unlock()
		} else if data, ok := part.([]byte); ok && 0 < len(data) {
			r.mu.Lock()
			r.current = bytes.NewReader(data)
			r.mu.Unlock()
		}
	}
}

func (r *planReader) count(n int) {
	if nil == r.transfer {
		return
	}
	var report func()
	r.live(func() {
		r.transfer.Count += int64(n)
		report = r.transfer.due(false)
	})
	// Outside the lock, so a caller's callback that waits never holds up the call.
	if nil != report {
		report()
	}
}

func (r *planReader) fail(err error) error {
	failure := BinaryError(r.ctx, err)
	r.live(func() { r.plan.failure = failure })
	return failure
}

func (r *planReader) live(change func()) {
	r.plan.mu.Lock()
	defer r.plan.mu.Unlock()
	if r.attempt == r.plan.attempt {
		change()
	}
}

func (r *planReader) closeCurrent() {
	r.mu.Lock()
	closer := r.closer
	r.current, r.closer = nil, nil
	r.mu.Unlock()
	if nil != closer {
		closer.Close()
	}
}

func (r *planReader) Close() error {
	r.mu.Lock()
	r.closed = true
	r.mu.Unlock()
	r.closeCurrent()
	return nil
}

// An encoder's answer: the body and the content type it was encoded for.
type Encoded struct {
	Type string
	Body any
}

// The body codecs an SDK was generated with; an absent codec is nil.
type Codec struct {
	Form      func(ctx *Context, data any, lifted map[string]any) (*Encoded, error)
	Multipart func(ctx *Context, data any, lifted map[string]any) (*Encoded, error)
	Raw       func(ctx *Context) error
}

// The bytes source: content held in memory.
func AsSource(value any) (*BinarySource, bool) {
	switch src := value.(type) {
	case *BinarySource:
		return src, nil != src
	case BinarySource:
		return &src, true
	}
	return nil, false
}

func IsBytes(value any) bool {
	_, ok := value.([]byte)
	return ok
}

func IsStream(value any) bool {
	_, ok := value.(io.Reader)
	return ok
}

func ToBytes(value any) []byte {
	switch v := value.(type) {
	case []byte:
		return v
	case string:
		return []byte(v)
	case nil:
		return []byte{}
	}
	return []byte(ItemText(value))
}

// A plain value as the text of a form pair or a multipart part. A map is
// compact JSON with its keys sorted, as encoding/json writes every map.
func ItemText(value any) string {
	switch v := value.(type) {
	case string:
		return v
	case bool:
		return strconv.FormatBool(v)
	case int, int8, int16, int32, int64, uint, uint8, uint16, uint32, uint64:
		return fmt.Sprint(v)
	case float32, float64:
		return numberText(reflect.ValueOf(v))
	case json.Number:
		return v.String()
	}
	var out bytes.Buffer
	enc := json.NewEncoder(&out)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(value); err != nil {
		return fmt.Sprint(value)
	}
	return strings.TrimSuffix(out.String(), "\n")
}

// A float as JavaScript writes it: an exponent only below 0.000001 and from 1e21 on.
func numberText(num reflect.Value) string {
	bits := num.Type().Bits()
	mant, exp, _ := strings.Cut(strconv.FormatFloat(num.Float(), 'e', -1, bits), "e")
	if at, _ := strconv.Atoi(exp); at < -6 || 20 < at {
		return fmt.Sprintf("%se%+d", mant, at)
	}
	return strconv.FormatFloat(num.Float()+0, 'f', -1, bits)
}

// One value a form or multipart body carries, under its name.
type BodyItem struct {
	Name   string
	Field  map[string]any
	Value  any
	Binary bool
}

// A list the caller passed, whatever its element type; bytes are one value.
func listItems(value any) ([]any, bool) {
	if list, ok := value.([]any); ok {
		return list, true
	}
	rv := reflect.ValueOf(value)
	if !rv.IsValid() || (reflect.Slice != rv.Kind() && reflect.Array != rv.Kind()) ||
		reflect.Uint8 == rv.Type().Elem().Kind() {
		return nil, false
	}
	out := make([]any, rv.Len())
	for i := range out {
		out[i] = rv.Index(i).Interface()
	}
	return out, true
}

func isNil(value any) bool {
	if nil == value {
		return true
	}
	rv := reflect.ValueOf(value)
	switch rv.Kind() {
	case reflect.Map, reflect.Ptr, reflect.Slice, reflect.Interface, reflect.Func, reflect.Chan:
		return rv.IsNil()
	}
	return false
}

// DeepPair is a name in brackets with its value.
type DeepPair struct {
	Name  string
	Value any
}

// DeepPairs is a value as the pairs that brackets send: a map's under each name,
// a list's under [] where every item is plain, else under its position. A nil
// sends nothing, and a value with a text of its own stays one.
func DeepPairs(name string, value any) []DeepPair {
	if isNil(value) {
		return nil
	}
	if !holdsItems(value) {
		return []DeepPair{{name, value}}
	}
	items := vs.Items(value)
	nested := vs.IsMap(value) || slices.ContainsFunc(items, func(item [2]any) bool { return holdsItems(item[1]) })
	pairs := []DeepPair{}
	for _, item := range items {
		at := ""
		if nested {
			at, _ = item[0].(string)
		}
		pairs = append(pairs, DeepPairs(name+"["+at+"]", item[1])...)
	}
	return pairs
}

// The values a form or multipart body carries, in wire order: the fields the
// model declares, in its order, then any other key of the data, in code point
// order. A list repeats its field per item, or is one value joined by the
// field's `join`; an absent or nil value sends nothing.
func BodyItems(body any, data any, lifted map[string]any) []BodyItem {
	fields := []map[string]any{}
	if bm, ok := body.(map[string]any); ok {
		if fl, ok := bm["fields"].([]any); ok {
			for _, f := range fl {
				if fm, ok := f.(map[string]any); ok {
					if _, named := fm["name"].(string); named {
						fields = append(fields, fm)
					}
				}
			}
		}
	}
	plain, _ := data.(map[string]any)
	if nil == plain {
		plain = map[string]any{}
	}

	declared := map[string]map[string]any{}
	names := []string{}
	for _, field := range fields {
		name := field["name"].(string)
		if _, seen := declared[name]; seen {
			continue
		}
		declared[name] = field
		_, inData := plain[name]
		_, inLifted := lifted[name]
		if inData || inLifted {
			names = append(names, name)
		}
	}
	rest := []string{}
	for key := range plain {
		if _, ok := declared[key]; !ok {
			rest = append(rest, key)
		}
	}
	sort.Strings(rest)
	names = append(names, rest...)

	items := []BodyItem{}
	for _, name := range names {
		field := declared[name]
		if nil == field {
			field = map[string]any{"name": name}
		}
		value, inLifted := lifted[name]
		if !inLifted {
			value = plain[name]
		}
		file := true == field["binary"]
		if isNil(value) {
			continue
		}
		if "deepObject" == field["style"] {
			for _, pair := range DeepPairs(name, value) {
				items = append(items, BodyItem{pair.Name, field, pair.Value, file})
			}
		} else if list, ok := listItems(value); ok {
			join, joined := field["join"].(string)
			if !file && joined {
				texts := []string{}
				for _, item := range list {
					if !isNil(item) {
						texts = append(texts, ItemText(item))
					}
				}
				items = append(items, BodyItem{name, field, strings.Join(texts, join), file})
			} else {
				for _, item := range list {
					if !isNil(item) {
						items = append(items, BodyItem{name, field, item, file})
					}
				}
			}
		} else {
			items = append(items, BodyItem{name, field, value, file})
		}
	}
	return items
}

const binaryMaxDepth = 32

// The dotted path of the first source in a value, if one is there.
func SourceAt(value any) (string, bool) {
	at, found := sourceAt(value, 0, map[nodeKey]bool{})
	return strings.Join(at, "."), found
}

func sourceAt(value any, depth int, seen map[nodeKey]bool) ([]string, bool) {
	if settled(value) || binaryMaxDepth <= depth {
		return nil, false
	}
	if _, ok := AsAnySource(value); ok {
		return nil, true
	}
	if IsStream(value) {
		return nil, false
	}
	rv := reflect.ValueOf(value)
	for reflect.Ptr == rv.Kind() || reflect.Interface == rv.Kind() {
		if rv.IsNil() {
			return nil, false
		}
		rv = rv.Elem()
	}
	switch rv.Kind() {
	case reflect.Map:
		if rv.IsNil() || met(seen, rv) {
			return nil, false
		}
		names := []string{}
		byname := map[string]any{}
		for iter := rv.MapRange(); iter.Next(); {
			if item := iter.Value().Interface(); !settled(item) {
				name := vs.Stringify(iter.Key().Interface())
				names = append(names, name)
				byname[name] = item
			}
		}
		sort.Strings(names)
		for _, name := range names {
			if at, found := sourceAt(byname[name], depth+1, seen); found {
				return append([]string{name}, at...), true
			}
		}
	case reflect.Slice, reflect.Array:
		if reflect.Slice == rv.Kind() && (rv.IsNil() || met(seen, rv)) {
			return nil, false
		}
		for i := 0; i < rv.Len(); i++ {
			if at, found := sourceAt(rv.Index(i).Interface(), depth+1, seen); found {
				return append([]string{strconv.Itoa(i)}, at...), true
			}
		}
	}
	return nil, false
}

// Whether a walk has read this map or list already. It has from now on.
func met(seen map[nodeKey]bool, rv reflect.Value) bool {
	key := nodeKey{rv.Type(), rv.Pointer(), rv.Len()}
	again := seen[key]
	seen[key] = true
	return again
}
