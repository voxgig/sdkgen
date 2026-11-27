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
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"GOMODULE/core"
)

const progressInterval = 100 * time.Millisecond

const chunkSize = 65536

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
	Sink(file string, overwrite bool) (any, error)
}

type digestPlugin interface {
	Hasher(algorithm string) hash.Hash
}

type sink interface {
	Write(chunk []byte) error
	Commit() error
	Abort()
}

var unsafeChars = regexp.MustCompile(`[\x00-\x1f\x7f:*?"<>|]`)
var trailing = regexp.MustCompile(`[. ]+$`)
var reserved = regexp.MustCompile(`(?i)^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)`)

// The name a server gives a file, made safe to join to a directory: its base
// name, without control or reserved characters, never `.` or `..`.
func SafeName(name string) string {
	base := name
	if at := strings.LastIndexAny(base, "/\\"); 0 <= at {
		base = base[at+1:]
	}
	base = trailing.ReplaceAllString(unsafeChars.ReplaceAllString(base, ""), "")
	if "" == strings.TrimSpace(strings.ReplaceAll(base, ".", "")) {
		return ""
	}
	if reserved.MatchString(base) {
		base = "_" + base
	}
	for 255 < len(base) {
		_, size := utf8.DecodeLastRuneInString(base)
		base = base[:len(base)-size]
	}
	return base
}

var extName = regexp.MustCompile(`(?i)filename\*\s*=\s*[^']*'[^']*'([^;]*)`)
var plainName = regexp.MustCompile(`(?i)filename\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^;]*))`)
var escaped = regexp.MustCompile(`\\(.)`)

// RFC 6266: an extended `filename*` wins over a plain `filename`.
func DispositionName(header string) string {
	if m := extName.FindStringSubmatch(header); nil != m {
		if decoded, err := url.PathUnescape(strings.TrimSpace(m[1])); nil == err {
			return SafeName(decoded)
		}
	}
	m := plainName.FindStringSubmatch(header)
	if nil == m {
		return ""
	}
	if strings.Contains(m[0], "\"") {
		return SafeName(escaped.ReplaceAllString(m[1], "$1"))
	}
	return SafeName(strings.TrimSpace(m[2]))
}

var digestItem = regexp.MustCompile(`(?i)^\s*([a-z0-9-]+)\s*=\s*:([A-Za-z0-9+/=]*):\s*$`)

// Digest fields: the strongest SHA-2 digest offered, if any.
func OfferedDigest(header string) (string, string) {
	found := map[string]string{}
	for _, item := range strings.Split(header, ",") {
		if m := digestItem.FindStringSubmatch(item); nil != m {
			found[strings.ToLower(m[1])] = m[2]
		}
	}
	for _, alg := range digests {
		if value, ok := found[alg]; ok {
			return alg, value
		}
	}
	return "", ""
}

func essence(mtype string) string {
	return strings.ToLower(strings.TrimSpace(strings.SplitN(mtype, ";", 2)[0]))
}

// A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
func declaredType(point map[string]any, answered string) bool {
	res, _ := point["response"].(map[string]any)
	declared := []string{}
	if media, ok := res["media"].(string); ok {
		declared = append(declared, essence(media))
	}
	if alts, ok := res["alternatives"].([]any); ok {
		for _, alt := range alts {
			if am, ok := alt.(map[string]any); ok {
				if media, ok := am["media"].(string); ok {
					declared = append(declared, essence(media))
				}
			}
		}
	}
	for _, media := range declared {
		if "" == media || "" == answered {
			continue
		}
		if media == answered || "*/*" == media ||
			(strings.HasSuffix(media, "/*") && strings.HasPrefix(answered, media[:len(media)-1])) {
			return true
		}
	}
	return false
}

func wholeNumber(value any, min int64) (int64, bool) {
	switch n := value.(type) {
	case int:
		return int64(n), int64(n) >= min
	case int64:
		return n, n >= min
	case float64:
		return int64(n), n == float64(int64(n)) && int64(n) >= min
	}
	return 0, false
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
	return &core.BinaryRange{Start: start, Length: length}, okStart && okLength
}

func optBool(opts map[string]any, key string, dflt bool) bool {
	if b, ok := opts[key].(bool); ok {
		return b
	}
	return dflt
}

