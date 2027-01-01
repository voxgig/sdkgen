package binary

import (
	"context"
	"crypto/sha256"
	"encoding"
	"encoding/base64"
	"encoding/json"
	"errors"
	"hash"
	"io"
	"maps"
	"math"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/utility"
)

// The plugin that speaks each dialect.
var sessionPlugins = map[string]string{"tus": "session-tus", "ietf": "session-rufh",
	"graph": "session-graph", "google": "session-google"}

func sessionPlugin(dialect any) string {
	name, _ := dialect.(string)
	return sessionPlugins[name]
}

// An upload in parts is reached by its entity's operations alone, and never at a link.
const partsDialect = "parts"
const partsName = "session-parts"

const sessionChunk = 8388608

const sessionAttempts = 5

const sessionTokenKind = "session"

// The least a server may hold an append to while more than that is left.
const appendFloor = 1024

var sessionDigest = regexp.MustCompile(`^[A-Za-z0-9+/]{43}=$`)

// The SDK's own refusals, which another request would meet again.
var ownRefusal = regexp.MustCompile(`^(?:binary|cost|fetch|hmac|spec|url)_`)

// Begins the path of a value that stands in a header of the answer.
const headerPath = "header:"

// A session dialect, as the feature reads its plugin: the methods alone, over
// header maps with lowercased names.
type sessionDialect interface {
	Dialect() string
	OffsetHeaders() map[string]string
	AppendHeaders(offset int64, length int64, last bool) map[string]string
	OffsetOf(headers map[string]string) (n int64, stated bool, fits bool)
	SizeOf(headers map[string]string) (n int64, stated bool, fits bool)
}

type sessionLimits interface {
	LimitOf(headers map[string]string) (int64, bool)
}

type sessionSignals interface {
	CompleteOf(headers map[string]string) (complete bool, stated bool)
}

type sessionDef struct {
	dialect string
	append  string
	offset  string
}

// How the loop reaches a session. The call is what its messages name; signals
// says whether the dialect tells when an upload is complete. Each append but
// the last is a multiple of grain, and none is over most, where they are set;
// full says that the dialect has no empty append, and cut is the way's own say
// in the size of each append but the last.
type sessionWay struct {
	ctx     *core.Context
	call    string
	signals bool
	grain   int64
	most    int64
	full    bool
	cut     func(size int64, chunk int64) (int64, error)
	offset  func() (*sessionRead, error)
	append  func(cursor *sourceCursor, offset int64, length int64, final bool) sessionSaid
	// Told of each offset that the loop goes on from, where it is set.
	keep func(state *sessionState)
}

// What an append's answer says of the session: its refusal as err, and as
// after the time that the refusal asks to wait. A refusal that ends the upload is
// one that another append would meet again.
type sessionSaid struct {
	offset      int64
	hasOffset   bool
	unfit       bool
	complete    bool
	hasComplete bool
	err         error
	after       string
	ends        bool
}

func sessionDefOf(def map[string]any) sessionDef {
	out := sessionDef{offset: "load"}
	out.dialect, _ = def["dialect"].(string)
	out.append, _ = def["append"].(string)
	if offset, ok := def["offset"].(string); ok && "" != offset {
		out.offset = offset
	}
	return out
}

// What the SDK knows of one session: where the create said it is, and how
// far it has gone. It lives on its entity instance, as a slot's info does,
// and goes when the instance does.
type sessionState struct {
	location  string
	origin    string
	size      int64
	hasSize   bool
	offset    int64
	hasOffset bool
	sha256    string
	resumed   bool
	refused   int
	// What Send() resolved to, once an upload in parts is complete.
	answer core.Entity
	// The record that such an upload is, the arguments that found it, and what of
	// the body that opened it another operation requires as well; then the size of
	// each part but the last, and what the completion lists of each.
	of    string
	given map[string]any
	sent  map[string]any
	part  int64
	parts []any
}

type sessionHolder interface {
	BinarySession() any
	SetBinarySession(state any)
}

func sessionStateOf(entity any) *sessionState {
	holder, ok := entity.(sessionHolder)
	if !ok {
		return &sessionState{}
	}
	state, ok := holder.BinarySession().(*sessionState)
	if !ok || nil == state {
		state = &sessionState{}
		holder.SetBinarySession(state)
	}
	return state
}

// The body of the plugin for uploads in parts stands in this package, as the
// indirect plugin's does, and for the same reason. Nil where the SDK is generated
// without it.
type partsPlugin interface {
	Way(to *partsSending) *sessionWay
	// The state of the entity that an operation has just answered.
	Found(ctx *core.Context, state *sessionState) *sessionState
	// The state of the record that the entity stands for now.
	Counted(entity core.ProjectNameEntityBase, ctx *core.Context, state *sessionState) *sessionState
	// What resumes the upload, and its key.
	Token(entity core.ProjectNameEntityBase, ctx *core.Context, state *sessionState) (map[string]any, any)
	Resume(entity core.ProjectNameEntityBase, ctx *core.Context, token map[string]any, state *sessionState,
		invalid func(why string) error) (core.Entity, *sessionState, any, error)
	Far() core.PartsFar
}

var parts partsPlugin

func (f *BinaryFeature) parts() partsPlugin {
	if nil == f.plugins[partsName] {
		return nil
	}
	return parts
}

// One Send() of an upload in parts, as its plugin is handed it.
type partsSending struct {
	f        *BinaryFeature
	gctx     context.Context
	ctx      *core.Context
	entity   core.ProjectNameEntityBase
	state    *sessionState
	source   core.BinarySourceBase
	transfer *core.Transfer
	ctrl     map[string]any
}

