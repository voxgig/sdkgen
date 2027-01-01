package binary

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"io"
	"maps"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/core/session"
	"GOMODULE/utility"
)

// This near its end, a link that has been used, or that a record held, is
// asked for again.
const linkMargin = time.Minute

// Another link would be answered the same: too large, a wrong range, too often.
var standing = []int{413, 416, 429}

var gone = []int{401, 403, 410}

// The methods that move a file, by its direction.
var movers = map[string][]string{"read": {"GET"}, "write": {"PUT", "POST", "PATCH"}}

const formFile = "file"

// Begins the path of a part that stands in a header of the answer.
const headerPath = "header:"

// A URL, or a path from the root of its server: any other text is relative to
// the path of the answer that it stands in.
var rooted = regexp.MustCompile(`(?i)^\s*(?:[a-z][a-z0-9+.-]*:)?[/\\]`)

const octetMedia = "application/octet-stream"

var hexDigests = map[int]string{64: "sha-256", 128: "sha-512"}
var base64Digests = map[int]string{43: "sha-256", 86: "sha-512"}

var digestField = regexp.MustCompile(`(?i)^sha-(?:256|512)=:([A-Za-z0-9+/]+={0,2}):$`)
var base64Text = regexp.MustCompile(`^[A-Za-z0-9+/]+$`)

// The form that a link takes its file in: the fields it states, then the file.
type linkForm struct {
	fields map[string]any
	file   string
}

type fileLink struct {
	linkAt
	relative bool
	// That of a file's one request. An upload session's have their own.
	method string
	// What the operation that ends a write takes from the link's answer.
	completes map[string]any
	digest    *core.FileDigest
	ends      *linkEnd
	used      bool
}

// The entity's state, read and set without its hooks.
type stateHolder interface {
	HeldData() any
	HeldMatch() map[string]any
	Hold(data any, match map[string]any)
}

// The value a part's path names, in an answer's record or among its headers.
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

// Nil where the link states no field, and names none for the file.
func formOf(stated any, named string) *linkForm {
	form := &linkForm{fields: map[string]any{}, file: named}
	if "" == named {
		form.file = formFile
	}
	for name, value := range core.NameMap(stated) {
		if nil != value && form.file != name {
			form.fields[name] = value
		}
	}
	if "" == named && 0 == len(form.fields) {
		return nil
	}
	return form
}

// A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field.
// Anything else counts as none.
func digestOf(stated any) *core.FileDigest {
	text, _ := stated.(string)
	text = strings.TrimSpace(text)
	if raw, err := hex.DecodeString(text); nil == err && "" != hexDigests[len(text)] {
		return &core.FileDigest{Algorithm: hexDigests[len(text)], Value: base64.StdEncoding.EncodeToString(raw)}
	}
	bare, field := text, digestField.FindStringSubmatch(text)
	if nil != field {
		bare = field[1]
	}
	bare = strings.TrimRight(bare, "=")
	algorithm := base64Digests[len(bare)]
	if "" == algorithm || !base64Text.MatchString(bare) ||
		(nil != field && !strings.HasPrefix(strings.ToLower(text), algorithm)) {
		return nil
	}
	return &core.FileDigest{Algorithm: algorithm, Value: bare + strings.Repeat("=", (4-len(bare)%4)%4)}
}

// One call by a link: the operation that hands the link out, and within its
// run the leg, the request at the link's URL, or the requests of the upload
// session that it opens.
type linkCall struct {
	f        *BinaryFeature
	gctx     context.Context
	call     *core.BinaryCall
	transfer *core.Transfer
	peek     bool
	link     *fileLink
	// Whether the link is one the entity's record held before the call.
	held  bool
	links int
	legs  int
	// The operation's run: its control says whether it failed.
	ran *core.Context
	// What a write was given for an upload session: its options, and the token of
	// one that it takes up again.
	opts  map[string]any
	token map[string]any
}

func (c *linkCall) run(opts, ctrl map[string]any) error {
	if link, ok := c.call.Entity.(*linkEntity); ok {
		return c.alone(link, ctrl)
	}
	return c.operate(opts, ctrl)
}

func (c *linkCall) write(given any, opts, ctrl map[string]any) error {
	source, err := c.sourceOf(given, opts["digest"])
	if nil != err {
		return err
	}
	if nil != source {
		c.transfer.Source = source
		c.transfer.Total, c.transfer.HasTotal = source.SourceSize()
	}
	// A stream that no request came to read is let go all the same.
	if held, ok := source.(interface{ Release() }); ok {
		defer held.Release()
	}
	c.opts = opts
	if err := c.sessions(); nil != err {
		return err
	}
	return c.run(opts, ctrl)
}

