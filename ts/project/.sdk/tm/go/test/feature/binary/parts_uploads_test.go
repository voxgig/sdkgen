package binarytest

import (
	"fmt"
	"regexp"
	"slices"
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/test/testsupport"
)

// The uploads in numbered parts that this SDK has, and what its model says of each.

var uploadAccessors = accessors(probe)

// Whether the API's own signature holds a hash of the body, which a form has none of.
var signsBody = func() bool {
	schemes, _ := binaryConfig["schemes"].([]any)
	signer := vs.GetPath(schemes, "0.hmac")
	return strings.Contains(fmt.Sprint(vsGet(signer, "sign"), vsGet(signer, "value")), "bodyhash")
}()

var uploadRoles = []string{"part", "complete", "abort", "held"}

var statedHash = regexp.MustCompile(`\{(md5|sha\d+)`)

func factsOf(entity string) map[string]any {
	return core.ToMapAny(vsGet(binaryConfig, "entity", entity, "session"))
}

// The texts of an entry that is one, or a map of them.
func textsOf(item any) []string {
	if text, ok := item.(string); ok {
		return []string{text}
	}
	out := []string{}
	for _, name := range vs.KeysOf(item) {
		out = append(out, fmt.Sprint(vsGet(item, name)))
	}
	return out
}

// The text of a value in a URL or a header.
func written(value any) string {
	if text, ok := value.(string); ok {
		return text
	}
	return jsonText(value)
}

func fileParts(kase map[string]any) []any {
	parts, _ := vsGet(kase, "file", "parts").([]any)
	return parts
}

func partSize(kase map[string]any) any {
	if size := vsGet(kase, "file", "part"); nil != size {
		return size
	}
	return fileParts(kase)[0]
}

// The name of an entity's key in a match, and that in a record.
func keyOf(entity string) (string, string) {
	id := vsGet(binaryConfig, "entity", entity, "id")
	name := fmt.Sprint(vs.GetProp(id, "name", "id"))
	return name, fmt.Sprint(vs.GetProp(id, "field", name))
}

// An operation of the upload, or one of the entity's own that no fact names.
func uploadOp(entity string, role string) map[string]any {
	if op := core.ToMapAny(factsOf(entity)[role]); nil != op {
		return op
	}
	if "open" == role {
		role = "create"
	}
	return map[string]any{"op": role}
}

func uploadOps(entity string) []map[string]any {
	out := []map[string]any{}
	for _, role := range uploadRoles {
		if nil != factsOf(entity)[role] {
			out = append(out, uploadOp(entity, role))
		}
	}
	return out
}

func uploadPoints(entity string, op map[string]any) []map[string]any {
	points := opPoints(fmt.Sprint(vs.GetProp(op, "entity", entity)), fmt.Sprint(op["op"]))
	return slices.DeleteFunc(points, func(point map[string]any) bool {
		return vs.GetProp(op, "action", "") != action(point)
	})
}

func argNamesOf(entity string, op map[string]any) []string {
	out := []string{}
	for _, point := range uploadPoints(entity, op) {
		for _, arg := range everyArg(point) {
			name, _ := argNames(arg)
			out = append(out, name)
		}
	}
	return out
}

// What is special about an upload, by the names that a case has for it, and its plugins.
func uploadKind(entity string) (map[string]any, []string) {
	facts, stated, plugins := factsOf(entity), []string{}, []string{"session-parts"}
	part, complete := core.ToMapAny(facts["part"]), core.ToMapAny(facts["complete"])
	for _, item := range []any{part["fields"], complete["item"], complete["fields"]} {
		stated = append(stated, textsOf(item)...)
	}
	said, bytes := strings.Join(stated, ","), vsGet(part, "bytes", "kind")
	if statedHash.MatchString(said) {
		plugins = append(plugins, "digest")
	}
	if "link" == bytes {
		plugins = append(plugins, "indirect")
	}
	return map[string]any{
		"bytes": bytes, "reads": "load" == part["op"], "loads": true == facts["loads"],
		"apart":    nil != part["entity"] || ("create" != part["op"] && "load" != part["op"]),
		"complete": nil != complete, "made": nil != complete["entity"], "list": nil != complete["list"],
		"held": nil != facts["held"], "abort": nil != facts["abort"], "ranged": strings.Contains(said, "{range}"),
	}, plugins
}

func firstNumber(entity string) int {
	return countOf(vs.GetProp(factsOf(entity)["part"], "first", 1))
}

