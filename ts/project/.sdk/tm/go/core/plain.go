package core

import (
	"bytes"
	"encoding"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"math"
	"net/http"
	"net/url"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	vs "github.com/voxgig/struct"
)

// How much of a value its JSON form changes. One that holds itself has none.
const (
	plainSame = iota
	plainChanged
	plainCircular
)

type plainForm struct {
	val  any
	kind int
}

// What a map, a list or a pointer is known by while a value is walked.
type nodeKey struct {
	kind reflect.Type
	at   uintptr
	size int
}

// plainWalk is one reading of a value. Its forms hold the maps and lists it has
// reached: circular until a form is known, and from then on where that form
// holds a circular reference, so what a walk gives never outgrows what it was
// given.
type plainWalk struct {
	forms map[nodeKey]plainForm
	file  bool
	// What stands for a struct or an array with a text of its own, and whether
	// the walk met one. A walk without it reads what each holds.
	own   func(own any) plainForm
	owned bool
}

func newWalk(own func(own any) plainForm) *plainWalk {
	return &plainWalk{forms: map[nodeKey]plainForm{}, own: own}
}

// circular stands in a call's values where one holds itself, so that no later
// walk runs on and on.
type circular struct{}

func (circular) MarshalJSON() ([]byte, error) {
	return nil, errors.New(circular{}.String())
}

func (circular) String() string {
	return "a circular reference"
}

// Plain is what a program passes, as the values JSON has: a map or a list of
// any type with its items in their own form, else what encoding/json makes of
// it. The same value where nothing in it changes. File content stays as it is,
// and so does what JSON has no form for, and a struct or an array with a text
// of its own, which a path and a header send. In a body it is what it holds.
func Plain(val any) any {
	return newWalk(keptForm).read(val).val
}

// BodyForm is a value as a body holds it.
func BodyForm(val any) any {
	return newWalk(nil).read(val).val
}

// SentForm is a value as the server that gets it in a URL reads it.
func SentForm(val any) any {
	return newWalk(textForm).read(val).val
}

// QueryForm is a whole query, where such a value is the names or the items it
// holds, else its text. An item goes out by its own.
func QueryForm(query map[string]any, point map[string]any) map[string]any {
	names := NameMap(query)
	if nil == names {
		return nil
	}
	out := make(map[string]any, len(names))
	for name, val := range names {
		out[name] = queryValue(val, "deepObject" == vs.GetProp(QueryArg(point, name), "style"))
	}
	return out
}

// QueryArg is the query parameter of a name: the one sent under it, else the one
// the model calls so.
func QueryArg(point map[string]any, name string) any {
	args, _ := vs.GetPath(point, []any{"args", "query"}).([]any)
	for _, field := range []string{"orig", "name"} {
		for _, arg := range args {
			if name == vs.GetProp(arg, field) {
				return arg
			}
		}
	}
	return nil
}

// IsFlat is whether a list holds no list or map, but for values with a text of
// their own.
func IsFlat(val any) bool {
	return vs.IsList(val) && holdsItems(val) &&
		!slices.ContainsFunc(vs.Items(val), func(item [2]any) bool { return holdsItems(item[1]) })
}

func holdsItems(val any) bool {
	return vs.IsNode(val) && !IsBytes(val) && !HasText(val)
}

func queryValue(val any, deep bool) any {
	if HasText(val) {
		held := newWalk(keptForm).held(val).val
		if vs.IsEmpty(held) || HasText(held) {
			return SentForm(val)
		}
		val = held
	}
	item := func(val any) any {
		if deep || HasText(val) {
			return SentForm(val)
		}
		return BodyForm(val)
	}
	switch items := val.(type) {
	case map[string]any:
		out := make(map[string]any, len(items))
		for name, val := range items {
			out[name] = item(val)
		}
		return out
	case []any:
		out := make([]any, len(items))
		for i, val := range items {
			out[i] = item(val)
		}
		return out
	}
	return val
}

// MatchForm is an entity's match as given, but in its sent form where a value in
// it has a text of its own or holds itself.
func MatchForm(match any) any {
	walk := newWalk(textForm)
	if form := walk.read(match); walk.owned || plainCircular == form.kind {
		return form.val
	}
	return match
}

