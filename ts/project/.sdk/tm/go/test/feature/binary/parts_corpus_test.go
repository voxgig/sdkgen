package binarytest

import (
	"fmt"
	"maps"
	"slices"
	"testing"
	"time"

	vs "github.com/voxgig/struct"

	sdk "GOMODULE"
	"GOMODULE/core"
)

// The shared cases of a file that an entity sends in numbered parts. Each runs on every
// upload of this SDK that it is for, with what it states in place of the model's facts.

// A new client's entity stands for the upload that there is.
func (c *partsCase) begin(w *corpusWorld) {
	w.ent = entityOf(w.client, uploadAccessors[c.entity])
	if nil != c.record {
		w.ent.Data(merged(c.opening, c.record))
	}
}

// In test mode a mock holds records of each entity that an upload's file can go to.
func (c *partsCase) mocked(_ *corpusWorld, options map[string]any) map[string]any {
	held, out := map[string]any{}, merged(options)
	for _, role := range []string{"complete", "slot"} {
		if name, ok := vsGet(factsOf(c.entity), role, "entity").(string); ok && true != options["empty"] {
			held[name] = map[string]any{"p1": map[string]any{}, "p2": map[string]any{}}
		}
	}
	delete(out, "empty")
	out["entity"] = held
	return out
}

func (c *partsCase) call(w *corpusWorld, step, ctrl map[string]any) (any, error) {
	facts, give := factsOf(c.entity), core.ToMapAny(step["give"])
	name, field := keyOf(c.entity)
	named := func(names []string) map[string]any {
		out := merged(c.opening)
		maps.DeleteFunc(out, func(name string, _ any) bool { return !slices.Contains(names, name) })
		return out
	}
	c.before = nil
	if "open" == step["do"] {
		c.record = nil
		if _, err := w.ent.Create(core.ToMapAny(restated(c.opening, merged(give))), ctrl); nil != err {
			return nil, err
		}
		if nil == c.record {
			c.record = core.ToMapAny(w.ent.Data())
		}
		c.records[written(c.record[field])] = c.record
		return nil, nil
	}
	// A step can name another upload, by what it loads or by its match.
	if key := merged(give, core.ToMapAny(step["match"]))[name]; nil != key {
		c.record = merged(c.records[written(key)], map[string]any{field: key})
	}
	switch step["do"] {
	case "load":
		names := argNamesOf(c.entity, uploadOp(c.entity, "load"))
		_, err := w.ent.Load(merged(named(names), map[string]any{name: c.record[field]}, give), ctrl)
		return nil, err
	case "give up":
		abort := uploadOp(c.entity, "abort")
		args := named(texts(abort["args"]))
		if nil != abort["action"] {
			args["$action"] = abort["action"]
		}
		_, err := core.RunBinaryOp(w.ent, fmt.Sprint(abort["op"]), args, ctrl)
		return nil, err
	case "abort":
		return nil, w.client.Binary.Abort(bg(), w.last, ctrl)
	}
	if nil != step["token"] {
		next, err := sessionOf(entityOf(w.client, uploadAccessors[c.entity])).resume(restated(w.last, step["token"]))
		if nil != err {
			return nil, err
		}
		w.ent = next.ent
	}
	if nil != step["match"] {
		w.ent.Match(merged(c.opening, core.ToMapAny(w.ent.Match()), core.ToMapAny(step["match"])))
	}
	if nil != step["data"] {
		w.ent.Data(restated(w.ent.Data(), step["data"]))
	}
	if nil != step["parts"] {
		w.kase["file"] = merged(core.ToMapAny(w.kase["file"]), map[string]any{"parts": step["parts"]})
	}
	c.rewire(w, "link" == vsGet(facts, "part", "bytes", "kind"), nil != facts["complete"])
	held, cut := core.ToMapAny(w.ent.Data()), core.ToMapAny(step["source"])
	source := any(bytesOf(w.kase, merged(map[string]any{"size": vsGet(w.kase, "file", "size")}, cut)))
	if nil != cut["name"] {
		source = w.client.Binary.Bytes(source, map[string]any{"name": cut["name"], "type": cut["type"]})
	}
	got, err := sessionOf(w.ent).send(source, core.ToMapAny(step["opts"]), ctrl)
	if nil != err {
		return nil, err
	}
	c.before = held
	return got, nil
}

// A link is asked for each part before its bytes go, and nothing completes an upload that
// its last part ends.
func (c *partsCase) rewire(w *corpusWorld, linked, completes bool) {
	w.mu.Lock()
	defer w.mu.Unlock()
	wire := []any{}
	for _, one := range w.wire {
		req, res := core.ToMapAny(vsGet(one, "req")), vsGet(one, "res")
		leg := map[string]any{"req": map[string]any{"op": "leg", "part": req["part"],
			"headers": map[string]any{"content-type": "#ANY"}}, "res": res}
		switch {
		case "complete" == req["op"] && !completes:
		case "leg" == req["op"]:
			wire = append(wire, leg)
		case "part" == req["op"] && linked:
			wire = append(wire, map[string]any{"req": merged(req, map[string]any{"op": "ask"})}, leg)
		case "ask" == req["op"] && !linked:
			wire = append(wire, map[string]any{"req": merged(req, map[string]any{"op": "part"}), "res": res})
		default:
			wire = append(wire, one)
		}
	}
	w.wire = wire
}

