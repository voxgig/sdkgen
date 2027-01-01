// Package binary holds the binary feature. Go keeps a folder's files in a
// package of their own, so the feature and its plugins live beside one
// another here, and feature.NewBinaryFeature hands it to the client.
package binary

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"hash"
	"io"
	"maps"
	"net/url"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"GOMODULE/core"
	"GOMODULE/core/session"
	"GOMODULE/utility"
)

const progressInterval = 100 * time.Millisecond

const chunkSize = 65536

const maxAttempts = 5

var digests = []string{"sha-512", "sha-256"}

// The plugins, as the feature reads them from the generated config: the
// methods alone, so a plugin never imports the feature.
type named interface{ PluginName() string }

type streamPlugin interface {
	Source(value any, opts map[string]any) (any, error)
	Reader(next func() ([]byte, error), cancel func(), info func() map[string]any, final func()) any
	Sink(target any) (any, error)
}

type fsPlugin interface {
	Source(value any, opts map[string]any) (any, error)
	Target(path string, overwrite bool) (string, error)
	Directory(dir string) (string, error)
	Inside(dir string, name string) (string, error)
	Sink(file string, overwrite bool, kept any) (any, error)
	ResumePart(file string, part string, offset int64, sum string) (any, error)
}

// The loop lives in the plugin; it is handed each save as a resumeJob.
type resumePlugin interface {
	Check(token any, entity string, slot string, sameMatch func(held any) bool,
		sameLink func(held any) bool) (map[string]any, error)
	Receive(job any) error
}

type digestPlugin interface {
	Hasher(algorithm string) hash.Hash
}

// The indirect plugin's body stands in this package: its own, which the
// generated config lists, may import nothing of the SDK, since core holds that
// config. Nil where the SDK is generated without it.
type indirectPlugin interface {
	Source(ctx *core.Context, url string, opts map[string]any) (core.BinaryFar, error)
	Abort(gctx context.Context, ctx *core.Context, token any, ctrl map[string]any) error
	Read(gctx context.Context, f *BinaryFeature, call *core.BinaryCall,
		opts, ctrl map[string]any, transfer *core.Transfer) error
	Write(gctx context.Context, f *BinaryFeature, call *core.BinaryCall, source any,
		opts, ctrl map[string]any, transfer *core.Transfer) error
	Show(gctx context.Context, f *BinaryFeature, call *core.BinaryCall,
		opts, ctrl map[string]any, transfer *core.Transfer) error
}

var indirect indirectPlugin

type sink interface {
	Write(chunk []byte) error
	Commit() error
	Abort()
}

// A file sink that can be kept, and so resumed.
type partialSink interface {
	sink
	Size() int64
	Truncate() error
	Read() func() ([]byte, error)
	Sha256() string
	Part() string
	Keep()
}

// Controls (C0, C1), line and paragraph separators, format characters (the
// bidirectional and zero-width ones among them), and the characters a file
// system reserves.
var unsafeChars = regexp.MustCompile(`[\x00-\x1f\x7f-\x{9f}\x{2028}\x{2029}\p{Cf}:*?"<>|]`)
var trailing = regexp.MustCompile(`[. ]+$`)
var reserved = regexp.MustCompile(`(?i)^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)`)

// The name a server gives a file, made safe to join to a directory: its base
// name, without control or reserved characters, never a dotfile, `.` or `..`.
func SafeName(name string) string {
	base := name
	if at := strings.LastIndexAny(base, "/\\"); 0 <= at {
		base = base[at+1:]
	}
	base = unsafeChars.ReplaceAllString(base, "")
	base = trailing.ReplaceAllString(strings.TrimLeft(base, "."), "")
	if "" == strings.TrimFunc(base, func(r rune) bool { return '.' == r || unicode.IsSpace(r) }) {
		return ""
	}
	if reserved.MatchString(base) {
		base = "_" + base
	}
	return core.CutUTF8(base, 255)
}

// The parameters after a Content-Disposition type, by lowercased name: each
// value a token or a quoted string, so a quoted value never holds a parameter.
// The first of a repeated name counts.
func dispositionParams(header string) map[string]string {
	params := map[string]string{}
	at := strings.IndexByte(header, ';')
	for 0 <= at {
		eq := indexFrom(header, '=', at+1)
		semi := indexFrom(header, ';', at+1)
		if eq < 0 {
			break
		}
		if 0 <= semi && semi < eq {
			at = semi
			continue
		}
		name := strings.ToLower(strings.TrimSpace(header[at+1 : eq]))
		i := eq + 1
		for i < len(header) && (' ' == header[i] || '\t' == header[i]) {
			i++
		}
		var value strings.Builder
		if i < len(header) && '"' == header[i] {
			for i++; i < len(header) && '"' != header[i]; i++ {
				if '\\' == header[i] && i+1 < len(header) {
					i++
				}
				value.WriteByte(header[i])
			}
			at = indexFrom(header, ';', i)
		} else {
			at = indexFrom(header, ';', i)
			end := len(header)
			if 0 <= at {
				end = at
			}
			value.WriteString(strings.TrimSpace(header[i:end]))
		}
		if _, seen := params[name]; !seen {
			params[name] = value.String()
		}
	}
	return params
}

func indexFrom(text string, ch byte, from int) int {
	if len(text) <= from {
		return -1
	}
	at := strings.IndexByte(text[from:], ch)
	if at < 0 {
		return -1
	}
	return from + at
}

var extValue = regexp.MustCompile(`(?i)^utf-8'[^']*'(.*)$`)

// RFC 6266: an extended `filename*` wins over a plain `filename`, unless it
// does not decode (a bad escape, or bytes that are not UTF-8).
func DispositionName(header string) string {
	params := dispositionParams(header)
	if m := extValue.FindStringSubmatch(params["filename*"]); nil != m {
		if decoded, err := url.PathUnescape(m[1]); nil == err && utf8.ValidString(decoded) {
			return SafeName(decoded)
		}
	}
	return SafeName(params["filename"])
}

var digestItem = regexp.MustCompile(`(?i)^\s*([a-z0-9-]+)\s*=\s*(.*?)\s*$`)

var digestValue = regexp.MustCompile(`^:(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=|[A-Za-z0-9+/]{4}):$`)