// KeptMatch is a match that goes out as a call's data: each value in it as it
// was given, a file among them.
func KeptMatch(match any) map[string]any {
	if form := newWalk(textForm).read(match); plainCircular == form.kind {
		match = form.val
	}
	out := ToMapAny(vs.Clone(match))
	if nil == out {
		return map[string]any{}
	}
	return out
}

// ShownMatch is what a reader gets of such a match: MatchForm's copy, and what
// a file or a whole body is, never its content.
func ShownMatch(match map[string]any) map[string]any {
	out := ToMapAny(vs.Clone(MatchForm(match)))
	for name, val := range out {
		out[name], _ = shownFiles(val)
	}
	if body, ok := out["$body"].(string); ok {
		out["$body"] = describeBytes(len(body))
	}
	return out
}

// A value with each file in it as what it is, and whether it holds one.
func shownFiles(val any) (any, bool) {
	if src, ok := AsAnySource(val); ok {
		return DescribeSource(src), true
	}
	if IsStream(val) {
		return map[string]any{"binary$": "stream"}, true
	}
	switch v := Plain(val).(type) {
	case []byte:
		return describeBytes(len(v)), true
	case map[string]any:
		out, holds := make(map[string]any, len(v)), false
		for name, item := range v {
			shown, file := shownFiles(item)
			out[name], holds = shown, holds || file
		}
		if holds {
			return out, true
		}
	case []any:
		out, holds := make([]any, len(v)), false
		for i, item := range v {
			shown, file := shownFiles(item)
			out[i], holds = shown, holds || file
		}
		if holds {
			return out, true
		}
	}
	return val, false
}

func describeBytes(size int) map[string]any {
	return map[string]any{"binary$": "bytes", "size": size}
}

func keptForm(own any) plainForm {
	return plainForm{own, plainSame}
}

// The text of a value that has its own, and the value itself where its method panics.
func textForm(own any) (form plainForm) {
	defer func() {
		if nil != recover() {
			form = keptForm(own)
		}
	}()
	return plainForm{own.(fmt.Stringer).String(), plainChanged}
}

// HasText is whether a path, a header and a cookie send what a value's String
// method gives: that of a struct or an array which writes no JSON of its own.
func HasText(val any) bool {
	if _, texts := val.(fmt.Stringer); !texts || isNil(val) || writesItself(val) || IsStream(val) {
		return false
	}
	held := reflect.TypeOf(val)
	if reflect.Pointer == held.Kind() {
		held = held.Elem()
	}
	_, failure := val.(error)
	_, source := AsAnySource(val)
	return !failure && !source && (reflect.Struct == held.Kind() || reflect.Array == held.Kind())
}

func (w *plainWalk) read(val any) plainForm {
	same := plainForm{val, plainSame}
	if settled(val) {
		return same
	}
	switch v := val.(type) {
	case time.Time:
		if text, err := v.MarshalText(); err == nil {
			return plainForm{string(text), plainChanged}
		}
	case *url.URL:
		if nil != v {
			return plainForm{v.String(), plainChanged}
		}
	case url.URL:
		return plainForm{v.String(), plainChanged}
	}

	if isNil(val) {
		return plainForm{nil, plainChanged}
	}
	if _, source := AsAnySource(val); source || IsStream(val) {
		w.file = true
		return same
	}
	if writesItself(val) {
		return readForm(val)
	}
	if nil != w.own && HasText(val) {
		w.owned = true
		return w.own(val)
	}

	rv := reflect.ValueOf(val)
	switch rv.Kind() {
	case reflect.String:
		return plainForm{rv.String(), plainChanged}
	case reflect.Bool:
		return plainForm{rv.Bool(), plainChanged}
	case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64:
		return plainForm{rv.Int(), plainChanged}
	case reflect.Uint, reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64:
		return plainForm{rv.Uint(), plainChanged}
	case reflect.Float32:
		return plainForm{float32(rv.Float()), plainChanged}
	case reflect.Float64:
		return plainForm{rv.Float(), plainChanged}
	case reflect.Struct:
		return w.fields(rv)
	case reflect.Array:
		return w.list(rv)
	case reflect.Slice:
		if reflect.Uint8 == rv.Type().Elem().Kind() {
			return plainForm{rv.Bytes(), plainChanged}
		}
		if 0 == rv.Len() || ownItems(rv.Type()) {
			return same
		}
	case reflect.Pointer:
		if reflect.Struct == rv.Elem().Kind() {
			return w.fields(rv)
		}
	case reflect.Map:
	default:
		return same
	}

	size := 0
	if reflect.Pointer != rv.Kind() {
		size = rv.Len()
	}
	key := nodeKey{rv.Type(), rv.Pointer(), size}
	if form, met := w.forms[key]; met {
		return form
	}
	w.forms[key] = plainForm{circular{}, plainCircular}
	form := same
	switch rv.Kind() {
	case reflect.Map:
		form = w.names(rv)
	case reflect.Slice:
		form = w.list(rv)
	case reflect.Pointer:
		form = w.read(rv.Elem().Interface())
		form.kind = max(form.kind, plainChanged)
	}
	if plainCircular != form.kind {
		w.forms[key] = form
	}
	return form
}

