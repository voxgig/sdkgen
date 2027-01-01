package binarytest

import (
	"bytes"
	"context"
	"crypto/md5"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"hash"
	"io"
	"mime"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	vs "github.com/voxgig/struct"

	sdk "GOMODULE"
	"GOMODULE/core"
	"GOMODULE/test/testsupport"
)

// What the shared cases of an upload in parts cannot say: streams and files on a disk,
// requests on a socket, a call given up on, memory, and what a program runs by hand in
// test mode. Every upload of this SDK goes to a listener that is the API, and to one of
// another host that is the storage its links lead to.

const tapeSize, tapePart = 2600, 1000

// No run of these bytes comes twice, so a part says itself where it stands.
var tape = func() []byte {
	out := []byte{}
	for i := 0; len(out) < tapeSize; i++ {
		block := sha256.Sum256([]byte(fmt.Sprint("block ", i)))
		out = append(out, block[:]...)
	}
	return out[:tapeSize]
}()

var hashers = map[string]func() hash.Hash{
	"md5": md5.New, "sha1": sha1.New, "sha256": sha256.New, "sha512": sha512.New,
}

// A part that the API has: where it stands, what came, and what the completion is to list.
type tapePiece struct {
	offset, size int
	bytes        []byte
	entry        any
}

// An upload that the API has open, with the digest of all that came for it.
type openUpload struct {
	id     string
	record map[string]any
	pieces []tapePiece
	sum    hash.Hash
	gone   bool
}

// The last version of each part, in the order of the file.
func (u *openUpload) held() []tapePiece {
	last, out := map[int]tapePiece{}, []tapePiece{}
	for _, piece := range u.pieces {
		last[piece.offset] = piece
	}
	for _, piece := range last {
		out = append(out, piece)
	}
	slices.SortFunc(out, func(a, b tapePiece) int { return a.offset - b.offset })
	return out
}

// A request that the API or its storage had, by what it is for: "part" is the one that
// holds the bytes, and "ask" one for a link.
type askedFor struct {
	role, url string
	length    int64
}

// Where a link leads: the upload, what it was asked with, and the record that held it.
type farPlace struct {
	upload       *openUpload
	args, record map[string]any
}

// Answers the nth request of a kind in place of its usual answer, or leaves it to that.
type speaking func(role string, n int, w http.ResponseWriter, r *http.Request, usual http.HandlerFunc) bool

// One upload of the SDK, as the model states it, and the listeners that take it.
type uploadWorld struct {
	entity, api, far string
	kase, opening    map[string]any
	part             int

	mu      sync.Mutex
	size    int
	uploads []*openUpload
	places  map[string]*farPlace
	count   int
	asked   []askedFor
	took    []sentFile
	// The name and the type of each file in a form, and the faults of the case.
	named, wrong []string
	says         speaking
	// What each part's record has beside its own, and an upload's in the answer to a kind.
	more, tells map[string]any
}

// Runs a case against listeners of its own, with the upload's facts as the case states them.
func onUploadWorld(t *testing.T, entity string, one uploadTest) {
	t.Helper()
	size, part := tapeSize, tapePart
	if 0 < one.size {
		size = one.size
	}
	if 0 < one.part {
		part = one.part
	}
	kase := merged(map[string]any{"file": map[string]any{"size": size, "part": part}}, one.more)
	onUpload(entity, kase, func() {
		s := &uploadWorld{entity: entity, kase: kase, opening: openingOf(entity, kase), part: part, size: size,
			places: map[string]*farPlace{}}
		api, far := httptest.NewServer(s.guarded(s.answerAPI)), httptest.NewServer(s.guarded(s.answerFar))
		defer func() {
			for _, server := range []*httptest.Server{api, far} {
				server.CloseClientConnections()
				server.Close()
			}
		}()
		s.api, s.far = api.URL, strings.Replace(far.URL, "127.0.0.1", "localhost", 1)
		one.run(t, s)
		s.mu.Lock()
		defer s.mu.Unlock()
		for _, what := range s.wrong {
			t.Error(what)
		}
	})
}

func (s *uploadWorld) fault(format string, args ...any) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.wrong = append(s.wrong, fmt.Sprintf(format, args...))
}

// A fault of a listener's own is the case's, which a cut connection is not.
func (s *uploadWorld) guarded(serve http.HandlerFunc) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if fault := recover(); nil != fault {
				if http.ErrAbortHandler != fault {
					s.fault("the listener failed: %v", fault)
				}
				panic(http.ErrAbortHandler)
			}
		}()
		serve(w, r)
	})
}

func (s *uploadWorld) kind() map[string]any {
	kind, _ := uploadKind(s.entity)
	return kind
}

func (s *uploadWorld) completes() bool {
	return nil != factsOf(s.entity)["complete"]
}

// A client with its credential, but where a signer would refuse the parts: a form has no
// hash of its bytes, nor has a body that is read as it goes.
func (s *uploadWorld) client(t *testing.T, binary, features, more map[string]any) *sdk.ProjectNameSDK {
	t.Helper()
	unsigned := signsBody && ("form" == s.kind()["bytes"] || nil != more["limit"])
	if !unsigned && nil != testsupport.AtHome(core.ToMapAny(binaryConfig["options"]))["auth"] {
		own := testsupport.Credential(ownUser, ownPass)
		testsupport.Place(own, "auth.active", true)
		more = merged(own, more)
	}
	return ownClient(t, s.api, binary, features, more)
}

func (s *uploadWorld) fresh(client *sdk.ProjectNameSDK) *session {
	return sessionOf(entityOf(client, uploadAccessors[s.entity]))
}

// An entity whose upload is open, with the requests before it forgotten.
func (s *uploadWorld) opened(t *testing.T, client *sdk.ProjectNameSDK, more map[string]any) *session {
	t.Helper()
	up := s.fresh(client)
	if _, err := up.ent.Create(merged(s.opening, more), nil); nil != err {
		t.Fatal(err)
	}
	s.clear()
	return up
}

// Another entity that loads the last upload, by what the endpoint takes.
func (s *uploadWorld) loaded(t *testing.T, client *sdk.ProjectNameSDK) *session {
	t.Helper()
	up, match := s.fresh(client), map[string]any{}
	for _, name := range argNamesOf(s.entity, uploadOp(s.entity, "load")) {
		if nil != s.opening[name] {
			match[name] = s.opening[name]
		}
	}
	name, _ := keyOf(s.entity)
	match[name] = s.last().id
	if _, err := up.ent.Load(match, nil); nil != err {
		t.Fatal(err)
	}
	s.clear()
	return up
}

func (s *uploadWorld) clear() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.asked, s.took, s.named, s.says = nil, nil, nil, nil
}

func (s *uploadWorld) saying(says speaking) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.says = says
}

// Refuses these requests of a kind, once what they bring is read.
func (s *uploadWorld) refusing(status int, role string, nths ...int) {
	s.saying(func(at string, n int, w http.ResponseWriter, r *http.Request, _ http.HandlerFunc) bool {
		if role != at || !slices.Contains(nths, n) {
			return false
		}
		io.Copy(io.Discard, r.Body)
		w.WriteHeader(status)
		return true
	})
}

func (s *uploadWorld) resized(size int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.size = size
}

func (s *uploadWorld) last() *openUpload {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.uploads[len(s.uploads)-1]
}

// The requests so far, but for those that ask for a link.
func (s *uploadWorld) roles() []string {
	out := []string{}
	for _, one := range s.requests() {
		if "ask" != one.role {
			out = append(out, one.role)
		}
	}
	return out
}

func (s *uploadWorld) requests() []askedFor {
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Clone(s.asked)
}

// The requests of so many parts of an upload, and of its completion.
func (s *uploadWorld) flow(parts int) []string {
	out := []string{}
	for i := 0; i < parts; i++ {
		out = append(out, "part")
	}
	if s.completes() {
		out = append(out, "complete")
	}
	return out
}

func (s *uploadWorld) pieces() []tapePiece {
	upload := s.last()
	s.mu.Lock()
	defer s.mu.Unlock()
	return upload.held()
}

func (s *uploadWorld) sizes() []int {
	out := []int{}
	for _, piece := range s.pieces() {
		out = append(out, piece.size)
	}
	return out
}

func joined(pieces []tapePiece) []byte {
	out := []byte{}
	for _, piece := range pieces {
		out = append(out, piece.bytes...)
	}
	return out
}