// What a write was handed, checked before a link to it is asked for. Nil where
// the call is given up on as its stream is read: its run then says so.
func (c *linkCall) sourceOf(given any, digest any) (core.BinarySourceBase, error) {
	ctx := c.call.Ctx
	if nil != digest {
		return nil, ctx.MakeError("binary_link_refused", "The digest option sends a header, and a file sent "+
			"to a link goes with none but those that the link states.")
	}
	source := core.SourceOf(given)
	if reader, ok := given.(io.Reader); ok && nil == source {
		held, err := utility.StreamBytes(ctx, reader, c.gctx)
		if nil != err && nil != c.gctx.Err() {
			return nil, nil
		}
		if nil != err {
			return nil, err
		}
		source = core.SourceOf(held)
	}
	if nil == source {
		return nil, ctx.MakeError("binary_source_refused", "Put() takes bytes, a string, a reader or a "+
			"source built by client.Binary.")
	}
	if source.Spent() {
		return nil, ctx.MakeError("binary_source_spent", "A stream source is read once, and this one "+
			"has been: build a new one to send it again.")
	}
	return source, nil
}

// What the upload sessions that this call may open ask of it, checked before
// any request: a file that none of its links takes is refused at once.
func (c *linkCall) sessions() error {
	stated := func() []map[string]any {
		if link, ok := c.call.Entity.(*linkEntity); ok {
			return c.facts(map[string]any{"links": []any{link.fact("write")}})
		}
		action, _ := c.call.Select["$action"].(string)
		out := []map[string]any{}
		for _, point := range pointsOf(c.call.Ctx, c.call.Entity.GetName(), c.call.Op) {
			if action == actionOf(point) {
				out = append(out, c.facts(point)...)
			}
		}
		return out
	}
	if given := c.opts["resume"]; nil != given {
		dialects := []any{}
		for _, fact := range stated() {
			if dialect := fact["session"]; nil != dialect {
				dialects = append(dialects, dialect)
			}
		}
		token, err := c.resumed(given, dialects)
		if nil != err {
			return err
		}
		c.token = token
	}
	var refusal error
	for _, fact := range stated() {
		if nil == fact["session"] {
			return nil
		}
		_, err := c.dialect(fact)
		if nil == err {
			return nil
		}
		if nil == refusal {
			refusal = err
		}
	}
	return refusal
}

func (c *linkCall) size() session.Count {
	size, sized := wholeOf(c.opts["size"])
	if source := c.transfer.Source; !sized && nil != source {
		size, sized = source.SourceSize()
	}
	if !sized {
		size, sized = wholeOf(c.token["size"])
	}
	return session.Read(size, sized, true)
}

// The run of the link's own operation, which the leg is a part of.
func (c *linkCall) operate(opts, ctrl map[string]any) error {
	args := map[string]any{}
	if given := opts["args"]; nil != given {
		named := core.NameMap(given)
		if nil == named {
			return c.call.Ctx.MakeError("request_args_invalid", "The args option is a map or a struct: "+
				"the fields that the operation which answers the link takes.")
		}
		maps.Copy(args, named)
	}
	maps.Copy(args, c.call.Select)
	transfer := c.transfer
	transfer.Via = "link"
	transfer.Filed = c.call.Filed
	transfer.Held = nil != c.token || !c.asks()
	transfer.Linking = func(point map[string]any) bool { return 0 < len(c.facts(point)) }
	transfer.Before = c.before
	transfer.Answered = c.answered
	transfer.Again = c.again
	if _, err := core.RunBinaryCall(c.call, args, c.f.control(c.gctx, ctrl, transfer)); nil != err {
		return err
	}
	if c.writes() && !c.peek && nil != c.ran && nil == c.ran.Ctrl.Err {
		ended, err := c.complete(ctrl)
		if ended {
			c.ended()
		}
		return err
	}
	return nil
}

// A session that has done all it was opened for leaves no token.
func (c *linkCall) ended() {
	if nil != c.link.fact["session"] {
		c.f.dropSession(c.link.url.String())
	}
}

// The operation that tells the API its bytes have arrived, as any other call
// of it: false where that fails. The entity takes the answer only where that is
// its own record.
func (c *linkCall) complete(ctrl map[string]any) (bool, error) {
	op, _ := vs.GetProp(c.link.fact["complete"], "op").(string)
	if "" == op {
		return true, nil
	}
	ctx, entity := c.call.Ctx, c.call.Entity
	told, _ := entity.Make().(core.ProjectNameEntityBase)
	state, into := entity.(stateHolder), told.(stateHolder)
	into.Hold(vs.Clone(state.HeldData()), core.ToMapAny(vs.Clone(state.HeldMatch())))

	// It throws, so that its failure is known here whatever the caller's throw.
	passed := c.f.control(c.gctx, ctrl, nil)
	for _, name := range []string{"accept", "explain", "progress", "transfer"} {
		delete(passed, name)
	}
	passed["throw"] = true
	if headers := core.NameMap(passed["headers"]); nil != headers {
		passed["headers"] = maps.Clone(headers)
		core.DropHeaders(passed["headers"].(map[string]any), strings.ToLower(keyHeader(ctx)))
	}
	if _, err := core.RunBinaryOp(told, op, endArgs(c.link), passed); nil != err {
		if !optBool(ctrl, "throw", true) {
			return false, nil
		}
		return false, err
	}

	field := vs.GetPath(ctx.Config, []any{"entity", entity.GetName(), "id", "field"})
	id := vs.GetProp(state.HeldData(), field)
	if nil == id {
		id = vs.GetProp(state.HeldMatch(), field)
	}
	if nil != id && core.WireText(id) == core.WireText(vs.GetProp(into.HeldData(), field)) {
		state.Hold(into.HeldData(), into.HeldMatch())
	}
	return true, nil
}

