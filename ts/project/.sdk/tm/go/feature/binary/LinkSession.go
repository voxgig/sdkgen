package binary

import (
	"context"
	"encoding/json"
	"maps"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"time"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/core/session"
	"GOMODULE/utility"
)

// The most that is read of the JSON in a far end's answer.
const answerMax = 65536

// What a session that is no more answers a request to end it. A 499 is the
// answer of one that has just been cancelled.
var endedStatus = []int{404, 410, 499}

func unfitToken(ctx *core.Context, why string) error {
	return ctx.MakeError("binary_resume_invalid", "The resume token does not fit this upload: "+why+".")
}

// How the upload session that an entity is ends, by the operation that its API has for it.
func ending(ctx *core.Context, given any) string {
	token, _ := given.(map[string]any)
	fact := core.ToMapAny(vs.GetPath(ctx.Config, []any{"entity", token["entity"], "session"}))
	if partsDialect != fact["dialect"] {
		return "call its Remove() to end it"
	}
	abort := core.ToMapAny(fact["abort"])
	op, _ := abort["op"].(string)
	if "" == op {
		return "its API has no operation that gives it up"
	}
	match := "nil"
	if action, _ := abort["action"].(string); "" != action {
		match = "map[string]any{\"$action\": \"" + action + "\"}"
	}
	return "call its " + strings.ToUpper(op[:1]) + op[1:] + "(" + match + ", nil) to give it up"
}

// A slot's own session token; `rather` is what to do with an entity's.
func ownToken(ctx *core.Context, given any, rather string) (map[string]any, error) {
	token, _ := given.(map[string]any)
	if nil == token || sessionTokenKind != token["binary$"] {
		return nil, unfitToken(ctx, "it is not an upload session's")
	}
	if _, slotted := token["slot"].(string); !slotted {
		return nil, unfitToken(ctx, "it is of an entity that is itself a session: "+rather)
	}
	return token, nil
}

func tokenUrl(ctx *core.Context, token map[string]any) (*url.URL, error) {
	text, _ := token["url"].(string)
	at, err := urlOf(ctx, text, nil)
	if nil != err || !slices.Contains([]string{"http", "https"}, at.Scheme) {
		return nil, unfitToken(ctx, "its URL is not one of http or https")
	}
	if nil != at.User {
		return nil, unfitToken(ctx, "its URL holds a user name or a password")
	}
	return at, nil
}

// A token the caller kept, checked against the call that would use it.
func (c *linkCall) resumed(given any, dialects []any) (map[string]any, error) {
	ctx, entity := c.call.Ctx, c.call.Entity
	token, err := ownToken(ctx, given, "give it to that entity's Resume()")
	if nil != err {
		return nil, err
	}
	offset, whole := wholeOf(token["offset"])
	size, sized := wholeOf(token["size"])
	digest, _ := token["sha256"].(string)
	why := ""
	switch {
	case entity.GetName() != token["entity"] || c.call.Slot != token["slot"]:
		why = "it is for another entity or slot"
	case 0 == len(dialects):
		why = "what it is given to is not written in an upload session"
	case !slices.Contains(dialects, token["dialect"]):
		why = "it is for another kind of upload session"
	case !utility.SameMatch(ctx, token["match"], matchOf(entity)):
		why = "it is for another record"
	case !whole || !sized || size < offset:
		why = "it holds no whole offset within a whole size"
	case nil != token["sha256"] && !sessionDigest.MatchString(digest):
		why = "it holds a digest that is no SHA-256"
	}
	if "" != why {
		return nil, unfitToken(ctx, why)
	}
	at, err := tokenUrl(ctx, token)
	if nil != err {
		return nil, err
	}
	if own := linkUrl(c.call); nil != own && own.String() != at.String() {
		return nil, unfitToken(ctx, "it is of a session at another link")
	}
	if end := endOf(token["expires"]); nil != end && !end.at.After(time.Now()) {
		c.f.dropSession(at.String())
		return nil, ctx.MakeError("binary_session_expired", "The upload session ended at "+
			isoTime(end.at)+": open a new one.")
	}
	token = maps.Clone(token)
	token["url"] = at.String()
	return token, nil
}