// Has the API lose a part of the last upload by the time that it is to complete it.
func (s *uploadWorld) lose(index int) {
	upload := s.last()
	s.mu.Lock()
	defer s.mu.Unlock()
	upload.pieces = slices.DeleteFunc(upload.pieces, func(piece tapePiece) bool { return index*s.part == piece.offset })
}

// Sends a file whose requests are to be these, after which the API has it whole.
func (s *uploadWorld) sends(t *testing.T, what string, up *session, source any, ctrl map[string]any, want []string) any {
	t.Helper()
	got, err := up.send(source, nil, ctrl)
	if nil != err {
		t.Fatalf("%s: %v", what, err)
	}
	if roles := s.roles(); !slices.Equal(want, roles) {
		t.Errorf("%s: the requests are %v, not %v", what, roles, want)
	}
	if !bytes.Equal(tape[:s.size], joined(s.pieces())) {
		t.Errorf("%s: the API has another file, in parts of %v", what, s.sizes())
	}
	return got
}

// Holds a refusal to its code, to what it names, and to the requests before it.
func (s *uploadWorld) refuses(t *testing.T, err error, code string, naming string, want ...string) error {
	t.Helper()
	refused(t, err, code)
	if !strings.Contains(err.Error(), naming) {
		t.Errorf("it does not say %s: %v", naming, err)
	}
	if roles := s.roles(); !slices.Equal(want, roles) && 0 < len(want)+len(roles) {
		t.Errorf("the requests are %v, not %v", roles, want)
	}
	return err
}

// What a request has in a form or as JSON, by name.
func (s *uploadWorld) members(r *http.Request) map[string]any {
	out := map[string]any{}
	media, with, _ := mime.ParseMediaType(r.Header.Get("Content-Type"))
	switch media {
	case "application/json":
		body, _ := io.ReadAll(r.Body)
		json.Unmarshal(body, &out)
	case "multipart/form-data":
		form := multipart.NewReader(r.Body, with["boundary"])
		for part, err := form.NextPart(); nil == err; part, err = form.NextPart() {
			body, _ := io.ReadAll(part)
			if name := part.FileName(); "" != name {
				s.mu.Lock()
				s.named = append(s.named, name+" "+part.Header.Get("Content-Type"))
				s.mu.Unlock()
			}
			out[part.FormName()] = string(body)
		}
	}
	return out
}

// What a request gives an endpoint, by the model's names, or nil where it is another's.
func givenTo(point map[string]any, r *http.Request, sent map[string]any) map[string]any {
	parts, at := texts(point["parts"]), strings.Split(strings.TrimPrefix(r.URL.EscapedPath(), "/"), "/")
	if r.Method != point["method"] || len(parts) != len(at) {
		return nil
	}
	out := merged(sent)
	for i, part := range parts {
		if name := paramRe.FindStringSubmatch(part); nil != name {
			out[name[1]], _ = url.PathUnescape(at[i])
		} else if part != at[i] {
			return nil
		}
	}
	for _, arg := range declaredArgs(point, "query") {
		if name, wire := argNames(arg); r.URL.Query().Has(wire) {
			out[name] = r.URL.Query().Get(wire)
		}
	}
	for _, arg := range declaredArgs(point, "header") {
		if name, wire := argNames(arg); "" != r.Header.Get(wire) {
			out[name] = r.Header.Get(wire)
		}
	}
	return out
}

// The operation that a request is of: the one whose endpoint asks for the most of what it
// is given, and that of a part before the plain load that it can share one with.
func (s *uploadWorld) meant(r *http.Request) (role string, op, point, args map[string]any) {
	sent, most := s.members(r), -1
	for _, one := range append(slices.Clone(uploadRoles), "open", "load") {
		if slices.Contains(uploadRoles, one) && nil == factsOf(s.entity)[one] {
			continue
		}
		named := uploadOp(s.entity, one)
		for _, at := range uploadPoints(s.entity, named) {
			given, asks := givenTo(at, r, sent), texts(vsGet(at, "select", "exist"))
			if nil != given && most < len(asks) &&
				!slices.ContainsFunc(asks, func(name string) bool { return nil == given[name] }) {
				role, op, point, args, most = one, named, at, given, len(asks)
			}
		}
	}
	return role, op, point, args
}

// Counts a request, and answers it as the case says or else as usual.
func (s *uploadWorld) answer(role string, w http.ResponseWriter, r *http.Request, usual http.HandlerFunc) {
	s.mu.Lock()
	s.asked = append(s.asked, askedFor{role, r.URL.RequestURI(), r.ContentLength})
	n, says := 0, s.says
	for _, one := range s.asked {
		if role == one.role {
			n++
		}
	}
	s.mu.Unlock()
	if nil == says || !says(role, n, w, r, usual) {
		usual(w, r)
	}
}

func (s *uploadWorld) tell(w http.ResponseWriter, point map[string]any, record any, headers map[string]any) {
	said := recorded(point, record, headers)
	for name, value := range core.ToMapAny(said["headers"]) {
		w.Header().Set(name, fmt.Sprint(value))
	}
	fmt.Fprint(w, jsonText(vsGet(said, "body", "json")))
}

// The open upload that a request names, by a value that begins with its key.
func (s *uploadWorld) uploadIn(args map[string]any) *openUpload {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, upload := range s.uploads {
		for _, value := range args {
			if text := fmt.Sprint(value); !upload.gone && (text == upload.id || strings.HasPrefix(text, upload.id+"-")) {
				return upload
			}
		}
	}
	return nil
}

func (s *uploadWorld) answerAPI(w http.ResponseWriter, r *http.Request) {
	role, op, point, args := s.meant(r)
	if "" == role {
		s.fault("%s %s is no request of this upload's", r.Method, r.URL.Path)
		w.WriteHeader(404)
		return
	}
	asks := role
	if "part" == role && "link" == s.kind()["bytes"] {
		asks = "ask"
	}
	s.answer(asks, w, r, func(w http.ResponseWriter, r *http.Request) {
		if "open" == role {
			s.begin(w, point)
			return
		}
		upload := s.uploadIn(args)
		if nil == upload {
			sessionReply(w, 404, nil, map[string]any{"reason": "no such upload"})
			return
		}
		s.passedOn(role, op, args)
		switch role {
		case "part":
			s.take(w, r, point, args, upload)
		case "complete":
			s.complete(w, op, point, args, upload)
		case "held":
			s.tell(w, point, s.listed(upload), nil)
		case "load":
			// The record has what opened the upload, but not what the path says already.
			record := merged(s.opening)
			for _, part := range texts(point["parts"]) {
				delete(record, strings.Trim(part, "{}"))
			}
			s.tell(w, point, merged(record, upload.record, core.ToMapAny(s.tells[role])), nil)
		default:
			s.mu.Lock()
			upload.gone = true
			s.mu.Unlock()
			s.tell(w, point, upload.record, nil)
		}
	})
}

func (s *uploadWorld) begin(w http.ResponseWriter, point map[string]any) {
	s.mu.Lock()
	id := fmt.Sprint("up-", len(s.uploads)+1)
	record := (&partsCase{entity: s.entity}).recordOf(s.kase, id, nil)
	s.uploads = append(s.uploads, &openUpload{id: id, record: record, sum: sha256.New()})
	s.mu.Unlock()
	s.tell(w, point, merged(record, core.ToMapAny(s.tells["open"])), nil)
}

// An operation has what opened the upload, where it takes that.
func (s *uploadWorld) passedOn(role string, op, args map[string]any) {
	names := texts(op["args"])
	if nil == op["args"] {
		names = argNamesOf(s.entity, op)
	}
	for _, name := range names {
		if want := s.opening[name]; nil != want && written(want) != written(args[name]) {
			s.fault("the %s of a %s is %v, not %v", name, role, args[name], want)
		}
	}
}

// Holds what the model's braces stand for in an operation against what it was given.
func (s *uploadWorld) stated(role string, op, args, values map[string]any) {
	for name, text := range core.ToMapAny(op["fields"]) {
		if text := fmt.Sprint(text); strings.Contains(text, "{") {
			if want := written(valueOf(text, values, nil)); want != written(args[name]) {
				s.fault("the %s of a %s is %v, not %s", name, role, args[name], want)
			}
		}
	}
}