// A link the caller gave: no operation, so no hooks, and held by the
// client's allow options as Direct() is.
func (c *linkCall) alone(link *linkEntity, ctrl map[string]any) error {
	transfer, root := c.transfer, link.ctx.Client.GetRootCtx()
	if err := directAllowed(root); nil != err {
		return err
	}
	transfer.Again = c.again
	return hookless(root, c.f.control(c.gctx, ctrl, transfer), transfer, func(ctx *core.Context) error {
		if "" != transfer.IfMatch || "" != transfer.IfNoneMatch {
			return ctx.MakeError("binary_link_refused", "ifMatch and ifNoneMatch go with the request "+
				"for a link, and none is asked for here.")
		}
		made, err := link.linkFor(ctx, c.call.Direction, nil != c.token)
		if nil != err {
			return err
		}
		c.take(made)
		if err := c.move(ctx); nil != err {
			return err
		}
		c.ended()
		return nil
	})
}

func (c *linkCall) writes() bool {
	return "write" == c.call.Direction
}

func (c *linkCall) moved() string {
	if c.writes() {
		return "written"
	}
	return "read"
}

func (c *linkCall) plain() bool {
	return nil == c.call.Select["$action"]
}

// Whether asking again changes nothing at the API: an action hands out
// links, and a plain load reads.
func (c *linkCall) asks() bool {
	return !c.plain() || "load" == c.call.Op
}

// Another link and its leg stay within the attempts a transfer has.
func (c *linkCall) renewable() bool {
	return c.asks() &&
		int64(max(c.links, c.legs)) < core.NumericOption(c.f.options["attempts"], maxAttempts, 1)
}

// The URL of the operation's own request, which a link in its answer may be
// relative to.
func (c *linkCall) askedAt(ctx *core.Context) (string, error) {
	result := ctx.Result
	ctx.Result = core.NewResult(map[string]any{})
	at, err := ctx.Utility.MakeUrl(ctx)
	ctx.Result = result
	if nil != err {
		return "", linkRefused(ctx, "it is relative to the URL of an answer, and the entity does not hold "+
			"what that URL is made of")
	}
	return at, nil
}

// Before the operation's request: the entity's record may hold the link, and
// a token does. Then nothing is asked, and the answer the steps after it read
// is empty.
func (c *linkCall) before(ctx *core.Context) {
	c.ran = ctx
	if (nil == c.token && !c.plain()) || nil != ctx.Out["request"] {
		return
	}
	if "" != c.transfer.IfMatch || "" != c.transfer.IfNoneMatch {
		if nil != c.token || !c.asks() {
			ctx.Out["request"] = ctx.MakeError("binary_link_refused", "ifMatch and ifNoneMatch go with the "+
				"request for a link, and this link is one the entity holds already.")
		}
		return
	}
	link, err := c.recorded(ctx)
	if nil != err {
		ctx.Out["request"] = err
	}
	if nil != err || nil == link {
		return
	}
	c.take(link)
	c.held = true
	ctx.Result = core.NewResult(map[string]any{})
	ctx.Response = core.NewResponse(map[string]any{"status": 200})
	ctx.Out["request"] = ctx.Response
}

// The link that the record or the token holds, or nil where it is asked for anew.
func (c *linkCall) recorded(ctx *core.Context) (*fileLink, error) {
	if nil != c.token {
		return tokenLink(c.token, c.facts(ctx.Point)[0], parsed(ctx.Spec.Base)), nil
	}
	record := c.call.Entity.(stateHolder).HeldData()
	link, err := c.read(ctx, record, nil, ctx.Spec.Base)
	if nil != err {
		return nil, err
	}
	// Which answer a record came from is not known: a list's has another URL.
	if c.asks() && (nil == link || link.relative || !fresh(link, record)) {
		return nil, nil
	}
	if nil == link {
		return nil, c.missing(ctx)
	}
	if !link.relative {
		return link, nil
	}
	at, err := c.askedAt(ctx)
	if nil != err {
		return nil, err
	}
	return c.read(ctx, record, nil, at)
}

func (c *linkCall) answered(ctx *core.Context) error {
	kept, err := c.served(ctx)
	if !kept {
		result := ctx.Result
		result.Body, result.Text, result.Resdata, result.Resmatch = nil, "", nil, nil
		ctx.Out["result"] = result
	}
	return err
}