// A whole number within a safe integer, at least 0; JSON's numbers are float64.
func wholeOf(value any) (int64, bool) {
	switch v := value.(type) {
	case int:
		return int64(v), 0 <= v
	case int64:
		return v, 0 <= v && v <= core.MaxSafeInteger
	case int32:
		return int64(v), 0 <= v
	case float64:
		if math.IsNaN(v) || math.IsInf(v, 0) || v != math.Trunc(v) || v < 0 || core.MaxSafeInteger < v {
			return 0, false
		}
		return int64(v), true
	}
	return 0, false
}

func scalar(value any) bool {
	switch value.(type) {
	case nil, string, bool, int, int32, int64, float32, float64, json.Number:
		return true
	}
	return false
}

func statusOf(err error) int {
	var coded *core.ProjectNameError
	if errors.As(err, &coded) {
		return coded.Status
	}
	return -1
}

func codeOf(err error) string {
	var coded *core.ProjectNameError
	if errors.As(err, &coded) {
		return coded.Code
	}
	return ""
}

// sent says that the file's last bytes went to the session before.
func sessionGone(ctx *core.Context, status int, sent bool) error {
	why := ""
	if sent {
		why = " The last bytes of the file had been sent to it, so the file may have arrived."
	}
	err := ctx.MakeError("binary_session_expired", "The upload session is gone (HTTP "+
		strconv.Itoa(status)+"): it expired or was abandoned; open a new one."+why)
	err.Status = status
	return err
}

func sessionConflict(ctx *core.Context, why string) error {
	err := ctx.MakeError("binary_session_conflict", "The session "+why+".")
	err.Status = 409
	return err
}

func sessionUnfit(ctx *core.Context) error {
	return sessionConflict(ctx, "answered no offset that can be read, or an offset or a length "+
		"that does not fit a safe integer")
}

func sessionSpent(ctx *core.Context) error {
	return ctx.MakeError("binary_source_spent", "A stream source is read once: an append that "+
		"failed after its bytes left cannot be sent again. Send a source that can be read again "+
		"(bytes or a file) to resume.")
}

func originOf(u *url.URL) string {
	scheme := strings.ToLower(u.Scheme)
	host := strings.ToLower(u.Hostname())
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	if port := u.Port(); "" != port && !("http" == scheme && "80" == port) &&
		!("https" == scheme && "443" == port) {
		host += ":" + port
	}
	return scheme + "://" + host
}

// The URL is on an origin the entity's operations go to: the client's base, or
// a server one of them declares.
func ownOrigin(ctx *core.Context, entity string, u *url.URL) bool {
	entities, _ := ctx.Config["entity"].(map[string]any)
	ops, _ := core.ToMapAny(entities[entity])["op"].(map[string]any)
	origins := []any{}
	for _, op := range ops {
		points, _ := core.ToMapAny(op)["points"].([]any)
		for _, point := range points {
			servers, _ := core.ToMapAny(point)["servers"].([]any)
			for _, server := range servers {
				filled, _ := utility.ServerUrl(ctx, server)
				origins = append(origins, filled)
			}
		}
	}
	return utility.ApiOrigin(ctx, u.String(), map[string]any{"origins": origins})
}

func (f *BinaryFeature) hosts() []string {
	out := []string{}
	hosts, _ := f.options["hosts"].([]any)
	for _, h := range hosts {
		if s, ok := h.(string); ok && "" != strings.TrimSpace(s) {
			out = append(out, strings.ToLower(strings.TrimSpace(s)))
		}
	}
	return out
}

// The API's own origin, or a host the hosts option names.
func (f *BinaryFeature) reachable(own bool, u *url.URL) bool {
	if own {
		return true
	}
	for _, h := range f.hosts() {
		if h == strings.ToLower(u.Hostname()) || h == strings.ToLower(u.Host) {
			return true
		}
	}
	return false
}

func sessionHeaders(headers map[string]any) map[string]string {
	out := map[string]string{}
	for key := range headers {
		out[strings.ToLower(key)] = core.HeaderValue(headers, key)
	}
	return out
}

// A running SHA-256 of a source's bytes from its start: `base` holds the
// bytes the server has acknowledged, `run` those read in order beyond them.
type prefix struct {
	base  hash.Hash
	run   hash.Hash
	at    int64
	runAt int64
}

func newPrefix() *prefix {
	return &prefix{base: sha256.New(), run: sha256.New()}
}

func cloneHash(h hash.Hash) hash.Hash {
	out := sha256.New()
	if state, err := h.(encoding.BinaryMarshaler).MarshalBinary(); nil == err {
		out.(encoding.BinaryUnmarshaler).UnmarshalBinary(state)
	}
	return out
}

func (p *prefix) feed(at int64, chunk []byte) {
	if at <= p.runAt && p.runAt < at+int64(len(chunk)) {
		p.run.Write(chunk[p.runAt-at:])
		p.runAt = at + int64(len(chunk))
	}
}

// The digest moves to a stated offset; false when the bytes up to it cannot
// be read again.
func (p *prefix) settle(c *sourceCursor, offset int64) (bool, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if offset == p.at {
		p.run, p.runAt = cloneHash(p.base), offset
		return true, nil
	}
	if offset != p.runAt {
		if !c.replayable() {
			return false, nil
		}
		from := p.at
		if offset < p.at {
			from = 0
		}
		if 0 == from {
			p.run = sha256.New()
		} else {
			p.run = cloneHash(p.base)
		}
		p.runAt = from
		rc, err := c.source.OpenAt(from)
		if nil != err {
			return false, core.BinaryError(c.ctx, err)
		}
		n, err := io.CopyN(p.run, rc, offset-from)
		rc.Close()
		p.runAt += n
		if nil != err && io.EOF != err {
			return false, core.BinaryError(c.ctx, err)
		}
		if offset != p.runAt {
			return false, nil
		}
	}
	p.base = cloneHash(p.run)
	p.at = offset
	return true, nil
}