// settled is whether JSON has a value as it is: a scalar, or a few levels of
// maps and lists of them. Most of a body is that, so a walk does not remember one.
func settled(val any) bool {
	return settledWithin(val, 4)
}

func settledWithin(val any, levels int) bool {
	switch v := val.(type) {
	case map[string]any:
		if nil == v || 0 == levels {
			return false
		}
		for _, item := range v {
			if !settledWithin(item, levels-1) {
				return false
			}
		}
		return true
	case []any:
		if nil == v || 0 == levels {
			return false
		}
		for _, item := range v {
			if !settledWithin(item, levels-1) {
				return false
			}
		}
		return true
	}
	return isScalar(val)
}

func isScalar(val any) bool {
	switch val.(type) {
	case nil, string, bool, json.Number, []byte, circular,
		int, int8, int16, int32, int64, uint, uint8, uint16, uint32, uint64, float32, float64:
		return true
	}
	return false
}

// What a value with a text of its own holds, whose text is not to stand for it.
func (w *plainWalk) held(own any) plainForm {
	rv := reflect.ValueOf(own)
	if at := reflect.Indirect(rv); reflect.Array == at.Kind() {
		return w.list(at)
	}
	return w.fields(rv)
}

// A struct's JSON, and in it each field that has or holds a text of its own as
// the walk reads that field.
func (w *plainWalk) fields(rv reflect.Value) plainForm {
	form := readForm(rv.Interface())
	names, ok := form.val.(map[string]any)
	if nil == w.own || !ok {
		return form
	}
	rv = reflect.Indirect(rv)
	for _, field := range textFieldsOf(rv.Type()) {
		item, err := rv.FieldByIndexErr(field.at)
		if held, named := names[field.name]; named && nil == err {
			walk := plainWalk{forms: w.forms, own: w.own}
			if read := walk.read(itemOf(item)); walk.owned && reflect.DeepEqual(held, readForm(itemOf(item)).val) {
				names[field.name], w.owned = read.val, true
			}
		}
	}
	return form
}

// The fields of a struct type, by their names in JSON, that may have or hold a
// text of their own. The others are not read a second time.
type textField struct {
	name string
	at   []int
}

var textFields sync.Map

func textFieldsOf(kind reflect.Type) []textField {
	if found, known := textFields.Load(kind); known {
		return found.([]textField)
	}
	out := []textField{}
	for _, field := range reflect.VisibleFields(kind) {
		if field.IsExported() && mayHoldText(field.Type, map[reflect.Type]bool{}) {
			name, _, _ := strings.Cut(field.Tag.Get("json"), ",")
			if "" == name {
				name = field.Name
			}
			out = append(out, textField{name, field.Index})
		}
	}
	textFields.Store(kind, out)
	return out
}

func mayHoldText(kind reflect.Type, met map[reflect.Type]bool) bool {
	if met[kind] || scalar(kind.Kind()) || reflect.String == kind.Kind() {
		return false
	}
	met[kind] = true
	if reflect.Interface == kind.Kind() {
		return true
	}
	if writesItself(reflect.Zero(kind).Interface()) {
		return false
	}
	_, texts := reflect.New(kind).Interface().(fmt.Stringer)
	switch kind.Kind() {
	case reflect.Struct:
		return texts || slices.ContainsFunc(reflect.VisibleFields(kind), func(field reflect.StructField) bool {
			return field.IsExported() && mayHoldText(field.Type, met)
		})
	case reflect.Array:
		return texts || mayHoldText(kind.Elem(), met)
	case reflect.Slice, reflect.Map, reflect.Pointer:
		return mayHoldText(kind.Elem(), met)
	}
	return false
}