// Digest fields: the strongest SHA-2 digest offered, if any. An offered
// SHA-2 value that is not `:<base64>:` fails closed: it is answered as
// invalid, never as no digest. The last of a repeated key counts.
func OfferedDigest(header string) (algorithm string, value string, invalid bool) {
	found := map[string]string{}
	for _, item := range strings.Split(header, ",") {
		if m := digestItem.FindStringSubmatch(item); nil != m {
			found[strings.ToLower(m[1])] = m[2]
		}
	}
	for _, alg := range digests {
		if offered, ok := found[alg]; ok && !digestValue.MatchString(offered) {
			return alg, "", true
		}
	}
	for _, alg := range digests {
		if offered, ok := found[alg]; ok {
			return alg, offered[1 : len(offered)-1], false
		}
	}
	return "", "", false
}

func wholeNumber(value any, min int64) (int64, bool) {
	n := core.NumericOption(value, -1, min)
	return n, min <= n
}

func validRange(value any) (*core.BinaryRange, bool) {
	m, ok := value.(map[string]any)
	if !ok {
		return nil, false
	}
	if last, given := m["last"]; given {
		n, ok := wholeNumber(last, 1)
		_, hasStart := m["start"]
		_, hasLength := m["length"]
		return &core.BinaryRange{Last: n}, ok && !hasStart && !hasLength
	}
	start, okStart := wholeNumber(m["start"], 0)
	length, okLength := wholeNumber(m["length"], 1)
	return &core.BinaryRange{Start: start, Length: length},
		okStart && okLength && start <= core.MaxSafeInteger-length+1
}

func optBool(opts map[string]any, key string, dflt bool) bool {
	if b, ok := opts[key].(bool); ok {
		return b
	}
	return dflt
}

func optNumber(opts map[string]any, key string, dflt int64) int64 {
	return core.NumericOption(opts[key], dflt, 0)
}

func headerValue(headers any, name string) string {
	return core.HeaderValue(headers, name)
}

// Every chunk of a response body, as bytes: from its reader where it has one.
func bodyChunks(response *core.Response) (func() ([]byte, error), func()) {
	if nil == response {
		return func() ([]byte, error) { return nil, io.EOF }, func() {}
	}
	closer := func() {
		core.LetGo(response.Stream, response.Body)
	}
	if nil != response.Stream {
		reader := response.Stream
		buf := make([]byte, chunkSize)
		return func() ([]byte, error) {
			n, err := reader.Read(buf)
			if 0 < n {
				return append([]byte(nil), buf[:n]...), nil
			}
			if nil == err {
				return []byte{}, nil
			}
			return nil, err
		}, closer
	}
	var whole []byte
	switch body := response.Body.(type) {
	case []byte:
		whole = body
	case string:
		whole = []byte(body)
	case nil:
	default:
		whole = core.ToBytes(body)
	}
	given := false
	return func() ([]byte, error) {
		if given || 0 == len(whole) {
			return nil, io.EOF
		}
		given = true
		return whole, nil
	}, closer
}

type expectation struct {
	length    int64
	hasLength bool
	cap       int64
	capName   string
	hasCap    bool
	algorithm string
	digest    string
	hasher    hash.Hash
}

// Moves an entity's bytes through its binary handle: ranges, conditional
// requests, verified downloads into memory or a plugin's sink, uploads from
// any source, progress and cancellation. Each call is one run of the
// entity's own operation.
type BinaryFeature struct {
	Version string
	Name    string
	Active  bool

	options  map[string]any
	plugins  map[string]any
	partsFar core.PartsFar

	// Held to read or change a token, or the sessions that are open by their URL.
	tokens sync.Mutex
	open   map[string]*keptToken
}

// A slot's info lives on its entity, as long as the entity does.
type infoHolder interface {
	BinaryInfo(slot string) map[string]any
	SetBinaryInfo(slot string, info map[string]any)
}

// So does its token, a *slotToken.
type tokenHolder interface {
	BinaryToken(slot string) any
	SetBinaryToken(slot string, token any)
}

// A resume token as its slots share it: an upload session's is found by its URL,
// so that its end takes it from each of them.
type keptToken struct {
	token map[string]any
	url   string
	slots int
}

// A slot's share of a token, with what in it is the slot's own.
type slotToken struct {
	kept *keptToken
	own  map[string]any
}

func New() *BinaryFeature {
	return &BinaryFeature{Version: "0.1.0", Name: "binary", Active: true}
}

func (f *BinaryFeature) GetVersion() string { return f.Version }
func (f *BinaryFeature) GetName() string    { return f.Name }
func (f *BinaryFeature) GetActive() bool    { return f.Active }

func (f *BinaryFeature) PostConstruct(ctx *core.Context)       {}
func (f *BinaryFeature) PostConstructEntity(ctx *core.Context) {}
func (f *BinaryFeature) SetData(ctx *core.Context)             {}
func (f *BinaryFeature) GetData(ctx *core.Context)             {}
func (f *BinaryFeature) GetMatch(ctx *core.Context)            {}
func (f *BinaryFeature) SetMatch(ctx *core.Context)            {}
func (f *BinaryFeature) PrePoint(ctx *core.Context)            {}
func (f *BinaryFeature) PreSpec(ctx *core.Context)             {}
func (f *BinaryFeature) PreResponse(ctx *core.Context)         {}
func (f *BinaryFeature) PreResult(ctx *core.Context)           {}
func (f *BinaryFeature) PreUnexpected(ctx *core.Context)       {}

func (f *BinaryFeature) Init(ctx *core.Context, options map[string]any) {
	f.options = options
	if nil == f.options {
		f.options = map[string]any{}
	}
	f.Active = optBool(f.options, "active", false)
	f.open = map[string]*keptToken{}
	f.plugins = map[string]any{}
	for _, plugin := range core.FeaturePlugins(f.Name) {
		if p, ok := plugin.(named); ok {
			f.plugins[p.PluginName()] = plugin
		}
	}
	f.partsFar = nil
	if plugin := f.parts(); nil != plugin {
		f.partsFar = plugin.Far()
	}
	if f.Active && nil != ctx.Client {
		ctx.Client.SetBinarySeam(f)
	}
}

// The names of the plugins this SDK was generated with and holds active.
func (f *BinaryFeature) Plugins() []string {
	out := []string{}
	for _, name := range []string{"digest", "fs", "indirect", "resume", "session-google",
		"session-graph", "session-parts", "session-rufh", "session-tus", "stream"} {
		if nil != f.plugins[name] {
			out = append(out, name)
		}
	}
	return out
}

