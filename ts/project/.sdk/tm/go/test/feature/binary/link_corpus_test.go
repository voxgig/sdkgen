package binarytest

import (
	"bytes"
	"context"
	"fmt"
	"maps"
	"net/url"
	"slices"
	"strings"
	"testing"
	"time"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/test/testsupport"
	"GOMODULE/utility/codec"
)

// The shared cases of a file that goes by a link which an answer hands out, and of
// one sent in an upload session at such a link: calls on a slot's handle.

type linkHandle interface {
	Bytes(gctx context.Context, opts, ctrl map[string]any) ([]byte, error)
	Info() (map[string]any, error)
	Token() (map[string]any, error)
}

// A case runs on a slot of this SDK, with what the model is to say of its links.
type linkCase struct {
	ref    linkSlot
	facts  []any
	handle linkHandle
	// How many links the API gave, and the URL of the last.
	links int
	url   string
}

var linkPlugin = map[string]string{"graph": "session-graph", "google": "session-google", "ietf": "session-rufh", "tus": "session-tus"}

var linkRefs = linkSlots([]string{"graph", "google", "ietf", "tus"})

// What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
// `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
// hands its link out, and `#ENDOP` for that of the one that completes a write.
func wordsOf(ref linkSlot, origin map[string]any) map[string]string {
	words := map[string]string{}
	for name, at := range origin {
		words[strings.ToUpper(name)] = fmt.Sprint(at)
		_, words[strings.ToUpper(name)+"HOST"], _ = strings.Cut(fmt.Sprint(at), "://")
	}
	key := func(op, action any) string {
		return strings.TrimSuffix(fmt.Sprint(ref.entity, ".", op, ":", action), ":")
	}
	own := "load"
	if "write" == ref.way {
		own = "update"
		if slices.Contains([]string{"create", "update", "patch"}, ref.op) {
			own = ref.op
		}
	}
	end, _ := ref.complete["action"].(string)
	words["SLOTOP"], words["LINKOP"] = key(own, ref.slot.slot), key(ref.op, action(ref.point))
	words["ENDOP"] = key(ref.complete["op"], end)
	return words
}

// The point that a request calls: of the link, of a completion, or of the slot's own operation.
func (c *linkCase) pointOf(which any) map[string]any {
	op, named := "", c.ref.slot.slot
	switch which {
	case nil, "link":
		return c.ref.point
	case "complete":
		op = fmt.Sprint(c.ref.complete["op"])
		named, _ = c.ref.complete["action"].(string)
	default:
		op = directOps(c.ref)[0]
	}
	points := opPoints(c.ref.entity, op)
	return points[slices.IndexFunc(points, func(point map[string]any) bool { return named == action(point) })]
}

// What the API answers with a record: the case's own, and in it each part of a
// link where the model says that it stands, as the operation's answer holds it.
func (c *linkCase) reply(w *corpusWorld, req, res map[string]any, got sentRequest) map[string]any {
	if nil == res["link"] && nil == res["record"] {
		return res
	}
	point, headers := c.pointOf(req["op"]), map[string]any{}
	record := merged(params(point), map[string]any{"id": "p1"}, core.ToMapAny(res["record"]))
	if link := core.ToMapAny(res["link"]); nil != link {
		c.links++
		at := fmt.Sprint(vsGet(w.kase, "origin", "far"), "/files/take?sig=", signature(c.links))
		parts := merged(map[string]any{"url": at}, link)
		if from, err := url.Parse(got.url); nil == err {
			made, err := from.Parse(fmt.Sprint(parts["url"]))
			if c.url = ""; nil == err {
				c.url = made.String()
			}
		}
		put := func(path, value any) {
			at, _ := path.(string)
			if name, in := strings.CutPrefix(at, "header:"); in && nil != value {
				headers[name] = value
			} else if "" != at && nil != value {
				testsupport.Place(record, at, value, true)
			}
		}
		for _, name := range vs.KeysOf(parts) {
			put(vsGet(c.facts[0], name), parts[name])
		}
		for _, path := range core.ToMapAny(vsGet(c.facts[0], "complete", "fields")) {
			put(path, parts["part"])
		}
	}
	answer := any(record)
	if "list" == c.ref.op && nil == req["op"] {
		answer = []any{record}
	}
	return merged(recorded(point, answer, headers), map[string]any{"status": res["status"]})
}