func (c *linkCall) served(ctx *core.Context) (bool, error) {
	if !c.held {
		link, err := c.given(ctx)
		if nil != err {
			return false, err
		}
		c.take(link)
	}
	if c.peek {
		c.transfer.Stated = shown(c.link)
		return false, nil
	}
	err := c.move(ctx)
	// The answer to a plain load is the entity's record.
	return nil == err && !c.held && c.plain() && "load" == ctx.Op.Name, err
}

func (c *linkCall) move(ctx *core.Context) error {
	transfer := c.transfer
	defer transfer.SetLeg(nil)
	if nil != c.link.fact["session"] {
		return c.session(ctx)
	}
	answer, err := c.fetch(ctx, c.asking(nil))
	if nil != err {
		return err
	}
	if c.writes() {
		utility.CancelBody(answer)
		stored(transfer, core.ToInt(answer["status"]), answer["headers"])
		return nil
	}
	// The reader counts the body it reads as an attempt.
	transfer.Attempt = c.legs - 1
	return transfer.Receive(ctx, core.NewResponse(answer))
}

// The file goes to an upload session in appends. All of them are this one
// transfer, and one that fails for good leaves the slot its token.
func (c *linkCall) session(ctx *core.Context) error {
	dialect, err := c.dialect(c.link.fact)
	if nil != err {
		return err
	}
	transfer, state := c.transfer, &sessionState{}
	way := &linkWay{
		f: c.f, ctx: ctx, call: c.call, link: c.link, dialect: dialect, match: matchOf(c.call.Entity),
		size: c.size(), ends: c.link.ends, opened: nil == c.token,
	}
	if nil != c.token {
		state.size, state.hasSize = wholeOf(c.token["size"])
		state.offset, state.hasOffset = wholeOf(c.token["offset"])
		state.sha256, _ = c.token["sha256"].(string)
		state.resumed = true
		way.match, way.ends = c.token["match"], endOf(c.token["expires"])
	}
	if err := c.f.drive(c.gctx, way.way(), state, transfer.Source, transfer, c.opts); nil != err {
		ctx.Result.Status = statusOf(err)
		if 0 != state.refused || "binary_session_expired" == codeOf(err) {
			c.ended()
		}
		return err
	}
	stored(transfer, core.ToInt(way.last["status"]), way.last["headers"])
	if nil != way.answer {
		transfer.Info["answer"] = way.answer
	}
	return nil
}

// What a read's leg asks of the file, a resume's own part and validator over
// the call's.
func (c *linkCall) asking(over map[string]any) map[string]any {
	headers := map[string]any{}
	if !c.writes() {
		for name, value := range c.f.fileHeaders(c.transfer) {
			headers[name] = value
		}
		maps.Copy(headers, over)
	}
	return headers
}

func (c *linkCall) again(ctx *core.Context, headers map[string]any) (any, error) {
	return c.fetch(ctx, c.asking(headers))
}

// The link in the answer the operation has just had.
func (c *linkCall) given(ctx *core.Context) (*fileLink, error) {
	result := ctx.Result
	if 300 <= result.Status {
		return nil, ctx.MakeError("request_status", "request: "+strconv.Itoa(result.Status)+": "+
			result.StatusText)
	}
	result.Ok = true
	ctx.Utility.TransformResponse(ctx)
	result.Ok = false
	if nil != result.Err {
		return nil, result.Err
	}
	record := result.Resdata
	if list, ok := record.([]any); ok {
		record = vs.GetProp(list, 0)
	}
	from, _ := ctx.Out["answerUrl"].(string)
	if "" == from {
		from = ctx.Spec.Url
	}
	link, err := c.read(ctx, record, result.Headers, from)
	if nil == err && nil == link {
		err = c.missing(ctx)
	}
	return link, err
}

// The links a point states for this slot, in this direction: to the file,
// then to an upload session that the SDK knows. A token goes by one of its own
// kind alone.
func (c *linkCall) facts(point map[string]any) []map[string]any {
	plain, opening := []map[string]any{}, []map[string]any{}
	links, _ := point["links"].([]any)
	for _, given := range links {
		fact, _ := given.(map[string]any)
		if c.call.Slot != fact["slot"] || c.call.Direction != fact["dir"] {
			continue
		}
		dialect := fact["session"]
		if nil == dialect {
			plain = append(plain, fact)
		} else if c.writes() && "" != sessionPlugin(dialect) &&
			(nil == c.token || c.token["dialect"] == dialect) {
			opening = append(opening, fact)
		}
	}
	if nil != c.token {
		return opening
	}
	return append(plain, opening...)
}