// A source constructor of an active plugin, for the client's Binary.
func (f *BinaryFeature) Source(kind string) func(*core.Context, any, map[string]any) (core.BinarySourceBase, error) {
	var plugin interface {
		Source(value any, opts map[string]any) (any, error)
	}
	if "stream" == kind {
		plugin, _ = f.plugins["stream"].(streamPlugin)
	} else if "path" == kind {
		plugin, _ = f.plugins["fs"].(fsPlugin)
	}
	if nil == plugin {
		return nil
	}
	return func(ctx *core.Context, value any, opts map[string]any) (core.BinarySourceBase, error) {
		made, err := plugin.Source(value, opts)
		if nil != err {
			return nil, core.BinaryError(ctx, err)
		}
		return made.(core.BinarySourceBase), nil
	}
}

func (f *BinaryFeature) indirect() indirectPlugin {
	if nil == f.plugins["indirect"] {
		return nil
	}
	return indirect
}

func (f *BinaryFeature) Far() func(*core.Context, string, map[string]any) (core.BinaryFar, error) {
	if plugin := f.indirect(); nil != plugin {
		return plugin.Source
	}
	return nil
}

func (f *BinaryFeature) Abort() func(context.Context, *core.Context, any, map[string]any) error {
	if plugin := f.indirect(); nil != plugin {
		return plugin.Abort
	}
	return nil
}

func (f *BinaryFeature) PartsFar() core.PartsFar { return f.partsFar }

func (f *BinaryFeature) Info(entity any, slot string) map[string]any {
	if holder, ok := entity.(infoHolder); ok {
		return copyInfo(holder.BinaryInfo(slot))
	}
	return nil
}

// What a dialect puts on the wire at a session's URL, by its plugin.
func (f *BinaryFeature) Spoken(dialect any) *session.Link {
	if plugin, ok := f.plugins[sessionPlugin(dialect)].(interface{ Link() *session.Link }); ok {
		return plugin.Link()
	}
	return nil
}

func (f *BinaryFeature) spoken(call *core.BinaryCall, dialect any) (*session.Link, error) {
	if spoken := f.Spoken(dialect); nil != spoken {
		return spoken, nil
	}
	return nil, f.inactive(call, "This upload session", sessionPlugin(dialect))
}

// The resume token of the slot's last transfer that left one, a copy, or nil.
func (f *BinaryFeature) Token(entity any, slot string) map[string]any {
	f.tokens.Lock()
	defer f.tokens.Unlock()
	held := slotTokenOf(entity, slot)
	if nil == held || nil == held.kept.token {
		return nil
	}
	out := maps.Clone(held.kept.token)
	maps.Copy(out, held.own)
	maps.DeleteFunc(out, func(_ string, value any) bool { return nil == value })
	return copyInfo(out)
}

func slotTokenOf(entity any, slot string) *slotToken {
	if holder, ok := entity.(tokenHolder); ok {
		held, _ := holder.BinaryToken(slot).(*slotToken)
		return held
	}
	return nil
}

// The slot's last kept partial, a convenience: the call that kept it also
// has it on its error.
func (f *BinaryFeature) keepToken(entity any, slot string, token map[string]any) {
	f.tokens.Lock()
	defer f.tokens.Unlock()
	if holder, ok := entity.(tokenHolder); ok {
		holder.SetBinaryToken(slot, &slotToken{kept: &keptToken{token: token}})
	}
}

// An upload session's token, which its URL alone finds again. One that is begun,
// so of bytes that this call has not sent, gives way to any that is there, which
// may hold their digest. It goes with the last slot that has it.
func (f *BinaryFeature) keepSession(entity any, slot string, token map[string]any, begun bool) {
	f.tokens.Lock()
	defer f.tokens.Unlock()
	url := token["url"].(string)
	kept := f.open[url]
	if nil == kept {
		kept = &keptToken{url: url}
		f.open[url] = kept
	}
	if !begun || nil == kept.token {
		kept.token = token
	}
	held := slotTokenOf(entity, slot)
	if nil == held || kept != held.kept {
		held = &slotToken{kept: kept}
		kept.slots++
		runtime.SetFinalizer(held, f.forget)
		if holder, ok := entity.(tokenHolder); ok {
			holder.SetBinaryToken(slot, held)
		}
	}
	held.own = map[string]any{"entity": token["entity"], "slot": slot, "match": token["match"],
		"completes": token["completes"]}
}

func (f *BinaryFeature) forget(held *slotToken) {
	f.tokens.Lock()
	defer f.tokens.Unlock()
	kept := held.kept
	kept.slots--
	if 0 == kept.slots && kept == f.open[kept.url] {
		delete(f.open, kept.url)
	}
}

func (f *BinaryFeature) dropSession(url string) {
	f.tokens.Lock()
	defer f.tokens.Unlock()
	if kept := f.open[url]; nil != kept {
		kept.token = nil
		delete(f.open, url)
	}
}

// A call forgets the slot's token only when it is that call's own partial.
func (f *BinaryFeature) dropToken(entity any, slot string, part string) {
	f.tokens.Lock()
	defer f.tokens.Unlock()
	held := slotTokenOf(entity, slot)
	if nil != held && nil != held.kept.token && part == held.kept.token["part"] {
		entity.(tokenHolder).SetBinaryToken(slot, nil)
	}
}

// TransferInfo is plain data, handed out as a copy.
func copyInfo(info map[string]any) map[string]any {
	if nil == info {
		return nil
	}
	raw, _ := json.Marshal(info)
	out := map[string]any{}
	json.Unmarshal(raw, &out)
	return out
}