func (c *linkCase) check(w *corpusWorld, want map[string]any, got sentRequest) bool {
	is, asked := map[string]any{"url": got.url, "method": got.method}, map[string]any{"url": c.url}
	api := fmt.Sprint(vsGet(w.kase, "origin", "api")) + "/"
	if "api" == want["to"] && nil == want["url"] && "file" != want["op"] {
		point := c.pointOf(want["op"])
		path, _, _ := strings.Cut(strings.TrimPrefix(got.url, api), "?")
		asked = map[string]any{"method": point["method"]}
		if parts := texts(point["parts"]); !strings.HasPrefix(got.url, api) ||
			!slices.EqualFunc(parts, strings.Split(path, "/"), func(part, name string) bool {
				return part == name || strings.HasPrefix(part, "{")
			}) {
			w.note("wire", "it goes to "+got.url+", not to "+strings.Join(parts, "/"))
		}
	}
	for _, name := range []string{"url", "method"} {
		if nil != want[name] {
			asked[name] = want[name]
		}
		w.note("wire", differs(is[name], asked, name, "its "+name)...)
	}
	bare, stated := want["bare"].(bool)
	bare = bare || (!stated && "api" != want["to"])
	body, said := want["body"]
	if (said || bare) && "#ANY" != body && !bytes.Equal(got.body, bytesOf(w.kase, body)) {
		w.note("wire", fmt.Sprintf("its body of %d byte(s) is not %s", len(got.body), jsonText(body)))
	}
	return bare
}

// In test mode a mock holds a record of the slot's entity, and a file in the slot.
func (c *linkCase) mocked(w *corpusWorld, options map[string]any) map[string]any {
	out := merged(options, map[string]any{"binary": map[string]any{}, "entity": map[string]any{}})
	testsupport.Place(out, "entity."+c.ref.entity+".p1", merged(params(c.ref.point), core.ToMapAny(options["record"])))
	if file := core.ToMapAny(options["file"]); nil != file {
		name := c.ref.slot.slot
		if "" == name {
			name = "$body"
		}
		testsupport.Place(out, "binary."+c.ref.entity+".p1."+name,
			map[string]any{"type": file["type"], "data": string(bytesOf(w.kase, file["body"]))})
	}
	delete(out, "file")
	delete(out, "record")
	return out
}

// The entity is one that names its record: that of a token, where there is one.
func (c *linkCase) begin(w *corpusWorld) {
	c.handle = nil
	w.ent = entityOf(w.client, c.ref.accessor)
	if nil != w.last {
		w.ent.Match(w.last["match"])
	} else if "record" != c.ref.kind {
		arm(w.ent, c.ref.slot)
	}
}

// The handle that a step calls: a link of the caller's own, by default the last, or the
// slot by its link alone, but where the case is about one that an operation writes as well.
func (c *linkCase) handleOf(w *corpusWorld, step map[string]any) (linkHandle, error) {
	if own := core.ToMapAny(step["own"]); nil != own {
		opts := merged(map[string]any{"url": c.url}, own)
		c.url = fmt.Sprint(opts["url"])
		delete(opts, "url")
		return w.client.Binary.Link(c.url, opts)
	}
	of := core.ToMapAny(w.kase["slot"])
	link := codec.SlotLink{Op: c.ref.op, Action: action(c.ref.point)}
	if session, _ := of["session"].(string); "" != session {
		link.Session = []string{session}
	}
	def := codec.BinarySlot{Action: c.ref.slot.slot, Link: map[string]codec.SlotLink{}}
	for _, fact := range c.facts {
		def.Link[fmt.Sprint(vsGet(fact, "dir"))] = link
	}
	if nil != of["direct"] {
		direct := map[string]string{c.ref.way: directOps(c.ref)[0]}
		def.Read, def.Write, def.Max = direct["read"], direct["write"], int64(countOf(of["direct"]))
	}
	ctx := w.client.GetUtility().MakeContext(map[string]any{"entity": w.ent}, w.client.GetRootCtx())
	return codec.NewBinaryHandle(w.ent, w.client, ctx, map[string]codec.BinarySlot{def.Action: def}, def.Action), nil
}

// The last token, or else the last link's URL, with what a step states: null takes one out.
func (c *linkCase) tokenOf(w *corpusWorld, given any) any {
	over, ok := given.(map[string]any)
	if !ok {
		return given
	}
	out := merged(map[string]any{"url": c.url}, w.last, over)
	maps.DeleteFunc(out, func(_ string, value any) bool { return nil == value })
	return out
}