// The first of them that the record holds.
func (c *linkCall) read(ctx *core.Context, record any, headers any, from string) (*fileLink, error) {
	stated := func(path any) any { return valueAt(path, record, headers) }
	each := func(paths any) map[string]any {
		out := map[string]any{}
		for name, path := range core.ToMapAny(paths) {
			if value := stated(path); nil != value {
				out[name] = value
			}
		}
		return out
	}
	for _, fact := range c.facts(ctx.Point) {
		given := stated(fact["url"])
		if nil == given || "" == given {
			continue
		}
		base, send := parsed(from), core.ToMapAny(fact["send"])
		at, err := urlOf(ctx, given, base)
		if nil != err {
			return nil, err
		}
		link := &fileLink{
			linkAt:    linkAt{url: at, from: base, fact: fact, headers: headerTexts(send["headers"])},
			relative:  !rooted.MatchString(core.WireText(given)),
			method:    "GET",
			completes: each(vs.GetProp(fact["complete"], "fields")),
			digest:    digestOf(stated(fact["digest"])),
			ends:      endOf(stated(fact["expires"])),
		}
		if c.writes() {
			link.method = "PUT"
			file, _ := send["file"].(string)
			if nil == fact["session"] {
				link.form = formOf(stated(fact["fields"]), file)
			}
			if nil != link.form {
				link.method = "POST"
			}
		}
		for _, method := range []any{send["method"], stated(fact["method"])} {
			if nil != method && "" != method {
				link.method = strings.ToUpper(core.WireText(method))
			}
		}
		if path, ok := fact["headers"].(string); ok {
			maps.Copy(link.headers, headerTexts(stated(path)))
		} else {
			maps.Copy(link.headers, headerTexts(each(fact["headers"])))
		}
		return link, nil
	}
	return nil, nil
}

func (c *linkCall) missing(ctx *core.Context) error {
	places := []string{}
	for _, fact := range c.facts(ctx.Point) {
		places = append(places, core.WireText(fact["url"]))
	}
	where, asked := strings.Join(places, " or "), "the record that the entity has from "
	if "" == where {
		where = "the place the model names"
	}
	if c.asks() {
		asked = "the answer to "
	}
	op := c.call.Op
	if action, ok := c.call.Select["$action"].(string); ok {
		op += " (" + action + ")"
	}
	return ctx.MakeError("binary_link_missing", "The binary slot \""+c.call.Slot+"\" of entity \""+
		c.call.Entity.GetName()+"\" is "+c.moved()+" by a link, and "+asked+op+" holds none at "+where+".")
}

func (c *linkCall) take(link *fileLink) {
	c.links++
	c.link = link
	c.transfer.Media, _ = link.fact["media"].(string)
	if "" == c.transfer.Media {
		c.transfer.Media = "*/*"
	}
	c.transfer.Digest = link.digest
}

// Asks the link's operation again, for a link under a key of its own.
func (c *linkCall) renew(ctx *core.Context) error {
	c.transfer.SetLeg(nil)
	rekey(ctx)
	// The step that waits on this one holds the call's result.
	result := ctx.Result
	delete(ctx.Out, "request")
	response, err := ctx.Utility.MakeRequest(ctx)
	if nil != ctx.Result {
		*result = *ctx.Result
	}
	ctx.Result = result
	if nil != err {
		ctx.Out["request"] = err
		return err
	}
	ctx.Out["request"] = response
	ctx.Utility.ResultBasic(ctx)
	ctx.Utility.ResultHeaders(ctx)
	ctx.Utility.ResultBody(ctx)
	ctx.Utility.GraphqlErrors(ctx)
	if nil != result.Err {
		return result.Err
	}
	c.held = false
	link, err := c.given(ctx)
	if nil != err {
		return err
	}
	c.take(link)
	return nil
}

// The answer that carries the file, or takes it, by a new link where one used
// before is about to end or the far end refuses the one in hand: once each.
func (c *linkCall) fetch(ctx *core.Context, headers map[string]any) (map[string]any, error) {
	if c.link.used && due(c.link) && c.renewable() {
		if err := c.renew(ctx); nil != err {
			return nil, err
		}
	}
	for renewed := false; ; renewed = true {
		answer, err := c.leg(ctx, headers)
		if nil != err {
			return nil, err
		}
		status := core.ToInt(answer["status"])
		if 200 == status || 206 == status || (c.writes() && 200 <= status && status < 300) {
			return answer, nil
		}
		if !renewed && 400 <= status && status < 500 && !slices.Contains(standing, status) &&
			c.renewable() && (!c.writes() || c.transfer.Source.Replayable()) {
			utility.CancelBody(answer)
			if err := c.renew(ctx); nil != err {
				return nil, err
			}
			continue
		}
		if slices.Contains(gone, status) {
			return nil, failed(ctx, answer, "The link to the file is no longer accepted", "binary_link_expired")
		}
		return nil, failed(ctx, answer, "The file could not be "+c.moved()+" by its link", "binary_link_failed")
	}
}