func (w *plainWalk) names(rv reflect.Value) plainForm {
	out, own := rv.Interface().(map[string]any)
	if !own {
		out = make(map[string]any, rv.Len())
		kind := plainChanged
		for iter := rv.MapRange(); iter.Next(); {
			form := w.read(iter.Value().Interface())
			out[keyText(iter.Key())] = form.val
			kind = max(kind, form.kind)
		}
		return plainForm{out, kind}
	}
	kind := plainSame
	for name, item := range out {
		form := w.read(item)
		if plainSame == form.kind {
			continue
		}
		if plainSame == kind {
			out = maps.Clone(out)
		}
		out[name] = form.val
		kind = max(kind, form.kind)
	}
	return plainForm{out, kind}
}

func (w *plainWalk) list(rv reflect.Value) plainForm {
	out, own := rv.Interface().([]any)
	if !own {
		out = make([]any, rv.Len())
		kind := plainChanged
		for i := range out {
			form := w.read(itemOf(rv.Index(i)))
			out[i] = form.val
			kind = max(kind, form.kind)
		}
		return plainForm{out, kind}
	}
	kind := plainSame
	for i, item := range out {
		form := w.read(item)
		if plainSame == form.kind {
			continue
		}
		if plainSame == kind {
			out = slices.Clone(out)
		}
		out[i] = form.val
		kind = max(kind, form.kind)
	}
	return plainForm{out, kind}
}

func keyText(key reflect.Value) string {
	if reflect.String == key.Kind() {
		return key.String()
	}
	return vs.Stringify(SentForm(key.Interface()))
}

// A struct is read through its address where it has one, as encoding/json
// reads it: the methods that write it may be the pointer's.
func itemOf(item reflect.Value) any {
	if item.CanAddr() {
		at := item.Addr().Interface()
		if reflect.Struct == item.Kind() || writesItself(at) || HasText(at) {
			return at
		}
	}
	return item.Interface()
}

// Whether a list holds JSON's own types alone, or lists of them. Such a list
// reads as one everywhere, so a long vector is not copied.
func ownItems(list reflect.Type) bool {
	item := list.Elem()
	for reflect.Slice == item.Kind() && "" == item.PkgPath() {
		item = item.Elem()
	}
	return "" == item.PkgPath() && (reflect.String == item.Kind() || scalar(item.Kind()))
}

// A boolean or a number.
func scalar(kind reflect.Kind) bool {
	return reflect.Bool <= kind && kind <= reflect.Float64
}

func writesItself(val any) bool {
	_, asjson := val.(json.Marshaler)
	_, astext := val.(encoding.TextMarshaler)
	return asjson || astext
}

// What encoding/json writes of a value, read back, and the value itself where
// it writes none.
func readForm(val any) plainForm {
	text, err := json.Marshal(val)
	if err != nil {
		return plainForm{val, plainSame}
	}
	reader := json.NewDecoder(bytes.NewReader(text))
	reader.UseNumber()
	var out any
	if err := reader.Decode(&out); err != nil {
		return plainForm{val, plainSame}
	}
	return plainForm{readBack(out), plainChanged}
}

// An entity's own JSON names the entity too, which no API declares.
func readBack(val any) any {
	switch v := val.(type) {
	case json.Number:
		return numberOf(v)
	case map[string]any:
		delete(v, "voxgig$entity")
		for name, item := range v {
			v[name] = readBack(item)
		}
	case []any:
		for i, item := range v {
			v[i] = readBack(item)
		}
	}
	return val
}

// The float64 encoding/json gives a number, or where that would change its
// digits, a type that keeps them.
func numberOf(num json.Number) any {
	text := num.String()
	if near, err := num.Float64(); err == nil {
		if back, err := json.Marshal(near); err == nil && text == string(back) {
			return near
		}
	}
	if whole, err := strconv.ParseInt(text, 10, 64); err == nil {
		return whole
	}
	if whole, err := strconv.ParseUint(text, 10, 64); err == nil {
		return whole
	}
	return num
}

// JSONForm is a value as encoding/json writes and reads it, but for a number
// whose digits that would change, and Plain's form where JSON has none for it
// or it holds a text of its own.
func JSONForm(val any) any {
	walk := newWalk(keptForm)
	out := walk.read(val).val
	if kind, _ := formless(out); walk.owned || "" != kind {
		return out
	}
	return readForm(out).val
}