// The hashes that an operation and the completion's list name, as the braces have them.
func sumsOf(read io.Reader, into io.Writer, texts ...string) (map[string]any, int, error) {
	values, all, by := map[string]any{}, []io.Writer{into}, map[string]hash.Hash{}
	for _, found := range statedHash.FindAllStringSubmatch(strings.Join(texts, ","), -1) {
		if nil == by[found[1]] {
			by[found[1]] = hashers[found[1]]()
			all = append(all, by[found[1]])
		}
	}
	size, err := io.Copy(io.MultiWriter(all...), read)
	for name, sum := range by {
		values[name] = base64.StdEncoding.EncodeToString(sum.Sum(nil))
		values[name+":hex"] = hex.EncodeToString(sum.Sum(nil))
	}
	values["size"] = int(size)
	return values, int(size), err
}

// Takes a part, or answers the link that its bytes are to go to.
func (s *uploadWorld) take(w http.ResponseWriter, r *http.Request, point, args map[string]any, upload *openUpload) {
	s.mu.Lock()
	s.count++
	n := s.count
	s.mu.Unlock()
	facts, kind, record := factsOf(s.entity), s.kind(), merged(upload.record, s.more)
	if true == kind["complete"] || true == kind["apart"] {
		record = merged(map[string]any{"id": fmt.Sprint("part-", n)}, s.more)
	}
	for _, path := range textsOf(vsGet(facts, "complete", "item")) {
		if !strings.ContainsAny(path, "{:") && "id" != path {
			testsupport.Place(record, path, fmt.Sprint("value-", n))
		}
	}
	if "link" == kind["bytes"] {
		links, _ := point["links"].([]any)
		link := links[slices.IndexFunc(links, func(link any) bool {
			return "write" == vsGet(link, "dir") && vsGet(facts, "part", "bytes", "slot") == vsGet(link, "slot")
		})]
		at := fmt.Sprint("/parts/", n, "?sig=", signature(n))
		s.mu.Lock()
		s.places[at] = &farPlace{upload, args, merged(record)}
		s.mu.Unlock()
		s.tell(w, point, s.linked(record, link, s.far+at), nil)
		return
	}
	body := io.Reader(r.Body)
	if field, ok := vsGet(facts, "part", "bytes", "field").(string); ok {
		body = strings.NewReader(fmt.Sprint(args[field]))
	}
	if tags, err := s.keep(body, args, upload, record); nil == err {
		s.tell(w, point, record, tags)
	}
}

// A record with a link in it that is good for an hour.
func (s *uploadWorld) linked(record map[string]any, link any, to string) map[string]any {
	testsupport.Place(record, fmt.Sprint(vsGet(link, "url")), to)
	if path, ok := vsGet(link, "expires").(string); ok {
		testsupport.Place(record, path, time.Now().UTC().Add(time.Hour).Format(time.RFC3339))
	}
	return record
}

func (s *uploadWorld) answerFar(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	to := s.places[r.URL.RequestURI()]
	s.took = append(s.took, sentFile{arrival{r.Method, r.URL.RequestURI(), r.Header.Clone(), nil}, r.ContentLength})
	s.mu.Unlock()
	if nil == to {
		s.fault("no link leads to %s", r.URL.Path)
		w.WriteHeader(404)
		return
	}
	s.answer("part", w, r, func(w http.ResponseWriter, r *http.Request) {
		if tags, err := s.keep(r.Body, to.args, to.upload, to.record); nil == err {
			for name, tag := range tags {
				w.Header().Set(name, fmt.Sprint(tag))
			}
			w.WriteHeader(200)
		}
	})
}