func (c *partsCase) token(w *corpusWorld) map[string]any {
	token, _ := sessionOf(w.ent).token()
	return token
}

// What Send leaves: the token, the entity that it answers, and in test mode the file.
func (c *partsCase) outcome(w *corpusWorld, out map[string]any, got any, token map[string]any) []string {
	facts, wrong := factsOf(c.entity), differs(token, out, "token", "the token")
	_, field := keyOf(c.entity)
	is := func(what string, value, want any) {
		if jsonText(value) != jsonText(want) {
			wrong = append(wrong, what+" is "+jsonText(value)+", not "+jsonText(want))
		}
	}
	if nil != vsGet(out, "token", "offset") && 0 < len(c.entries) {
		went := 0
		for n := range fileParts(w.kase) {
			if countOf(c.valuesOf(w.kase, n)["offset"]) < countOf(token["offset"]) || 0 == countOf(vsGet(w.kase, "file", "size")) {
				went++
			}
		}
		var listed any
		if nil != vsGet(facts, "complete", "list") && 0 < went {
			listed = c.entries[:min(went, len(c.entries))]
		}
		is("what the token lists", token["parts"], listed)
	}
	if nil != c.before {
		other, ent := vsGet(facts, "complete", "entity"), got.(sdk.ProjectNameEntityBase)
		held, made := core.ToMapAny(ent.Data()), c.made
		if nil == other {
			is("what Send answers", ent == w.ent, true)
		} else {
			is("the entity that Send answers", ent.GetName(), other)
			is("the record of the upload", w.ent.Data(), c.before)
			_, field = keyOf(fmt.Sprint(other))
		}
		switch id := out["made"]; {
		case nil != id:
			is("the record of the file", held[field], id)
		case nil == made && nil == facts["complete"] && nil != vsGet(facts, "part", "entity"):
			// The entity keeps its record where nothing that it sends answers one.
			is("the record of the file", held, c.before)
		case nil == made && nil == other:
			is("the record of the file", held, c.records[written(held[field])])
		case nil != made:
			is("the record of the file", held, made)
		}
	}
	if want, stated := out["slot"]; stated {
		slot, want := core.ToMapAny(facts["slot"]), core.ToMapAny(want)
		of, id := fmt.Sprint(vs.GetProp(slot, "entity", c.entity)), "p1"
		if of == c.entity {
			_, field = keyOf(of)
			id = written(vsGet(w.ent.Data(), field))
		}
		slots := w.feature("test").(interface{ Slots() map[string]any }).Slots()
		file := vsGet(slots, of, fmt.Sprint(vs.GetProp(want, "id", id)), fmt.Sprint(slot["action"]))
		is("the file in the slot", nil != file, nil != want)
		for _, name := range vs.KeysOf(want) {
			if "id" != name {
				wrong = append(wrong, differs(memberOf(file, name), want, name, "the "+name+" of the file in the slot")...)
			}
		}
	}
	return wrong
}

func uploadsFor(kase map[string]any) []string {
	wants := core.ToMapAny(kase["upload"])
	completes, states := core.ToMapAny(kase["session"])["complete"]
	return slices.DeleteFunc(vs.KeysOf(binaryConfig["entity"]), func(entity string) bool {
		if "parts" != factsOf(entity)["dialect"] || "" == uploadAccessors[entity] {
			return true
		}
		// Send declares the class that the model's completion answers, which no case can change.
		if states && nil == completes && nil != vsGet(factsOf(entity), "complete", "entity") {
			return true
		}
		kind, plugins := uploadKind(entity)
		return slices.ContainsFunc(plugins, func(name string) bool { return !has[name] }) ||
			slices.ContainsFunc(vs.KeysOf(wants), func(name string) bool {
				list, many := wants[name].([]any)
				return !many && wants[name] != kind[name] || many && !slices.Contains(list, kind[name])
			})
	})
}

func missingUpload(kase map[string]any) string {
	lacks := lacksOf(kase, "session-parts")
	if "" == lacks && 0 == len(uploadsFor(kase)) {
		lacks = "an upload like " + jsonText(kase["upload"])
	}
	return lacks
}

func runPartsCase(raw map[string]any) []string {
	found := []string{}
	for _, entity := range uploadsFor(raw) {
		onUpload(entity, raw, func() {
			now := time.Now().UTC().Truncate(time.Second).Add(time.Second)
			kase, kind := core.ToMapAny(filledIn(raw, now, uploadWords(entity))), vsGet(factsOf(entity), "part", "bytes", "kind")
			kase["origin"] = corpusOrigin
			c := &partsCase{entity: entity, opening: openingOf(entity, kase), records: map[string]map[string]any{}}
			w := &corpusWorld{kase: kase, kind: c, keyless: signsBody && "form" == kind}
			for _, what := range w.runSteps() {
				found = append(found, what+" ("+entity+")")
			}
		})
	}
	return found
}

func TestPartsCorpus(t *testing.T) {
	runSections(t, []string{"parts"}, missingUpload, runPartsCase)
}