// NameMap is the names with their values that a map or a struct holds, and nil
// for what holds no names. An http.Header gives each name its text, and a
// url.Values a name it holds once its value alone.
func NameMap(val any) map[string]any {
	walk := newWalk(keptForm)
	read := walk.read
	if HasText(val) {
		read = walk.held
	}
	names, _ := read(val).val.(map[string]any)
	switch held := val.(type) {
	case http.Header:
		for name, list := range held {
			names[name] = HeaderText(name, list)
		}
	case url.Values:
		for name, list := range held {
			if 1 == len(list) {
				names[name] = list[0]
			}
		}
	}
	return names
}

// HeaderMap is a call's own headers, each value as the text that goes out. A
// nil stays, since it drops the client's header of its name, and so does a
// value without a text, for the call to refuse.
func HeaderMap(val any) map[string]any {
	names := NameMap(val)
	if nil == names {
		return nil
	}
	out := make(map[string]any, len(names))
	for name, item := range names {
		out[name] = item
		if kind, _ := Textless(item, false); nil != item && "" == kind {
			out[name] = HeaderText(name, item)
		}
	}
	return out
}

func HeaderText(name string, val any) string {
	texts := []string{}
	for _, item := range SimpleItems(val) {
		texts = append(texts, WireText(item))
	}
	if strings.EqualFold("cookie", name) {
		return strings.Join(texts, "; ")
	}
	return strings.Join(texts, ",")
}

// WireText is one item's text in a URL, a header or a cookie: a value's own, or
// the JSON text of a list or a map.
func WireText(val any) string {
	if HasText(val) {
		val = textForm(val).val
	}
	num := reflect.ValueOf(val)
	if num.CanFloat() && !math.IsNaN(num.Float()) && !math.IsInf(num.Float(), 0) {
		return numberText(num)
	}
	if vs.IsNode(val) && !IsBytes(val) {
		text, _ := BodyText(val, true)
		return text
	}
	return vs.Stringify(val)
}

// SimpleItems is the simple style of a path or a header: the items of a list,
// or the names and values of a map in turn, less those that are nil.
func SimpleItems(val any) []any {
	val = Plain(val)
	if nil == val {
		return nil
	}
	if HasText(val) || IsBytes(val) || !vs.IsNode(val) {
		return []any{val}
	}
	items := []any{}
	for _, item := range vs.Items(val) {
		if nil == item[1] {
			continue
		}
		if vs.IsMap(val) {
			items = append(items, item[0])
		}
		items = append(items, item[1])
	}
	return items
}

// DirectArgs is a raw request's arguments as the pipeline reads them: its
// headers, query and params as maps, and its path and method as text. A query
// given as text joins the path. The error names an argument that is none of these.
func DirectArgs(fetchargs map[string]any) (map[string]any, error) {
	args := map[string]any{}
	maps.Copy(args, fetchargs)
	path := textOf(args["path"])
	args["method"] = textOf(args["method"])
	if text, ok := Plain(args["query"]).(string); ok {
		path = withQuery(path, text)
		args["query"] = nil
	}
	args["path"] = path
	for _, name := range []string{"headers", "query", "params"} {
		names := NameMap(args[name])
		if nil == names && nil != Plain(args[name]) {
			return nil, fmt.Errorf("raw request: %q takes names with their values, got %T", name, args[name])
		}
		args[name] = names
	}
	return args, nil
}

func textOf(val any) string {
	if val = SentForm(val); nil == val {
		return ""
	}
	return vs.Stringify(val)
}

func withQuery(path string, text string) string {
	if strings.HasPrefix(text, "?") || strings.HasPrefix(text, "&") {
		text = text[1:]
	}
	if "" == text {
		return path
	}
	route, _, _ := strings.Cut(path, "#")
	glue := "?"
	if strings.HasSuffix(route, "?") || strings.HasSuffix(route, "&") {
		glue = ""
	} else if strings.Contains(route, "?") {
		glue = "&"
	}
	return route + glue + text + path[len(route):]
}

// NoJSONForm is the first value of a body that JSON has no form for, and its
// place, which is empty where that is the body itself.
type NoJSONForm struct {
	Kind string
	At   []string
}