func (p *prefix) digest() string {
	return base64.StdEncoding.EncodeToString(p.base.Sum(nil))
}

// The bytes of a source from an offset, one attempt each. A source that can
// be read again opens there afresh; a stream is read once, by every slice in
// turn, and is spent the moment a slice it fed fails. A transport may read a
// body after its answer: what a closed slice reads is dropped under the lock.
type sourceCursor struct {
	mu     sync.Mutex
	ctx    *core.Context
	source core.BinarySourceBase
	prefix *prefix
	// Each takes every byte once and in order, however often it is read.
	taps   []hash.Hash
	tapped int64
	held   *heldAppend
	reader io.ReadCloser
	at     int64
	failed bool
}

type heldAppend struct {
	at    int64
	bytes []byte
}

func (c *sourceCursor) replayable() bool {
	return c.source.Replayable()
}

func (c *sourceCursor) slice(start int64, length int64) *sliceSource {
	return &sliceSource{cursor: c, start: start, length: length}
}

func (c *sourceCursor) open(start int64, length int64) (io.ReadCloser, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.replayable() {
		rc, err := c.source.OpenAt(start)
		if nil != err {
			return nil, err
		}
		return &sliceReader{cursor: c, inner: rc, own: true, at: start, left: length}, nil
	}
	if nil == c.reader && !c.failed {
		rc, err := c.source.OpenAt(start)
		if nil != err {
			return nil, err
		}
		c.reader, c.at = rc, start
	}
	if c.failed || start != c.at {
		return nil, sessionSpent(c.ctx)
	}
	return &sliceReader{cursor: c, inner: c.reader, at: start, left: length}, nil
}

// The bytes of one append, which are kept until those of another are asked for.
func (c *sourceCursor) hold(start int64, length int64) ([]byte, error) {
	if held := c.held; nil != held && start == held.at && length == int64(len(held.bytes)) {
		c.mu.Lock()
		defer c.mu.Unlock()
		if nil != c.prefix {
			c.prefix.feed(start, held.bytes)
		}
		return held.bytes, nil
	}
	c.held = nil
	data := make([]byte, length)
	if 0 < length {
		rc, err := c.open(start, length)
		if nil == err {
			_, err = io.ReadFull(rc, data)
			rc.Close()
		}
		if nil != err {
			return nil, core.BinaryError(c.ctx, err)
		}
	}
	c.held = &heldAppend{at: start, bytes: data}
	return data, nil
}

// Whether an append from this offset can be made again.
func (c *sourceCursor) again(at int64) bool {
	return c.replayable() || (nil != c.held &&
		(at == c.held.at || at == c.held.at+int64(len(c.held.bytes))))
}

// The digest of the bytes before an offset, for as long as one can be kept.
func (c *sourceCursor) settled(at int64) (string, error) {
	if nil == c.prefix {
		return "", nil
	}
	kept, err := c.prefix.settle(c, at)
	if nil != err {
		return "", err
	}
	if !kept {
		c.mu.Lock()
		defer c.mu.Unlock()
		c.prefix = nil
		return "", nil
	}
	return c.prefix.digest(), nil
}

// Told under the lock of what is read.
func (c *sourceCursor) feed(at int64, chunk []byte) {
	if nil != c.prefix {
		c.prefix.feed(at, chunk)
	}
	if end := at + int64(len(chunk)); at <= c.tapped && c.tapped < end {
		for _, tap := range c.taps {
			tap.Write(chunk[c.tapped-at:])
		}
		c.tapped = end
	}
}

// No append reads a source that declares no bytes: what it gives is seen here.
func (c *sourceCursor) checkEmpty(gctx context.Context) error {
	if size, known := c.source.SourceSize(); !known || 0 != size {
		return nil
	}
	slice, err := c.open(0, 0)
	if nil == err {
		err = core.ReadOut(gctx, slice.(*sliceReader).inner)
		slice.Close()
	}
	if nil != err && nil != gctx.Err() {
		return c.ctx.MakeError("request_aborted", "request aborted")
	}
	return core.BinaryError(c.ctx, err)
}

func (c *sourceCursor) spend() {
	c.mu.Lock()
	c.failed = true
	c.mu.Unlock()
}

// The caller's source is let go: its reader closed, and a stream never read
// released.
func (c *sourceCursor) release() {
	c.mu.Lock()
	reader := c.reader
	c.reader = nil
	c.failed = true
	c.mu.Unlock()
	if nil != reader {
		reader.Close()
	}
	if releaser, ok := c.source.(interface{ Release() }); ok {
		releaser.Release()
	}
}

type sliceReader struct {
	cursor *sourceCursor
	inner  io.ReadCloser
	own    bool
	at     int64
	left   int64
	closed bool
}

func (r *sliceReader) Read(buf []byte) (int, error) {
	c := r.cursor
	c.mu.Lock()
	closed, left := r.closed, r.left
	c.mu.Unlock()
	if closed {
		return 0, io.ErrClosedPipe
	}
	if 0 == left {
		return 0, io.EOF
	}
	if int64(len(buf)) > left {
		buf = buf[:left]
	}
	n, err := r.inner.Read(buf)
	c.mu.Lock()
	if r.closed {
		c.mu.Unlock()
		return 0, io.ErrClosedPipe
	}
	if 0 < n {
		c.feed(r.at, buf[:n])
		r.at += int64(n)
		r.left -= int64(n)
		if !r.own {
			c.at += int64(n)
		}
	}
	left = r.left
	c.mu.Unlock()
	if io.EOF == err && 0 < left {
		return n, c.ctx.MakeError("binary_source_refused", "The source ended "+
			strconv.FormatInt(left, 10)+" bytes before the size the session was given.")
	}
	if nil != err && io.EOF != err {
		return n, core.BinaryError(c.ctx, err)
	}
	if io.EOF == err && 0 < n {
		return n, nil
	}
	return n, err
}

