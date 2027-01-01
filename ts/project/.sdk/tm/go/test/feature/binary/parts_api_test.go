package binarytest

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"time"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/test/testsupport"
)

// The API of a case whose file goes in numbered parts: what it is to be sent, and its answers.

type partsCase struct {
	// The upload's entity, what opens it, and how many the API has opened.
	entity  string
	opening map[string]any
	uploads int
	// The API's record of each by its key, and of the one that the entity stands for.
	records map[string]map[string]any
	record  map[string]any
	// What a completion is to list of each part that the API was sent.
	entries []any
	// How many parts were asked for, and the link of the last.
	asked int
	url   string
	// What the upload's entity held before a send, and what it is to hold, or answer, after it.
	before, made map[string]any
}

var (
	loneBrace = regexp.MustCompile(`^\{(\w+)\}$`)
	anyBrace  = regexp.MustCompile(`\{([\w:]+)\}`)
	noWord    = regexp.MustCompile(`\W`)
)

func (c *partsCase) recordOf(kase map[string]any, id any, given any) map[string]any {
	record := map[string]any{}
	_, field := keyOf(c.entity)
	for _, op := range uploadOps(c.entity) {
		for _, path := range textsOf(op["fields"]) {
			if !strings.Contains(path, "{") {
				testsupport.Place(record, path, written(id)+"-"+noWord.ReplaceAllString(path, "-"))
			}
		}
	}
	if path, ok := vsGet(factsOf(c.entity), "size", "part").(string); ok {
		testsupport.Place(record, path, partSize(kase))
	}
	return merged(record, map[string]any{field: id}, core.ToMapAny(given))
}

// What the braces stand for in the nth part, or in the whole file after the last.
func (c *partsCase) valuesOf(kase map[string]any, n int) map[string]any {
	from, whole := 0, countOf(vsGet(kase, "file", "size"))
	size := whole
	if parts := fileParts(kase); n < len(parts) {
		size = countOf(parts[n])
		for _, one := range parts[:n] {
			from += countOf(one)
		}
	}
	out := map[string]any{"number": firstNumber(c.entity) + n, "offset": from, "size": size,
		"range": fmt.Sprintf("bytes %d-%d/%d", from, from+size-1, whole)}
	for name, all := range core.ToMapAny(vsGet(kase, "file", "hash")) {
		out[name] = vs.GetProp(all, n)
	}
	return out
}

// What a text of the model stands for: a value alone in braces keeps its type, and a
// text without braces is a path.
func valueOf(text string, values map[string]any, from any) any {
	if !strings.Contains(text, "{") {
		return vsGet(from, strings.Split(text, ".")...)
	}
	known := true
	said := any(anyBrace.ReplaceAllStringFunc(text, func(name string) string {
		value := values[strings.Trim(name, "{}")]
		known = known && nil != value
		return fmt.Sprint(value)
	}))
	if lone := loneBrace.FindStringSubmatch(text); nil != lone {
		said = values[lone[1]]
	}
	if !known {
		return "#ANY"
	}
	return said
}

// What a request is to give its endpoint, by the model's names.
func (c *partsCase) argsOf(kase map[string]any, role string, n int) map[string]any {
	op, out := uploadOp(c.entity, role), map[string]any{}
	key, field := keyOf(c.entity)
	names := texts(op["args"])
	if "open" == role {
		names = vs.KeysOf(c.opening)
	} else if "load" == role {
		names = argNamesOf(c.entity, op)
	}
	put := func(name string, value any) {
		if nil != value {
			out[name] = value
		}
	}
	for _, name := range names {
		put(name, c.opening[name])
	}
	for name, path := range core.ToMapAny(op["fields"]) {
		value := valueOf(fmt.Sprint(path), c.valuesOf(kase, n), c.record)
		if nil != value && slices.Contains(texts(op["text"]), name) {
			value = written(value)
		}
		put(name, value)
	}
	if nil == op["entity"] && "open" != role {
		put(key, c.record[field])
	}
	if list, ok := op["list"].(string); ok && "complete" == role {
		put(list, c.entries[:min(len(c.entries), len(fileParts(kase)))])
	}
	return out
}