// A plain operation that moves bytes is held to the switches too; a
// transfer of this feature's also gets its headers. By a link, those of the
// file are the leg's, and this request is only the one that asks for it.
func (f *BinaryFeature) PreRequest(ctx *core.Context) {
	if way := f.moves(ctx); "" != way && !optBool(f.options, way, true) {
		ctx.Out["request"] = f.denied(ctx, way)
		return
	}

	transfer := ctx.Transfer
	if nil == transfer || f != transfer.Owner || nil == ctx.Spec {
		return
	}

	if nil == ctx.Spec.Headers {
		ctx.Spec.Headers = map[string]any{}
	}
	headers := ctx.Spec.Headers
	set := func(name string, value string) {
		for key := range headers {
			if strings.EqualFold(name, key) {
				delete(headers, key)
			}
		}
		headers[name] = value
	}

	if nil != transfer.Session {
		for name, value := range transfer.Session.Headers {
			set(name, value)
		}
	}

	if "link" == transfer.Via {
		transfer.Before(ctx)
	} else if "read" == transfer.Direction {
		for name, value := range f.fileHeaders(transfer) {
			set(name, value)
		}
	} else if "" != transfer.ReprDigest {
		set("repr-digest", transfer.ReprDigest)
	}

	if "" != transfer.IfMatch {
		set("if-match", transfer.IfMatch)
	}
	if "" != transfer.IfNoneMatch {
		set("if-none-match", transfer.IfNoneMatch)
	}
}

// What a request for a file asks of it: a part, unchanged, uncoded.
func (f *BinaryFeature) fileHeaders(transfer *core.Transfer) map[string]string {
	headers := map[string]string{}
	if nil != transfer.Range {
		headers["range"] = transfer.Range.Header()
	}
	if optBool(f.options, "identity", true) {
		headers["accept-encoding"] = "identity"
	}
	if "" != transfer.IfRange {
		headers["if-range"] = transfer.IfRange
	}
	return headers
}

func (f *BinaryFeature) PreDone(ctx *core.Context) {
	transfer := ctx.Transfer
	sessionAnswer(transfer, ctx.Result)
	f.sessionDone(ctx)
	if nil == transfer || f != transfer.Owner || "write" != transfer.Direction ||
		"link" == transfer.Via {
		return
	}
	sent(transfer)
	if nil == ctx.Result {
		transfer.Info = map[string]any{"size": transfer.Count}
		return
	}
	stored(transfer, ctx.Result.Status, ctx.Result.Headers)
}

// What an upload's answer says of the stored version.
func stored(transfer *core.Transfer, status int, headers any) {
	info := map[string]any{"status": status, "size": transfer.Count}
	if etag := headerValue(headers, "etag"); "" != etag {
		info["etag"] = etag
	}
	transfer.Status = status
	transfer.Info = info
}

func (f *BinaryFeature) Bytes(gctx context.Context, call *core.BinaryCall, opts,
	ctrl map[string]any) ([]byte, error) {
	transfer, err := f.read(gctx, call, opts, ctrl, func(_ *core.Context, into *core.Transfer) (sink, error) {
		return &memorySink{into: into}, nil
	}, "memory", nil)
	if nil != err {
		return nil, err
	}
	if nil == transfer.Bytes {
		return []byte{}, nil
	}
	return transfer.Bytes, nil
}

// Where a slot's bytes move, as its link states it; none of them moves.
func (f *BinaryFeature) Link(gctx context.Context, call *core.BinaryCall, opts,
	ctrl map[string]any) (map[string]any, error) {
	if err := f.allowed(call); nil != err {
		return nil, err
	}
	transfer := f.transfer(call, opts, ctrl)
	if err := f.indirect().Show(gctx, f, call, opts, ctrl, transfer); nil != err {
		return nil, err
	}
	return transfer.Stated, nil
}

func (f *BinaryFeature) Stream(gctx context.Context, call *core.BinaryCall, opts,
	ctrl map[string]any) (core.BinaryReader, error) {
	plugin, err := f.streamPlugin(call, "Stream()")
	if nil != err {
		return nil, err
	}
	transfer, err := f.read(gctx, call, opts, ctrl, nil, "defer", nil)
	if nil != err {
		return nil, err
	}
	f.record(call, transfer)
	next := transfer.Chunks
	if nil == next {
		next = func() ([]byte, error) { return nil, io.EOF }
	}
	cancel := transfer.Cancel
	if nil == cancel {
		cancel = func() {}
	}
	return plugin.Reader(next, cancel, func() map[string]any { return copyInfo(transfer.Info) },
		func() { transfer.Report(true) }).(core.BinaryReader), nil
}

func (f *BinaryFeature) Pipe(gctx context.Context, call *core.BinaryCall, target any, opts,
	ctrl map[string]any) error {
	plugin, err := f.streamPlugin(call, "Pipe()")
	if nil != err {
		return err
	}
	made, err := plugin.Sink(target)
	if nil != err {
		return core.BinaryError(call.Ctx, err)
	}
	_, err = f.read(gctx, call, opts, ctrl, func(*core.Context, *core.Transfer) (sink, error) {
		return made.(sink), nil
	}, "sink", nil)
	return err
}

func (f *BinaryFeature) Save(gctx context.Context, call *core.BinaryCall, path string, opts,
	ctrl map[string]any) error {
	plugin, err := f.fsPlugin(call, "Save()")
	if nil != err {
		return err
	}
	if err := f.allowed(call); nil != err {
		return err
	}
	from, err := f.resumeFrom(call, opts)
	if nil != err {
		return err
	}
	overwrite := optBool(opts, "overwrite", false)
	file, err := plugin.Target(path, overwrite)
	if nil != err {
		return core.BinaryError(call.Ctx, err)
	}
	var kept any
	if nil != from {
		offset, size := from["offset"].(int64), from["size"].(int64)
		kept, err = plugin.ResumePart(file, from["part"].(string), offset, from["sha256"].(string))
		if nil != err {
			return core.BinaryError(call.Ctx, err)
		}
		if closer, ok := kept.(io.Closer); ok {
			defer closer.Close()
		}
		asked := map[string]any{}
		for k, v := range opts {
			asked[k] = v
		}
		asked["range"] = map[string]any{"start": offset, "length": size - offset}
		asked["acceptWhole"] = true
		opts = asked
	}
	_, err = f.read(gctx, call, opts, ctrl, func(ctx *core.Context, _ *core.Transfer) (sink, error) {
		made, err := plugin.Sink(file, overwrite, kept)
		if nil != err {
			return nil, core.BinaryError(ctx, err)
		}
		return &fsSink{ctx: ctx, inner: made.(sink)}, nil
	}, "sink", from)
	return err
}