func (r *sliceReader) Close() error {
	r.cursor.mu.Lock()
	already := r.closed
	r.closed = true
	r.cursor.mu.Unlock()
	if r.own && !already {
		return r.inner.Close()
	}
	return nil
}

// One append's share of a source. It has no Release of its own, so a
// request that ends never lets the caller's stream go between appends.
type sliceSource struct {
	cursor *sourceCursor
	start  int64
	length int64
}

func (s *sliceSource) SourceKind() string        { return "bytes" }
func (s *sliceSource) SourceName() string        { return s.cursor.source.SourceName() }
func (s *sliceSource) SourceType() string        { return s.cursor.source.SourceType() }
func (s *sliceSource) SourceSize() (int64, bool) { return s.length, true }
func (s *sliceSource) Replayable() bool          { return s.cursor.replayable() }
func (s *sliceSource) Spent() bool               { return false }

func (s *sliceSource) Open() (io.ReadCloser, error) {
	return s.cursor.open(s.start, s.length)
}

func (s *sliceSource) OpenAt(offset int64) (io.ReadCloser, error) {
	if offset < 0 || s.length < offset {
		offset = s.length
	}
	return s.cursor.open(s.start+offset, s.length-offset)
}

func (s *sliceSource) MarshalJSON() ([]byte, error) {
	return json.Marshal(core.DescribeSource(s))
}

// What a session says of itself. Its offset is the SDK's own where the SDK counted
// it, which says nothing of a lost answer.
type sessionRead struct {
	offset      int64
	size        int64
	hasSize     bool
	limit       int64
	hasLimit    bool
	complete    bool
	hasComplete bool
	own         bool
}

// The last append's answer completes the upload unless it says
// Upload-Complete: ?0; one that states the whole size without the field
// counts as complete.
func lastConfirms(signals bool, confirms bool, stated bool) bool {
	return !signals || !stated || confirms
}

// What speaks a session's dialect: for an upload in parts its plugin's body.
func (f *BinaryFeature) speaks(ctx *core.Context, sd sessionDef, what string) (sessionDialect, partsPlugin, error) {
	name := sessionPlugins[sd.dialect]
	if partsDialect == sd.dialect {
		name = partsName
		if plugin := f.parts(); nil != plugin {
			return nil, plugin, nil
		}
	} else if dialect, ok := f.plugins[name].(sessionDialect); ok {
		return dialect, nil, nil
	}
	if "" == name {
		name = "session"
	}
	return nil, nil, ctx.MakeError("binary_feature_inactive", what+" needs the binary feature's "+name+
		" plugin, which this SDK does not have active.")
}

// An upload in parts counts for itself, and its plugin says of which record.
func countedState(plugin partsPlugin, entity core.ProjectNameEntityBase, ctx *core.Context) *sessionState {
	state := sessionStateOf(entity)
	if nil == plugin {
		return state
	}
	state = plugin.Counted(entity, ctx, state)
	entity.(sessionHolder).SetBinarySession(state)
	return state
}

// SessionSend sends a whole source through a session entity's operations,
// from the offset the server holds, until the server holds every byte.
func (f *BinaryFeature) SessionSend(gctx context.Context, entity core.ProjectNameEntityBase,
	ctx *core.Context, def map[string]any, source any, opts, ctrl map[string]any) (core.Entity, error) {
	if nil == gctx {
		gctx = context.Background()
	}
	sd := sessionDefOf(def)
	dialect, plugin, err := f.speaks(ctx, sd, "send()")
	if nil != err {
		return nil, err
	}
	if !optBool(f.options, "write", true) {
		return nil, f.denied(ctx, "write")
	}

	state := countedState(plugin, entity, ctx)
	if "" != state.location {
		u, err := url.Parse(state.location)
		if nil != err || !f.reachable(originOf(u) == state.origin, u) {
			return nil, ctx.MakeError("binary_redirect_refused", "The upload session is on another origin, "+
				"which no append reaches unless the binary feature's hosts option names it.")
		}
	}

	src := core.SourceOf(source)
	if nil == src {
		return nil, ctx.MakeError("binary_source_refused", "Send() takes bytes, a string or a source "+
			"built by client.Binary.")
	}
	if nil != state.answer {
		(&sourceCursor{ctx: ctx, source: src}).release()
		return state.answer, nil
	}
	transfer := f.transfer(&core.BinaryCall{Direction: "write"}, nil, ctrl)
	var way *sessionWay
	if nil != plugin {
		way = plugin.Way(&partsSending{f: f, gctx: gctx, ctx: ctx, entity: entity, state: state,
			source: src, transfer: transfer, ctrl: ctrl})
	} else {
		way = f.entityWay(gctx, entity, ctx, sd, dialect, ctrl)
	}
	if err := f.drive(gctx, way, state, src, transfer, opts); nil != err {
		return nil, err
	}
	transfer.Report(true)
	if nil != state.answer {
		return state.answer, nil
	}
	return entity, nil
}