// What the words of a case stand for, beside a signature.
func uploadWords(entity string) func(word string, n int) (string, bool) {
	facts := factsOf(entity)
	part, complete := core.ToMapAny(facts["part"]), core.ToMapAny(facts["complete"])
	key := func(op map[string]any) string {
		of, action := vs.GetProp(op, "entity", entity), vs.GetProp(op, "action", "")
		return strings.TrimSuffix(fmt.Sprint(of, ".", op["op"], ":", action), ":")
	}
	writes := part
	if "load" == part["op"] {
		writes = merged(part, map[string]any{"op": "update"})
	}
	if nil == complete {
		complete = map[string]any{"op": "create"}
	}
	name, field := keyOf(entity)
	gives := fmt.Sprint(vs.GetProp(facts["abort"], "op", " "))
	words := map[string]any{
		"API": corpusOrigin["api"], "FAR": corpusOrigin["far"], "MADE": vs.GetProp(complete, "entity", entity),
		"PARTOP": key(part), "WRITEOP": key(writes), "ENDOP": key(complete), "OPENOP": entity + ".create",
		"LOADOP": entity + ".load", "GIVEUP": strings.ToUpper(gives[:1]) + gives[1:],
		"GIVEACT": vs.GetProp(facts["abort"], "action", ""), "KEY": name, "FIELD": field,
	}
	return func(word string, n int) (string, bool) {
		words["NO"] = firstNumber(entity) + n
		said, known := words[word]
		return fmt.Sprint(said), known
	}
}

// What opens an upload: what its endpoint needs, the size of its parts where the API
// says that, and what of this body another operation requires as well.
func openingOf(entity string, kase map[string]any) map[string]any {
	opening, declared := params(uploadPoints(entity, uploadOp(entity, "open"))[0]), []string{}
	for _, op := range uploadOps(entity) {
		declared = append(declared, argNamesOf(entity, op)...)
	}
	for _, op := range uploadOps(entity) {
		for _, name := range texts(op["args"]) {
			if !slices.Contains(declared, name) {
				opening[name] = name + "-1"
			}
		}
	}
	if path, ok := vsGet(factsOf(entity), "size", "part").(string); ok {
		testsupport.Place(opening, path, partSize(kase))
	}
	return opening
}

// Runs with the facts of a case. An operation takes each value whose name begins with `x-`,
// which only a case gives it, in a header, and there each of the case's own arguments too.
func onUpload(entity string, kase map[string]any, run func()) {
	model := core.ToMapAny(vsGet(binaryConfig, "entity", entity))
	session, id := core.ToMapAny(model["session"]), model["id"]
	name, field := keyOf(entity)
	defer func() { model["session"], model["id"] = session, id }()

	given, spelt := core.ToMapAny(kase["session"]), fmt.Sprint(vs.GetProp(kase, "key", field))
	facts := merged(map[string]any{"slot": map[string]any{"action": "whole"}},
		core.ToMapAny(restated(session, merged(given))))
	if slot, said := given["slot"]; said && nil == slot {
		delete(facts, "slot")
	}
	size, said := kase["size"]
	if _, path := vsGet(session, "size", "part").(string); !said && path {
		size = session["size"]
	} else if !said {
		size = map[string]any{"part": partSize(kase)}
	}
	facts["size"] = size
	for _, role := range append([]string{"open", "load"}, uploadRoles...) {
		op, headers := core.ToMapAny(facts[role]), []any{}
		header := func(name string, needed any) {
			headers = append(headers, map[string]any{"name": name, "orig": name, "type": "`$STRING`",
				"kind": "header", "reqd": needed})
		}
		own, _ := op["args"].([]any)
		args, fields := slices.Clone(own), merged(core.ToMapAny(op["fields"]))
		for _, name := range vs.KeysOf(fields) {
			// The model names the key of the record, which a case can spell otherwise.
			if field == fields[name] {
				fields[name] = spelt
			}
			if strings.HasPrefix(name, "x-") {
				header(name, false)
			}
		}
		for _, name := range vs.KeysOf(kase["args"]) {
			if needed := vsGet(kase, "args", name, role); nil != needed {
				args = append(args, name)
				header(name, needed)
			}
		}
		named := op
		if nil == op {
			named = uploadOp(entity, role)
		}
		for _, point := range uploadPoints(entity, named) {
			defer func(point map[string]any, held any) { point["args"] = held }(point, point["args"])
			own, _ := vsGet(point, "args", "header").([]any)
			point["args"] = merged(core.ToMapAny(point["args"]),
				map[string]any{"header": append(slices.Clone(own), headers...)})
		}
		if nil != op {
			facts[role] = merged(op, map[string]any{"args": args, "fields": fields})
		}
	}
	model["session"], model["id"] = facts, map[string]any{"name": name, "field": spelt}
	run()
}