// A save asked to continue a kept partial: its token checked against this
// call before any request.
func (f *BinaryFeature) resumeFrom(call *core.BinaryCall, opts map[string]any) (map[string]any, error) {
	given, ok := opts["resume"]
	if !ok || nil == given {
		return nil, nil
	}
	plugin, ok := f.plugins["resume"].(resumePlugin)
	if !ok {
		return nil, f.inactive(call, "Save() with a resume token", "resume")
	}
	match := matchOf(call.Entity)
	token, err := plugin.Check(given, call.Entity.GetName(), call.Slot,
		func(held any) bool { return utility.SameMatch(call.Ctx, held, match) },
		func(held any) bool { return sameLink(call, held) })
	if nil != err {
		return nil, core.BinaryError(call.Ctx, err)
	}
	return token, nil
}

func matchOf(entity core.ProjectNameEntityBase) map[string]any {
	match, _ := entity.Match().(map[string]any)
	if nil == match {
		match = map[string]any{}
	}
	return match
}

func (f *BinaryFeature) SaveInto(gctx context.Context, call *core.BinaryCall, dir string, opts,
	ctrl map[string]any) error {
	plugin, err := f.fsPlugin(call, "SaveInto()")
	if nil != err {
		return err
	}
	if err := f.allowed(call); nil != err {
		return err
	}
	if given, ok := opts["resume"]; ok && nil != given {
		return call.Ctx.MakeError("binary_resume_invalid", "SaveInto() takes no resume token: resume "+
			"with Save() and the path the partial belongs to.")
	}
	into, err := plugin.Directory(dir)
	if nil != err {
		return core.BinaryError(call.Ctx, err)
	}
	_, err = f.read(gctx, call, opts, ctrl, func(ctx *core.Context, transfer *core.Transfer) (sink, error) {
		given, _ := transfer.Info["name"].(string)
		name := given
		if "" == name {
			own, _ := opts["name"].(string)
			name = SafeName(own)
		}
		if "" == name {
			return nil, ctx.MakeError("binary_path_refused", "The server gave no usable file name, "+
				"and SaveInto() was given none in its name option.")
		}
		// overwrite is the caller's say over the caller's own name only.
		overwrite := "" == given && optBool(opts, "overwrite", false)
		joined, err := plugin.Inside(into, name)
		if nil != err {
			return nil, core.BinaryError(ctx, err)
		}
		file, err := plugin.Target(joined, overwrite)
		if nil != err {
			if coded, ok := err.(interface{ BinaryCode() string }); ok && "" != given &&
				"binary_exists" == coded.BinaryCode() {
				return nil, ctx.MakeError("binary_exists", "The server named the file \""+name+
					"\", and a file of that name exists: a name the server gives never replaces a file.")
			}
			return nil, core.BinaryError(ctx, err)
		}
		made, err := plugin.Sink(file, overwrite, nil)
		if nil != err {
			return nil, core.BinaryError(ctx, err)
		}
		return &fsSink{ctx: ctx, inner: made.(sink)}, nil
	}, "sink", nil)
	return err
}

func (f *BinaryFeature) Put(gctx context.Context, call *core.BinaryCall, source any, opts,
	ctrl map[string]any) error {
	if err := f.allowed(call); nil != err {
		return err
	}
	transfer := f.transfer(call, opts, ctrl)
	if nil != call.Filed {
		if err := f.indirect().Write(gctx, f, call, source, opts, ctrl, transfer); nil != err {
			return err
		}
		f.finish(call, transfer)
		return nil
	}
	if src, ok := core.AsAnySource(source); ok {
		transfer.Total, transfer.HasTotal = src.SourceSize()
	} else if data, ok := source.([]byte); ok {
		transfer.Total, transfer.HasTotal = int64(len(data)), true
	} else if text, ok := source.(string); ok {
		transfer.Total, transfer.HasTotal = int64(len(text)), true
	}

	if algorithm, ok := opts["digest"].(string); ok {
		digest, err := f.uploadDigest(call, source, algorithm)
		if nil != err {
			return err
		}
		transfer.ReprDigest = digest
	}

	reqdata := map[string]any{}
	for k, v := range call.Select {
		reqdata[k] = v
	}
	reqdata["$body"] = source
	if _, err := core.RunBinaryCall(call, reqdata, f.control(gctx, ctrl, transfer)); nil != err {
		return err
	}

	sent(transfer)
	f.finish(call, transfer)
	return nil
}

// An upload whose body went from memory counts its bytes as sent once the
// answer arrives, before anything records the count.
func sent(transfer *core.Transfer) {
	if 0 == transfer.Attempt {
		transfer.Attempt = 1
		transfer.Count = transfer.Total
	}
}

func (f *BinaryFeature) moves(ctx *core.Context) string {
	point := ctx.Point
	response, _ := point["response"].(map[string]any)
	if "raw" == response["kind"] && true == response["binary"] && nil != ctx.Transfer {
		return "read"
	}
	body, _ := point["body"].(map[string]any)
	if ("raw" == body["kind"] && true == body["binary"]) || 0 < len(ctx.Sources) {
		return "write"
	}
	return ""
}

func (f *BinaryFeature) denied(ctx *core.Context, way string) error {
	what := "upload"
	if "read" == way {
		what = "download"
	}
	return ctx.MakeError("binary_denied", "This SDK's binary feature is set not to "+what+
		" bytes (option "+way+": false).")
}

func (f *BinaryFeature) allowed(call *core.BinaryCall) error {
	if !optBool(f.options, call.Direction, true) {
		return f.denied(call.Ctx, call.Direction)
	}
	return nil
}

func (f *BinaryFeature) inactive(call *core.BinaryCall, what string, plugin string) error {
	return call.Ctx.MakeError("binary_feature_inactive", what+" needs the binary feature's "+
		plugin+" plugin, which this SDK does not have active.")
}

func (f *BinaryFeature) streamPlugin(call *core.BinaryCall, what string) (streamPlugin, error) {
	if plugin, ok := f.plugins["stream"].(streamPlugin); ok {
		return plugin, nil
	}
	return nil, f.inactive(call, what, "stream")
}

func (f *BinaryFeature) fsPlugin(call *core.BinaryCall, what string) (fsPlugin, error) {
	if plugin, ok := f.plugins["fs"].(fsPlugin); ok {
		return plugin, nil
	}
	return nil, f.inactive(call, what, "fs")
}