// Sends a source to a session, however it is reached, and lets the source go.
func (f *BinaryFeature) drive(gctx context.Context, way *sessionWay, state *sessionState,
	source core.BinarySourceBase, transfer *core.Transfer, opts map[string]any) error {
	cursor := &sourceCursor{ctx: way.ctx, source: source}
	defer cursor.release()
	return f.sessionLoop(gctx, way, state, cursor, transfer, opts)
}

// The transfer is the whole upload's: what it has moved is what was acknowledged.
func (f *BinaryFeature) sessionLoop(gctx context.Context, way *sessionWay, state *sessionState,
	cursor *sourceCursor, transfer *core.Transfer, opts map[string]any) error {
	ctx := way.ctx
	if 0 != state.refused {
		return sessionConflict(ctx, "ended with HTTP "+strconv.Itoa(state.refused)+
			" and takes no more bytes: open a new one")
	}
	options, _ := f.options["session"].(map[string]any)
	attempts := core.NumericOption(options["attempts"], sessionAttempts, 1)
	chunk := core.NumericOption(opts["chunk"], core.NumericOption(options["chunk"], sessionChunk, 1), 1)

	// Whether the session may hold the file's last bytes: they were sent to it.
	tail := state.hasSize && state.hasOffset && 0 < state.size && state.size == state.offset
	read := func() (*sessionRead, error) {
		told, err := way.offset()
		if status := statusOf(err); nil != err && (404 == status || 410 == status) {
			return nil, sessionGone(ctx, status, tail)
		}
		return told, err
	}

	first, err := read()
	if nil != err {
		return err
	}
	known := []int64{}
	if n, ok := wholeOf(opts["size"]); ok {
		known = append(known, n)
	}
	if n, ok := cursor.source.SourceSize(); ok {
		known = append(known, n)
	}
	if state.hasSize {
		known = append(known, state.size)
	}
	if first.hasSize {
		known = append(known, first.size)
	}
	if 0 == len(known) {
		return ctx.MakeError("binary_source_refused", way.call+" needs the size of what it sends: "+
			"give a source that knows it, or the size option.")
	}
	size := known[0]
	for _, n := range known {
		if n != size {
			if state.resumed {
				return ctx.MakeError("binary_resume_invalid", "The source is not the file the session "+
					"holds: their sizes differ.")
			}
			return ctx.MakeError("binary_source_refused", "The source's size, the size option and the "+
				"session's size do not agree.")
		}
	}
	if size < first.offset {
		return sessionConflict(ctx, "answered an offset past the size of the upload")
	}
	if first.hasLimit {
		if first.limit < appendFloor && first.limit < size-first.offset {
			return sessionConflict(ctx, "limits an append to "+strconv.FormatInt(first.limit, 10)+
				" bytes, below the least this SDK sends ("+strconv.Itoa(appendFloor)+")")
		}
		chunk = min(chunk, first.limit)
	}
	grain := max(1, way.grain)
	if 0 < way.most {
		chunk = min(chunk, way.most)
	}
	if nil == way.cut {
		chunk = max(grain, chunk-chunk%grain)
	} else if chunk, err = way.cut(size, chunk); nil != err {
		return err
	}
	state.size, state.hasSize = size, true

	if err := sessionVerify(ctx, state, cursor, first.offset); nil != err {
		return err
	}
	if err := cursor.checkEmpty(gctx); nil != err {
		return err
	}
	way.kept(state)

	offset := first.offset
	acked := offset
	sent := offset
	attempt := 1
	var failures, rewinds int64
	complete := false
	var refusal error
	counted := func() {
		transfer.Count, transfer.Total, transfer.HasTotal, transfer.Attempt = offset, size, true, attempt
	}

	// An offset the server states: whole, within what was sent and the size;
	// one behind what it acknowledged is a rewind, which no later success
	// forgives.
	stated := func(told int64) (int64, error) {
		if told < 0 || size < told || max(sent, acked) < told {
			return 0, sessionConflict(ctx, "answered an offset past the bytes sent or the size of the upload")
		}
		if told < acked {
			rewinds++
			if attempts <= rewinds {
				return 0, sessionConflict(ctx, "moved its offset back behind bytes it had acknowledged, "+
					"more often than the attempts option allows")
			}
		}
		acked = max(acked, told)
		return told, nil
	}
	// The server's word completes an upload at its last byte, and refuses one before it.
	judge := func(said bool) error {
		if said && offset < size {
			return sessionConflict(ctx, "marked the upload complete before its last byte")
		}
		complete = offset == size && (!way.signals || said)
		return nil
	}
	settle := func(at int64) error {
		digest, err := cursor.settled(at)
		if nil != err {
			return err
		}
		offset = at
		state.offset, state.hasOffset, state.sha256 = at, true, digest
		way.kept(state)
		return nil
	}
	reread := func() error {
		again, err := read()
		if nil != err {
			return err
		}
		told, err := stated(again.offset)
		if nil != err {
			return err
		}
		if err := settle(told); nil != err {
			return err
		}
		if err := judge(again.hasComplete && again.complete); nil != err {
			return err
		}
		tail = offset == size || (again.own && tail)
		return nil
	}
	confirmed := func() error {
		if err := reread(); nil != err {
			return err
		}
		if !complete {
			return sessionConflict(ctx, "did not confirm the upload complete")
		}
		return nil
	}
	if err := judge(first.hasComplete && first.complete); nil != err {
		return err
	}

	for !complete {
		length := min(chunk, size-offset)
		if 0 == length && way.full {
			if nil != refusal {
				return refusal
			}
			return sessionConflict(ctx, "holds the whole file and has not completed it")
		}
		end := offset + length
		final := end == size
		before := tail
		tail = tail || final
		sent = max(sent, end)
		said := way.append(cursor, offset, length, final)
		if err := said.err; nil != err {
			if said.ends || "request_aborted" == codeOf(err) || nil != gctx.Err() {
				return err
			}
			status := statusOf(err)
			// The upload is whole, and what it was for refused it: no append changes that.
			if 400 <= status && said.complete {
				state.refused = status
				return err
			}
			if 404 == status || 410 == status {
				return sessionGone(ctx, status, before)
			}
			if !cursor.again(offset) {
				cursor.spend()
				if "binary_source_spent" == codeOf(err) {
					return err
				}
				return sessionSpent(ctx)
			}
			failures++
			attempt++
			if attempts <= failures {
				return err
			}
			refusal = nil
			if 400 <= status {
				refusal = err
			}
			f.sessionWait(gctx, ctx, status, said.after)
			if err := reread(); nil != err {
				return err
			}
			continue
		}

		if said.unfit {
			return sessionUnfit(ctx)
		}
		moved, told := said.offset, said.hasOffset
		// An answer that says only whether the upload is complete took the whole append.
		if !told && !final && said.hasComplete {
			moved, told = end, true
		}
		if !told {
			if !(way.signals && final) {
				return sessionConflict(ctx, "answered an append without the offset it reached")
			}
			if !said.complete {
				if err := confirmed(); nil != err {
					return err
				}
				break
			}
			moved = size
		}
		was := offset
		at, err := stated(moved)
		if nil != err {
			return err
		}
		if err := settle(at); nil != err {
			return err
		}
		if said.complete {
			if err := judge(true); nil != err {
				return err
			}
		}
		if final && offset == size {
			if lastConfirms(way.signals, said.complete, said.hasComplete) {
				complete = true
			} else if err := confirmed(); nil != err {
				return err
			}
		} else if offset <= was {
			failures++
			attempt++
			if attempts <= failures {
				return sessionConflict(ctx, "took no bytes of an append, more often than the attempts "+
					"option allows")
			}
			continue
		} else {
			failures = 0
		}
		counted()
		transfer.Report(false)
	}

	counted()
	return nil
}