// The endpoint that a request is for: the one that asks for the most of what it is given.
func (c *partsCase) pointOf(role string, args map[string]any) (found map[string]any) {
	most := -1
	for _, point := range uploadPoints(c.entity, uploadOp(c.entity, role)) {
		asks := texts(vsGet(point, "select", "exist"))
		if most < len(asks) && !slices.ContainsFunc(asks, func(name string) bool { return nil == args[name] }) {
			found, most = point, len(asks)
		}
	}
	return found
}

// The bytes of the file that a form has under a name.
func fileIn(body []byte, field string) []byte {
	mark, _, _ := bytes.Cut(body, []byte("\r\n"))
	_, after, _ := bytes.Cut(body, []byte(`; name="`+field+`"`))
	_, after, _ = bytes.Cut(after, []byte("\r\n\r\n"))
	file, _, _ := bytes.Cut(after, append([]byte("\r\n"), mark...))
	return file
}

func (c *partsCase) check(w *corpusWorld, want map[string]any, got sentRequest) bool {
	role, n := fmt.Sprint(want["op"]), countOf(vs.GetProp(want, "part", len(fileParts(w.kase))))
	if "ask" == role {
		role = "part"
	}
	values := c.valuesOf(w.kase, n)
	isPart := func(sent []byte) {
		if !bytes.Equal(sent, bytesOf(w.kase, map[string]any{"from": values["offset"], "size": values["size"]})) {
			w.note("wire", fmt.Sprintf("its %d byte(s) are not part %d", len(sent), n))
		}
	}
	from, _ := url.Parse(got.url)
	at, _, _ := strings.Cut(got.url, "?")
	is, asked := map[string]any{"url": at, "method": got.method}, map[string]any{"url": c.url, "method": "PUT"}
	if "leg" == role {
		is["url"] = got.url
		w.note("wire", differs(is, map[string]any{"it": asked}, "it", "it")...)
		isPart(got.body)
		return true
	}
	args := c.argsOf(w.kase, role, n)
	point, path := c.pointOf(role, args), []string{fmt.Sprint(corpusOrigin["api"])}
	parts := texts(point["parts"])
	for _, part := range parts {
		if name := paramRe.FindStringSubmatch(part); nil != name {
			part = url.PathEscape(written(args[name[1]]))
		}
		path = append(path, part)
	}
	asked = map[string]any{"url": strings.Join(path, "/"), "method": point["method"]}
	w.note("wire", differs(is, map[string]any{"it": asked}, "it", "it")...)

	if "part" == want["op"] {
		sent, by := got.body, core.ToMapAny(vsGet(factsOf(c.entity), "part", "bytes"))
		if "raw" != by["kind"] {
			sent = fileIn(sent, fmt.Sprint(by["field"]))
		}
		isPart(sent)
	}
	body := map[string]any{}
	if media, _ := got.headers["content-type"].(string); strings.HasPrefix(media, "application/json") {
		json.Unmarshal(got.body, &body)
	}
	for _, name := range vs.KeysOf(args) {
		if slices.Contains(parts, "{"+name+"}") {
			continue
		}
		sent, value := body[name], args[name]
		for _, arg := range append(declaredArgs(point, "query"), declaredArgs(point, "header")...) {
			if given, wire := argNames(arg); name == given && "query" == arg["kind"] {
				sent, value = strings.Join(from.Query()[wire], ","), written(value)
			} else if name == given {
				sent, value = got.headers[strings.ToLower(wire)], written(value)
			}
		}
		if ("#ANY" == value && nil == sent) || ("#ANY" != value && jsonText(sent) != jsonText(value)) {
			w.note("wire", fmt.Sprintf("its %s is %s, not %s", name, jsonText(sent), jsonText(value)))
		}
	}
	return false
}