func (f *BinaryFeature) transfer(call *core.BinaryCall, opts map[string]any,
	ctrl map[string]any) *core.Transfer {
	transfer := &core.Transfer{Slot: call.Slot, Direction: call.Direction}
	transfer.IfMatch, _ = opts["ifMatch"].(string)
	transfer.IfNoneMatch, _ = opts["ifNoneMatch"].(string)
	progress, _ := ctrl["progress"].(func(map[string]any))
	var last time.Time
	transfer.Tick = func(final bool) func() {
		now := time.Now()
		if nil == progress || (!final && now.Sub(last) < progressInterval) {
			return nil
		}
		last = now
		var total any
		if transfer.HasTotal {
			total = transfer.Total
		}
		restarted := 1 < transfer.Attempt
		if nil != transfer.Restarted {
			restarted = *transfer.Restarted
		}
		state := map[string]any{
			"slot": transfer.Slot, "direction": transfer.Direction, "count": transfer.Count,
			"total": total, "attempt": transfer.Attempt, "restarted": restarted,
		}
		if transfer.HasPart {
			state["part"] = transfer.Part
		}
		return func() { report(progress, state) }
	}
	if "read" == call.Direction {
		transfer.Ready = func(ctx *core.Context, method string, ask func() (any, error)) (any, error) {
			return f.ready(ctx, transfer, method, ask)
		}
	}
	transfer.Owner = f
	return transfer
}

// The API answers for a file that is still to be made with status 202 and a time
// to wait. A GET is then sent again, after `idle` at the latest, and in one call
// fewer times than `attempts`.
func (f *BinaryFeature) ready(ctx *core.Context, transfer *core.Transfer, method string,
	ask func() (any, error)) (any, error) {
	attempts := core.NumericOption(f.options["attempts"], maxAttempts, 1)
	for {
		fetched, err := ask()
		answer, ok := fetched.(map[string]any)
		if nil != err || !ok || 202 != core.ToInt(answer["status"]) || !strings.EqualFold("GET", method) {
			return fetched, err
		}
		wait, asked := utility.RetryAfterMs(headerValue(answer["headers"], "retry-after"), time.Now().UnixMilli())
		waits := 1 + transfer.Waits
		if !asked || attempts <= int64(waits) {
			return fetched, nil
		}
		transfer.Waits = waits
		utility.CancelBody(fetched)
		if err := f.pause(ctx, wait, ctx.Ctrl.Signal); nil != err {
			return nil, err
		}
	}
}

// Waits as long as an answer asks, after `idle` at the latest.
func (f *BinaryFeature) pause(ctx *core.Context, wait int, signal context.Context) error {
	if _, idle := utility.TransferLimits(ctx); 0 < idle {
		wait = min(wait, idle)
	}
	if nil == signal {
		signal = context.Background()
	}
	timer := time.NewTimer(time.Duration(wait) * time.Millisecond)
	defer timer.Stop()
	select {
	case <-timer.C:
		return nil
	case <-signal.Done():
		return context.Cause(signal)
	}
}

// A report to the caller never changes the transfer it reports on: the
// callback has no error return, so a panic in it is dropped here.
func report(progress func(map[string]any), state map[string]any) {
	defer func() { recover() }()
	progress(state)
}

// The caller's control with the transfer and the cancellation added.
func (f *BinaryFeature) control(gctx context.Context, ctrl map[string]any,
	transfer *core.Transfer) map[string]any {
	out := map[string]any{}
	for k, v := range ctrl {
		out[k] = v
	}
	out["transfer"] = transfer
	out["signal"] = gctx
	return out
}

func (f *BinaryFeature) read(gctx context.Context, call *core.BinaryCall, opts, ctrl map[string]any,
	makeSink func(*core.Context, *core.Transfer) (sink, error), mode string,
	from map[string]any) (*core.Transfer, error) {
	if err := f.allowed(call); nil != err {
		return nil, err
	}
	var asked *core.BinaryRange
	if given, ok := opts["range"]; ok && nil != given {
		r, valid := validRange(given)
		if !valid {
			return nil, call.Ctx.MakeError("binary_range_invalid", "A range is { start, length } "+
				"or { last }, in whole bytes, with length and last at least 1.")
		}
		asked = r
	}
	transfer := f.transfer(call, opts, ctrl)
	transfer.Range = asked
	transfer.AcceptWhole = optBool(opts, "acceptWhole", false)
	transfer.KeepPartial = optBool(opts, "keepPartial", false)
	if nil != from {
		transfer.IfRange, _ = from["etag"].(string)
		transfer.ResumeFrom = from
	}
	transfer.Streamed = "defer" == mode
	transfer.Receive = func(ctx *core.Context, response *core.Response) error {
		return f.receive(gctx, ctx, call, response, transfer, makeSink, mode)
	}

	if nil != call.Filed {
		if err := f.indirect().Read(gctx, f, call, opts, ctrl, transfer); nil != err {
			return nil, err
		}
	} else if _, err := core.RunBinaryCall(call, call.Select, f.control(gctx, ctrl, transfer)); nil != err {
		return nil, err
	}

	if "defer" != mode {
		f.finish(call, transfer)
	}
	return transfer, nil
}

func (f *BinaryFeature) finish(call *core.BinaryCall, transfer *core.Transfer) {
	f.record(call, transfer)
	transfer.Report(true)
}

func (f *BinaryFeature) record(call *core.BinaryCall, transfer *core.Transfer) {
	if nil == transfer.Info {
		return
	}
	if holder, ok := call.Entity.(infoHolder); ok {
		holder.SetBinaryInfo(call.Slot, transfer.Info)
	}
}

func (f *BinaryFeature) receive(gctx context.Context, ctx *core.Context, call *core.BinaryCall,
	response *core.Response,
	transfer *core.Transfer, makeSink func(*core.Context, *core.Transfer) (sink, error),
	mode string) error {
	next, closeBody := bodyChunks(response)
	expect, err := f.expect(ctx, response, transfer, mode)
	if nil != err {
		closeBody()
		return err
	}

	chunks := f.verified(gctx, ctx, next, transfer, expect)
	if "defer" == mode || nil == makeSink {
		transfer.Chunks = reported(ctx, func() ([]byte, error) {
			chunk, err := chunks()
			if nil != err {
				closeBody()
			}
			return chunk, err
		})
		transfer.Cancel = closeBody
		return nil
	}

	out, err := makeSink(ctx, transfer)
	if nil != err {
		closeBody()
		return err
	}

	// A sink that can be kept is resumed through, where the plugin is.
	if plugin, ok := f.plugins["resume"].(resumePlugin); ok {
		if file, ok := out.(*fsSink); ok && file.keepable() {
			return core.BinaryError(ctx, plugin.Receive(&resumeJob{f: f, gctx: gctx, ctx: ctx, call: call,
				transfer: transfer, first: response, expect: expect, out: file}))
		}
	}
	for {
		chunk, err := chunks()
		if io.EOF == err {
			break
		}
		if nil == err {
			err = out.Write(chunk)
		}
		if nil != err {
			out.Abort()
			closeBody()
			return err
		}
	}
	closeBody()
	return out.Commit()
}

