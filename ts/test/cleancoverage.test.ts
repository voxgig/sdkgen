import { test, describe } from 'node:test'
import { ok, deepStrictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'


// Every SDK target classified for secret redaction (ADR-003), and the
// classification checked against the tree: a structural guard, declared as
// such. The build is the canary-sweep lane in generatedcompile.test.ts; this
// is what says a target has not been left out.

const SDK = Path.resolve(__dirname, '..', 'project', '.sdk')
const TM = Path.join(SDK, 'tm')
const CMP = Path.join(SDK, 'src', 'cmp')

const CONSUMER_TARGETS = ['go-cli', 'go-mcp', 'py-data']


type Row = {
  target: string
  // The files that must call clean; one file may serve several roles.
  error: string
  done: string
  log: string
  debug: string
  // The secrets feature, whose client-credentials grant builds a credential.
  secrets: string
  // How a call to clean is spelled in this target.
  call: RegExp
}

const CLEAN_CALL = /clean\w*\s*\(|\bclean_\w+\s*\(|\bClean\.\w*clean\w*\s*\(|\(:clean\b|:clean\)|\bucall\s+ctx\s+:clean\b|\bu-clean\b|\bu_clean\b|\bcleanUtil\b|clean_util\b|\bclean\b.*\bctx\b|\bclean_explain\s+ctx\b/i

const FIXED: Row[] = [
  { target: 'ts', error: 'ts/src/utility/MakeErrorUtility.ts', done: 'ts/src/utility/DoneUtility.ts',
    log: 'ts/src/feature/log/LogFeature.ts', debug: 'ts/src/feature/debug/DebugFeature.ts',
    secrets: 'ts/src/feature/secrets/SecretsFeature.ts', call: CLEAN_CALL },
  { target: 'js', error: 'js/src/utility/MakeErrorUtility.js', done: 'js/src/utility/DoneUtility.js',
    log: 'js/src/feature/log/LogFeature.js', debug: 'js/src/feature/debug/DebugFeature.js',
    secrets: 'js/src/feature/secrets/SecretsFeature.js', call: CLEAN_CALL },
  { target: 'py', error: 'py/pkg/utility/make_error.py', done: 'py/pkg/utility/done.py',
    log: 'py/pkg/feature/log_feature.py', debug: 'py/pkg/feature/debug_feature.py',
    secrets: 'py/pkg/feature/secrets_feature.py', call: CLEAN_CALL },
  { target: 'rb', error: 'rb/utility/make_error.rb', done: 'rb/utility/done.rb',
    log: 'rb/feature/log_feature.rb', debug: 'rb/feature/debug_feature.rb',
    secrets: 'rb/feature/secrets_feature.rb', call: CLEAN_CALL },
  { target: 'java', error: 'java/utility/MakeError.java', done: 'java/utility/Done.java',
    log: 'java/feature/LogFeature.java', debug: 'java/feature/DebugFeature.java',
    secrets: 'java/feature/SecretsFeature.java', call: CLEAN_CALL },
  { target: 'php', error: 'php/utility/MakeError.php', done: 'php/utility/Done.php',
    log: 'php/feature/LogFeature.php', debug: 'php/feature/DebugFeature.php',
    secrets: 'php/feature/SecretsFeature.php', call: CLEAN_CALL },
  { target: 'cpp', error: 'cpp/utility/make_error.cpp', done: 'cpp/utility/done.cpp',
    log: 'cpp/feature/log.hpp', debug: 'cpp/feature/debug.hpp',
    secrets: 'cpp/feature/secrets.hpp', call: CLEAN_CALL },
  { target: 'go', error: 'go/utility/make_error.go', done: 'go/utility/done.go',
    log: 'go/feature/log_feature.go', debug: 'go/feature/debug_feature.go',
    secrets: 'go/feature/secrets_feature.go', call: CLEAN_CALL },
  { target: 'c', error: 'c/utility/make_error.c', done: 'c/utility/done.c',
    log: 'c/feature/log.c', debug: 'c/feature/debug.c',
    secrets: 'c/feature/secrets.c', call: CLEAN_CALL },
  { target: 'rust', error: 'rust/utility/make_error.rs', done: 'rust/utility/done.rs',
    log: 'rust/feature/log.rs', debug: 'rust/feature/debug.rs',
    secrets: 'rust/feature/secrets.rs', call: CLEAN_CALL },
  { target: 'lua', error: 'lua/utility/make_error.lua', done: 'lua/utility/done.lua',
    log: 'lua/feature/log_feature.lua', debug: 'lua/feature/debug_feature.lua',
    secrets: 'lua/feature/secrets_feature.lua', call: CLEAN_CALL },
  { target: 'zig', error: 'zig/core/utility.zig', done: 'zig/core/utility.zig',
    log: 'zig/feature/log.zig', debug: 'zig/feature/debug.zig',
    secrets: 'zig/feature/secrets.zig', call: CLEAN_CALL },
  { target: 'perl', error: 'perl/utility/make_error.pm', done: 'perl/utility/done.pm',
    log: 'perl/feature/log_feature.pm', debug: 'perl/feature/debug_feature.pm',
    secrets: 'perl/feature/secrets_feature.pm', call: CLEAN_CALL },
  { target: 'csharp', error: 'csharp/utility/MakeError.cs', done: 'csharp/utility/Done.cs',
    log: 'csharp/feature/LogFeature.cs', debug: 'csharp/feature/DebugFeature.cs',
    secrets: 'csharp/feature/SecretsFeature.cs', call: CLEAN_CALL },
  { target: 'swift', error: 'swift/Sources/ProjectNameSDK/utility/MakeError.swift',
    done: 'swift/Sources/ProjectNameSDK/utility/ResultUtil.swift',
    log: 'swift/Sources/ProjectNameSDK/feature/LogFeature.swift',
    debug: 'swift/Sources/ProjectNameSDK/feature/DebugFeature.swift',
    secrets: 'swift/Sources/ProjectNameSDK/feature/SecretsFeature.swift', call: CLEAN_CALL },
  { target: 'kotlin', error: 'kotlin/utility/MakeError.kt', done: 'kotlin/utility/Done.kt',
    log: 'kotlin/feature/LogFeature.kt', debug: 'kotlin/feature/DebugFeature.kt',
    secrets: 'kotlin/feature/SecretsFeature.kt', call: CLEAN_CALL },
  { target: 'scala', error: 'scala/utility/Make.scala', done: 'scala/utility/Misc.scala',
    log: 'scala/feature/LogFeature.scala', debug: 'scala/feature/DebugFeature.scala',
    secrets: 'scala/feature/SecretsFeature.scala', call: CLEAN_CALL },
  { target: 'clojure', error: 'clojure/src/sdk/core.clj', done: 'clojure/src/sdk/core.clj',
    log: 'clojure/src/sdk/features.clj', debug: 'clojure/src/sdk/features.clj',
    secrets: 'clojure/feature/secrets/sdk/feature/secrets.clj', call: CLEAN_CALL },
  { target: 'elixir', error: 'elixir/lib/projectname/make_error.ex', done: 'elixir/lib/projectname/done.ex',
    log: 'elixir/lib/projectname/feature/log.ex', debug: 'elixir/lib/projectname/feature/debug.ex',
    secrets: 'elixir/lib/projectname/feature/secrets.ex', call: CLEAN_CALL },
  { target: 'ocaml', error: 'ocaml/sdk_make_error.ml', done: 'ocaml/sdk_done.ml',
    log: 'ocaml/sdk_features.ml', debug: 'ocaml/sdk_features.ml',
    secrets: 'ocaml/feature/secrets_feature.ml', call: CLEAN_CALL },
]

// Not yet ported, with the reason; empty before a fleet-wide release.
const OUTSTANDING: Record<string, string> = {
}


function sdkTargets(): string[] {
  return Fs.readdirSync(Path.join(SDK, 'model', 'target'))
    .filter((f) => f.endsWith('.aontu') && 'target-index.aontu' !== f)
    .map((f) => f.replace(/\.aontu$/, ''))
    .filter((t) => !CONSUMER_TARGETS.includes(t))
    .sort()
}


// A feature's own source: clojure and ocaml hold every feature in one file.
function featureSection(file: string, feature: string): string {
  const src = Fs.readFileSync(Path.join(TM, file), 'utf8')
  const start = src.search(new RegExp('^(\\(defn ' + feature + '-feature|let ' + feature + '_feature)\\b', 'm'))
  if (start < 0) {
    return src
  }
  const end = src.slice(start + 1).search(/^(\(defn |let )\S/m)
  return src.slice(start, end < 0 ? undefined : start + 1 + end)
}


describe('secret redaction coverage is honest', () => {

  test('every SDK target is classified exactly once', () => {
    const fixed = FIXED.map((r) => r.target)
    const listed = fixed.concat(Object.keys(OUTSTANDING)).sort()
    deepStrictEqual(listed, sdkTargets(),
      'a target is missing from, or duplicated across, FIXED and OUTSTANDING')
  })


  for (const row of FIXED) {
    test(row.target + ': clean is called at each egress and the sweep is generated', () => {
      for (const role of ['error', 'done', 'log', 'debug'] as const) {
        const file = Path.join(TM, row[role])
        ok(Fs.existsSync(file), row.target + ': no ' + role + ' file at ' + row[role])
        const src = Fs.readFileSync(file, 'utf8')
        ok(row.call.test(src),
          row.target + ': ' + row[role] + ' (' + role + ') never calls clean')
      }

      const sweep = Path.join(CMP, row.target, 'TestClean_' + row.target + '.ts')
      ok(Fs.existsSync(sweep), row.target + ': no TestClean component at ' + sweep)
      ok(Fs.readFileSync(sweep, 'utf8').includes('clean: content swept'),
        row.target + ': the sweep never searches for a body of bytes')
      ok(Fs.readFileSync(sweep, 'utf8').includes('clean: response swept'),
        row.target + ': the sweep never searches for a response of bytes')
      const aggregator = Path.join(CMP, row.target, 'Test_' + row.target + '.ts')
      ok(Fs.readFileSync(aggregator, 'utf8').includes('TestClean'),
        row.target + ': Test_' + row.target + '.ts does not register TestClean')
    })
  }
})


const DEBUG_CAPTURE = /onEntry.*debug|\bsink\b\W+\w+(?:\.\w+)*\([^)]*debug|\bsink\b\W+\(\w+[^)]*debug/


// A debug trace copies the spec and the fetch definition into its entry, so
// each debug feature records it on the entry it cleans, and the sweep, which
// is what proves nothing leaks, runs with the trace on. The fetch definition's
// body is serialised, where clean cannot mask a field by name: only its size goes.
describe('the debug trace is recorded and swept', () => {

  for (const row of FIXED) {
    test(row.target + ': the debug feature traces from PrePoint and cleans what it records', () => {
      const section = featureSection(row.debug, 'debug')
      ok(/PrePoint|prePoint|pre_point/.test(section), row.target + ': ' + row.debug +
        ' has no PrePoint hook, where the trace takes the context')
      ok(/\btrace\b/.test(section) && /fetchdef/.test(section), row.target + ': ' + row.debug +
        ' does not record the trace and the fetch definition')
      ok(/bodySize/.test(section), row.target + ': ' + row.debug +
        ' does not record the size of the fetch definition\'s body')
      ok(row.call.test(section), row.target + ': the debug feature in ' + row.debug +
        ' never calls clean')
    })

    test(row.target + ': the canary sweep turns the debug trace on', () => {
      const lines = Fs.readFileSync(Path.join(CMP, row.target, 'TestClean_' + row.target + '.ts'),
        'utf8').split('\n')
      const at = lines.findIndex((line: string) => DEBUG_CAPTURE.test(line))
      ok(0 <= at, row.target + ': the sweep never captures the debug feature\'s entries')
      ok(/\btrace\b/.test(lines.slice(at - 1, at + 3).join('\n')),
        row.target + ': the sweep runs the debug feature without its trace')
    })
  }
})


const RECORDED_ERROR = /["']error["']|\berror\s*[:=]/

// The error of a failed attempt can quote the URL it was sent to.
describe('the retry record is cleaned', () => {

  for (const row of FIXED) {
    test(row.target + ': the retry feature cleans the error it records', () => {
      const file = row.debug.replace(/debug/g, 'retry').replace(/Debug/g, 'Retry')
      const section = featureSection(file, 'retry')
      ok(/\battempts\b/i.test(section), row.target + ': ' + file + ' counts no attempts')
      ok(!RECORDED_ERROR.test(section) || row.call.test(section),
        row.target + ': the retry feature in ' + file + ' records an error it never cleans')
    })
  }
})


// The explain record holds the fetch definition the transport was handed,
// whose body is serialised, so where it is cleaned only the body's size stays.
describe('the explain record keeps the size of the request body', () => {

  // Where it is cleaned, when that is not the done file.
  const EXPLAIN: Record<string, string> = {
    elixir: 'elixir/lib/projectname/clean.ex',
    java: 'java/utility/Clean.java',
    lua: 'lua/utility/clean_explain.lua',
    ocaml: 'ocaml/sdk_clean.ml',
  }

  for (const row of FIXED) {
    test(row.target + ': the cleaned explain record sizes the body', () => {
      const file = EXPLAIN[row.target] ?? row.done
      const src = Fs.readFileSync(Path.join(TM, file), 'utf8')
      ok(/explain/i.test(src) && /bodySize/.test(src), row.target + ': ' + file +
        ' does not replace the fetch definition\'s body with its size')
    })
  }
})


// The client-credentials grant builds a Basic value from the client's id and
// secret, which no option or provider ever held, so the code that joins the
// form-encoded halves registers the result with clean before it leaves.
const PAIR_JOIN = /form[_-]?part\W[\s\S]{0,100}?form[_-]?part\W/i

const REGISTERS = /register|clean[_-]?add/i

describe('the client-credentials grant registers the Basic value it builds', () => {

  for (const row of FIXED) {
    test(row.target + ': the pair is registered where it is joined', () => {
      const src = Fs.readFileSync(Path.join(TM, row.secrets), 'utf8')
      const join = PAIR_JOIN.exec(src)
      ok(null != join, row.target + ': ' + row.secrets + ' never joins the form-encoded halves')
      const after = src.slice(join!.index + join![0].length, join!.index + join![0].length + 300)
      ok(REGISTERS.test(after),
        row.target + ': ' + row.secrets + ' does not register the Basic value it joins')
    })
  }
})


// Where a credential goes, and whether one goes at all, is the auth fact's to
// say. A component that reads the model or a helper for it states the rule a
// second time, and the documents and the code can then disagree.
describe('PrepareAuth and TestClean read the auth fact', () => {

  const AUTH_RULE = /config\.auth|\b(isAuthActive|isAuthSuppressed|isHttpBasicAuth|resolveAuth\w+)\s*\(/

  for (const target of sdkTargets()) {
    for (const cmp of ['PrepareAuth', 'TestClean']) {
      test(target + ': ' + cmp + ' reads the auth fact and states no rule of its own', () => {
        const file = Path.join(CMP, target, cmp + '_' + target + '.ts')
        // The text it generates, between backticks, may name the setting.
        const code = Fs.readFileSync(file, 'utf8').split(/(?<!\\)`/)
          .filter((_part: string, i: number) => 0 === i % 2).join('`')
        ok(code.includes("fact(model.main[KIT], 'auth')"), file + ' does not read the auth fact')
        ok(!AUTH_RULE.test(code), file + ' reads auth from the model or a helper: ' +
          String(code.match(AUTH_RULE)?.[0]))
      })
    }
  }
})