func (c *linkCall) leg(ctx *core.Context, headers map[string]any) (map[string]any, error) {
	link, transfer, moving := c.link, c.transfer, movers[c.call.Direction]
	unfit := ""
	if !slices.Contains(moving, link.method) {
		unfit = "it is for a " + link.method + ", and a file is " + c.moved() + " with " +
			strings.Join(moving, " or ")
	}
	if err := admit(ctx, &link.linkAt, link.method, unfit); nil != err {
		return nil, err
	}

	link.used = true
	c.legs++
	ctx.Result.Status = -1

	all := maps.Clone(link.headers)
	maps.Copy(all, headers)
	fetchdef := map[string]any{"method": link.method, "headers": all, "signal": ctx.Ctrl.Signal}
	var plan *core.BodyPlan
	if c.writes() {
		var err error
		if plan, err = c.load(ctx, fetchdef); nil != err {
			return nil, err
		}
	} else {
		transfer.Attempt = c.legs
	}
	fetched, err := c.f.ready(ctx, transfer, link.method, func() (any, error) {
		return ask(ctx, &link.linkAt, c.record(link.fact), fetchdef)
	})
	answer, err := answered(ctx, fetched, err)
	if nil != plan {
		err = readFailure(plan, err)
		plan.Release()
	}
	if nil != err {
		return nil, err
	}
	if c.writes() && nil == plan {
		transfer.Count = transfer.Total
	}
	noted(ctx, &link.linkAt, answer)
	return answer, nil
}

// A source that failed as it was read says why; the transport names itself.
func readFailure(plan *core.BodyPlan, err error) error {
	if failure := plan.Failure(); nil != err && nil != failure {
		return failure
	}
	return err
}

// One request's own record, since an attempt given up on reads its record
// while the call goes on.
func (c *linkCall) record(fact map[string]any) *core.Transfer {
	return &core.Transfer{
		Slot: c.transfer.Slot, Direction: c.transfer.Direction, Via: "link", Filed: c.transfer.Filed,
		Leg: true, Link: fact,
	}
}

// Puts the file into a write's request, as it is or in the link's form.
// A source read as it is sent goes by a plan, any other from memory.
func (c *linkCall) load(ctx *core.Context, fetchdef map[string]any) (*core.BodyPlan, error) {
	source, media := c.transfer.Source, c.media(ctx, c.link.fact)
	headers := fetchdef["headers"].(map[string]any)
	var body any
	if nil == c.link.form {
		for _, mtype := range []string{source.SourceType(), media, octetMedia} {
			if "" == headerValue(headers, "content-type") {
				headers["content-type"] = mtype
			}
		}
		body = &core.BodyPlan{Parts: []any{source}, Type: headerValue(headers, "content-type")}
		if held, ok := source.(*core.BinarySource); ok {
			body = held.Data
		}
	} else {
		encoded, err := encodeForm(ctx, c.link.form, source, media)
		if nil != err {
			return nil, err
		}
		headers["content-type"] = encoded.Type
		body = encoded.Body
	}
	delete(headers, "content-length")
	if plan, ok := body.(*core.BodyPlan); ok {
		utility.PlanBody(ctx, plan, fetchdef)
		return plan, nil
	}
	c.transfer.Attempt++
	c.transfer.Count = 0
	fetchdef["body"] = body
	return nil, nil
}