// The link that a token stands for, with the headers that the model states:
// what an answer stated is no part of a token.
func tokenLink(token map[string]any, fact map[string]any, from *url.URL) *fileLink {
	at, _ := token["url"].(string)
	return &fileLink{
		linkAt: linkAt{url: parsed(at), from: from, fact: fact,
			headers: headerTexts(vs.GetProp(fact["send"], "headers"))},
		completes: maps.Clone(core.ToMapAny(token["completes"])),
	}
}

// What an upload session's dialect puts on the wire at a URL, by its plugin.
// It is asked for before any request, so that a file which it cannot take opens
// no session. There is no source where the call was given up on.
func (c *linkCall) dialect(fact map[string]any) (*session.Link, error) {
	spoken, err := c.f.spoken(c.call, fact["session"])
	if nil != err || nil == c.transfer.Source {
		return spoken, err
	}
	size, why := c.size(), ""
	if !size.Said && spoken.Sized {
		why = "Put() needs the size of what it sends to this upload session: give a source that " +
			"knows it, or the size option."
	} else if size.Said && 0 == size.N && spoken.Full {
		why = "This upload session takes no empty file."
	}
	if "" != why {
		return nil, c.call.Ctx.MakeError("binary_source_refused", why)
	}
	return spoken, nil
}

// One request at a session's URL, with a transfer record of its own: the call's
// is the whole upload's, and `retry` reads here which request is an append.
func sessionAsk(ctx *core.Context, link *linkAt, asked session.Asked, source core.BinarySourceBase,
	size session.Count) (map[string]any, error) {
	if err := admit(ctx, link, asked.Method, ""); nil != err {
		return nil, err
	}
	record := &core.Transfer{
		Slot: ctx.Transfer.Slot, Direction: "write", Via: "link", Leg: true, Link: link.fact,
		Append: nil != source, Total: size.N, HasTotal: size.Said,
	}
	headers := map[string]any{}
	if nil != source {
		headers["content-type"] = octetMedia
	}
	maps.Copy(headers, link.headers)
	delete(headers, "content-length")
	for name, value := range asked.Headers {
		headers[name] = value
	}

	sent := map[string]any{"method": asked.Method, "headers": headers, "signal": ctx.Ctrl.Signal}
	plan := &core.BodyPlan{}
	if nil != source {
		plan.Parts, plan.Type = []any{source}, headerValue(headers, "content-type")
		own := *ctx
		own.Transfer = record
		utility.PlanBody(&own, plan, sent)
	}
	defer plan.Release()
	fetched, err := ask(ctx, link, record, sent)
	answer, err := answered(ctx, fetched, err)
	if nil != err {
		return nil, readFailure(plan, err)
	}
	noted(ctx, link, answer)
	return answer, nil
}

// The JSON of an answer as data, or nil where it holds none, or more than is
// read of one.
func jsonOf(answer map[string]any) any {
	response := core.NewResponse(answer)
	mtype := headerValue(response.Headers, "content-type")
	if "" != mtype && !utility.IsJSONMedia(mtype) {
		return nil
	}
	var record any
	if nil != json.Unmarshal(utility.JSONBytes([]byte(utility.BoundedText(response, answerMax))), &record) {
		return nil
	}
	return record
}

// A session reached at the URL that an answer hands out. The dialect's plugin
// says what each request is and reads what it is answered.
type linkWay struct {
	f       *BinaryFeature
	ctx     *core.Context
	call    *core.BinaryCall
	link    *fileLink
	dialect *session.Link
	match   any
	size    session.Count
	ends    *linkEnd
	// Whether this call opened the session, and has not asked it a thing yet.
	opened     bool
	registered bool
	// The answer by which the upload is complete, and the JSON that it held.
	last   map[string]any
	answer any
}

func (w *linkWay) way() *sessionWay {
	return &sessionWay{
		ctx: w.ctx, call: "Put()", signals: w.dialect.Signals, grain: w.dialect.Grain,
		most: w.dialect.Most, full: w.dialect.Full, offset: w.offset, append: w.append,
		keep: func(state *sessionState) { w.keep(state, false) },
	}
}