func (w *sessionWay) kept(state *sessionState) {
	if nil != w.keep {
		w.keep(state)
	}
}

// The time that a refusal names passes before the session is asked again, by a
// request that fails at once where the call was given up on.
func (f *BinaryFeature) sessionWait(gctx context.Context, ctx *core.Context, status int, after string) {
	if 429 != status && 503 != status {
		return
	}
	if wait, asked := utility.RetryAfterMs(after, time.Now().UnixMilli()); asked {
		f.pause(ctx, wait, gctx)
	}
}

// A source that can be read from its start must begin with the bytes the
// session already holds, as far as a digest of them was kept.
func sessionVerify(ctx *core.Context, state *sessionState, cursor *sourceCursor, offset int64) error {
	cursor.prefix = newPrefix()
	if "" != state.sha256 && state.hasOffset && cursor.replayable() {
		kept, err := cursor.prefix.settle(cursor, state.offset)
		if nil != err {
			return err
		}
		if !kept || state.sha256 != cursor.prefix.digest() {
			return ctx.MakeError("binary_resume_invalid", "The source is not the file the session "+
				"holds: its first "+strconv.FormatInt(state.offset, 10)+" bytes differ.")
		}
	}
	digest, err := cursor.settled(offset)
	if nil != err {
		return err
	}
	state.offset, state.hasOffset, state.sha256 = offset, true, digest
	return nil
}

// The entity's state, read and set without its hooks.
type stateHolder interface {
	HeldData() any
	HeldMatch() map[string]any
	Hold(data any, match map[string]any)
}

// An instance with an entity's record and match, which a call changes in its place.
func copyOf(entity core.ProjectNameEntityBase) core.ProjectNameEntityBase {
	made, _ := entity.Make().(core.ProjectNameEntityBase)
	state := entity.(stateHolder)
	made.(stateHolder).Hold(vs.Clone(state.HeldData()), core.ToMapAny(vs.Clone(state.HeldMatch())))
	return made
}

// The value at a path of an answer: in its record, or among its headers.
func valueAt(path any, record any, headers any) any {
	text, _ := path.(string)
	if name, in := strings.CutPrefix(text, headerPath); in {
		if value := headerValue(headers, strings.ToLower(name)); "" != value {
			return value
		}
		return nil
	}
	if "" == text {
		return nil
	}
	at := record
	for _, name := range strings.Split(text, ".") {
		at = vs.GetProp(at, name)
	}
	return at
}

func pointsOf(ctx *core.Context, entity string, op string) []map[string]any {
	out := []map[string]any{}
	given, _ := vs.GetPath(ctx.Config, []any{"entity", entity, "op", op, "points"}).([]any)
	for _, point := range given {
		if point, ok := point.(map[string]any); ok {
			out = append(out, point)
		}
	}
	return out
}

func actionOf(point map[string]any) string {
	action, _ := core.ToMapAny(point["select"])["$action"].(string)
	return action
}

func keyHeader(ctx *core.Context) string {
	if name, _ := core.FeatureOption(ctx, "idempotency", "header").(string); "" != name {
		return name
	}
	return "Idempotency-Key"
}

// What the caller's control says to a call that the SDK makes for another one:
// all but what is that one's own, such as its idempotency key.
func (f *BinaryFeature) innerControl(gctx context.Context, ctx *core.Context, ctrl map[string]any) map[string]any {
	passed := f.control(gctx, ctrl, nil)
	for _, name := range []string{"accept", "explain", "heard", "progress", "transfer"} {
		delete(passed, name)
	}
	if headers := core.NameMap(passed["headers"]); nil != headers {
		headers = maps.Clone(headers)
		core.DropHeaders(headers, strings.ToLower(keyHeader(ctx)))
		passed["headers"] = headers
	}
	return passed
}