func (e *NoJSONForm) Error() string {
	where := ""
	if 0 < len(e.At) {
		where = " of \"" + strings.Join(e.At, ".") + "\""
	}
	return "request body: the value" + where + " has no JSON form (" + e.Kind + ")"
}

// BodyText is the text a body goes out as: its JSON, but for a text as it is
// where the body is not declared to be JSON.
func BodyText(body any, declared bool) (string, error) {
	walk := newWalk(nil)
	if raw, ok := body.(json.RawMessage); !ok || !json.Valid(raw) {
		body = walk.read(body).val
	}
	if text, ok := body.(string); ok && !declared {
		return text, nil
	}
	text, err := json.Marshal(body)
	if err != nil || walk.file {
		if kind, at := formless(body); "" != kind {
			return "", &NoJSONForm{kind, at}
		}
	}
	return string(text), err
}

// FormRefusal is the first value in a form's fields, or in its files, that JSON
// has no form for. What a form or a file does with a source, and a file with a
// stream, is its encoder's to say.
func FormRefusal(fields map[string]any, files bool) error {
	for _, name := range vs.KeysOf(fields) {
		items, listed := listItems(fields[name])
		if !listed {
			items = []any{fields[name]}
		}
		for i, item := range items {
			if _, source := AsAnySource(item); source || files && IsStream(item) {
				continue
			}
			if kind, at := formless(item); "" != kind {
				if listed {
					at = append([]string{strconv.Itoa(i)}, at...)
				}
				return &NoJSONForm{kind, append([]string{name}, at...)}
			}
		}
	}
	return nil
}

// Textless is the first value in an argument that has no text, its kind and
// its place; "" where each has one. An item goes out by its own text, what is
// deeper as JSON, or under a deepObject by its own as well.
func Textless(val any, deep bool) (string, []string) {
	inner := textlessItem
	if deep {
		inner = func(val any) (string, []string) { return Textless(val, true) }
	}
	switch v := Plain(val).(type) {
	case map[string]any:
		for _, name := range vs.KeysOf(v) {
			if kind, at := inner(v[name]); "" != kind {
				return kind, append([]string{name}, at...)
			}
		}
		return "", nil
	case []any:
		for i, item := range v {
			if kind, at := inner(item); "" != kind {
				return kind, append([]string{strconv.Itoa(i)}, at...)
			}
		}
		return "", nil
	default:
		return textlessItem(v)
	}
}

func textlessItem(val any) (string, []string) {
	if !HasText(val) {
		return formless(BodyForm(val))
	}
	if plainSame == textForm(val).kind {
		return fmt.Sprintf("%T", val), nil
	}
	return "", nil
}

// What of a body JSON has no form for, and its place; "" where it has one for
// all of it. A file is no part of a JSON body, though encoding/json writes one.
func formless(val any) (string, []string) {
	switch v := val.(type) {
	case circular:
		return v.String(), nil
	case map[string]any:
		for _, name := range vs.KeysOf(v) {
			if kind, at := formless(v[name]); "" != kind {
				return kind, append([]string{name}, at...)
			}
		}
		return "", nil
	case []any:
		for i, item := range v {
			if kind, at := formless(item); "" != kind {
				return kind, append([]string{strconv.Itoa(i)}, at...)
			}
		}
		return "", nil
	}
	if _, source := AsAnySource(val); source || IsStream(val) {
		return fmt.Sprintf("%T", val), nil
	}
	rv := reflect.ValueOf(val)
	if nil == val || !writesItself(val) && (scalar(rv.Kind()) || reflect.Slice == rv.Kind() && ownItems(rv.Type())) {
		return notFinite(rv)
	}
	if _, err := json.Marshal(val); err != nil {
		return fmt.Sprintf("%T", val), nil
	}
	return "", nil
}

func notFinite(rv reflect.Value) (string, []string) {
	switch rv.Kind() {
	case reflect.Float32, reflect.Float64:
		if num := rv.Float(); math.IsNaN(num) || math.IsInf(num, 0) {
			return fmt.Sprint(num), nil
		}
	case reflect.Slice:
		for i := 0; i < rv.Len(); i++ {
			if kind, at := notFinite(rv.Index(i)); "" != kind {
				return kind, append([]string{strconv.Itoa(i)}, at...)
			}
		}
	}
	return "", nil
}