// Holds what a request states of its bytes against them. Answers the headers that the
// completion is to list.
func (s *uploadWorld) keep(body io.Reader, args map[string]any, upload *openUpload, record map[string]any) (map[string]any, error) {
	part, complete := uploadOp(s.entity, "part"), core.ToMapAny(factsOf(s.entity)["complete"])
	var came bytes.Buffer
	into := io.Writer(upload.sum)
	s.mu.Lock()
	whole, offset := s.size, 0
	for _, piece := range upload.held() {
		offset += piece.size
	}
	s.mu.Unlock()
	if whole <= tapeSize {
		into = io.MultiWriter(upload.sum, &came)
	}
	values, size, err := sumsOf(body, into, append(textsOf(part["fields"]), textsOf(complete["item"])...)...)
	if nil != err {
		return nil, err
	}
	if whole <= tapeSize {
		offset = bytes.Index(tape, came.Bytes())
	}
	number := firstNumber(s.entity) + offset/s.part
	values["number"], values["offset"] = number, offset
	values["range"] = fmt.Sprintf("bytes %d-%d/%d", offset, offset+size-1, whole)
	s.stated("part", part, args, values)

	tags, entry := map[string]any{}, any(record)
	at := func(path string) any {
		if name, in := strings.CutPrefix(path, "header:"); in {
			tags[name] = fmt.Sprintf(`"tag-%d"`, number)
			return tags[name]
		}
		return valueOf(path, values, record)
	}
	if item := core.ToMapAny(complete["item"]); nil != item {
		listed := map[string]any{}
		for name, path := range item {
			listed[name] = at(fmt.Sprint(path))
		}
		entry = listed
	} else if path, ok := complete["item"].(string); ok {
		entry = at(path)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	upload.pieces = append(upload.pieces, tapePiece{offset, size, came.Bytes(), entry})
	return tags, nil
}

// The API lists its parts in records of its own, with their tags bare of quotes, and
// without what is null. It gives the number of each only where no completion lists them.
func (s *uploadWorld) listed(upload *openUpload) any {
	s.mu.Lock()
	defer s.mu.Unlock()
	records := []any{}
	for _, piece := range upload.held() {
		record := map[string]any{"no": firstNumber(s.entity) + piece.offset/s.part}
		if true == s.kind()["list"] {
			record = map[string]any{"tag": piece.entry}
			if entry, ok := piece.entry.(map[string]any); ok {
				record = merged(entry)
			}
		}
		for name, value := range record {
			if nil == value {
				delete(record, name)
			}
		}
		records = append(records, record)
	}
	var out any
	json.Unmarshal([]byte(strings.ReplaceAll(jsonText(records), `\"`, "")), &out)
	return out
}

func (s *uploadWorld) complete(w http.ResponseWriter, op, point, args map[string]any, upload *openUpload) {
	s.mu.Lock()
	size, entries, whole, pieces := 0, []any{}, s.size, upload.held()
	s.mu.Unlock()
	for _, piece := range pieces {
		size, entries = size+piece.size, append(entries, piece.entry)
	}
	list, lists := op["list"].(string)
	if size != whole || (lists && jsonText(args[list]) != jsonText(entries)) {
		sessionReply(w, 400, nil, map[string]any{"reason": "not every part is here"})
		return
	}
	if whole <= tapeSize {
		values, _, _ := sumsOf(bytes.NewReader(joined(pieces)), io.Discard, textsOf(op["fields"])...)
		s.stated("complete", op, args, values)
	}
	made := merged(upload.record)
	if entity, ok := op["entity"].(string); ok {
		_, field := keyOf(entity)
		made = map[string]any{field: "made-" + upload.id}
	}
	made["title"] = "finished"
	s.tell(w, point, made, nil)
}

// The answer to a request that was taken, which never comes, comes too late or breaks off.
func lostAnswer(_ http.ResponseWriter, r *http.Request, usual http.HandlerFunc) {
	usual(httptest.NewRecorder(), r)
	panic(http.ErrAbortHandler)
}

func lateAnswer(_ http.ResponseWriter, r *http.Request, usual http.HandlerFunc) {
	usual(httptest.NewRecorder(), r)
	<-r.Context().Done()
}

func cutAnswer(w http.ResponseWriter, r *http.Request, usual http.HandlerFunc) {
	made := httptest.NewRecorder()
	usual(made, r)
	for name, values := range made.Header() {
		w.Header()[name] = values
	}
	w.Header().Set("Content-Length", strconv.Itoa(made.Body.Len()+10))
	w.Write(made.Body.Bytes())
	w.(http.Flusher).Flush()
	panic(http.ErrAbortHandler)
}

// The entities beside its own that an upload's file goes to, or is completed into.
func (s *uploadWorld) beside() []string {
	out := []string{}
	for _, role := range []string{"complete", "slot"} {
		if name, ok := vsGet(factsOf(s.entity), role, "entity").(string); ok {
			out = append(out, name)
		}
	}
	return out
}

// What names the record of each that an upload is for.
func (s *uploadWorld) naming(id string) map[string]any {
	out := map[string]any{}
	for _, name := range s.beside() {
		out[name+"_id"] = id
	}
	return out
}

// A client in test mode, with records for a file to go to.
func (s *uploadWorld) offline(binary map[string]any, ids ...string) *sdk.ProjectNameSDK {
	held, features := map[string]any{}, map[string]any{"binary": merged(map[string]any{"active": true}, binary)}
	for _, name := range s.beside() {
		records := map[string]any{}
		for _, id := range ids {
			records[id] = map[string]any{}
		}
		held[name] = records
	}
	if featured("retry") {
		features["retry"] = map[string]any{"active": false}
	}
	return sdk.TestSDK(map[string]any{"entity": held}, atPath(map[string]any{"feature": features}))
}

func mockOf(client *sdk.ProjectNameSDK) any {
	return client.Features[slices.IndexFunc(client.Features, func(feature core.Feature) bool {
		return "test" == feature.GetName()
	})]
}

// What the mock has in the slots of each record.
func slotsOf(client *sdk.ProjectNameSDK) map[string]any {
	return mockOf(client).(interface{ Slots() map[string]any }).Slots()
}

// Holds the file in the slot that an upload is for, of the record beside where it names one.
func (s *uploadWorld) inSlot(t *testing.T, client *sdk.ProjectNameSDK, up *session, beside string, want []byte) {
	t.Helper()
	slot, _ := factsOf(s.entity)["slot"].(map[string]any)
	of, id := fmt.Sprint(vs.GetProp(slot, "entity", s.entity)), beside
	if of == s.entity {
		_, field := keyOf(s.entity)
		id = written(vsGet(up.ent.Data(), field))
	}
	sum := sha256.Sum256(want)
	tag, got := `"`+hex.EncodeToString(sum[:])[:32]+`"`, vsGet(slotsOf(client), of, id, fmt.Sprint(slot["action"]))
	if tag != vsGet(got, "etag") || len(want) != asInt(vsGet(got, "size")) {
		t.Errorf("the slot of %s has %v, not the file of %d bytes", id, got, len(want))
	}
}

// Runs what a case does as the nth request with a part's bytes comes, which fails with its
// error, and counts those requests.
func meeting(client *sdk.ProjectNameSDK, nth int, does func() error) *int {
	utility, count := client.GetRootCtx().Utility, 0
	inner := utility.Fetcher
	utility.Fetcher = func(ctx *core.Context, fullurl string, def map[string]any) (any, error) {
		if transfer, ok := def["transfer"].(*core.Transfer); ok && nil != def["body"] && "write" == transfer.Direction {
			if count++; nth == count {
				if err := does(); nil != err {
					return nil, err
				}
			}
		}
		return inner(ctx, fullurl, def)
	}
	return &count
}

// A field of what a pointer leads to, which nothing outside its package sets.
func fieldIn(of any, name string) reflect.Value {
	field := reflect.ValueOf(of).Elem().FieldByName(name)
	return reflect.NewAt(field.Type(), field.Addr().UnsafePointer()).Elem()
}

// Takes a plugin out of a client, as no option does. Answers what puts it back.
func without(client *sdk.ProjectNameSDK, name string) func() {
	plugins, key := fieldIn(client.BinarySeam(), "plugins"), reflect.ValueOf(name)
	held := plugins.MapIndex(key)
	plugins.SetMapIndex(key, reflect.Value{})
	return func() { plugins.SetMapIndex(key, held) }
}

func streamed(t *testing.T, client *sdk.ProjectNameSDK, from io.Reader, opts map[string]any) any {
	t.Helper()
	source, err := client.Binary.Stream(from, opts)
	if nil != err {
		t.Fatal(err)
	}
	return source
}

// A stream of bytes that says nothing of their number but what is stated.
func reeled(t *testing.T, client *sdk.ProjectNameSDK, data []byte) any {
	t.Helper()
	return streamed(t, client, io.MultiReader(bytes.NewReader(data)), map[string]any{"size": len(data)})
}

func buffering(size int) map[string]any {
	return map[string]any{"limit": map[string]any{"buffer": size}}
}

var (
	oneTry    = map[string]any{"session": map[string]any{"attempts": 1}}
	sizeIn    = map[string]any{"size": map[string]any{"part": tapePart, "total": "bytes"}}
	errLost   = errors.New("the connection was lost")
	tapeParts = []int{tapePart, tapePart, tapeSize - 2*tapePart}
)

// A case runs on each upload that has what it needs, which is a plugin, a feature or
// what `uploadKind` says of one. It states the length of its file, and that of its parts,
// where they are not the usual.
type uploadTest struct {
	name       string
	needs, of  []string
	size, part int
	more       map[string]any
	run        func(t *testing.T, s *uploadWorld)
}

var uploadTests = []uploadTest{
	{name: "each thing that holds a file goes as it is, in requests that state their length", run: func(t *testing.T, s *uploadWorld) {
		client := s.client(t, nil, nil, nil)
		for _, given := range fileSources(t, tape) {
			up := s.opened(t, client, nil)
			source, err := given.make(client)
			if nil != err {
				t.Fatal(err)
			}
			if -1 == given.length {
				_, err = up.send(source, nil, nil)
				s.refuses(t, err, "binary_source_refused", "size")
				continue
			}
			s.sends(t, given.name, up, source, nil, s.flow(3))
			if sizes := s.sizes(); !slices.Equal(tapeParts, sizes) {
				t.Errorf("%s: it goes in parts of %v", given.name, sizes)
			}
			for _, one := range s.requests() {
				if "part" == one.role && -1 == one.length {
					t.Errorf("%s: a part states no length", given.name)
				}
			}
			for _, req := range s.took {
				bare(t, req, fileHeaders...)
			}
		}
	}},

	// The size of the parts alone is the case's, so the one that the record states is its own.
	{name: "a stream of no size goes by the one that the upload's record states", needs: []string{"stream"}, more: sizeIn, run: func(t *testing.T, s *uploadWorld) {
		client := s.client(t, nil, nil, nil)
		up := s.opened(t, client, nil)
		up.ent.Data(merged(core.ToMapAny(up.ent.Data()), map[string]any{"bytes": tapeSize}))
		s.sends(t, "the stream", up, streamed(t, client, io.MultiReader(bytes.NewReader(tape)), nil), nil, s.flow(3))
	}},

	{name: "a file of 64 MB goes in the memory of its parts, and in less where that holds none", of: []string{"raw", "link"}, size: hugeSize, part: 4 << 20, run: func(t *testing.T, s *uploadWorld) {
		for name, source := range hugeSources(t, s.client(t, nil, nil, nil)) {
			buffers := []int{16 << 20}
			if source.Replayable() {
				buffers = append(buffers, 1<<20)
			}
			for _, buffer := range buffers {
				up, most := s.opened(t, s.client(t, nil, nil, buffering(buffer)), nil), uint64(24<<20)
				if buffer < s.part {
					most = 3 << 20
				}
				grew, err := heapGrowth(func() error {
					_, err := up.send(source, nil, nil)
					return err
				})
				if sum := hex.EncodeToString(s.last().sum.Sum(nil)); nil != err || hugeSum() != sum || !slices.Equal(s.flow(16), s.roles()) {
					t.Errorf("%s: %v, %s, in %v", name, err, sum, s.roles())
				}
				if most < grew {
					t.Errorf("%s with a buffer of %d: the heap grew by %d", name, buffer, grew)
				}
			}
		}
	}},

	{name: "a part that memory holds is read once, and a larger one each time it goes", run: func(t *testing.T, s *uploadWorld) {
		for _, buffer := range []int{tapePart, tapePart - 1} {
			client := s.client(t, nil, nil, buffering(buffer))
			source := &countedSource{BinarySourceBase: client.Binary.Bytes(tape, nil)}
			up := s.opened(t, client, nil)
			s.refusing(500, "part", 2)
			s.sends(t, "the file", up, source, nil, s.flow(4))
			given, open := source.seen()
			second := slices.DeleteFunc(given, func(at int64) bool { return tapePart != at })
			if (tapePart == buffer) != (len(second) < 2) || 0 != open {
				t.Errorf("with a buffer of %d, the second part is read %d time(s), and %d reader(s) are open", buffer, len(second), open)
			}
			if tapePart == buffer || !has["stream"] {
				continue
			}
			up = s.opened(t, client, nil)
			_, err := up.send(reeled(t, client, tape), nil, nil)
			s.refuses(t, err, "binary_source_refused", "buffer")
		}
	}},

	{name: "a stream goes where its whole alone is over limit.buffer, and where its one part is not", needs: []string{"stream"}, run: func(t *testing.T, s *uploadWorld) {
		for _, one := range [][2]int{{tapePart, tapeSize}, {tapePart - 1, 600}} {
			client := s.client(t, nil, nil, buffering(one[0]))
			up := s.opened(t, client, nil)
			s.resized(one[1])
			s.sends(t, "the stream", up, reeled(t, client, tape[:one[1]]), nil, s.flow(1+one[1]/tapePart))
		}
	}},

	{name: "each part in a form has the name of the file and its type", of: []string{"form"}, run: func(t *testing.T, s *uploadWorld) {
		path, typed := filepath.Join(tmpdir(t), "tape.wav"), map[string]any{"type": "audio/wav"}
		if err := os.WriteFile(path, tape, 0o600); nil != err {
			t.Fatal(err)
		}
		for _, buffer := range []int{tapePart, tapePart - 1} {
			client := s.client(t, nil, nil, buffering(buffer))
			files := []any{client.Binary.Bytes(tape, merged(typed, map[string]any{"name": "tape.wav"}))}
			if has["fs"] {
				file, err := client.Binary.Path(path, typed)
				if nil != err {
					t.Fatal(err)
				}
				files = append(files, file)
			}
			for _, file := range files {
				s.sends(t, "the file", s.opened(t, client, nil), file, nil, s.flow(3))
				if want := []string{"tape.wav audio/wav", "tape.wav audio/wav", "tape.wav audio/wav"}; !slices.Equal(want, s.named) {
					t.Errorf("the parts are of %v", s.named)
				}
			}
		}
	}},

	{name: "a part goes again, alone, where its answer is lost, late or cut, as does a completion", run: func(t *testing.T, s *uploadWorld) {
		type failing struct {
			role  string
			nth   int
			fails func(w http.ResponseWriter, r *http.Request, usual http.HandlerFunc)
		}
		turns := []failing{{"part", 2, lostAnswer}, {"part", 2, lateAnswer}}
		// What a storage says beside its headers is not read.
		if "link" != s.kind()["bytes"] {
			turns = append(turns, failing{"part", 2, cutAnswer})
		}
		if s.completes() {
			turns = append(turns, failing{"complete", 1, lostAnswer}, failing{"complete", 1, cutAnswer})
		}
		client := s.client(t, map[string]any{"connect": 500, "idle": 500}, nil, nil)
		for i, turn := range turns {
			turn := turn
			up, want := s.opened(t, client, nil), s.flow(4)
			if "complete" == turn.role {
				want = append(s.flow(3), "complete")
			}
			s.saying(func(role string, n int, w http.ResponseWriter, r *http.Request, usual http.HandlerFunc) bool {
				if turn.role == role && turn.nth == n {
					turn.fails(w, r, usual)
					return true
				}
				return false
			})
			s.sends(t, fmt.Sprint("turn ", i), up, tape, nil, want)
			if token := told(t, up.token); !slices.Equal(tapeParts, s.sizes()) || tapeSize != asInt(token["offset"]) || sha256Of(tape) != token["sha256"] {
				t.Errorf("turn %d: it goes in parts of %v, and its token is %v", i, s.sizes(), token)
			}
		}
	}},

	{name: "a stream is read once, and a part of it that failed goes again", needs: []string{"stream"}, run: func(t *testing.T, s *uploadWorld) {
		client := s.client(t, nil, nil, nil)
		up := s.opened(t, client, nil)
		s.refusing(503, "part", 2, 4)
		s.sends(t, "the stream", up, reeled(t, client, tape), nil, s.flow(5))
		if token := told(t, up.token); sha256Of(tape) != token["sha256"] {
			t.Errorf("its token is %v", token)
		}
	}},

	{name: "of a stream, the last part alone goes again once the API has lost it", needs: []string{"stream", "held"}, run: func(t *testing.T, s *uploadWorld) {
		client := s.client(t, nil, nil, nil)
		losing := func(index int, nth int) {
			s.saying(func(role string, n int, w http.ResponseWriter, _ *http.Request, _ http.HandlerFunc) bool {
				if "complete" != role || nth < n {
					return false
				}
				if nth == n {
					s.lose(index)
					return false
				}
				w.WriteHeader(500)
				return true
			})
		}
		// Also after a completion that failed for now.
		for _, want := range [][]string{append(s.flow(3), "held", "part", "complete"), append(s.flow(3), "complete", "held", "part", "complete")} {
			up := s.opened(t, client, nil)
			losing(2, len(want)-len(s.flow(3))-2)
			s.sends(t, "the stream", up, reeled(t, client, tape), nil, want)
		}
		up := s.opened(t, client, nil)
		losing(1, 1)
		_, err := up.send(reeled(t, client, tape), nil, nil)
		s.refuses(t, err, "binary_parts_incomplete", "stream", append(s.flow(3), "held")...)
		if cause := errors.Unwrap(err); 400 != statusOfErr(err) || "request_status" != code(cause) || 400 != statusOfErr(cause) {
			t.Errorf("status %d, by %v", statusOfErr(err), cause)
		}
	}},

	{name: "a stream whose parts are all there is asked for its size alone, also where the completion failed", needs: []string{"stream", "complete"}, run: func(t *testing.T, s *uploadWorld) {
		up := s.opened(t, s.client(t, oneTry, nil, nil), nil)
		s.refusing(500, "complete", 1)
		_, err := up.send(tape, nil, nil)
		if s.refuses(t, err, "request_status", "500", s.flow(3)...); sha256Of(tape) != told(t, up.token)["sha256"] {
			t.Errorf("its token is %v", told(t, up.token))
		}
		client := s.client(t, nil, nil, nil)
		next, err := s.fresh(client).resume(throughJSON(t, told(t, up.token)))
		if nil != err {
			t.Fatal(err)
		}
		s.clear()
		s.refusing(500, "complete", 1)
		stream := reeled(t, client, tape)
		// A hash of the whole file takes the bytes as well.
		if !statedHash.MatchString(strings.Join(textsOf(vsGet(factsOf(s.entity), "complete", "fields")), "")) {
			stream = streamed(t, client, brokenReader{}, map[string]any{"size": tapeSize})
		}
		s.sends(t, "the stream", next, stream, nil, []string{"complete", "complete"})
	}},

	{name: "a part that the API's list gives without what is null is not missing", needs: []string{"held", "list"}, run: func(t *testing.T, s *uploadWorld) {
		s.more = map[string]any{"kind": "part", "until": nil}
		up := s.opened(t, s.client(t, nil, nil, nil), nil)
		s.saying(func(role string, n int, _ http.ResponseWriter, _ *http.Request, _ http.HandlerFunc) bool {
			if "complete" == role && 1 == n {
				s.lose(1)
			}
			return false
		})
		s.sends(t, "the file", up, tape, nil, append(s.flow(3), "held", "part", "complete"))
	}},

	{name: "a stream is let go at each end of its upload, and where that is complete before", needs: []string{"stream"}, run: func(t *testing.T, s *uploadWorld) {
		client := s.client(t, nil, nil, nil)
		sent := func(up *session) (error, bool) {
			from := &closingBody{Reader: io.MultiReader(bytes.NewReader(tape))}
			_, err := up.send(streamed(t, client, from, map[string]any{"size": tapeSize}), nil, nil)
			settle(from.wasClosed)
			return err, from.wasClosed()
		}
		up := s.opened(t, client, nil)
		for i, want := range [][]string{s.flow(3), s.flow(3)} {
			if err, closed := sent(up); nil != err || !closed || !slices.Equal(want, s.roles()) {
				t.Errorf("send %d: %v, closed is %v, after %v", i, err, closed, s.roles())
			}
		}
		up = s.opened(t, client, nil)
		s.refusing(422, "part", 1, 2)
		if err, closed := sent(up); 422 != statusOfErr(err) || !closed {
			t.Errorf("a part is refused: %v, closed is %v", err, closed)
		}
	}},

	{name: "a source that breaks ends the upload by what broke it, and another goes on from there", needs: []string{"stream"}, run: func(t *testing.T, s *uploadWorld) {
		client := s.client(t, nil, nil, nil)
		up := s.opened(t, client, nil)
		broken := io.MultiReader(bytes.NewReader(tape[:1400]), brokenReader{})
		_, err := up.send(streamed(t, client, broken, map[string]any{"size": tapeSize}), nil, nil)
		s.refuses(t, err, "binary_source_refused", "", "part")
		if cause := errors.Unwrap(err); nil == cause || !strings.Contains(cause.Error(), "the source broke") {
			t.Errorf("it is refused by %v", cause)
		}
		token := throughJSON(t, told(t, up.token))
		next, err := s.fresh(client).resume(token)
		if nil != err || tapePart != asInt(token["offset"]) {
			t.Fatalf("%v, the token is %v", err, token)
		}
		s.clear()
		s.sends(t, "another stream", next, reeled(t, client, tape), nil, s.flow(2))

		up = s.opened(t, client, nil)
		short := streamed(t, client, io.MultiReader(bytes.NewReader(tape[:1500])), map[string]any{"size": tapeSize})
		_, err = up.send(short, nil, nil)
		s.refuses(t, err, "binary_source_refused", "", "part")
	}},

	{name: "progress names the part under way and counts whole parts, and a token fits it", run: func(t *testing.T, s *uploadWorld) {
		up, seen, first := s.opened(t, s.client(t, nil, nil, nil), nil), [][]any{}, firstNumber(s.entity)
		s.refusing(500, "part", 2)
		s.sends(t, "the file", up, tape, map[string]any{"progress": func(p map[string]any) {
			token := told(t, up.token)
			parts, _ := token["parts"].([]any)
			seen = append(seen, []any{p["part"], p["attempt"], p["count"], p["total"], token["offset"], len(parts)})
		}}, s.flow(4))
		want := [][]any{}
		for _, one := range [][2]int{{0, 1}, {1, 1}, {1, 2}, {2, 2}} {
			listed := 0
			if true == s.kind()["list"] {
				listed = one[0]
			}
			want = append(want, []any{first + one[0], one[1], one[0] * tapePart, tapeSize, one[0] * tapePart, listed})
		}
		last := slices.Clone(seen[len(seen)-1])
		named := slices.DeleteFunc(seen, func(one []any) bool { return nil == one[0] })
		if jsonText(named) != jsonText(want) {
			t.Errorf("the parts are reported as %s, not %s", jsonText(named), jsonText(want))
		}
		if nil != last[0] || jsonText(last[2:5]) != jsonText([]any{tapeSize, tapeSize, tapeSize}) {
			t.Errorf("the last report is %s", jsonText(last))
		}
	}},

	{name: "a token changes with no upload, and an upload with no token", run: func(t *testing.T, s *uploadWorld) {
		client := s.client(t, oneTry, nil, nil)
		up := s.opened(t, client, nil)
		s.refusing(500, "part", 3)
		if _, err := up.send(tape, nil, nil); 500 != statusOfErr(err) {
			t.Fatal(err)
		}
		token := told(t, up.token)
		text, given := jsonText(token), throughJSON(t, token)
		other, err := s.fresh(client).resume(given)
		if nil != err {
			t.Fatal(err)
		}
		for _, one := range []map[string]any{given, told(t, up.token), told(t, other.token)} {
			parts, _ := one["parts"].([]any)
			for i, entry := range parts {
				clear(core.ToMapAny(entry))
				parts[i] = nil
			}
			clear(one["match"].(map[string]any))
		}
		for _, one := range []*session{up, other} {
			if now := jsonText(told(t, one.token)); text != now {
				t.Errorf("the token is %s, not %s", now, text)
			}
		}
		for _, one := range []*session{other, up} {
			s.clear()
			if s.sends(t, "the rest", one, tape, nil, s.flow(1)); text != jsonText(token) {
				t.Errorf("the token has become %s", jsonText(token))
			}
		}
	}},

	{name: "what a hook does to the answer of a part that went changes nothing that the completion lists", needs: []string{"complete"}, run: func(t *testing.T, s *uploadWorld) {
		answers := []map[string]any{}
		client := hooked(s.client(t, nil, nil, nil), func(stage string, ctx *sdk.Context) {
			if "PrePoint" == stage {
				for _, one := range answers {
					clear(one)
				}
				answers = nil
			} else if "PreDone" == stage && nil != ctx.Result {
				answers = append(answers, core.ToMapAny(ctx.Result.Resdata))
			}
		})
		up := s.opened(t, client, nil)
		answers = nil
		s.sends(t, "the file", up, tape, nil, s.flow(3))
	}},

	{name: "explain has the last request of an upload and what ended one, and its control can serve again", run: func(t *testing.T, s *uploadWorld) {
		explain := map[string]any{}
		control := map[string]any{"explain": explain}
		s.sends(t, "the file", s.opened(t, s.client(t, nil, nil, nil), nil), tape, control, s.flow(3))
		asked := s.requests()
		if url, _ := vsGet(explain, "fetchdef", "url").(string); 1 != len(control) || !strings.HasSuffix(url, asked[len(asked)-1].url) {
			t.Errorf("the control has %v, and explains %s", vs.KeysOf(control), url)
		}
		up := s.opened(t, s.client(t, nil, nil, nil), nil)
		s.refusing(403, "part", 1, 2)
		if _, err := up.send(tape, nil, control); nil == err || err.Error() != vsGet(explain, "err", "message") {
			t.Errorf("%v is explained as %v", err, explain["err"])
		}
		if got, err := up.ent.Create(s.opening, control); nil != err || got != up.ent {
			t.Errorf("the control serves a create: %v %v", got, err)
		}
	}},

	{name: "a token names its upload, also where no operation takes the key", run: func(t *testing.T, s *uploadWorld) {
		facts := factsOf(s.entity)
		part := merged(core.ToMapAny(facts["part"]))
		delete(part, "args")
		delete(part, "fields")
		facts["part"] = part
		for _, name := range []string{"complete", "abort", "held", "loads"} {
			delete(facts, name)
		}
		client := s.client(t, nil, nil, nil)
		token, id := told(t, s.opened(t, client, nil).token), s.last().id
		next, err := s.fresh(client).resume(token)
		if nil != err {
			t.Fatal(err)
		}
		name, _ := keyOf(s.entity)
		if id != vsGet(token, "match", name) || id != vsGet(next.ent.Match(), name) {
			t.Errorf("the token is of %v, and the entity of %v", token["match"], next.ent.Match())
		}
	}},

	{name: "a call that fails leaves the upload as it was", run: func(t *testing.T, s *uploadWorld) {
		up := s.opened(t, s.client(t, nil, nil, nil), nil)
		s.refusing(422, "part", 2, 3)
		if _, err := up.send(tape, nil, nil); 422 != statusOfErr(err) {
			t.Fatalf("a part is refused: %v", err)
		}
		token := told(t, up.token)
		s.clear()
		s.refusing(422, "open", 1)
		_, err := up.ent.Create(merged(s.opening), nil)
		s.refuses(t, err, "request_status", "422", "open")
		if now := told(t, up.token); tapePart != asInt(token["offset"]) || jsonText(token) != jsonText(now) {
			t.Errorf("the token was %v, and is %v", token, now)
		}
		s.clear()
		s.sends(t, "the file", up, tape, nil, s.flow(2))
	}},

	{name: "an upload that another entity loads goes on with what the path of that load has", needs: []string{"loads"}, run: func(t *testing.T, s *uploadWorld) {
		client, none := s.client(t, nil, nil, nil), map[string]any{}
		s.opened(t, client, nil)
		// The record says nothing of what it was loaded by.
		for _, name := range argNamesOf(s.entity, uploadOp(s.entity, "load")) {
			if nil != s.opening[name] {
				none[name] = nil
			}
		}
		s.tells = map[string]any{"load": none}
		up := s.loaded(t, client)
		match := jsonText(up.ent.Match())
		if next, err := s.fresh(client).resume(told(t, up.token)); nil != err {
			t.Error(err)
		} else if now := jsonText(next.ent.Match()); match != now {
			t.Errorf("the match of the entity is %s, and that of its token %s", match, now)
		}
		s.sends(t, "the file", up, tape, nil, s.flow(3))
		if now := jsonText(up.ent.Match()); match != now {
			t.Errorf("the match of the entity was %s, and is %s", match, now)
		}
	}},

	{name: "a size that the upload's record alone states is loaded once, before a part goes", needs: []string{"stream", "loads"}, more: sizeIn, run: func(t *testing.T, s *uploadWorld) {
		s.tells = map[string]any{"load": map[string]any{"bytes": tapeSize}}
		client := s.client(t, nil, nil, nil)
		up := s.opened(t, client, nil)
		s.refusing(500, "part", 1)
		stream := streamed(t, client, io.MultiReader(bytes.NewReader(tape)), nil)
		s.sends(t, "the stream", up, stream, nil, append([]string{"load"}, s.flow(4)...))
	}},

	{name: "a link is asked for with each part, whatever the upload's own record holds", needs: []string{"reads", "loads"}, of: []string{"link"}, run: func(t *testing.T, s *uploadWorld) {
		part, own := uploadOp(s.entity, "part"), uploadPoints(s.entity, uploadOp(s.entity, "load"))[0]
		defer func(kept any) { own["links"] = kept }(own["links"])
		links, _ := uploadPoints(s.entity, part)[0]["links"].([]any)
		own["links"] = links
		s.tells = map[string]any{"open": s.linked(map[string]any{}, links[0], s.far+"/parts/none")}
		args := map[string]any{}
		for name := range core.ToMapAny(part["fields"]) {
			args[name] = map[string]any{"load": false}
		}
		key, _ := keyOf(s.entity)
		taken, _ := part["args"].([]any)
		onUpload(s.entity, map[string]any{"args": args, "file": map[string]any{"part": tapePart}, "session": map[string]any{
			"part": map[string]any{"entity": nil, "accessor": nil, "args": append(slices.Clone(taken), key)},
			// The completion then lists each answer whole, but for its link.
			"complete": map[string]any{"item": nil}}}, func() {
			s.sends(t, "the file", s.opened(t, s.client(t, nil, nil, nil), nil), tape, nil, s.flow(3))
			if 3 != len(s.took) {
				t.Errorf("%d part(s) went to a link", len(s.took))
			}
		})
	}},

	{name: "a call given up on ends at once, and leaves a token to go on by", run: func(t *testing.T, s *uploadWorld) {
		type turn struct {
			role                string
			nth, status, offset int
		}
		turns := []turn{{"part", 2, 0, tapePart}, {"part", 2, 503, tapePart}}
		if s.completes() {
			turns = append(turns, turn{"complete", 1, 503, tapeSize}, turn{"complete", 1, 202, tapeSize})
		}
		client := s.client(t, nil, nil, nil)
		given := func(up *session, gctx context.Context) (err error) {
			inTime(t, func() error {
				_, err = up.sendIn(gctx, tape, nil, nil)
				return nil
			})
			return err
		}
		for _, one := range turns {
			one := one
			gctx, cancel := context.WithCancel(bg())
			defer cancel()
			up := s.opened(t, client, nil)
			s.saying(func(role string, n int, w http.ResponseWriter, r *http.Request, _ http.HandlerFunc) bool {
				if one.role != role || one.nth != n {
					return false
				}
				io.Copy(io.Discard, r.Body)
				if 0 == one.status {
					cancel()
					<-r.Context().Done()
					return true
				}
				w.Header().Set("Retry-After", "20")
				w.WriteHeader(one.status)
				time.AfterFunc(50*time.Millisecond, cancel)
				return true
			})
			refused(t, given(up, gctx), "request_aborted")
			if token := told(t, up.token); one.offset != asInt(token["offset"]) || sha256Of(tape[:one.offset]) != token["sha256"] {
				t.Errorf("%v leaves the token %v", one, token)
			}
			left := 2
			if tapeSize == one.offset {
				left = 0
			}
			s.clear()
			s.sends(t, fmt.Sprint("after ", one), up, tape, nil, s.flow(left))
		}
		gctx, cancel := context.WithCancel(bg())
		cancel()
		s.refuses(t, given(s.opened(t, client, nil), gctx), "request_aborted", "")
	}},

	{name: "the retry feature sends a part again by itself, which the upload does not count", needs: []string{"retry"}, run: func(t *testing.T, s *uploadWorld) {
		client := s.client(t, oneTry, map[string]any{"retry": map[string]any{"active": true,
			"delay": map[string]any{"min": 1, "max": 2}}}, nil)
		for _, given := range fileSources(t, tape) {
			if -1 == given.length {
				continue
			}
			source, err := given.make(client)
			if nil != err {
				t.Fatal(err)
			}
			up := s.opened(t, client, nil)
			s.refusing(503, "part", 2)
			s.sends(t, given.name, up, source, nil, s.flow(4))
		}
	}},

	{name: "what an upload leaves on its client and its calls does not grow with its parts", part: 100, run: func(t *testing.T, s *uploadWorld) {
		left := func(count int) []string {
			outs := [][]string{}
			client := hooked(s.client(t, nil, nil, nil), func(stage string, ctx *sdk.Context) {
				if "PreDone" == stage {
					outs = append(outs, sizesOf(reflect.ValueOf(ctx.Out), "out", map[uintptr]bool{}))
				}
			})
			up := s.opened(t, client, nil)
			outs = nil
			s.resized(count * 100)
			s.sends(t, "the file", up, tape[:count*100], nil, s.flow(count))
			return append(outs[count-1], sizesOf(reflect.ValueOf(client), "client", map[uintptr]bool{})...)
		}
		few, many := left(3), left(12)
		for i, one := range many {
			if len(few) <= i || one != few[i] {
				t.Fatalf("with more parts there is more of it: %s, not %v", one, few[min(i, len(few)-1)])
			}
		}
	}},

	{name: "a plugin that an upload needs is named before any request, and no other is needed", run: func(t *testing.T, s *uploadWorld) {
		_, needed := uploadKind(s.entity)
		token := told(t, s.opened(t, s.client(t, nil, nil, nil), nil).token)
		for _, name := range []string{"session-parts", "digest", "indirect"} {
			client := s.client(t, nil, nil, nil)
			up := s.opened(t, client, nil)
			without(client, name)
			if !slices.Contains(needed, name) {
				s.sends(t, "without "+name, up, tape, nil, s.flow(3))
				continue
			}
			_, err := up.send(tape, nil, nil)
			s.refuses(t, err, "binary_feature_inactive", name)
			if "session-parts" == name {
				_, err = up.token()
				s.refuses(t, err, "binary_feature_inactive", name)
				_, err = s.fresh(client).resume(token)
				s.refuses(t, err, "binary_feature_inactive", name)
			}
		}
	}},

	{name: "a hash that the completion alone states needs its plugin before anything is loaded", needs: []string{"digest", "complete", "loads"}, more: map[string]any{
		"session": map[string]any{"complete": map[string]any{"fields": map[string]any{"x-sum": "{sha256}"}}},
		"size":    map[string]any{"part": "limits.part"}}, run: func(t *testing.T, s *uploadWorld) {
		client := s.client(t, nil, nil, nil)
		up := s.opened(t, client, nil)
		record := merged(core.ToMapAny(up.ent.Data()))
		delete(record, "limits")
		up.ent.Data(record)
		restore := without(client, "digest")
		_, err := up.send(tape, nil, nil)
		s.refuses(t, err, "binary_feature_inactive", "digest")
		restore()
		s.sends(t, "the file", up, tape, nil, append([]string{"load"}, s.flow(3)...))
	}},

	{name: "uploads of one client at once do not mix", run: func(t *testing.T, s *uploadWorld) {
		client, ups, errs := s.client(t, nil, nil, nil), make([]*session, 6), make([]error, 6)
		for i := range ups {
			ups[i] = s.opened(t, client, nil)
		}
		var sends sync.WaitGroup
		for i := range ups {
			sends.Add(1)
			go func(i int) {
				defer sends.Done()
				_, errs[i] = ups[i].send(tape, nil, nil)
			}(i)
		}
		sends.Wait()
		if err := errors.Join(errs...); nil != err {
			t.Fatal(err)
		}
		for i, upload := range s.uploads {
			if !bytes.Equal(tape, joined(upload.held())) || tapeSize != asInt(told(t, ups[i].token)["offset"]) {
				t.Errorf("upload %d has another file, and the token %v", i, told(t, ups[i].token))
			}
		}
	}},

	{name: "in test mode a stream goes in parts to the slot that its upload is for, beside another", needs: []string{"stream"}, run: func(t *testing.T, s *uploadWorld) {
		client, ids, errs := s.offline(nil, "p1", "p2"), []string{"p1", "p2"}, make([]error, 2)
		other := slices.Clone(tape)
		slices.Reverse(other)
		files, ups := [][]byte{tape, other}, []*session{}
		for _, id := range ids {
			ups = append(ups, s.opened(t, client, s.naming(id)))
		}
		var sends sync.WaitGroup
		for i := range ups {
			sends.Add(1)
			go func(up *session, source any, err *error) {
				defer sends.Done()
				_, *err = up.send(source, nil, nil)
			}(ups[i], reeled(t, client, files[i]), &errs[i])
		}
		sends.Wait()
		if err := errors.Join(errs...); nil != err {
			t.Fatal(err)
		}
		for i, up := range ups {
			s.inSlot(t, client, up, ids[i], files[i])
		}
	}},

	{name: "in test mode a call of the same operations by hand is answered as any, and changes no upload", run: func(t *testing.T, s *uploadWorld) {
		client := s.offline(nil, "p1")
		up := s.opened(t, client, s.naming("p1"))
		for _, role := range []string{"part", "complete"} {
			op := core.ToMapAny(factsOf(s.entity)[role])
			if "create" != op["op"] {
				continue
			}
			ent, held := s.fresh(client).ent, core.ToMapAny(up.ent.Data())
			given := params(uploadPoints(s.entity, op)[0])
			if name, ok := op["entity"].(string); ok {
				ent = entityOf(client, uploadAccessors[name])
			} else {
				given = merged(given, held)
			}
			for name, path := range core.ToMapAny(op["fields"]) {
				if path := fmt.Sprint(path); !strings.Contains(path, "{") {
					given[name] = vsGet(held, strings.Split(path, ".")...)
				}
			}
			if list, ok := op["list"].(string); ok {
				given[list] = []any{}
			}
			if nil != op["action"] {
				given["$action"] = op["action"]
			}
			if got, err := ent.Create(given, nil); nil != err || got != ent {
				t.Errorf("the %s by hand: %v %v", role, got, err)
			}
		}
		if slots := slotsOf(client); 0 < len(slots) {
			t.Errorf("the slots have %v", slots)
		}
		if _, err := up.send(tape, nil, nil); nil != err {
			t.Fatal(err)
		}
		s.inSlot(t, client, up, "p1", tape)
	}},

	{name: "in test mode an upload that is given up as the bytes of a part come is no file", needs: []string{"abort"}, run: func(t *testing.T, s *uploadWorld) {
		client, abort := s.offline(nil, "p1"), uploadOp(s.entity, "abort")
		up := s.opened(t, client, s.naming("p1"))
		meeting(client, 2, func() error {
			other, args := s.fresh(client).ent, map[string]any{}
			other.Data(up.ent.Data())
			if nil != abort["action"] {
				args["$action"] = abort["action"]
			}
			_, err := core.RunBinaryOp(other, fmt.Sprint(abort["op"]), args, nil)
			return err
		})
		_, err := up.send(tape, nil, nil)
		if refused(t, err, "binary_session_expired"); 0 < len(slotsOf(client)) {
			t.Errorf("the slots have %v", slotsOf(client))
		}
	}},

	{name: "in test mode a part that the mock never had goes again, and no other", needs: []string{"held"}, run: func(t *testing.T, s *uploadWorld) {
		client := s.offline(oneTry, "p1")
		up := s.opened(t, client, s.naming("p1"))
		meeting(client, 2, func() error { return errLost })
		if _, err := up.send(tape, nil, nil); nil == err {
			t.Fatal("the second part was not lost")
		}
		token := throughJSON(t, told(t, up.token))
		token["offset"], token["size"], token["sha256"] = 2*tapePart, tapeSize, sha256Of(tape[:2*tapePart])
		if parts, ok := token["parts"].([]any); ok {
			entry, item := any("none"), vsGet(factsOf(s.entity), "complete", "item")
			if nil == item {
				entry = map[string]any{"id": "none"}
			} else if names := core.ToMapAny(item); nil != names {
				entry = merged(names)
				for name := range names {
					entry.(map[string]any)[name] = "none"
				}
			}
			token["parts"] = append(parts, entry)
		}
		next, err := s.fresh(client).resume(token)
		if nil != err {
			t.Fatal(err)
		}
		sent := meeting(client, 0, nil)
		if _, err := next.send(tape, nil, nil); nil != err || 2 != *sent {
			t.Fatalf("%v, after %d part(s)", err, *sent)
		}
		s.inSlot(t, client, next, "p1", tape)
	}},

	{name: "in test mode an upload is its entity's, and another's with its key changes nothing of it", run: func(t *testing.T, s *uploadWorld) {
		client := s.offline(oneTry, "p1")
		up := s.opened(t, client, s.naming("p1"))
		meeting(client, 2, func() error { return errLost })
		if _, err := up.send(tape, nil, nil); nil == err {
			t.Fatal("the second part was not lost")
		}
		_, field := keyOf(s.entity)
		for name, accessor := range uploadAccessors {
			if s.entity == name || "parts" != factsOf(name)["dialect"] {
				continue
			}
			_, key := keyOf(name)
			given := merged(openingOf(name, map[string]any{"file": map[string]any{"part": tapePart}}),
				map[string]any{key: vsGet(up.ent.Data(), field)})
			if _, err := entityOf(client, accessor).Create(given, nil); nil != err {
				t.Fatal(err)
			}
		}
		if _, err := up.send(tape, nil, nil); nil != err {
			t.Fatal(err)
		}
		s.inSlot(t, client, up, "p1", tape)
	}},

	{name: "in test mode what a hook does to an answer changes no record of the mock", run: func(t *testing.T, s *uploadWorld) {
		answers := []map[string]any{}
		client := hooked(s.offline(nil, "p1"), func(stage string, ctx *sdk.Context) {
			if "PreDone" == stage && nil != ctx.Result {
				answers = append(answers, core.ToMapAny(ctx.Result.Resdata))
			}
		})
		up := s.opened(t, client, s.naming("p1"))
		if _, err := up.send(tape, nil, nil); nil != err {
			t.Fatal(err)
		}
		records := fieldIn(mockOf(client), "records").Interface()
		text := jsonText(records)
		for _, one := range answers {
			clear(one)
		}
		if now := jsonText(records); text != now {
			t.Errorf("the mock has %s, not %s", now, text)
		}
	}},
}

func TestBinaryPartsSession(t *testing.T) {
	cases := []kase{}
	for _, entity := range vs.KeysOf(binaryConfig["entity"]) {
		if "parts" != factsOf(entity)["dialect"] || "" == uploadAccessors[entity] {
			continue
		}
		entity := entity
		kind, plugins := uploadKind(entity)
		if i := slices.IndexFunc(plugins, func(name string) bool { return !has[name] }); -1 != i {
			cases = append(cases, kase{entity + ": an upload is refused for the plugin that this SDK lacks", func(t *testing.T, _ *listener) {
				onUploadWorld(t, entity, uploadTest{run: func(t *testing.T, s *uploadWorld) {
					_, err := s.opened(t, s.client(t, nil, nil, nil), nil).send(tape, nil, nil)
					s.refuses(t, err, "binary_feature_inactive", plugins[i])
				}})
			}})
			continue
		}
		for _, one := range uploadTests {
			one := one
			lacks := slices.ContainsFunc(one.needs, func(name string) bool {
				return true != kind[name] && !has[name] && !featured(name)
			})
			if !lacks && (nil == one.of || slices.Contains(one.of, fmt.Sprint(kind["bytes"]))) {
				cases = append(cases, kase{entity + ": " + one.name, func(t *testing.T, _ *listener) { onUploadWorld(t, entity, one) }})
			}
		}
	}
	if 0 == len(cases) {
		lacking(t, "uploads in parts", "this SDK declares no upload in parts")
	}
	runBlock(t, "uploads in parts", cases)
}