func optNumber(opts map[string]any, key string, dflt int64) int64 {
	if n, ok := wholeNumber(opts[key], 0); ok {
		return n
	}
	return dflt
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
		for _, body := range []any{response.Stream, response.Body} {
			if c, ok := body.(io.Closer); ok {
				c.Close()
			}
		}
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

	options map[string]any
	plugins map[string]any
	mine    sync.Map
	mu      sync.Mutex
	info    map[any]map[string]map[string]any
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
	f.plugins = map[string]any{}
	f.info = map[any]map[string]map[string]any{}
	for _, plugin := range core.FeaturePlugins(f.Name) {
		if p, ok := plugin.(named); ok {
			f.plugins[p.PluginName()] = plugin
		}
	}
	if f.Active && nil != ctx.Client {
		ctx.Client.SetBinarySeam(f)
	}
}

// The names of the plugins this SDK was generated with and holds active.
func (f *BinaryFeature) Plugins() []string {
	out := []string{}
	for _, name := range []string{"digest", "fs", "stream"} {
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

func (f *BinaryFeature) Info(entity any, slot string) map[string]any {
	f.mu.Lock()
	info := f.info[entity][slot]
	f.mu.Unlock()
	return copyInfo(info)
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
// transfer of this feature's also gets its headers.
func (f *BinaryFeature) PreRequest(ctx *core.Context) {
	if way := f.moves(ctx); "" != way && !optBool(f.options, way, true) {
		ctx.Out["request"] = f.denied(ctx, way)
		return
	}

	transfer := ctx.Transfer
	if _, mine := f.mine.Load(transfer); nil == transfer || !mine || nil == ctx.Spec {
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

	if "read" == transfer.Direction {
		if nil != transfer.Range {
			set("range", transfer.Range.Header())
		}
		if optBool(f.options, "identity", true) {
			set("accept-encoding", "identity")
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

// What an upload's answer says of the stored version.
func (f *BinaryFeature) PreDone(ctx *core.Context) {
	transfer := ctx.Transfer
	if _, mine := f.mine.Load(transfer); nil == transfer || !mine || "write" != transfer.Direction {
		return
	}
	info := map[string]any{"size": transfer.Count}
	if nil != ctx.Result {
		info["status"] = ctx.Result.Status
		if etag := headerValue(ctx.Result.Headers, "etag"); "" != etag {
			info["etag"] = etag
		}
		transfer.Status = ctx.Result.Status
	}
	transfer.Info = info
}

func (f *BinaryFeature) Bytes(gctx context.Context, call *core.BinaryCall, opts,
	ctrl map[string]any) ([]byte, error) {
	transfer, err := f.read(gctx, call, opts, ctrl, func(_ *core.Context, into *core.Transfer) (sink, error) {
		return &memorySink{into: into}, nil
	}, "memory")
	if nil != err {
		return nil, err
	}
	if nil == transfer.Bytes {
		return []byte{}, nil
	}
	return transfer.Bytes, nil
}

func (f *BinaryFeature) Stream(gctx context.Context, call *core.BinaryCall, opts,
	ctrl map[string]any) (core.BinaryReader, error) {
	plugin, err := f.streamPlugin(call, "Stream()")
	if nil != err {
		return nil, err
	}
	transfer, err := f.read(gctx, call, opts, ctrl, nil, "defer")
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
		func() { transfer.Tick(true) }).(core.BinaryReader), nil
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
	}, "sink")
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
	overwrite := optBool(opts, "overwrite", false)
	file, err := plugin.Target(path, overwrite)
	if nil != err {
		return core.BinaryError(call.Ctx, err)
	}
	_, err = f.read(gctx, call, opts, ctrl, func(ctx *core.Context, _ *core.Transfer) (sink, error) {
		made, err := plugin.Sink(file, overwrite)
		if nil != err {
			return nil, core.BinaryError(ctx, err)
		}
		return &fsSink{ctx: ctx, inner: made.(sink)}, nil
	}, "sink")
	return err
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
	into, err := plugin.Directory(dir)
	if nil != err {
		return core.BinaryError(call.Ctx, err)
	}
	overwrite := optBool(opts, "overwrite", false)
	_, err = f.read(gctx, call, opts, ctrl, func(ctx *core.Context, transfer *core.Transfer) (sink, error) {
		name, _ := transfer.Info["name"].(string)
		if "" == name {
			given, _ := opts["name"].(string)
			name = SafeName(given)
		}
		if "" == name {
			return nil, ctx.MakeError("binary_path_refused", "The server gave no usable file name, "+
				"and SaveInto() was given none in its name option.")
		}
		joined, err := plugin.Inside(into, name)
		if nil != err {
			return nil, core.BinaryError(ctx, err)
		}
		file, err := plugin.Target(joined, overwrite)
		if nil != err {
			return nil, core.BinaryError(ctx, err)
		}
		made, err := plugin.Sink(file, overwrite)
		if nil != err {
			return nil, core.BinaryError(ctx, err)
		}
		return &fsSink{ctx: ctx, inner: made.(sink)}, nil
	}, "sink")
	return err
}

func (f *BinaryFeature) Put(gctx context.Context, call *core.BinaryCall, source any, opts,
	ctrl map[string]any) error {
	if err := f.allowed(call); nil != err {
		return err
	}
	transfer := f.transfer(call, opts, ctrl)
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

	if 0 == transfer.Attempt {
		transfer.Attempt = 1
		transfer.Count = transfer.Total
	}
	f.finish(call, transfer)
	return nil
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
	transfer.Tick = func(final bool) {
		now := time.Now()
		if nil != progress && (final || progressInterval <= now.Sub(last)) {
			last = now
			var total any
			if transfer.HasTotal {
				total = transfer.Total
			}
			progress(map[string]any{
				"slot": transfer.Slot, "direction": transfer.Direction, "count": transfer.Count,
				"total": total, "attempt": transfer.Attempt, "restarted": 1 < transfer.Attempt,
			})
		}
	}
	f.mine.Store(transfer, true)
	return transfer
}

// The caller's control with the transfer and the cancellation added.
func (f *BinaryFeature) control(gctx context.Context, ctrl map[string]any,
	transfer *core.Transfer) map[string]any {
	out := map[string]any{}
	for k, v := range ctrl {
		out[k] = v
	}
	out["transfer"] = transfer
	out["context"] = gctx
	return out
}

func (f *BinaryFeature) read(gctx context.Context, call *core.BinaryCall, opts, ctrl map[string]any,
	makeSink func(*core.Context, *core.Transfer) (sink, error), mode string) (*core.Transfer, error) {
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
	transfer.Receive = func(ctx *core.Context, response *core.Response) error {
		return f.receive(gctx, ctx, response, transfer, makeSink, mode)
	}

	if _, err := core.RunBinaryCall(call, call.Select, f.control(gctx, ctrl, transfer)); nil != err {
		return nil, err
	}

	if "defer" != mode {
		f.finish(call, transfer)
	}
	return transfer, nil
}

func (f *BinaryFeature) finish(call *core.BinaryCall, transfer *core.Transfer) {
	transfer.Tick(true)
	f.record(call, transfer)
}

func (f *BinaryFeature) record(call *core.BinaryCall, transfer *core.Transfer) {
	if nil == transfer.Info {
		return
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	slots := f.info[call.Entity]
	if nil == slots {
		slots = map[string]map[string]any{}
		f.info[call.Entity] = slots
	}
	slots[call.Slot] = transfer.Info
}

func (f *BinaryFeature) receive(gctx context.Context, ctx *core.Context, response *core.Response,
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
		transfer.Chunks = func() ([]byte, error) {
			chunk, err := chunks()
			if nil != err {
				closeBody()
			}
			return chunk, err
		}
		transfer.Cancel = closeBody
		return nil
	}

	out, err := makeSink(ctx, transfer)
	if nil != err {
		closeBody()
		return err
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
	if nil != response {
		headers, status = response.Headers, response.Status
	}
	info := map[string]any{"status": status}
	transfer.Status = status
	transfer.Info = info

	encoding := essence(headerValue(headers, "content-encoding"))
	encoded := "" != encoding && "identity" != encoding
	if encoded && optBool(f.options, "identity", true) {
		return nil, ctx.MakeError("binary_type_unexpected", "The server answered a file compressed ("+
			"content-encoding "+encoding+"), which a file transfer never decodes.")
	}

	mtype := essence(headerValue(headers, "content-type"))
	if !declaredType(ctx.Point, mtype) {
		shown := mtype
		if "" == shown {
			shown = "no media type"
		}
		response, _ := ctx.Point["response"].(map[string]any)
		declared, _ := response["media"].(string)
		return nil, ctx.MakeError("binary_type_unexpected", "The server answered "+shown+
			" where the operation declares "+essence(declared)+".")
	}
	info["type"] = mtype

	if etag := headerValue(headers, "etag"); "" != etag {
		info["etag"] = etag
	}
	if name := DispositionName(headerValue(headers, "content-disposition")); "" != name {
		info["name"] = name
	}

	expect := &expectation{}
	clen := strings.TrimSpace(headerValue(headers, "content-length"))
	declared, derr := strconv.ParseInt(clen, 10, 64)
	hasDeclared := nil == derr && regexp.MustCompile(`^\d+$`).MatchString(clen) && !encoded
	expect.length, expect.hasLength = declared, hasDeclared

	asked := transfer.Range
	if 206 == status {
		m := regexp.MustCompile(`(?i)^bytes\s+(\d+)-(\d+)/(\d+|\*)$`).
			FindStringSubmatch(strings.TrimSpace(headerValue(headers, "content-range")))
		var first, lastbyte, total int64 = -1, -2, -1
		if nil != m {
			first, _ = strconv.ParseInt(m[1], 10, 64)
			lastbyte, _ = strconv.ParseInt(m[2], 10, 64)
			if "*" != m[3] {
				total, _ = strconv.ParseInt(m[3], 10, 64)
			}
		}
		ok := false
		if nil != asked && nil != m {
			if 0 < asked.Last {
				if 0 > total {
					ok = lastbyte-first+1 <= asked.Last
				} else {
					shortest := asked.Last
					if total < shortest {
						shortest = total
					}
					ok = lastbyte == total-1 && lastbyte-first+1 == shortest
				}
			} else {
				end := asked.Start + asked.Length - 1
				ok = first == asked.Start && first <= lastbyte && (lastbyte == end ||
					(0 <= total && lastbyte == total-1 && lastbyte < end))
			}
		}
		if !ok {
			msg := "The server answered part of a file where the whole was asked for."
			if nil != asked {
				msg = "The server answered a range other than the one asked for (" +
					strings.TrimPrefix(asked.Header(), "bytes=") + ")."
			}
			return nil, ctx.MakeError("binary_truncated", msg)
		}
		expect.length, expect.hasLength = lastbyte-first+1, true
		rng := map[string]any{"start": first, "end": lastbyte}
		if 0 <= total {
			rng["total"] = total
			info["size"] = total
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
	max := optNumber(ctx.Options, "maxBuffer", 16777216)
	if memory && expect.hasLength && expect.length > max {
		return nil, ctx.MakeError("binary_too_large", "response: body of "+
			strconv.FormatInt(expect.length, 10)+" bytes exceeds maxBuffer ("+
			strconv.FormatInt(max, 10)+" bytes)")
	}
	if memory {
		expect.cap, expect.capName, expect.hasCap = max, "maxBuffer", true
	} else if !expect.hasLength {
		expect.cap, expect.capName, expect.hasCap = optNumber(f.options, "maxBytes", 1073741824), "maxBytes", true
	}

	algorithm, value := OfferedDigest(headerValue(headers, "content-digest"))
	if "" == algorithm && 206 != status {
		algorithm, value = OfferedDigest(headerValue(headers, "repr-digest"))
	}
	requireDigest := optBool(f.options, "requireDigest", false)
	if "" == algorithm && requireDigest {
		return nil, ctx.MakeError("binary_digest_required", "The server offered no SHA-256 or SHA-512 "+
			"digest, and this SDK requires one (option requireDigest).")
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
				return nil, ctx.MakeError("request_aborted", "request: aborted by the caller's context")
			}
			chunk, err := next()
			if io.EOF == err {
				break
			}
			if nil != err {
				done = true
				if nil != gctx.Err() {
					return nil, ctx.MakeError("request_aborted", "request: aborted by the caller's context")
				}
				return nil, err
			}
			if 0 == len(chunk) {
				continue
			}
			transfer.Count += int64(len(chunk))
			if expect.hasLength && expect.length < transfer.Count {
				done = true
				return nil, ctx.MakeError("binary_truncated", "The server sent more than the "+
					strconv.FormatInt(expect.length, 10)+" bytes it declared.")
			}
			if expect.hasCap && expect.cap < transfer.Count {
				done = true
				return nil, ctx.MakeError("binary_too_large", "response: body is longer than "+
					expect.capName+" ("+strconv.FormatInt(expect.cap, 10)+" bytes)")
			}
			if nil != expect.hasher {
				expect.hasher.Write(chunk)
			}
			transfer.Tick(false)
			return chunk, nil
		}

		done = true
		if expect.hasLength && transfer.Count != expect.length {
			return nil, ctx.MakeError("binary_truncated", "The server sent "+
				strconv.FormatInt(transfer.Count, 10)+" of the "+strconv.FormatInt(expect.length, 10)+
				" bytes it declared.")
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
