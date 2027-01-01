package binarytest

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"maps"
	"os"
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

// What the runners of the binary feature's shared cases have in common. A case is a
// conversation: calls, and for each the requests that it sends, with their answers.

// What one kind of case says for itself.
type corpusKind interface {
	// The entity that a new client's calls are made on, and what a mock holds in test mode.
	begin(w *corpusWorld)
	mocked(w *corpusWorld, options map[string]any) map[string]any
	// Makes a step's call. The token that this leaves, and how its outcome differs.
	call(w *corpusWorld, step, ctrl map[string]any) (any, error)
	token(w *corpusWorld) map[string]any
	outcome(w *corpusWorld, out map[string]any, got any, token map[string]any) []string
	// Holds a request against the one expected, and says whether it leaves the API's origin.
	check(w *corpusWorld, want map[string]any, got sentRequest) bool
	reply(w *corpusWorld, req, res map[string]any, got sentRequest) map[string]any
}

type corpusWorld struct {
	kase   map[string]any
	kind   corpusKind
	client *sdk.ProjectNameSDK
	ent    sdk.ProjectNameEntityBase
	last   map[string]any

	// An attempt that its call has given up on may go on beside the next.
	mu sync.Mutex
	// What of the client's own the API was sent first, as it is then to be each time.
	own *string
	// A client of this case holds no credential.
	keyless bool
	// What a step has yet to send, and the number of the step and of its request.
	wire          []any
	step, request int
	lines         bytes.Buffer
	found         []string
}

const corpusFile = "../../../SDKREL/.sdk/test/test.json"

// The client's own secrets, and what the signature of every link begins with.
const canary, ownUser, ownPass, ownCookie = "canary-t7Yh3Kq9", "cred-t5Rw8Zp1", "cred-u6Sx9Aq2", "sid-w5Nc8Jd2"

var ownSecrets = []string{
	ownUser, ownPass, base64.StdEncoding.EncodeToString([]byte(ownUser + ":" + ownPass)), ownCookie,
}
var signatureStem = strings.TrimSuffix(signature(0), "0")

// Each link's own signature, a secret by its length.
func signature(n int) string {
	return "Zq8tLmW2xYb4Rk0c" + strconv.Itoa(n)
}

func featured(name string) bool {
	return nil != vsGet(binaryConfig, "feature", name)
}

func (w *corpusWorld) note(kind string, whats ...string) {
	w.mu.Lock()
	defer w.mu.Unlock()
	for _, what := range whats {
		w.found = append(w.found, fmt.Sprintf("%s: step %d request %d: %s", kind, w.step, w.request, what))
	}
}

// A fault of the runner's own, which would else end the run with no word of its case.
func (w *corpusWorld) sure(err *error) {
	if fault := recover(); nil != fault {
		*err = fmt.Errorf("the runner failed: %v", fault)
		w.note("wire", (*err).Error())
	}
}

// Takes what the log feature writes.
func (w *corpusWorld) Write(line []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.lines.Write(line)
}

// A map with what a case states in place of its members, deep within it, where nil
// takes one out.
func restated(held any, given any) any {
	over, ok := given.(map[string]any)
	if !ok {
		return given
	}
	out := merged(core.ToMapAny(held))
	for name, value := range over {
		if out[name] = restated(out[name], value); nil == out[name] {
			delete(out, name)
		}
	}
	return out
}

func (w *corpusWorld) open(how map[string]any) error {
	stated := func(name string) any {
		if given, ok := how[name]; ok {
			return given
		}
		return w.kase[name]
	}
	features, named := []any{}, []string{}
	given, _ := stated("feature").([]any)
	for _, one := range given {
		options := core.ToMapAny(one)
		if "test" == options["name"] {
			options = w.kind.mocked(w, options)
		}
		features, named = append(features, options), append(named, fmt.Sprint(options["name"]))
	}
	if featured("log") {
		features, named = append(features, map[string]any{"name": "log", "active": true,
			"logger": slog.New(slog.NewTextHandler(w, &slog.HandlerOptions{Level: slog.LevelDebug}))}), append(named, "log")
	}
	// What the project starts for every client would add to the requests of a case.
	for _, name := range vs.KeysOf(binaryConfig["feature"]) {
		if testsupport.TurnedOn(nil, name) && !slices.Contains(named, name) {
			features = append(features, map[string]any{"name": name, "active": false})
		}
	}
	options := map[string]any{
		"base": vsGet(w.kase, "origin", "api"), "path": map[string]any{"prefix": "", "suffix": ""},
		"system":  map[string]any{"fetch": w.answer},
		"headers": map[string]any{"x-canary": canary, "cookie": "sid=" + ownCookie},
	}
	if !w.keyless && nil != testsupport.AtHome(core.ToMapAny(binaryConfig["options"]))["auth"] {
		maps.Copy(options, testsupport.Credential(ownUser, ownPass))
		testsupport.Place(options, "auth.active", true)
	}
	maps.Copy(options, core.ToMapAny(stated("options")))
	options["feature"] = features
	client, err := sdk.NewProjectNameSDK(testsupport.Filled(testsupport.Translated(options)))
	if nil == err {
		w.client = client
		w.kind.begin(w)
	}
	return err
}

func (w *corpusWorld) feature(name string) any {
	for _, feature := range w.client.Features {
		if name == feature.GetName() {
			return feature
		}
	}
	return nil
}