// The checks an answer must pass before a byte of it is taken, and what its
// body must then add up to.
func (f *BinaryFeature) expect(ctx *core.Context, response *core.Response, transfer *core.Transfer,
	mode string) (*expectation, error) {
	var headers any
	status := 0
	statusText := ""
	if nil != response {
		headers, status, statusText = response.Headers, response.Status, response.StatusText
	}
	info := map[string]any{"status": status}
	transfer.Status = status
	transfer.Info = info

	// Only a 200, or a 206 to a range, carries the file; any other answer is
	// its status's error, before a sink exists.
	if 200 != status && 206 != status {
		failed := ctx.MakeError("request_status", "request: "+strconv.Itoa(status)+": "+statusText)
		failed.Status = status
		return nil, failed
	}

	mtype, err := core.AnsweredFile(ctx, headers, optBool(f.options, "identity", true), transfer.Media)
	if nil != err {
		return nil, err
	}
	encoded := "" != core.ContentCoding(headers)
	info["type"] = mtype

	if etag := headerValue(headers, "etag"); "" != etag {
		info["etag"] = etag
	}
	if name := DispositionName(headerValue(headers, "content-disposition")); "" != name {
		info["name"] = name
	}

	expect := &expectation{}
	if !encoded {
		declared, stated, fits := core.HeaderInteger(headers, "content-length")
		if !fits {
			return nil, ctx.MakeError("binary_too_large", "response: body declares a length that does "+
				"not fit a safe integer")
		}
		expect.length, expect.hasLength = declared, stated
	}
	declared, hasDeclared := expect.length, expect.hasLength

	asked := transfer.Range
	if 206 == status {
		answered := core.ContentRange(headerValue(headers, "content-range"))
		if !core.RangeAnswered(asked, answered) {
			if nil != transfer.ResumeFrom {
				return nil, ctx.MakeError("binary_resume_invalid", "The resume token does not fit this "+
					"download: the server answered a range other than the rest of the file.")
			}
			msg := "The server answered part of a file where the whole was asked for."
			if nil != asked {
				msg = "The server answered a range other than the one asked for (" +
					strings.TrimPrefix(asked.Header(), "bytes=") + ")."
			}
			return nil, ctx.MakeError("binary_truncated", msg)
		}
		expect.length, expect.hasLength = answered.Last-answered.First+1, true
		rng := map[string]any{"start": answered.First, "end": answered.Last}
		if answered.HasTotal {
			rng["total"] = answered.Total
			info["size"] = answered.Total
		}
		info["range"] = rng
	} else if nil != asked && !transfer.AcceptWhole {
		return nil, ctx.MakeError("binary_range_ignored", "The server answered the whole file where a "+
			"range was asked for; pass acceptWhole: true to take it.")
	} else if hasDeclared {
		info["size"] = declared
	}

	transfer.Total, transfer.HasTotal = expect.length, expect.hasLength

	memory := "memory" == mode
	max := core.NumericOption(core.Option(ctx, core.OPTION["limit.buffer"]), 16777216, 0)
	if memory && expect.hasLength && expect.length > max {
		return nil, ctx.MakeError("binary_too_large", "response: body of "+
			strconv.FormatInt(expect.length, 10)+" bytes exceeds "+core.OptionPath("limit.buffer")+
			" ("+strconv.FormatInt(max, 10)+" bytes)")
	}
	if memory {
		expect.cap, expect.capName, expect.hasCap = max, core.OptionPath("limit.buffer"), true
	} else if !expect.hasLength {
		expect.cap, expect.capName, expect.hasCap = optNumber(f.options, "maxBytes", 1073741824),
			core.FeaturePath("binary", "maxBytes"), true
	}

	// Of the whole file: what its link states, and a Repr-Digest.
	whole := 200 == status
	algorithm, value, invalid := "", "", false
	if whole && nil != transfer.Digest {
		algorithm, value = transfer.Digest.Algorithm, transfer.Digest.Value
	} else {
		algorithm, value, invalid = OfferedDigest(headerValue(headers, "content-digest"))
	}
	if "" == algorithm && whole {
		algorithm, value, invalid = OfferedDigest(headerValue(headers, "repr-digest"))
	}
	// Both digest fields cover the coded bytes (RFC 9530), and a coded answer
	// reaches the SDK decoded: neither can be compared.
	if encoded && "" != algorithm && !invalid {
		info["digest"] = map[string]any{"algorithm": algorithm, "verified": false, "reason": "coded"}
	}
	if encoded {
		algorithm, value, invalid = "", "", false
	}
	if invalid {
		return nil, ctx.MakeError("binary_digest_mismatch", "The server's "+algorithm+
			" digest is not a base64 value.")
	}
	requireDigest := optBool(f.options, "requireDigest", false)
	// A resume's partial answer: the plugin asks for a digest of the whole file.
	resuming := 206 == status && nil != transfer.ResumeFrom
	if "" == algorithm && requireDigest && !resuming {
		if encoded {
			return nil, ctx.MakeError("binary_digest_required", "The server answered a coded file, "+
				"whose digest cannot be verified, and this SDK requires one (option "+
				core.FeaturePath("binary", "requireDigest")+").")
		}
		return nil, ctx.MakeError("binary_digest_required", "The server offered no SHA-256 or SHA-512 "+
			"digest, and this SDK requires one (option "+core.FeaturePath("binary", "requireDigest")+").")
	}
	if "" != algorithm {
		plugin, has := f.plugins["digest"].(digestPlugin)
		if !has && requireDigest {
			return nil, ctx.MakeError("binary_feature_inactive", "A digest cannot be verified without the "+
				"binary feature's digest plugin, which this SDK does not have active.")
		}
		info["digest"] = map[string]any{"algorithm": algorithm, "verified": false}
		if has {
			expect.algorithm, expect.digest, expect.hasher = algorithm, value, plugin.Hasher(algorithm)
		}
	}

	return expect, nil
}

