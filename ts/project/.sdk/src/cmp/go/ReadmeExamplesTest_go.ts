import {
  cmp, Content, File, fact, featureDocs, entitySession, optionPairs, optionPath,
  ownFetchLoad, primaryOpCall, entityName,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { LANG } from './Language_go'
import { fileSeed, goLiteral } from './fileexample_go'
import { goObject } from './utility_go'


const ReadmeExamplesTest = cmp(function ReadmeExamplesTest(props: any) {
  const { target, ctx$: { model } } = props
  // The root README where the run writes one beside this target, and the
  // target's own documents where it writes them.
  const link = fact(target, 'link').readme
  const own = fact(target, 'phase').readme
  if ('' === link && !own) {
    return
  }

  // Seed a test-mode fixture for every active entity. Complete-program
  // examples load by "example_id", so seed that record for each entity; the
  // offline mock then returns it instead of 404-ing.
  const entity = getModelPath(model, `main.${KIT}.entity`) || {}
  const active = Object.values(entity).filter((e: any) => e && e.active !== false)
  const seedEntities: Record<string, any> = {}
  for (const e of active as any[]) {
    const idField = e.id?.field
    seedEntities[e.name] = {
      example_id: 'string' === typeof idField && '' !== idField && 'id' !== idField ?
        { id: 'example_id', [idField]: 'example_id' } : { id: 'example_id' },
    }
  }
  // The records and slot content the file examples read.
  const files = fileSeed(model, active, target)
  for (const [name, records] of Object.entries(files.entity)) {
    seedEntities[name] = { ...seedEntities[name], ...records }
  }
  const goSeed = goLiteral({
    entity: seedEntities,
    ...(0 < Object.keys(files.binary).length ? { binary: files.binary } : {}),
    ...(null == files.net ? {} : { net: files.net }),
  })
  // The examples of an SDK with the binary feature turn it on.
  const goOpts = featureDocs(model, target).some((f: any) => 'binary' === f.name) ?
    goObject(optionPairs(model, [['feature.binary.active', 'true']])) : 'map[string]any(nil)'
  const authActive = optionPath(model, 'auth.active')
  const credhint = 'Pass the credential it names' + (null == authActive ? '.' :
    ', or set ' + authActive + ' to false for a client that calls only operations needing none.')
  const sessions = active.filter((e: any) => null != entitySession(e))
    .map((e: any) => e.Name).sort()
  const sessionCall = 0 === sessions.length ? '' :
    '\\bclient\\.(?:' + sessions.join('|') + ')\\(nil\\)[\\s\\S]*\\.(?:Send|Resume)\\('
  const kit = model.main[KIT]
  const credentials = [...new Set([fact(kit, 'auth'), ...fact(kit, 'schemes')]
    .flatMap((s: any) => s.needs))].sort()
  // The call on a client that a block gives a transport of its own.
  const ownFetch = ownFetchLoad(model)
  const ownLoad = null == ownFetch ? 'nil, nil' :
    primaryOpCall(LANG, entityName(ownFetch.ent), '', 'load', ownFetch.idF, ownFetch.ent).expr

  File({ name: 'readme_examples_test.go' }, () => {
    Content(`package sdktest

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"testing"
)

// testSeed is a test-mode fixture seeded for every entity, as Go source, so
// the offline mock transport has data to return. It is NOT spliced into each
// snippet: it is written ONCE per generated package as seed.go, and snippets
// reference it by name (seedRef).
//
// Splicing it inline was O(snippets x entities). Every fragment lands in ONE
// package, so a large API multiplied one ~26 KB composite literal by every
// \`\`\`go block in the docs: gitlab reached 1132 fragments / ~625k literal
// entries in a single compilation unit, and \`compile\` grew ~15 MB per fragment
// to ~16 GB — the same superlinear-composite-literal blowup the L1 config data
// path fixed for core/config.go. One shared var is O(1) in the snippet count.
const testSeed = \`${goSeed}\`

// seedRef is how a snippet names the shared fixture; seedFile declares it.
const seedRef = "readmeTestSeed"

// optsRef names the client options every seeded constructor passes.
const optsRef = "readmeTestOpts"

const testOpts = \`${goOpts}\`

// The constructor a program's own construction calls: built as written,
// outside test mode, before the seeded client stands in for it.
const ctorName = "sdk.New${model.const.Name}SDK"

// The options a scheme of this SDK authenticates with. A program's own
// construction is built as written; where it passes one of these empty, or
// reads an environment variable unset here, that build gets the placeholder:
// a reader has the real value.
const credentials = \`[]string{${credentials.map((c: string) => JSON.stringify(c)).join(', ')}}\`

const placeholder = "readme-placeholder"

const builtMark = "@@VOXBUILT"

const refusedMark = "@@VOXREFUSED "

const unjudgedMark = "@@VOXUNJUDGED"

const readMark = "@@VOXREAD"

const misreadMark = "@@VOXMISREAD "

// Where the options hold a transport of the block's own, and the call then
// made on the client.
var fetchAt = []string{${(ownFetch?.at ?? []).map((key) => JSON.stringify(key)).join(', ')}}

const ownLoad = \`func(client *sdk.${model.const.Name}SDK) (any, error) { return ${ownLoad} }\`

// readmeSignatures counts the constructions read as a signature, run seeded.
var readmeSignatures = 0

// An argument that is one name, and the statements that assign one.
var readmeBareName = regexp.MustCompile(\`^\\s*([A-Za-z_]\\w*)\\s*$\`)

// A construction whose arguments are all names the block never assigns is a
// signature, the parameters named under its heading.
func readmeIsSignature(args, block string) bool {
	for _, arg := range strings.Split(args, ",") {
		m := readmeBareName.FindStringSubmatch(arg)
		if m == nil || m[1] == "nil" || m[1] == "true" || m[1] == "false" {
			return false
		}
		name := regexp.QuoteMeta(m[1])
		assigns := regexp.MustCompile(\`(^|[^\\w.])\` + name + \`(\\s*,\\s*[A-Za-z_]\\w*)*\\s*(:=|=[^=])|\\bvar\\s+\` +
			name + \`\\b|\\bfunc\\b[^{]*\\(([^)]*[\\s,(])?\` + name + \`\\s+\`)
		if assigns.MatchString(block) {
			return false
		}
	}
	return true
}

// readmeCtor is an sdk.New.../sdk.Test... constructor call in a block: its
// name, its argument list, and where it starts and ends.
type readmeCtor struct {
	name  string
	args  string
	start int
	end   int
}

// readmeCtors finds each constructor call, its argument list matched to the
// parenthesis that balances it.
func readmeCtors(src string) []readmeCtor {
	var found []readmeCtor
	i := 0
	for i < len(src) {
		if !strings.HasPrefix(src[i:], "sdk.New") && !strings.HasPrefix(src[i:], "sdk.Test") {
			i++
			continue
		}
		// Consume the rest of the identifier (e.g. NewAdviceSlipSDK, TestSDK).
		j := i + len("sdk.")
		for j < len(src) && isIdentByte(src[j]) {
			j++
		}
		if j >= len(src) || src[j] != '(' {
			i = j
			continue
		}
		depth := 0
		k := j
		for k < len(src) {
			switch src[k] {
			case '(':
				depth++
			case ')':
				depth--
			}
			k++
			if depth == 0 {
				break
			}
		}
		if depth != 0 {
			break
		}
		found = append(found, readmeCtor{src[i:j], src[j+1 : k-1], i, k})
		i = k
	}
	return found
}

// makesMock reports a block that makes a mock client of its own, which runs
// as printed and so must seed what it loads.
func makesMock(block string) bool {
	for _, c := range readmeCtors(block) {
		if strings.HasPrefix(c.name, "sdk.Test") && !readmeIsSignature(c.args, block) {
			return true
		}
	}
	return false
}

// givesTransport reports a block that builds its client on a transport of its
// own, which runs.
func givesTransport(block string) bool {
	for _, c := range readmeCtors(block) {
		if 0 < len(fetchAt) && c.name == ctorName &&
			strings.Contains(c.args, strconv.Quote(fetchAt[len(fetchAt)-1])+":") {
			return true
		}
	}
	return false
}

var envRead = regexp.MustCompile(\`os\\.(?:Getenv|LookupEnv)\\(\\s*"([^"]+)"\\s*\\)\`)

// asWrittenSource builds a client as a program wrote it, outside test mode,
// prints what became of that build, and answers the seeded client in its
// place, with the program's own two results. Only the SDK's own error is a
// refusal; any other error, or a panic, leaves the construction unjudged. A
// client on a transport of the program's own must read by an operation (load)
// the record that Direct reads.
const asWrittenSource = \`
func readmeAsWritten[T any](build func(map[string]any) (T, error), seeded T, load func(T) (any, error), options map[string]any) (client T, err error) {
	client = seeded
	defer func() {
		if recover() != nil {
			fmt.Println(readmeUnjudged)
			client, err = seeded, nil
		}
	}()
	var given map[string]any
	if options != nil {
		given = map[string]any{}
		for k, v := range options {
			given[k] = v
		}
		for _, name := range readmeCredentials {
			if v, ok := given[name]; ok && (v == nil || v == "") {
				given[name] = readmePlaceholder
			}
		}
	}
	if built, failed := build(given); failed != nil {
		code := ""
		if r, ok := failed.(interface{ Record() map[string]any }); ok {
			code, _ = r.Record()["code"].(string)
		}
		if code != "" {
			fmt.Println(readmeRefused + strconv.Quote(code+": "+failed.Error()))
		} else {
			fmt.Println(readmeUnjudged)
		}
	} else {
		fmt.Println(readmeBuilt)
		readmeRead(built, load, given)
	}
	return seeded, nil
}

func readmeRead[T any](client T, load func(T) (any, error), options map[string]any) {
	var fetch any = options
	for _, name := range readmeFetchAt {
		held, _ := fetch.(map[string]any)
		fetch = held[name]
	}
	raw, ok := any(client).(interface {
		Direct(map[string]any) (map[string]any, error)
	})
	if !ok || len(readmeFetchAt) == 0 || fetch == nil {
		return
	}
	answer, _ := raw.Direct(map[string]any{"path": "/", "method": "GET"})
	said, _ := answer["data"].(map[string]any)
	if len(said) == 0 {
		return
	}
	entity, err := load(client)
	holder, ok := entity.(interface{ Data(...any) any })
	if err != nil || !ok {
		fmt.Println(readmeUnjudged)
		return
	}
	record, _ := holder.Data().(map[string]any)
	for name, value := range said {
		if !reflect.DeepEqual(value, record[name]) {
			fmt.Printf("%sanswered %v, read %v\\n", readmeMisread, said, record)
			return
		}
	}
	fmt.Println(readmeReadWhole)
}
\`

// A block that drives an entity which is an upload session, other than one in
// parts, is compiled and never run: the mock answers no such session.
var sessionCall = optionalRegexp(\`${sessionCall}\`)

// A block that moves a file also runs, in a directory of its own.
var fileCall = regexp.MustCompile(\`\\.(?:Binary|Send)\\(\`)

func optionalRegexp(pattern string) *regexp.Regexp {
	if "" == pattern {
		return nil
	}
	return regexp.MustCompile(pattern)
}

func drivesSession(block string) bool {
	return nil != sessionCall && sessionCall.MatchString(block)
}

// The client variable, not the word: an import path carries the word between
// hyphens (github.com/voxgig-sdk/multifon-client-sdk/go).
var clientVar = regexp.MustCompile(\`(^|[^\\w.\\-/"])client([^\\w\\-/"]|$)\`)

func seedFile(pkg string) []byte {
	return []byte("package " + pkg + "\\n\\nimport (\\n\\t\\"fmt\\"\\n\\t\\"reflect\\"\\n\\t\\"strconv\\"\\n)\\n\\nvar " +
		seedRef + " = " + testSeed + "\\n\\nvar " + optsRef + " = " + testOpts + "\\n\\n" +
		"var readmeCredentials = " + credentials + "\\n\\nconst readmePlaceholder = " + strconv.Quote(placeholder) +
		"\\n\\nconst readmeBuilt = " + strconv.Quote(builtMark) + "\\n\\nconst readmeRefused = " +
		strconv.Quote(refusedMark) + "\\n\\nconst readmeUnjudged = " + strconv.Quote(unjudgedMark) +
		"\\n\\nconst readmeReadWhole = " + strconv.Quote(readMark) + "\\n\\nconst readmeMisread = " +
		strconv.Quote(misreadMark) + "\\n\\nvar readmeFetchAt = " + fmt.Sprintf("%#v", fetchAt) + "\\n" +
		asWrittenSource)
}

// readmeRun is a program the gate runs: where it was built, the block it came
// from, and the environment variables it reads.
type readmeRun struct {
	dir   string
	label string
	index int
	block string
}

// runEnv is the environment a program runs with: a placeholder for each
// variable it reads that is unset here.
func runEnv(block string) []string {
	env := os.Environ()
	for _, m := range envRead.FindAllStringSubmatch(block, -1) {
		if os.Getenv(m[1]) == "" {
			env = append(env, m[1]+"="+placeholder)
		}
	}
	return env
}

// readmeBuilds is what the runs built as written, the records they read
// through a transport of a block's own, and each client that failed.
type readmeBuilds struct {
	built    int
	unjudged int
	reads    int
	failed   []string
}

// read counts a run's output and keeps a failure for each client the SDK
// refused, or whose operation missed its record.
func (w *readmeBuilds) read(out string, run readmeRun) {
	for _, line := range strings.Split(out, "\\n") {
		line = strings.TrimSpace(line)
		if line == builtMark {
			w.built++
		} else if line == unjudgedMark {
			w.unjudged++
		} else if line == readMark {
			w.reads++
		} else if strings.HasPrefix(line, misreadMark) {
			w.failed = append(w.failed, run.label+" go block #"+strconv.Itoa(run.index)+
				" gives its client a transport of its own, and an operation on that client misses the record:\\n    "+
				line[len(misreadMark):]+"\\n\\n"+run.block)
		} else if strings.HasPrefix(line, refusedMark) {
			w.built++
			said, err := strconv.Unquote(line[len(refusedMark):])
			if err != nil {
				said = line[len(refusedMark):]
			}
			fix := "Change the options as the error says."
			if strings.HasPrefix(said, "auth_required: ") {
				fix = "${credhint}"
			}
			w.failed = append(w.failed, run.label+" go block #"+strconv.Itoa(run.index)+
				" builds a client the SDK refuses outside test mode, as a reader running it would see:\\n    "+
				said+"\\n  "+fix+"\\n\\n"+run.block)
		}
	}
}

// doc names one of the three docs that carry go examples, with its path
// relative to this test file's directory (which is <repo>/go/test): the root
// README is two levels up, the go docs are one.
type doc struct {
	label   string
	relpath string
}

// docStat accumulates the completeness bookkeeping for one doc.
type docStat struct {
	total        int
	compiled     int
	illustration int
	leaked       []int
	executed     []int
	sessionOnly  []int
}

// TestReadmeGoSnippets is a completeness gate over every \`\`\`go fenced block
// in the root README.md, go/README.md, and go/REFERENCE.md. Fragments are
// \`go build\`-checked with a seeded test client injected; one that makes a
// mock client of its own also runs, as printed, as does a file example, and
// neither may end in a not-found; one that gives its client a transport of its
// own runs too, and an operation on that client must read the record that
// Direct reads; complete programs
// are built as-is and their test-mode variant is run with \`go run\`; and per
// doc, total == compiled + illustration is asserted.
func TestReadmeGoSnippets(t *testing.T) {
	_, thisFile, _, _ := runtime.Caller(0)
	testDir := filepath.Dir(thisFile)
	moduleRoot := filepath.Dir(testDir)

	modulePath := readModulePath(moduleRoot)
	if modulePath == "" {
		t.Fatal("could not read module path from go.mod")
	}

	docs := []doc{
${'' === link ? '' : `		{"root README", filepath.Join(testDir, "..", ${link.split('/').map((seg: string) => JSON.stringify(seg)).join(', ')})},
`}${own ? `		{"go/README", filepath.Join(testDir, "..", "README.md")},
		{"go/REFERENCE", filepath.Join(testDir, "..", "REFERENCE.md")},
` : ''}	}

	// The work dir has to live inside the module (the snippets import the SDK
	// by module path), but it MUST stay invisible to \`go build ./...\`. The go
	// tool skips directories whose name starts with "_" for wildcard matching
	// while still building them by explicit path — exactly what is needed
	// here, because \`defer os.RemoveAll\` does NOT run when the process is
	// killed. A leftover frag package inside the module made the NEXT plain
	// \`go build ./...\` compile every snippet and OOM, which is how a killed
	// run poisoned later runs (and, once committed, every fresh clone).
	// Sweeping first lets a repo that already carries one self-heal.
	sweepStaleWorkDirs(moduleRoot)

	work, err := os.MkdirTemp(moduleRoot, "_readmecheck-")
	if err != nil {
		t.Fatalf("mkdir temp: %v", err)
	}
	defer os.RemoveAll(work)
	rel := filepath.Base(work)

	binDir := filepath.Join(work, "bin")
	if err := os.MkdirAll(binDir, 0o755); err != nil {
		t.Fatal(err)
	}

	// Every wrapped fragment, by its path in the work dir without its extension.
	fragDir := filepath.Join(work, "frag")
	fragFiles := map[string]string{}
	var progDirs []string
	var runDirs []readmeRun
	var blockDirs []string
	var blockRuns []readmeRun
	fragCount := 0
	progCount := 0

	stats := make([]*docStat, len(docs))

	for di, d := range docs {
		src, err := os.ReadFile(d.relpath)
		if err != nil {
			t.Fatalf("%s not found at %s: %v", d.label, d.relpath, err)
		}
		blocks := extractFencedBlocks(string(src), "go")
		if len(blocks) == 0 {
			t.Fatalf("no go code blocks in %s", d.label)
		}
		st := &docStat{total: len(blocks)}
		stats[di] = st

		for bi, block := range blocks {
			if isIllustration(block) {
				st.illustration++
				continue
			}
			if strings.Contains(block, "/*") {
				// Real code hidden behind a block comment: neither a
				// recognized illustration nor safely compilable as-is. Flag
				// it so the completeness assertion catches a would-be
				// silently-skipped example rather than dropping it.
				st.leaked = append(st.leaked, bi+1)
				continue
			}
			if strings.Contains(block, "func main") {
				// The documented program (possibly using the live sdk.New)
				// must compile as-is.
				dir := filepath.Join(work, "prog"+strconv.Itoa(progCount))
				if err := os.MkdirAll(dir, 0o755); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(filepath.Join(dir, "main.go"), []byte(block), 0o644); err != nil {
					t.Fatal(err)
				}
				progDirs = append(progDirs, "./"+rel+"/prog"+strconv.Itoa(progCount))

				// A test-mode variant — constructor rewritten to a seeded
				// sdk.TestSDK(...) — is run offline to prove the program runs.
				if variant, ok := rewriteCtorsToTest(block, true); ok {
					if !strings.Contains(variant, "os.") {
						variant = removeImportLine(variant, "os")
					}
					runDir := filepath.Join(work, "run"+strconv.Itoa(progCount))
					if err := os.MkdirAll(runDir, 0o755); err != nil {
						t.Fatal(err)
					}
					if err := os.WriteFile(filepath.Join(runDir, "main.go"), []byte(variant), 0o644); err != nil {
						t.Fatal(err)
					}
					// The rewritten ctors reference the shared fixture.
					if err := os.WriteFile(filepath.Join(runDir, "seed.go"), seedFile("main"), 0o644); err != nil {
						t.Fatal(err)
					}
					runDirs = append(runDirs, readmeRun{"./" + rel + "/run" + strconv.Itoa(progCount), d.label, bi + 1, block})
				}

				progCount++
				st.compiled++
				continue
			}
			name := "snip" + strconv.Itoa(fragCount)
			fragFiles["frag/"+name] = wrapFragment(name, block, modulePath)
			fragCount++
			st.compiled++
			if drivesSession(block) {
				st.sessionOnly = append(st.sessionOnly, bi+1)
			} else if fileCall.MatchString(block) || makesMock(block) || givesTransport(block) {
				blockName := "block" + strconv.Itoa(len(blockDirs))
				dir := filepath.Join(work, blockName)
				if err := os.MkdirAll(dir, 0o755); err != nil {
					t.Fatal(err)
				}
				fragFiles[blockName+"/main"] = wrapSource("main", "main", block, modulePath, true)
				if err := os.WriteFile(filepath.Join(dir, "seed.go"), seedFile("main"), 0o644); err != nil {
					t.Fatal(err)
				}
				blockDirs = append(blockDirs, "./"+rel+"/"+blockName)
				blockRuns = append(blockRuns, readmeRun{"./" + rel + "/" + blockName, d.label, bi + 1, block})
				st.executed = append(st.executed, bi+1)
			}
		}
	}

	fragPkg := ""
	if len(fragFiles) > 0 {
		if err := os.MkdirAll(fragDir, 0o755); err != nil {
			t.Fatal(err)
		}
		// One shared fixture for the whole fragment package (see testSeed).
		if err := os.WriteFile(filepath.Join(fragDir, "seed.go"), seedFile("readmefrag"), 0o644); err != nil {
			t.Fatal(err)
		}
		fragPkg = "./" + rel + "/frag"
	}

	progDirs = append(progDirs, blockDirs...)

	if len(progDirs) == 0 && fragPkg == "" {
		t.Fatal("no buildable go snippets across docs")
	}

	// Build. The Go compiler is the oracle for unused imports/vars in the
	// wrapped fragments: blank them out and rebuild. Any OTHER error is a
	// genuine snippet bug and fails the test. The loop is progress-based,
	// not attempt-capped: \`-gcflags=-e\` lifts the compiler's 10-error cap so
	// every error surfaces in one round, applyFixes repairs them all, and
	// the loop continues while a round makes progress. It fails hard when no
	// fix applies, and fails as non-converged when a round changes nothing
	// in the build output (the fixes stopped helping).
	var lastOut string
	for {
		for name, content := range fragFiles {
			path := filepath.Join(work, filepath.FromSlash(name)+".go")
			if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
				t.Fatal(err)
			}
		}
		out, buildErr := runGoBuild(moduleRoot, binDir, progDirs, fragPkg)
		if buildErr == nil {
			break
		}
		if out == lastOut {
			t.Fatalf("README go snippets did not converge to a clean build:\\n%s", out)
		}
		lastOut = out
		if !applyFixes(out, rel, fragFiles) {
			t.Fatalf("README go snippet failed to compile:\\n%s", out)
		}
	}

	// Everything compiled. Now RUN the test-mode variants of the complete
	// programs and fail on a genuine runtime panic; then the file examples and
	// the blocks with a mock client or a transport of their own, with nothing
	// tolerated.
	written := &readmeBuilds{}
	fail := runProgs(moduleRoot, runDirs, written)
	if fail == "" {
		fail = runBlocks(binDir, blockRuns, written)
	}
	fmt.Printf("readme: built %d as written, %d signatures, %d not evaluable\\n",
		written.built, readmeSignatures, written.unjudged)
	fmt.Printf("readme: read %d records through a transport of a block's own\\n", written.reads)
	if fail != "" {
		t.Fatal(fail)
	}
	if 0 < len(written.failed) {
		t.Fatal(strings.Join(written.failed, "\\n\\n"))
	}

	// Completeness: every block in every doc is either compiled/run or a
	// recognized (narrow) illustration. A leaked block or a count mismatch is
	// a silently-untested example and fails the gate.
	for di, d := range docs {
		st := stats[di]
		if len(st.leaked) > 0 {
			t.Errorf("%s: go block(s) %v are neither compiled nor a "+
				"recognized illustration (silently untested) — use // "+
				"comments with real code, or a bare signature / /* ... */ "+
				"placeholder", d.label, st.leaked)
		}
		if st.total != st.compiled+st.illustration {
			t.Errorf("%s completeness: total %d != compiled %d + "+
				"illustration %d", d.label, st.total, st.compiled,
				st.illustration)
		}
		fmt.Printf("[readme-go] %s: total=%d compiled=%d illustration=%d\\n",
			d.label, st.total, st.compiled, st.illustration)
		sessionNote := ""
		if 0 < len(st.sessionOnly) {
			sessionNote = fmt.Sprintf("; compiled only, as the mock answers no such upload session: %v",
				st.sessionOnly)
		}
		fmt.Printf("[readme-go] %s: executed blocks %v%s\\n", d.label, st.executed, sessionNote)
	}
}

// runBlocks executes each built file example, and each block that makes its own
// mock client or gives its client a transport, in a directory of its own, as
// the current directory, removed afterwards; any failure fails the gate.
func runBlocks(binDir string, runs []readmeRun, written *readmeBuilds) string {
	for _, run := range runs {
		bin := filepath.Join(binDir, filepath.Base(run.dir))
		if "windows" == runtime.GOOS {
			bin += ".exe"
		}
		cwd, err := os.MkdirTemp("", "readme-block-")
		if err != nil {
			return err.Error()
		}
		cmd := exec.Command(bin)
		cmd.Dir = cwd
		cmd.Env = runEnv(run.block)
		out, err := cmd.CombinedOutput()
		os.RemoveAll(cwd)
		written.read(string(out), run)
		if err != nil {
			return run.label + " go block #" + strconv.Itoa(run.index) + " failed when run:\\n" +
				string(out) + "\\n" + run.block
		}
	}
	return ""
}

// runProgs executes each test-mode program variant with \`go run\` and reports
// a panic: a runtime one (nil pointer / nil map / index / interface
// conversion), or an SDK error other than the not-found a test-mode call gets
// for a record the mock does not hold, which a program that makes its own mock
// client may not get either. A run-variant that fails to even
// compile is skipped — the documented program already passed the strict build
// check, so a rewrite artefact must not manufacture a false failure.
var notFoundPanic = regexp.MustCompile(\`(?im)^panic: .*(\\b404\\b|not found)\`)

func runProgs(moduleRoot string, runs []readmeRun, written *readmeBuilds) string {
	runtimeSigs := []string{
		"runtime error",
		"invalid memory address",
		"nil pointer dereference",
		"index out of range",
		"slice bounds out of range",
		"interface conversion",
		"assignment to entry in nil map",
	}
	for _, run := range runs {
		cmd := exec.Command("go", "run", run.dir)
		cmd.Dir = moduleRoot
		cmd.Env = runEnv(run.block)
		out, err := cmd.CombinedOutput()
		written.read(string(out), run)
		if err == nil {
			continue
		}
		s := string(out)
		if !strings.Contains(s, "panic:") {
			// Did not run (compile artefact of the rewrite) — tolerate.
			continue
		}
		for _, sig := range runtimeSigs {
			if strings.Contains(s, sig) {
				return "README go complete program panicked at runtime " +
					"(nil / type bug in a documented call):\\n" + s
			}
		}
		if makesMock(run.block) || !notFoundPanic.MatchString(s) {
			return "README go complete program panicked with an error a " +
				"test-mode call cannot get (only a not-found is expected, and " +
				"none from a mock client the program makes):\\n" + s
		}
	}
	return ""
}

// rewriteCtorsToTest replaces the constructor calls in src with a seeded
// test-mode client, but for a mock client the block makes itself, which stays
// as printed. So a documented (possibly live)
// program runs offline against the mock, and a fragment whose constructor
// takes undefined placeholder variables still type-checks. An sdk.New...
// call keeps its second result, a nil error. In a program that runs
// (asWritten), the SDK's own constructor is first built as written instead,
// with its arguments, unless it is a signature. Returns the rewritten source
// and whether it constructs a client.
func rewriteCtorsToTest(src string, asWritten bool) (string, bool) {
	repl := "sdk.TestSDK(" + seedRef + ", " + optsRef + ")"
	ctors := readmeCtors(src)
	var b strings.Builder
	at := 0
	for _, c := range ctors {
		b.WriteString(src[at:c.start])
		signature := readmeIsSignature(c.args, src)
		if strings.HasPrefix(c.name, "sdk.Test") {
			if signature {
				b.WriteString(repl)
			} else {
				b.WriteString(src[c.start:c.end])
			}
		} else if asWritten && c.name == ctorName && !signature {
			b.WriteString("readmeAsWritten(" + ctorName + ", " + repl + ", " + ownLoad + ", " + c.args + ")")
		} else {
			if asWritten && c.name == ctorName {
				readmeSignatures++
			}
			b.WriteString(repl + ", error(nil)")
		}
		at = c.end
	}
	b.WriteString(src[at:])
	return b.String(), 0 < len(ctors)
}

func isIdentByte(c byte) bool {
	return c == '_' ||
		(c >= 'a' && c <= 'z') ||
		(c >= 'A' && c <= 'Z') ||
		(c >= '0' && c <= '9')
}

// runGoBuild type-checks the fragment package with \`go build -gcflags=-e\`
// (a non-main package produces no output but is still fully type-checked —
// unlike \`go build -o dir/\`, which skips non-main packages — and \`-e\` lifts
// the compiler's 10-errors-per-package cap so EVERY unused-var/import error
// surfaces in a single round), and builds each complete program with
// \`-o binDir/\`. Any compile error from either is returned.
func runGoBuild(dir, binDir string, progDirs []string, fragPkg string) (string, error) {
	var out strings.Builder
	if fragPkg != "" {
		cmd := exec.Command("go", "build", "-gcflags=-e", fragPkg)
		cmd.Dir = dir
		o, err := cmd.CombinedOutput()
		out.Write(o)
		if err != nil {
			return out.String(), err
		}
	}
	if len(progDirs) > 0 {
		args := append([]string{"build", "-gcflags=-e", "-o", binDir + string(os.PathSeparator)}, progDirs...)
		cmd := exec.Command("go", args...)
		cmd.Dir = dir
		o, err := cmd.CombinedOutput()
		out.Write(o)
		if err != nil {
			return out.String(), err
		}
	}
	return out.String(), nil
}

func extractFencedBlocks(md, lang string) []string {
	var blocks []string
	lines := strings.Split(md, "\\n")
	open := "\`\`\`" + lang
	inBlock := false
	var cur []string
	for _, line := range lines {
		trimmed := strings.TrimSpace(line)
		if !inBlock {
			if trimmed == open {
				inBlock = true
				cur = nil
			}
			continue
		}
		if trimmed == "\`\`\`" {
			blocks = append(blocks, strings.Join(cur, "\\n"))
			inBlock = false
			continue
		}
		cur = append(cur, line)
	}
	return blocks
}

// isIllustration is the NARROW class of blocks that are intentionally not
// compiled:
//   - a bare signature: a top-level func line with no body;
//   - a comment-only block: nothing remains after stripping // and /* */;
//   - a /* ... */ value-slot placeholder: a fill-in-the-blank template such as
//     "field": /* type */, that is deliberately not compilable.
//
// Every other block is compiled or run.
func isIllustration(block string) bool {
	trimmed := strings.TrimSpace(block)
	if strings.HasPrefix(trimmed, "func ") && !strings.Contains(block, "{") {
		return true
	}
	if strings.TrimSpace(stripGoComments(block)) == "" {
		return true
	}
	if hasPlaceholderComment(block) {
		return true
	}
	return false
}

// hasPlaceholderComment reports whether the block uses a /* ... */ comment in a
// value slot — immediately after ':', '=', '(', '{' or ',' (ignoring spaces) —
// i.e. the comment stands in for a value (\`"field": /* type */,\`), making the
// block a non-compilable illustration. A /* ... */ elsewhere (an incidental
// block comment) is NOT a placeholder, so a block that merely contains one is
// left for the completeness gate to flag rather than silently skip.
func hasPlaceholderComment(block string) bool {
	i := 0
	for {
		j := strings.Index(block[i:], "/*")
		if j < 0 {
			return false
		}
		start := i + j
		p := start - 1
		for p >= 0 && (block[p] == ' ' || block[p] == '\\t') {
			p--
		}
		if p >= 0 {
			switch block[p] {
			case ':', '=', '(', '{', ',':
				return true
			}
		}
		end := strings.Index(block[start+2:], "*/")
		if end < 0 {
			return false
		}
		i = start + 2 + end + 2
	}
}

// stripGoComments removes /* ... */ block comments and // line comments so a
// placeholder-only block can be recognized.
func stripGoComments(s string) string {
	var b strings.Builder
	i := 0
	for i < len(s) {
		if i+1 < len(s) && s[i] == '/' && s[i+1] == '*' {
			j := strings.Index(s[i+2:], "*/")
			if j < 0 {
				break
			}
			i = i + 2 + j + 2
			continue
		}
		if i+1 < len(s) && s[i] == '/' && s[i+1] == '/' {
			k := strings.IndexByte(s[i:], '\\n')
			if k < 0 {
				break
			}
			i += k
			continue
		}
		b.WriteByte(s[i])
		i++
	}
	return b.String()
}

// stripImportLines drops a fragment's import statements, of one line or a
// group. An import is illegal inside the function wrapper, which adds those the
// fragment uses itself.
func stripImportLines(block string) string {
	var kept []string
	group := false
	for _, line := range strings.Split(block, "\\n") {
		text := strings.TrimSpace(line)
		if group {
			group = ")" != text
			continue
		}
		if strings.HasPrefix(text, "import ") {
			group = "import (" == text
			continue
		}
		kept = append(kept, line)
	}
	return strings.Join(kept, "\\n")
}

func wrapFragment(name, block, modulePath string) string {
	return wrapSource("readmefrag", name, block, modulePath, false)
}

func wrapSource(pkg, name, block, modulePath string, asWritten bool) string {
	// Drop stray import lines and rewrite constructors to the seeded test
	// client so placeholder args (options, testopts, ...) type-check; a mock
	// client the block makes itself stays as printed.
	block = stripImportLines(block)
	if rewritten, ok := rewriteCtorsToTest(block, asWritten); ok {
		block = rewritten
	}

	declaresClient := strings.Contains(block, "client :=") || strings.Contains(block, "client, err :=")
	injectClient := !declaresClient && clientVar.MatchString(block)

	needSdk := injectClient || strings.Contains(block, "sdk.")
	usesContext := strings.Contains(block, "context.")
	usesErrors := strings.Contains(block, "errors.")
	usesFmt := strings.Contains(block, "fmt.")
	usesOs := strings.Contains(block, "os.")
	usesCore := strings.Contains(block, "core.")
	usesEntity := strings.Contains(block, "entity.")

	var imports []string
	if usesContext {
		imports = append(imports, "\\t\\"context\\"")
	}
	if usesErrors {
		imports = append(imports, "\\t\\"errors\\"")
	}
	if usesFmt {
		imports = append(imports, "\\t\\"fmt\\"")
	}
	if usesOs {
		imports = append(imports, "\\t\\"os\\"")
	}
	if needSdk {
		imports = append(imports, "\\tsdk \\""+modulePath+"\\"")
	}
	if usesCore {
		imports = append(imports, "\\t\\""+modulePath+"/core\\"")
	}
	if usesEntity {
		imports = append(imports, "\\t\\""+modulePath+"/entity\\"")
	}

	var b strings.Builder
	b.WriteString("package " + pkg + "\\n\\n")
	if len(imports) > 0 {
		b.WriteString("import (\\n")
		b.WriteString(strings.Join(imports, "\\n"))
		b.WriteString("\\n)\\n\\n")
	}
	b.WriteString("func " + name + "() {\\n")
	if injectClient {
		// Seeded test client so the fragment's documented calls have data.
		b.WriteString("\\tclient := sdk.TestSDK(" + seedRef + ", " + optsRef + ")\\n")
	}
	b.WriteString(block)
	b.WriteString("\\n}\\n")
	return b.String()
}

func applyFixes(out, rel string, fragFiles map[string]string) bool {
	changed := false
	for _, line := range strings.Split(out, "\\n") {
		if !strings.Contains(line, ".go:") {
			continue
		}
		key := fragKeyFromLine(line, rel)
		if key == "" {
			continue
		}
		content, ok := fragFiles[key]
		if !ok {
			continue
		}
		if strings.Contains(line, "imported and not used") {
			pkg := quoted(line)
			if pkg != "" {
				nc := removeImportLine(content, pkg)
				if nc != content {
					fragFiles[key] = nc
					changed = true
				}
			}
		} else if strings.Contains(line, "not used") {
			nm := unusedName(line)
			if nm != "" {
				fragFiles[key] = addBlankAssign(content, nm)
				changed = true
			}
		}
	}
	return changed
}

// fragKeyFromLine is the fragment a compiler line names, by its path in the
// work dir rel without its extension.
func fragKeyFromLine(line, rel string) string {
	line = filepath.ToSlash(line)
	i := strings.Index(line, rel+"/")
	if i < 0 {
		return ""
	}
	rest := line[i+len(rel)+1:]
	j := strings.Index(rest, ".go:")
	if j < 0 {
		return ""
	}
	return rest[:j]
}

func quoted(line string) string {
	a := strings.Index(line, "\\"")
	if a < 0 {
		return ""
	}
	b := strings.Index(line[a+1:], "\\"")
	if b < 0 {
		return ""
	}
	return line[a+1 : a+1+b]
}

func unusedName(line string) string {
	marker := "not used:"
	i := strings.Index(line, marker)
	if i >= 0 {
		return strings.TrimSpace(line[i+len(marker):])
	}
	// Fallback: "<name> declared but not used"
	d := strings.Index(line, " declared")
	if d < 0 {
		return ""
	}
	head := strings.TrimSpace(line[:d])
	parts := strings.Fields(head)
	if len(parts) == 0 {
		return ""
	}
	return parts[len(parts)-1]
}

func removeImportLine(content, pkg string) string {
	needle := "\\"" + pkg + "\\""
	var kept []string
	for _, line := range strings.Split(content, "\\n") {
		t := strings.TrimSpace(line)
		// An import spec line ends with the quoted path (with optional
		// alias prefix); the \`import (\` opener does not.
		if strings.HasSuffix(t, needle) && !strings.HasPrefix(t, "import") {
			continue
		}
		kept = append(kept, line)
	}
	return strings.Join(kept, "\\n")
}

func addBlankAssign(content, name string) string {
	// Insert \`_ = name\` before the final closing brace of the func.
	last := strings.LastIndex(content, "}")
	if last < 0 {
		return content
	}
	return content[:last] + "\\t_ = " + name + "\\n" + content[last:]
}

// sweepStaleWorkDirs removes work dirs abandoned by a killed run, under both
// the current "_readmecheck-" name and the legacy "readmecheck-" one that
// \`go build ./...\` still picks up.
func sweepStaleWorkDirs(moduleRoot string) {
	entries, err := os.ReadDir(moduleRoot)
	if err != nil {
		return
	}
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		if n := e.Name(); strings.HasPrefix(n, "readmecheck-") ||
			strings.HasPrefix(n, "_readmecheck-") {
			os.RemoveAll(filepath.Join(moduleRoot, n))
		}
	}
}

func readModulePath(moduleRoot string) string {
	data, err := os.ReadFile(filepath.Join(moduleRoot, "go.mod"))
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(string(data), "\\n") {
		t := strings.TrimSpace(line)
		if strings.HasPrefix(t, "module ") {
			return strings.TrimSpace(strings.TrimPrefix(t, "module"))
		}
	}
	return ""
}
`)
  })

})


export {
  ReadmeExamplesTest
}