func (w *linkWay) offset() (*sessionRead, error) {
	told, said := w.ask("offset", w.dialect.Offset(w.size.N), nil)
	if nil != said.err {
		return nil, said.err
	}
	if !told.Offset.Said || told.Size.Unfit {
		return nil, sessionUnfit(w.ctx)
	}
	size := told.Size
	if !size.Said {
		size = w.size
	}
	if w.opened && 0 < told.Offset.N {
		if err := w.begun(told.Offset.N, size, told.Complete); nil != err {
			return nil, err
		}
	}
	w.opened = false
	if !w.size.Said {
		w.size = size
	}
	return &sessionRead{
		offset: told.Offset.N, size: told.Size.N, hasSize: told.Size.Said,
		limit: told.Limit, hasLimit: 0 < told.Limit, complete: told.Complete, hasComplete: told.HasComplete,
	}, nil
}

// A session that the API hands out with bytes in it. Nothing shows whose they
// are, so this file follows them only where the caller resumes it.
func (w *linkWay) begun(offset int64, size session.Count, complete bool) error {
	if complete || (size.Said && size.N <= offset) {
		return sessionConflict(w.ctx, "held a whole file before this call sent any of its own: ask the "+
			"API for another session")
	}
	// No token goes without a size, and neither does the upload.
	if !size.Said {
		return nil
	}
	w.keep(&sessionState{size: size.N, offset: offset}, true)
	return sessionConflict(w.ctx, "held "+strconv.FormatInt(offset, 10)+" bytes before this call sent "+
		"any: give Token() as the resume option to go on from there, or end it with "+
		"client.Binary.Abort() and ask the API for another")
}

func (w *linkWay) append(cursor *sourceCursor, offset int64, length int64, final bool) sessionSaid {
	told, said := w.ask("append", w.dialect.Append(offset, length, w.size.N, final),
		cursor.slice(offset, length))
	// An answer that does not say how far it got is as good as lost.
	if nil == said.err && told.Offset.Unfit {
		return sessionSaid{err: sessionUnfit(w.ctx)}
	}
	said.offset, said.hasOffset = told.Offset.N, told.Offset.Said
	said.complete, said.hasComplete = told.Complete, told.HasComplete
	return said
}

// The slot's token from now on. It outlives the call, so its URL is masked
// for as long as the client lives.
func (w *linkWay) keep(state *sessionState, begun bool) {
	if !w.registered {
		w.registered = true
		for _, form := range utility.CapabilityForms(w.ctx, w.link.url) {
			w.ctx.Utility.CleanAdd(w.ctx, form)
		}
	}
	token := map[string]any{
		"binary$": sessionTokenKind, "entity": w.call.Entity.GetName(), "slot": w.call.Slot,
		"dialect": w.link.fact["session"], "match": w.match, "url": w.link.url.String(),
		"size": state.size, "offset": state.offset,
	}
	if "" != state.sha256 {
		token["sha256"] = state.sha256
	}
	if nil != w.ends {
		token["expires"] = isoTime(w.ends.at)
	}
	if 0 < len(w.link.completes) {
		token["completes"] = w.link.completes
	}
	w.f.keepSession(w.call.Entity, w.call.Slot, token, begun)
}

// What an answer says of the session, with its refusal as err. A refusal of
// the SDK's own ends the upload.
func (w *linkWay) ask(phase string, asked session.Asked,
	source core.BinarySourceBase) (session.Told, sessionSaid) {
	answer, err := sessionAsk(w.ctx, &w.link.linkAt, asked, source, w.size)
	if nil != err {
		return session.Told{}, sessionSaid{err: err, ends: ownRefusal.MatchString(codeOf(err))}
	}

	status, headers := core.ToInt(answer["status"]), sessionHeaders(core.ToMapAny(answer["headers"]))
	taken := (200 <= status && status < 300) || (0 < status && status == w.dialect.Partial)
	var record any
	if taken && w.dialect.Bodied {
		record = jsonOf(answer)
	}
	told := w.dialect.Told(session.Answer{
		Phase: phase, Status: status, Headers: headers, Record: record, Size: w.size.N,
	})
	if !taken {
		return told, sessionSaid{
			err: failed(w.ctx, answer, "The file could not be written in its upload session",
				"binary_link_failed"),
			after: headers["retry-after"],
		}
	}
	if told.Complete ||
		(!told.HasComplete && told.Offset.Said && w.size.Said && told.Offset.N == w.size.N) {
		if !w.dialect.Bodied {
			record = jsonOf(answer)
		}
		w.last, w.answer = answer, record
	}
	utility.CancelBody(answer)
	if ends := endOf(told.Expires); nil != ends {
		w.ends = ends
	}
	return told, sessionSaid{}
}