// The type the model declares for the slot, where it is one and no pattern:
// that of the operation that writes it directly, else the link's.
func (c *linkCall) media(ctx *core.Context, fact map[string]any) string {
	given := []any{}
	for _, point := range pointsOf(ctx, c.call.Entity.GetName(), c.call.Filed.Op) {
		if "raw" == vs.GetProp(point["body"], "kind") && c.call.Slot == actionOf(point) {
			given = append(given, vs.GetProp(point["body"], "media"))
			break
		}
	}
	for _, media := range append(given, fact["media"]) {
		if text, _ := media.(string); "" != text && !strings.Contains(text, "*") {
			return text
		}
	}
	return ""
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

// The form that a link takes its file in, by the encoder that the SDK's own
// multipart bodies have. Its fields go by name: a map keeps no other order.
func encodeForm(ctx *core.Context, form *linkForm, source core.BinarySourceBase,
	media string) (*core.Encoded, error) {
	encode := ctx.Utility.Codec.Multipart
	if nil == encode {
		return nil, ctx.MakeError("body_codec_missing", "This SDK was generated without a multipart encoder.")
	}
	fields := []any{}
	for _, name := range vs.KeysOf(form.fields) {
		fields = append(fields, map[string]any{"name": name})
	}
	fields = append(fields, map[string]any{"name": form.file, "binary": true, "media": media})
	made := *ctx
	made.Point = map[string]any{"body": map[string]any{"kind": "multipart", "fields": fields}}
	return encode(&made, form.fields, map[string]any{form.file: source})
}

// Whether a link the entity's record held can still be used: it states no end,
// or a time that is not near. A lifetime counts from an answer long past, and an
// end in a header went with that answer.
func fresh(link *fileLink, record any) bool {
	if nil != link.ends {
		return !link.ends.lasting && !due(link)
	}
	path, _ := link.fact["expires"].(string)
	return !strings.HasPrefix(path, headerPath) && nil == valueAt(path, record, nil)
}

func due(link *fileLink) bool {
	return nil != link.ends && time.Until(link.ends.at) < linkMargin
}

func isoTime(at time.Time) string {
	return at.UTC().Format("2006-01-02T15:04:05.000Z")
}

func shown(link *fileLink) map[string]any {
	out := map[string]any{"url": link.url.String(), "headers": maps.Clone(link.headers)}
	if dialect := link.fact["session"]; nil != dialect {
		out["session"] = dialect
	} else {
		out["method"] = link.method
	}
	if nil != link.form {
		out["fields"], out["file"] = maps.Clone(link.form.fields), link.form.file
	}
	if nil != link.ends {
		out["expires"] = isoTime(link.ends.at)
	}
	if "write" == link.fact["dir"] && nil != link.fact["complete"] {
		out["complete"] = endArgs(link)
	}
	return out
}

// What the operation that ends a write takes beside the arguments of the match.
func endArgs(link *fileLink) map[string]any {
	args := map[string]any{}
	if action := vs.GetProp(link.fact["complete"], "action"); nil != action {
		args["$action"] = action
	}
	maps.Copy(args, link.completes)
	return args
}

// A server that honours the first request's key would answer it again, with
// the link that has just been refused.
func rekey(ctx *core.Context) {
	name := strings.ToLower(keyHeader(ctx))
	for sent := range ctx.Spec.Headers {
		if name != strings.ToLower(sent) {
			continue
		}
		ctx.Spec.Headers = maps.Clone(ctx.Spec.Headers)
		core.DropHeaders(ctx.Spec.Headers, name)
		for _, feature := range ctx.Client.Features {
			if "idempotency" == feature.GetName() {
				feature.PreRequest(ctx)
			}
		}
		if "" == headerValue(ctx.Spec.Headers, name) {
			key := make([]byte, 12)
			rand.Read(key)
			ctx.Spec.Headers[sent] = hex.EncodeToString(key)
		}
		return
	}
}

// What a file at a URL the caller holds is to a call: it stands where an entity
// does, and has none of its operations.
type linkEntity struct {
	core.ProjectNameEntityBase
	ctx  *core.Context
	url  *url.URL
	opts map[string]any
	ends *linkEnd

	mu    sync.Mutex
	info  map[string]any
	token any
}

func (l *linkEntity) GetName() string { return "link" }

func (l *linkEntity) Match(...any) any { return map[string]any{} }

func (l *linkEntity) linkUrl() *url.URL { return l.url }

func (l *linkEntity) BinaryInfo(string) map[string]any {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.info
}

func (l *linkEntity) SetBinaryInfo(_ string, info map[string]any) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.info = info
}

func (l *linkEntity) BinaryToken(string) any {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.token
}

func (l *linkEntity) SetBinaryToken(_ string, token any) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.token = token
}

func (l *linkEntity) option(name string) string {
	text, _ := l.opts[name].(string)
	return text
}

func (l *linkEntity) fact(dir string) map[string]any {
	fact := map[string]any{"url": "", "slot": "", "dir": dir, "media": l.option("type")}
	if dialect := l.option("session"); "" != dialect {
		fact["session"] = dialect
	}
	return fact
}

// The link as a call uses it, one past the end its caller stated refused: an
// upload that is taken up again goes by the end in its token. The method
// given is that of a write.
func (l *linkEntity) linkFor(ctx *core.Context, dir string, resumes bool) (*fileLink, error) {
	session := "" != l.option("session")
	if session && "read" == dir {
		return nil, linkRefused(ctx, "it opens an upload session, which is written and never read")
	}
	if !resumes && nil != l.ends && !l.ends.at.After(time.Now()) {
		return nil, ctx.MakeError("binary_link_expired", "The link to the file ended at "+
			isoTime(l.ends.at)+".")
	}
	link := &fileLink{
		linkAt: linkAt{url: l.url, from: baseOf(ctx), fact: l.fact(dir), headers: headerTexts(l.opts["headers"])},
		method: "GET",
		digest: digestOf(l.opts["digest"]),
	}
	if "write" == dir {
		if link.method = strings.ToUpper(l.option("method")); "" == link.method {
			link.method = "PUT"
		}
	}
	if session {
		link.ends = l.ends
	}
	return link, nil
}

func baseOf(ctx *core.Context) *url.URL {
	base, _ := core.Option(ctx, core.OPTION["base"]).(string)
	return parsed(base)
}

// BinaryLink is a file at a URL the caller holds, with a slot handle's methods.
// There is no operation to ask for another link, so its first refusal fails.
type BinaryLink struct {
	entity *linkEntity
}