func (w *corpusWorld) run(step map[string]any) error {
	wire, _ := step["wire"].([]any)
	w.mu.Lock()
	w.step, w.request, w.wire = w.step+1, 0, wire
	w.mu.Unlock()
	if nil == w.client || nil != step["client"] {
		if err := w.open(core.ToMapAny(step["client"])); nil != err {
			return err
		}
	}
	ctrl := merged(map[string]any{"explain": map[string]any{}}, core.ToMapAny(step["ctrl"]))
	type ended struct {
		got any
		err error
	}
	came, began := make(chan ended, 1), time.Now()
	go func() {
		var end ended
		defer func() { came <- end }()
		defer w.sure(&end.err)
		end.got, end.err = w.kind.call(w, step, ctrl)
	}()
	var end ended
	select {
	case end = <-came:
	case <-time.After(20 * time.Second):
		return errors.New("the call did not end")
	}
	took, out := time.Since(began).Milliseconds(), core.ToMapAny(step["out"])
	want, err := core.ToMapAny(out["err"]), end.err
	token := w.kind.token(w)
	if nil != token {
		w.last = token
	}
	w.mu.Lock()
	left := len(w.wire)
	w.mu.Unlock()
	if 0 < left {
		w.note("wire", strconv.Itoa(left)+" more were to follow")
	}
	if took < int64(countOf(out["took"])) {
		w.note("out", fmt.Sprintf("it took no more than %d ms", took))
	}
	shown := map[string]string{"explain": jsonText(ctrl["explain"]), "token": jsonText(merged(token, map[string]any{"url": ""}))}
	if nil == err && nil != want {
		w.note("out", "the call was to fail")
	} else if nil != err {
		if nil == want {
			w.note("out", "the call failed: "+code(err)+" "+err.Error())
		}
		w.note("out", differs(code(err), want, "code", "the code")...)
		w.note("out", differs(statusOfErr(err), want, "status", "the status")...)
		w.note("out", misses(err.Error(), texts(want["has"]), texts(want["lacks"]), "the message "+err.Error())...)
		for at := err; nil != at; at = errors.Unwrap(at) {
			shown["error"] += errText(at)
		}
	}
	for _, name := range vs.KeysOf(out["kept"]) {
		w.note("out", differs(w.feature(name), out["kept"], name, name)...)
	}
	w.note("out", w.kind.outcome(w, out, end.got, token)...)

	// A token's own URL is all that shows a link.
	lacks := append(append([]string{signatureStem}, ownSecrets...), texts(w.kase["secret"])...)
	for _, feature := range w.client.Features {
		shown["feature "+feature.GetName()] = jsonText(feature)
	}
	w.mu.Lock()
	shown["log"] = w.lines.String()
	w.mu.Unlock()
	for name, text := range shown {
		w.note("secret", misses(text, nil, lacks, "its "+name)...)
	}
	return nil
}

// Runs the steps of a case. What is wrong with it: a control must have a finding of
// its own, and no other case has any.
func (w *corpusWorld) runSteps() []string {
	steps, _ := w.kase["steps"].([]any)
	for _, step := range steps {
		if err := w.run(core.ToMapAny(step)); nil != err {
			return append(w.found, err.Error())
		}
	}
	control, controlled := w.kase["control"].(string)
	other := slices.DeleteFunc(slices.Clone(w.found), func(what string) bool {
		return controlled && strings.HasPrefix(what, control+": ")
	})
	if controlled && len(other) == len(w.found) {
		return []string{"the check that it is a control of found nothing"}
	}
	return other
}

// The first plugin, feature or option of a case that this SDK does not have.
func lacksOf(kase map[string]any, plugins ...string) string {
	for _, name := range append(plugins, texts(kase["plugin"])...) {
		if !has[name] {
			return name
		}
	}
	clients, _ := kase["steps"].([]any)
	for _, one := range append([]any{map[string]any{"client": kase}}, clients...) {
		list, _ := vsGet(one, "client", "feature").([]any)
		for _, feature := range list {
			if name := fmt.Sprint(vsGet(feature, "name")); !featured(name) {
				return name
			}
		}
		for _, id := range vs.KeysOf(vsGet(one, "client", "options")) {
			if entry := core.OPTION[id]; nil != entry && nil != entry.Retired {
				return id
			}
		}
	}
	return ""
}

// Runs each case of these sections that this SDK can drive, and says how many that were.
func runSections(t *testing.T, names []string, missing func(kase map[string]any) string,
	runCase func(kase map[string]any) []string) {
	var corpus map[string]any
	if text, err := os.ReadFile(corpusFile); nil != err || nil != json.Unmarshal(text, &corpus) {
		t.Fatal("the corpus of this project cannot be read: ", err)
	}
	for _, name := range names {
		t.Run(name, func(t *testing.T) {
			section := "feature.binary." + name
			held := vsGet(corpus, "feature", "binary", name)
			if nil == held {
				t.Skip(section + ": no such section in this project's corpus")
			}
			cases, _ := vsGet(held, "set").([]any)
			if 0 == len(cases) {
				t.Fatal("corpus section " + section + " holds ZERO cases")
			}
			ran := 0
			for _, one := range cases {
				kase := core.ToMapAny(one)
				if lacking := missing(kase); "" != lacking {
					t.Logf("skip %q: needs %s, which this SDK does not have", kase["name"], lacking)
					continue
				}
				ran++
				for _, what := range runCase(kase) {
					t.Errorf("%s: %s", kase["name"], what)
				}
			}
			t.Logf("%s: ran %d of %d case(s)", section, ran, len(cases))
			if 0 == ran {
				t.Skip(section + ": inert (this SDK can drive none of its cases)")
			}
		})
	}
}