// The link that a token's session was handed out by, and the point that states
// it. A session has no operation of its own to end it: one that hands it out
// says whether it may be.
func handedBy(ctx *core.Context, token map[string]any) (map[string]any, map[string]any, error) {
	entity, _ := token["entity"].(string)
	named := &core.Context{Op: core.NewOperation(map[string]any{"entity": entity})}
	var refused string
	for _, op := range vs.KeysOf(vs.GetPath(ctx.Config, []any{"entity", entity, "op"})) {
		for _, point := range pointsOf(ctx, entity, op) {
			fact := handing(point, token)
			if nil == fact {
				continue
			}
			keys := utility.OpKeys(named, core.Filed{Op: op, Action: actionOf(point)})
			if slices.ContainsFunc(keys, func(key string) bool {
				return core.Allows(core.Option(ctx, core.DERIVED.AllowOp), key)
			}) {
				return fact, point, nil
			}
			if "" == refused {
				refused = op
				if action := actionOf(point); "" != action {
					refused += ":" + action
				}
			}
		}
	}
	if "" != refused {
		return nil, nil, ctx.MakeError("point_op_allow", "Operation \""+refused+
			"\" not allowed by SDK option "+core.OptionPath("allow.op")+" value: \""+
			core.AllowText(core.Option(ctx, core.OPTION["allow.op"]))+"\"")
	}
	if "link" != entity || "" != token["slot"] || "" == sessionPlugin(token["dialect"]) {
		return nil, nil, unfitToken(ctx, "it is of no slot that this SDK writes in an upload session")
	}
	return map[string]any{"url": "", "slot": "", "dir": "write", "session": token["dialect"]}, nil,
		directAllowed(ctx)
}

func handing(point map[string]any, token map[string]any) map[string]any {
	links, _ := point["links"].([]any)
	for _, given := range links {
		fact, _ := given.(map[string]any)
		if "write" == fact["dir"] && token["slot"] == fact["slot"] && nil != fact["session"] &&
			token["dialect"] == fact["session"] {
			return fact
		}
	}
	return nil
}

// Abort ends an upload session at its URL, by a request of no operation.
func (indirectBody) Abort(gctx context.Context, root *core.Context, given any, ctrl map[string]any) error {
	f := root.Client.BinarySeam().(*BinaryFeature)
	transfer := &core.Transfer{Direction: "write"}
	return hookless(root, f.control(gctx, ctrl, transfer), transfer, func(ctx *core.Context) error {
		if !optBool(f.options, "write", true) {
			return f.denied(ctx, "write")
		}
		token, err := ownToken(ctx, given, ending(ctx, given))
		if nil != err {
			return err
		}
		fact, point, err := handedBy(ctx, token)
		if nil != err {
			return err
		}
		ctx.Point = point
		at, err := tokenUrl(ctx, token)
		if nil != err {
			return err
		}
		link := tokenLink(map[string]any{"url": at.String()}, fact, baseOf(ctx))
		dialect, err := f.spoken(&core.BinaryCall{Ctx: ctx}, fact["session"])
		if nil != err {
			return err
		}
		answer, err := sessionAsk(ctx, &link.linkAt, dialect.Abandon(), nil, session.Count{})
		if nil != err {
			return err
		}
		if status := core.ToInt(answer["status"]); !(200 <= status && status < 300) &&
			!slices.Contains(endedStatus, status) {
			return failed(ctx, answer, "The upload session could not be ended", "binary_link_failed")
		}
		utility.CancelBody(answer)
		f.dropSession(at.String())
		return nil
	})
}