func (l *BinaryLink) call(direction string) *core.BinaryCall {
	return &core.BinaryCall{
		Entity: l.entity, Ctx: l.entity.ctx, Op: "direct", Direction: direction,
		Select: map[string]any{}, Filed: &core.Filed{},
	}
}

func (l *BinaryLink) seam(gctx context.Context) (context.Context, core.BinarySeam) {
	if nil == gctx {
		gctx = context.Background()
	}
	return gctx, l.entity.ctx.Client.BinarySeam()
}

func (l *BinaryLink) Bytes(gctx context.Context, opts, ctrl map[string]any) ([]byte, error) {
	gctx, seam := l.seam(gctx)
	return seam.Bytes(gctx, l.call("read"), opts, ctrl)
}

func (l *BinaryLink) Put(gctx context.Context, source any, opts, ctrl map[string]any) (core.BinaryFar, error) {
	gctx, seam := l.seam(gctx)
	return l.done(seam.Put(gctx, l.call("write"), source, opts, ctrl))
}

func (l *BinaryLink) Stream(gctx context.Context, opts, ctrl map[string]any) (core.BinaryReader, error) {
	gctx, seam := l.seam(gctx)
	return seam.Stream(gctx, l.call("read"), opts, ctrl)
}

func (l *BinaryLink) Open(gctx context.Context, opts, ctrl map[string]any) (core.BinaryReader, error) {
	return l.Stream(gctx, opts, ctrl)
}

func (l *BinaryLink) Pipe(gctx context.Context, sink any, opts, ctrl map[string]any) (core.BinaryFar, error) {
	gctx, seam := l.seam(gctx)
	return l.done(seam.Pipe(gctx, l.call("read"), sink, opts, ctrl))
}

func (l *BinaryLink) Save(gctx context.Context, path string, opts, ctrl map[string]any) (core.BinaryFar, error) {
	gctx, seam := l.seam(gctx)
	return l.done(seam.Save(gctx, l.call("read"), path, opts, ctrl))
}

func (l *BinaryLink) SaveInto(gctx context.Context, dir string, opts, ctrl map[string]any) (core.BinaryFar, error) {
	gctx, seam := l.seam(gctx)
	return l.done(seam.SaveInto(gctx, l.call("read"), dir, opts, ctrl))
}

func (l *BinaryLink) done(err error) (core.BinaryFar, error) {
	if nil != err {
		return nil, err
	}
	return l, nil
}

func (l *BinaryLink) Info() (map[string]any, error) {
	_, seam := l.seam(nil)
	return seam.Info(l.entity, ""), nil
}

func (l *BinaryLink) Token() (map[string]any, error) {
	_, seam := l.seam(nil)
	return seam.Token(l.entity, ""), nil
}

// Never the URL, which is a secret.
func (l *BinaryLink) MarshalJSON() ([]byte, error) {
	return json.Marshal(map[string]any{"binary$": "link"})
}

func (l *BinaryLink) String() string {
	return `{"binary$":"link"}`
}

func (l *BinaryLink) GoString() string {
	return l.String()
}

type indirectBody struct{}

func init() {
	indirect = indirectBody{}
}

func (indirectBody) Source(ctx *core.Context, given string, opts map[string]any) (core.BinaryFar, error) {
	made := ctx.Utility.MakeContext(map[string]any{"opname": "direct"}, ctx)
	at, err := urlOf(made, given, baseOf(made))
	if nil != err {
		return nil, err
	}
	entity := &linkEntity{ctx: made, url: at, opts: maps.Clone(opts)}
	if dialect := opts["session"]; nil != dialect && "" == sessionPlugin(dialect) {
		return nil, made.MakeError("binary_link_refused", "The session option of client.Binary.Link() "+
			"names no upload session that this SDK knows.")
	}
	// A number of seconds counts from here, not from each call.
	entity.ends = endOf(opts["expires"])
	utility.RegisterCapability(made, at)
	return &BinaryLink{entity: entity}, nil
}

func (indirectBody) Read(gctx context.Context, f *BinaryFeature, call *core.BinaryCall,
	opts, ctrl map[string]any, transfer *core.Transfer) error {
	return (&linkCall{f: f, gctx: gctx, call: call, transfer: transfer}).run(opts, ctrl)
}

func (indirectBody) Write(gctx context.Context, f *BinaryFeature, call *core.BinaryCall, source any,
	opts, ctrl map[string]any, transfer *core.Transfer) error {
	return (&linkCall{f: f, gctx: gctx, call: call, transfer: transfer}).write(source, opts, ctrl)
}

// The link as data; no byte moves.
func (indirectBody) Show(gctx context.Context, f *BinaryFeature, call *core.BinaryCall,
	opts, ctrl map[string]any, transfer *core.Transfer) error {
	return (&linkCall{f: f, gctx: gctx, call: call, transfer: transfer, peek: true}).run(opts, ctrl)
}