// The caller's control for one run, without its progress: send() reports
// the session's own.
func sessionControl(gctx context.Context, ctrl map[string]any, transfer *core.Transfer) map[string]any {
	out := map[string]any{}
	for k, v := range ctrl {
		if "progress" != k {
			out[k] = v
		}
	}
	out["transfer"] = transfer
	out["signal"] = gctx
	return out
}

// A session reached by its entity's own operations, each request one run of the
// pipeline; the dialect's plugin says what goes on the wire.
func (f *BinaryFeature) entityWay(gctx context.Context, entity core.ProjectNameEntityBase,
	ctx *core.Context, sd sessionDef, dialect sessionDialect, ctrl map[string]any) *sessionWay {
	signals, hasSignals := dialect.(sessionSignals)

	run := func(op string, args map[string]any, transfer *core.Transfer) (map[string]string, error) {
		_, err := core.RunBinaryOp(entity, op, args, sessionControl(gctx, ctrl, transfer))
		answer := transfer.Session.Answer
		if nil == answer {
			answer = map[string]string{}
		}
		return answer, err
	}
	step := func(phase string, headers map[string]string) *core.Transfer {
		return &core.Transfer{Direction: "write", Owner: f,
			Session: &core.SessionStep{Dialect: dialect.Dialect(), Phase: phase, Headers: headers}}
	}

	way := &sessionWay{ctx: ctx, call: "send()", signals: hasSignals}
	way.offset = func() (*sessionRead, error) {
		answer, err := run(sd.offset, map[string]any{}, step("offset", dialect.OffsetHeaders()))
		if nil != err {
			return nil, err
		}
		record, _ := entity.Data().(map[string]any)
		told, said, fits := dialect.OffsetOf(answer)
		size, sized, sizeFits := dialect.SizeOf(answer)
		if !fits || !sizeFits {
			return nil, sessionUnfit(ctx)
		}
		read := &sessionRead{}
		if said {
			read.offset = told
		} else if n, ok := wholeOf(record["offset"]); ok {
			read.offset = n
		}
		if sized {
			read.size, read.hasSize = size, true
		} else if n, ok := wholeOf(record["size"]); ok {
			read.size, read.hasSize = n, true
		}
		if limits, ok := dialect.(sessionLimits); ok {
			read.limit, read.hasLimit = limits.LimitOf(answer)
		}
		if hasSignals {
			read.complete, read.hasComplete = signals.CompleteOf(answer)
		}
		return read, nil
	}
	way.append = func(cursor *sourceCursor, offset int64, length int64, final bool) sessionSaid {
		transfer := step("append", dialect.AppendHeaders(offset, length, final))
		transfer.Total, transfer.HasTotal = length, true
		answer, err := run(sd.append, map[string]any{"$body": cursor.slice(offset, length)}, transfer)
		told, stated, fits := dialect.OffsetOf(answer)
		said := sessionSaid{offset: told, hasOffset: stated, unfit: !fits, err: err, after: answer["retry-after"]}
		if hasSignals {
			said.complete, said.hasComplete = signals.CompleteOf(answer)
		}
		return said
	}
	return way
}

// SessionToken is what resumes a session in another process: plain data,
// and a capability.
func (f *BinaryFeature) SessionToken(entity core.ProjectNameEntityBase, ctx *core.Context,
	def map[string]any) (map[string]any, error) {
	sd := sessionDefOf(def)
	if partsDialect == sd.dialect {
		_, plugin, err := f.speaks(ctx, sd, "token()")
		if nil != err {
			return nil, err
		}
		token, key := plugin.Token(entity, ctx, countedState(plugin, entity, ctx))
		sessionCapability(ctx, map[string]any{"match": map[string]any{"key": key}})
		maps.Copy(token, map[string]any{"binary$": sessionTokenKind, "entity": entity.GetName(),
			"dialect": sd.dialect})
		return token, nil
	}
	state := sessionStateOf(entity)
	record, _ := entity.Data().(map[string]any)
	match := map[string]any{}
	if id, ok := record["id"]; ok && nil != id {
		match["id"] = id
	}
	if given, ok := entity.Match().(map[string]any); ok {
		for k, v := range given {
			match[k] = v
		}
	}
	// SessionResume() takes no list and no map in a token's match.
	maps.DeleteFunc(match, func(_ string, v any) bool { return !scalar(v) })
	token := map[string]any{"binary$": sessionTokenKind, "entity": entity.GetName(),
		"dialect": sd.dialect, "match": match, "offset": int64(0)}
	if state.hasOffset {
		token["offset"] = state.offset
	}
	if state.hasSize {
		token["size"] = state.size
	} else if n, ok := wholeOf(record["size"]); ok {
		token["size"] = n
	}
	if "" != state.location {
		token["url"] = state.location
	}
	if "" != state.sha256 && state.hasOffset {
		token["sha256"] = state.sha256
	}
	if 0 != state.refused {
		token["refused"] = state.refused
	}
	sessionCapability(ctx, token)
	return token, nil
}