// The body's chunks, counted and hashed as they pass; the last read fails
// when the count or the digest is not what the answer declared.
func (f *BinaryFeature) verified(gctx context.Context, ctx *core.Context, next func() ([]byte, error),
	transfer *core.Transfer, expect *expectation) func() ([]byte, error) {
	started := false
	done := false
	aborted := func() error {
		return ctx.MakeError("request_aborted", "request: aborted by the caller's context")
	}
	return func() ([]byte, error) {
		if done {
			return nil, io.EOF
		}
		if !started {
			started = true
			transfer.Attempt++
			transfer.Count = 0
		}
		for {
			if nil != gctx.Err() {
				done = true
				return nil, aborted()
			}
			chunk, err := next()
			if io.EOF == err {
				break
			}
			if nil != err {
				done = true
				if nil != gctx.Err() {
					return nil, aborted()
				}
				return nil, core.BodyFailure(ctx, err, transfer.Count, expect.length, expect.hasLength)
			}
			if 0 == len(chunk) {
				continue
			}
			transfer.Count += int64(len(chunk))
			if more := core.LengthFailure(ctx, transfer.Count, expect.length, expect.hasLength, false); nil != more {
				done = true
				return nil, more
			}
			if expect.hasCap && expect.cap < transfer.Count {
				done = true
				return nil, ctx.MakeError("binary_too_large", "response: body is longer than "+
					expect.capName+" ("+strconv.FormatInt(expect.cap, 10)+" bytes)")
			}
			if nil != expect.hasher {
				expect.hasher.Write(chunk)
			}
			transfer.Report(false)
			return chunk, nil
		}

		done = true
		if short := core.LengthFailure(ctx, transfer.Count, expect.length, expect.hasLength, true); nil != short {
			return nil, short
		}
		if nil != expect.hasher {
			if base64.StdEncoding.EncodeToString(expect.hasher.Sum(nil)) != expect.digest {
				return nil, ctx.MakeError("binary_digest_mismatch", "The file does not match its "+
					expect.algorithm+" digest.")
			}
			if digest, ok := transfer.Info["digest"].(map[string]any); ok {
				digest["verified"] = true
			}
		}
		return nil, io.EOF
	}
}

// A Stream() completes its operation before it is read, so a failure while
// it is read takes the operation's prefix here, as any other call's does.
func reported(ctx *core.Context, next func() ([]byte, error)) func() ([]byte, error) {
	opname := "unknown operation"
	if nil != ctx && nil != ctx.Op && "" != ctx.Op.Name && "_" != ctx.Op.Name {
		opname = ctx.Op.Name
	}
	prefix := "ProjectNameSDK: " + opname + ": "
	return func() ([]byte, error) {
		chunk, err := next()
		if coded, ok := err.(*core.ProjectNameError); ok && "" != coded.Code &&
			!strings.HasPrefix(coded.Msg, prefix) {
			coded.Msg = prefix + coded.Msg
		}
		return chunk, err
	}
}

func (f *BinaryFeature) uploadDigest(call *core.BinaryCall, source any, algorithm string) (string, error) {
	plugin, ok := f.plugins["digest"].(digestPlugin)
	if !ok {
		return "", f.inactive(call, "Put() with a digest", "digest")
	}
	hasher := plugin.Hasher(algorithm)
	if nil == hasher {
		return "", call.Ctx.MakeError("binary_source_refused", "A digest is sha-256 or sha-512.")
	}
	src, isSource := core.AsAnySource(source)
	if !isSource {
		switch source.(type) {
		case []byte, string:
			src = core.BinaryMaker{}.Bytes(source, nil)
		}
	}
	if nil == src || !src.Replayable() {
		return "", call.Ctx.MakeError("binary_source_refused", "A digest is sent only for a source "+
			"that can be read twice: bytes or a file.")
	}
	reader, err := src.Open()
	if nil != err {
		return "", core.BinaryError(call.Ctx, err)
	}
	defer reader.Close()
	if _, err := io.Copy(hasher, reader); nil != err {
		return "", core.BinaryError(call.Ctx, err)
	}
	return algorithm + "=:" + base64.StdEncoding.EncodeToString(hasher.Sum(nil)) + ":", nil
}

// Collects a download in memory, within maxBuffer.
type memorySink struct {
	into *core.Transfer
	buf  bytes.Buffer
}

func (s *memorySink) Write(chunk []byte) error {
	s.buf.Write(chunk)
	return nil
}

func (s *memorySink) Commit() error {
	s.into.Bytes = s.buf.Bytes()
	return nil
}

func (s *memorySink) Abort() {
	s.buf.Reset()
}

// A plugin's file sink, its refusals raised as the SDK's errors.
type fsSink struct {
	ctx   *core.Context
	inner sink
}

func (s *fsSink) Write(chunk []byte) error { return core.BinaryError(s.ctx, s.inner.Write(chunk)) }
func (s *fsSink) Abort()                   { s.inner.Abort() }

func (s *fsSink) Commit() error {
	if err := s.inner.Commit(); nil != err {
		return core.BinaryError(s.ctx, err)
	}
	return nil
}

func (s *fsSink) keepable() bool {
	_, ok := s.inner.(partialSink)
	return ok
}

func (s *fsSink) partial() partialSink {
	return s.inner.(partialSink)
}

func (s *fsSink) Size() int64     { return s.partial().Size() }
func (s *fsSink) Truncate() error { return core.BinaryError(s.ctx, s.partial().Truncate()) }
func (s *fsSink) Sha256() string  { return s.partial().Sha256() }
func (s *fsSink) Part() string    { return s.partial().Part() }
func (s *fsSink) Keep()           { s.partial().Keep() }

func (s *fsSink) Read() func() ([]byte, error) {
	next := s.partial().Read()
	return func() ([]byte, error) {
		chunk, err := next()
		if nil != err && io.EOF != err {
			return nil, core.BinaryError(s.ctx, err)
		}
		return chunk, err
	}
}