func (c *linkCase) call(w *corpusWorld, step, ctrl map[string]any) (any, error) {
	opts := core.ToMapAny(step["opts"])
	switch step["do"] {
	case "abort":
		return nil, w.client.Binary.Abort(bg(), c.tokenOf(w, step["token"]), ctrl)
	case "call":
		got, err := core.RunBinaryOp(w.ent, c.ref.op, callArgs(c.ref.slot), ctrl)
		if list, ok := got.([]any); ok && 0 < len(list) {
			got = list[0]
		}
		if ent, ok := got.(core.ProjectNameEntityBase); ok {
			w.ent = ent
		}
		return nil, err
	}
	handle, err := c.handleOf(w, step)
	if nil != err {
		return nil, err
	}
	c.handle = handle
	slot, _ := handle.(*codec.BinaryHandle)
	if "bytes" == step["do"] {
		return handle.Bytes(bg(), opts, ctrl)
	}
	if "link" == step["do"] {
		link, err := slot.Link(bg(), c.ref.way, opts, ctrl)
		if nil != link {
			c.url = fmt.Sprint(link["url"])
		}
		return link, err
	}
	given := step["source"]
	if of := core.ToMapAny(given); nil == given || nil != of {
		given = bytesOf(w.kase, merged(of))
		if media, _ := of["type"].(string); "" != media {
			given = w.client.Binary.Bytes(given, map[string]any{"type": media})
		}
	}
	if token, ok := step["token"]; ok {
		opts = merged(opts, map[string]any{"resume": c.tokenOf(w, token)})
	}
	if nil != slot {
		return slot.Put(bg(), given, opts, ctrl)
	}
	return handle.(core.BinaryFar).Put(bg(), given, opts, ctrl)
}

func (c *linkCase) token() (token map[string]any) {
	if nil != c.handle {
		token, _ = c.handle.Token()
	}
	return token
}

func (c *linkCase) outcome(w *corpusWorld, out map[string]any, got any, token map[string]any) (wrong []string) {
	is := map[string]any{"link": got, "token": token, "record": w.ent.Data()}
	if nil != c.handle {
		is["info"], _ = c.handle.Info()
	}
	for _, name := range []string{"link", "token", "info", "record"} {
		wrong = append(wrong, differs(is[name], out, name, name)...)
	}
	if want, ok := out["bytes"]; ok {
		if read, _ := got.([]byte); !bytes.Equal(read, bytesOf(w.kase, want)) {
			wrong = append(wrong, fmt.Sprintf("the %d byte(s) read are not %s", len(read), jsonText(want)))
		}
	}
	return wrong
}

// The slot that a case runs on: the first of its kind, by default of one whose link can
// be asked for again, which no operation moves the bytes of. `apart` says whether its
// own operation has another key than the one that hands out its link.
func slotOf(want map[string]any) *linkSlot {
	// A link's form takes the encoder that only an SDK with such a body has.
	forms := nil != probe.GetRootCtx().Utility.Codec.Multipart
	for i, ref := range linkRefs {
		words := wordsOf(ref, nil)
		if want["way"] == ref.way &&
			((nil == want["kind"] && "record" != ref.kind) || want["kind"] == ref.kind) &&
			(nil == want["method"] || want["method"] == ref.point["method"]) &&
			(nil != want["direct"]) == (0 < len(directOps(ref))) &&
			(true != want["complete"] || nil != ref.complete) && (true != want["form"] || forms) &&
			(nil == want["apart"] || want["apart"] == (words["SLOTOP"] != words["LINKOP"])) {
			return &linkRefs[i]
		}
	}
	return nil
}

func missingLink(kase map[string]any) string {
	want, plugins := core.ToMapAny(kase["slot"]), []string{"indirect"}
	if nil != want["session"] {
		plugins = append(plugins, linkPlugin[want["session"].(string)])
	}
	lacks := lacksOf(kase, plugins...)
	if "" == lacks && nil == slotOf(want) {
		lacks = "a slot like " + jsonText(want)
	}
	return lacks
}

func runLinkCase(raw map[string]any) []string {
	want := core.ToMapAny(raw["slot"])
	ref, origin := slotOf(want), merged(corpusOrigin, core.ToMapAny(raw["origin"]))
	words, now := wordsOf(*ref, origin), time.Now().UTC().Truncate(time.Second).Add(time.Second)
	kase := core.ToMapAny(filledIn(raw, now, func(word string, _ int) (string, bool) {
		said, known := words[word]
		return said, known
	}))
	kase["origin"] = origin
	given, listed := kase["fact"].([]any)
	if !listed {
		given = []any{kase["fact"]}
	}
	facts := []any{}
	for _, fact := range given {
		made := map[string]any{"url": "link.href", "slot": ref.slot.slot, "dir": ref.way, "session": want["session"]}
		if true == want["complete"] {
			made["complete"] = ref.complete
		}
		facts = append(facts, merged(made, core.ToMapAny(fact)))
	}
	w := &corpusWorld{kase: kase, kind: &linkCase{ref: *ref, facts: facts}}
	return stating(*ref, facts, w.runSteps)
}

func TestLinkCorpus(t *testing.T) {
	runSections(t, []string{"link", "session"}, missingLink, runLinkCase)
}