// SessionResume answers a new instance of the session's entity, ready to
// send, from a token another process kept.
func (f *BinaryFeature) SessionResume(entity core.ProjectNameEntityBase, ctx *core.Context,
	def map[string]any, given any) (core.Entity, error) {
	sd := sessionDefOf(def)
	invalid := func(why string) error {
		return ctx.MakeError("binary_resume_invalid", "The resume token "+why+".")
	}
	token, _ := given.(map[string]any)
	if nil == token || sessionTokenKind != token["binary$"] {
		return nil, invalid("is not an upload session's")
	}
	if _, slotted := token["slot"]; slotted {
		return nil, invalid("is a binary slot's: give it to the slot's Put() as its resume option")
	}
	if entity.GetName() != token["entity"] || sd.dialect != token["dialect"] {
		return nil, invalid("is for another entity or dialect")
	}
	match, ok := token["match"].(map[string]any)
	if !ok || nil == match {
		return nil, invalid("names no record")
	}
	for _, v := range match {
		if !scalar(v) {
			return nil, invalid("names no record")
		}
	}
	offset, whole := wholeOf(token["offset"])
	size, sized := int64(0), false
	if raw, present := token["size"]; present && nil != raw {
		size, sized = wholeOf(raw)
		whole = whole && sized
	}
	if !whole {
		return nil, invalid("holds no whole offset and size")
	}
	if sized && size < offset {
		return nil, invalid("holds an offset past its size")
	}
	digest := ""
	if raw, present := token["sha256"]; present && nil != raw {
		text, isText := raw.(string)
		if !isText || !sessionDigest.MatchString(text) {
			return nil, invalid("holds a digest that is not a SHA-256 value")
		}
		digest = text
	}
	if nil != token["refused"] {
		return nil, invalid("is of an upload that was refused: open a new one")
	}
	if partsDialect == sd.dialect {
		_, plugin, err := f.speaks(ctx, sd, "resume()")
		if nil != err {
			return nil, err
		}
		next, state, key, err := plugin.Resume(entity, ctx, token, &sessionState{offset: offset,
			hasOffset: true, size: size, hasSize: sized, sha256: digest, resumed: true}, invalid)
		if nil != err {
			return nil, err
		}
		sessionCapability(ctx, map[string]any{"match": map[string]any{"key": key}})
		next.(sessionHolder).SetBinarySession(state)
		return next, nil
	}
	location, origin := "", ""
	if raw, present := token["url"]; present && nil != raw {
		text, _ := raw.(string)
		u, err := url.Parse(text)
		if nil != err || ("http" != strings.ToLower(u.Scheme) && "https" != strings.ToLower(u.Scheme)) ||
			"" == u.Host {
			return nil, invalid("holds a session URL that is not http or https")
		}
		if nil != u.User {
			return nil, invalid("holds a session URL with credentials in it")
		}
		if !f.reachable(ownOrigin(ctx, entity.GetName(), u), u) {
			return nil, invalid("holds a session URL on an origin this client does not reach")
		}
		location = u.String()
		origin = originOf(u)
	}
	sessionCapability(ctx, token)

	next := entity.Make()
	copied := map[string]any{}
	for k, v := range match {
		copied[k] = v
	}
	next.Match(copied)
	next.Data(copied)
	state := sessionStateOf(next)
	state.offset, state.hasOffset = offset, true
	state.size, state.hasSize = size, sized
	state.sha256 = digest
	state.location = location
	state.origin = origin
	state.resumed = true
	return next, nil
}

// A session's URL and its record's names are capabilities.
func sessionCapability(ctx *core.Context, token map[string]any) {
	if nil == ctx || nil == ctx.Utility || nil == ctx.Utility.CleanAdd {
		return
	}
	if text, ok := token["url"].(string); ok && "" != text {
		if at, err := url.Parse(text); nil == err {
			for _, form := range utility.CapabilityForms(ctx, at) {
				ctx.Utility.CleanAdd(ctx, form)
			}
		}
	}
	match, _ := token["match"].(map[string]any)
	for _, v := range match {
		if text, ok := v.(string); ok && "" != text {
			ctx.Utility.CleanAdd(ctx, text)
		}
	}
}

// A call that is one of a loop's says what it was answered, and a create of a
// session entity where the session is.
func (f *BinaryFeature) sessionDone(ctx *core.Context) {
	if heard := ctx.Ctrl.Heard; nil != heard {
		heard.Sent = nil != ctx.Out["fetchdef"]
		if nil != ctx.Result {
			heard.Status, heard.Record = ctx.Result.Status, ctx.Result.Resdata
		}
		heard.Headers = map[string]any{}
		if nil != ctx.Response {
			for name, value := range sessionHeaders(core.NameMap(ctx.Response.Headers)) {
				heard.Headers[name] = value
			}
		}
	}
	holder, ok := ctx.Entity.(sessionHolder)
	if !ok || nil == ctx.Result || !ctx.Result.Ok {
		return
	}
	dialect := vs.GetPath(ctx.Config, []any{"entity", ctx.Entity.GetName(), "session", "dialect"})
	if partsDialect == dialect {
		if plugin := f.parts(); nil != plugin {
			holder.SetBinarySession(plugin.Found(ctx, sessionStateOf(ctx.Entity)))
		}
		return
	}
	if nil == ctx.Op || "create" != ctx.Op.Name || nil == ctx.Spec {
		return
	}
	from, err := url.Parse(ctx.Spec.Url)
	if nil != err || "" == from.Host {
		return
	}
	state := sessionStateOf(ctx.Entity)
	state.origin = originOf(from)
	if location := core.HeaderValue(ctx.Result.Headers, "location"); "" != location {
		if to, err := from.Parse(location); nil == err {
			state.location = to.String()
			// The session keeps this URL, so its mask outlives the call that met it.
			if originOf(to) != state.origin {
				sessionCapability(ctx, map[string]any{"url": state.location})
			}
		}
	}
}

// The record a session run's answer leaves for the driver.
func sessionAnswer(transfer *core.Transfer, result *core.Result) {
	if nil != transfer && nil != transfer.Session && nil != result {
		transfer.Session.Answer = sessionHeaders(result.Headers)
	}
}