// What the API answers, where the case does not say it: a part with values for the
// completion to list, which a link's bytes are answered with in part.
func (c *partsCase) reply(w *corpusWorld, req, res map[string]any, _ sentRequest) map[string]any {
	if nil == res["record"] && (nil != res["status"] || nil != res["body"]) {
		return res
	}
	facts, role := factsOf(c.entity), fmt.Sprint(req["op"])
	complete, headers := core.ToMapAny(facts["complete"]), core.ToMapAny(res["headers"])
	if "part" == role || "ask" == role {
		c.asked++
	}
	tags := map[string]any{}
	for _, path := range textsOf(complete["item"]) {
		if name, in := strings.CutPrefix(path, "header:"); in {
			tags[name] = fmt.Sprintf(`"tag-%d"`, c.asked)
		}
	}
	if "leg" == role {
		return map[string]any{"headers": tags}
	}
	of, n := role, countOf(req["part"])
	if "ask" == role {
		of = "part"
	}
	point := c.pointOf(of, c.argsOf(w.kase, of, n))
	_, field := keyOf(c.entity)
	switch role {
	case "open":
		c.uploads, c.entries, c.made = c.uploads+1, nil, nil
		c.record = c.recordOf(w.kase, fmt.Sprint("up-", c.uploads), res["record"])
		return recorded(point, c.record, headers)
	case "load":
		c.record = merged(c.opening, c.recordOf(w.kase, c.record[field], res["record"]))
		return recorded(point, c.record, headers)
	case "abort":
		return recorded(point, c.record, headers)
	case "complete":
		made := merged(c.record)
		if other, ok := complete["entity"].(string); ok {
			_, key := keyOf(other)
			made = map[string]any{key: "made-1"}
		}
		made["title"] = "finished"
		c.made = core.ToMapAny(restated(made, merged(core.ToMapAny(res["record"]))))
		return merged(res, recorded(point, c.made, headers))
	case "held":
		return recorded(point, c.listed(w, res), headers)
	}
	return c.taken(w, point, "ask" == role, n, tags)
}

// The API lists its parts in records of its own, with their tags bare of quotes. It
// gives the number of each only where the completion lists nothing.
func (c *partsCase) listed(w *corpusWorld, res map[string]any) any {
	if nil != res["record"] {
		return res["record"]
	}
	records := []any{}
	for _, one := range res["parts"].([]any) {
		n := countOf(one)
		if nil == vsGet(factsOf(c.entity), "complete", "list") {
			records = append(records, map[string]any{"no": c.valuesOf(w.kase, n)["number"]})
		} else if entry := core.ToMapAny(c.entries[n]); nil != entry {
			records = append(records, entry)
		} else {
			records = append(records, map[string]any{"tag": c.entries[n]})
		}
	}
	var out any
	json.Unmarshal([]byte(strings.ReplaceAll(jsonText(records), `\"`, "")), &out)
	return out
}

// The answer to a request for the nth part, and what the completion is to list of it.
func (c *partsCase) taken(w *corpusWorld, point map[string]any, asks bool, n int, tags map[string]any) map[string]any {
	facts := factsOf(c.entity)
	complete, part := core.ToMapAny(facts["complete"]), core.ToMapAny(facts["part"])
	record, own := map[string]any{"id": fmt.Sprint("part-", c.asked)}, nil == complete && nil == part["entity"]
	if own {
		record = merged(c.record)
	}
	record["note"] = fmt.Sprint("n", c.asked)
	for _, path := range textsOf(complete["item"]) {
		if !strings.ContainsAny(path, "{:") && "id" != path {
			testsupport.Place(record, path, fmt.Sprint("value-", c.asked))
		}
	}
	at := func(path any) any {
		if name, in := strings.CutPrefix(fmt.Sprint(path), "header:"); in {
			return tags[name]
		}
		return valueOf(fmt.Sprint(path), c.valuesOf(w.kase, n), record)
	}
	entry := any(merged(record))
	if item := core.ToMapAny(complete["item"]); nil != item {
		listed := map[string]any{}
		for name, path := range item {
			listed[name] = at(path)
		}
		entry = listed
	} else if nil != complete["item"] {
		entry = at(complete["item"])
	}
	c.entries = append(c.entries, make([]any, max(0, n+1-len(c.entries)))...)
	c.entries[n] = entry
	if own {
		c.made = merged(record)
	}
	links, _ := point["links"].([]any)
	for _, link := range links {
		if asks && "write" == vsGet(link, "dir") && vsGet(part, "bytes", "slot") == vsGet(link, "slot") {
			c.url = fmt.Sprint(corpusOrigin["far"], "/parts/", c.asked, "?sig=", signature(c.asked))
			testsupport.Place(record, fmt.Sprint(vsGet(link, "url")), c.url)
			if path, ok := vsGet(link, "expires").(string); ok {
				testsupport.Place(record, path, time.Now().UTC().Add(time.Hour).Format(time.RFC3339))
			}
		}
	}
	return recorded(point, record, tags)
}
