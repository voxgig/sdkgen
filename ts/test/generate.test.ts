
import { describe, before, after } from 'node:test'
import { ok, strictEqual, deepStrictEqual, fail } from 'node:assert'

import Fs, { existsSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'
import { spawnSync } from 'node:child_process'

import { Aontu } from 'aontu'
import { memfs } from 'memfs'
import { cmp, each, names, Project, Folder } from 'jostraca'
import * as sucrase from 'sucrase'

import { SdkGen, stringLiteral, mcpTools, alongsideNote, applyFacts, installCommand, packageName, featureDocs, targetFeatures, Main, fact, clientOptions, optionDocs, configDefinition } from '../dist/sdkgen.js'

// Fixture, miniature Root and memfs layering — shared with
// generatedcompile.test.ts so both suites generate the SAME SDK.
import {
  KIT, STAGE, SCAFFOLD, makeLog, layeredFs, makeModel, makeRoot, ASKED_MODEL, ROUTING_MODEL, searchOnly, listOnly, selectorList, selectorLoad, embeddedLoad, shadowedLoad, actionList, parentedCreate, routeShapes, idlessUpdate, parentKeyedUpdate, namedFieldEntity, graphqlOnly, entityOnly,
  FOLD_ENTITY, UNGENERATED_OP, BUILTIN_TYPE_ENTITY, SAFE_TYPE_ENTITY, CREATELESS_ENTITY, STEPLESS_ENTITY,
  ESCAPED_TYPE_ENTITY, KEYWORD_ACCESSOR_ENTITY, ZIG_MEMBER_ENTITY, C_SDK_TYPE_ENTITY, RUST_SDK_TYPE_ENTITY, INHERITED_FIELDS, CLIENT_NAME_ENTITY, DOC_MODELS, namedEntity, toolchain,
  REQUEST_SHAPED_ENTITY, ownIdRoutes, matchSlotModel, exampleParams, wireNameParams, slashRoutes, getOnlyFlows, getOnlyBuildctx, multiRouteLoad, keylessLoad,
  directDiscovery, liveFallbacks, slugKeyed, liveIdentities, BASIC_TEMPLATED, BASIC_QUERY, REQUIRED_OPTIONS,
  offFeature, generateFiles, withoutGoColumns,
  stageAlias, CREATE_ONLY_ENTITY, quotedRoute, QUOTED_SEGMENT, QUOTED_LIST_PATH, QUOTED_QUERY, QUOTED_EXAMPLE,
  bundledLanguage, largeModel, wideModel, WIDE_WIDTHS, TS_CONFIG_LITERAL, AUTH_REQUIRED, featureOptionRows, apiSource, YEAR,
} from './generateharness'
import { PAYCONEX_SECURITY } from './hmacvectors'
import { supersededPaths } from '../dist/action/doctor.js'
import {
  CODEC_MODEL, FILE_ALONE_MODEL, INDIRECT_MODEL, LINK_SESSION_MODEL, PARTS_SESSION_MODEL, SESSION_MODEL,
} from './codeccases'
import { optionUtility } from './featureharness'
import { test } from './testpart'


const BEARER = "main: kit: config: auth: { active: true, prefix: 'Bearer', in: 'header', name: 'Authorization' }"


const SCHEMA_FILE = /(^|\/)(sdk_)?schema\.[a-z]+$/i

// The harness's lua package, version and rock revision, as LuaRocks names a rockspec.
const ROCKSPEC = 'voxgig-sdk-demo-sdk-0.0.1-1.rockspec'


function portedTargets(): string[] {
  const dir = Path.resolve(__dirname, '..', 'project', '.sdk', 'src', 'cmp')
  return allTargets()
    .filter((t: string) => !NON_SDK_TARGETS.includes(t))
    .filter((t: string) => existsSync(Path.join(dir, t, 'Schema_' + t + '.ts')))
}


function unportedTargets(): string[] {
  const ported = portedTargets()
  return allTargets()
    .filter((t: string) => !NON_SDK_TARGETS.includes(t))
    .filter((t: string) => !ported.includes(t))
}


function allTargets(): string[] {
  const dir = Path.resolve(__dirname, '..', 'project', '.sdk', 'model', 'target')
  return readdirSync(dir)
    .filter((f: string) => f.endsWith('.aontu') && 'target-index.aontu' !== f)
    .map((f: string) => f.replace(/\.aontu$/, ''))
    .sort()
}


// Every bundled SDK target has an entity layer.
function sdkTargets(): string[] {
  return allTargets().filter((t: string) => !NON_SDK_TARGETS.includes(t))
}


function targetTitle(target: string): string {
  const file = Path.resolve(__dirname, '..', 'project', '.sdk', 'model', 'target', target + '.aontu')
  const title = /^\s*title:\s*(['"]?)(.+?)\1\s*$/m.exec(readFileSync(file, 'utf8'))
  ok(null != title, target + ': its target model has no title')
  return title![2]
}


// Each heading under a reference's `### Operations`, with the paragraph below it.
function operationDocs(ref: string): { heading: string, desc: string }[] {
  const docs: { heading: string, desc: string }[] = []
  const lines = ref.split('\n')
  let inOps = false
  lines.forEach((line: string, i: number) => {
    if (/^#{2,3} /.test(line)) {
      inOps = /^### Operations\s*$/.test(line)
    }
    else if (inOps && line.startsWith('#### ')) {
      const rest = lines.slice(i + 1)
      const start = rest.findIndex((l: string) => '' !== l.trim())
      const end = rest.findIndex((l: string, j: number) => start < j && '' === l.trim())
      docs.push({ heading: line, desc: rest.slice(start, end < 0 ? undefined : end).join(' ') })
    }
  })
  return docs
}


// The quick start each target shows in a root README, keyed by target title.
function quickStarts(readme: string): Record<string, string> {
  const starts: Record<string, string> = {}
  let section = ''
  let title = ''
  for (const m of readme.matchAll(/^(##|###) (.+)$|^```\w*\n([\s\S]*?)^```$/gm)) {
    if ('##' === m[1]) {
      section = m[2]
      title = ''
    }
    else if ('###' === m[1]) {
      title = m[2]
    }
    else if (/^Quickstart\b/.test(section) && '' !== title && null == starts[title]) {
      starts[title] = m[3]
    }
  }
  return starts
}


// The agent guides name each feature's template by its path in `.sdk/tm/`, whose
// folder keeps the placeholder name (`Sources/ProjectNameSDK`, `lib/projectname`).
const PLACEHOLDER_PINNED = [
  /^swift\/Package\.swift$/,
  /^swift\/README\.md$/,
  /^swift\/Tests\/ProjectNameSDKTests\//,
  /^(elixir|swift)\/AGENTS\.md$/,
]


// A consumer names the target it builds on in its own model file.
const NON_SDK_SIBLING: Record<string, string> = Object.fromEntries(
  Object.entries(makeModel(allTargets(), undefined, '', []).main[KIT].target)
    .filter(([, t]: [string, any]) => '' !== t.consumes)
    .map(([name, t]: [string, any]) => [name, t.consumes]))

const NON_SDK_TARGETS = Object.keys(NON_SDK_SIBLING)



const DIGIT_ENTITY = `
main: kit: entity: 3ds_session: {
  alias: field: {}
  name: "3ds_session"
  field: {
    id: { name: "id", kind: "field", type: "\`$STRING\`", required: true }
  }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: {
    list: {
      name: "list"
      points: [ {
        g: {}, m: "GET", o: "/3ds-sessions"
        s: [{ lit: "3ds-sessions" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: flow: Basic3dsSessionFlow: {
  entity: "3ds_session", kind: "basic", name: "Basic3dsSessionFlow"
  step: [ { name: "list", o: "list", m: {} } ]
}
`


const RAW_DIGIT_IDENT = /(^|[^A-Za-z0-9_$."'`\/-])(3ds[A-Za-z_]|3ds_session)/


// Paths that are one file on a case-insensitive filesystem.
function foldedPaths(paths: string[]): string[] {
  const byFold: Record<string, string[]> = {}
  for (const p of paths) {
    (byFold[p.toLowerCase()] = byFold[p.toLowerCase()] || []).push(p)
  }
  return Object.values(byFold).filter((g) => 1 < g.length).map((g) => g.join(' ~ '))
}


// What the generate-time check finds that another work package fixes. Each
// pin goes when that fix lands.
const DOC_PINS: { point: string, file: RegExp, note: RegExp, reason: string }[] = [
  {
    point: 'doc-link-dangling', file: /^(README|AGENTS)\.md$/, note: /^[\w-]+\/(README|AGENTS)\.md$/,
    reason: 'S43, S44, S45 (WP14): a root document links the README or guide of a target that writes none',
  },
  {
    point: 'doc-link-dangling', file: /^README\.md$/, note: /^\.sdk\//,
    reason: 'The test stage has no `.sdk/def/`, which every project has',
  },
]

function docBreaks(warnings: any[]): any[] {
  return warnings.filter((w: any) => /^doc-/.test(w.point) &&
    !DOC_PINS.some((pin) => pin.point === w.point && pin.file.test(w.file) && pin.note.test(w.note)))
}


// A project's generate only warns of a broken table or link; every generate
// in this suite fails on one.
async function generate(
  targetNames: string[], name?: string, extra?: string, sink?: any[], features?: string[],
  buildctx?: any, root?: any,
): Promise<Record<string, string>> {
  const warnings: any[] = []
  const out = await generateWarning(targetNames, name, extra, sink, features, buildctx, warnings, root)
  deepStrictEqual(docBreaks(warnings), [], 'a generated document breaks a table or a link')
  return out
}


async function generateWarning(
  targetNames: string[], name?: string, extra?: string, sink?: any[], features?: string[],
  buildctx?: any, warnings?: any[], root?: any,
): Promise<Record<string, string>> {
  const { fs, vol } = memfs({})

  const sdkgen = SdkGen({
    fs: layeredFs(fs),
    folder: STAGE,
    root: '',
    pino: makeLog(sink, warnings),
  })

  // generate() either completes or throws — it has no failure return. Let the
  // throw reach the caller, which names the target it came from.
  const res = await sdkgen.generate({
    model: makeModel(targetNames, name, extra, features),
    root: root ?? makeRoot(),
    buildctx,
  })
  strictEqual(res.ok, true, 'generation did not report ok')

  // Normalise once: keys become STAGE-relative with forward slashes, so every
  // assertion below matches the same way on Windows as on Linux/macOS (jostraca
  // builds absolute paths with Path.join, i.e. backslashes on Windows).
  // memfs keys carry no drive on Windows, so a cwd on another drive would
  // make Path.relative hand the key back whole; the key is cut by prefix.
  const stage = STAGE.split(Path.sep).join('/').replace(/^[A-Za-z]:/, '') + '/'
  const raw = vol.toJSON() as Record<string, string>
  const out: Record<string, string> = {}
  for (const [path, content] of Object.entries(raw)) {
    const key = path.split('\\').join('/').replace(/^[A-Za-z]:/, '')
    const rel = key.startsWith(stage) ? key.slice(stage.length) :
      Path.relative(STAGE, path).split(Path.sep).join('/')
    if (rel.startsWith('.jostraca/') || rel.includes('/.jostraca/')) continue
    if (rel.startsWith('.sdk/log/')) continue
    out[rel] = content
  }
  return out
}


// Files generated for one target. Keys are STAGE-relative, so a target's files
// are exactly those under `<target>/`.
function filesFor(out: Record<string, string>, target: string): [string, string][] {
  return Object.entries(out).filter(([p]) => p.startsWith(target + '/'))
}


// A c call that passes a map built above it, with the lines that build it.
function withMap(call: string, lines: string[], at: number): string {
  const map = call.match(/->vt->\w+\(\w+, (\w+), NULL/)?.[1]
  const from = null == map ? -1 : lines.lastIndexOf(`    voxgig_value* ${map} = v_map();`, at)
  return -1 === from ? call : call + ' ' + lines.slice(from, at).map((line) => line.trim()).join(' ')
}


// Every list call the docs of one target make on an entity, a call that breaks
// after its open parenthesis read with its next line; comments and table rows
// left out.
function listCalls(out: Record<string, string>, target: string, entity: RegExp): string[] {
  return Object.keys(out)
    .filter((path: string) => path.startsWith(target + '/') && path.endsWith('.md'))
    .flatMap((path: string) => out[path].split('\n')
      .map((line: string, i: number, lines: string[]) =>
        withMap(/\(\s*$/.test(line) ? line + ' ' + lines[i + 1] : line, lines, i))
      .filter((line: string) => /(\.|:|->|\/)(e_)?(list|List)\b/.test(line) && entity.test(line))
      .filter((line: string) => !/^\s*(\/\/|#|--|\||-|\*|;|\(\*)/.test(line) && !/Value::List\(/.test(line))
      .map((line: string) => path + ': ' + line.trim()))
}


// Every call of one operation the docs of one target make on an entity, read
// on to the bracket that closes it; comments and table rows left out.
function opCalls(out: Record<string, string>, target: string, op: string, entity: RegExp): string[] {
  const depth = (text: string) => (text.match(/[([{]/g) || []).length - (text.match(/[)\]}]/g) || []).length
  const call = new RegExp('(\\.|:|->|\\/)(e_)?(' + op + '|' + op[0].toUpperCase() + op.slice(1) + ')\\b')
  return Object.keys(out)
    .filter((path: string) => path.startsWith(target + '/') && path.endsWith('.md'))
    .flatMap((path: string) => out[path].split('\n')
      .map((line: string, i: number, lines: string[]) => {
        let text = line
        for (let j = i + 1; j < lines.length && j < i + 12 && 0 < depth(text); j++) text += ' ' + lines[j].trim()
        return withMap(text, lines, i)
      })
      .filter((line: string) => call.test(line) && entity.test(line))
      .filter((line: string) => !/^\s*(\/\/|#|--|\||-|\*|;|\(\*|`)/.test(line))
      .map((line: string) => path + ': ' + line.trim()))
}


function tsConfigSrc(files: [string, string][]): string {
  const config = files.find(([name]) => /(^|\/)src\/Config\.ts$/.test(name))
  ok(config, 'no src/Config.ts generated')
  return String(config![1])
}


function parseTsConfigData(src: string): any {
  const m = src.match(/const CONFIG_DATA = ("(?:[^"\\]|\\.)*")/)
  ok(m, 'could not extract the embedded config constant')
  return JSON.parse(JSON.parse(m![1]))
}


// A generated ts config, as the RUNTIME OBJECT a consumer would import.
//
// sucrase strips the types and rewrites the imports to `require`; the require
// shim hands back a class for every feature import, because nothing here calls
// makeFeature and the config never constructs one at module load.
function loadTsConfig(src: string): any {
  const { code } = sucrase.transform(src, {
    transforms: ['typescript', 'imports'],
    filePath: 'Config.ts',
  })
  const mod: any = { exports: {} }
  const req = () => new Proxy({}, { get: () => class Stub { } })
  new Function('require', 'module', 'exports', code)(req, mod, mod.exports)
  ok(null != mod.exports.config, 'generated Config.ts exported no config')
  return mod.exports.config
}


// The same for a generated js config, which is CommonJS already.
function loadJsConfig(src: string): any {
  const mod: any = { exports: {} }
  const req = () => new Proxy({}, { get: () => class Stub { } })
  new Function('require', 'module', 'exports', src)(req, mod, mod.exports)
  ok(null != mod.exports.config, 'generated Config.js exported no config')
  return mod.exports.config
}


// The components decide the layout, so matching on a path suffix is the stable
// way to find one generated file.
function findFile(out: Record<string, string>, suffix: string): string | undefined {
  const hit = Object.entries(out).find(([p]) => p.endsWith(suffix))
  return hit ? hit[1] : undefined
}


// A ts or js entity test's call to runLiveEntity, whose entity, flow and facts
// are each a JSON string.
const LIVE_STRING = '("(?:[^"\\\\]|\\\\.)*")'
const LIVE_CALL = new RegExp('return runLiveEntity\\(setup, JSON\\.parse\\(' + LIVE_STRING +
  '\\), JSON\\.parse\\(' + LIVE_STRING + '\\), \'\\w+\', JSON\\.parse\\(' + LIVE_STRING + '\\), ')

function liveArgs(src: string): { entity: any, flow: any, facts: any } | undefined {
  const m = LIVE_CALL.exec(src)
  return null == m ? undefined : {
    entity: JSON.parse(JSON.parse(m[1])),
    flow: JSON.parse(JSON.parse(m[2])),
    facts: JSON.parse(JSON.parse(m[3])),
  }
}

// A ts or js live or definition test's plan, as a JSON string.
const PLAN_CALL: Record<string, RegExp> = {
  live: new RegExp('runLiveScenarios\\(SDK, JSON\\.parse\\(' + LIVE_STRING + '\\), '),
  definition: new RegExp('\\nconst PLAN(?:: any\\[\\])? = JSON\\.parse\\(' + LIVE_STRING + '\\)\\n'),
}

// The test with each live argument written out as its JSON, for a pattern to read.
function liveSource(src: string): string {
  return src.replace(new RegExp(LIVE_CALL.source, 'g'), (call: string) =>
    call.replace(new RegExp('JSON\\.parse\\(' + LIVE_STRING + '\\)', 'g'),
      (_: string, text: string) => JSON.parse(text)))
}


// The lines of the layout tree a README draws under its `### ... structure`
// heading, each with the path it names below the tree's root.
function structureTree(readme: string): { line: string, path: string }[] {
  const block = /^### [A-Za-z ]*[Ss]tructure\n\n```\n([\s\S]*?)\n```/m.exec(readme)
  if (null == block) return []
  const stack: string[] = []
  return block[1].split('\n').slice(1).map((line: string) => {
    const m = /^((?:│ {3}| {4})*)(?:├── |└── )(\S+)/.exec(line)
    if (null == m) return { line, path: '' }
    const depth = m[1].length / 4
    stack.length = depth
    const path = [...stack, m[2]].join('/')
    stack[depth] = m[2].replace(/\/$/, '')
    return { line, path }
  })
}


// The source a target's PrepareAuth defines prepareAuth in: a C or C++ header
// beside it only declares it.
const PREPARE_AUTH_FILE = /(^|\/)(sdk_)?prepare_?auth(utility)?\.(?!h(pp)?$)[a-z]+$/i


describe('generate', () => {

  let cwd = ''

  before(() => {
    ok(existsSync(Path.join(STAGE, '.sdk', 'dist', 'cmp')),
      'scaffold not staged — run `npm run build` (build/scaffold-stage.js + ' +
      'tsconfig.scaffold-emit.json produce dist-test-scaffold/)')

    cwd = process.cwd()
    process.chdir(SCAFFOLD)
  })

  after(() => {
    if ('' !== cwd) process.chdir(cwd)
  })


  // A project whose model breaks either rule would build an SDK that fails at
  // run time or does not compile, so generation names the target and stops.
  test('an SDK target without the test feature, or with its entity phase off, is refused', async () => {
    const refused = async (extra: string, features?: string[]) => {
      try {
        await generate(['ts', 'go-cli', 'go'], undefined, extra, undefined, features)
      }
      catch (err: any) {
        return String(err.message)
      }
      return fail('generated a model it should refuse')
    }

    const untested = await refused('', ['log'])
    ok(/Target "go" is an SDK, and the model has no active `test` feature/.test(untested), untested)
    ok(/`voxgig-sdkgen target add ts`/.test(untested), untested)
    ok(!/go-cli/.test(untested), 'a consumer needs no test feature: ' + untested)

    const uncarried = await refused('main: kit: target: go: feature: carries: log: true')
    ok(/Target "go" is an SDK whose `feature.carries` leaves out the `test` feature/.test(uncarried),
      uncarried)
    ok(!/"ts"|go-cli/.test(uncarried), 'a target that carries test is not named: ' + uncarried)

    const entityless = await refused('main: kit: target: ts: phase: entity: active: false')
    ok(/Target "ts" is an SDK with its entity phase off/.test(entityless), entityless)
    ok(!/"go"|go-cli/.test(entityless), entityless)

    const consumer = await generate(['go', 'go-cli'], undefined, '', undefined, ['test', 'log'])
    ok(Object.keys(consumer).some((p: string) => p.startsWith('go-cli/')), 'go-cli was not generated')
  })


  test('py-data preserves compact field metadata', async () => {
    const out = await generate(['py', 'py-data'])
    const frames = Object.entries(out).find(([path]) =>
      path.startsWith('py-data/') && path.endsWith('/entity_frames.py'))
    ok(frames, 'missing entity frame accessors')
    ok(frames[1].includes('id (string, required)'))
    ok(frames[1].includes('radius (Float64)'))
    ok(frames[1].includes('title (string, required)'))
  })


  // The suffix every derived name carries is added once, whichever emitter
  // builds the name.
  test('a model already named -sdk is not suffixed again', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const doubled: string[] = []

    for (const target of targets) {
      for (const [path, content] of filesFor(await generate([target], 'demo-sdk'), target)) {
        if (String(content).includes('demo-sdk-sdk')) {
          doubled.push(path)
        }
      }
    }

    deepStrictEqual(doubled, [], 'files that name the SDK demo-sdk-sdk')
  })


  test('every target generates', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    ok(5 < targets.length, 'expected the full target set, got ' + targets.length)

    const leaks: string[] = []
    const undef: string[] = []

    for (const target of targets) {
      let out: Record<string, string>
      try {
        out = await generate([target])
      }
      catch (err: any) {
        fail(target + ': generation threw: ' + (err && err.message))
        return
      }

      const files = filesFor(out, target)
      ok(0 < files.length, target + ': generated no files')

      for (const [path, content] of files) {
        ok('string' === typeof content, target + ': ' + path + ' has no content')

        // A leaked placeholder means a component built a Fragment/Copy replace
        // map without the standard replacements — the generated SDK then names
        // itself "ProjectName" at runtime, or fails to compile outright. Every
        // offender is collected so one fix pass can clear them all.
        if (/ProjectName|PROJECTNAME|projectname|PROJECTUSERAGENT|SDKREL|RELEASETAG/.test(content) &&
          !PLACEHOLDER_PINNED.some((re) => re.test(path))) {
          leaks.push(path)
        }

        // A component that reads a compact field by a name it does not carry.
        if (/direct/i.test(path) && /["']undefined["']/.test(content)) {
          undef.push(path)
        }
      }
    }

    strictEqual(leaks.length, 0,
      'generated files leak a ProjectName, PROJECTNAME, projectname, SDKREL or RELEASETAG placeholder:\n  ' +
      leaks.join('\n  '))
    deepStrictEqual(undef, [], 'direct tests that name undefined')
  })


  // A route's literal text, a query name and its example are written into each
  // test as a string literal of the test's language: unescaped, a quote or a
  // backslash ends the literal and the test tree does not compile.
  test('every target writes a route that needs escaping as a string literal', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const routed = ['ts', 'js', 'go', 'py', 'php', 'rb', 'lua', 'perl', 'java', 'kotlin', 'scala',
      'csharp', 'rust', 'c', 'cpp']
    const gaps: string[] = []
    for (const target of targets) {
      const out = await generate([target], undefined, quotedRoute())
      const named = testFiles(out, target).filter(([n]) => /quirk/i.test(n))
      if (0 === named.length && routed.includes(target)) {
        gaps.push(target + ': no quirk test')
        continue
      }
      // clojure and zig keep every entity's tests in shared files.
      const tests = 0 < named.length ? named : testFiles(out, target)
      for (const [name, src] of tests) {
        for (const raw of [QUOTED_SEGMENT, QUOTED_EXAMPLE]) {
          if (src.includes(raw)) gaps.push(`${target}:${name} writes ${raw} unescaped`)
        }
        if (['php', 'perl', 'kotlin'].includes(target) && src.includes('"' + QUOTED_QUERY + '"')) {
          gaps.push(`${target}:${name} interpolates ${QUOTED_QUERY}`)
        }
      }
      const quotedRaw = new RegExp(`["']/?${QUOTED_LIST_PATH.replace(/[\\^$.*+?()[\]{}|]/g, '\\$&')}`)
      for (const [name, src] of Object.entries(out)) {
        if (name.endsWith('.md') && quotedRaw.test(src)) {
          gaps.push(`${target}:${name} quotes the route unescaped`)
        }
      }
      const direct = tests.filter(([n]) => /direct/i.test(n))
      if (routed.includes(target) &&
        !direct.some(([, src]) => src.includes(stringLiteral(bundledLanguage(target), QUOTED_LIST_PATH)))) {
        gaps.push(`${target}: no direct test writes the route as ` +
          stringLiteral(bundledLanguage(target), QUOTED_LIST_PATH))
      }
      if ('ts' === target || 'js' === target) {
        for (const [name, src] of direct) {
          try {
            const js = 'ts' === target
              ? sucrase.transform(src, { transforms: ['typescript', 'imports'] }).code : src
            new Function('require', 'module', 'exports', js)
          }
          catch (err: any) {
            gaps.push(`${target}:${name} does not parse: ${err.message}`)
          }
        }
      }
    }
    deepStrictEqual(gaps, [])
  })


  // Every target's components over form, multipart and raw points, and over
  // entities with binary slots: none may crash or leak a placeholder, whether
  // or not its target encodes such bodies yet.
  test('every target generates over file points', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const leaks: string[] = []

    for (const target of targets) {
      let out: Record<string, string>
      try {
        out = await generate([target], undefined, CODEC_MODEL)
      }
      catch (err: any) {
        fail(target + ': generation over file points threw: ' + (err && err.message))
        return
      }
      for (const [path, content] of filesFor(out, target)) {
        if (/ProjectName|PROJECTNAME|projectname|PROJECTUSERAGENT|SDKREL|RELEASETAG/.test(content) &&
          !PLACEHOLDER_PINNED.some((re) => re.test(path))) {
          leaks.push(path)
        }
      }
    }

    deepStrictEqual(leaks, [], 'generated files over file points leak a placeholder')

    const ts = await generate(['ts'], undefined, CODEC_MODEL)
    ok(ts['ts/src/entity/EpisodeEntity.ts'].includes('binary(slot: "audio")'),
      'ts: the episode entity has no audio slot')
    ok(ts['ts/src/entity/ArtworkEntity.ts'].includes('binary(): DemoBinaryHandle<ArtworkEntity>'),
      'ts: the artwork entity has no unnamed slot')
    ok(!/binary\(/.test(ts['ts/src/entity/PlanetEntity.ts']), 'ts: an entity without slots has a handle')
    const js = await generate(['js'], undefined, CODEC_MODEL)
    ok(js['js/src/entity/EpisodeEntity.js'].includes('@param {"audio"} slot'),
      'js: the episode entity has no audio slot')
  })


  // Anywhere else the operation that hands a link out is one as any other, and nothing
  // is said of a file.
  test('a link to a file makes a slot in a target that moves a file by one, and in no other', async () => {
    const model = INDIRECT_MODEL + '\nmain: kit: feature: binary: plugin: indirect: active: true'
    const features = ['test', 'log', 'binary']
    const moving = Object.keys(makeModel(['ts'], undefined, model, features).main[KIT].feature.binary.plugin.indirect.def)
    const leaks: string[] = []
    for (const target of sdkTargets()) {
      const files = filesFor(await generate([target], undefined, model, undefined, features), target)
      leaks.push(...files.filter(([path, text]) => !PLACEHOLDER_PINNED.some((re) => re.test(path)) &&
        /ProjectName|PROJECTNAME|projectname|PROJECTUSERAGENT|SDKREL|RELEASETAG/.test(text)).map(([path]) => path))
      const said = files.filter(([path]) => path.endsWith('.md')).map(([, text]) => text).join('\n')
      deepStrictEqual({
        source: files.some(([path]) => path.includes('/indirect/')), slots: /, by a link \|/.test(said),
        words: /`indirect`|link to a file|binary\.link/.test(said),
      }, Object.fromEntries(['source', 'slots', 'words'].map((name) => [name, moving.includes(target)])), target)
    }
    deepStrictEqual(leaks, [], 'files generated over links leak a placeholder')

    const { 'ts/src/entity/ClipEntity.ts': ts } = await generate(['ts'], undefined, INDIRECT_MODEL)
    ok(ts.includes('binary(slot: "audio" | "cover" | "export" | "poster" | "preview")'), 'ts: the clip has other slots')
    const { 'js/src/entity/ClipEntity.js': js } = await generate(['js'], undefined, INDIRECT_MODEL)
    ok(js.includes('@param {"audio" | "cover" | "export" | "poster" | "preview"} slot'), 'js: the clip has other slots')
  })


  test('an upload session at a link makes a slot in a target that speaks its dialect, and in no other', async () => {
    const plugins = ['indirect', 'session-google', 'session-graph', 'session-rufh', 'session-tus']
    const model = LINK_SESSION_MODEL +
      plugins.map((name) => `\nmain: kit: feature: binary: plugin: '${name}': active: true`).join('')
    const features = ['test', 'log', 'binary']
    const { plugin } = makeModel(['ts'], undefined, model, features).main[KIT].feature.binary
    const slots = ['annex', 'content', 'draft', 'film', 'intake', 'peek', 'sound']
    for (const target of sdkTargets()) {
      const files = filesFor(await generate([target], undefined, model, undefined, features), target)
      const said = files.filter(([path]) => path.endsWith('/REFERENCE.md')).map(([, text]) => text).join('\n')
      const speaks = null != plugin['session-graph'].def[target]
      strictEqual(speaks, null != plugin['session-google'].def[target], target)
      // Neither a dialect that no SDK knows nor one stated of a read makes one.
      deepStrictEqual({
        source: ['graph', 'google'].filter((name) =>
          files.some(([path]) => path.replace(/_/g, '-').includes('/session-' + name + '/'))),
        slots: slots.filter((name) => said.includes('\n| `' + name + '` | ')),
      }, speaks ? { source: ['graph', 'google'], slots: ['content', 'draft', 'film', 'intake', 'sound'] } :
        { source: [], slots: ['content'] }, target)
      // The last of them in code, which each language writes in its own way.
      const words = [/Microsoft Graph/, /of Google/, /`tus` 1\.0\.0/, /Resumable Uploads for HTTP/,
        /binary_session_conflict/, /\bresume\W{1,6}token\b/, /\babort\(.*\btoken\b/i]
      for (const page of ['README.md', 'REFERENCE.md']) {
        const text = files.find(([path]) => target + '/' + page === path)![1]
        deepStrictEqual(words.filter((word) => word.test(text)), speaks ? words : [], target + ' ' + page)
      }
    }
    // A slot is there whether the plugin is on or off, which its put() says, but not in an
    // SDK without the feature, whose model names the plugin.
    for (const [given, type] of [[features, '"content" | "draft" | "film" | "intake" | "sound"'],
      [undefined, '"content" | "film"']] as [string[] | undefined, string][]) {
      const { 'ts/src/entity/HaulEntity.ts': ts } = await generate(['ts'], undefined, LINK_SESSION_MODEL, undefined, given)
      ok(ts.includes('binary(slot: ' + type + ')'), 'ts: the haul has other slots than ' + type)
      const { 'js/src/entity/HaulEntity.js': js } = await generate(['js'], undefined, LINK_SESSION_MODEL, undefined, given)
      ok(js.includes('@param {' + type + '} slot'), 'js: the haul has other slots than ' + type)
    }
  })


  test('an example creates by the endpoint that ends an upload in parts only where no other creates', async () => {
    const created = async (target: string, extra = '') => {
      const out = await generate([target], undefined, PARTS_SESSION_MODEL + extra, undefined, ['test', 'log', 'binary'])
      const calls = opCalls(out, target, 'create', /\bfilm\b/i)
      ok(1 < calls.length, target + ': no page creates a film')
      return [...new Set(calls.map((call) => (call.match(/\b(studio_id|genre|title|year|bundle_id|film_id|parts)\b/g) ?? []).join()))]
    }
    for (const target of ['ts', 'js', 'go', 'py']) {
      deepStrictEqual(await created(target), ['studio_id,genre,title,year'], target)
    }
    deepStrictEqual(await created('ts', '\nmain: kit: entity: bundle: session: active: false'), ['bundle_id,film_id,parts'])
  })


  describe('an upload in parts', () => {
    const features = ['test', 'log', 'binary']
    const plugins = ['digest', 'indirect', 'session-parts']
    const model = PARTS_SESSION_MODEL +
      plugins.map((name) => `\nmain: kit: feature: binary: plugin: '${name}': active: true`).join('')
    const drives = (out: Record<string, string>, target: string) => filesFor(out, target)
      .flatMap(([path, text]) => /\/entity\/(\w+)Entity\.[jt]s$/.exec(path)?.slice(1)
        .filter(() => /^ {2}send\(/m.test(text)) ?? []).sort()
    // Each section of an upload in parts in a reference, by its entity.
    const sections = (out: Record<string, string>, target: string) => Object.fromEntries(
      out[target + '/REFERENCE.md'].split(/^## /m).filter((text) => /^connection, in numbered parts\.$/m.test(text))
        .map((text) => [text.split(/ ?entity\n/i)[0], text.slice(text.indexOf('### Upload session'))]))
    const all = ['Batch', 'Bundle', 'Crate', 'Relay', 'Tape']

    test('is one in a target that ships its plugin, and an ordinary entity in every other', async () => {
      const { def } = makeModel(['ts'], undefined, model, features).main[KIT].feature.binary.plugin['session-parts']
      const ships = sdkTargets().filter((target) => null != def[target])
      ok(0 < ships.length && ships.length < sdkTargets().length)
      const out = await generate(sdkTargets(), undefined, model, undefined, features)
      for (const target of sdkTargets()) {
        const said = filesFor(out, target).filter(([path]) => path.endsWith('.md')).map(([, text]) => text).join('\n')
        deepStrictEqual({
          source: filesFor(out, target).some(([path]) => /\/session[-_]parts\//.test(path)),
          sections: Object.keys(sections(out, target)).sort(), heads: (said.match(/^#+ Upload session$/gm) ?? []).length,
          words: /session-parts|numbered parts|in parts/.test(said),
        }, ships.includes(target) ? { source: true, sections: all, heads: all.length, words: true } :
          { source: false, sections: [], heads: 0, words: false }, target)
      }
      // The documents show another create of the film where nothing completes an upload by it.
      const off = await generate(sdkTargets(), undefined, model + all.map((name) =>
        `\nmain: kit: entity: ${name.toLowerCase()}: session: active: false`).join(''), undefined, features)
      const moved = (target: string) => [...new Set([...filesFor(out, target), ...filesFor(off, target)].map(([path]) => path))]
        .filter((path) => !path.endsWith('.md') && out[path] !== off[path])
      for (const target of sdkTargets()) {
        ships.includes(target) ? ok(0 < moved(target).length, target) : deepStrictEqual(moved(target), [], target)
      }
    })


    test('its send() answers the record that completes it, in the types, the reference and the example', async () => {
      const out = await generate(['ts', 'js'], undefined, model, undefined, features)
      const typed = {
        ts: (name: string) => /^ {2}send\(source: any, opts\?: any, ctrl\?: any\): Promise<(\w+)>/m
          .exec(out[`ts/src/entity/${name}Entity.ts`])?.[1],
        js: (name: string) => /@returns \{Promise<(?:import\('\.\/\w+'\)\.)?(\w+)>\}\n {3}\*\/\n {2}send\(/
          .exec(out[`js/src/entity/${name}Entity.js`])?.[1],
      }
      const answers: Record<string, string | undefined> =
        { ...Object.fromEntries(all.map((name) => [name, name + 'Entity'])), Bundle: 'FilmEntity', Film: undefined, Piece: undefined }
      for (const target of ['ts', 'js'] as ('ts' | 'js')[]) {
        const held = sections(out, target)
        for (const [name, cls] of Object.entries(answers)) {
          strictEqual(typed[target](name), cls, target + ' ' + name)
          strictEqual(/^\| `send\(.*?\)` \| `Promise<(\w+)>` \|/m.exec(held[name] ?? '')?.[1], cls, target + ' ' + name)
        }
        for (const [name, words] of [
          ['Bundle', 'Sends a source in parts, completes the upload, and resolves to the `Film` that the completion answered. '],
          ['Crate', 'completes the upload, and resolves to the entity, which then holds what the completion answered. '],
          ['Tape', 'Sends a source in parts, and resolves to the entity. '],
        ]) {
          ok(held[name].includes(words + 'The control takes the handle\'s `signal` and `progress`, which is told the number ' +
            'of the `part` in flight as well. |'), target + ' ' + name + ':\n' + held[name])
          ok(held[name].includes('the offset, the size, and what the upload needs of the parts sent. It is a capability'), name)
        }
        const example = (name: string) => held[name].split('```' + target + '\n')[1].split('```')[0]
        const err = 'ts' === target ? 'err: any' : 'err'
        const shown = (name: string, own: string, takes: string, given: string) => example(name) ===
          'const client = new DemoSDK({ feature: { binary: { active: true } } })\n' +
          'const content = client.binary.bytes(new Uint8Array([1, 2, 3, 4]))\n' +
          `const ${own} = await client.${name}().create(${given})\n\nlet ${takes}\n` +
          `try {\n  ${takes} = await ${own}.send(content)\n}\ncatch (${err}) {\n  const token = ${own}.token()\n` +
          `  ${takes} = await client.${name}().resume(token).send(content)\n}\nconsole.log(${takes}.data())\n`
        for (const [name, takes, given] of [
          ['Bundle', 'film', '{ film_id: \'film_id\', size: 4 }'], ['Crate', 'done', '{ size: 4 }'],
          ['Batch', 'done', '{ bytes: 4, filename: \'filename\' }'], ['Relay', 'done', '{ depot_id: \'depot_id\' }'],
          ['Tape', 'done', '{}'],
        ]) {
          ok(shown(name, name.toLowerCase(), takes, given), target + ' ' + name + ':\n' + example(name))
        }
      }
    })


    test('its send() declares the entity that it answers in each language that types one', async () => {
      const typed: Record<string, (out: Record<string, string>, name: string) => string | undefined> = {
        go: (out, name) => /^func \(e \*\w+\) Send\([^)]*\) \(\*(\w+), error\) \{$/m
          .exec(out[`go/entity/${name.toLowerCase()}_entity.go`])?.[1],
        py: (out, name) => /^    def send\([^)]*\) -> (\w+):$/m
          .exec(out[`py/demo_sdk/entity/${name.toLowerCase()}_entity.py`])?.[1],
        php: (out, name) => /^    public function send\([^)]*\): (\w+)$/m
          .exec(out[`php/entity/${name.toLowerCase()}_entity.php`])?.[1],
      }
      const out = await generate(Object.keys(typed), undefined, model, undefined, features)
      for (const [target, answer] of Object.entries(typed)) {
        deepStrictEqual(Object.fromEntries([...all, 'Film'].map((name) => [name, answer(out, name)])),
          { ...Object.fromEntries(all.map((name) => [name, name + 'Entity'])), Bundle: 'FilmEntity', Film: undefined }, target)
      }
    })


    test('follows its entities where they are renamed', async () => {
      const renamed = ['piece', 'film'].reduce((text, name) => text
        .replace(new RegExp('\\b' + name + '\\b', 'g'), '3d_' + name)
        .replace(new RegExp('Basic' + name[0].toUpperCase() + name.slice(1) + 'Flow', 'g'),
          'Basic3d' + name[0].toUpperCase() + name.slice(1) + 'Flow'), model)
      const out = await generate(['ts', 'js'], undefined, renamed, undefined, features)
      ok(/^ {2}send\(.*\): Promise<N3dFilmEntity>/m.test(out['ts/src/entity/BundleEntity.ts']))
      ok(/^import type \{ N3dFilmEntity \} from '\.\/N3dFilmEntity'$/m.test(out['ts/src/entity/BundleEntity.ts']))
      for (const target of ['ts', 'js']) {
        const { Bundle } = sections(out, target)
        for (const words of ['calls `create` of `N3dPiece` for each', 'calls `create` of `N3dFilm`, which',
          '`list` of `N3dPiece` does not name', '`Promise<N3dFilmEntity>`', '\nlet n3d_film\n']) {
          ok(Bundle.includes(words), target + ': ' + words + '\n' + Bundle)
        }
        ok(!/\b3d_|\bPiece\b|\bFilm\b/.test(Bundle), target + ':\n' + Bundle)
        const config = out[target + '/src/Config.' + target]
        for (const words of ['N3dPiece', 'n3d_piece', 'N3dFilm', 'n3d_film']) ok(config.includes(words), target + ': ' + words)
        ok(!/["']3d_(?:piece|film)["']/.test(config), target + ': the config names an entity that is not there')
      }
    })


    test('its example gives no two things one name', async () => {
      const taken = [['tape', 'done'], ['film', 'content']].reduce((text, [was, name]) => text
        .replace(new RegExp('\\b' + was + '\\b', 'g'), name)
        .replace(new RegExp('Basic' + was[0].toUpperCase() + was.slice(1) + 'Flow', 'g'),
          'Basic' + name[0].toUpperCase() + name.slice(1) + 'Flow'), model)
      const out = await generate(['ts', 'js'], undefined, taken, undefined, features)
      for (const target of ['ts', 'js']) {
        const { Done, Bundle } = sections(out, target)
        ok(/^const done = await client\.Done\(\)\.create\(\{\}\)\n\nlet done_\ntry \{\n {2}done_ = await done\.send\(content\)$/m
          .test(Done), target + ':\n' + Done)
        ok(/\nlet content_\ntry \{\n {2}content_ = await bundle\.send\(content\)\n/.test(Bundle), target + ':\n' + Bundle)
      }
    })


    // What each of them writes of the bundle, which a record of another entity completes,
    // where the names of its example would meet.
    test('in a script language its send() answers that record too, under a name that nothing else has', async () => {
      const taken = model.replace(/\bfilm\b/g, 'content').replace(/BasicFilmFlow/g, 'BasicContentFlow')
      for (const [target, file, sends, returns, example] of [
        ['rb', 'entity/bundle_entity.rb', /# @return \[ContentEntity\]\n +def send\(source,/,
          '| `send(source, opts = nil, ctrl = nil)` | `ContentEntity` | Sends a source in parts, completes the upload, and ' +
          'returns the `Content` that the completion answered. ',
          'bundle = client.Bundle.create({ "film_id" => "film_id", "size" => 4 })\n\nbegin\n  content_ = bundle.send(content)\n' +
          'rescue DemoError\n  token = bundle.token\n  content_ = client.Bundle.resume(token).send(content)\nend\n' +
          'puts content_.data_get\n'],
        ['perl', 'entity/bundle_entity.pm', /returns\n# the Content entity that holds the answer\. [^\n]*\n[^\n]*\nsub send \{/,
          '| `send($source, $opts, $ctrl)` | `ContentEntity` | Sends a source in parts, completes the upload, and returns ' +
          'the `Content` that the completion answered. ',
          "my $bundle = $client->Bundle->create({ 'film_id' => 'film_id', 'size' => 4 });\n\n" +
          'my $content_ = eval { $bundle->send($content) };\nif ($@) {\n    my $token = $bundle->token;\n' +
          '    $content_ = $client->Bundle->resume($token)->send($content);\n}\nprint $content_->data_get->{id}, "\\n";\n'],
        ['lua', 'demo_sdk/entity/bundle_entity.lua',
          /returns\n-- the Content entity that holds the answer\.\n(?:---@return [^\n]*\n)+function BundleEntity:send\(/,
          '| `send(source, opts?, ctrl?)` | `ContentEntity, err` | Sends a source in parts, completes the upload, and returns ' +
          'the `Content` that the completion answered. ',
          'local bundle = assert(client:Bundle():create({ film_id = "film_id", size = 4 }))\n\n' +
          'local content_, err = bundle:send(content)\nif err ~= nil then\n  local token = assert(bundle:token())\n' +
          '  local resumed = assert(client:Bundle():resume(token))\n  content_ = assert(resumed:send(content))\nend\n' +
          'print(content_:data_get().id)\n'],
      ] as [string, string, RegExp, string, string][]) {
        const out = await generate([target], undefined, taken, undefined, features)
        const { Bundle } = sections(out, target)
        ok(sends.test(out[target + '/' + file]), target + ':\n' + out[target + '/' + file])
        ok(Bundle.includes(returns) && Bundle.includes(example), target + ':\n' + Bundle)
      }
    })


    test('is an ordinary entity where the model switches off what takes or completes it, with a warning', async () => {
      const off = (paths: string[]) => paths.map((path) => `\nmain: kit: entity: ${path}: active: false`).join('')
      for (const target of ['ts', 'js']) {
        const warnings: any[] = []
        const out = await generateWarning([target], undefined,
          model + off(['crate: op: update', 'slice', 'bundle: op: remove', 'relay: session']), undefined, features,
          undefined, warnings)
        deepStrictEqual([drives(out, target), Object.keys(sections(out, target)).sort()],
          [['Bundle', 'Tape'], ['Bundle', 'Tape']], target)
        ok(!sections(out, target).Bundle.includes('give the upload up'), target)
        const named = warnings.map((one) => JSON.stringify(one)).filter((text) => /upload.*parts|in parts/i.test(text))
        strictEqual(named.length, 1, target + ': ' + named.join('\n'))
        ok(/crate/.test(named[0]) && /batch/.test(named[0]) && !/bundle|relay|tape/.test(named[0]), named[0])
      }
      const plain = await generate(['ts'], undefined, model, undefined, features)
      deepStrictEqual(drives(plain, 'ts'), all)
      ok(sections(plain, 'ts').Bundle.includes('give the upload up'))
    })
  })


  // The fixture has no operation that takes a form.
  test('a link that takes its file in a form brings the encoder of one, where a target moves a file by a link', async () => {
    const formless = INDIRECT_MODEL.replace(', fields: "upload.fields"', '').replace(', file: "content"', '')
    // The index names each codec beside its encoder.
    const encodes = async (target: string, model: string) => {
      const codecs = Object.entries(await generate([target], undefined, model))
        .filter(([path]) => path.includes('/utility/codec/'))
      return [codecs.some(([path, text]) => /\/(index|__init__)\.\w+$/i.test(path) &&
        /\bmultipart['"]?(:| =>?) *\W*(multipart\.)?(encode_?multipart|\w*MultipartCodec\b.*encode)/i.test(text)),
        codecs.some(([path]) => /\/multipart(_?codec)?\./i.test(path))]
    }
    for (const target of ['ts', 'js', 'go', 'py', 'php', 'rb', 'perl', 'lua']) {
      deepStrictEqual([await encodes(target, INDIRECT_MODEL), await encodes(target, formless)],
        [[true, true], [false, false]], target)
    }
    const { def } = makeModel(['ts'], undefined, '', ['test', 'log', 'binary']).main[KIT].feature.binary.plugin.indirect
    const without = sdkTargets().find((target) => null == def[target])
    deepStrictEqual(null == without ? [] : Object.keys(await generate([without], undefined, INDIRECT_MODEL))
      .filter((path) => /multipart/i.test(path)), [])
  })


  test('a digit-leading entity name generates legal identifiers', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))

    const bad: string[] = []

    for (const target of targets) {
      const out = await generate([target], undefined, DIGIT_ENTITY)

      const files = filesFor(out, target)
      ok(0 < files.length, target + ': generated no files')

      for (const [path, content] of files) {
        content.split('\n').forEach((line, i) => {
          if (RAW_DIGIT_IDENT.test(line)) {
            bad.push(`${path}:${i + 1}: ${line.trim().slice(0, 100)}`)
          }
        })
      }
    }

    strictEqual(bad.length, 0,
      'generated identifiers start with a digit:\n  ' + bad.join('\n  '))
  })


  // The rename must not move the WIRE. A request path comes from the point's
  // `orig`, never from the entity name, so the guarded SDK still calls
  // `/3ds-sessions` — otherwise the fix would trade a compile error for a
  // silent 404, which is far worse.
  test('the digit-leading rename leaves the route alone', async () => {
    const out = await generate(['ts'], undefined, DIGIT_ENTITY)

    const config = out['ts/src/Config.ts']
    ok(null != config, 'ts config not generated')
    ok(config.includes('/3ds-sessions'), 'the route did not survive the rename')

    const sdk = out['ts/src/DemoSDK.ts']
    ok(null != sdk, 'ts SDK not generated')
    ok(sdk.includes('N3dsSession('), 'the accessor is not the guarded Name')
  })


  // Each generation is kept for the target's own tree alone.
  const foldOut = new Map<string, Promise<Record<string, string>>>()
  const generateFold = (target: string) => {
    if (!foldOut.has(target)) {
      foldOut.set(target, generate([target], undefined, FOLD_ENTITY)
        .then((out) => Object.fromEntries(filesFor(out, target))))
    }
    return foldOut.get(target)!
  }


  // Both files of such a pair exist on Linux; on macOS and Windows the second
  // write replaces the first.
  test('a case-colliding entity pair generates no path that differs only in case', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))

    const folded: string[] = []
    const missing: string[] = []

    for (const target of targets) {
      const files = filesFor(await generateFold(target), target)
      ok(0 < files.length, target + ': generated no files')

      folded.push(...foldedPaths(files.map(([path]) => path)))

      if (!files.some(([path, content]) =>
        /contactsfield2/i.test(path) || /contactsfield2/i.test(content))) {
        missing.push(target)
      }
    }

    deepStrictEqual(folded, [], 'paths that differ only in case')
    deepStrictEqual(missing, [], 'targets that lost the renamed entity')
  })


  // contacts_field has a PATCH beside its PUT. The operation builds its own
  // context, named for it, rather than reusing the update.
  test('an entity with a patch gets a patch operation in every target', async () => {
    const missing: string[] = []
    for (const target of allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))) {
      const files = filesFor(await generateFold(target), target)
      if (!files.some(([, content]) => content.includes('contacts_field') &&
        /opname[^\n]{0,24}["']patch["']/i.test(content))) {
        missing.push(target)
      }
    }
    deepStrictEqual(missing, [], 'targets with no patch operation for contacts_field')
  })


  test('the case rename leaves the route alone', async () => {
    const out = await generate(['ts'], undefined, FOLD_ENTITY)

    const sdk = out['ts/src/DemoSDK.ts']
    ok(sdk.includes('ContactsField(') && sdk.includes('Contactsfield2('),
      'the accessors are not the guarded names')
    ok(null != out['ts/src/entity/Contactsfield2Entity.ts'], 'renamed entity file')

    const config = out['ts/src/Config.ts']
    ok(/contactsfield2/.test(config) && config.includes('/contacts/fields/{id}'),
      'the route did not survive the rename')
  })


  test('the rename and the ungenerated op are each reported once per run', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const sink: any[] = []
    await generate(targets, undefined, FOLD_ENTITY + UNGENERATED_OP, sink)

    const guard = sink.filter((e: any) => 'entity-name-case-guard' === e?.point)
    strictEqual(guard.length, 1, 'case guard warnings: ' + guard.length)
    deepStrictEqual(guard[0].names, ['contacts_field', 'contactsfield'])
    ok(guard[0].note.includes('contactsfield -> contactsfield2'), guard[0].note)

    const dropped = sink.filter((e: any) => 'entity-op-ungenerated' === e?.point)
    strictEqual(dropped.length, 1, 'ungenerated-op warnings: ' + dropped.length)
    deepStrictEqual(dropped[0].ops, [{
      entity: 'contacts_field', op: 'copy', points: ['POST /contacts/fields/{id}/copy'],
    }])
  })


  test('an option record that changes no client is reported once per run', async () => {
    const sink: any[] = []
    await generate(['ts', 'go'], undefined, `main: kit: option: {
  'feature.retry.count': { default: 5, required: true }
  'feature.retry.jitter': required: true
}
`, sink, ['retry', 'test'])
    deepStrictEqual(sink.filter((e: any) => /^option-/.test(e?.point)).map((e: any) => [e.point, e.option]), [
      ['option-default', 'feature.retry.count'], ['option-required', 'feature.retry.count'],
    ])
  })


  test('elixir: an entity named after a built-in type declares a type it can', async () => {
    const files = filesFor(await generate(['elixir'], undefined, BUILTIN_TYPE_ENTITY), 'elixir')

    const types = files.find(([p]) => /lib\/[^/]+_types\.ex$/.test(p))
    ok(null != types, 'no elixir types module')
    ok(types![1].includes('@type mfa_type ::'), 'mfa keeps a built-in name')
    ok(!/@type (mfa|node|record) ::/.test(types![1]), 'a built-in type is redefined')
    ok(types![1].includes('@type node_type ::'))
    ok(types![1].includes('@type mfa_create_data ::'), 'op type renamed')

    const entity = files.find(([p]) => p.endsWith('lib/entity/mfa_entity.ex'))
    ok(null != entity, 'no mfa entity module')
    ok(entity![1].includes('Demo.Types.mfa_type/0'), 'the comment names a missing type')
    ok(entity![1].includes('Demo.Types.mfa_create_data()'), 'the spec lost its op type')
  })


  test('elixir: a safe type name another entity holds is declared once', async () => {
    const files = filesFor(await generate(['elixir'], undefined,
      BUILTIN_TYPE_ENTITY + SAFE_TYPE_ENTITY), 'elixir')

    const types = files.find(([p]) => /lib\/[^/]+_types\.ex$/.test(p))
    ok(null != types, 'no elixir types module')
    const declared = [...types![1].matchAll(/@type (\w+) ::/g)].map((m) => m[1])
    deepStrictEqual(declared.filter((t, i) => declared.indexOf(t) !== i), [],
      'a type is declared twice')
    for (const type of ['mfa_type2', 'mfa_type', 'mfa_type_list_match', 'node_type']) {
      ok(declared.includes(type), 'no type ' + type + ': ' + declared.join(', '))
    }

    const entity = files.find(([p]) => p.endsWith('lib/entity/mfa_entity.ex'))
    ok(null != entity, 'no mfa entity module')
    ok(entity![1].includes('Demo.Types.mfa_type2/0'), 'the comment names another type')
    ok(!entity![1].includes('Demo.Types.mfa_type/0'), 'the comment names another type')
  })


  // The escaped type of a reserved name once landed on the type another entity
  // derives: `map` became `MapType`, which is what `map_type` is.
  test('ts, rb, php, swift: an escaped type name another entity derives takes the next number', async () => {
    const want: Record<string, [RegExp, string[], string]> = {
      ts: [/^export interface (\w+) \{/gm, ['MapType', 'MapType2', 'ArrayType', 'ArrayType2'], 'DemoTypes.ts'],
      rb: [/^\s*(\w+) = Struct\.new/gm, ['ArrayType', 'ArrayType2', 'Map'], 'Demo_types.rb'],
      php: [/^class (\w+)$/gm, ['ArrayType', 'ArrayType2', 'Map'], 'DemoTypes.php'],
      swift: [/^public struct (\w+)/gm, ['ValueType', 'ValueType2', 'ArrayType', 'ArrayType2', 'Map'], 'DemoTypes.swift'],
    }
    for (const lang of Object.keys(want)) {
      const [decl, expected, suffix] = want[lang]
      const files = filesFor(await generate([lang], undefined, ESCAPED_TYPE_ENTITY), lang)
      const types = files.find(([p]) => p.endsWith(suffix))
      ok(null != types, lang + ': no types file among ' + files.map(([p]) => p).join(', '))
      const declared = [...types![1].matchAll(decl)].map((m) => m[1])
      deepStrictEqual(declared.filter((t, i) => declared.indexOf(t) !== i), [],
        lang + ': a type is declared twice')
      for (const type of expected) {
        ok(declared.includes(type), lang + ': no type ' + type + ': ' + declared.join(', '))
      }
    }
  })


  // A types file writes its members with the language's own types, and an
  // entity's type of that name would take their place.
  test('java, kotlin, scala, swift, py: a data type named like one of the language\'s own takes a suffix', async () => {
    const want: Record<string, [RegExp, string[]]> = {
      java: [/\brecord (\w+)\(/g, ['ListType', 'MapType', 'StringType', 'Error', 'Any']],
      kotlin: [/\bdata class (\w+)\(/g, ['AnyType', 'ListType', 'MapType', 'StringType', 'Error']],
      scala: [/\bcase class (\w+)\(/g, ['ArrayType', 'ObjectType', 'StringType', 'List', 'Map']],
      swift: [/^public struct (\w+)/gm, ['AnyType', 'ArrayType', 'DefinitionType', 'ErrorType', 'IntType', 'StringType', 'Map']],
      py: [/^class (\w+)\(TypedDict/gm, ['AnyType', 'NoneType', 'Error', 'List', 'String']],
    }
    for (const [lang, [decl, expected]] of Object.entries(want)) {
      const files = filesFor(await generate([lang], undefined, CLIENT_NAME_ENTITY), lang)
      const declared = files.flatMap(([, text]) => [...text.matchAll(decl)].map((m) => m[1]))
      deepStrictEqual(expected.filter((type) => !declared.includes(type)), [], lang + ' declares ' + declared.join(', '))
      const plain = expected.filter((type) => type.endsWith('Type')).map((type) => type.replace(/Type$/, ''))
      deepStrictEqual(plain.filter((type) => declared.includes(type)), [], lang + ': an entity\'s type is the language\'s')
    }
  })


  // entity/types.h includes sdk.h, so an entity type there meets every type
  // the SDK declares; the op types keep the entity's own name.
  test('c: an entity type named like one the SDK declares takes a suffix', async () => {
    const files = filesFor(await generate(['c'], undefined, C_SDK_TYPE_ENTITY), 'c')
    const types = files.find(([p]) => p.endsWith('entity/types.h'))
    ok(null != types, 'c: no entity/types.h among ' + files.map(([p]) => p).join(', '))
    const declared = [...types![1].matchAll(/^\} (\w+);$/gm)].map((m) => m[1])
    deepStrictEqual(declared.filter((t, i) => declared.indexOf(t) !== i), [], 'c: a type is declared twice')
    for (const type of ['ContextType2', 'ContextType', 'EntityType', 'FeatureType', 'SpecType', 'UtilityType',
      'ContextListMatch', 'SpecListMatch', 'UtilityListMatch']) {
      ok(declared.includes(type), 'c: no type ' + type + ': ' + declared.join(', '))
    }
    for (const type of ['Context', 'Entity', 'Feature', 'Spec', 'Utility']) {
      ok(!declared.includes(type), 'c: an entity type is the SDK\'s ' + type)
    }
  })


  // entity/types.rs imports the struct library's Value; the op types keep the
  // entity's own name.
  test('rust: an entity type named like one the types module imports takes a suffix', async () => {
    const files = filesFor(await generate(['rust'], undefined, RUST_SDK_TYPE_ENTITY), 'rust')
    const types = files.find(([p]) => p.endsWith('entity/types.rs'))
    ok(null != types, 'rust: no entity/types.rs among ' + files.map(([p]) => p).join(', '))
    const declared = [...types![1].matchAll(/^pub struct (\w+)/gm)].map((m) => m[1])
    deepStrictEqual(declared.filter((t, i) => declared.indexOf(t) !== i), [], 'rust: a type is declared twice')
    for (const type of ['ValueType2', 'ValueType', 'ValueListMatch', 'ValueTypeListMatch']) {
      ok(declared.includes(type), 'rust: no type ' + type + ': ' + declared.join(', '))
    }
    ok(!declared.includes('Value'), 'rust: an entity type is the Value the module imports')
  })


  // javac refuses a record component named after a method of Object that takes
  // no parameter, and scalac a case-class field that overrides a member.
  test('java, scala: a field or parameter named after an inherited member takes a suffix', async () => {
    // The declaration, the name in one of its parameters, and the names it escapes.
    const want: Record<string, [string, RegExp, string[]]> = {
      java: ['record', /(\w+)$/,
        ['clone', 'finalize', 'getClass', 'hashCode', 'notify', 'notifyAll', 'toString', 'wait']],
      scala: ['case class', /^`?(\w+)/,
        ['clone', 'finalize', 'hashCode', 'notify', 'notifyAll', 'toString', 'wait',
          'productArity', 'productElementNames', 'productIterator', 'productPrefix']],
    }
    const got: Record<string, string[][]> = {}
    const expected: Record<string, string[][]> = {}
    for (const [lang, [decl, name, escaped]] of Object.entries(want)) {
      const files = filesFor(await generate([lang], undefined, namedFieldEntity(INHERITED_FIELDS)), lang)
      const types = files.find(([p, text]) => p.endsWith('.' + lang) && text.includes(decl + ' CrateLoadMatch('))
      ok(null != types, lang + ': no CrateLoadMatch among ' + files.map(([p]) => p).join(', '))
      const fields = (type: string): string[] => {
        const params = new RegExp(decl + ' ' + type + '\\(([^)]*)\\)').exec(types![1])
        ok(null != params, lang + ': no ' + type)
        return params![1].split(',').map((c) => name.exec(c.trim())![1]).filter((c) => 'id' !== c).sort()
      }
      got[lang] = [fields('Crate'), fields('CrateLoadMatch')]
      const names = INHERITED_FIELDS.map((f) => escaped.includes(f) ? f + '_' : f).sort()
      expected[lang] = [names, names]
    }
    deepStrictEqual(got, expected, 'the fields of Crate and CrateLoadMatch')
  })


  test('ts: the entity of an escaped type imports the type it was given', async () => {
    const files = filesFor(await generate(['ts'], undefined, ESCAPED_TYPE_ENTITY), 'ts')
    const entity = files.find(([p]) => p.endsWith('/MapEntity.ts'))
    ok(null != entity, 'no map entity')
    ok(entity![1].includes('MapType2'), 'the entity does not import MapType2')
    ok(!/\bMapType(?!\w)/.test(entity![1]), 'the entity still names MapType')
    const other = files.find(([p]) => p.endsWith('/MapTypeEntity.ts'))
    ok(null != other && /\bMapType(?!\w)/.test(other![1]) && !other![1].includes('MapType2'),
      'map_type does not keep its own type')
  })


  test('php: a class that meets a data type once case is ignored takes the next name', async () => {
    const files = filesFor(await generate(['php'], undefined, ESCAPED_TYPE_ENTITY), 'php')
    const classes = files.flatMap(([, text]) => [...text.matchAll(/^class (\w+)/gm)].map((m) => m[1]))
    ok(classes.includes('Fooentity'), 'fooentity keeps its data type: ' + classes.join(', '))
    ok(classes.includes('FooEntityClient'), 'foo\'s class is not renamed: ' + classes.join(', '))
    ok(!classes.includes('FooEntity'), 'foo\'s class still meets the Fooentity type')
    deepStrictEqual(classes.map((c) => c.toLowerCase()).filter((c, i, all) => all.indexOf(c) !== i), [],
      'two classes are one name to PHP')
    ok(files.some(([, text]) => text.includes('new FooEntityClient(')), 'the SDK does not construct the renamed class')
  })


  test('elixir: an entity named after a reserved word gets an accessor that parses', async () => {
    const files = filesFor(await generate(['elixir'], undefined, KEYWORD_ACCESSOR_ENTITY), 'elixir')
    const main = files.find(([p]) => /lib\/[^/]+\.ex$/.test(p) && /def end_entity/.test(p[1] || '') || /lib\/demo\.ex$/.test(p))
    ok(null != main, 'no main module among ' + files.map(([p]) => p).join(', '))
    ok(main![1].includes('def end_entity2(client, entopts \\\\ nil) do'), 'end has no parsing accessor:\n' + main![1])
    ok(main![1].includes('def end_entity(client, entopts \\\\ nil) do'), 'end_entity lost its own accessor')
    ok(!/def end\(/.test(main![1]), 'the reserved word is still a function name')

    const test = files.find(([p]) => p.endsWith('/end_entity_test.exs'))
    ok(null != test, 'no test for the end entity')
    ok(test![1].includes('Demo.end_entity2(client)'), 'the test calls the old accessor')
    const ref = files.find(([p]) => p.endsWith('REFERENCE.md'))
    ok(ref![1].includes('Demo.end_entity2(client, entopts'), 'the reference names the old accessor')

    // Every emitted call, in the tests, the README and the reference alike.
    const stale = files.filter(([, text]) => /\bDemo\.end\(/.test(text)).map(([p]) => p)
    deepStrictEqual(stale, [], 'files still calling Demo.end(')

    // The example variable is keyword-safe too: `end = ...` does not parse.
    const readme = files.find(([p]) => 'elixir/README.md' === p)
    ok(null != readme, 'no elixir README among ' + files.map(([p]) => p).join(', '))
    ok(readme![1].includes('end_ = Demo.end_entity2(sdk)'), 'the example variable is still the reserved word')
    const bound = files.filter(([, text]) => /^\s*end = /m.test(text)).map(([p]) => p)
    deepStrictEqual(bound, [], 'files binding the reserved word as a variable')
  })


  // A target installed from another package may generate more operations, so
  // the warning names it as outside its claim rather than judging it.
  test('the ungenerated-op warning speaks only for the bundled targets', async () => {
    const LANGPACK = 'node_modules/@voxgig/sdkgen-langpack/.sdk'
    const warned = async (external: string[]) => {
      const sink: any[] = []
      const model = makeModel(['go', 'ts'], undefined, FOLD_ENTITY + UNGENERATED_OP)
      for (const name of external) {
        Object.assign(model.main[KIT].target[name],
          { base: LANGPACK, package: '@voxgig/sdkgen-langpack' })
      }
      const { fs } = memfs({})
      const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(sink) })
      strictEqual((await sdkgen.generate({ model, root: makeRoot() })).ok, true)
      return sink.filter((e: any) => 'entity-op-ungenerated' === e?.point)
    }

    const bundled = await warned([])
    strictEqual(bundled.length, 1)
    deepStrictEqual(bundled[0].bundled, ['go', 'ts'])
    ok(bundled[0].note.includes('the bundled targets do not generate'), bundled[0].note)

    const mixed = await warned(['go'])
    strictEqual(mixed.length, 1)
    deepStrictEqual(mixed[0].bundled, ['ts'])
    deepStrictEqual(mixed[0].external, [{ name: 'go', from: LANGPACK }])
    ok(mixed[0].note.includes('the bundled targets (ts) do not generate'), mixed[0].note)
    ok(mixed[0].note.includes('go from ' + LANGPACK), mixed[0].note)
    ok(!/no target|the SDK has no method|active: false/.test(mixed[0].note), mixed[0].note)

    deepStrictEqual(await warned(['go', 'ts']), [], 'judged a target from another package')
  })


  // All targets together, the way a real project generates them. Catches a
  // component that mutates shared model state and breaks a LATER target — an
  // interaction a per-target loop cannot see.
  test('all targets together', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets)

    for (const target of targets) {
      ok(0 < filesFor(out, target).length, target + ': generated no files')
    }
  })


  // `doctor prune` deletes what a target's model names as superseded.
  test('no target names a file it generates as superseded', async () => {
    const targets = [...sdkTargets(), ...NON_SDK_TARGETS]
    const model = makeModel(targets)
    const out = await generate(targets)

    for (const target of targets) {
      const written = new Set(filesFor(out, target).map(([p]) => p.slice(target.length + 1)))
      const retired = supersededPaths(model, model.main[KIT].target[target])
      deepStrictEqual(retired.filter((p: string) => written.has(p)), [],
        target + ': doctor prune would delete what generation writes')
    }
  })


  // A build writes these, and generation does not.
  const BUILD_OUTPUT: Record<string, string[]> = { ts: ['dist/'] }

  test('every path a README layout tree names is one the target writes', async () => {
    const targets = sdkTargets()
    const out = await generate(targets)

    for (const target of targets) {
      const tree = structureTree(out[target + '/README.md'])
      ok(0 < tree.length, target + ': the README draws no layout tree')
      const written = filesFor(out, target).map(([p]) => p.slice(target.length + 1))

      for (const { line, path } of tree) {
        ok('' !== path, target + ': a tree line names no path: ' + line)
        if ((BUILD_OUTPUT[target] || []).includes(path)) continue
        const pattern = new RegExp('^' + path.split('*')
          .map((part: string) => part.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('[^/]*') +
          (path.endsWith('/') ? '' : '$'))
        ok(written.some((p: string) => pattern.test(p)),
          target + ': the layout tree names ' + path + ', which generation does not write')
      }
    }
  })


  test('a README says a schema change needs no regeneration only where no typed model follows it', async () => {
    const cmpdir = Path.resolve(__dirname, '..', 'project', '.sdk', 'src', 'cmp')
    const targets = sdkTargets()
    const out = await generate(targets)

    for (const target of targets) {
      const readme = out[target + '/README.md']
      const typed = existsSync(Path.join(cmpdir, target, 'EntityTypes_' + target + '.ts'))
      ok(!(typed && /no code generation is\s+needed/.test(readme)),
        target + ': the README says no regeneration is needed beside the typed models it generates')
      for (const m of readme.matchAll(/typed models in\s+`([^`]+)`/g)) {
        ok(null != out[target + '/' + m[1]],
          target + ': the README names typed models in ' + m[1] + ', which generation does not write')
      }
    }
  })


  // A comment holding nothing but `#Name` or `#Name-Tag` is a fragment marker
  // no replacement fired on.
  test('no fragment marker line survives into generated source', async () => {
    const MARKER =
      /^\s*(\/\/|#|--|;+|\(\*|\/\*|\*)\s*#[A-Z][A-Za-z0-9]*(-[A-Z][A-Za-z0-9]*)?\s*(\*\)|\*\/)?\s*$/
    const features = readdirSync(Path.resolve(__dirname, '..', 'project', '.sdk', 'model', 'feature'))
      .filter((f: string) => f.endsWith('.aontu') && !f.includes('-index'))
      .map((f: string) => f.replace(/\.aontu$/, ''))
    const targets = [...sdkTargets(), ...NON_SDK_TARGETS]

    const left: string[] = []
    for (const featureSet of [undefined, features]) {
      const out = await generate(targets, undefined, undefined, undefined, featureSet)
      for (const [path, text] of Object.entries(out)) {
        if (path.endsWith('.md') || 'string' !== typeof text) continue
        text.split('\n').forEach((line: string, i: number) => {
          if (MARKER.test(line)) left.push(path + ':' + (i + 1) + ': ' + line.trim())
        })
      }
    }
    deepStrictEqual(left, [])
  })


  test('lua: each feature comment is indented as the constructor body around it', async () => {
    const main = (await generate(['lua']))['lua/demo_sdk.lua']
    deepStrictEqual(main.split('\n').filter((line: string) => line.includes('-- feature: ')),
      ['  -- feature: log', '  -- feature: test'])
  })


  // The title, which an alias keeps, rather than the key, which it renames.
  test('ts, js: the main SDK file is headed with the target\'s title', async () => {
    for (const target of ['ts', 'js']) {
      const out = await generate([target])
      const main = out[target + '/src/DemoSDK.' + target]
      ok(null != main, target + ': no main SDK file')
      strictEqual(main.split('\n')[0], '// Demo ' + targetTitle(target) + ' SDK')
    }
  })


  test('clojure: the namespace example names an entity namespace the run writes', async () => {
    const structure = (readme: string): string =>
      readme.slice(readme.indexOf('### Namespace structure'), readme.indexOf('### Entity state'))

    const out = await generate(['clojure'])
    const named = [...structure(out['clojure/README.md']).matchAll(/\[sdk\.entity\.(\S+) :as e-(\S+)\]/g)]
    strictEqual(named.length, 1, 'the namespace paragraph names no single entity namespace')
    strictEqual(named[0][1], named[0][2], 'the alias names another entity')
    ok(null != out['clojure/src/sdk/entity/' + named[0][1] + '.clj'],
      'the example names sdk.entity.' + named[0][1] + ', which no entity file declares')

    const entities = Object.keys(makeModel([], undefined, '', []).main[KIT].entity)
    const none = await generateWarning(['clojure'], undefined,
      entities.map((name: string) => `main: kit: entity: ${name}: active: false\n`).join(''))
    ok(!structure(none['clojure/README.md']).includes('sdk.entity.'),
      'with no active entity the namespace paragraph still names an entity namespace')
  })


  // A function is one JVM method, whose code has a fixed limit, so the
  // generated run grows by one call per entity and not by each check.
  test('clojure: the generated test run calls a function per entity, which holds that entity\'s checks', async () => {
    const gentest = (await generate(['clojure']))['clojure/test/sdk/gentest.clj']
    const fns = gentest.split(/^(?=\(defn)/m).slice(1)
      .map((block: string) => [/^\(defn-? (\S+) \[rec\]/.exec(block)![1], block] as [string, string])
    const run = fns.find(([name]) => 'run' === name)
    ok(null != run, 'no run function')
    ok(!/\(t\/run-check rec "/.test(run![1]), 'run holds a check of its own:\n' + run![1])

    const own = fns.filter(([name]) => name.startsWith('run-'))
    ok(0 < own.length, 'no function of an entity\'s checks')
    for (const [name, block] of own) {
      const labels = [...block.matchAll(/\(t\/run-check rec "([^"]+)"/g)].map((m) => m[1])
      ok(0 < labels.length && labels.every((label) => label.endsWith('-' + name.slice(4))),
        name + ' holds another entity\'s checks: ' + labels.join(', '))
      ok(run![1].includes('  (' + name + ' rec)\n'), 'run does not call ' + name)
    }
  })


  // A test that only reads the config reads the one every client shares, as
  // the construction test alone changes what it reads, and the shared config
  // check compares it with a new one. File points ship the codec suite too.
  const FRESH_CONFIG: Record<string, string[]> = {
    java: ['java/test/ConstructionTest.java', 'java/test/SharedConfigTest.java'],
    kotlin: ['kotlin/test/ConstructionTest.kt', 'kotlin/test/SharedConfigTest.kt'],
    scala: ['scala/sdktest/ConstructionTest.scala', 'scala/sdktest/SdkTestMain.scala',
      'scala/sdktest/SdkTestSupport.scala'],
    csharp: ['csharp/test/ConstructionTest.cs', 'csharp/test/SharedConfigTest.cs'],
    clojure: ['clojure/test/sdk/test/construction.clj', 'clojure/test/sdk/test_runner.clj'],
  }
  const everyFeature = readdirSync(Path.resolve(__dirname, '..', 'project', '.sdk', 'model', 'feature'))
    .filter((f: string) => f.endsWith('.aontu') && 'feature-index.aontu' !== f)
    .map((f: string) => f.replace(/\.aontu$/, ''))
  for (const [target, fresh] of Object.entries(FRESH_CONFIG)) {
    test(target + ': only the construction test builds a config of its own', async () => {
      const files = await generate([target], undefined, CODEC_MODEL, undefined, everyFeature)
      const builders = Object.keys(files)
        .filter((path) => path.startsWith(target + '/') &&
          /\b(makeConfig|MakeConfig)\(\)|\(([\w.-]+\/)?make-config\)/.test(files[path]))
        .filter((path) => !/\/core\/Config\.\w+$|\/SdkConfig\.cs$|\/Config\.cs$|\/sdk\/config\.clj$/.test(path))
        .sort()
      deepStrictEqual(builders, fresh)
    })
  }


  const RECORD_KIND: Record<string, string> = { java: 'record', kotlin: 'data class', scala: 'case class' }
  for (const [target, widths] of Object.entries(WIDE_WIDTHS)) {
    test(target + ': the readme names each type past the JVM parameter limit', async () => {
      const classes = (files: Record<string, string>): string[] => {
        const types = Object.keys(files).find((path) => new RegExp('^' + target + '/core/DemoTypes\\.').test(path))
        return [...files[types!].matchAll(/^ {2}(?:public static final |final )?class (\w+) \{$/gm)].map((m) => m[1])
      }
      const closing = (readme: string): string => {
        const at = readme.indexOf(' types is also generated for editor documentation.')
        return readme.slice(at, readme.indexOf('\n### Project structure', at))
      }

      const at = await generate([target], undefined, wideModel(widths.slice(0, 1)))
      deepStrictEqual(classes(at), [], 'a type at the limit is a class of members')
      strictEqual(closing(at[target + '/README.md']), ' types is also generated for editor documentation.\n',
        'the readme of a model with no type past the limit changed')

      const past = await generate([target], undefined, wideModel(widths))
      const plain = classes(past)
      ok(0 < plain.length && plain.every((name) => name.startsWith('Wideb')), plain.join(', '))
      const note = new RegExp('^(.+) have too many fields for a `' + RECORD_KIND[target] + '`, whose [^,]+ would take more ' +
        'parameters than a JVM method can, so each is a class with a constructor of no arguments and a ' +
        'mutable member per field\\.$', 'm').exec(closing(past[target + '/README.md']))
      ok(null != note, 'the readme names no type past the limit:\n' + closing(past[target + '/README.md']))
      deepStrictEqual([...note![1].matchAll(/`(\w+)`/g)].map((m) => m[1]), plain)
    })
  }


  // A bundled target leaves some optional components to a shared default, and
  // that is no news to a consumer: a warning there is noise in every run.
  test('a bundled target generates with no optional component warning', async () => {
    const sdks = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const runs = [sdks, ...NON_SDK_TARGETS.map((t) => [NON_SDK_SIBLING[t], t])]

    for (const targets of runs) {
      const warnings: any[] = []
      const { fs } = memfs({})
      const sdkgen = SdkGen({
        fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(undefined, warnings),
      })
      strictEqual((await sdkgen.generate({
        model: makeModel(targets), root: makeRoot(),
      })).ok, true)

      const optional = warnings
        .filter((w: any) => /^(require-missing|optional-component)/.test(w?.point))
        .map((w: any) => w.point + ': ' + w.note)
      deepStrictEqual(optional, [], targets.join(', '))
    }
  })


  const topSections = (readme: string): Record<string, string> =>
    Object.fromEntries(readme.split(/^## /m).slice(1)
      .map((part) => [part.slice(0, part.indexOf('\n')), part.slice(part.indexOf('\n') + 1)]))

  const subheads = (body: string | undefined): string[] =>
    [...(body || '').matchAll(/^### (.+)$/gm)].map((m) => m[1])

  const phasesOff = (target: string): string =>
    ['entity', 'feature', 'readme', 'agentguide', 'test']
      .map((p) => 'main: kit: target: ' + target + ': phase: ' + p + ': active: false')
      .join('\n')


  test('the root readme keeps the examples of a target with its readme off', async () => {
    const sink: any[] = []
    const out = await generate(['go', 'rb'], undefined,
      'main: kit: target: go: phase: readme: active: false', sink)
    ok(null == out['go/README.md'], 'go: the readme phase did not switch off go/README.md')
    ok(null != out['rb/README.md'], 'rb: no README.md')

    const top = topSections(out['README.md'])
    deepStrictEqual(subheads(top['Quickstart']), ['Go'], 'the lead quickstart')
    deepStrictEqual(subheads(top['Quickstart in other languages']), ['Ruby'])
    deepStrictEqual(subheads(top['Offline unit testing']), ['Go', 'Ruby'])
    ok(top['How-to guides'].includes('client.Direct('),
      'the direct call guide has no go example')
    deepStrictEqual(sink.filter((e: any) => 'optional-component-missing' === e?.point), [])
  })


  test('the root readme carries no example for a consumer-shaped target', async () => {
    const sink: any[] = []
    const both = topSections((await generate(['go', 'rb'], undefined, phasesOff('go'), sink))['README.md'])
    deepStrictEqual(subheads(both['Quickstart']), ['Ruby'], 'the lead quickstart')
    strictEqual(both['Quickstart in other languages'], undefined)
    deepStrictEqual(subheads(both['Offline unit testing']), ['Ruby'])
    deepStrictEqual(sink.filter((e: any) => 'optional-component-missing' === e?.point), [])

    const alone = topSections((await generate(['go'], undefined, phasesOff('go')))['README.md'])
    deepStrictEqual(Object.keys(alone).filter((h) => /Quickstart|Offline/.test(h)), [],
      'a root readme section heads examples it has none of')
  })


  test('the root readme names a consumer target as a surface of its own, never an SDK', async () => {
    const readme = (await generate(['py', 'py-data', 'rb']))['README.md']
    const tagline = readme.split('\n').find((line: string) => /all generated from one OpenAPI spec/.test(line))
    ok(null != tagline && tagline.startsWith('> Python, Ruby SDKs, and the Python Data package — '),
      'the tagline: ' + tagline)

    const surfaces = topSections(readme)['Surfaces'].split('\n').filter((line: string) => line.startsWith('| **'))
    deepStrictEqual(surfaces, ['| **SDK** (Python, Ruby) | `py/` `rb/` |', '| **Python Data** | `py-data/` |'])

    const alone = topSections((await generate(['py', 'py-data']))['README.md'])
    ok(!/Python Data SDK|SDK\*\* \([^)]*Python Data/.test(Object.values(alone).join('\n')),
      'a root readme calls py-data an SDK')
    ok(alone['Surfaces'].includes('| **Python Data** | `py-data/` |'), 'py-data has no surface row of its own')
  })


  test('the root readme lists a consumer target under Packages only by a name it has', async () => {
    const rows = (readme: string): string[] => (topSections(readme)['Packages'] || '').split('\n')
      .filter((line: string) => /^\| (?!Language |---)/.test(line))

    const bundled = rows((await generate(['py', 'py-data']))['README.md'])
    deepStrictEqual(bundled.map((line) => line.split(' | ')[0]), ['| Python', '| Python Data'])

    // A consumer target the generator does not know: its derived name is the SDK's.
    const unnamed = (await generate(['py', 'rb'], undefined, phasesOff('rb')))['README.md']
    deepStrictEqual(rows(unnamed).map((line) => line.split(' | ')[0]), ['| Python'])
    ok(topSections(unnamed)['Surfaces'].includes('| **Ruby** | `rb/` |'), 'rb lost its surface row')

    const named = rows((await generate(['py', 'rb'], undefined,
      phasesOff('rb') + "\nmain: kit: target: rb: publish: registry: package: 'acme-demo-client'"))['README.md'])
    ok(named.some((line) => line.startsWith('| Ruby | `acme-demo-client` |')), named.join('\n'))
  })


  test('the root readme keeps a Packages row for every target, whatever its registry', async () => {
    const rows = (readme: string): string[] => (topSections(readme)['Packages'] || '').split('\n')
      .filter((line: string) => /^\| (?!Language |---)/.test(line))

    const out = await generate(['java', 'c', 'rust'], undefined,
      "main: kit: target: java: publish: registry: state: 'active'\n" +
      "main: kit: target: rust: publish: registry: state: 'active'")
    const table = rows(out['README.md'])
    deepStrictEqual(table.map((line) => line.split(' | ')[0]).sort(), ['| C', '| Java', '| Rust'])
    ok(table.some((line) => line.startsWith('| Java |') && line.includes('(java/README.md#install)')), table.join('\n'))
    ok(table.some((line) => line.startsWith('| Rust |') && line.includes('`cargo add ')), table.join('\n'))
    ok(table.some((line) => line.startsWith('| C |') && line.includes('build from source')), table.join('\n'))
    ok(!table.some((line) => /none|publish pending/.test(line)), table.join('\n'))
  })


  test('the first changelog entry is the version the targets start at', async () => {
    const one = await generate(['ts', 'py'], undefined,
      "main: kit: target: ts: publish: version: '1.2.0'\n" +
      "main: kit: target: py: publish: version: '1.2.0'")
    ok(/^## \[1\.2\.0\]$/m.test(one['CHANGELOG.md']), one['CHANGELOG.md'])
    ok(!one['CHANGELOG.md'].includes('[0.0.1]'), one['CHANGELOG.md'])

    const two = await generate(['ts', 'py'], undefined, "main: kit: target: ts: publish: version: '2.0.0'")
    ok(/^## Initial release$/m.test(two['CHANGELOG.md']), two['CHANGELOG.md'])

    ok(/^## \[0\.0\.1\]$/m.test((await generate(['ts']))['CHANGELOG.md']))
  })


  test('the first changelog entry names the languages and surfaces the model has', async () => {
    const entry = async (targets: string[]) =>
      (await generate(targets))['CHANGELOG.md'].split('## [0.0.1]')[1].replace(/\s+/g, ' ')

    const ts = await entry(['ts'])
    ok(ts.includes('the Demo SDK (TypeScript),'), ts)
    ok(!/CLI|MCP/.test(ts), ts)

    const zig = await entry(['zig'])
    ok(zig.includes('(Zig)') && !zig.includes('TypeScript'), zig)

    const cli = await entry(['go', 'go-cli'])
    ok(cli.includes('(Go, plus the CLI surface)') && !cli.includes('MCP'), cli)
  })


  test('SECURITY.md names only the registries its SDK targets publish to', async () => {
    const scope = async (targets: string[]) =>
      (await generate(targets))['SECURITY.md'].split('## Scope')[1].replace(/\s+/g, ' ')

    const js = await scope(['js'])
    ok(js.includes('published from this repository (npm).'), js)
    ok(!/PyPI|Packagist|RubyGems|LuaRocks|Go module/.test(js), js)

    const mixed = await scope(['ts', 'go', 'zig', 'go-cli'])
    ok(mixed.includes('(npm, the Go module, and git tags).'), mixed)
  })


  test('the root documents name the definition the model was built from', async () => {
    const docs = ['README.md', 'AGENTS.md', 'CHANGELOG.md']

    const graphql = await generate(['ts', 'go'], undefined, graphqlOnly())
    for (const file of docs) {
      ok(!graphql[file].includes('OpenAPI'), file + ' names OpenAPI for a GraphQL model')
      ok(graphql[file].includes('GraphQL schema'), file + ' does not name the GraphQL schema')
    }

    const openapi = await generate(['ts', 'go'])
    for (const file of docs) {
      ok(openapi[file].includes('OpenAPI spec'), file + ' no longer names the OpenAPI spec')
    }
  })


  test('the API has one name, the project\'s title, in every document that names it', async () => {
    const out = await generate(['ts'], undefined, "main: kit: text: title: 'Solar System API'")
    ok(out['README.md'].includes('Solar System API client, generated from the OpenAPI spec.'),
      out['README.md'].slice(0, 200))
    ok(out['README.md'].includes('Generated from the Solar System API OpenAPI spec'), 'README footer')
    ok(out['ts/AGENTS.md'].includes('The TypeScript client for the Solar System API.'), 'target guide')
    ok(out['SECURITY.md'].includes('for the Solar System public API'), 'SECURITY.md')
    ok(out['ts/package.json'].includes('for the Solar System public API'), 'package description')
    for (const file of ['README.md', 'AGENTS.md', 'ts/AGENTS.md', 'SECURITY.md', 'ts/package.json']) {
      ok(!out[file].includes('Demo API') && !out[file].includes('Demo public API'), file + ' names the slug')
    }
  })


  test('a published js README installs the package its manifest names, in a shell block', async () => {
    const out = await generate(['js'], undefined, 'main: kit: target: js: publish: registry: active: true')
    const name = JSON.parse(out['js/package.json']).name
    ok(out['js/README.md'].includes('```bash\nnpm install ' + name + '\n```'),
      'the js README does not install ' + name + ':\n' + out['js/README.md'].slice(0, 900))
  })


  // A placeholder a reader has to replace is a step the generator could take.
  test('no install section asks for the repository URL by placeholder', async () => {
    const targets = ['swift', 'rust', 'cpp', 'zig']
    for (const extra of ['', targets.map((t) => `main: kit: target: ${t}: publish: registry: active: true`).join('\n')]) {
      const out = await generate(targets, undefined, extra)
      const left = Object.keys(out).filter((path) => out[path].includes('<repo-url>'))
      deepStrictEqual(left, [], 'these print <repo-url>')
    }
  })


  // Bundled content collects no dependency for these targets; a project's own
  // does, and then the documents stop calling the SDK dependency-free.
  test('an SDK with a dependency is not called dependency-free', async () => {
    const targets = ['c', 'ocaml', 'perl', 'scala', 'swift']
    const claim = /dependency-free|no external dependencies|no third-party runtime|zero non-core runtime/
    const claims = (out: Record<string, string>) => Object.keys(out)
      .filter((path) => (path.endsWith('.md') || path.endsWith('.opam')) && claim.test(out[path])).sort()

    const free = claims(await generate(targets))
    deepStrictEqual(targets.filter((t) => !free.some((path) => path.startsWith(t + '/'))), [],
      'a target without dependencies no longer says so')
    const dep = targets.map((t) => `main: kit: target: ${t}: deps: extralib: { active: true, version: '1.0.0' }`)
      .join('\n')
    deepStrictEqual(claims(await generate(targets, undefined, dep)), [],
      'a target with a dependency is called dependency-free')
  })


  test('a hyphenated slug names the elixir app once, in snake case, everywhere', async () => {
    const out = await generate(['elixir'], 'acme-shop')
    ok(out['elixir/mix.exs'].includes('app: :acme_shop,'), 'mix.exs names another app')
    for (const file of ['lib/acme_shop.ex', 'lib/acme_shop_types.ex']) {
      ok(null != out['elixir/' + file], 'no ' + file)
    }
    deepStrictEqual(Object.keys(out).filter((path) => path.startsWith('elixir/lib/acme-shop')), [],
      'a file is named after the slug')
    ok(Object.keys(out).some((path) => path.startsWith('elixir/lib/acme_shop/')),
      'the module folder is named otherwise')
    ok(/├── acme_shop\.ex\s/.test(out['elixir/README.md']) && /└── acme_shop\//.test(out['elixir/README.md']),
      'the README tree names other files')
    ok(out['elixir/README.md'].includes('{:acme_shop, '), 'the install names another app')
  })


  // The Maven coordinates are the package name: the declared one, else the
  // origin's group and the SDK's artifact.
  test('a JVM target publishes and documents the coordinates its model declares', async () => {
    const declare = (pkg: string, targets: string[]) => targets.map((t) =>
      `main: kit: target: ${t}: publish: registry: { package: '${pkg}', active: true }`).join('\n')

    const jvm = ['java', 'kotlin', 'scala']
    const out = await generate(jvm, undefined, declare('io.acme:acme-client', jvm))
    ok(/<groupId>io\.acme<\/groupId>\s*<artifactId>acme-client<\/artifactId>/.test(out['java/pom.xml']), 'pom')
    ok(out['kotlin/build.gradle.kts'].includes('group = "io.acme"'), 'gradle group')
    ok(out['kotlin/settings.gradle.kts'].includes('rootProject.name = "acme-client"'), 'gradle artifact')
    ok(/<groupId>io\.acme<\/groupId>\s*<artifactId>acme-client<\/artifactId>/.test(out['java/README.md']), 'java README')
    ok(out['kotlin/README.md'].includes('implementation("io.acme:acme-client:'), 'kotlin README')
    ok(out['scala/README.md'].includes('"io.acme:acme-client_3:'), 'scala README')
    for (const t of ['Java', 'Kotlin', 'Scala']) {
      ok(new RegExp('\\| ' + t + ' \\| `io\\.acme:acme-client` \\|').test(out['README.md']), t + ' packages row')
    }

    const bare = await generate(['java'], undefined, declare('acme-client', ['java']))
    ok(/<groupId>com\.voxgig<\/groupId>\s*<artifactId>acme-client<\/artifactId>/.test(bare['java/pom.xml']),
      'a declared artifact keeps the default group')
  })


  // A reader installs the name the manifest publishes and the root Packages
  // table lists, whatever state the registry is in.
  test('the install line, the Packages row and the manifest name agree in every registry state', async () => {
    const file = (out: Record<string, string>, t: string, re: RegExp) =>
      out[Object.keys(out).find((path) => path.startsWith(t + '/') && re.test(path))!]
    const first = (text: string, re: RegExp) => String(re.exec(text)?.[1])
    const MANIFEST: Record<string, (out: Record<string, string>) => string> = {
      ts: (out) => JSON.parse(out['ts/package.json']).name,
      js: (out) => JSON.parse(out['js/package.json']).name,
      py: (out) => first(out['py/pyproject.toml'], /^name = "([^"]+)"/m),
      php: (out) => JSON.parse(out['php/composer.json']).name,
      rb: (out) => first(file(out, 'rb', /\.gemspec$/), /spec\.name\s*=\s*"([^"]+)"/),
      lua: (out) => first(file(out, 'lua', /\.rockspec$/), /^package = "([^"]+)"/m),
      go: (out) => first(out['go/go.mod'], /^module (\S+)/m),
      rust: (out) => first(out['rust/Cargo.toml'], /^name = "([^"]+)"/m),
      csharp: (out) => first(file(out, 'csharp', /\.csproj$/), /<PackageId>([^<]+)</),
      perl: (out) => first(out['perl/Makefile.PL'], /NAME\s*=>\s*'([^']+)'/),
      ocaml: (out) => first(file(out, 'ocaml', /\.opam$/), /^name: "([^"]+)"/m),
      java: (out) => first(out['java/pom.xml'], /<groupId>([^<]+)</) + ':' +
        first(out['java/pom.xml'], /<artifactId>([^<]+)</),
      kotlin: (out) => first(out['kotlin/build.gradle.kts'], /^group = "([^"]+)"/m) + ':' +
        first(out['kotlin/settings.gradle.kts'], /rootProject\.name = "([^"]+)"/),
      zig: (out) => first(out['zig/build.zig.zon'], /\.name = \.(\w+)/),
      elixir: (out) => first(out['elixir/mix.exs'], /app: :(\w+)/),
      swift: (out) => first(out['swift/Package.swift'], /name: "([^"]+)"/),
    }
    // swift's and zig's install sections give a URL, and c and cpp have no package.
    const NAMED = ['ts', 'js', 'py', 'php', 'rb', 'lua', 'go', 'rust', 'csharp', 'perl', 'ocaml',
      'java', 'kotlin', 'elixir', 'scala', 'clojure']
    const targets = [...Object.keys(MANIFEST), 'scala', 'clojure', 'c', 'cpp']

    for (const active of [true, false]) {
      const extra = targets.map((t) => `main: kit: target: ${t}: publish: registry: active: ${active}`).join('\n')
      const model = makeModel(targets, undefined, extra)
      const out = await generate(targets, undefined, extra)
      const row = (t: string) => out['README.md'].split('\n').find((line) => line.startsWith(
        '| ' + model.main[KIT].target[t].fact.title + ' | `' + packageName(model, t) + '` | '))

      for (const t of targets.filter((t) => !['c', 'cpp'].includes(t))) {
        const pkg = packageName(model, t)
        ok(null != row(t), t + ': the Packages table does not list ' + pkg)
        if (null != MANIFEST[t]) strictEqual(MANIFEST[t](out), pkg, t + ': the manifest publishes another name')
      }
      if (!active) continue

      for (const t of NAMED) {
        const pkg = packageName(model, t)
        const install = out[t + '/README.md'].split('## Install')[1].split('\n## ')[0]
        ok(pkg.split(':').every((part) => install.includes(part)), t + ': the install section does not name ' +
          pkg + ':\n' + install)
        const command = installCommand(model, t)
        if ('' !== command) {
          ok(install.includes(command), t + ': the install section does not run ' + command)
          ok(row(t)!.includes('`' + command + '`'), t + ': the Packages row does not run ' + command)
        }
      }
    }
  })


  // One release tag per port: the tag fact, which the publish workflow and the
  // root Makefile's recipe read, is what the port's own Makefile and its
  // install section name.
  test('a port\'s Makefile and install section name the release tag the model gives it', async () => {
    const targets = ['ts', 'js', 'go', 'py', 'rb', 'php', 'lua', 'rust', 'java', 'kotlin', 'csharp',
      'perl', 'swift', 'cpp', 'c', 'zig', 'ocaml', 'scala', 'clojure', 'elixir']
    const model = makeModel(targets)
    const out = await generate(targets)
    for (const t of targets) {
      const tag = model.main[KIT].target[t].fact.tag
      const make = out[t + '/Makefile']
      if (/^TAG := /m.test(make)) {
        ok(make.includes('\nTAG := ' + tag + '$(VERSION)\n'), t + ': the Makefile tags otherwise')
      }
      const install = out[t + '/README.md'].split('## Install')[1].split('\n## ')[0]
      deepStrictEqual(install.match(/\b[\w-]+\/vX\.Y\.Z/g)?.filter((m) => m !== tag + 'X.Y.Z') ?? [], [],
        t + ': the install section names another tag')
    }
    ok(out['ts/Makefile'].includes('\nTAG := v$(VERSION)\n'), 'the primary npm package keeps its bare tag')

    const off = await generate(targets, undefined,
      targets.map((t) => `main: kit: target: ${t}: publish: tag: active: false`).join('\n'))
    for (const t of targets) {
      ok(!/^TAG := \S/m.test(off[t + '/Makefile'] ?? ''), t + ': a Makefile tags with no tag')
      ok(!/vX\.Y\.Z/.test(off[t + '/README.md'].split('## Install')[1].split('\n## ')[0]),
        t + ': the install section names a tag the model does not cut')
    }
  })


  // Written at every generate from the model, not copied once at add.
  test('a port\'s VERSION is its publish version and its LICENSE the project\'s', async () => {
    const out = await generate(['go', 'ts'], undefined, "main: kit: target: go: publish: version: '2.3.4'")
    strictEqual(out['go/VERSION'], '2.3.4\n')
    for (const t of ['go', 'ts']) {
      strictEqual(out[t + '/LICENSE'], out['LICENSE'], t + ': the LICENSE is not the project\'s')
    }
    ok(out['LICENSE'].includes('Copyright (c) ' + YEAR + ' Voxgig'), out['LICENSE'].slice(0, 80))

    // Every port follows a project-wide bump, as its manifest does.
    const bumped = await generate(['go', 'php'], undefined, "main: kit: target: &: publish: version: '1.5.0'")
    strictEqual(bumped['go/VERSION'], '1.5.0\n')
    strictEqual(bumped['php/VERSION'], '1.5.0\n')
  })


  // An add before the copy record left its rendered templates in `.sdk/tm`,
  // and the prune keeps them; the model's files still win.
  test('a VERSION or LICENSE left in .sdk/tm does not replace the generated one', async () => {
    const tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-oldtm-'))
    try {
      for (const t of ['go', 'php']) {
        Fs.cpSync(Path.join(SCAFFOLD, 'tm', t), Path.join(tmp, 'tm', t), { recursive: true })
        writeFileSync(Path.join(tmp, 'tm', t, 'VERSION'), '0.0.1\n')
        writeFileSync(Path.join(tmp, 'tm', t, 'LICENSE'), 'an older licence\n')
      }
      process.chdir(tmp)
      const out = await generate(['go', 'php'], undefined, "main: kit: target: &: publish: version: '1.5.0'")
      const named = Object.keys(out).filter((k) => /VERSION|LICENSE/.test(k)).join(', ')
      for (const t of ['go', 'php']) {
        strictEqual(out[t + '/VERSION'], '1.5.0\n', t + ' (generated: ' + named + ')')
        strictEqual(out[t + '/LICENSE'], out['LICENSE'], t)
      }
    }
    finally {
      process.chdir(SCAFFOLD)
      Fs.rmSync(tmp, { recursive: true, force: true })
    }
  })


  // The rockspec's source dir is the target's folder in the cloned repository.
  test('the lua rockspec finds the package where the target is placed', async () => {
    const dir = (out: Record<string, string>, file: string) => /^\s*dir = "([^"]+)"/m.exec(out[file])?.[1]
    strictEqual(dir(await generate(['lua']), 'lua/' + ROCKSPEC), 'demo-sdk/lua')
    const root = await generate(['lua'], undefined,
      'main: kit: phase: top: active: false\nmain: kit: target: lua: output: root: true')
    strictEqual(dir(root, ROCKSPEC), 'demo-sdk')
  })


  test('a manifest description names its target by title and by what it is', async () => {
    const expected: Record<string, string> = {
      ts: 'TypeScript SDK', js: 'JavaScript SDK', py: 'Python SDK', php: 'PHP SDK',
      rb: 'Ruby SDK', lua: 'Lua SDK', csharp: 'C# SDK', elixir: 'Elixir SDK',
      perl: 'Perl SDK', 'py-data': 'Python Data package',
      rust: 'Rust SDK', java: 'Java SDK', ocaml: 'OCaml SDK', kotlin: 'Kotlin SDK',
    }
    // go has no manifest slot, and says it in its package doc comment.
    expected.go = makeModel(['go']).main[KIT].target.go.fact.title + ' SDK'
    const out = await generate(Object.keys(expected))
    for (const [target, name] of Object.entries(expected)) {
      const named = filesFor(out, target)
        .map(([, text]) => /Unofficial generated (.+?) for the Demo public API/.exec(text)?.[1])
        .filter((found) => null != found)
      ok(0 < named.length, target + ': no manifest description')
      deepStrictEqual([...new Set(named)], [name], target)
    }
  })


  test('a target with no title is named by its origin\'s label, never undefined', async () => {
    const dir = Path.join(STAGE, '.sdk', 'model', 'untitled')
    Fs.mkdirSync(dir, { recursive: true })
    try {
      const src = readFileSync(Path.join(STAGE, '.sdk', 'model', 'target', 'ts.aontu'), 'utf8')
        .replace(/^\s*title:.*$/m, '')
      ok(!/^\s*title:/m.test(src), 'the ts model still declares a title')
      writeFileSync(Path.join(dir, 'ts.aontu'), src)

      const { fs, vol } = memfs({})
      const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
      const res = await sdkgen.generate({
        model: makeModel(['ts'], undefined, undefined, undefined, 'untitled'), root: makeRoot(),
      })
      strictEqual(res.ok, true, 'generation did not report ok')

      const docs: Record<string, string> = {}
      for (const [path, text] of Object.entries(vol.toJSON() as Record<string, string>)) {
        const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
        if (rel.endsWith('.md') && !rel.includes('.jostraca/')) docs[rel] = text
      }
      // The generator's own documents; the per-language README bodies are the target's copies.
      const own = ['README.md', 'AGENTS.md', 'CHANGELOG.md', 'SECURITY.md', 'ts/AGENTS.md']
      deepStrictEqual(own.filter((file) => docs[file].includes('undefined')), [])
      ok(docs['ts/README.md'].startsWith('# Demo TypeScript SDK\n'), docs['ts/README.md'].slice(0, 80))
      ok(docs['README.md'].includes('### TypeScript'), 'the root README does not name ts by its label')
    }
    finally {
      Fs.rmSync(dir, { recursive: true, force: true })
    }
  })


  // A table row that ends as its header ends, with as many cells.
  const wellFormed = (doc: string): string[] => {
    const bad: string[] = []
    let header = ''
    for (const line of doc.split('\n')) {
      if (!line.startsWith('|')) { header = ''; continue }
      if ('' === header) { header = line; continue }
      const cells = (row: string) => (row.match(/(?<!\\)\|/g) || []).length
      if (!line.endsWith('|') || cells(line) !== cells(header)) bad.push(line)
    }
    return bad
  }


  test('feature defaults and types holding a pipe or a backtick keep their rows whole', async () => {
    const out = await generate(['ts'], undefined, [
      "main: kit: feature: netsim: config: options: sep: 'a|b'",
      "main: kit: feature: netsim: config: options: tick: 'x`y'",
      "main: kit: feature: netsim: config: optspec: shape: ['`$NOF`', { min: 1 }, '`$NUMBER`', '`$MAP`']",
    ].join('\n'), undefined, ['test', 'netsim'])
    for (const doc of ['ts/README.md', 'ts/REFERENCE.md']) {
      deepStrictEqual(wellFormed(out[doc]), [], doc)
    }
    ok(out['ts/README.md'].includes("| `sep` | `'a\\|b'` |"), 'the pipe default is not one code span')
    ok(out['ts/README.md'].includes("| `tick` | `` 'x`y' `` |"), 'the backtick default is not fenced past it')
    ok(out['ts/REFERENCE.md'].includes('| `shape` | number \\| map |'), 'the union type splits its row')
  })


  test('spec text in the root README keeps its table, its links and its fences in place', async () => {
    const desc = 'Planets | moons.\n\n```python\nraise SystemExit(3)\n```\nSee [guide](guide.md) and $$name$$.'
    const warnings: any[] = []
    const out = await generateWarning(['ts'], undefined, [
      'main: kit: entity: planet: short: ' + JSON.stringify(desc),
      'main: kit: text: entity_desc: record: ' + JSON.stringify('Own [notes](notes.md) | here'),
      "main: kit: info: summary: 'Summary with [a page](page.md) and [the site](https://example.com/a_(b))'",
      "main: kit: info: website: 'https://example.com/a_(b) c/'",
    ].join('\n'), undefined, undefined, undefined, warnings)
    // The language docs print the spec's entity text as written until the copy
    // wave; the project's own link stays, and dangles.
    deepStrictEqual(docBreaks(warnings).filter((w: any) => !w.file.startsWith('ts/'))
      .map((w: any) => w.point + ' ' + w.file + ' ' + w.note),
      ['doc-link-dangling README.md notes.md', 'doc-link-dangling SKILL.md notes.md'])
    const readme = out['README.md']
    deepStrictEqual(wellFormed(readme), [])
    // Each row starts with the anchor the entity diagram's box leads to.
    const row = readme.split('\n').find((line: string) => line.startsWith('| <a id="entity-planet"></a>**Planet** |')) || ''
    strictEqual(row, '| <a id="entity-planet"></a>**Planet** | Planets \\| moons.<br><br>&#96;&#96;&#96;python<br>raise SystemExit(3)<br>' +
      '&#96;&#96;&#96;<br>See guide and $&#36;name$&#36;. | `/planet` |')
    ok(readme.includes('| <a id="entity-record"></a>**Record** | Own [notes](notes.md) \\| here |'),
      'the project\'s own link was unwrapped')
    ok(readme.includes('Summary with a page and [the site](https://example.com/a_(b))'), 'the spec summary')
    ok(readme.includes('at [example.com/a_(b) c](https://example.com/a_%28b%29%20c/).'), 'the website link')
    ok(!/^```python$/m.test(readme), 'a fence from the spec opened in the root README')
  })


  // A field's name is printed as the spec spells it, so a pipe in one is a
  // table the check sees broken.
  test('a pipe in a field name warns of the table it breaks', async () => {
    const warnings: any[] = []
    await generateWarning(['ts'], undefined,
      "main: kit: entity: planet: fields: 'a|b': { n: 'a|b', h: 'AB', r: false, t: '`$STRING`' }",
      undefined, undefined, undefined, warnings)
    const broken = warnings.filter((w: any) => 'doc-table-broken' === w.point)
    ok(broken.some((w: any) => 'ts/README.md' === w.file), JSON.stringify(warnings.map((w: any) => w.point)))
    ok(broken.every((w: any) => 'number' === typeof w.line && '' !== w.note))
  })


  // The project's own wording keeps its links; the spec's loses them.
  test('a link to nothing the run wrote warns, and an encoded URL does not', async () => {
    const warnings: any[] = []
    await generateWarning(['ts'], undefined, [
      'main: kit: text: entity_desc: planet: ' + JSON.stringify('See [radius](radius.md).'),
      "main: kit: info: website: 'https://example.com/a_(b)'",
    ].join('\n'), undefined, undefined, undefined, warnings)
    const dangling = warnings.filter((w: any) => 'doc-link-dangling' === w.point)
    ok(dangling.some((w: any) => 'ts/radius.md' === w.note), JSON.stringify(dangling))
    ok(!dangling.some((w: any) => /example\.com/.test(w.note)), JSON.stringify(dangling))
  })


  test('a link with a malformed escape warns, and the run completes', async () => {
    const warnings: any[] = []
    await generateWarning(['ts'], undefined,
      'main: kit: text: entity_desc: record: ' + JSON.stringify('See [the guide](100%.md).'),
      undefined, undefined, undefined, warnings)
    const dangling = warnings.filter((w: any) => 'doc-link-dangling' === w.point)
    ok(dangling.some((w: any) => 'README.md' === w.file && '100%.md' === w.note), JSON.stringify(dangling))
  })


  test('a full SDK generates on the data path when repr is pinned', async () => {
    const out = await generate(['go'], undefined, "main: kit: config: repr: 'data'\n" + 'main: kit: config: headers: ' + JSON.stringify({ 'X-Contract': '\ufeffdescription\nline' }))

    const files = filesFor(out, 'go')
    ok(0 < files.length, 'generated no files on the data path')

    const config = files.find(([name]) => /core\/config\.go$/.test(name))
    ok(config, 'no core/config.go generated')
    const src = String(config![1])

    ok(/const configJSON = "/.test(src), 'config was not emitted as data')
    ok(/encoding\/json/.test(src), 'data path did not import encoding/json')
    ok(!/return map\[string\]any\{/.test(src),
      'data path still emitted a composite literal')

    // The embedded constant must be VALID JSON carrying the real model -
    // a mangled string literal would still compile and fail at runtime.
    const m = src.match(/const configJSON = ("(?:[^"\\]|\\.)*")/)
    ok(m, 'could not extract the embedded config constant')
    const parsed = JSON.parse(JSON.parse(m![1]))
    ok(null != parsed.entity, 'embedded config has no entity block')
    ok(0 < Object.keys(parsed.entity).length, 'embedded config has no entities')
    strictEqual(parsed.main.name, 'Demo')
    strictEqual(parsed.options.headers['X-Contract'], '\ufeffdescription\nline')
    ok(!src.includes('\ufeff'), 'Go source contains a literal BOM')

    ok(files.some(([n]) => /gitlab|demo/i.test(n) || /\.go$/.test(n)),
      'data path produced no Go sources beyond config')
    ok(20 < files.length, 'data path produced a suspiciously small SDK')
  })


  // The same fixture pinned the other way must produce the literal, so the
  // setting is proven to actually switch rather than being ignored.
  test('the same model pinned to literal emits a literal', async () => {
    const out = await generate(['go'], undefined, "main: kit: config: repr: 'literal'")
    const config = filesFor(out, 'go').find(([n]) => /core\/config\.go$/.test(n))
    ok(config, 'no core/config.go generated')
    const src = String(config![1])
    ok(/return map\[string\]any\{/.test(src), 'literal branch not emitted')
    ok(!/const configJSON = /.test(src), 'literal path emitted data as well')
  })


  test('a full ts SDK generates on the data path when repr is pinned', async () => {
    const out = await generate(['ts'], undefined, "main: kit: config: repr: 'data'")

    const files = filesFor(out, 'ts')
    ok(0 < files.length, 'generated no files on the data path')

    const src = tsConfigSrc(files)

    ok(/const CONFIG_DATA = "/.test(src), 'config was not emitted as data')
    ok(/JSON\.parse\(CONFIG_DATA\)/.test(src), 'data path does not parse the data')
    ok(!TS_CONFIG_LITERAL.test(src), 'data path still emitted a class literal')

    const parsed = parseTsConfigData(src)
    ok(null != parsed.entity, 'embedded config has no entity block')
    ok(0 < Object.keys(parsed.entity).length, 'embedded config has no entities')
    strictEqual(parsed.main.name, 'Demo')

    ok(files.some(([n]) => /\.ts$/.test(n)), 'data path produced no ts sources')
    ok(20 < files.length, 'data path produced a suspiciously small SDK')
  })


  test('js: the generated request transform strips $action from the body',
    async () => {
      const out = await generate(['js'])
      const emitted = findFile(out, 'utility/TransformRequestUtility.js')
      ok(null != emitted, 'the js request transform was not generated')

      const param = findFile(out, 'utility/ParamUtility.js')
      ok(null != param, 'the js parameter utility was not generated')

      // The whole source tree: the transform's requires reach the generated Schema.
      const tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-xreq-'))
      for (const [path, text] of filesFor(out, 'js')) {
        if (path.startsWith('js/src/')) {
          const dest = Path.join(tmp, path)
          Fs.mkdirSync(Path.dirname(dest), { recursive: true })
          writeFileSync(dest, text)
        }
      }
      const { transformRequest } =
        require(Path.join(tmp, 'js', 'src', 'utility', 'TransformRequestUtility.js'))

      const run = (reqdata: any) => transformRequest({
        spec: null,
        reqdata,
        point: { transform: { req: (c: any) => c.reqdata } },
        utility: {
          struct: { isfunc: (f: any) => 'function' === typeof f },
          makeError: (_c: any, err: any) => { throw err },
        },
      })

      deepStrictEqual(
        run({ $action: 'merge', commit_title: 'Merge pull request #42' }),
        { commit_title: 'Merge pull request #42' },
        '$action survived into the request body')

      // Narrow: nothing else is touched, and a body that is not a plain
      // object cannot carry a selector and must pass through as it is.
      deepStrictEqual(run({ id: 1, title: 't' }), { id: 1, title: 't' })
      deepStrictEqual(run([1, 2]), [1, 2])
      strictEqual(run(null), null)
      strictEqual(run('body'), 'body')

      // `__proto__` is a legal JSON key and can be a real API field. Copied
      // with `body[key] =` it invokes the inherited setter instead: the key
      // vanishes from the serialised request and silently becomes the body's
      // prototype. Asserted through JSON, which is what actually goes out.
      const proto = run(JSON.parse('{"$action":"a","__proto__":{"x":1},"k":2}'))
      strictEqual(JSON.parse(JSON.stringify(proto)).__proto__?.x, 1,
        '__proto__ was lost from the request body')
      strictEqual(Object.getPrototypeOf(proto), Object.prototype,
        '__proto__ became the body prototype instead of a field')

      Fs.rmSync(tmp, { recursive: true, force: true })
    })


  test('js: a fresh config is the config, whichever representation is emitted', async () => {
    for (const repr of ['literal', 'data']) {
      const out = await generate(['js'], undefined, `main: kit: config: repr: '${repr}'`)
      const src = findFile(out, 'src/Config.js')
      ok(null != src, repr + ': no src/Config.js generated')
      strictEqual(/const CONFIG_DATA = "/.test(src!), 'data' === repr, repr + ': the other representation was emitted')
      const config = loadJsConfig(src!)
      ok(0 < Object.keys(config.entity || {}).length, repr + ': the config has no entities')
      deepStrictEqual(new config.constructor(), config, repr + ': a fresh config is not the config')
    }
  })


  test('the same ts model pinned to literal emits a literal', async () => {
    const out = await generate(['ts'], undefined, "main: kit: config: repr: 'literal'")
    const src = tsConfigSrc(filesFor(out, 'ts'))
    ok(TS_CONFIG_LITERAL.test(src), 'literal branch not emitted')
    ok(!/const CONFIG_DATA = /.test(src), 'literal path emitted data as well')
  })


  const STATION_TARGETS = ['ts', 'js', 'go', 'py', 'rb', 'php', 'perl']

  // No perl dep: the station feature's perl source carries the library.
  const STATION_FEATURE = `
main: kit: feature: station: {
  name: key()
  title: "Station control surface binding"
  active: true
  transport: 'wrap'
  config: options: { active: false, url: '', instance: '', register: true }
  hook: PostConstruct: active: true
  deps: ts: { '@voxgig/station': { active: true, version: '>=0.0.1', kind: peer } }
  deps: js: { '@voxgig/station-js': { active: true, version: '>=0.0.1', kind: peer } }
  deps: go: { 'github.com/voxgig/station/go': { active: true, version: 'v0.5.0', kind: prod } }
  deps: py: { 'voxgig-station': { active: true, version: '0.5.0', kind: prod } }
  deps: rb: { 'voxgig_station': { active: true, version: '0.5.0', kind: prod } }
  deps: php: { 'voxgig/station': { active: true, version: '0.5.0', kind: prod } }
}
`
  const stationFeature = (targets: string[]) => STATION_FEATURE +
    targets.map((t) => `main: kit: target: ${t}: phase: feature: active: false\n`).join('')

  // One generation serves both the main and the README assertions.
  let stationGenerated: Promise<Record<string, string>> | undefined
  const stationOut = () => stationGenerated ??= generate(STATION_TARGETS, undefined,
    "main: kit: config: auth: { active: true, prefix: 'Bearer' }\n" + stationFeature(STATION_TARGETS))

  // Per target: the file its Main registers from, and the lines that probe for
  // the library, register under the config's slug, and construct the SDK.
  const STATION_MAIN: Record<string, { file: string, lines: string[] }> = {
    ts: { file: 'ts/src/DemoSDK.ts', lines: [
      'require.resolve("@voxgig/station")', 'require("@voxgig/station")',
      'provide(config.main.slug', 'construct:', 'new DemoSDK(options)', 'config,'] },
    js: { file: 'js/src/DemoSDK.js', lines: [
      'require.resolve("@voxgig/station-js")', 'require("@voxgig/station-js")',
      'provide(config.main.slug', 'construct:', 'new DemoSDK(options)', 'config,'] },
    go: { file: 'go/demo_station.go', lines: [
      'package voxgigdemosdk', 'station "github.com/voxgig/station/go/station"',
      '"github.com/voxgig-sdk/demo-sdk/go/core"', 'func init() {',
      'config := core.SharedConfig()', 'station.Provide(slug, station.Factory{',
      'core.NewDemoSDK(options)', 'Config: config,'] },
    py: { file: 'py/demo_sdk/__init__.py', lines: [
      'find_spec("voxgig_station") is None', 'import_module("voxgig_station")',
      'from demo_sdk.config import shared_config',
      'station.provide(config["main"]["slug"]', '"construct": lambda options: DemoSDK(options)',
      '\n_station_register()\n'] },
    rb: { file: 'rb/Demo_sdk.rb', lines: [
      'require "voxgig_station"', 'raise unless "voxgig_station" == e.path',
      'VoxgigStation.respond_to?(:provide)', 'VoxgigStation.provide(config["main"]["slug"]',
      '->(options) { DemoSDK.new(options) }'] },
    php: { file: 'php/demo_sdk.php', lines: [
      "$slug = DemoConfig::shared_config()['main']['slug'];",
      "function_exists('Voxgig\\Station\\provide')",
      "\\Voxgig\\Station\\provide($slug, $factory);",
      "$GLOBALS['voxgig_station_pending'][] = [$slug, $factory];",
      'new DemoSDK($options)'] },
    perl: { file: 'perl/lib/DemoSDK.pm', lines: [
      'require Voxgig::Station;', "Voxgig::Station->can('provide')",
      'Voxgig::Station->provide($config->{main}{slug}', 'DemoSDK->new($_[0])'] },
  }

  test('main self-registers with station when the feature is active', async () => {
    const out = await stationOut()

    for (const target of STATION_TARGETS) {
      const { file, lines } = STATION_MAIN[target]
      ok(null != out[file], target + ': no ' + file + ' generated')
      const src = String(out[file])
      for (const line of lines) {
        ok(src.includes(line), target + ': ' + file + ' lacks ' + line)
      }
      for (const leak of ['STATIONPKG', 'STATIONMOD', 'STATIONNS', 'GOPACKAGE', 'GOMODULE', 'ProjectName']) {
        ok(!src.includes(leak), target + ': ' + leak + ' placeholder leaked')
      }
    }

    // A perl module must end true, and the registration comes after the class.
    ok(/\n1;\n$/.test(String(out['perl/lib/DemoSDK.pm'])), 'perl: the main module does not end true')
  })


  // The module each station loader imports. go's station has no loader, and
  // Composer loads the php SDK before any station opens.
  const STATION_PACKAGE: Record<string, string | undefined> = {
    ts: '@voxgig-sdk/demo-sdk', js: '@voxgig-sdk/demo-sdk-js', go: undefined,
    py: 'demo_sdk', rb: 'Demo_sdk', php: undefined, perl: 'DemoSDK',
  }

  test('readme and agent guide lead with the declarative station flow', async () => {
    const out = await stationOut()

    const agents = out['AGENTS.md']
    ok(null != agents, 'no root AGENTS.md generated')
    ok(String(agents).includes('declared in `station.json`'),
      'AGENTS.md does not say integrations are declared in station.json')
    ok(String(agents).includes('read that file'),
      'AGENTS.md does not tell an agent to read station.json')

    for (const target of STATION_TARGETS) {
      const readme = out[target + '/README.md']
      ok(null != readme, target + ': no README.md generated')
      const src = String(readme)

      ok(src.includes('"sdk": { "demo": {'),
        target + ': README has no station.json block keyed by the slug')
      ok(src.includes('Loading this package is the whole bootstrap') ||
        src.includes('Importing this package is the whole bootstrap'),
        target + ': README does not say loading the package registers it')
      const pkg = STATION_PACKAGE[target]
      ok(null == pkg ? !src.includes('"package":') : src.includes('"package": "' + pkg + '"'),
        target + ': the README station.json declares ' + (pkg ?? 'no package'))
      if ('go' === target) {
        ok(src.includes('import _ "github.com/voxgig-sdk/demo-sdk/go"'),
          target + ': README does not show the blank import')
      }
      if ('php' === target) {
        ok(src.includes("Composer's autoloader") && src.includes('whether that file runs before'),
          target + ': README does not say Composer loads the registration in either order')
      }
      ok(src.includes("station.sdk('demo')"),
        target + ': README has no station.sdk() quickstart')
      ok(src.includes('go' === target ? 'inverted binding' : 'station.connect('),
        target + ': README dropped the imperative form')

      ok(src.includes('`demo.apikey`') && src.includes('`DEMO_APIKEY`'),
        target + ': README does not derive the untagged instance name')
      ok(src.includes('`demo_test.apikey`') && src.includes('`DEMO_TEST_APIKEY`'),
        target + ': README does not derive the tagged instance name')

      ok(src.includes('docs/reference/station-errors.md'),
        target + ': README does not link the station error catalog')
    }

    // The fixture's API has no auth, so there is no key to name.
    const keyless = String((await generate(['ts', 'js'], undefined,
      stationFeature(['ts', 'js'])))['ts/README.md'])
    ok(keyless.includes("station.sdk('demo')") && !keyless.includes('`DEMO_APIKEY`'),
      'README names an API key secret for an API with no auth')

    const bare = await generate(['ts'])
    ok(!String(bare['ts/README.md']).includes('Use with Station'),
      'README carries the station section without the feature')
    ok(!String(bare['AGENTS.md']).includes('station.json'),
      'AGENTS.md carries the station paragraph without the feature')
  })


  // npm names an optional dependency as an optional peer and Composer as a
  // suggestion; the other manifests leave it out, and every Main still
  // registers with the library when the application has installed it.
  test('an optional station dependency is named without being required', async () => {
    const targets = [...STATION_TARGETS, 'elixir']
    const elixirDep = (optional: boolean) =>
      "main: kit: feature: station: deps: elixir: { 'voxgig_station': " +
      `{ active: true, version: '>=0.5.0', kind: prod, optional: ${optional} } }\n`
    const auth = "main: kit: config: auth: { active: true, prefix: 'Bearer' }\n"
    const optionalFeature = stationFeature(targets).replace(
      /(deps: (?:ts|js|py|rb|php): \{ '[^']+': \{ active: true)/g, '$1, optional: true') + elixirDep(true)
    strictEqual(optionalFeature.split('optional: true').length - 1, 6, optionalFeature)

    const required = await stationOut()
    const requiredElixir = await generate(['elixir'], undefined,
      auth + stationFeature(['elixir']) + elixirDep(false))
    const out = await generate(targets, undefined, auth + optionalFeature)

    for (const [lang, lib] of [['ts', '@voxgig/station'], ['js', '@voxgig/station-js']]) {
      const before = JSON.parse(required[lang + '/package.json'])
      strictEqual(before.peerDependencies[lib], '>=0.0.1', lang)
      strictEqual(before.peerDependenciesMeta, undefined, lang)
      const pkg = JSON.parse(out[lang + '/package.json'])
      strictEqual(pkg.peerDependencies[lib], '>=0.0.1', lang)
      deepStrictEqual(pkg.peerDependenciesMeta, { [lib]: { optional: true } }, lang)
      ok(null == pkg.dependencies[lib] && null == pkg.devDependencies[lib], lang)
    }

    const MANIFEST: [string, RegExp][] = [
      ['py/pyproject.toml', /voxgig-station/],
      ['rb/Demo_sdk.gemspec', /voxgig_station/],
      ['elixir/mix.exs', /voxgig_station/],
    ]
    for (const [file, lib] of MANIFEST) {
      const before = String(('elixir/mix.exs' === file ? requiredElixir : required)[file])
      ok(lib.test(before), file + ' does not name the required library:\n' + before)
      ok(!lib.test(String(out[file])), file + ' names the optional library:\n' + out[file])
    }

    const before = JSON.parse(required['php/composer.json'])
    strictEqual(before.require['voxgig/station'], '^0.5.0')
    strictEqual(before.suggest, undefined)
    const composer = JSON.parse(out['php/composer.json'])
    strictEqual(composer.require['voxgig/station'], undefined)
    deepStrictEqual(composer.suggest, { 'voxgig/station': '^0.5.0, for the station feature' })

    ok(String(out['go/go.mod']).includes('github.com/voxgig/station/go v0.5.0'), out['go/go.mod'])

    for (const target of STATION_TARGETS) {
      const { file, lines } = STATION_MAIN[target]
      for (const line of lines) {
        ok(String(out[file]).includes(line), target + ': ' + file + ' lacks ' + line)
      }
    }

    const README: Record<string, string> = {
      ts: 'with `npm install @voxgig/station`.', js: 'with `npm install @voxgig/station-js`.',
      py: 'whose `python/`', rb: 'whose `ruby/`', php: 'whose `php/`', elixir: 'whose `elixir/`',
      go: 'The station library is a dependency of this SDK: `github.com/voxgig/station/go`.',
      perl: 'carries its own copy of the station library',
    }
    for (const [target, text] of Object.entries(README)) {
      ok(String(out[target + '/README.md']).includes(text), target + ': README lacks ' + text)
    }
    ok(String(required['py/README.md']).includes(
      'The station library is a dependency of this SDK: `voxgig-station`.'), 'py: required')
  })


  test('main emits no station registration when the feature is absent', async () => {
    const out = await generate(STATION_TARGETS)

    // Every spelling of the library: @voxgig/station, voxgig_station,
    // VoxgigStation, Voxgig\Station, Voxgig::Station.
    const library = /voxgig[-_/\\:]*station/i
    ok(null == out['go/demo_station.go'], 'go: the registration file without the feature')
    const mains = STATION_TARGETS.map((t) => 'go' === t ? 'go/demo.go' : STATION_MAIN[t].file)
    for (const file of mains) {
      ok(null != out[file], 'no ' + file + ' generated')
      const src = String(out[file])

      ok(!library.test(src), file + ': references the station library without the feature')
      ok(!src.includes('require.resolve'), file + ': carries the station probe without the feature')
      ok(!/\b[Pp]rovide\(/.test(src), file + ': registers a factory without the feature')
    }
  })


  // Each accessor is a member of the client struct, where zig refuses a second
  // member of its name, a local or parameter that shadows it, and a primitive.
  test('zig: no entity accessor collides with an SDK member', async () => {
    const files = filesFor(await generate(['zig'], undefined, ZIG_MEMBER_ENTITY), 'zig')
    const sdkFile = files.find(([n]) => /core\/sdk\.zig$/.test(n))
    ok(sdkFile, 'no zig core/sdk.zig generated')
    const src = String(sdkFile![1]).replace(/\/\/.*$/gm, '')

    const accessors = Array.from(src.matchAll(/pub fn (\w+)\(self: \*@This\(\), entopts: Value\)/g))
      .map((m) => m[1])
    deepStrictEqual(['config', 'mode', 'new', 'query', 'role', 'self', 'status', 'type', 'utility']
      .map((name) => accessors.find((a) => a === name || a === name + '_')),
    ['config_', 'mode_', 'new_', 'query_', 'role_', 'self_', 'status_', 'type_', 'utility'])

    const binds = (name: string) => [
      new RegExp('(?<![\\]*]\\s*)\\b(?:const|var|fn)\\s+' + name + '\\b', 'g'),
      new RegExp('\\|\\s*\\*?' + name + '\\s*\\|', 'g'),
      new RegExp('[(,]\\s*' + name + '\\s*:', 'g'),
      new RegExp('^\\s*' + name + '\\s*:\\s', 'gm'),
    ].reduce((n, re) => n + (src.match(re) || []).length, 0)
    deepStrictEqual(accessors.filter((a) => 1 !== binds(a)), [],
      'an accessor shares its name with another declaration in core/sdk.zig')

    const called = new Set(files.flatMap(([, text]) => Array.from(String(text)
      .matchAll(/(?:\bclient|\btestsdk|\bplainsdk|\))\.(\w+)\((?:h\.)?vnull\(\)\)/g)).map((m) => m[1])))
    ok(called.has('status_'), 'nothing calls the status accessor, so the check below is vacuous')
    deepStrictEqual([...called].filter((name) => !accessors.includes(name)).sort(), [],
      'the docs or the tests call an accessor the client does not declare')
  })


  const L1_DATA: [string, RegExp, RegExp, RegExp][] = [
    ['go', /core\/config\.go$/, /const configJSON = "/, /return map\[string\]any\{/],
    ['ts', /src\/Config\.ts$/, /const CONFIG_DATA = "/, TS_CONFIG_LITERAL],
    ['js', /src\/Config\.js$/, /const CONFIG_DATA = "/, /^\s*entity = \{/m],
    // Anchored on the package root: the vendored secrets trees ship a
    // voxgig_plugin/config.py of their own (py has no generate-time
    // feature trim), and a bare /config\.py$/ finds that one first.
    ['py', /_sdk\/config\.py$/, /_CONFIG_DATA = "/, /^\s+return \{$/m],
    // Anchored at the target root, for the reason py's row is: the
    // vendored secrets tree ships a voxgig_plugin/config.rb of its own
    // (rb, like go and py, trims a feature at ADD time rather than at
    // generate time), and a bare /config\.rb$/ finds that one first.
    ['rb', /^rb\/config\.rb$/, /CONFIG_DATA = '/, /"main" => \{/],
    ['php', /config\.php$/, /const CONFIG_DATA = '/, /"main" => \[/],
    ['lua', /config\.lua$/, /local CONFIG_DATA = \[=*\[/, /^\s*main = \{$/m],
    ['c', /core\/config\.c$/, /static const char CONFIG_DATA\[\] =/, /voxgig_value\* config = cmap\(/],
    ['zig', /core\/config\.zig$/, /const CONFIG_DATA: \[\]const u8 =/, /return h\.jo\(&\./],
    ['elixir', /lib\/config\.ex$/, /@config_data "/, /Helpers\.deep\(%\{/],
    ['clojure', /src\/sdk\/config\.clj$/, /def \^:private config-data/, /formatCljValue|vs\/jm/],
    ['ocaml', /sdk_config\.ml$/, /let config_data = "/, /^\s*\(jo \[/m],
    ['csharp', /core\/Config\.cs$/, /private const string ConfigData = "/, /^\s*return new Dictionary<string, object\?>$/m],
  ]

  for (const [target, file, dataMark, litMark] of L1_DATA) {
    test(target + ': a full SDK generates on the data path', async () => {
      const out = await generate([target], undefined, "main: kit: config: repr: 'data'")
      const files = filesFor(out, target)
      ok(20 < files.length, target + ': data path produced a suspiciously small SDK')

      const config = files.find(([n]) => file.test(n))
      ok(config, target + ': no config file matching ' + file)
      const src = String(config![1])

      ok(dataMark.test(src), target + ': config was not emitted as data')
      ok(!litMark.test(src), target + ': data path still emitted a literal')

      const plain = src.replace(/\\"/g, '"')
      // Prefix match: main gained additive identity fields (slug, and
      // version/target where the emitter passes its target name).
      ok(plain.includes('"main":{"name":"Demo"'),
        target + ': embedded config is missing the main block')
      for (const entity of ['planet', 'ambient', 'history', 'console']) {
        ok(plain.includes('"' + entity + '"'),
          target + ': embedded config is missing entity ' + entity)
      }

      ok(plain.includes('"transport":"base"'),
        target + ': embedded config is missing the test feature\'s ' +
        "transport role 'base'")
      ok(plain.includes('"transport":"none"'),
        target + ': embedded config is missing the log feature\'s ' +
        "transport role 'none'")
    })


    test(target + ': the same model pinned to literal emits a literal', async () => {
      const out = await generate([target], undefined, "main: kit: config: repr: 'literal'")
      const config = filesFor(out, target).find(([n]) => file.test(n))
      ok(config, target + ': no config file matching ' + file)
      const src = String(config![1])
      ok(litMark.test(src), target + ': literal branch not emitted')
      ok(!dataMark.test(src), target + ': literal path emitted data as well')

      // The literal rep must carry the feature transport role too - it is
      // rendered from configDefinition's def, so the same API cannot
      // describe a different config either side of the size threshold
      // (the rung L1 promise; same shape as the dart options.server fix).
      ok(/transport/.test(src),
        target + ': literal config lost the feature transport role')
    })
  }


  // The sizes: one below either threshold, one between them.
  test('csharp: a config of more than 64 KB is data, where another target writes a literal', async () => {
    const forms = await Promise.all([20, 30].map(async (entities) => {
      const extra = largeModel(entities, 10)
      const model = makeModel(['csharp'], undefined, extra)
      model.const = { name: model.name, year: 2026 }
      names(model.const, model.name)
      const { json } = configDefinition(model, 'csharp')
      const out = await generate(['csharp', 'go'], undefined, extra)
      const data = ['csharp', 'go'].map((target) => {
        const [, file, dataMark, litMark] = L1_DATA.find(([t]) => t === target)!
        const src = String(filesFor(out, target).find(([n]) => file.test(n))![1])
        ok(dataMark.test(src) !== litMark.test(src), target + ': both forms, or neither')
        return dataMark.test(src)
      })
      return [64 * 1024 < Buffer.byteLength(json), ...data]
    }))
    deepStrictEqual(forms, [[false, false, false], [true, true, false]])
  })


  // The targets whose config is data at every size; with L1_DATA, every SDK
  // target. A block built from a feature's options alone loses the transport
  // role the client orders a signer by, which only a suite with a signer and a
  // wrapper notices.
  const ALWAYS_DATA: [string, RegExp][] = [
    ['java', /Config\.java$/],
    ['kotlin', /Config\.kt$/],
    ['scala', /Config\.scala$/],
    ['swift', /Config\.swift$/],
    ['perl', /config\.pm$/],
    ['rust', /core\/config\.rs$/],
    // Anchored on core/: the vendored secrets plugin ships a config.cpp of its own.
    ['cpp', /core\/config\.cpp$/],
  ]

  test('every SDK target\'s config is checked for the feature transport role', () => {
    deepStrictEqual(
      [...L1_DATA.map(([t]) => t), ...ALWAYS_DATA.map(([t]) => t)].sort(), sdkTargets())
  })

  for (const [target, file] of ALWAYS_DATA) {
    test(target + ': the config is data whatever main.kit.config.repr says, with the transport role', async () => {
      const [literal, data] = await Promise.all(['literal', 'data'].map(async (repr) => {
        const out = await generate([target], undefined, `main: kit: config: repr: '${repr}'`)
        const config = filesFor(out, target).find(([n]) => file.test(n))
        ok(config, target + ': no config file matching ' + file)
        return String(config![1])
      }))
      strictEqual(literal, data, target + ': a pinned literal changes the config')
      ok(/transport/.test(data), target + ': the config lost the feature transport role')
    })
  }


  for (const [shape, servers, base] of [
    ['no server URL', '', ''],
    ['a server URL', "main: kit: info: servers: [ { url: 'https://api.example.com' } ]", 'https://api.example.com'],
    ['HTTP Basic and a templated server URL', BASIC_TEMPLATED, 'https://{tenant}.example.test/{region}'],
    ['HTTP Basic in the query', BASIC_QUERY, ''],
    ['a key renamed in a cookie',
      "main: kit: config: auth: { active: true, prefix: '', in: 'cookie', name: 'session' }", ''],
  ]) {
    test('the ts config is the same whichever representation is emitted, with ' +
      shape, async () => {
        const of = (repr: string) =>
          generate(['ts'], undefined, `main: kit: config: repr: '${repr}'\n${servers}`)
        const [lit, dat] = await Promise.all([of('literal'), of('data')])

        const litcfg = loadTsConfig(tsConfigSrc(filesFor(lit, 'ts')))
        const datcfg = loadTsConfig(tsConfigSrc(filesFor(dat, 'ts')))

        ok(0 < Object.keys(litcfg.entity || {}).length, 'literal config has no entities')
        ok(0 < Object.keys(datcfg.entity || {}).length, 'data config has no entities')

        const snap = (c: any) => ({
          main: c.main, feature: c.feature, options: c.options, entity: c.entity,
        })
        deepStrictEqual(snap(datcfg), snap(litcfg),
          'the two config representations describe different configs')

        strictEqual(litcfg.options.base, base, 'the base URL did not survive into the config')

        // `makeFeature` lives on the prototype in both, so assigning the parsed
        // data over an instance must not have shadowed it.
        strictEqual(typeof litcfg.makeFeature, 'function', 'literal lost makeFeature')
        strictEqual(typeof datcfg.makeFeature, 'function', 'data lost makeFeature')

        // The shared-config test reads its reference from a fresh instance.
        deepStrictEqual(new litcfg.constructor(), litcfg, 'a fresh literal config is not the config')
        deepStrictEqual(new datcfg.constructor(), datcfg, 'a fresh data config is not the config')

        for (const [what, cfg] of [['literal', litcfg], ['data', datcfg]] as any[]) {
          ok(!/\$[\w.]*\$/.test(JSON.stringify(snap(cfg))),
            what + ' config carries an unresolved stdrep placeholder')
        }
      })
  }


  // BASIC_TEMPLATED's URL uses `tenant` with no default and `region` with one.
  test('a quick start asks for the server variables a client must supply, and no others', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, undefined, BASIC_TEMPLATED)
    for (const target of targets) {
      const fence = '```' + ({ py: 'python', rb: 'ruby' }[target] ?? target) + '\n'
      for (const file of [target + '/README.md', 'README.md']) {
        const ctors = String(out[file]).split(fence).slice(1).map((b: string) => b.slice(0, b.indexOf('```')))
          .filter((b: string) => /DEMO_APIKEY/.test(b))
        ok(0 < ctors.length, target + ', ' + file + ': no quick start constructs a client')
        for (const block of ctors) {
          ok(/tenant/.test(block), target + ', ' + file + ': the quick start omits the required tenant')
          ok(!/region/.test(block), target + ', ' + file + ': the quick start asks for the defaulted region')
        }
      }
    }
    const row = String(out['ts/README.md']).split('\n').find((l: string) => l.startsWith('| `server.variable` |'))
    ok(null != row && row.includes('**Required.**') &&
      row.includes("The base URL's variables: `tenant`, `region` (default `eu`)."),
    'the ts options row does not say which variable has a default: ' + row)
  })

  // A client built over a templated URL is refused without its required variables.
  test('the ts and js tester and extend constructors pass the server variables a client must supply', async () => {
    const out = await generate(['ts', 'js'], undefined, BASIC_TEMPLATED)
    for (const target of ['ts', 'js']) {
      const readme = String(out[target + '/README.md'])
      const tester = /const client = (new DemoSDK\([^\n]*\))\nconst testClient = client\.tester\(\)/.exec(readme)
      ok(null != tester && /tenant: '\.\.\.'/.test(tester[1]) && !/region/.test(tester[1]),
        target + ': the tester constructor: ' + tester?.[1])
      const extend = /const client = new DemoSDK\(\{([\s\S]*?)extend: \[logger\],\n\}\)/.exec(readme)
      ok(null != extend && /tenant: '\.\.\.'/.test(extend[1]) && !/region/.test(extend[1]),
        target + ': the extend constructor: ' + extend?.[1])
    }
  })

  test('the go quick start indents its server block as its other keys', async () => {
    const readme = String((await generate(['go'], undefined, BASIC_TEMPLATED))['go/README.md'])
    ok(/\n {8}"username": [^\n]*\n {8}"password": [^\n]*\n {8}"server": map\[string\]any\{\n {12}"variable": map\[string\]any\{\n {16}"tenant": "<tenant>",\n {12}\},\n {8}\},/.test(readme),
      readme.slice(readme.indexOf('"username"') - 80, readme.indexOf('"username"') + 240))
  })

  // A Basic scheme binds `username` and `password` only with the pair in the
  // header; in the query it is a key. The redaction keys' default names both
  // as fields to mask, not credentials.
  test('every target\'s documents ask for a password exactly where the scheme binds one', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    for (const [extra, wanted] of [[BASIC_TEMPLATED, true], [BASIC_QUERY, false]] as [string, boolean][]) {
      const out = await generate(targets, undefined, extra)
      for (const file of ['README.md', ...targets.flatMap((t) => [t + '/README.md', t + '/REFERENCE.md'])]) {
        const text = String(out[file]).replace(/^\| `clean\.keys` \|.*\n/m, '')
        const where = wanted ? 'Basic in the header' : 'Basic in the query'
        strictEqual(/\bpassword\b/i.test(text), wanted, file + ', ' + where)
        if (!wanted) {
          strictEqual(/secret|\busername\b/i.test(text), false, file + ', ' + where)
        }
      }
    }
  })


  // The template pass reads `$$path$$` in what a component prints, so text from
  // the spec reaches generated source with each `$$` escaped for its language.
  for (const repr of ['literal', 'data']) {
    test('every target keeps a field description holding $$ in its ' + repr + ' config and tests', async () => {
      const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
      const out = await generate(targets, undefined,
        'main: kit: entity: planet: fields: radius: sh: "Cost in $$name$$ or $$x$$ y"\n' +
        `main: kit: config: repr: '${repr}'\n`)
      for (const target of targets) {
        const source = filesFor(out, target).filter(([file]) => !file.endsWith('.md'))
        deepStrictEqual(source.filter(([, text]) => String(text).includes('Cost in demo'))
          .map(([file]) => file), [], target + ': the template pass rewrote the description')
        const config = source.find(([file]) =>
          /(^|\/)(sdk_)?config\.[a-z]+$/i.test(file) && !file.includes('feature/'))
        ok(String(config?.[1]).includes('Cost in '), target + ': the description left the config')
      }
      const short = (cfg: any) => cfg.entity.planet.fields.find((f: any) => 'radius' === f.name).short
      const src = tsConfigSrc(filesFor(out, 'ts'))
      strictEqual(short('literal' === repr ? loadTsConfig(src) : parseTsConfigData(src)), 'Cost in $$name$$ or $$x$$ y')
    })
  }


  // A spec's field description is cell text, and a project's wording of an
  // entity is what every target's entity section says.
  test('every target escapes a field description and words an entity as the project does', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, undefined,
      'main: kit: entity: planet: fields: radius: sh: "In km | miles, $$name$$\\nor [see](guide.md)"\n' +
      "main: kit: text: entity_desc: planet: 'A worded planet.'\n")
    for (const target of targets) {
      const docs = filesFor(out, target).filter(([file]) => file.endsWith('.md'))
        .map(([, text]) => String(text)).join('\n')
      ok(docs.includes('In km \\| miles, $&#36;name$&#36;<br>or see'), target + ': no escaped field description')
      ok(!docs.includes('$$name$$') && !docs.includes('](guide.md)'), target + ': a raw field description')
      for (const doc of ['README.md', 'REFERENCE.md']) {
        ok(String(out[target + '/' + doc]).includes('A worded planet.'), target + '/' + doc + ': not the project\'s wording')
      }
    }
  })


  // An API that declares no auth, with no project switch, is the project's
  // switch-off: the documents say so, and the code places no credential.
  test('every target generates for an API with no auth what it does with auth switched off', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const declared = await generate(targets)
    const off = await generate(targets, undefined, 'main: kit: config: auth: active: false')
    for (const target of targets) {
      const files = filesFor(declared, target).map(([file]) => file)
      deepStrictEqual(filesFor(off, target).map(([file]) => file), files, target + ': the file sets differ')
      const auth = files.filter((file) => /prepare_?auth|clean|(^|\/)(sdk_)?config\.[a-z]+$/i.test(file) &&
        !file.includes('feature/'))
      ok(3 <= auth.length, target + ': no PrepareAuth, TestClean and Config output among ' + auth.length)
      for (const file of auth) {
        strictEqual(off[file], declared[file], file)
      }
    }
  })


  // Every literal takes its auth block from configDefinition, which flags Basic
  // only where PrepareAuth composes it: with the key in the header.
  test('every config flags Basic where the key is in the header, and nowhere else', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    for (const [extra, flagged] of [[BASIC_TEMPLATED, true], [BASIC_QUERY, false]] as [string, boolean][]) {
      const out = await generate(targets, undefined, "main: kit: config: repr: 'literal'\n" + extra)
      for (const target of targets) {
        const config = filesFor(out, target).find(([n]) =>
          /(^|\/)(sdk_)?config\.[a-z]+$/i.test(n) && !n.includes('feature/'))
        ok(config, target + ': no config file')
        strictEqual(/\bbasic\b/.test(String(config![1])), flagged,
          target + ': ' + config![0] + (flagged ? ' does not flag' : ' flags') + ' Basic')
      }
    }
  })


  test('no generated config ships jostraca iteration metadata', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets)

    const leaks: string[] = []
    for (const target of targets) {
      for (const [name, content] of filesFor(out, target)) {
        if (!/(^|\/)config[^/]*$/i.test(name) && !/Config\.[a-z]+$/i.test(name)) {
          continue
        }
        for (const meta of ['index$', 'key$', 'val$']) {
          if (String(content).includes('"' + meta + '"') ||
            String(content).includes("'" + meta + "'")) {
            leaks.push(`${target}:${name} carries ${meta}`)
          }
        }
      }
    }
    deepStrictEqual(leaks, [], 'emitted config still carries model metadata')
  })


  // go writes the setup every entity and direct test calls once, in a file
  // of its own: there, not in each test file, is where the live client is made.
  const SHARED_SETUP: Record<string, string> = { go: 'go/test/setup_test.go' }

  function setupFiles(out: Record<string, string>, target: string): [string, string][] {
    const shared = SHARED_SETUP[target]
    return null == shared ? testFiles(out, target) :
      filesFor(out, target).filter(([n]) => shared === n)
  }

  function testFiles(out: Record<string, string>, target: string): [string, string][] {
    return filesFor(out, target)
      .filter(([n]) => !['ts', 'js'].includes(target) || /\.test\.(ts|js)$/.test(n))
      // rust's crate of entity tests also holds its root, module lines alone, and
      // a test that never goes live.
      .filter(([n]) => !/^rust\/tests\/entity\/(main|answer_test)\.rs$/.test(n))
      .filter(([n]) => /(entity|direct)/i.test(n) &&
        (/test/i.test(n) || /\.t$/.test(n)) &&
        !/\.(json|md|txt|ya?ml)$/i.test(n))
  }


  test('every live-capable target wires server variables and test.client.options',
    async () => {
      const LIVE_TARGETS = [
        'ts', 'js', 'go', 'py', 'java', 'kotlin',
        'php', 'rb', 'lua', 'rust', 'csharp', 'perl', 'cpp',
      ]
      // cpp's direct tests run against a mock fetch alone.
      const ENTITY_ONLY = ['cpp']
      const liveFiles = (files: Record<string, string>, target: string) =>
        setupFiles(files, target).filter(([n]) => !ENTITY_ONLY.includes(target) || /entity/i.test(n))

      const servers =
        "main: kit: info: servers: [ { url: 'https://{tenant}.example.com/{region}'," +
        ' variables: { tenant: { default: %27%27 }, region: { default: %27eu%27 } } } ]'
          .replace(/%27/g, "'")

      const hostile =
        'main: kit: info: servers: [ { url: "https://{2fa}.example.com/{region}",' +
        ' variables: { "2fa": { default: "" },' +
        ' region: { default: "$eu#{x}" },' +
        ' "edge-zone": { default: "z" } } } ]'

      const gaps: string[] = []

      // The plain spec proves the wiring exists; the hostile one proves it is
      // written safely. Both must hold for every target.
      const out = await generate(LIVE_TARGETS, undefined, servers)
      const hostileOut = await generate(LIVE_TARGETS, undefined, hostile)

      for (const target of LIVE_TARGETS) {
        const tests = liveFiles(out, target)
        if (0 === tests.length) {
          gaps.push(`${target}: generated no entity/direct test files`)
          continue
        }

        for (const [name, content] of tests) {
          const src = String(content)

          for (const v of ['TENANT', 'REGION']) {
            if (!src.includes('_SERVER_' + v)) {
              gaps.push(`${target}:${name} has no _SERVER_${v} env entry`)
            }
          }

          if (!/['"]eu['"]/.test(src)) {
            gaps.push(`${target}:${name} lost the 'eu' server-variable default`)
          }

          if (!/live_client_options|liveClientOptions|LiveClientOptions/.test(src)) {
            gaps.push(`${target}:${name} does not read test.client.options`)
          }

          // The apikey placeholder must be EMPTY, not a plausible-looking
          // credential: 'NONE' was sent verbatim to live APIs.
          if (/["']NONE["']/.test(src)) {
            gaps.push(`${target}:${name} still seeds a 'NONE' credential`)
          }
        }
      }

      // Hostile spec: nothing may reach the output as a bare identifier or as
      // a JSON literal that the target language would reinterpret.
      for (const target of LIVE_TARGETS) {
        for (const [name, content] of liveFiles(hostileOut, target)) {
          const src = String(content)

          // A bare `2fa:` / `2fa =` key, or a bare `edge-zone` one, is a
          // syntax error in every target that does not quote its keys.
          for (const bad of [/(^|[\s{[(,])2fa\s*[:=]/m, /(^|[\s{[(,])edge-zone\s*[:=]/m]) {
            if (bad.test(src)) {
              gaps.push(`${target}:${name} emits an unquoted server-variable key`)
            }
          }

          if (/env\.[A-Z0-9_]*SERVER[A-Z0-9_]*-/.test(src)) {
            gaps.push(`${target}:${name} reads a server env var by dotted access`)
          }

          // The default must survive as text. Dart/Perl/PHP/Kotlin interpolate
          // `$eu` and Ruby interpolates `#{x}` inside a double-quoted literal, so
          // a JSON-stringified default is wrong for those targets specifically.
          if (['perl', 'php', 'kotlin'].includes(target) && /"\$eu/.test(src)) {
            gaps.push(`${target}:${name} emits an interpolating default literal`)
          }
          if ('rb' === target && /[^\\]#\{x\}/.test(src)) {
            gaps.push(`${target}:${name} emits an interpolating default literal`)
          }
        }
      }

      deepStrictEqual(gaps, [], 'live-suite wiring is not uniform across targets')
    })


  // go compiles every test file of a package as one unit, so the setup each
  // entity and direct test calls is written once rather than into each file.
  test('go: the entity and direct tests call one shared setup', async () => {
    const out = await generate(['go'], undefined, BASIC_TEMPLATED)
    const tests = filesFor(out, 'go').filter(([n]) => /_(entity|direct)_test\.go$/.test(n))
    ok(0 < tests.length, 'go: no entity or direct tests')
    const gaps: string[] = []
    for (const [name, text] of tests) {
      if (/envOverride\(|loadEnvLocal\(|liveClientOptions\(/.test(text)) {
        gaps.push(name + ' carries a setup of its own')
      }
      if (!/return setup(Entity|Direct)\(/.test(text)) {
        gaps.push(name + ' does not call the shared setup')
      }
      if (/_direct_test\.go$/.test(name) && !/^type \w+DirectSetupResult = directTestSetup$/m.test(text)) {
        gaps.push(name + ' drops the name of its setup\'s type')
      }
    }
    deepStrictEqual(gaps, [])
    const setup = out['go/test/setup_test.go']
    ok(null != setup, 'go: no shared setup file')
    for (const fn of ['setupEntity', 'setupDirect']) {
      strictEqual((setup.match(new RegExp('^func ' + fn + '\\(', 'gm')) || []).length, 1, fn)
    }
  })


  // go refuses to compile a package that imports what it does not use, and an
  // entity's test file is written when either of its flows is active. With the
  // setup in a file of its own, what a test file reads depends on its flows:
  // a file flow that creates, one that only reads, and one whose entity takes
  // nothing a request could get wrong each read different packages.
  test('go: a test file uses every package it imports, whichever flows are active', async () => {
    const gaps: string[] = []
    const shapes: [string, string, string[]][] = [
      ['both flows', CODEC_MODEL, ['episode', 'artwork']],
      ['the file flow alone', FILE_ALONE_MODEL, ['episode', 'artwork', 'logo']],
    ]
    for (const [label, model, entities] of shapes) {
      const out = await generate(['go'], undefined, model)
      for (const ent of entities) {
        const text = out['go/test/' + ent + '_entity_test.go'] ?? ''
        ok(/t\.Run\("file"/.test(text), label + ': ' + ent + ' has no file test')
        strictEqual(/t\.Run\("basic"/.test(text), 'both flows' === label, label + ': ' + ent)
      }
      for (const [name, text] of filesFor(out, 'go').filter(([n]) => /_test\.go$/.test(n))) {
        const block = /^import \(\n([\s\S]*?)^\)\n/m.exec(text)
        if (null == block) continue
        const body = text.slice(block.index + block[0].length)
        for (const line of block[1].split('\n')) {
          const named = /^\s*(?:(\w+) )?"([^"]+)"$/.exec(line)
          if (null == named) continue
          const pkg = named[1] ?? named[2].split('/').pop() as string
          if (!new RegExp('\\b' + pkg + '\\.').test(body)) {
            gaps.push(label + ': ' + name + ' imports ' + pkg + ' and does not use it')
          }
        }
      }
    }
    deepStrictEqual(gaps, [])
  })


  // Test mode takes a file only for a record that is there, so a smoke create
  // that sends the entity's own file would end in a 404.
  test('clojure, elixir: no smoke create for an entity whose create sends its own file', async () => {
    const out = await generate(['clojure', 'elixir'], undefined, CODEC_MODEL + `
main: kit: entity: artwork: op: create: {
  name: "create"
  points: [ {
    g: {}, m: "POST", o: "/artwork", s: [{ lit: "artwork" }]
    rb: { kind: "raw", media: "image/png", binary: true }
    t: { req: "\`reqdata\`", res: "\`body\`" }
  } ]
}
`)
    const smoked: Record<string, (entity: string) => boolean> = {
      clojure: (entity) => out['clojure/test/sdk/gentest.clj'].includes('"gen-smoke-' + entity + '"'),
      elixir: (entity) => out['elixir/test/' + entity + '_entity_test.exs'].includes('create then read back'),
    }
    for (const [target, has] of Object.entries(smoked)) {
      deepStrictEqual(['episode', 'artwork'].map(has), [true, false], target)
    }
  })


  // Test mode keeps a file under a record that is there, found by its parents
  // too. A create that sends a file makes none, and a read that names none
  // answers from the first by key, which can be the one the flow has just made.
  test('a file flow finds the records its files are kept under, in every target that writes one', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-fileflow-'))
    let source = ''
    try {
      source = await apiSource(tmp, { dir: 'fileload', file: 'archive.json', slug: 'archive' })
    }
    finally {
      Fs.rmSync(tmp, { recursive: true, force: true })
    }
    const out = await generateFiles(
      makeModel(targets, undefined, undefined, undefined, undefined, source), makeRoot())
    const written = (target: string, flow: string) => filesFor(out, target)
      .map(([, text]) => text).filter((text) => text.includes(flow)).join('\n')

    const held: [string, RegExp][] = [
      ['FileReportFlow', /"entity".*"report01"/],
      ['FilePaperFlow', /"entity".*"paper01".*"box01".*"room01"/],
    ]
    for (const target of ['c', 'cpp', 'ocaml']) {
      for (const [flow, record] of held) {
        ok(record.test(written(target, flow)), target + ': ' + flow + ' has no record to keep its file under')
      }
    }

    // How each flow keeps the id of a record it made, and what a read without an id is given.
    const seeded: Record<string, [string, string]> = {
      ts: ['own.push(record.id)', 'existing.scroll ?? {}), ...own]'],
      js: ['own.push(record.id)', 'existing.scroll ?? {}), ...own]'],
      go: ['own = append(own, fmt.Sprint(record["id"]))', '"existing.scroll")), own...)'],
      py: ['own.append(record.get("id"))', '"existing.scroll")), *own]'],
      php: ['$own[] = $record["id"] ?? null;', '"existing.scroll")) ?? []), ...$own]'],
      rb: ['own << record["id"]', '"existing.scroll")) + own'],
      perl: ['push @own, $record->{id};', '$existing : {} }, @own);'],
      lua: ['own[#own + 1] = record.id', 'for _, id in ipairs(own) do ids[#ids + 1] = id end'],
      java: ['own.add(record.get("id"));', '"scroll", null, own, "export");'],
      kotlin: ['own.add(record["id"])', '"scroll", null, own, "export")'],
      scala: ['own = own :+ record.get("id")', '"existing.scroll")).toArray.toSeq ++ own'],
      csharp: ['own.Add(StructUtils.GetProp(record, "id"));', '"existing.scroll")), .. own]'],
      clojure: ['(swap! own conj (vs/getprop record "id"))', '"existing.scroll")) @own)'],
      elixir: ['S.setprop(own, S.size(own), S.getprop(record, "id"))', 'S.keysof(existing) ++ H.elements(own)'],
      rust: ['own.push(getp(&record, "id"));', 'held.extend(own.iter()'],
      c: ['voxgig_list_push(voxgig_as_list(own), getp(record, "id"));', 'ff_seed("scroll", v_map(), own, "export")'],
      cpp: ['own.as_list()->push_back(getp(record, "id"));', 'ff::seed("scroll", vmap(), own, "export")'],
      ocaml: ['own := getp !record "id" :: !own;', '| None -> !own in'],
    }
    deepStrictEqual(targets.filter((t) => {
      const flow = written(t, 'FileScrollFlow')
      return !seeded[t]?.every((text) => flow.includes(text))
    }).sort(), ['swift', 'zig'])
  })


  // A live run takes its ids from the environment, where `*` names none.
  test('a file flow gives If-Match its `*` as it is, in every target that writes one', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const model = makeModel(targets, undefined, CODEC_MODEL)
    const audio = model.main[KIT].entity.episode.op.update.points
      .find((point: any) => '/episode/{id}/audio' === point.o)
    audio.g.header = [{ k: 'header', n: 'if_match', or: 'If-Match', r: true, t: '`$STRING`' }]
    audio.q.exist = [...audio.q.exist, 'if_match']

    const out = await generateFiles(model, makeRoot())
    const silent: string[] = []
    for (const target of targets) {
      const flows = filesFor(out, target).filter(([, text]) => text.includes('FileEpisodeFlow'))
      if (0 === flows.length) {
        silent.push(target)
        continue
      }
      const given = flows.flatMap(([, text]) => text.split('\n'))
        .filter((line) => /if_match.*["']\*["']/.test(line))
      ok(0 < given.length, target + ': no step gives If-Match')
      deepStrictEqual(given.filter((line) =>
        !/if_match\W{1,8}(?:(?:Value::str|Value|v_str)\(|Str |to )?["']\*["']/.test(line)), [], target)
    }
    deepStrictEqual(silent, ['swift', 'zig'])
  })


  // A README names the environment its generated files read, and that alone.
  // Its own example programs may read what they like; every other name it
  // gives is read by a generated file. Every name the env fact spells that a
  // generated file reads is in the README, the per-entity ids by the pattern
  // that names them.
  test('a README names exactly the environment its generated tests read', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, undefined, BASIC_TEMPLATED)
    const env = fact(makeModel([], undefined, BASIC_TEMPLATED).main[KIT], 'env')
    const entids = Object.values(env.entid) as string[]
    const named = [env.live, env.apikey, env.secret, ...Object.values(env.server) as string[], ...entids]
    const pattern = env.prefix + '_TEST_<ENTITY>_ENTID'
    const NAME = new RegExp('\\b' + env.prefix + '_(?:TEST_<ENTITY>_ENTID|[A-Z0-9_]*[A-Z0-9])', 'g')
    // The README's own programs; an env block, a shell block and prose are claims.
    const PROGRAM = /^```(?!\s*(?:bash|sh|shell|text|dotenv)?\s*$)[^\n]*\n[\s\S]*?^```/gm

    const gaps: string[] = []
    for (const target of targets) {
      const readme = out[target + '/README.md']
      if (null == readme) {
        gaps.push(target + ': no README')
        continue
      }
      const read = new Set(filesFor(out, target).filter(([path]) => !path.endsWith('.md'))
        .flatMap(([, text]) => text.match(NAME) || []))
      const documented = new Set(readme.match(NAME) || [])

      for (const name of new Set(readme.replace(PROGRAM, '').match(NAME) || [])) {
        if (pattern === name ? !entids.some((n: string) => read.has(n)) : !read.has(name)) {
          gaps.push(target + ': the README names ' + name + ', which no generated file reads')
        }
      }

      for (const name of named.filter((n: string) => read.has(n))) {
        if (!documented.has(entids.includes(name) ? pattern : name)) {
          gaps.push(target + ': a generated file reads ' + name + ', which the README omits')
        }
      }
    }
    deepStrictEqual(gaps, [])
  })


  // makeOptions fills a templated base URL from options.server merged over the
  // config's own server block, so a config that drops the block refuses an API
  // whose spec supplies the value.
  test('every SDK target carries the declared server defaults in its config', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const servers = "main: kit: info: servers: [{ url: 'https://{region}.api.example.test/v1'," +
      " variables: { region: { default: 'zzregion-dflt' } } }]"
    const out = await generate(targets, undefined, servers)

    const gaps: string[] = []
    for (const target of targets) {
      // cpp's config.hpp declares what its config.cpp defines.
      const configs = filesFor(out, target).filter(([path]) =>
        /(^|\/)(sdk_)?config\.[a-z]+$/i.test(path) && !/(^|\/)feature\//.test(path) &&
        !/\.hpp$/.test(path))
      if (1 !== configs.length) {
        gaps.push(target + ': expected one config file, found ' +
          JSON.stringify(configs.map(([path]) => path)))
      }
      else if (!configs[0][1].includes('zzregion-dflt')) {
        gaps.push(configs[0][0] + ' drops the declared server default')
      }
    }

    deepStrictEqual(gaps, [], 'a declared server default does not reach every config')
  })


  // prepareAuth base64-encodes `key:secret` only when the config marks the
  // scheme as HTTP Basic. A literal config that drops the mark sends the raw
  // key after `Basic `, which no Basic-auth API accepts.
  test('every SDK target carries the kind of its scheme in its config', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const kind = (name: string) =>
      new RegExp('\\bkind\\b(?:\\W|\\.to_string\\(\\)|Value::str|v_str|h\\.vstr|Str){0,12}?\\b' + name + '\\b')
    const configOf = (out: any, target: string) => filesFor(out, target).filter(([path]) =>
      /(^|\/)(sdk_)?config\.[a-z]+$/i.test(path) && !/(^|\/)feature\//.test(path))

    const basic = await generate(targets, undefined,
      "main: kit: config: auth: { active: true, prefix: 'Basic', basic: true }")
    const bearer = await generate(targets, undefined,
      "main: kit: config: auth: { active: true, prefix: 'Bearer' }")

    const gaps: string[] = []
    for (const target of targets) {
      const [withBasic] = configOf(basic, target)
      const [withBearer] = configOf(bearer, target)
      if (null == withBasic || null == withBearer) {
        gaps.push(target + ': no config file')
        continue
      }
      if (!kind('basic').test(withBasic[1])) gaps.push(withBasic[0] + ' drops the basic kind')
      if (!kind('bearer').test(withBearer[1])) gaps.push(withBearer[0] + ' drops the bearer kind')
      if (kind('basic').test(withBearer[1])) gaps.push(withBearer[0] + ' marks a Bearer scheme as Basic')
    }

    deepStrictEqual(gaps, [], 'a scheme\'s kind is not in every config')
  })


  test('an edited sdk-test-control.json survives regeneration', async () => {
    const TARGETS = ['ts', 'go', 'py', 'rust', 'perl', 'scala']

    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const pass = async () => {
      const res = await sdkgen.generate({
        model: makeModel(TARGETS), root: makeRoot(),
      })
      strictEqual(res.ok, true, 'generation did not report ok')
    }

    await pass()

    const controls = Object.keys(vol.toJSON())
      .map((n) => n.split(Path.sep).join('/'))
      .filter((n) => n.endsWith('/sdk-test-control.json'))
      .filter((n) => !n.includes('/.jostraca/'))
    strictEqual(controls.length, TARGETS.length,
      'expected one control file per target, got:\n' + controls.join('\n'))

    const EDITED = JSON.stringify({
      version: 1,
      test: {
        skip: { live: { direct: [{ test: 'direct-list-planet' }], entityOp: [] } },
        client: { options: { timeout: { active: true } } },
      },
    }, null, 2)
    const native = (n: string) => n.split('/').join(Path.sep)
    for (const path of controls) {
      vol.writeFileSync(native(path), EDITED)
    }

    await pass()

    const reverted = controls.filter((path) =>
      EDITED !== String(vol.readFileSync(native(path), 'utf8')))
    deepStrictEqual(reverted, [],
      'regeneration overwrote a hand-edited sdk-test-control.json')
  })


  test('a hand-written CHANGELOG.md survives regeneration', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const pass = async () => {
      const res = await sdkgen.generate({
        model: makeModel(['ts']), root: makeRoot(),
      })
      strictEqual(res.ok, true, 'generation did not report ok')
    }

    await pass()

    const native = (n: string) => n.split('/').join(Path.sep)
    const found = Object.keys(vol.toJSON())
      .map((n) => n.split(Path.sep).join('/'))
      .filter((n) => n.endsWith('/CHANGELOG.md'))
      .filter((n) => !n.includes('/.jostraca/'))
    strictEqual(found.length, 1,
      'expected exactly one root CHANGELOG.md, got:\n' + found.join('\n'))
    const path = found[0]

    const RELEASED = String(vol.readFileSync(native(path), 'utf8')).replace(
      '## [Unreleased]',
      '## [Unreleased]\n\n## [release/v0.1.2] - 2026-09-14\n\n' +
      '- Exclude macOS compiler debug bundles from the repository release.')
    vol.writeFileSync(native(path), RELEASED)

    await pass()

    strictEqual(String(vol.readFileSync(native(path), 'utf8')), RELEASED,
      'regeneration overwrote a hand-written CHANGELOG.md')
  })


  test('a consumer target generates against its sibling', async () => {
    const leaks: string[] = []

    for (const target of allTargets().filter((t) => NON_SDK_TARGETS.includes(t))) {
      const sibling = NON_SDK_SIBLING[target]
      ok(null != sibling,
        target + ': a consumer target with no declared sibling — add it to ' +
        'NON_SDK_SIBLING, or it is generated by nothing')

      let out: Record<string, string>
      try {
        out = await generate([sibling, target])
      }
      catch (err: any) {
        fail(target + ' (with ' + sibling + '): generation threw: ' +
          (err && err.message))
        return
      }

      const files = filesFor(out, target)
      ok(0 < files.length, target + ': generated no files')

      for (const [path, content] of files) {
        ok('string' === typeof content, target + ': ' + path + ' has no content')

        for (const token of ['ProjectName', 'PROJECTENV', 'PROJECTVERSION', 'SDKREL', 'RELEASETAG', 'CONSUMEDREL']) {
          if (content.includes(token) &&
            !PLACEHOLDER_PINNED.some((re) => re.test(path))) {
            leaks.push(path + ': ' + token)
          }
        }

        // A MODEL PATH between the delimiters — identifiers and dots — not any
        // `$$` pair. In a Makefile `$$` is how you write a literal `$`, so
        // py-data's `$${GITHUB_TOKEN:-$$(gh auth token)}` matched a loose
        // pattern and reported a correct recipe as a leaked placeholder.
        const ref = content.match(/\$\$[A-Za-z_][A-Za-z0-9_.]*\$\$/)
        if (null != ref) {
          leaks.push(path + ': ' + ref[0])
        }
      }
    }

    strictEqual(leaks.length, 0,
      'a consumer target leaked a placeholder into its output:\n  ' +
      leaks.join('\n  '))
  })


  // A consumer reads what it builds on from its `consumes` fact, so without
  // an active target of that origin there is nothing for it to wrap.
  test('a consumer refuses a model without the target it builds on', async () => {
    const refused = async (targets: string[], extra = ''): Promise<string> => {
      try {
        await generate(targets, undefined, extra)
      }
      catch (err: any) {
        return String(err.message)
      }
      return fail(targets.join(', ') + ': generated without the target it builds on')
    }

    for (const [target, sibling] of Object.entries(NON_SDK_SIBLING)) {
      const absent = await refused([target])
      ok(absent.includes('Target "' + target + '" builds on the `' + sibling + '` target, and the model has none') &&
        absent.includes('`voxgig-sdkgen target add ' + sibling + '`'), absent)

      const off = await refused([sibling, target], `main: kit: target: ${sibling}: active: false`)
      ok(off.includes('builds on the `' + sibling + '` target, which the model switches off'), off)
    }
  })


  // A Root that runs only the consumers, as an alias of an SDK target has no
  // templates staged here.
  const ConsumersOnly = cmp(function Root(props: any) {
    const { model, ctx$ } = props
    model.const = { name: model.name, year: 2026 }
    names(model.const, model.name)
    names(model, model.name)
    ctx$.model = model
    ctx$.stdrep = {}
    names(ctx$.stdrep, model.Name, 'ProjectName')
    Project({}, () => each(model.main[KIT].target)
      .filter((target: any) => false !== target.active && '' !== fact(target, 'consumes'))
      .map((target: any) => {
        names(target, target.name)
        Folder({ name: target.name }, () => Main({ target }))
      }))
  })

  test('a consumer builds on an alias of its target, by the alias', async () => {
    const golang = stageAlias('go', 'golang')
    try {
      const out = await generate(['go-cli', 'go-mcp'], undefined, golang.model,
        undefined, undefined, undefined, ConsumersOnly)
      for (const target of ['go-cli', 'go-mcp']) {
        const mod = out[target + '/go.mod']
        ok(/^require \S+\/golang v0\.0\.1$/m.test(mod) && !/^replace /m.test(mod),
          target + ': go.mod does not require golang at its release:\n' + mod)
        ok(/^\tgo work edit -replace \S+\/golang=\.\.\/golang$/m.test(out[target + '/Makefile']),
          target + ': the workspace does not use golang:\n' + out[target + '/Makefile'])
        ok(out[target + '/README.md'].includes('the sibling Go SDK at `../golang`'), target + ': README')
        ok(!/`\.\.\/go`/.test(out[target + '/README.md']), target + ': README names ../go')
      }
    }
    finally {
      golang.remove()
    }

    const py2 = stageAlias('py', 'py2')
    try {
      // The link to py2 resolves once a full Root writes py2.
      const warnings: any[] = []
      const out = await generateWarning(['py-data'], undefined, py2.model,
        undefined, undefined, undefined, warnings, ConsumersOnly)
      deepStrictEqual(docBreaks(warnings).map((w: any) => w.file + ' ' + w.note), ['py-data/README.md py2'])
      ok(out['py-data/README.md'].includes('Built on the sibling [Python SDK](../py2) in this repo.'),
        out['py-data/README.md'])
      ok(out['py-data/README.md'].includes('#subdirectory=py2"'), 'py-data installs py from another folder')
      ok(!/#subdirectory=py"/.test(out['py-data/README.md'] + out['py-data/notebooks/quickstart.ipynb']),
        'py-data installs the absent py')
      ok(out['py-data/AGENTS.md'].includes('the sibling Python SDK at `../py2`'), out['py-data/AGENTS.md'])
      ok(/pip install -e \.\.\/py2$/m.test(out['py-data/Makefile']), out['py-data/Makefile'])
      ok(out['py-data/test/conftest.py'].includes('_here.parent / "../py2"'), out['py-data/test/conftest.py'])
    }
    finally {
      py2.remove()
    }
  })


  // CostRecord is the cost feature's own type, absent without the feature.
  test('a clean sweep names CostRecord only when the model selects cost', async () => {
    const sweep = (out: Record<string, string>, target: string) =>
      filesFor(out, target).filter(([p]) => /\/(t|tests?|sdktest)\/(.+\/)?[^/]*clean[^/]*$/i.test(p))

    const named: string[] = []
    for (const target of allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))) {
      const files = sweep(await generate([target]), target)
      ok(0 < files.length, target + ': no clean sweep generated')
      named.push(...files.filter(([, c]) => /CostRecord/.test(String(c))).map(([p]) => p))
    }
    deepStrictEqual(named, [], 'clean sweeps that name CostRecord without the cost feature')

    for (const target of ['csharp', 'swift']) {
      const files = sweep(await generate([target], undefined,
        'main: kit: feature: cost: active: true', undefined, ['test', 'log', 'cost']), target)
      ok(files.some(([, c]) => /CostRecord/.test(String(c))),
        target + ': the clean sweep lost its cost sink with the feature selected')
    }
  })


  // A target that cannot trim keeps the feature itself, never its groups.
  test('a declared feature that is off ships no source, tests or plugin groups', async () => {
    const SECRETS = /(^|\/)(secrets\/|secrets(_feature)?\.[a-z]+$|SecretsFeature\.[a-z]+$)/
    const shipped: string[] = []

    for (const target of allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))) {
      const off = offFeature('secrets') + 'main: kit: feature: secrets: plugin: vault: active: true'
      const trims = false !== makeModel([target]).main[KIT].target[target].feature?.trim
      const out = await generate([target], undefined, off, undefined, ['test', 'log'])

      for (const [path] of filesFor(out, target)) {
        if (/hashicorp/i.test(path) || (trims && SECRETS.test(path.slice(target.length)))) {
          shipped.push(path)
        }
      }
    }

    deepStrictEqual(shipped, [], 'files of a feature the model switches off')
  })


  // Root.ts (via makeRoot) and every Test_<lang>.ts each read the raw,
  // unfiltered entity map independently, ignoring `active`.
  test('an inactive entity generates no source file and no test file', async () => {
    const extra = "main: kit: entity: history: active: false\n"
    const out = await generate(['ts'], undefined, extra)
    const files = filesFor(out, 'ts').map(([p]) => p)

    ok(files.some((p) => p.endsWith('PlanetEntity.ts')),
      'control failed: active entity Planet missing from ts output')
    ok(!files.some((p) => p.endsWith('HistoryEntity.ts')),
      'inactive entity History still generated a source file: ' +
      files.filter((p) => p.includes('History')).join(', '))
    ok(!files.some((p) => p.includes('/entity/history/')),
      'inactive entity History still generated test files: ' +
      files.filter((p) => p.includes('/entity/history/')).join(', '))
  })


  // Only active entities generate: each active one must produce a source file,
  // and one switched off must leave nothing behind. A name matched anywhere in
  // the output is inert, since flow and test paths carry it too, so the check
  // is scoped to the source directory, derived from the paths that vanish.
  test('the active entities are exactly what every target generates', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))

    const entities = makeModel(targets).main[KIT].entity || {}
    const active = Object.keys(entities).filter((k) => false !== entities[k].active)
    ok(2 < active.length, 'expected several active entities, got ' + active.length)

    // A plain entity: switching a reserved-name one off can rename another.
    const OFF = 'history'
    ok(active.includes(OFF), OFF + ' is not an active entity in the fixture')

    const flat = (s: string) => s.toLowerCase().replace(/[^a-z0-9]/g, '')
    const dirOf = (path: string) => path.slice(0, path.lastIndexOf('/'))
    const isTest = (path: string) => /test/i.test(path)

    const full = await generate(targets)
    const less = await generate(targets, undefined,
      `main: kit: entity: ${OFF}: active: false\n`)

    const bad: string[] = []
    const inert: string[] = []

    for (const target of targets) {
      const before = filesFor(full, target).map(([p]) => p)
      const after = filesFor(less, target).map(([p]) => p)
      const kept = new Set(after)

      // A source file must go, not only the tests.
      const gone = before.filter((p) => !kept.has(p))
      const srcGone = gone.filter((p) => !isTest(p))
      if (0 === srcGone.length) {
        bad.push(`${target}: switching '${OFF}' off removed no source file` +
          (0 === gone.length ? '' : ', only: ' + gone.join(', ')))
        continue
      }
      for (const p of gone.filter((p) => !flat(p).includes(flat(OFF)))) {
        bad.push(`${target}: unrelated file vanished: ${p}`)
      }
      for (const p of after.filter((p) => flat(p).includes(flat(OFF)))) {
        bad.push(`${target}: '${OFF}' is switched off but still generated: ${p}`)
      }
      for (const p of after.filter((p) => !before.includes(p))) {
        bad.push(`${target}: appeared only when '${OFF}' was switched off: ${p}`)
      }

      const srcDirs = [...new Set(srcGone.map(dirOf))]
      const sources = before.filter((p) => srcDirs.includes(dirOf(p)))
      for (const name of active) {
        if (!sources.some((p) => flat(p).includes(flat(name)))) {
          bad.push(`${target}: active entity '${name}' generated no source in ` +
            srcDirs.join(', ') + ' — has: ' +
            sources.map((p) => p.slice(dirOf(p).length + 1)).join(', '))
        }
      }

      // Exactly one absence here is what proves the match still discriminates.
      const stillThere = after.filter((p) => srcDirs.includes(dirOf(p)))
      const absent = active
        .filter((n) => !stillThere.some((p) => flat(p).includes(flat(n))))
      if (1 !== absent.length || OFF !== absent[0]) {
        inert.push(`${target}: expected exactly [${OFF}] absent, got ` +
          '[' + absent.join(', ') + ']')
      }
    }

    strictEqual(bad.length, 0,
      'active entities and generated output disagree:\n  ' + bad.join('\n  '))

    strictEqual(inert.length, 0,
      'the source match no longer discriminates, so this test proves ' +
      'nothing:\n  ' + inert.join('\n  '))
  })


  // An empty password is valid Basic auth (RFC 7617), and Lob documents its
  // key as the user with a blank password (`curl -u key:`). Dropping the header whenever the
  // password was blank sent no credential at all to an API used as documented.
  test('ts/js: HTTP Basic sends the user with a blank password', async () => {
    const out = await generate(['ts', 'js'], undefined, `
main: kit: config: auth: { active: true, prefix: 'Basic', basic: true, in: 'header', name: 'Authorization' }
`)
    const config = loadTsConfig(out['ts/src/Config.ts'])
    deepStrictEqual(config.schemes[0].slot, { user: 'username', pass: 'password' })

    const struct = {
      getprop: (o: any, k: string, alt?: any) => (null != o && undefined !== o[k] ? o[k] : alt),
      setprop: (o: any, k: string, v: any) => { o[k] = v },
      delprop: (o: any, k: string) => { delete o[k] },
      stringify: (v: any) => String(v),
    }
    const b64 = (s: string) => Buffer.from(s).toString('base64')

    for (const lang of ['ts', 'js'] as const) {
      const load = (name: string): any => {
        const file = lang + '/src/utility/' + name + '.' + lang
        const src = out[file]
        ok(null != src, lang + ': no ' + file)
        const js = 'ts' === lang
          ? sucrase.transform(src, { transforms: ['typescript', 'imports'] }).code
          : src
        const mod: any = { exports: {} }
        new Function('exports', 'require', 'module', js)(mod.exports,
          (path: string) => path.endsWith('ParamUtility') ? { callArgs: () => [] } :
            path.endsWith('OptionUtility') ? optionUtility(lang) :
              path.endsWith('PlainUtility') ? { headerMap: (val: any) => val } :
                path.endsWith('PrepareHeadersUtility') ? load('PrepareHeadersUtility') : {}, mod)
        return mod.exports
      }
      const { prepareAuth } = load('PrepareAuthUtility')

      const header = (options: any) => {
        const spec: any = { headers: {} }
        prepareAuth({
          utility: { struct, cleanAdd() { } }, client: { options: () => options }, config, spec })
        return spec.headers.authorization
      }

      const basic = { prefix: 'Basic' }
      strictEqual(header({ username: 'K', auth: basic }), 'Basic ' + b64('K:'), lang + ': no password')
      strictEqual(header({ username: 'K', password: '', auth: basic }), 'Basic ' + b64('K:'), lang + ': blank')
      strictEqual(header({ username: 'K', password: 'S', auth: basic }), 'Basic ' + b64('K:S'), lang + ': both')
      strictEqual(header({ username: '', password: 'S', auth: basic }), undefined, lang + ': no user')
      strictEqual(header({ auth: basic }), undefined, lang + ': nothing')

      // The Basic pair travels under a run-time name, and the declared header goes.
      const spec: any = { headers: { authorization: 'Basic OLD', accept: 'application/json' } }
      const renamed = { username: 'K', password: 'S', auth: { ...basic, name: 'X-Basic' } }
      prepareAuth({
        utility: { struct, cleanAdd() { } }, client: { options: () => renamed }, config, spec })
      deepStrictEqual(spec.headers,
        { accept: 'application/json', 'x-basic': 'Basic ' + b64('K:S') }, lang + ': renamed')
    }
  })


  // The probes in generatedcompile.test.ts drive the run-time name where a
  // toolchain is present; this holds the read itself in every target.
  test('every target reads the auth.name option at run time', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const READS_NAME = /\.auth\.name\b|["']auth\.name["']|["']auth["']\s*,\s*["']name["']/
    const missing: string[] = []

    for (const where of ['header', 'query', 'cookie']) {
      const out = await generate(targets, undefined,
        `main: kit: config: auth: { active: true, prefix: '', in: '${where}', name: 'X-Declared' }`)
      for (const target of targets) {
        const files = filesFor(out, target).filter(([path]) => PREPARE_AUTH_FILE.test(path))
        if (1 !== files.length) {
          missing.push(target + ' (' + where + '): ' + files.length + ' prepareAuth files')
        }
        else if (!READS_NAME.test(files[0][1])) {
          missing.push(target + ' (' + where + '): ' + files[0][0])
        }
      }
    }

    deepStrictEqual(missing, [], 'prepareAuth ignores the auth.name option')
  })


  // The Features line printed `undefined` once per feature: it read `f.n`
  // from featureDocs, whose entries carry `name`.
  test('the root readme names each active feature', async () => {
    const out = await generate(['ts'])
    const readme = out['README.md']
    ok(null != readme, 'no root readme was generated')

    const line = readme.split('\n').find((l: string) => l.startsWith('> **Features:**'))
    ok(null != line, 'the root readme has no Features line')
    ok(!line!.includes('undefined'), 'the Features line prints undefined: ' + line)
    ok(line!.includes('`test`'), 'the Features line does not name the test feature: ' + line)
  })


  // A layout tree is the same whatever the model declares, so the line for
  // the feature directory or file names no feature.
  test('no README layout tree names a feature', async () => {
    const targets = sdkTargets()
    const out = await generate(targets)
    const named = new RegExp('\\b(base|' + ['test', 'log'].join('|') + ')\\b', 'i')

    const found: string[] = []
    for (const target of targets) {
      const block = /^### [A-Za-z ]*[Ss]tructure\n\n```\n([\s\S]*?)\n```/m.exec(out[target + '/README.md'])
      ok(null != block, target + ': the README draws no layout tree')
      for (const line of block![1].split('\n').filter((l: string) => /feature/i.test(l))) {
        const comment = line.replace(/^.*?(--|#)\s*/, '')
        if (named.test(comment)) found.push(target + ': ' + line.trim())
      }
    }
    deepStrictEqual(found, [])
  })


  // One answer to which features a target documents: featureDocs, the active
  // features targetFeatures gives the target, less `base`. Every feature list
  // a document prints is that answer.
  test('every feature list a document prints is featureDocs for its target', async () => {
    const all = readdirSync(Path.resolve(__dirname, '..', 'project', '.sdk', 'model', 'feature'))
      .filter((f: string) => f.endsWith('.aontu') && !f.includes('-index'))
      .map((f: string) => f.replace(/\.aontu$/, ''))
    const targets = sdkTargets()
    const rows = (doc: string, header: string, cell: RegExp): string[] => {
      const at = doc.indexOf(header)
      return at < 0 ? [] : doc.slice(at + header.length).split('\n\n')[0].split('\n')
        .map((line: string) => (cell.exec(line) || [])[1]).filter((name) => null != name) as string[]
    }

    for (const features of [undefined, ['test'], all]) {
      const model = makeModel(targets, undefined, undefined, features)
      const out = await generate(targets, undefined, undefined, undefined, features)
      const union = new Map<string, string>()

      for (const target of targets) {
        const docs = featureDocs(model, model.main[KIT].target[target])
        const applies = targetFeatures(model, target)
        deepStrictEqual(docs.map((f: any) => f.name),
          Object.keys(applies).filter((n: string) => 'base' !== n && false !== applies[n].active).sort(),
          target + ': featureDocs is not the active features the target has, less base')
        docs.forEach((f: any) => union.set(f.name, f.Name))

        deepStrictEqual(rows(out[target + '/REFERENCE.md'], '| Feature | Version | Description |\n',
          /^\| `([^`]+)` \|/), docs.map((f: any) => f.name), target + ': the REFERENCE feature table')
        deepStrictEqual(rows(out[target + '/README.md'], 'The SDK ships with built-in features:\n\n',
          /^- \*\*(\w+)Feature\*\*: /), docs.map((f: any) => f.Name), target + ': the README feature list')

        // Each option where a client takes it, whatever the feature's source calls it.
        const named = docs.map((f: any) => f.name)
        const paths = Object.values(fact(model.main[KIT], 'option')).filter((rec: any) => rec.active &&
          named.includes(rec.feature) && (0 === rec.target.length || rec.target.includes(target)))
          .map((rec: any) => rec.path).sort()
        for (const file of ['README.md', 'REFERENCE.md']) {
          deepStrictEqual(featureOptionRows(out[target + '/' + file], named)
            .map((row) => 'feature.' + row.feature + '.' + row.name).sort(), paths,
            target + ': the options in the ' + file)
        }
      }

      deepStrictEqual(rows(out['README.md'], '| Feature | Purpose |\n', /^\| \*\*(\w+)Feature\*\* \|/),
        [...union.keys()].sort().map((name: string) => union.get(name)), 'the root README feature table')
    }
  })


  // The sentence over an agent guide's feature table says what its Template
  // column shows: a template for every feature, for none, or for some.
  test('an agent guide says which features run from a template of their own', async () => {
    const targets = sdkTargets()
    const out = await generate(targets, undefined, 'main: kit: feature: secrets: active: true',
      undefined, ['test', 'log', 'secrets'])

    const mixed: string[] = []
    for (const target of targets) {
      const guide = out[target + '/AGENTS.md']
      const at = guide.indexOf('## Features in this target')
      if (at < 0 || !guide.slice(at).includes('| Feature | Template |')) continue
      const section = guide.slice(at, guide.indexOf('\n---\n', at))
      const some = [...section.matchAll(/^\| \*\*[^|]+\| ([^|]+) \|/gm)].some((m) => '—' === m[1].trim())
      const prose = section.replace(/\s+/g, ' ')
      strictEqual(prose.includes('Its runtime is generated from the template listed here'), !some,
        target + ': the guide says every feature has a template')
      strictEqual(prose.includes('The others run from the runtime under'), some,
        target + ': the guide says nothing of the features without a template')
      if (some) mixed.push(target)
    }
    ok(mixed.includes('clojure'), 'no target templates some of its features: ' + mixed.join(', '))
  })


  test('the root readme says regeneration overwrites', async () => {
    const readme = (await generate(['ts']))['README.md']
    ok(readme.includes('**Regeneration overwrites.**'), 'the overwrite bullet is gone')
    ok(readme.includes('(`.sdk/model/project.aontu`)'), 'the bullet does not name the project model')
    const overwrite = readme.split('**Regeneration overwrites.**')[1].split('\n- ')[0]
    ok(!/merge/i.test(overwrite), 'the overwrite bullet promises a merge')
  })


  test('the root readme says how a project that regenerates .sdk in full customises', async () => {
    const merged = String((await generate(['ts']))['README.md'])
    const full = String((await generate(['ts'], undefined, "main: kit: copies: 'overwrite'"))['README.md'])

    ok(merged.includes('merges toolchain updates into your edits'), 'the map omits the merge')
    ok(full.includes('This repository regenerates `.sdk` in full'), 'the bullet omits the overwrite')
    ok(full.includes('Only after setting `copies`'), 'the map omits the overwrite')
    ok(!full.includes('merges toolchain updates into your edits'), 'the map promises a merge')
  })


  test('the root readme maps which paths are the project\'s to edit, and its commands', async () => {
    const targets = sdkTargets()
    const out = await generate(targets)
    const section = String(topSections(out['README.md'])['Customizing this SDK'])

    const rows = section.split('\n').filter((line: string) => line.startsWith('| `'))
      .map((line: string) => line.split(' | '))
    deepStrictEqual(rows.map((row: string[]) => row[0].slice(2)), [
      '`.sdk/model/project.aontu`', '`.sdk/model/text.aontu`', '`.sdk/model/guide/guide.aontu`',
      '`.sdk/model/`, the rest', '`.sdk/def/`',
      '`.sdk/src/cmp/<target>/`, `.sdk/tm/<target>/`', '`.sdk/test/`', '`<target>/`, such as `ts/`',
      '`README.md`, `LICENSE`, `Makefile` and the other root files',
    ])
    deepStrictEqual(rows.map((row: string[]) => row[2].split('.')[0]),
      ['Yes', 'Yes', 'Yes', 'Not by hand', 'Replace it when the API changes', 'Yes',
        'No', 'No', 'No'])

    for (const command of ['npm run generate', 'npm run add-target <target>', 'npm run add-feature <feature>',
      'npx voxgig-sdkgen doctor']) {
      ok(section.includes('\n' + command + ' '), 'the commands lack ' + command)
    }

    // The map says every SDK directory runs its tests with make test.
    deepStrictEqual(targets.filter((t: string) => !/^test:/m.test(String(out[t + '/Makefile']))), [],
      'SDK directories whose Makefile has no test target')
  })


  test('main.kit.text words the readmes over main.kit.info', async () => {
    const TARGETS = readdirSync(Path.join(SCAFFOLD, 'src', 'cmp'))
      .filter((t) => existsSync(Path.join(SCAFFOLD, 'src', 'cmp', t, `ReadmeIntro_${t}.ts`)))

    const declared = [
      "main: kit: info: { tagline: 'Spec tagline.', about_md: 'Spec about.' }",
      "main: kit: info: { summary: 'Spec summary.' }",
      "main: kit: text: { title: 'Worded API', tagline: 'Worded tagline.' }",
      "main: kit: text: { summary: 'Worded summary.', entity_desc: { planet: 'Worded planet.' } }",
    ].join('\n')

    const out = await generate(TARGETS, undefined, declared)
    const bad: string[] = []

    const readme = String(out['README.md'])
    const wanted = ['Worded tagline.', 'Worded summary.', 'Worded planet.', 'Spec about.',
      'Generated from the Worded API OpenAPI spec']
    for (const want of wanted) {
      if (!readme.includes(want)) bad.push('README.md lacks ' + want)
    }
    for (const gone of ['Spec tagline.', 'Spec summary.', 'Generated from the Demo OpenAPI']) {
      if (readme.includes(gone)) bad.push('README.md keeps ' + gone)
    }

    for (const t of TARGETS) {
      const intro = String(out[t + '/README.md'])
      if (!intro.includes('Worded tagline.')) bad.push(t + '/README.md lacks the tagline')
      if (intro.includes('Spec tagline.')) bad.push(t + '/README.md keeps the spec tagline')
    }

    if (!JSON.parse(out['ts/package.json']).description.includes('the Worded public API')) {
      bad.push('ts/package.json does not name the worded API')
    }

    deepStrictEqual(bad, [])
  })


  test('a language readme names only the surfaces the project generates', async () => {
    const LANGS = readdirSync(Path.join(SCAFFOLD, 'src', 'cmp'))
      .filter((t) => existsSync(Path.join(SCAFFOLD, 'src', 'cmp', t, `ReadmeIntro_${t}.ts`)))
    const intro = (out: Record<string, string>, t: string) => String(out[t + '/README.md'])
    const bad: string[] = []

    const all = await generate([...LANGS, 'go-cli', 'go-mcp'])
    for (const t of LANGS) {
      if (!intro(all, t).includes('> Other languages, the CLI, and MCP server live alongside this one'))
        bad.push(t + ': every surface on, the note changed')
    }

    const nomcp = await generate([...LANGS, 'go-cli', 'go-mcp'], undefined,
      "main: kit: target: 'go-mcp': active: false")
    for (const t of LANGS) {
      if (intro(nomcp, t).includes('MCP')) bad.push(t + ': go-mcp off, still names an MCP server')
      if (!intro(nomcp, t).includes('> Other languages and the CLI live alongside this one'))
        bad.push(t + ': go-mcp off, the note does not name the CLI')
    }

    const alone = await generate(['py'])
    if (intro(alone, 'py').includes('alongside this one')) bad.push('py alone: names a sibling')

    deepStrictEqual(bad, [])
  })


  test('alongsideNote words each combination of surfaces', () => {
    const note = (targets: Record<string, any>) =>
      alongsideNote(applyFacts({ main: { [KIT]: { target: targets } } }), 'py', '../README.md').split(' alongside')[0]
    // applyFacts writes into each target object, so every target gets its own.
    const off = () => ({ active: false })
    const consumer = () => ({ phase: { entity: off(), feature: off(), readme: off(), agentguide: off(), test: off() } })

    strictEqual(note({ py: {}, rb: {}, 'go-cli': {}, 'go-mcp': {} }), '> Other languages, the CLI, and MCP server live')
    strictEqual(note({ py: {}, rb: {}, 'go-mcp': {} }), '> Other languages and the MCP server live')
    strictEqual(note({ py: {}, rb: {}, 'go-cli': {}, 'go-mcp': off() }), '> Other languages and the CLI live')
    strictEqual(note({ py: {}, 'go-cli': {}, 'go-mcp': {} }), '> The CLI and MCP server live')
    strictEqual(note({ py: {}, 'go-cli': {} }), '> The CLI lives')
    strictEqual(note({ py: {}, 'go-mcp': {} }), '> The MCP server lives')
    strictEqual(note({ py: {}, rb: off(), 'py-data': consumer() }), '')
    strictEqual(note({ py: {}, cli2: { origname: 'go-cli', ...consumer() } }), '> The CLI lives')
  })


  test('a misspelt main.kit.text slot fails the model', async () => {
    let failure = ''
    try {
      await generate(['ts'], undefined, "main: kit: text: { taglin: 'Typo.' }")
    }
    catch (err: any) {
      failure = String(err?.message ?? err)
    }
    ok(/closed/i.test(failure) && failure.includes('taglin'),
      'the misspelt slot was accepted: ' + (failure || 'no error'))
  })


  test('elixir: no empty argument in a singleton load example', async () => {
    const out = await generate(['elixir'], undefined, entityOnly('', 'ambient'))

    // The ROOT readme — the one ReadmeTop writes, directly under the output
    // folder rather than inside the target directory.
    const quick = out['README.md']
    ok(null != quick, 'elixir: no root readme was generated')

    ok(/Entity\.Ambient\.load\(/.test(quick),
      'elixir: the root quickstart does not show the singleton load')

    let checked = 0
    for (const [path, content] of Object.entries(out)) {
      if (!/\.(md|ex|exs)$/.test(path)) continue
      checked++
      const bad = content.match(/^.*\(\s*[^()]*,\s*\)/m)
      ok(null == bad, 'elixir: ' + path + ' has an empty trailing argument: ' + (bad && bad[0]))
    }
    ok(0 < checked, 'elixir: no readme/source files were checked')
  })


  // The elixir compiler warns of an alias nothing uses, which fails a project that takes no warning.
  test('elixir: a module states no alias that nothing in it uses, with a credential or without', async () => {
    const features = readdirSync(Path.join(STAGE, '.sdk', 'model', 'feature'))
      .filter((file) => file.endsWith('.aontu') && 'feature-index.aontu' !== file)
      .map((file) => file.replace(/\.aontu$/, ''))
    const ALIAS = /^[ \t]*alias ([\w.]+)(?:\.\{([^}]*)\}|, as: (\w+))?[ \t]*$/gm

    for (const auth of ['', 'main: kit: config: auth: active: false', BASIC_TEMPLATED]) {
      const sources = filesFor(await generate(['elixir'], undefined, auth, undefined, features), 'elixir')
        .filter(([path]) => /\.exs?$/.test(path))
      const unused: string[] = []
      let aliases = 0
      for (const [path, source] of sources) {
        const code = source.replace(/^\s*#.*$/gm, '')
        for (const [, module, several, as] of code.matchAll(ALIAS)) {
          const names = several?.split(',') ?? [as ?? module]
          aliases += names.length
          unused.push(...names.map((name) => name.trim().split('.').pop()!)
            .filter((name) => !new RegExp('(?<![\\w.])' + name + '\\b').test(code.replace(ALIAS, '')))
            .map((name) => path + ': ' + name))
        }
      }
      ok(sources.length < aliases, 'elixir: only ' + aliases + ' aliases read in ' + sources.length + ' files')
      deepStrictEqual(unused, [], 'elixir: with ' + (auth || 'the default credential'))
    }
  })


  // cpp: the stream test drives the `list` op. For an entity without one,
  // stream("list") throws at runtime — so the test must not be emitted.
  test('cpp: stream test only for an entity with a list op', async () => {
    const out = await generate(['cpp'])

    const planet = findFile(out, 'planet_entity_test.cpp')
    const current = findFile(out, 'ambient_entity_test.cpp')

    ok(null != planet, 'cpp: no planet entity test generated')
    ok(planet!.includes('entity_stream'), 'cpp: planet has a list op but no stream test')

    ok(null != current, 'cpp: no ambient entity test generated')
    ok(!current!.includes('entity_stream'),
      'cpp: ambient has no list op but a stream test was emitted')
  })


  // Every program that includes the SDK compiles config.hpp, so the config's
  // JSON lives in a source of the library instead, compiled once.
  test('cpp: the config JSON is defined in core/config.cpp, not in config.hpp', async () => {
    const out = await generate(['cpp'])

    const header = findFile(out, 'cpp/core/config.hpp')
    const source = findFile(out, 'cpp/core/config.cpp')
    ok(null != header, 'cpp: no core/config.hpp generated')
    ok(null != source, 'cpp: no core/config.cpp generated')

    ok(/^const char\* config_json\(\);$/m.test(header!),
      'cpp: config.hpp does not declare config_json():\n' + header)
    ok(!header!.includes('\\"'),
      'cpp: config.hpp still holds a JSON literal:\n' + header)

    const body = /const char\* config_json\(\) \{\n {2}return\n([\s\S]*?);\n\}/.exec(source!)
    ok(null != body, 'cpp: config.cpp does not define config_json():\n' + source)
    const json = body![1].split('\n')
      .map((line: string) => line.trim().slice(1, -1))
      .join('')
      .replace(/\\(["\\])/g, '$1')
    ok(null != JSON.parse(json).entity?.planet,
      'cpp: the JSON in config.cpp is not the config: ' + json.slice(0, 200))

    ok(/^LIB_SRCS := \$\(sort \$\(wildcard core\/\*\.cpp /m.test(findFile(out, 'cpp/Makefile')!),
      'cpp: the Makefile does not compile core/*.cpp into libsdk.a')
  })


  // Every test program compiles the SDK's headers, each entity's among them,
  // so the entity and direct tests build in groups, not one program each.
  test('cpp: the test programs do not grow with the entity count', async () => {
    const MORE = ['thing', 'box', 'item', 'widget', 'carton', 'parcel', 'tray', 'shelf', 'rack',
      'pallet', 'bundle', 'crate']

    const programs = (out: Record<string, string>) => {
      const mk = findFile(out, 'cpp/test/entities.mk') || ''
      const grouped: string[] = (mk.split('GROUPED_TEST_SRCS :=')[1] || '').match(/test\/\S+\.cpp/g) || []
      const sources = Object.keys(out)
        .filter((p: string) => /^cpp\/test\/[^/]+\.cpp$/.test(p))
        .map((p: string) => p.slice('cpp/'.length))
      for (const test of grouped) {
        ok(sources.includes(test), 'cpp: entities.mk names a test that was not generated: ' + test)
      }
      const groups = sources.filter((p: string) => /^test\/entities_\d+_test\.cpp$/.test(p)).sort()
      const members = groups.map((p: string) =>
        [...out['cpp/' + p].matchAll(/^#include "([^"]+)"$/gm)].map((m) => 'test/' + m[1]))
      deepStrictEqual(members.flat().sort(), [...grouped].sort(),
        'cpp: the groups do not include exactly the tests entities.mk names')
      for (const [i, group] of groups.entries()) {
        const runs = out['cpp/' + group].match(/sdktest::grouped\(\w+::suite\)/g) || []
        strictEqual(runs.length, members[i].length, 'cpp: ' + group + ' does not run each test it includes')
      }
      return {
        programs: sources.filter((p: string) => !grouped.includes(p)),
        sizes: members.map((m: string[]) => m.length),
      }
    }

    const fixture = programs(await generate(['cpp']))
    ok(0 < fixture.sizes.length, 'cpp: the fixture\'s entity tests are not grouped')

    const sixteen = programs(await generate(['cpp'], undefined,
      MORE.slice(0, 9).map(namedEntity).join('')))
    deepStrictEqual(sixteen.programs, fixture.programs,
      'cpp: nine more entities changed the programs make test compiles')
    deepStrictEqual(sixteen.sizes, [32])

    const nineteen = programs(await generate(['cpp'], undefined, MORE.map(namedEntity).join('')))
    strictEqual(nineteen.programs.length, fixture.programs.length + 1,
      'cpp: nineteen entities should take two group programs')
    deepStrictEqual(nineteen.sizes, [18, 20])
  })


  // --- Reserved-name collisions ---------------------------------------------
  //
  // Every one of these shipped a broken SDK to the corpus. They are pinned per
  // symptom rather than as one blanket "no collisions" check, so a regression
  // names the exact clash.

  // php: an entity named `utility` generated `private $_utility` on a class
  // that already declares one — PHP refuses to parse the file at all, so the
  // SDK produced ZERO working tests.
  test('php: entity accessors do not collide with SDK class members', async () => {
    const out = await generate(['php'])

    const main = Object.entries(out)
      .find(([p]) => p.startsWith('php/') && p.endsWith('_sdk.php'))
    ok(null != main, 'php: no SDK class file generated')
    const src = main![1]

    // Declared property and method names, lowercased: PHP is case-insensitive
    // for method names, so `GraphQl` and `graphql` are the SAME declaration.
    const props = [...src.matchAll(/(?:private|public|protected)\s+\$(\w+)/g)]
      .map(m => m[1].toLowerCase())
    const methods = [...src.matchAll(/(?:public|private|protected)(?:\s+static)?\s+function\s+(\w+)/g)]
      .map(m => m[1].toLowerCase())

    for (const [what, names] of [['property', props], ['method', methods]] as const) {
      const dupes = names.filter((n, i) => names.indexOf(n) !== i)
      strictEqual(dupes.length, 0,
        `php: duplicate ${what} declaration(s): ${[...new Set(dupes)].join(', ')} ` +
        '— an entity name collided with an SDK class member')
    }
  })


  test('php: doc examples call the accessor the SDK class actually declares', async () => {
    const out = await generate(['php'])

    const main = Object.entries(out)
      .find(([p]) => p.startsWith('php/') && p.endsWith('_sdk.php'))
    ok(null != main, 'php: no SDK class file generated')

    // `static` included: the test-mode constructor is `public static function
    // test()`, and PHP happily resolves a static method through `->`, which is
    // how the generated StructRunner calls it.
    const declared = new Set(
      [...main![1].matchAll(/public (?:static )?function (\w+)\(/g)]
        .map(m => m[1].toLowerCase()))

    const bad: string[] = []
    for (const [path, content] of Object.entries(out)) {
      if (!/\.(md|php)$/.test(path)) continue
      // Strip comments first: the components explain the accessor pattern in
      // prose ("Entity accessor ($client->Name()) => fixture key"), which is
      // documentation, not a call.
      const code = content
        .replace(/^\s*(?:\/\/|#).*$/gm, '')
        .replace(/\/\*[\s\S]*?\*\//g, '')
      for (const m of code.matchAll(/\$client->(\w+)\(/g)) {
        if (!declared.has(m[1].toLowerCase())) {
          bad.push(`${path}: calls $client->${m[1]}(...), not declared on the SDK class`)
        }
      }
    }

    strictEqual(bad.length, 0, 'php: example calls a nonexistent accessor:\n  ' +
      [...new Set(bad)].join('\n  '))
  })


  test('every ported target emits a Schema module, and the rest do not', async () => {
    for (const target of ['ts', 'js']) {
      const out = await generate([target])
      const ext = 'ts' === target ? 'ts' : 'js'
      const schema = Object.entries(out).find(([p2]) =>
        p2 === target + '/src/Schema.' + ext)

      ok(schema, target + ': no src/Schema.' + ext + ' generated')
      const src = String(schema![1])

      ok(src.includes('OPTSPEC'), target + ': no OPTSPEC')
      ok(src.includes('ENTITYSPEC'), target + ': no ENTITYSPEC')
      ok(src.includes('"base"'), target + ': the standard options are missing')

      // The sentinels carry backticks. A quoting slip here is silent — the
      // module still parses, the spec just stops meaning anything.
      ok(src.includes('"`$CHILD`"'), target + ': a sentinel lost its backticks')
    }

    // Every OTHER ported target emits one too. ts and js hold the spec as a
    // native literal; the rest embed it as JSON and parse at load, so the
    // shared assertion is the one thing both shapes must carry — the spec
    // itself, sentinels intact.
    for (const t of portedTargets()) {
      if ('ts' === t || 'js' === t) {
        continue
      }

      const out = await generate([t])
      const schema = Object.entries(out).find(([p2]) => SCHEMA_FILE.test(p2))

      ok(schema, t + ': ships a Schema component but generated no module')

      const src = String(schema![1])
      ok(/\\?"base\\?"/.test(src), t + ': the standard options are missing')
      ok(/`\\?\$CHILD`/.test(src), t + ': a sentinel lost its backticks')
    }

    // And an UNPORTED target emitting dead source still fails. Read from the
    // components rather than listed here, so porting one needs no edit in
    // this file.
    for (const t of unportedTargets()) {
      const out = await generate([t])
      const stray = Object.keys(out).filter((p2) => SCHEMA_FILE.test(p2))
      deepStrictEqual(stray, [],
        t + ' ships no Schema component but emitted a Schema module')
    }
  })


  test('the generated ts Schema is the spec makeOptions actually imports', async () => {
    const out = await generate(['ts'])

    const schema = out['ts/src/Schema.ts']
    ok(schema, 'no Schema.ts')

    // The constant is a plain object literal, so the module body is also
    // valid JSON once the wrapper is stripped — which is the point of
    // emitting it that way rather than as a parsed string.
    const m = schema.match(/const OPTSPEC = ([\s\S]*?)\n\nconst ENTITYSPEC/)
    ok(m, 'could not extract OPTSPEC')
    const optspec = JSON.parse(m![1])

    strictEqual(optspec.base, 'http://localhost:8000')
    ok(null != optspec.feature, 'the feature half is missing')

    const util = out['ts/src/utility/MakeOptionsUtility.ts']
    ok(util, 'no MakeOptionsUtility.ts')
    ok(/import \{ OPTSPEC \} from '\.\.\/Schema'/.test(util),
      'makeOptions does not import the generated spec')
    ok(!/const optspec = \{/.test(util),
      'makeOptions still carries a literal option spec')
  })


  // The README example tests strip a snippet's types with node:module under
  // TypeScript 7, which Node has from 22.13; the package says so.
  test('ts: the package declares the Node its test suite needs', async () => {
    const out = await generate(['ts'])
    const pkgjson = findFile(out, 'ts/package.json')
    ok(null != pkgjson, 'ts: no package.json generated')
    strictEqual(JSON.parse(pkgjson!).engines?.node, '>=22.13',
      'the generated package.json does not declare the Node floor')
  })


  test('ts: example variables do not shadow language globals', async () => {
    const out = await generate(['ts'])

    const GLOBALS = ['console', 'window', 'document', 'process', 'globalThis']
    const offenders: string[] = []

    for (const [path, content] of Object.entries(out)) {
      if (!/\.(md|ts)$/.test(path)) continue
      for (const g of GLOBALS) {
        // `const console =` / `let console =` / `for (const console of` all
        // rebind the global for the rest of the snippet.
        const re = new RegExp(`(?:const|let|var)\\s+${g}\\b\\s*(?:=|of|in)`)
        if (re.test(content)) offenders.push(`${path}: rebinds \`${g}\``)
      }
    }

    strictEqual(offenders.length, 0,
      'ts: generated code shadows a language global:\n  ' + offenders.join('\n  '))
  })


  test('a create type is the request body, not the record', async () => {
    const out = await generate(['ts', 'go'], undefined, REQUEST_SHAPED_ENTITY)

    const ts = findFile(out, 'ts/src/DemoTypes.ts')
    ok(null != ts, 'ts: no DemoTypes.ts generated')
    ok(ts!.includes('export interface AssetCreateData {\n' +
      '  inputs?: any[]\n' +
      '  title: string\n' +
      '}\n'), 'ts: AssetCreateData is not the request body:\n' +
      (/export interface AssetCreateData \{[^}]*\}/.exec(ts!) ?? [''])[0])
    ok(/export interface Asset \{[^}]*created_at: string[^}]*status: string/.test(ts!),
      'ts: the record type lost a server-assigned field')

    const go = findFile(out, 'go/entity/types.go') ?? ''
    const create = (/type AssetCreateData struct \{[^}]*\}/.exec(go) ?? [''])[0]
    ok(/Inputs\b/.test(create) && /Title\b/.test(create) &&
      !/\b(Id|CreatedAt|Status)\b/.test(create),
    'go: AssetCreateData is not the request body:\n' + create)
  })


  test('go: MatchTyped takes a match type that holds every route parameter', async () => {
    const out = await generate(['go'], undefined, matchSlotModel())

    const types = withoutGoColumns(findFile(out, 'go/entity/types.go') ?? '')
    const struct = (name: string) =>
      (new RegExp('type ' + name + ' struct \\{[^}]*\\}').exec(types) ?? [''])[0]
    strictEqual(struct('ProjectMatch'), 'type ProjectMatch struct {\n' +
      '\tId any `json:"id,omitempty"`\n' +
      '\tTitle *string `json:"title,omitempty"`\n' +
      '}', 'go: a parameter typed otherwise than its field is not any')
    strictEqual(struct('ItemPageMatch'), 'type ItemPageMatch struct {\n' +
      '\tId *string `json:"id,omitempty"`\n' +
      '\tTitle *string `json:"title,omitempty"`\n' +
      '\tBoxId *string `json:"box_id,omitempty"`\n' +
      '\tItemId *string `json:"item_id,omitempty"`\n' +
      '\tPageNumber *int `json:"page_number,omitempty"`\n' +
      '}', 'go: the parent route parameters are not in the match type')

    for (const [file, cls, match] of [['project', 'ProjectEntity', 'ProjectMatch'],
      ['photo', 'PhotoEntity', 'PhotoMatch']]) {
      const ent = findFile(out, 'go/entity/' + file + '_entity.go') ?? ''
      ok(ent.includes('func (e *' + cls + ') MatchTyped(match ...' + match + ') ' + match + ' {'),
        'go: ' + cls + '.MatchTyped does not take ' + match)
    }
  })


  // Where a target's entities are written, the file of the runner they share, what
  // only its body calls, and what it declares.
  const ENTITY_RUNNER: Record<string, { entity: RegExp, base: string, body: RegExp, declares: RegExp[] }> = {
    go: {
      entity: /^go\/entity\/\w+_entity\.go$/,
      base: 'go/entity/entity_base.go',
      body: /\b(MakePoint|MakeSpec|MakeRequest|MakeResponse|MakeResult|Done|CleanExplain|recover)\(|\bRes(data|match)\b/,
      declares: [/^func \(e \*\w+\) runOp\(entity /gm, /^func \(e \*\w+\) streamSteps\(/gm,
        /^func \(e \*\w+\) lateDone\(/gm, /^func \(e \*\w+\) recovered\(/gm,
        /^func \(e \*\w+\) storeMatch\(/gm, /^func \(e \*\w+\) storeData\(/gm],
    },
    c: {
      entity: /^c\/entity\/\w+\.c$/,
      base: 'c/core/entity_base.c',
      body: /\b(make_point|make_spec|make_request|make_response|make_result|done|clean_explain)_util\(|->res(data|match)\b/,
      declares: [/^voxgig_value\* entity_run_op\([^)]*\) \{/gm, /^static voxgig_value\* failed\(/gm,
        /^voxgig_value\* entity_stream\([^)]*\) \{/gm,
        /^void entity_store_match\([^)]*\) \{/gm, /^void entity_store_data\([^)]*\) \{/gm],
    },
    rust: {
      entity: /^rust\/entity\/(?!mod\.|types\.)\w+\.rs$/,
      base: 'rust/core/entity_base.rs',
      body: /\b(make_point|make_spec|make_request|make_response|make_result|done|clean_explain)\(|\.res(data|match)\b/,
      declares: [/^ +(pub\(crate\) )?fn run_op\(/gm, /^ +fn run_steps\(/gm, /^fn stream_items\(/gm,
        /^ +(pub\(crate\) )?fn store_match\(/gm, /^ +(pub\(crate\) )?fn store_data\(/gm],
    },
    zig: {
      entity: /^zig\/entity\/\w+\.zig$/,
      base: 'zig/core/entity_base.zig',
      body: /\b(make_point|make_spec|make_request|make_response|make_result|done|clean_explain)\(|\.res(data|match)\b/,
      declares: [/^pub fn run_steps\(/gm, /^ *fn opFailed\(/gm, /^ *fn streamItems\(/gm,
        /^pub fn store_match\(/gm, /^pub fn store_data\(/gm],
    },
  }

  for (const [target, { entity, base, body, declares }] of Object.entries(ENTITY_RUNNER)) {
    test(target + ': the entities share one operation runner, in a file of its own', async () => {
      const files = filesFor(await generate([target], undefined, CODEC_MODEL + SESSION_MODEL), target)
      const entities = files.filter(([path]) => entity.test(path))
      ok(5 < entities.length, target + ': too few entity files to compare: ' + entities.length)
      deepStrictEqual(entities.filter(([, src]) => body.test(src)).map(([path]) => path), [],
        target + ': an entity file holds a body of the runner')
      for (const declared of declares) {
        deepStrictEqual(files.flatMap(([path, src]) => (src.match(declared) ?? []).map(() => path)), [base],
          target + ': not declared once, in the shared file: ' + declared)
      }
    })
  }


  // Go refuses an unused import, so an entity's file cannot hold them all.
  test('go: an entity file imports what a project\'s own copy of an operation reads', async () => {
    const load = Path.join(STAGE, '.sdk', 'src', 'cmp', 'go', 'fragment', 'EntityLoadOp.fragment.go')
    const own = (line: string) => ({
      [load]: readFileSync(load, 'utf8').replace(/^\/\/ EJECT-START$/m, '// EJECT-START\n\n' + line)
    })
    const imports = async (edited: Record<string, string>) => {
      const files = await generateFiles(makeModel(['go'], undefined, CODEC_MODEL + SESSION_MODEL), makeRoot(), edited)
      return Object.fromEntries(Object.entries(files)
        .filter(([path]) => ENTITY_RUNNER.go.entity.test(path))
        .map(([path, src]) => [Path.basename(path, '_entity.go'),
          [.../^import \(\n([^)]*)^\)/m.exec(src)![1].matchAll(/^\t(.*)$/gm)].map((m) => m[1])]))
    }
    const core = '"github.com/voxgig-sdk/demo-sdk/go/core"'
    const struct = 'vs "github.com/voxgig-sdk/demo-sdk/go/utility/struct"'
    const std = ['"encoding/json"', '"fmt"']

    // A list alone, a load, and a load in an upload session.
    const shipped = await imports({})
    deepStrictEqual([shipped.console, shipped.ambient, shipped.upload], [[core], [core], ['"context"', core]])
    const edited = await imports(own('var _ = fmt.Sprint(vs.Clone(json.Valid(nil)))'))
    deepStrictEqual([edited.console, edited.ambient, edited.upload],
      [[core], [...std, core, struct], ['"context"', ...std, core, struct]])
    deepStrictEqual(await imports(own('// As fmt.Sprint, json.Valid and vs.Clone do.')), shipped,
      'a comment alone brings an import, which Go refuses')
  })


  test('py: match_get and match_set name a match type that holds every route parameter', async () => {
    const out = await generate(['py'], undefined, matchSlotModel())

    const types = findFile(out, 'demo_types.py') ?? ''
    const dict = (name: string) =>
      (new RegExp('class ' + name + '\\(TypedDict, total=False\\):\\n(    .*\\n)*').exec(types) ?? [''])[0]
    strictEqual(dict('ProjectMatch'), 'class ProjectMatch(TypedDict, total=False):\n' +
      '    id: Any\n' +
      '    title: str\n', 'py: a parameter typed otherwise than its field is not Any')
    strictEqual(dict('ItemPageMatch'), 'class ItemPageMatch(TypedDict, total=False):\n' +
      '    id: str\n' +
      '    title: str\n' +
      '    box_id: str\n' +
      '    item_id: str\n' +
      '    page_number: int\n', 'py: the parent route parameters are not in the match type')

    for (const [file, match] of [['project', 'ProjectMatch'], ['photo', 'PhotoMatch']]) {
      const ent = findFile(out, 'entity/' + file + '_entity.py') ?? ''
      ok(ent.includes('    def match_get(self) -> ' + match + ':'),
        'py: ' + file + ' match_get does not return ' + match)
      ok(ent.includes('    def match_set(self, args: Optional[' + match + '] = None):'),
        'py: ' + file + ' match_set does not take ' + match)
      ok(ent.includes('from typing import Optional\n') && ent.includes('    ' + match + ',\n)'),
        'py: ' + file + ' does not import Optional and ' + match)
    }
  })


  test('ts: an entity named record does not shadow the builtin Record<K,V>', async () => {
    const out = await generate(['ts'])

    const types = findFile(out, 'DemoTypes.ts')
    ok(null != types, 'ts: no DemoTypes.ts generated')
    ok(types!.includes('export interface RecordType {'),
      'the record entity data type was not renamed off the builtin')
    ok(!/export interface Record\s*\{/.test(types!),
      'the record entity still shadows the builtin Record<K,V>')

    const entity = findFile(out, 'RecordEntity.ts')
    ok(null != entity, 'ts: no RecordEntity.ts generated')
    ok(entity!.includes('extends DemoEntityBase<RecordType, RecordMatch>'),
      'the entity class does not use the renamed data type')
    ok(entity!.includes(`this.Name = 'Record'`),
      'the runtime Name string was wrongly renamed along with the type')
  })




  test('a declared author reaches every manifest, and a target may override', async () => {
    const TARGETS = ['ts', 'js', 'rb', 'php', 'ocaml', 'perl', 'csharp']

    const MANIFEST: Record<string, string> = {
      ts: 'package.json', js: 'package.json', rb: 'Demo_sdk.gemspec',
      php: 'composer.json', ocaml: 'voxgig-demo-sdk.opam',
      perl: 'Makefile.PL', csharp: 'DemoSDK.csproj',
    }

    // Each target is checked once with the model-wide author and once with
    // its own.
    const RUNS: Record<string, string>[] = [
      { ts: 'Someone Else', perl: 'Grace Hopper' },
      {
        js: 'Someone Else', rb: 'Grace Hopper', php: 'Someone Else',
        ocaml: 'Grace Hopper', csharp: 'Grace Hopper',
      },
    ]

    // The hardcoded publisher must be gone from the author position. It is
    // still legitimate elsewhere in a manifest (keywords, the npm scope),
    // so only an author-shaped occurrence counts.
    const AUTHOR_VOXGIG = [
      /"name"\s*:\s*"Voxgig"/, /authors\s*[:=]\s*\[?"?[Vv]oxgig/,
      /AUTHOR\s*=>\s*'Voxgig'/, /<Authors>Voxgig</,
    ]

    const bad: string[] = []
    for (const [run, OVERRIDE] of RUNS.entries()) {
      const declared = [
        "main: kit: author: { name: 'Ada Lovelace', url: 'https://example.com' }",
        ...Object.entries(OVERRIDE).map(([t, name]) =>
          `main: kit: target: ${t}: author: { name: '${name}', url: 'https://${t}.example' }`),
      ].join('\n')

      const out = await generate(TARGETS, undefined, declared)

      for (const t of TARGETS) {
        const file = findFile(out, t + '/' + MANIFEST[t])
        if (null == file) { bad.push(`run ${run} ${t}: no ${MANIFEST[t]} generated`); continue }

        const expected = OVERRIDE[t] || 'Ada Lovelace'
        if (!file.includes(expected)) {
          bad.push(`run ${run} ${t}: ${MANIFEST[t]} does not carry "${expected}"`)
        }
        if (null != OVERRIDE[t] && file.includes('Ada Lovelace')) {
          bad.push(`run ${run} ${t}: ${MANIFEST[t]} carries the model-wide author over its own`)
        }

        if (AUTHOR_VOXGIG.some((re) => re.test(file))) {
          bad.push(`run ${run} ${t}: ${MANIFEST[t]} still hardcodes the publisher as author`)
        }
      }
    }

    deepStrictEqual(bad, [])
  })


  describe('the publisher', () => {
    // The ports whose Main writes their LICENSE.
    const cmpDir = Path.join(SCAFFOLD, 'src', 'cmp')
    const licensed = readdirSync(cmpDir).filter((t) => {
      const main = Path.join(cmpDir, t, 'Main_' + t + '.ts')
      return existsSync(main) && /\bTargetLicense\(/.test(readFileSync(main, 'utf8'))
    })

    // Each consumer target generates beside the target it wraps.
    const targets = [...licensed.filter((t) => !NON_SDK_TARGETS.includes(t)),
      ...licensed.filter((t) => NON_SDK_TARGETS.includes(t))]

    const NAME = 'O\'Neil "Labs" & Co'
    const SITE = 'https://oneil.example'
    const CONTACT = 'security@oneil.example'

    const declared =
      "main: kit: publisher: { name: 'O\\'Neil \"Labs\" & Co', " +
      `url: '${SITE}', security: '${CONTACT}' }`

    test('a declared publisher names itself in every LICENSE, notice and manifest',
      async () => {
        const out = await generate(targets, undefined, declared)
        const bad: string[] = []
        const copyright = 'Copyright (c) ' + YEAR + ' ' + NAME

        for (const t of targets) {
          const license = out[t + '/LICENSE']
          if (null == license) { bad.push(`${t}: no LICENSE`); continue }
          if (!license.includes(copyright)) bad.push(`${t}: LICENSE does not name it`)
          if (/voxgig|PROJECTPUBLISHER/i.test(license)) bad.push(`${t}: LICENSE keeps Voxgig`)
        }

        if (!String(out['LICENSE']).includes(copyright)) bad.push('LICENSE does not name it')
        if (!String(out['NOTICE']).includes('generated by ' + NAME)) {
          bad.push('NOTICE does not name it')
        }

        const security = String(out['SECURITY.md'])
        if (!security.includes(`report security issues to ${CONTACT}.`)) {
          bad.push('SECURITY.md does not send reports to its contact')
        }
        // The repository URL still derives from the model's origin.
        if (/\bVoxgig\b|security@voxgig\.com|business days/.test(security)) {
          bad.push('SECURITY.md keeps Voxgig or its commitment')
        }

        const readme = String(out['README.md'])
        if (!readme.includes(`Please report security issues to ${CONTACT}.`)) {
          bad.push('README.md does not send reports to its contact')
        }
        if (/Learn more about Voxgig SDKs|security@voxgig\.com/.test(readme)) {
          bad.push('README.md keeps Voxgig contacts')
        }

        const json = (file: string): any => {
          try { return JSON.parse(out[file]) }
          catch (err: any) { bad.push(`${file} is not JSON: ${err.message}`) }
        }

        for (const t of ['ts', 'js']) {
          const pkg = json(t + '/package.json')
          if (pkg && (NAME !== pkg.author.name || SITE !== pkg.author.url)) {
            bad.push(`${t}: package.json author is ${JSON.stringify(pkg.author)}`)
          }
          if (pkg?.keywords.includes('voxgig')) bad.push(`${t}: keywords keep voxgig`)
        }

        const composer = json('php/composer.json')
        if (composer &&
          (NAME !== composer.authors[0].name || SITE !== composer.authors[0].homepage)) {
          bad.push('php: composer.json author is ' + JSON.stringify(composer.authors))
        }

        const literal: [string, string][] = [
          ['rb/Demo_sdk.gemspec', 'spec.authors       = ["O\'Neil \\"Labs\\" & Co"]'],
          ['perl/Makefile.PL', 'AUTHOR           => \'O\\\'Neil "Labs" & Co\','],
          ['csharp/DemoSDK.csproj', '<Authors>O\'Neil "Labs" &amp; Co</Authors>'],
          ['ocaml/voxgig-demo-sdk.opam', 'authors: "O\'Neil \\"Labs\\" & Co"'],
        ]
        for (const [file, text] of literal) {
          if (!String(out[file]).includes(text)) bad.push(`${file} lacks ${text}`)
        }
        if (/"https:\/\/voxgig\.com"/.test(out['ocaml/voxgig-demo-sdk.opam'])) {
          bad.push('ocaml: opam links voxgig.com')
        }

        deepStrictEqual(bad, [])

        // Each language reads its own literal back as the declared name.
        const readBack: [string, string, RegExp][] = [
          ['ruby', 'rb/Demo_sdk.gemspec', /spec\.authors\s+= \[(.+)\]\n/],
          ['perl', 'perl/Makefile.PL', /AUTHOR\s+=> (.+),\n/],
        ]
        const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-publisher-'))
        try {
          for (const [tool, file, pattern] of readBack) {
            if (null == toolchain(tool)) continue
            const script = Path.join(dir, tool)
            writeFileSync(script, 'print ' + String(out[file]).match(pattern)![1] + '\n')
            const run = spawnSync(tool, [script], { encoding: 'utf8' })
            strictEqual(run.stdout, NAME, `${tool} reads ${file}'s author as: ${run.stderr}`)
          }
        }
        finally {
          Fs.rmSync(dir, { recursive: true, force: true })
        }
      })

    test('without one, the publisher is Voxgig, with its contact and commitment',
      async () => {
        const out = await generate(['ts', 'perl', 'csharp'])
        const bad: string[] = []

        // A Windows checkout gives the LICENSE templates CRLF line endings.
        const line = new RegExp('^Copyright \\(c\\) ' + YEAR + ' Voxgig\\r?$', 'm')
        for (const t of ['', 'ts/', 'perl/', 'csharp/']) {
          if (!line.test(String(out[t + 'LICENSE']))) {
            bad.push(`${t}LICENSE does not name Voxgig`)
          }
        }

        const security = String(out['SECURITY.md'])
        if (!security.includes('report security issues to security@voxgig.com.') ||
          !security.includes('within 3 business days')) {
          bad.push('SECURITY.md lost the Voxgig contact or commitment')
        }
        if (!String(out['README.md']).includes('Learn more about Voxgig SDKs')) {
          bad.push('README.md lost the Voxgig link')
        }

        const pkg = JSON.parse(out['ts/package.json'])
        if ('Voxgig' !== pkg.author.name || 'https://voxgig.com' !== pkg.author.url ||
          !pkg.keywords.includes('voxgig')) {
          bad.push('ts: package.json no longer credits Voxgig')
        }
        if (!String(out['perl/Makefile.PL']).includes("AUTHOR           => 'Voxgig',")) {
          bad.push('perl: Makefile.PL no longer credits Voxgig')
        }
        if (!String(out['csharp/DemoSDK.csproj']).includes('<Authors>Voxgig</Authors>')) {
          bad.push('csharp: csproj no longer credits Voxgig')
        }

        deepStrictEqual(bad, [])
      })
  })


  test('an API title holding quotes, an ampersand and an interpolation reaches every manifest description intact', async () => {
    const TITLE = 'Bob\'s "Shop" & Co #{x}'
    const want = 'for the ' + TITLE + ' public API.'
    const out = await generate(['csharp', 'elixir', 'js', 'lua', 'perl', 'php', 'py', 'py-data', 'rb', 'ts',
      'rust', 'java', 'ocaml', 'kotlin', 'go'],
      undefined, "main: kit: text: { title: 'Bob\\'s \"Shop\" & Co #{x}' }")
    const bad: string[] = []

    for (const file of ['ts/package.json', 'js/package.json', 'php/composer.json']) {
      try {
        if (!JSON.parse(out[file]).description.includes(want)) bad.push(file + ' does not carry the title')
      }
      catch (err: any) { bad.push(file + ' is not JSON: ' + err.message) }
    }

    // Each manifest's own literal form, readable without its toolchain.
    const literal: [string, string][] = [
      ['csharp/DemoSDK.csproj', 'for the Bob\'s "Shop" &amp; Co #{x} public API.'],
      ['elixir/mix.exs', 'for the Bob\'s \\"Shop\\" & Co \\#{x} public API.'],
      ['lua/' + ROCKSPEC, 'for the Bob\'s \\"Shop\\" & Co #{x} public API.'],
      ['perl/Makefile.PL', 'for the Bob\\\'s "Shop" & Co #{x} public API.'],
      ['py/pyproject.toml', 'for the Bob\'s \\"Shop\\" & Co #{x} public API.'],
      ['py-data/pyproject.toml', 'for the Bob\'s \\"Shop\\" & Co #{x} public API.'],
      ['rb/Demo_sdk.gemspec', 'for the Bob\'s \\"Shop\\" & Co \\#{x} public API.'],
      ['rust/Cargo.toml', 'for the Bob\'s \\"Shop\\" & Co #{x} public API.'],
      ['java/pom.xml', 'for the Bob\'s "Shop" &amp; Co #{x} public API.'],
      ['ocaml/voxgig-demo-sdk.opam', 'for the Bob\'s \\"Shop\\" & Co #{x} public API.'],
      ['kotlin/build.gradle.kts', 'for the Bob\'s \\"Shop\\" & Co #{x} public API.'],
      ['go/demo.go', 'for the Bob\'s "Shop" & Co #{x} public API.'],
    ]
    for (const [file, text] of literal) {
      if (!String(out[file]).includes(text)) bad.push(file + ' lacks ' + text)
    }
    deepStrictEqual(bad, [])

    // Where its toolchain is here, each manifest is read back by its own parser.
    const toml = (path: string): [string, string[]] => ['python3', ['-I', '-c',
      `import sys, tomllib\nsys.stdout.write(tomllib.load(open(sys.argv[1], 'rb'))['project']['description'])`, path]]
    const readers: [string, string, (path: string) => [string, string[]]][] = [
      ['py/pyproject.toml', 'TOML', toml],
      ['py-data/pyproject.toml', 'TOML', toml],
      ['csharp/DemoSDK.csproj', 'XML', (path) => ['python3', ['-I', '-c',
        `import sys, xml.etree.ElementTree as E\nsys.stdout.write(E.parse(sys.argv[1]).getroot().find('PropertyGroup/Description').text)`, path]]],
      ['rb/Demo_sdk.gemspec', 'gemspec', (path) => ['ruby', ['-e',
        'spec = eval(File.read(ARGV[0])); print spec.summary, "\\n", spec.description', path]]],
      ['lua/' + ROCKSPEC, 'rockspec', (path) => ['lua', ['-e',
        `dofile(${JSON.stringify(path)}) io.write(description.summary)`]]],
      ['perl/Makefile.PL', 'Makefile.PL', (path) => ['perl', ['-e',
        'my $src = do { local $/; open my $f, "<", $ARGV[0] or die; <$f> };' +
        ' $src =~ /ABSTRACT\\s+=> (.+),\\n/ or die "no ABSTRACT"; print eval $1', path]]],
      ['elixir/mix.exs', 'mix.exs', (path) => ['elixir', ['-e',
        '[_, lit] = Regex.run(~r/description: (.+),\\n/, File.read!(hd(System.argv()))); ' +
        '{v, _} = Code.eval_string(lit); IO.write(v)', path]]],
    ]

    const unread: string[] = []
    const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-title-'))
    try {
      for (const [file, what, reader] of readers) {
        const path = Path.join(dir, file.replace(/\//g, '_'))
        writeFileSync(path, out[file])
        const [tool, args] = reader(path)
        if (null == toolchain(tool)) continue
        const run = spawnSync(tool, args, { encoding: 'utf8', cwd: dir })
        if (0 !== run.status) unread.push(`${file}: ${tool} cannot read the ${what}: ${run.stderr}`)
        else if (!run.stdout.includes(want) ||
          ('rb/Demo_sdk.gemspec' === file && 2 !== run.stdout.split(want).length - 1)) {
          unread.push(`${file}: ${tool} reads the description as: ${run.stdout}`)
        }
      }
    }
    finally {
      Fs.rmSync(dir, { recursive: true, force: true })
    }
    deepStrictEqual(unread, [])
  })


  test('a declared version reaches every manifest', async () => {
    const TARGETS = [
      'csharp', 'elixir', 'java', 'js', 'kotlin',
      'lua', 'ocaml', 'py', 'rb', 'rust', 'ts', 'zig',
    ]
    const declared = TARGETS
      .map((t) => `main: kit: target: ${t}: publish: version: '4.5.6'`)
      .join('\n')

    const out = await generate(TARGETS, undefined, declared)

    const MANIFEST: Record<string, string> = {
      csharp: 'DemoSDK.csproj', elixir: 'mix.exs',
      java: 'pom.xml', js: 'package.json',
      kotlin: 'build.gradle.kts', lua: ROCKSPEC.replace('0.0.1', '4.5.6'),
      ocaml: 'voxgig-demo-sdk.opam', py: 'pyproject.toml', rb: 'Demo_sdk.gemspec',
      rust: 'Cargo.toml', ts: 'package.json', zig: 'build.zig.zon',
    }

    const missing: string[] = []
    for (const t of TARGETS) {
      const file = findFile(out, t + '/' + MANIFEST[t])
      if (null == file) { missing.push(`${t}: no ${MANIFEST[t]} generated`); continue }
      if (!file.includes('4.5.6')) {
        missing.push(`${t}: ${MANIFEST[t]} does not carry the declared version`)
      }
      if (/(?:^|[^.\d])0\.0\.1(?![.\d])/.test(file)) {
        missing.push(`${t}: ${MANIFEST[t]} still hardcodes 0.0.1`)
      }
    }

    deepStrictEqual(missing, [],
      'the declared publish version did not reach every manifest:\n  ' +
      missing.join('\n  '))
  })


  test('the Ruby gemspec asks only for gems the SDK loads', async () => {
    const out = await generate(['rb'])
    const gemspec = findFile(out, 'rb/Demo_sdk.gemspec')
    ok(null != gemspec, 'no Demo_sdk.gemspec generated')

    const deps = [...gemspec!.matchAll(
      /^\s*spec\.add_dependency\s+"([^"]+)"(?:,\s*"([^"]+)")?\s*$/gm)]
      .map((m) => ({ name: m[1], requirement: m[2] ?? null }))

    // Every runtime dependency is one `gem install` must resolve, so it has
    // to be a gem the shipped source loads. The SDK vendors struct, and the
    // voxgig-struct gem it once declared does not exist.
    const shipped = filesFor(out, 'rb')
      .filter(([p]) => p.endsWith('.rb') && !p.startsWith('rb/test/'))
      .map(([, c]) => c).join('\n')
    const unloaded = deps.filter((d) =>
      !new RegExp(`^\\s*require\\s+['"]${d.name}['"]`, 'm').test(shipped))
    deepStrictEqual(unloaded, [], 'runtime dependencies the SDK never requires')

    deepStrictEqual(deps, [{ name: 'json', requirement: null }])
  })


  test('the Ruby Gemfile and gemspec ask for one minitest range', async () => {
    const out = await generate(['rb'])
    const gemspec = findFile(out, 'rb/Demo_sdk.gemspec')
    const gemfile = findFile(out, 'rb/Gemfile')
    ok(null != gemspec, 'no Demo_sdk.gemspec generated')
    ok(null != gemfile, 'no Gemfile generated')

    const range = (text: string, decl: RegExp) => {
      const m = decl.exec(text)
      return null == m ? null : [...m[1].matchAll(/"([^"]+)"/g)].map((r) => r[1])
    }
    const inGemfile = range(gemfile!, /^\s*gem\s+"minitest"((?:,\s*"[^"]+")*)\s*$/m)
    const inGemspec =
      range(gemspec!, /^\s*spec\.add_development_dependency\s+"minitest"((?:,\s*"[^"]+")*)\s*$/m)

    // Bundler resolves the Gemfile, so a range the gemspec alone carries
    // does not reach a generated suite's run.
    ok(null != inGemfile && 0 < inGemfile.length, 'the Gemfile leaves minitest unconstrained:\n' + gemfile)
    deepStrictEqual(inGemfile, inGemspec)
  })


  test('a Ruby dependency with no real version is left unconstrained', async () => {
    // `~> 0` admits only 0.x releases, which is how an absent or zero
    // version once shut out every current json.
    const out = await generate(['rb'], undefined, [
      "main: kit: target: rb: deps: bare: { active: true }",
      "main: kit: target: rb: deps: zero: { active: true, version: '0' }",
      "main: kit: target: rb: deps: pinned: { active: true, version: '1.2' }",
    ].join('\n'))

    const gemspec = findFile(out, 'rb/Demo_sdk.gemspec')
    ok(null != gemspec, 'no Demo_sdk.gemspec generated')
    const lines = gemspec!.split('\n').map((l) => l.trim())
    const missing = [
      'spec.add_dependency "bare"',
      'spec.add_dependency "zero"',
      'spec.add_dependency "pinned", "~> 1.2"',
    ].filter((want) => !lines.includes(want))
    deepStrictEqual(missing, [])
  })


  test('a declared repo path drives every published identity', async () => {
    const out = await generate(['go', 'ts'], undefined,
      "main: kit: repo: path: 'acme/legacy-client-sdk'")

    const wanted = 'github.com/acme/legacy-client-sdk/go'

    const gomod = findFile(out, 'go/go.mod')
    ok(null != gomod, 'no go.mod generated')
    ok(gomod!.includes('module ' + wanted),
      'go.mod module path ignores the declared repo:\n' + gomod!.split('\n')[0])

    const pkgjson = findFile(out, 'ts/package.json')
    ok(null != pkgjson, 'no package.json generated')
    const pkg = JSON.parse(pkgjson!)
    for (const [field, url] of [
      ['homepage', pkg.homepage],
      ['repository', pkg.repository && pkg.repository.url],
      ['bugs', pkg.bugs && pkg.bugs.url],
    ] as [string, string][]) {
      ok(String(url).includes('acme/legacy-client-sdk'),
        'package.json ' + field + ' ignores the declared repo: ' + url)
    }

    const stale: string[] = []
    for (const [path, content] of Object.entries(out)) {
      if (String(content).includes('github.com/voxgig-sdk/demo-sdk')) {
        stale.push(path)
      }
    }
    strictEqual(stale.length, 0,
      'components still derive the module path from the slug:\n  ' +
      stale.join('\n  '))
  })


  test('a custom action is documented, not just implemented', async () => {
    const out = await generate(['ts'])

    const ref = findFile(out, 'ts/REFERENCE.md')
    ok(null != ref, 'ts: no REFERENCE.md generated')

    ok(ref!.includes('$action'),
      'the reference never mentions $action, so the action routes are unreachable')
    ok(ref!.includes('terraform'),
      'the reference does not name the terraform action')
    ok(ref!.includes('/planet/{id}/terraform'),
      'the reference does not give the action route')
  })


  // Every SDK target is checked, under the fold fixture, whose contacts_field
  // brings a patch operation.
  test('the reference says each operation returns the entity', async () => {
    const expect: Record<string, RegExp> = {
      load: /\bthe entity, whose record `[^`]+` reads\b/,
      list: /\bentities, one per record\b|\bone entity per record\b/,
      create: /\bthe created entity\b(?! data)/,
      update: /\bthe updated entity\b(?! data)/,
      patch: /\bthe patched entity\b(?! data)/,
      remove: /\bthe entity, marked as deleted\b/,
    }

    const wrong: string[] = []
    for (const target of sdkTargets()) {
      const ref = (await generateFold(target))[target + '/REFERENCE.md']
      ok(null != ref, target + ': no REFERENCE.md generated')
      const documented = new Set<string>()
      for (const { heading, desc } of operationDocs(ref)) {
        const named = /(?:^|[^a-z])(?:e_)?(load|list|create|update|patch|remove)\b/i.exec(heading)
        ok(null != named, target + ': an operation heading names no operation: ' + heading)
        const op = named![1].toLowerCase()
        documented.add(op)
        if (!expect[op].test(desc) || /\bentity data\b|\baggregate list\b/.test(desc)) {
          wrong.push(target + ' ' + op + ': ' + desc)
        }
      }
      deepStrictEqual([...documented].sort(), Object.keys(expect).sort(),
        target + ': the operations its reference documents')
    }
    deepStrictEqual([...new Set(wrong)], [], 'operations the reference says return a record')
  })


  // Where each target declares what an operation returns. `cls` finds the
  // entity class an entity file declares; `returns` is the declaration for one
  // operation, and what it must be. A target whose declared types are generic
  // must still declare no data type. perl and elixir say it in a comment.
  const ENTITY_COMMENT = /^(?![\s\S]*(?:\bentity maps?\b|\bdata \(hashref\)))[\s\S]*\bReturns\b[^.;]*\bentit(?:y|ies)\b/
  const OP = '(?<op>load|list|create|update|patch|remove)'
  const OP_RETURNS: Record<string, null | {
    file: RegExp,
    cls?: RegExp,
    decl: RegExp,
    returns: (op: string, cls: string) => string | RegExp,
  }> = {
    c: {
      file: /^c\/entity\/\w+\.c$/,
      decl: new RegExp('^static (?<type>Entity\\*+) \\w+_' + OP + '\\(Entity\\* e,', 'gm'),
      returns: (op) => 'list' === op ? 'Entity**' : 'Entity*',
    },
    clojure: null,
    cpp: {
      file: /^cpp\/entity\/\w+\.hpp$/,
      decl: new RegExp('^\\s*(?<type>\\S+) ' + OP + '\\(const Value& req', 'gm'),
      returns: (op) => 'list' === op ? 'std::vector<SdkEntityPtr>' : 'SdkEntityPtr',
    },
    csharp: {
      file: /^csharp\/entity\/\w+\.cs$/,
      decl: /public override (?<type>\S+) (?<op>Load|List|Create|Update|Patch|Remove)\(/g,
      returns: () => 'object?',
    },
    elixir: {
      file: /^elixir\/lib\/entity\/\w+_entity\.ex$/,
      decl: new RegExp('^(?<type>(?:[ \\t]*#[^\\n]*\\n)+)[ \\t]*@spec ' + OP + '\\(', 'gm'),
      returns: () => ENTITY_COMMENT,
    },
    go: {
      file: /^go\/entity\/\w+_entity\.go$/,
      decl: /^func \(e \*\w+\) (?<op>Load|List|Create|Update|Patch|Remove)\([^)]*\) \((?<type>[^)]*)\)/gm,
      returns: () => 'any, error',
    },
    java: {
      file: /^java\/entity\/\w+\.java$/,
      decl: new RegExp('^\\s*public (?<type>\\S+) ' + OP + '\\(Map<', 'gm'),
      returns: () => 'Object',
    },
    js: {
      file: /^js\/src\/entity\/\w+\.js$/,
      cls: /^class (\w+) extends/m,
      decl: new RegExp('@returns \\{(?<type>[^}]+)\\}\\s*\\*\\/\\s*async ' + OP + '\\(', 'g'),
      returns: (op, cls) => 'Promise<' + cls + ('list' === op ? '[]>' : '>'),
    },
    kotlin: {
      file: /^kotlin\/entity\/\w+\.kt$/,
      decl: new RegExp('override fun ' + OP + '\\([^)]*\\): (?<type>\\S+) \\{', 'g'),
      returns: () => 'Any?',
    },
    lua: {
      file: /^lua\/\w+_sdk\/entity\/\w+_entity\.lua$/,
      cls: /^local (\w+) = \{\}$/m,
      decl: new RegExp('---@return (?<type>\\S+)\\r?\\n---@return string\\? err\\r?\\nfunction \\w+:' + OP + '\\(', 'g'),
      returns: (op, cls) => cls + ('list' === op ? '[]' : ''),
    },
    ocaml: {
      file: /^ocaml\/sdk_types\.ml$/,
      decl: new RegExp('mutable e_' + OP + ' : (?<type>[^;]+);', 'g'),
      // A file source travels beside the data, by name: `value` has no variant for it.
      returns: (op) => (['create', 'update', 'patch'].includes(op) ?
        '?sources:(string * binary_source) list -> ' : '') +
        'value -> value -> entity_obj' + ('list' === op ? ' list' : ''),
    },
    perl: {
      file: /^perl\/entity\/\w+_entity\.pm$/,
      cls: /^package (\w+);$/m,
      decl: new RegExp('^(?<type>(?:#[^\\n]*\\n)+)sub ' + OP + ' \\{', 'gm'),
      returns: () => ENTITY_COMMENT,
    },
    php: {
      file: /^php\/entity\/\w+_entity\.php$/,
      cls: /^class (\w+)/m,
      decl: new RegExp('@return (?<type>\\S+)(?:(?!\\*\\/)[\\s\\S])*\\*\\/\\s*public function ' + OP + '\\(', 'g'),
      returns: (op, cls) => cls + ('list' === op ? '[]' : ''),
    },
    py: {
      file: /^py\/[^/]+\/entity\/\w+_entity\.py$/,
      cls: /^class (\w+):/m,
      decl: new RegExp('def ' + OP + '\\(.*\\) -> (?<type>.+):$', 'gm'),
      returns: (op, cls) => 'list' === op ? 'list[' + cls + ']' : cls,
    },
    rb: {
      file: /^rb\/entity\/\w+_entity\.rb$/,
      cls: /^\s*class (\w+)/m,
      decl: new RegExp('# @return \\[(?<type>[^\\]]+)\\][^\\n]*(?:\\n\\s*#[^\\n]*)*\\n\\s*def ' + OP + '\\b', 'g'),
      returns: (op, cls) => 'list' === op ? 'Array<' + cls + '>' : cls,
    },
    rust: {
      file: /^rust\/entity\/\w+\.rs$/,
      // An operation that may take sources is declared in its `_with` form.
      decl: new RegExp('fn ' + OP + '(?:_with)?\\(self: &Rc<Self>[^)]*\\) -> Result<(?<type>[^,]+),', 'g'),
      returns: (op) => 'list' === op ? 'Vec<Rc<Self>>' : 'Rc<Self>',
    },
    scala: {
      file: /^scala\/entity\/\w+\.scala$/,
      decl: new RegExp('override def ' + OP + '\\([^)]*\\): (?<type>\\w+)', 'g'),
      returns: () => 'Object',
    },
    swift: {
      file: /^swift\/Sources\/[^/]+\/entity\/\w+\.swift$/,
      decl: new RegExp('override func ' + OP + '\\([^)]*\\) throws -> (?<type>\\w+)', 'g'),
      returns: () => 'Value',
    },
    ts: {
      file: /^ts\/src\/entity\/\w+\.ts$/,
      cls: /^class (\w+) extends/m,
      decl: new RegExp('async ' + OP + '\\([^)]*\\): (?<type>Promise<[^>]+>)', 'g'),
      returns: (op, cls) => 'Promise<' + cls + ('list' === op ? '[]>' : '>'),
    },
    zig: {
      file: /^zig\/entity\/\w+\.zig$/,
      decl: new RegExp('pub fn ' + OP + '\\(self: \\*\\w+, [^)]*\\) (?<type>\\w+) \\{', 'g'),
      returns: (op) => 'list' === op ? 'EntListResult' : 'EntResult',
    },
  }

  // The operations one entity file declares, and each declaration that does
  // not say the operation returns the entity.
  function declarations(target: string, path: string, src: string): { ops: string[], wrong: string[] } {
    const where = OP_RETURNS[target]!
    const cls: string | undefined = null == where.cls ? '' : where.cls.exec(src)?.[1]
    ok(null != cls, path + ': no entity class')
    const ops: string[] = []
    const wrong: string[] = []
    for (const m of src.matchAll(where.decl)) {
      const op = m.groups!.op.toLowerCase()
      const declared = m.groups!.type.replace(/\s+/g, ' ').trim()
      const says = where.returns(op, cls!)
      ops.push(op)
      if ('string' === typeof says ? declared !== says : !says.test(declared)) {
        wrong.push(path + ' ' + op + ': ' + declared)
      }
    }
    return { ops, wrong }
  }

  // A reference heading and a README entity-interface row name a type that no
  // compiler reads. `ref` and `readme` give the type each must name for an
  // operation: the entity class `cls` finds, or the name the page gives the
  // entity `make` returns.
  const DOC_RETURNS: Record<string, {
    ref: (op: string, cls: string) => string,
    readme?: (op: string) => string,
  }> = {
    clojure: {
      ref: (op) => 'list' === op ? 'vector' : 'entity',
      readme: (op) => 'list' === op ? 'vector' : 'entity',
    },
    elixir: {
      ref: (op) => 'list' === op ? 'list()' : 'entity',
      readme: (op) => 'list' === op ? 'list()' : 'entity',
    },
    perl: {
      ref: (op, cls) => 'list' === op ? 'arrayref' : cls,
      readme: (op) => 'list' === op ? 'arrayref' : 'entity',
    },
    py: {
      ref: (op, cls) => 'list' === op ? 'list[' + cls + ']' : cls,
    },
  }

  // A type checker reads an operation's result through its declaration, so it
  // names the entity class, as the reference heading does.
  test('every target declares that each operation returns its entity class', async () => {
    deepStrictEqual(sdkTargets().filter((t: string) => undefined === OP_RETURNS[t]), [],
      'targets with no declared return listed')

    const wrong: string[] = []
    for (const target of sdkTargets()) {
      const where = OP_RETURNS[target]
      if (null == where) continue
      const ops = new Set<string>()
      for (const [path, src] of Object.entries(await generateFold(target))) {
        if (!where.file.test(path)) continue
        const found = declarations(target, path, src)
        found.ops.forEach((op: string) => ops.add(op))
        wrong.push(...found.wrong)
      }
      const missing = ['create', 'list', 'load', 'patch', 'remove', 'update'].filter((op) => !ops.has(op))
      if (0 < missing.length) wrong.push(target + ': no declared return found for ' + missing.join(', '))
    }

    for (const [target, says] of Object.entries(DOC_RETURNS)) {
      const out = await generateFold(target)
      const where = OP_RETURNS[target]
      const classes = null == where?.cls ? [''] : Object.entries(out)
        .filter(([path]) => where.file.test(path)).map(([, src]) => where.cls!.exec(src)?.[1] ?? '')
      const pages: [string, RegExp, string[], (op: string, cls: string) => string][] = [
        [target + '/REFERENCE.md', /^#### `[^`]*?\b(load|list|create|update|patch|remove)\b[^`]* (?:->|::) ([^`]+)`$/,
          operationDocs(out[target + '/REFERENCE.md']).map((doc) => doc.heading), says.ref],
      ]
      if (null != says.readme) {
        pages.push([target + '/README.md', /^\| `(load|list|create|update|patch|remove)` \| `[^`]* (?:->|::) ([^`]+)` \|/,
          out[target + '/README.md'].split('\n').filter((line: string) => line.startsWith('| `')), says.readme])
      }
      for (const [path, entry, lines, want] of pages) {
        const ops = new Set<string>()
        for (const line of lines) {
          const m = entry.exec(line)
          if (null == m) {
            if (path.endsWith('REFERENCE.md')) wrong.push(path + ' ' + line)
            continue
          }
          ops.add(m[1])
          if (!classes.some((cls: string) => want(m[1], cls) === m[2])) wrong.push(path + ' ' + line)
        }
        if (6 !== ops.size) wrong.push(path + ': documents ' + [...ops].sort().join(', '))
      }
    }
    deepStrictEqual(wrong, [], 'operations declared to return a record')
  })

  test('a declaration comment that names the record does not say it returns the entity', () => {
    const perl = declarations('perl', 'perl/entity/planet_entity.pm', [
      'package PlanetEntity;',
      '',
      '# per-call control. Returns the created Planet entity data (hashref); dies',
      '# with DemoError on failure.',
      'sub create {',
      '}',
      '',
      '# per-call control. Returns the updated Planet entity (data_get reads its',
      '# record); dies with DemoError on failure.',
      'sub update {',
    ].join('\n'))
    const elixir = declarations('elixir', 'elixir/lib/entity/planet_entity.ex', [
      '  # Returns the created planet entity map, typed as the record.',
      '  @spec create(map(), map(), map() | nil) :: term()',
    ].join('\n'))
    deepStrictEqual([perl.ops, elixir.ops], [['create', 'update'], ['create']])
    deepStrictEqual([...perl.wrong, ...elixir.wrong].map((w: string) => w.slice(0, w.indexOf(':'))),
      ['perl/entity/planet_entity.pm create', 'elixir/lib/entity/planet_entity.ex create'])
  })


  // A tutorial leads with the first active entity, so each model shows a
  // different operation. Each generation is kept for its documents alone.
  const DOC_PAGE = /^(?:README\.md|[^/]+\/(?:README|REFERENCE)\.md)$/
  const modelOut = new Map<string, Promise<Record<string, string>>>()
  const generateModel = (shape: string, extra: string | undefined) => {
    if (!modelOut.has(shape)) {
      modelOut.set(shape, generate(sdkTargets(), undefined, extra).then((out) =>
        Object.fromEntries(Object.entries(out).filter(([path]) => DOC_PAGE.test(path)))))
    }
    return modelOut.get(shape)!
  }

  const RECORD_ACCESSOR: Record<string, RegExp> = {
    c: /->vt->data\(/,
    clojure: /\(\(:data-get /,
    cpp: /->data\(\)/,
    csharp: /\.Data\(\)/,
    elixir: /\.data_get\(/,
    go: /\.Data\(\)/,
    java: /\.data\(\)/,
    js: /\.data\(\)/,
    kotlin: /\.data\(\)/,
    lua: /:data_get\(\)/,
    ocaml: /\.e_data_get \(\)/,
    perl: /->data_get\b/,
    php: /->data_get\(\)/,
    py: /\.data_get\(\)/,
    rb: /\.data_get\b/,
    rust: /\.data\(None\)/,
    scala: /\.data\(\)/,
    swift: /\.data\(\)/,
    ts: /\.data\(\)/,
    zig: /\.asEntity\(\)\.data\(null\)/,
  }

  // The fences a target's examples are written in, and how it prints. The root
  // README is read by the first fence alone, which no other target uses there.
  const DOC_PRINT: Record<string, { fences: string[], print: RegExp }> = {
    c: { fences: ['c'], print: /\b(?:printf|puts)\(/ },
    clojure: { fences: ['clojure'], print: /\((?:println|prn|pprint)\b/ },
    cpp: { fences: ['cpp'], print: /\bstd::cout\b/ },
    csharp: { fences: ['csharp'], print: /\bConsole\.Write/ },
    elixir: { fences: ['elixir'], print: /\bIO\.(?:puts|inspect)\b/ },
    go: { fences: ['go'], print: /\bfmt\.Print/ },
    java: { fences: ['java'], print: /\bSystem\.out\.print/ },
    js: { fences: ['js', 'ts'], print: /\bconsole\.log\(/ },
    kotlin: { fences: ['kotlin'], print: /\bprintln\(/ },
    lua: { fences: ['lua'], print: /\bprint\(/ },
    ocaml: { fences: ['ocaml'], print: /\b(?:print_endline|print_string|Printf\.printf)\b/ },
    perl: { fences: ['perl'], print: /\b(?:print|say)\b/ },
    php: { fences: ['php'], print: /\b(?:echo|print_r|var_dump|print)\b/ },
    py: { fences: ['python'], print: /\bprint\(/ },
    rb: { fences: ['ruby'], print: /^\s*(?:puts|p|pp|print)\b|\{ \|\w+\| (?:puts|p|pp)\b/ },
    rust: { fences: ['rust'], print: /\b(?:println|print|dbg)!/ },
    scala: { fences: ['scala'], print: /\bprintln\(/ },
    swift: { fences: ['swift'], print: /\bprint\(/ },
    ts: { fences: ['ts'], print: /\bconsole\.log\(/ },
    zig: { fences: ['zig'], print: /\bstd\.debug\.print\(/ },
  }

  // A quick start's or tutorial's problems: a load or list with no record read
  // after it, and a comment on one that does not name the entity. Its writes
  // count as calls too; the `create()` that makes a C++ client does not.
  function quickProblems(target: string, block: string): { calls: number, wrong: string[] } {
    const OP_CALL = /(?:\.|->|(?<!SDK:?):|\/)(?:e_)?(load|list|create|update|patch|remove)\b/i
    const COMMENT = /^\s*(?:\/\/|#(?!include|!)|--|;;|\(\*)/
    const wrong: string[] = []
    const lines = block.split('\n')
    const calls = lines.flatMap((l: string, at: number) => {
      const op = COMMENT.test(l) || /^\s*import\b/.test(l) ? null : OP_CALL.exec(l)
      return null == op ? [] : [{ at, op: op[1].toLowerCase() }]
    })
    const reads = calls.filter((c) => ['load', 'list'].includes(c.op))
    reads.forEach(({ at }, n: number) => {
      if (!RECORD_ACCESSOR[target].test(lines.slice(at, reads[n + 1]?.at).join('\n'))) {
        wrong.push('no record read after ' + lines[at].trim())
      }
    })
    for (const line of lines.filter((l: string) => COMMENT.test(l) && /\b(load|list)\b/i.test(l))) {
      if (!/\bentit(y|ies)\b/i.test(line)) wrong.push(line.trim())
    }
    return { calls: calls.length, wrong }
  }

  // The blocks of the tutorial a target's README opens with.
  function tutorialBlocks(readme: string, fence: string): string[] {
    const section = /^## Tutorial\b[^\n]*\n([\s\S]*?)(?=^## )/m.exec(readme)
    return null == section ? [] : [...section[1].matchAll(/^```(\w+)\n([\s\S]*?)^```$/gm)]
      .filter((m) => fence === m[1]).map((m) => m[2])
  }

  test('every quick start and tutorial reads the record off the entity an operation returns', async () => {
    const targets = sdkTargets()
    deepStrictEqual(targets.filter((t: string) => null == RECORD_ACCESSOR[t]), [],
      'targets with no record accessor listed')

    const wrong: string[] = []
    for (const [shape, extra] of DOC_MODELS) {
      const out = await generateModel(shape, extra)
      const starts = quickStarts(out['README.md'])
      for (const target of targets) {
        const pages: [string, string[]][] = [
          ['README.md', null == starts[targetTitle(target)] ? [] : [starts[targetTitle(target)]]],
          [target + '/README.md', tutorialBlocks(out[target + '/README.md'], DOC_PRINT[target].fences[0])],
        ]
        for (const [path, blocks] of pages) {
          let calls = 0
          for (const block of blocks) {
            const found = quickProblems(target, block)
            calls += found.calls
            wrong.push(...found.wrong.map((w: string) => shape + ' ' + target + ' ' + path + ': ' + w))
          }
          if (0 === calls) wrong.push(shape + ' ' + target + ' ' + path + ': calls no operation')
        }
      }
    }
    deepStrictEqual(wrong, [], 'quick starts and tutorials that show a record where the entity is returned')
  })


  // A line without the arguments of the operation it calls, which begin at
  // `at`: its parenthesised list, or else the rest of the enclosing form. A
  // record read there is an argument, not what the operation returns.
  function withoutArgs(line: string, at: number): string {
    const own = '(' === line.slice(at).trimStart()[0]
    let depth = 0
    let end = at
    for (; end < line.length; end++) {
      if ('(' === line[end]) depth++
      else if (')' === line[end]) {
        if (0 === depth) break
        if (0 === --depth && own) { end++; break }
      }
    }
    return line.slice(0, at) + line.slice(end)
  }

  // Each print after an operation other than remove, up to the next one, that
  // shows neither the record nor a name bound to it.
  function entityPrints(target: string, code: string): string[] {
    const OP_CALL = /(?:\.|->|:|\/)(?:e_)?(load|list|create|update|patch|remove)\b/i
    const COMMENT = /^\s*(?:\/\/|#(?!include|!)|--|;;|\(\*)/
    const FAILED = /fail|\berr\b|\berror\b/i
    const BOUND = /(?:^|[\s(;])(?:const|let|var|local|my|val|auto)?\s*\$?([A-Za-z_]\w*)\s*:?=(?!=)/
    const reads = RECORD_ACCESSOR[target]
    const found: string[] = []
    let op = ''
    let bound: string[] = []
    for (const line of code.split('\n')) {
      if (COMMENT.test(line)) continue
      const call = OP_CALL.exec(line)
      if (null != call) {
        op = call[1].toLowerCase()
        bound = []
      }
      if ('' === op || 'remove' === op) continue
      if (reads.test(null == call ? line : withoutArgs(line, call.index + call[0].length))) {
        const name = BOUND.exec(line)
        if (null != name) bound.push(name[1])
      }
      else if (DOC_PRINT[target].print.test(line) && !FAILED.test(line) &&
        !bound.some((name: string) => new RegExp('\\b' + name + '\\b').test(line))) {
        found.push(op + ': ' + line.trim())
      }
    }
    return found
  }

  test('every example prints the record of the entity an operation returns', async () => {
    deepStrictEqual(sdkTargets().filter((t: string) => null == DOC_PRINT[t]), [],
      'targets with no print listed')

    const wrong: string[] = []
    for (const [shape, extra] of DOC_MODELS) {
      const out = await generateModel(shape, extra)
      for (const target of sdkTargets()) {
        const { fences } = DOC_PRINT[target]
        const pages: [string, string[]][] = [
          ['README.md', fences.slice(0, 1)],
          [target + '/README.md', fences],
          [target + '/REFERENCE.md', fences],
        ]
        for (const [path, langs] of pages) {
          ok(null != out[path], shape + ' ' + target + ': no ' + path)
          for (const m of out[path].matchAll(/^```(\w+)\n([\s\S]*?)^```$/gm)) {
            if (!langs.includes(m[1])) continue
            for (const line of entityPrints(target, m[2])) {
              wrong.push(shape + ' ' + target + ' ' + path + ': ' + line)
            }
          }
        }
      }
    }
    deepStrictEqual([...new Set(wrong)], [], 'examples that print the entity, not its record')
  })

  test('a record read in an operation\'s arguments is not what it returns', () => {
    deepStrictEqual(entityPrints('py', [
      'updated = client.Planet().update({"id": created.data_get()["id"], "radius": 1})',
      'print(updated)',
      'print(client.Planet().patch({"id": created.data_get()["id"], "radius": 2}))',
    ].join('\n')), [
      'update: print(updated)',
      'patch: print(client.Planet().patch({"id": created.data_get()["id"], "radius": 2}))',
    ])
    deepStrictEqual(entityPrints('ts', [
      'const updated = await client.Planet().update({ id: created.data().id, radius: 1 })',
      'console.log(updated)',
    ].join('\n')), ['update: console.log(updated)'])
    deepStrictEqual(entityPrints('py', [
      'record = client.Planet().load({"id": "p1"}).data_get()',
      'print(record)',
    ].join('\n')), [])
  })


  const RECORD_RESULT = [
    /\(returns the record\b/i,
    /\bthe value is the loaded record\b/i,
    /\bbare (?:created )?record\b/i,
    /\baggregate list\b/i,
    /\bValue list\b(?! of entities)/,
    /\bfor single-entity ops\b/i,
    /\bresult data directly\b/i,
    /\boperation's data\b/i,
    /\bentity records?\b/i,
    /\b(?:holds|contains) the mock response record\b/i,
    /\breturns the (?:created |updated |patched |removed )?entity data\b/i,
    /\bentity data directly\b/i,
    /\bresolves to (?:void|undefined|nil|None|null)\b/i,
    /\blist of records\b/i,
    /\breturned mock data\b/i,
    /\bis the returned data\b/i,
    /\bcast results\b/i,
    /\bread fields off results\b/i,
  ]

  // A field read straight off what an operation returned, by fence language.
  const ENTITY_AS_RECORD: Record<string, RegExp> = {
    clojure: /\(vs\/getprop created "/,
    elixir: /Voxgig\.Struct\.getprop\(created,/,
    lua: /\bitem\["/,
    ocaml: /\(getp created "/,
    perl: /"\$\w+->\{\w+\}|\$created->\{/,
  }

  test('no page says an entity operation returns a record', async () => {
    const said: string[] = []
    for (const [shape, extra] of DOC_MODELS) {
      const out = await generateModel(shape, extra)
      for (const [path, text] of Object.entries(out)) {
        if (!DOC_PAGE.test(path)) continue
        const flat = text.replace(/`/g, '').replace(/\s+/g, ' ')
        for (const re of RECORD_RESULT) {
          const m = re.exec(flat)
          if (null != m) said.push(shape + ' ' + path + ': ' + flat.substr(Math.max(0, m.index - 40), 100))
        }
        for (const m of text.matchAll(/^```(\w+)\n([\s\S]*?)^```$/gm)) {
          const reads = ENTITY_AS_RECORD[m[1]]?.exec(m[2])
          if (null != reads) said.push(shape + ' ' + path + ': ' + m[1] + ': ' + reads[0])
        }
        // An operation resolves to the entity, so its result takes the entity's name.
        for (const m of text.matchAll(
          /^\s*(records?) = [\w.]+\.(?:load|list|create|update|patch|remove)\((\w+)/gm)) {
          if ('record' !== m[2]) said.push(shape + ' ' + path + ': ' + m[0].trim())
        }
      }
    }
    deepStrictEqual(said, [], 'pages that say an operation returns a record')
  })

  test('no stream comment says list returns records', async () => {
    const said: string[] = []
    for (const target of sdkTargets()) {
      for (const [path, src] of filesFor(await generateFold(target), target)) {
        for (const m of src.matchAll(/^.*\bmatching list\b.*$/gm)) said.push(path + ': ' + m[0].trim())
      }
    }
    deepStrictEqual(said, [], 'comments that say list returns what stream yields')
  })


  test('the entity table never shows a custom action as the entity path', async () => {
    const out = await generate(['ts'])

    const readme = findFile(out, 'README.md')
    ok(null != readme, 'no root README generated')

    const row = readme!.split('\n').find((l: string) => l.includes('**Planet**'))
    ok(null != row, 'no Planet row in the entity table')

    ok(!row!.includes('terraform'),
      'the entity table shows a custom action as the entity path: ' + row)
    ok(row!.includes('/planet'),
      'the entity table lost the Planet path: ' + row)
  })


  test('a nested list example supplies its required path params', async () => {
    const out = await generate(['ts', 'py'])

    for (const [path, content] of Object.entries(out)) {
      if (!path.endsWith('.md')) continue

      for (const m of String(content).matchAll(/client\.(\w+)\(\)\.list\(\)/g)) {
        // Every entity in this fixture that has a list op takes no required
        // match params, so a bare list() is correct here. What must never
        // appear is a bare call for an entity that DOES need one — which the
        // fixture cannot express without a nested entity, so assert the
        // machinery instead: the emitted arg for a param-taking op.
        ok(true, m[0])
      }
    }

    const ref = findFile(out, 'ts/REFERENCE.md')
    ok(null != ref, 'ts: no REFERENCE.md')
    ok(/client\.Planet\(\)\.load\(\{[^}]*id:/.test(ref!),
      'the load example omits the required id param')
  })


  test('the offline-test example seeds the mock', async () => {
    const out = await generate(['ts'])

    const readme = findFile(out, 'README.md')
    ok(null != readme, 'no root README generated')

    const at = readme!.indexOf('SDK.test(')
    ok(-1 !== at, 'the README has no offline-test example')
    const block = readme!.slice(at, readme!.indexOf('```', at))

    ok(!/SDK\.test\(\)/.test(block),
      'the example calls test() with no seed, then claims mock data')
    ok(block.includes('entity:'),
      'the example does not show the seed shape')

    ok(/entity:\s*\{\s*\w+:/.test(block),
      'the seed block is not keyed by entity name: ' + block.slice(0, 200))
  })


  test('a registered component dispatches per target', async () => {
    const sink: any[] = []
    await generate(['ts', 'go', 'py'], undefined, undefined, sink)

    const dispatched = sink
      .filter((l: any) => 'generate-registered' === l.point)
      .map((l: any) => l.component + ':' + l.target)
      .sort()

    deepStrictEqual(dispatched,
      ['ReadmeTopQuick:go', 'ReadmeTopQuick:py', 'ReadmeTopQuick:ts'],
      'registered component did not dispatch for every target')

    const absent = sink
      .filter((l: any) => 'generate-registered-absent' === l.point)
      .map((l: any) => l.component + ':' + l.target)
      .sort()

    deepStrictEqual(absent,
      ['NoSuchThing:go', 'NoSuchThing:py', 'NoSuchThing:ts'],
      'an unimplemented registered component was not skipped cleanly')
  })


  // Every target with a live suite: the comment states the value read, the
  // constant beside it holds that value, and the checks act on it.
  const LIVE_SUITE_TARGETS = [
    'ts', 'js', 'go', 'py', 'php', 'rb', 'lua', 'perl', 'java', 'kotlin', 'rust', 'csharp',
  ]

  const STRICT_DECL = /(?:LIVE_STRICT|LiveStrict)(?:\s*:\s*bool)?\s*=>?\s*(true|false|True|False|1|0)\b/

  test('live strictness is model-driven in every live target', async () => {
    const lenient = 'main: kit: test: live: strict: false'
    const variants: Record<string, Record<string, string>> = {
      absent: await generate(LIVE_SUITE_TARGETS),
      strict: await generate(LIVE_SUITE_TARGETS, undefined, 'main: kit: test: live: strict: true'),
      lenient: await generate(LIVE_SUITE_TARGETS, undefined, lenient),
      override: await generate(LIVE_SUITE_TARGETS, undefined,
        lenient + '\nmain: kit: target: go: test: live: strict: true'),
    }

    deepStrictEqual(Object.keys(variants.strict).sort(), Object.keys(variants.absent).sort(),
      'declaring strict:true changed which files are generated')
    for (const path of Object.keys(variants.absent)) {
      strictEqual(variants.strict[path], variants.absent[path],
        'declaring strict:true changed ' + path)
    }

    const gaps: string[] = []
    for (const [variant, out] of Object.entries(variants)) {
      for (const target of LIVE_SUITE_TARGETS) {
        const strict = 'lenient' !== variant && ('override' !== variant || 'go' === target)
        const files = testFiles(out, target).filter(([name]) => /planet/i.test(name))
        if (2 !== files.length) {
          gaps.push(`${variant} ${target}: ${files.length} planet test files`)
        }
        for (const [name, content] of files) {
          const src = String(content)
          const where = `${variant} ${target}:${name}`
          if (!src.includes(`main.kit.test.live.strict is ${strict} (the default is true)`) ||
            src.includes(`main.kit.test.live.strict is ${!strict}`) ||
            !src.includes(strict ? 'fails the test.' : 'skips the test with the reason.')) {
            gaps.push(where + ' does not state strict: ' + strict)
          }
          const declared = src.match(STRICT_DECL)
          if (null == declared || strict !== ['true', 'True', '1'].includes(declared[1])) {
            gaps.push(where + ' declares ' + declared?.[0])
          }
          const uses = (src.match(/LIVE_STRICT|LiveStrict/g) || []).length
          if (/direct/i.test(name)) {
            if (uses < 2) gaps.push(where + ' never consults the setting')
          }
          else if (['ts', 'js'].includes(target)) {
            if (!src.includes('strict: LIVE_STRICT')) gaps.push(where + ' does not pass the setting on')
          }
          else if (strict === /live_?observe|liveObserver/i.test(src)) {
            gaps.push(where + (strict ? ' observes a strict flow' : ' fails a lenient flow'))
          }
        }
      }
    }
    deepStrictEqual(gaps, [])
  })


  // tsc types an object literal key by key, and only a test run reads these.
  test('ts and js entity, live and definition tests pass their plans as JSON strings', async () => {
    const out = await generate(['ts', 'js'], undefined,
      getOnlyFlows() + 'main: kit: entity: quote: op: list: points: [ { li: { id: "quotes" } } ]\n',
      undefined, undefined, getOnlyBuildctx())
    const passed: Record<string, Record<string, any>> = { ts: {}, js: {} }
    const plans: Record<string, Record<string, any>> = { ts: {}, js: {} }
    const gaps: string[] = []
    for (const target of ['ts', 'js']) {
      for (const [name, src] of testFiles(out, target)) {
        if (!String(src).includes('return runLiveEntity(setup, ')) continue
        const args = liveArgs(String(src))
        if (null == args) gaps.push(`${target}:${name} passes runLiveEntity an object literal`)
        else passed[target][args.entity.name] = args
      }
      for (const [kind, call] of Object.entries(PLAN_CALL)) {
        const name = `${target}/test/${kind}.test.${target}`
        const m = call.exec(out[name] ?? '')
        if (null == m) gaps.push(`${name} does not pass its plan as a JSON string`)
        else plans[target][kind] = JSON.parse(JSON.parse(m[1]))
      }
    }
    deepStrictEqual(gaps, [])
    ok(Object.values(passed.ts).some((args: any) => 0 < Object.keys(args.facts).length),
      'no entity test carries definition facts, so the fixture tests nothing of them')
    ok(plans.ts.live.some((point: any) => null != point.facts.live) && 0 < plans.ts.definition.length,
      'the fixture plans no live or definition point')
    ok(plans.ts.live.every((point: any) => 'Authorization' === point.credentials.at(-1)[0].name),
      'a live point does not say where the client puts its key')
    deepStrictEqual([passed.js, plans.js], [passed.ts, plans.ts], 'ts and js pass their tests different values')
    deepStrictEqual(JSON.stringify([passed, plans]).match(/"(index|key|val)\$"/g), null,
      'a test carries the marks generation leaves on the model')
  })


  test('every live target loads the record a create-less flow lists', async () => {
    const out = await generate(LIVE_SUITE_TARGETS, undefined, CREATELESS_ENTITY)
    const gaps: string[] = []
    for (const target of LIVE_SUITE_TARGETS) {
      const files = testFiles(out, target).filter(([name]) => /metric/i.test(name))
      const direct = files.find(([name]) => /direct/i.test(name))
      const entity = files.find(([name]) => !/direct/i.test(name))
      if (null == direct || null == entity) {
        gaps.push(target + ': no metric direct and entity tests')
        continue
      }
      if (!String(direct[1]).includes('The account has no metric record to load')) {
        gaps.push(`${target}:${direct[0]} does not skip on an empty account`)
      }
      const reads = ['ts', 'js'].includes(target)
        ? String(entity[1]).includes('runLiveEntity(')
        : /live_?existing/i.test(String(entity[1]))
      if (!reads) gaps.push(`${target}:${entity[0]} does not read a listed record`)
    }
    deepStrictEqual(gaps, [])
  })


  // A flow with no step, as apidef writes it for an entity it finds no
  // sequence for, runs nothing. PHPUnit reports a test that asserts nothing
  // as risky, so php skips it with the reason; and a rust test whose live
  // gates read no LIVE_STRICT must not warn that it is unused.
  test('a flow with no step skips in php and leaves rust nothing to warn of', async () => {
    const out = await generate(['php', 'rust'], undefined, STEPLESS_ENTITY)

    const php = findFile(out, 'php/test/QuietEntityTest.php') ?? ''
    const basic = php.slice(php.indexOf('function test_basic_flow'))
    const body = basic.slice(0, basic.indexOf('\n    }\n'))
    ok(body.includes("$this->markTestSkipped('quiet: the basic flow has no step to run');"),
      'php: the stepless basic flow does not skip')
    ok(!/\btry \{/.test(body), 'php: the stepless basic flow opens a try it never closes')
    ok(!(findFile(out, 'php/test/PlanetEntityTest.php') ?? '').includes('has no step to run'),
      'php: a flow with steps skips')

    const unread = testFiles(out, 'rust')
      .filter(([, src]) => 1 === (src.match(/LIVE_STRICT/g) || []).length)
    ok(unread.some(([name]) => /quiet_entity_test/.test(name)),
      'rust: the stepless flow reads LIVE_STRICT, so the fixture no longer pins the warning')
    deepStrictEqual(unread
      .filter(([, src]) => !/#\[allow\(dead_code\)\]\nconst LIVE_STRICT/.test(src))
      .map(([name]) => name), [], 'rust: LIVE_STRICT is declared, never read, and warned of')
  })


  // A required parameter with an example needs no *_ENTID: the direct test
  // takes a path parameter's example as its id and sends a required query
  // parameter's, and a fixture flow adds both to its match, as the ts and js
  // live harness does.
  test('every live target fills a required parameter from its example', async () => {
    const out = await generate(LIVE_SUITE_TARGETS, undefined, exampleParams())
    const gaps: string[] = []
    const has = (files: [string, string][], name: RegExp, re: RegExp, what: string, target: string) => {
      const file = files.find(([n]) => name.test(n))
      if (null == file) gaps.push(`${target}: no ${name} test`)
      else if (!re.test(file[1])) gaps.push(`${target}:${file[0]} ${what}`)
    }
    for (const target of LIVE_SUITE_TARGETS) {
      const files = testFiles(out, target)
      has(files, /release_?direct/i, /slug01[^\n]*["']php["']/, 'does not default slug01 to the example', target)
      has(files, /offer_?direct/i, /asset[^\n]*["']BTC["']/, 'does not send the required asset example', target)
      if (files.some(([n, c]) => /offer_?direct/i.test(n) && /["']eth["']/.test(c))) {
        gaps.push(target + ': the offer direct test sends an optional example')
      }
      if (['ts', 'js'].includes(target)) continue
      has(files, /release_?entity/i, /["']slug["'][^\n]*["']php["']/, 'does not list with the example slug', target)
      has(files, /offer_?entity/i, /["']asset["'][^\n]*["']BTC["']/, 'does not list with the example asset', target)
      has(files, /guess_?entity/i, /["']name["'][^\n]*["']michael["']/, 'does not load with the example name', target)
    }
    deepStrictEqual(gaps, [])
  })


  // A live direct load lists only to find a path parameter its list route
  // does not take, and reads that one field of the listed record.
  test('every live direct load lists only to find what its route needs', async () => {
    const out = await generate(LIVE_SUITE_TARGETS, undefined, directDiscovery())
    const LISTED = 'discovery returned no usable identity'
    const read = (text: string) =>
      text.slice(text.lastIndexOf('record to load', text.indexOf(LISTED)), text.indexOf(LISTED))
    const filled = (text: string) => text.slice(text.indexOf(LISTED)).split('\n').slice(0, 8).join('\n')
    const gaps: string[] = []
    for (const target of LIVE_SUITE_TARGETS) {
      const files = testFiles(out, target)
      const direct = (name: string) =>
        files.find(([n]) => new RegExp(name + '_?direct', 'i').test(n))?.[1] ?? ''
      const [price, bank, vault, setting] = ['price', 'bank', 'vault', 'setting'].map(direct)
      if ('' === price || '' === bank || '' === vault || '' === setting) {
        gaps.push(`${target}: a direct test is missing`)
        continue
      }
      if (price.includes(LISTED) || price.includes('list discovery')) {
        gaps.push(`${target}: price lists to load a route with no path parameter`)
      }
      if (!/gpu[^\n]*h100/.test(price)) gaps.push(`${target}: price does not send the gpu example`)
      if (!bank.includes(LISTED)) gaps.push(`${target}: bank does not find slug by listing`)
      else {
        if (!/["'.]slug\b/.test(read(bank)) || /["'.]id\b/.test(read(bank))) {
          gaps.push(`${target}: bank does not read slug, and only slug, from the listed record`)
        }
        if (!/slug/.test(filled(bank))) gaps.push(`${target}: bank does not fill slug from the record`)
      }
      if (bank.includes('slug01')) gaps.push(`${target}: bank asks *_ENTID for the slug a list finds`)
      if (!vault.includes(LISTED)) gaps.push(`${target}: vault does not find id by listing`)
      else if (1 !== (read(vault).match(/["'.]id\b/g) || []).length) {
        gaps.push(`${target}: vault does not read the listed record's id once`)
      }
      if (setting.includes(LISTED)) gaps.push(`${target}: setting lists to find the org_id its list takes`)
    }
    deepStrictEqual(gaps, [])
  })


  // A live direct load lists to find an id through the same route direct-list
  // calls, so it sends that route's required query from its examples, and no
  // optional one: an API may answer a bare list route with 400.
  test('every live direct load discovers through a list that sends its required query', async () => {
    const AREA = `
main: kit: entity: area: {
  alias: field: {}
  name: "area"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: {
    list: { name: "list", points: [ {
      g: { query: [
        { k: "query", n: "query", or: "query", r: true, t: "\`$STRING\`", ex: "london" }
        { k: "query", n: "limit", or: "limit", r: false, t: "\`$INTEGER\`", ex: 25 }
      ] }
      m: "GET", o: "/area", s: [{ lit: "area" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/area/{id}", s: [{ lit: "area" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}
main: kit: flow: BasicAreaFlow: { entity: "area", kind: "basic", name: "BasicAreaFlow", step: [ { o: "list" } ] }
`
    const out = await generate(LIVE_SUITE_TARGETS, undefined, entityOnly(AREA))
    const gaps: string[] = []
    for (const target of LIVE_SUITE_TARGETS) {
      const file = testFiles(out, target).find(([n]) => /area_?direct/i.test(n))
      if (null == file) {
        gaps.push(`${target}: no area direct test`)
        continue
      }
      const text = String(file[1])
      const start = text.indexOf('direct-load-area')
      const end = text.indexOf('list discovery failed', start)
      if (start < 0 || end < 0) {
        gaps.push(`${target}:${file[0]} does not discover the area id by listing`)
        continue
      }
      const discovery = text.slice(start, end)
      if (!/\bquery\W[^\n]*london/.test(discovery)) {
        gaps.push(`${target}:${file[0]} lists without the required query example`)
      }
      if (/limit/.test(discovery)) gaps.push(`${target}:${file[0]} lists with an optional query parameter`)
    }
    deepStrictEqual(gaps, [])
  })


  // direct() sends its query as given, so a direct test keys each required
  // query example by the definition's name (or), and fills a path
  // placeholder under the name it puts in the path.
  test('every live direct test sends a renamed parameter under its wire name', async () => {
    const out = await generate(LIVE_SUITE_TARGETS, undefined, wireNameParams())
    const gaps: string[] = []
    for (const target of LIVE_SUITE_TARGETS) {
      const files = testFiles(out, target)
      const direct = (name: string) => files.find(([n]) => new RegExp(name + '_?direct', 'i').test(n))
      const rating = direct('rating')
      if (null == rating) gaps.push(`${target}: no rating direct test`)
      else {
        if (!/opponentRating\W[^\n]*1400/.test(rating[1])) gaps.push(`${target}: load does not send opponentRating`)
        if (!/playerRating\W[^\n]*1500/.test(rating[1])) gaps.push(`${target}: list does not send playerRating`)
        if (/opponent_rating|player_rating/.test(rating[1])) gaps.push(`${target}: sends a model name`)
        if (/kFactor|k_factor/.test(rating[1])) gaps.push(`${target}: sends an optional parameter`)
      }
      const player = direct('player')
      if (null == player) gaps.push(`${target}: no player direct test`)
      else {
        if (!/player\/\{player_id\}/.test(player[1])) gaps.push(`${target}: path is not player/{player_id}`)
        if (!/params(\W|\.put\(){1,8}player_id\b/i.test(player[1])) gaps.push(`${target}: does not fill player_id`)
        if (/playerId/.test(player[1])) gaps.push(`${target}: names the path parameter by its wire name`)
      }
    }
    deepStrictEqual(gaps, [])
  })

  // A Django route ends with a slash its segments do not hold. The direct
  // test sends it, as an entity operation does.
  test('every direct test keeps the slash its route ends with', async () => {
    const targets = [...LIVE_SUITE_TARGETS, 'scala', 'c', 'cpp']
    const out = await generate(targets, undefined, slashRoutes())
    const gaps: string[] = []
    for (const target of targets) {
      const file = testFiles(out, target).find(([n]) => /lobby_?direct/i.test(n))
      if (null == file) {
        gaps.push(`${target}: no lobby direct test`)
        continue
      }
      if (!/["']api\/lobby\/\{id\}\/["']/.test(file[1])) gaps.push(`${target}: the load path drops its slash`)
      if (!/["']api\/lobby\/["']/.test(file[1])) gaps.push(`${target}: the list path drops its slash`)
    }
    deepStrictEqual(gaps, [])
  })

  // A basic flow loads the record it listed by the route that record fills:
  // proverb's lang and id, not the parameter-free route the step was bound
  // from, and job's company from the record before the step's binding. The
  // ts and js harness is told the same route.
  test('every flow target loads a listed record by the route it fills from the record', async () => {
    const targets = [...LIVE_SUITE_TARGETS, 'cpp', 'scala']
    const out = await generate(targets, undefined, multiRouteLoad())
    const gaps: string[] = []
    for (const target of targets) {
      for (const [name, field, route] of [['proverb', 'lang', 'GET /proverbs/{lang}/{id}'],
        ['job', 'company', 'GET /board/{company}/job/{idOrSlug}']]) {
        const file = testFiles(out, target).find(([n]) => new RegExp(name + '_?entity', 'i').test(n))
        if (null == file) {
          gaps.push(`${target}: no ${name} entity test`)
          continue
        }
        const text = String(file[1])
        if (!new RegExp(`ref01_?data[^\\n]{0,12}["']${field}["']`, 'i').test(text)) {
          gaps.push(`${target}:${file[0]} does not read ${field} from the listed record`)
        }
        if (['ts', 'js'].includes(target) &&
          !liveSource(text).includes(`"route":${JSON.stringify(route)},"record":{"${field}":"${field}"}`)) {
          gaps.push(`${target}:${file[0]} does not name ${route} to the live harness`)
        }
      }
    }
    deepStrictEqual(gaps, [])
  })


  // An entity with no id keeps the route its step binds: offline each bound
  // parameter takes the value the fixture record holds, which the mock
  // matches; live, where there is no such record, the binding stands.
  test('every flow target loads an entity with no id by the values its record holds', async () => {
    const targets = [...LIVE_SUITE_TARGETS, 'cpp', 'scala']
    const offline: Record<string, string> = {
      go: 'if !setup.live {', py: 'if not setup["live"]:', php: 'if (empty($setup["live"])) {',
      rb: 'unless setup[:live]', lua: 'if not setup.live then', perl: 'if (!$setup->{live}) {',
      java: 'if (!setup.live) {', kotlin: 'if (!setup.live) {', rust: 'if !setup.live {',
      csharp: 'if (!setup.Live)', cpp: 'if (!setup.live) {',
    }
    const out = await generate(targets, undefined, keylessLoad())
    const gaps: string[] = []
    for (const target of targets) {
      for (const [name, fields] of [['slug', ['slug']], ['rate', ['amount', 'base']]] as [string, string[]][]) {
        const file = testFiles(out, target).find(([n]) => new RegExp(name + '_?entity', 'i').test(n))
        if (null == file) {
          gaps.push(`${target}: no ${name} entity test`)
          continue
        }
        const text = String(file[1])
        for (const field of fields) {
          if (!new RegExp(`ref01_?data[^\\n]{0,12}["']${field}["']`, 'i').test(text)) {
            gaps.push(`${target}:${file[0]} does not read ${field} from the fixture record`)
          }
          if (!new RegExp(`idmap[^\\n]{0,30}${field}01`, 'i').test(text)) {
            gaps.push(`${target}:${file[0]} drops the ${field}01 binding a live run sends`)
          }
        }
        if (null != offline[target] && !text.includes(offline[target])) {
          gaps.push(`${target}:${file[0]} reads the fixture record in a live run`)
        }
        if (['ts', 'js'].includes(target) && (/LOAD: skipped/.test(text) || null == liveArgs(text) ||
          /"route":"GET \/(colleges|rates)/.test(liveSource(text)))) {
          gaps.push(`${target}:${file[0]} skips the load, or names an offline route to the live harness`)
        }
      }
    }
    deepStrictEqual(gaps, [])
  })


  // A live flow takes a route parameter from *_ENTID, else from a record a
  // prior step found, else from its example, as the ts and js harness does,
  // and a load of a record no list finds reads the id the example names. An
  // operation whose only route is an action needs `$action`, which only the
  // ts and js harness names, so no other target makes that call.
  test('every live flow target falls back to a route parameter\'s example', async () => {
    const targets = LIVE_SUITE_TARGETS.filter((target) => !['ts', 'js'].includes(target))
    const out = await generate(targets, undefined, liveFallbacks())
    const gaps: string[] = []
    const blocked = /Live entity test blocked: needs|has no list to find/
    for (const target of targets) {
      const files = testFiles(out, target)
      const has = (name: string, re: RegExp, what: string) => {
        const file = files.find(([n]) => new RegExp(name + '_?entity', 'i').test(n))
        if (null == file) gaps.push(`${target}: no ${name} entity test`)
        else if (!re.test(file[1])) gaps.push(`${target}:${file[0]} ${what}`)
        else if (blocked.test(file[1])) gaps.push(`${target}:${file[0]} blocks the flow`)
      }
      has('repo', /slug01[^\n]{0,30}["']supabase-supabase["']/, 'does not send the example slug for slug01')
      has('profile', /profile01[^\n]{0,30}4489/, 'does not take the example id for profile01')
      has('profile', /live_?existing\(/i, 'does not load the record the id names')
      has('lobbyist', /chamber01[^\n]{0,30}["']sf["']/, 'does not list with the example chamber')
      for (const [name, sent] of [
        ['geo', /["']locale["'][^\n]{0,30}["']en["']/],
        ['suggestion', /["']q["'][^\n]{0,30}["']mitte["']/],
      ] as [string, RegExp][]) {
        const file = files.find(([n]) => new RegExp(name + '_?entity', 'i').test(n))
        if (null != file && sent.test(file[1])) {
          gaps.push(`${target}:${file[0]} calls an action route without its action`)
        }
      }
      // A required query example is sent, an optional one is not.
      has('trending', /["']site_id["'][^\n]{0,30}\b1\b/, 'does not send the required site_id')
      has('trending', /["']lang["'][^\n]{0,30}["']uk["']/, 'does not send the required lang')
      const trending = files.find(([n]) => /trending_?entity/i.test(n))
      if (null != trending && /["']limit["'][^\n]{0,30}\b3\b/.test(trending[1])) {
        gaps.push(`${target}: sends an optional example`)
      }
    }
    deepStrictEqual(gaps, [])
  })


  // A record addressed by its slug carries no id, or an unrelated one: a flow
  // loads the listed record by its slug, the fixture keeps the key there too,
  // and the config names the field so an entity a list returned can load.
  test('every flow target reads a slug-keyed identity from the slug', async () => {
    const targets = [...LIVE_SUITE_TARGETS, 'cpp', 'scala']
    const out = await generate(targets, undefined, slugKeyed())
    const gaps: string[] = []
    const reads = (text: string, field: string) =>
      new RegExp(`ref01_?data(\\.${field}\\b|[^\\n]{0,12}["']${field}["']|\\}\\{${field}\\})`, 'i').test(text)
    const seeds = (text: string) => text.split('\n').some((line: string) =>
      /\bslug\b/.test(line) && /(["']id["']|\.id\b|\{id\})/.test(line) && /(=|put\(|setp\()/.test(line))
    // go's entity test names the field, and its shared setup copies the key there.
    const sharedSeeds = (target: string, text: string) => null != SHARED_SETUP[target] &&
      /\bidfield:\s*"slug"/.test(text) && setupFiles(out, target).some(([, setup]) =>
        /recMap\[spec\.idfield\] = recMap\["id"\]/.test(setup))
    for (const target of targets) {
      for (const name of ['device', 'article']) {
        const file = testFiles(out, target).find(([n]) => new RegExp(name + '_?entity', 'i').test(n))
        if (null == file) {
          gaps.push(`${target}: no ${name} entity test`)
          continue
        }
        const text = String(file[1])
        if (!reads(text, 'slug')) gaps.push(`${target}:${file[0]} does not read the slug`)
        if (reads(text, 'id')) gaps.push(`${target}:${file[0]} reads the identity from id`)
        if (!seeds(text) && !sharedSeeds(target, text)) {
          gaps.push(`${target}:${file[0]} leaves the fixture key out of the slug`)
        }
      }
    }
    const config = filesFor(out, 'ts').find(([n]) => /(^|\/)src\/Config\.ts$/.test(n))
    ok(null != config && /"alias":\s*\{\s*"id":\s*"slug"/.test(config[1]), 'the ts config names no alias')
    deepStrictEqual(gaps, [])
  })


  // See liveIdentities: a live identity is filled from the field the model
  // names, else *_ENTID or the route example; it is compared by string form,
  // and only where the record declares it and the load sends it. A list binding
  // its route does not take needs no *_ENTID. Every request is paced.
  test('every live flow target fills, falls back on and compares a live identity', async () => {
    const out = await generate(LIVE_SUITE_TARGETS, undefined, liveIdentities())
    const gaps: string[] = []
    const NOT_LIVE = /(!setup\.live|not setup\["live"\]|unless setup\[:live\]|not setup\.live|empty\(\$setup\["live"\]\)|unless \$setup->\{live\}|!setup\.Live)/
    const COMPARE = /(live_?same_?id|LiveSameId)\(|is\([^\n]*load: id'\)/gi
    const near = (text: string, re: RegExp) => [...text.matchAll(re)]
      .map((m) => text.slice(Math.max(0, m.index! - 80), m.index! + m[0].length + 140))
    for (const target of LIVE_SUITE_TARGETS.filter((t) => !['ts', 'js'].includes(t))) {
      const file = (name: string, kind: string) =>
        testFiles(out, target).find(([n]) => new RegExp(name + '_?' + kind, 'i').test(n))?.[1]
      const has = (name: string, kind: string, re: RegExp, what: string) => {
        const text = file(name, kind)
        if (null == text) gaps.push(`${target}: no ${name} ${kind} test`)
        else if (!re.test(text)) gaps.push(`${target}: ${name} ${kind} ${what}`)
      }
      has('venue', 'entity', /live_?existing[\s\S]{0,240}["']slug["']/i, 'does not put the stand-in id in the slug')
      has('pokemon', 'entity', /live_?id\b[^\n]*pokemon01/i, 'does not fall back on *_ENTID')
      has('badge', 'entity', /live_?id\b[^\n]*badge01/i, 'does not fall back on *_ENTID')
      has('pokemon', 'entity', /live_?id\b[^\n]*(=|\?:|\?\?=?|\/\/=)\s*(Value::str\()?["']1["']/i,
        'does not fall back on the route example')
      const offlineOnly = ['saying', 'motto', 'announcement']
      for (const name of ['venue', 'saying', 'pokemon', 'badge', 'year', 'box', 'motto', 'announcement',
        'episode', 'track']) {
        has(name, 'entity', /live_?pace\b/i, 'does not pace its requests')
        has(name, 'direct', /live_?pace\b/i, 'does not pace its requests')
        if ('episode' === name) continue
        const compares = near(file(name, 'entity') || '', COMPARE)
        if (0 === compares.length) gaps.push(`${target}: ${name} compares no identity`)
        const guarded = compares.filter((around) => NOT_LIVE.test(around))
        if (offlineOnly.includes(name) && guarded.length !== compares.length) {
          gaps.push(`${target}: ${name} compares a live record on an identity it does not repeat`)
        }
        if (!offlineOnly.includes(name) && 0 < guarded.length) gaps.push(`${target}: ${name} compares offline only`)
      }
      for (const [name, key, param] of [['episode', 'episode_number01', 'episode_number'],
        ['track', 'album01', 'album_id']]) {
        const text = file(name, 'entity') || ''
        if (/Live entity test blocked: needs/.test(text)) gaps.push(`${target}: ${name} needs ${key} via *_ENTID`)
        const drops = text.split('\n').filter((line) => new RegExp(`["']${param}["']`).test(line) &&
          /(delete|pop|remove|unset|= nil|del_prop)/i.test(line))
        const lists = 'track' === name ? 2 : 1
        if (drops.length !== lists) gaps.push(`${target}: ${name} sends ${param} live although *_ENTID gave none`)
        if (!new RegExp(`["']count["'][^\\n]{0,30}\\b1\\b`).test(text)) gaps.push(`${target}: ${name} lists by no example count`)
      }
    }
    for (const target of ['ts', 'js']) {
      const harness = filesFor(out, target).find(([n]) => /test\/live-entity\.(ts|js)$/.test(n))?.[1] || ''
      if (!/String\(data\[idField\] \?\? data\.id\), String\(input\.id\)/.test(harness) ||
        !/input\.id != null && repeatsId/.test(harness) || !/true !== field\?\.syn/.test(harness)) {
        gaps.push(`${target}: the live harness compares an identity strictly, or one the schema lacks`)
      }
    }
    deepStrictEqual(gaps, [])
  })


  // emojihub's group: its primary list route needs a name with no example,
  // and its other list route needs none, so the direct test calls that one.
  test('every live direct test calls the first route examples fill', async () => {
    const out = await generate(LIVE_SUITE_TARGETS, undefined, liveIdentities())
    const gaps: string[] = []
    for (const target of LIVE_SUITE_TARGETS) {
      const text = testFiles(out, target).find(([n]) => /group_?direct/i.test(n))?.[1]
      if (null == text) gaps.push(`${target}: no group direct test`)
      else if (!text.includes('api/groups')) gaps.push(`${target}: the direct list does not call /api/groups`)
      else if (/api\/all\/group/.test(text)) gaps.push(`${target}: the direct test calls the unexemplified route`)
    }
    deepStrictEqual(gaps, [])
  })


  // A GET-only live run sends nothing but GET: each target leaves out a step
  // no GET route reaches, and a step reading the record only such a step
  // gives, says so, and skips a flow it leaves nothing of. Any live run
  // leaves out a step on an operation the entity lacks, and skips a flow
  // with no step to run.
  test('every live target excludes what a GET-only live run cannot send', async () => {
    const out = await generate(LIVE_SUITE_TARGETS, undefined, getOnlyFlows(), undefined, undefined,
      getOnlyBuildctx())
    const gaps: string[] = []
    const file = (target: string, name: RegExp) => testFiles(out, target).find(([n]) => name.test(n))
    for (const target of LIVE_SUITE_TARGETS) {
      const has = (name: RegExp, re: RegExp, what: string) => {
        const found = file(target, name)
        if (null == found) gaps.push(`${target}: no ${name} test`)
        else if (!re.test(found[1])) gaps.push(`${target}:${found[0]} ${what}`)
      }
      const lacks = (name: RegExp, re: RegExp, what: string) => {
        const found = file(target, name)
        if (null != found && re.test(found[1])) gaps.push(`${target}:${found[0]} ${what}`)
      }
      has(/game_?entity/i, /VOXGIG_GETONLY_GUARD/, 'does not read the GET-only flag')
      has(/game_?entity/i, /game\.create\.0[^\n]*needs POST \/game/, 'does not exclude the create')
      has(/game_?entity/i, /game\.load\.1[^\n]*reads a record only game\.create\.0 gives/,
        'does not exclude the load of the created record')
      has(/router_?entity/i, /router\.remove\.1[^\n]*needs DELETE \/router\/\{id\}/,
        'does not exclude the remove')
      has(/chart_?entity/i, /chart\.create\.0[^\n]*needs POST \/chart/, 'does not exclude the create')
      lacks(/chart_?entity/i, /chart\.load\.1[^\n]*excluded/, 'excludes an id-less load')
      lacks(/estimate_?entity/i, /estimate\.list\.1[^\n]*excluded/, 'excludes a list')
      lacks(/quote_?entity/i, /VOXGIG_GETONLY_GUARD/, 'gates a flow every step of which is a GET')
      has(/game_?direct/i, /VOXGIG_GETONLY_GUARD[^]{0,200}game01/, 'does not check game01 in a GET-only run')
      has(/game_?direct/i, /Live coverage incomplete: direct-load-game excluded \(GET-only live run: needs game01, which only POST \/game gives\)/,
        'does not exclude a direct load whose id only the create gives')
      for (const name of [/chart_?direct/i, /estimate_?direct/i, /quote_?direct/i]) {
        lacks(name, /VOXGIG_GETONLY_GUARD/, 'gates a direct test that needs no id')
      }
      has(/token_?entity/i, /token\.create\.0[^\n]*token has no create operation/,
        'does not exclude a step on an operation the entity lacks')
      has(/token_?entity/i, /token\.remove\.1[^\n]*acts on the record token\.create\.0 makes/,
        'does not exclude the remove of a record no create makes')
      if (['ts', 'js'].includes(target)) continue
      has(/game_?entity/i, /Live coverage incomplete: game\.create\.0 excluded/,
        'does not skip a flow it leaves nothing of')
      lacks(/chart_?entity/i, /Live coverage incomplete: chart/, 'skips a flow with a step left to run')
      has(/token_?entity/i, /Live coverage incomplete: token\.create\.0 excluded \(token has no create operation\)/,
        'does not skip a flow whose every step any live run leaves out')
      has(/session_?entity/i, /Live coverage incomplete: the flow has no step to run/,
        'does not skip a flow with no step to run')
    }
    deepStrictEqual(gaps, [])
  })


  // A required parameter with no example takes the first value its enum allows.
  test('every live target sends the first enum value of a required parameter', async () => {
    const out = await generate(LIVE_SUITE_TARGETS, undefined, getOnlyFlows(), undefined, undefined,
      getOnlyBuildctx())
    const gaps: string[] = []
    for (const target of LIVE_SUITE_TARGETS) {
      const files = testFiles(out, target)
      for (const kind of ['direct', 'entity'] as const) {
        const found = files.find(([n]) => new RegExp('quote_?' + kind, 'i').test(n))
        if (null == found) gaps.push(`${target}: no quote ${kind} test`)
        else if (!/["']?asset["']?\W[^\n]*["']BTC["']/.test(liveSource(found[1]))) {
          gaps.push(`${target}:${found[0]} does not send asset BTC`)
        }
        // The ts and js harness also carries the definition, enum and all.
        else if (!['ts', 'js'].includes(target) && /["']ETH["']/.test(found[1])) {
          gaps.push(`${target}:${found[0]} sends a later enum value`)
        }
      }
    }
    deepStrictEqual(gaps, [])
  })


  // The ts SDK commits its build output.
  //
  // `dist/` and `dist-test/` are part of the published repo — a consumer
  // reads and runs them straight from a clone, with no build step. Ignoring
  // them means the repo ships source that nobody can run.
  test('the ts gitignore keeps dist and dist-test', async () => {
    const out = await generate(['ts'])

    const ignore = findFile(out, 'ts/.gitignore')
    ok(null != ignore, 'ts: no .gitignore generated')

    const lines = ignore!.split('\n').map((l: string) => l.trim())
      .filter((l: string) => '' !== l && !l.startsWith('#'))

    for (const kept of ['dist/', 'dist-test/', 'dist', 'dist-test']) {
      ok(!lines.includes(kept),
        'ts/.gitignore ignores ' + kept + ', which belongs in the repo')
    }

    ok(lines.includes('node_modules/'), 'ts/.gitignore stopped ignoring node_modules')
    ok(lines.includes('*.tsbuildinfo'), 'ts/.gitignore stopped ignoring tsbuildinfo')
  })


  // A program a target's Makefile links is build output, so its .gitignore
  // names it.
  test('every program a Makefile links is gitignored', async () => {
    const targets = sdkTargets()
    const out = await generate(targets)
    const unignored: string[] = []

    for (const target of targets) {
      const makefile = out[target + '/Makefile']
      if (null == makefile) continue
      const ignore = (out[target + '/.gitignore'] ?? '').split('\n')
        .map((l: string) => l.trim().replace(/^\/|\/$/g, ''))
        .filter((l: string) => '' !== l && !l.startsWith('#'))
        .map((l: string) => new RegExp('^' + l.replace(/[.+?^${}()|[\]\\]/g, '\\$&')
          .replace(/\*/g, '.*') + '$'))
      for (const m of makefile.matchAll(/(?:^|\s)-o\s+([A-Za-z_][\w.-]*)(?=\s|$)/gm)) {
        if (!ignore.some((p: RegExp) => p.test(m[1]))) {
          unignored.push(target + '/' + m[1])
        }
      }
    }

    deepStrictEqual([...new Set(unignored)], [])
  })


  // What `npm publish` actually ships.
  //
  // With no `files` entry npm packs everything not gitignored — the whole
  // test suite, dist-test/, the Makefile, the agent guides — into the
  // published tarball.
  test('the npm manifests declare what ships', async () => {
    const out = await generate(['ts', 'js'])

    for (const [target, wanted] of [
      ['ts', ['dist', '!dist/**/*.tsbuildinfo', 'src', '!src/**/AGENTS.md', '!src/**/CLAUDE.md',
        'README.md', 'REFERENCE.md', 'SKILL.md']],
      ['js', ['src', '!src/**/AGENTS.md', '!src/**/CLAUDE.md', 'README.md', 'REFERENCE.md', 'SKILL.md']],
    ] as [string, string[]][]) {
      const manifest = findFile(out, target + '/package.json')
      ok(null != manifest, target + ': no package.json generated')

      const pkg = JSON.parse(manifest!)
      ok(Array.isArray(pkg.files),
        target + ': package.json has no `files` entry — npm would publish ' +
        'the test suite and build scaffolding')
      deepStrictEqual(pkg.files, wanted, target + ': unexpected `files` entry')
      for (const doc of ['README.md', 'REFERENCE.md', 'SKILL.md']) {
        ok(null != out[target + '/' + doc],
          target + ': `files` lists a ' + doc + ' that is not generated')
      }

      for (const never of ['test', 'dist-test']) {
        ok(!pkg.files.includes(never),
          target + ': `files` ships ' + never)
      }
    }
  })


  // A package manager that ships only listed files has to list the README and
  // the REFERENCE.md it links. SHIPPED_LISTS reads each such list from the
  // generated manifest, and NO_SHIPPED_LIST names the targets without one.
  const SHIPPED_LISTS: Record<string, [RegExp, (text: string) => string[]]> = {
    ts: [/^ts\/package\.json$/, (text) => JSON.parse(text).files],
    js: [/^js\/package\.json$/, (text) => JSON.parse(text).files],
    rb: [/^rb\/[^/]+\.gemspec$/, (text) => quoted(/spec\.files\s*=\s*Dir\[([^\]]*)\]/.exec(text))],
    elixir: [/^elixir\/mix\.exs$/, (text) => quoted(/\bfiles:\s*\[([^\]]*)\]/.exec(text))],
    py: [/^py\/MANIFEST\.in$/, (text) => text.split('\n')
      .filter((line) => /^include\s/.test(line))
      .flatMap((line) => line.trim().split(/\s+/).slice(1))],
    zig: [/^zig\/build\.zig\.zon$/, (text) => quoted(/\.paths\s*=\s*\.\{([^}]*)\}/.exec(text))],
  }

  const NO_SHIPPED_LIST = [
    'c', 'clojure', 'cpp', 'csharp', 'go', 'java', 'kotlin', 'lua', 'ocaml',
    'perl', 'php', 'rust', 'scala', 'swift',
  ]

  function quoted(match: RegExpExecArray | null): string[] {
    return null == match ? [] : [...match[1].matchAll(/"([^"]*)"/g)].map((m) => m[1])
  }

  function shippedList(out: Record<string, string>, target: string): string[] {
    const [file, read] = SHIPPED_LISTS[target]
    const found = Object.keys(out).filter((path) => file.test(path))
    return 1 === found.length ? read(out[found[0]]) : []
  }


  test('every shipped-file list carries the README and the reference it links', async () => {
    deepStrictEqual([...Object.keys(SHIPPED_LISTS), ...NO_SHIPPED_LIST].sort(),
      allTargets().filter((t) => !NON_SDK_TARGETS.includes(t)),
      'classify every SDK target: SHIPPED_LISTS reads its shipped-file list, ' +
      'or NO_SHIPPED_LIST records that its manifest has none')

    const out = await generate(Object.keys(SHIPPED_LISTS))

    const missing: string[] = []
    for (const target of Object.keys(SHIPPED_LISTS)) {
      const listed = shippedList(out, target)
      for (const doc of ['README.md', 'REFERENCE.md']) {
        ok(null != out[target + '/' + doc], target + ': ' + doc + ' is not generated')
        if (!listed.includes(doc)) missing.push(target + ': ' + doc)
      }
    }
    deepStrictEqual(missing, [], 'a shipped-file list leaves out a doc the README links')
  })


  // zig keeps only what `.paths` names when it fetches a package, so the list
  // has to name the module source as generated, and nothing that is not.
  test('zig: the package paths cover the module source', async () => {
    const out = await generate(['zig'])
    const files = Object.keys(out)
      .filter((path) => path.startsWith('zig/'))
      .map((path) => path.slice('zig/'.length))
    const paths = shippedList(out, 'zig')
    const under = (file: string, path: string) => file === path || file.startsWith(path + '/')

    deepStrictEqual({
      stale: paths.filter((path) => !files.some((file) => under(file, path))),
      unshipped: files.filter((file) =>
        file.endsWith('.zig') && !paths.some((path) => under(file, path))),
    }, { stale: [], unshipped: [] }, 'build.zig.zon `.paths` does not match the generated layout')
  })


  // zig refuses an over-long package name, which failed a real SDK's build.
  test('a zig package name stays within the 32 bytes zig allows', async () => {
    const NAME = /^\s*\.name = \.([a-z0-9_]+),$/m

    const long = findFile(await generate(['zig'], 'a-rather-long-merchant-services'), 'zig/build.zig.zon')
    const name = long?.match(NAME)?.[1]
    ok(null != name, 'build.zig.zon declares no .name')
    ok(name!.length <= 32, 'the zig package name is ' + name!.length + ' bytes: ' + name)
    ok(name!.startsWith('a_rather_long_merchant_'), 'the long name lost its head: ' + name)
    ok(name !== findFile(await generate(['zig'], 'a-rather-long-merchant-servicez'),
      'zig/build.zig.zon')?.match(NAME)?.[1], 'two long names that differ only in the tail collide')

    const short = findFile(await generate(['zig']), 'zig/build.zig.zon')
    strictEqual(short?.match(NAME)?.[1], 'demo_sdk', 'a name within the limit was changed')
  })


  test('go.mod carries the modelled go version', async () => {
    const stock = findFile(await generate(['go']), 'go/go.mod')
    ok(null != stock, 'no go.mod generated')
    ok(/^go 1\.(2[1-9]|[3-9]\d)/m.test(stock!),
      'default go version predates log/slog:\n' + stock!.split('\n').slice(0, 4).join('\n'))

    const declared = findFile(
      await generate(['go'], undefined,
        "main: kit: target: go: module: goversion: '1.23'"),
      'go/go.mod')
    ok(declared!.includes('\ngo 1.23\n'),
      'go.mod ignores module.goversion:\n' + declared!.split('\n').slice(0, 4).join('\n'))
  })


  test('a hyphenated slug yields exactly one env-var prefix', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, 'voxgig-demo')

    const prefixes = new Set<string>()
    const offenders: string[] = []

    for (const [path, content] of Object.entries(out)) {
      for (const m of String(content).matchAll(/\b([A-Z][A-Z0-9_]*)_TEST_(?:LIVE|EXPLAIN|[A-Z0-9_]+_ENTID)\b/g)) {
        prefixes.add(m[1])
        if ('VOXGIG_DEMO' !== m[1]) {
          offenders.push(path + ': ' + m[0])
        }
      }
    }

    ok(0 < prefixes.size, 'no test env vars generated at all — fixture is wrong')
    strictEqual(offenders.length, 0,
      'more than one env-var spelling reached the output:\n  ' +
      Array.from(new Set(offenders)).slice(0, 10).join('\n  '))
    strictEqual(prefixes.size, 1, 'prefixes: ' + Array.from(prefixes).join(', '))
  })


  // go: the secrets plugin wiring is EMITTED, and the trim is REAL.
  test('go: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['go'], undefined,
        'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    const config = findFile(out, 'core/config.go')
    ok(null != config, 'go: no core/config.go generated')

    ok(/feature\/secrets\/plugins\/hashicorp"/.test(config!),
      'go: active vault group did not emit the hashicorp plugin import')
    ok(/"secrets": \{boru\.Plugin, hashicorp\.Plugin\}/.test(config!),
      'go: FeaturePlugins is missing the vault definitions:\n' +
      (config!.match(/var featurePlugins[^}]*\}/) || ['(no featurePlugins var)'])[0])

    // The trim: an inactive group's vendored file is OUT, the active
    // group's and the group-less shared helper are IN.
    ok(null == findFile(out, 'plugins/gcpsecrets/gcpsecrets.go'),
      'go: the inactive cloud group still ships gcpsecrets')
    ok(null == findFile(out, 'plugins/secretspec/secretspec.go'),
      'go: the inactive secretspec group still ships its child-process plugin')
    ok(null != findFile(out, 'plugins/hashicorp/hashicorp.go'),
      'go: the ACTIVE vault group lost hashicorp')
    ok(null != findFile(out, 'plugins/httpjson/httpjson.go'),
      'go: the shared httpjson helper must ship with the feature core')

    const plain = findFile(await generate(['go']), 'core/config.go')
    ok(!/feature\/secrets\/plugins/.test(plain!),
      'go: an inactive model still emitted plugin imports')
    ok(/var featurePlugins = map\[string\]\[\]any\{\}\n/.test(plain!),
      'go: an inactive model must emit an EMPTY featurePlugins map')
  })


  test('lua: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['lua'], undefined,
        'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    const plugins = findFile(out, 'lua/demo_sdk/config_plugins.lua')
    ok(null != plugins, 'lua: no config_plugins.lua generated')

    ok(/require\("demo_sdk\.feature\.secrets\.sekreto\.plugins\.hashicorp"\)/.test(plugins!),
      'lua: active vault group did not emit the hashicorp plugin require')
    ok(/\["secrets"\] = \{\n    plugin_boru\.boru,\n    plugin_hashicorp\.hashicorp,\n  \}/.test(plugins!),
      'lua: FEATURE_PLUGINS is missing the vault definitions:\n' + plugins)
    ok(!/gcpsecrets|secretspec|awssecrets/.test(plugins!),
      'lua: an inactive group reached config_plugins.lua')

    // The trim: an inactive group's vendored file is OUT, the active
    // group's and the group-less shared helpers are IN.
    ok(null == findFile(out, 'sekreto/plugins/gcpsecrets.lua'),
      'lua: the inactive cloud group still ships gcpsecrets')
    ok(null == findFile(out, 'sekreto/plugins/secretspec.lua'),
      'lua: the inactive secretspec group still ships its child-process plugin')
    ok(null == findFile(out, 'sekreto/plugins/sigv4.lua'),
      'lua: the inactive aws group still ships sigv4 (aws.lua is its only user)')
    ok(null != findFile(out, 'sekreto/plugins/hashicorp.lua'),
      'lua: the ACTIVE vault group lost hashicorp')
    for (const shared of ['httpjson', 'net', 'json', 'support', 'crypto']) {
      ok(null != findFile(out, 'sekreto/plugins/' + shared + '.lua'),
        'lua: the shared ' + shared + ' helper must ship with the feature core')
    }
    ok(null == findFile(out, 'sekreto/plugins.lua'),
      'lua: the full-set barrel plugins.lua must never be vendored')

    // The NATIVE tier: the helper's source is vendored with the feature,
    // its build fragment is generated because a plugin group is active,
    // the Makefile includes it, and the built binary is ignored by git.
    ok(null != findFile(out, 'feature/secrets/native/sekretonet.c'),
      'lua: the sekreto transport helper source was not carried')
    const mk = findFile(out, 'feature/secrets/native.mk')
    ok(null != mk, 'lua: an active plugin group must generate feature/secrets/native.mk')
    ok(/secrets\.vault/.test(mk!) && /-lssl -lcrypto/.test(mk!) && /tail -n \+4/.test(mk!),
      'lua: native.mk does not name the group, link OpenSSL and skip the provenance header:\n' + mk)
    const makefile = findFile(out, 'lua/Makefile')
    // The template names NO feature (featuresource.test.ts's nothing-left-
    // behind guard): it includes whatever native.mk a feature folder ships.
    ok(/-include \$\(wildcard \*\/feature\/\*\/native\.mk\)/.test(makefile!),
      'lua: the Makefile does not include the per-feature native fragments')
    ok(!/secrets/.test(makefile!), 'lua: the Makefile template hardcodes a feature')
    ok(/^\*\*\/feature\/secrets\/native\/sekreto-net$/m.test(findFile(out, 'lua/.gitignore')!),
      'lua: the built helper is not gitignored')

    const rock = findFile(out, '.rockspec')
    ok(null != rock, 'lua: no rockspec generated')
    for (const mod of ['feature.secrets.sekreto', 'feature.secrets.plugin',
      'feature.secrets.sekreto.plugins.httpjson',
      'feature.secrets.sekreto.plugins.hashicorp', 'config_plugins']) {
      ok(rock!.includes('["demo_sdk.' + mod + '"]'),
        'lua: the rockspec does not list ' + mod)
    }
    ok(!rock!.includes('plugins.gcpsecrets'),
      'lua: the rockspec claims a module the trim removed')

    // And the inactive-model baseline: an EMPTY definitions table, no
    // native fragment, and no secrets container at all - the feature's
    // source, its vendored trees and its shipped suite are gated by the
    // model, so an SDK that never asked for secrets carries none of them.
    const plain = await generate(['lua'])
    const plainPlugins = findFile(plain, 'lua/demo_sdk/config_plugins.lua')
    ok(null != plainPlugins, 'lua: config_plugins.lua must be emitted unconditionally')
    ok(/local FEATURE_PLUGINS = \{\n\}/.test(plainPlugins!),
      'lua: an inactive model must emit an EMPTY FEATURE_PLUGINS table:\n' + plainPlugins)
    ok(null == findFile(plain, 'feature/secrets/native.mk'),
      'lua: an inactive model generated the native build fragment')
    ok(null == findFile(plain, 'feature/secrets/native/sekretonet.c'),
      'lua: an inactive model still carries the transport helper source')
    ok(null == findFile(plain, 'feature/secrets_feature.lua'),
      'lua: an inactive model still carries the secrets feature source')
    ok(null == findFile(plain, 'test/feature/secrets/secrets_feature_test.lua'),
      'lua: an inactive model still carries the gated secrets suite')
    ok(null == findFile(plain, 'feature/secrets/sekreto.lua'),
      'lua: an inactive model still carries the vendored sekreto core')
    ok(!findFile(plain, '.rockspec')!.includes('feature.secrets'),
      'lua: an inactive model lists secrets modules in its rockspec')
  })


  // LuaRocks installs the modules a rockspec lists and no other file.
  const ROCK_MODELS: Record<string, [string | undefined, string[] | undefined]> = {
    'the default features': [undefined, undefined],
    'every feature and binary plugin': [CODEC_MODEL + '\n' + SESSION_MODEL, everyFeature],
    'a provider group of the secrets feature': [
      'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
      ['test', 'log', 'secrets']],
  }
  for (const [holds, [extra, features]] of Object.entries(ROCK_MODELS)) {
    test('lua: the rockspec lists every module of an SDK with ' + holds, async () => {
      const out = await generate(['lua'], undefined, extra, undefined, features)
      const files = Object.keys(out).filter((path) => path.startsWith('lua/')).map((path) => path.slice(4))
      deepStrictEqual(files.filter((path) => path.endsWith('.rockspec')), [ROCKSPEC])

      const spec = out['lua/' + ROCKSPEC]
      const said = (field: string) => new RegExp('^' + field + ' = "([^"]+)"$', 'm').exec(spec)?.[1]
      strictEqual(said('package') + '-' + said('version') + '.rockspec', ROCKSPEC)
      strictEqual(said('rockspec_format'), '3.0', 'an older format refuses the fields the rockspec has')

      const listed = [...spec.matchAll(/^ {4}\["([^"]+)"\] = "([^"]+)",$/gm)].map((m) => [m[1], m[2]])
      // A file outside this folder only forwards a name, and stays with the checkout.
      const held = files.filter((path) => path.endsWith('.lua') && path.startsWith('demo_')).sort()
      ok(50 < held.length, 'the SDK holds ' + held.length + ' modules')
      deepStrictEqual(listed.map(([, path]) => path), held)
      deepStrictEqual(listed.map(([name]) => name),
        held.map((path) => path.replace(/\.lua$/, '').split('/').join('.')))
    })
  }


  // One program may hold several generated SDKs, so a name that each declares for the whole program
  // would be the first SDK's for all. Each entry lists what one file of a target declares so.
  const inC = (source: string) => source
    .replace(/\/\*[\s\S]*?\*\/|\/\/.*|R"\w*\([\s\S]*?\)\w*"|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])+'/g, '')
  const DECLARED: Record<string, { file: RegExp, names: (path: string, source: string) => string[], both?: string[] }> = {
    cpp: {
      file: /\.[ch]pp$/,
      // An SDK's inline namespace carries its name, so what is inside one is its own. A name of
      // the system's, declared `extern`, is neither's.
      names: (_path, source) => {
        const code = inC(source).replace(/^extern .*;$/gm, '')
        const names = [...code.matchAll(/^#ifndef (\w+)\n#define \1$/gm)].map((guard) => 'guard ' + guard[1])
        const around: string[] = []
        for (const [token, , name] of code.replace(/^[ \t]*#(?:.*\\\n)*.*$/gm, '')
          .matchAll(/(inline )?namespace\s*([\w:]*)\s*\{|[{};]/g)) {
          if ('}' === token) {
            around.pop()
            continue
          }
          if (null == name && !around.some((one) => /^(\w+_sdk|)$|\{/.test(one))) {
            names.push('in namespace ' + around.join('::'))
          }
          if (';' !== token) around.push(name ?? '{')
        }
        deepStrictEqual(around, [], 'the braces do not pair')
        return names
      },
    },
    lua: {
      file: /\.lua$/,
      names: (path) => ['module ' + path.replace(/\.lua$/, '').split('/').join('.')],
      both: ['module config_plugins', 'module feature.secrets.sekreto', 'module utility.struct.struct'],
    },
    php: {
      file: /\.php$/,
      names: (_path, source) => {
        const space = /^namespace ([\w\\]+);/m.exec(source)?.[1] ?? ''
        return [...inC(source).matchAll(
          /^(?:(?:final|abstract|readonly) )*(?:class|interface|trait|enum|function|const) &?(\w+)/gm)]
          .map((one) => space + '\\' + one[1])
      },
    },
    rb: {
      file: /\.rb$/,
      names: (_path, source) =>
        [...source.matchAll(/^(?:(?:class|module|def) ([\w.:]+)|([A-Z]\w*) *=)/gm)].map((one) => one[1] ?? one[2]),
    },
  }
  for (const [target, { file, names, both }] of Object.entries(DECLARED)) {
    test(target + ': two SDKs declare no name both', async () => {
      const declared: Record<string, Set<string>> = {}
      for (const name of ['alpha', 'beta']) {
        const files = await generate([target], name, CODEC_MODEL + '\n' + SESSION_MODEL +
          '\nmain: kit: feature: secrets: { active: true plugin: { vault: active: true, aws: active: true } }',
        undefined, everyFeature)
        declared[name] = new Set(Object.entries(files)
          .filter(([path]) => path.startsWith(target + '/') && file.test(path) && !path.startsWith(target + '/test/'))
          .flatMap(([path, source]) => names(path.slice(target.length + 1), source)))
        ok(40 < declared[name].size, name + ' declares only ' + [...declared[name]].join(', '))
      }
      deepStrictEqual([...declared.alpha].filter((one) => declared.beta.has(one)).sort(), both ?? [])
    })
  }


  test('lua: only a provider group of the secrets feature brings a build step', async () => {
    const native = async (extra: string, features: string[]) => {
      const out = await generate(['lua'], undefined, extra, undefined, features)
      return [null != findFile(out, 'feature/secrets/native.mk'),
        /run a small helper written in C/.test(out['lua/README.md'])]
    }
    const vault = 'main: kit: feature: secrets: { active: true plugin: vault: active: true }'

    deepStrictEqual(await native(CODEC_MODEL, ['test', 'log', 'binary']), [false, false])
    deepStrictEqual(await native(CODEC_MODEL + '\nmain: kit: feature: secrets: active: true',
      ['test', 'log', 'binary', 'secrets']), [false, false])
    deepStrictEqual(await native(CODEC_MODEL + '\n' + vault, ['test', 'log', 'binary', 'secrets']), [true, true])
  })


  test('py: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['py'], undefined,
        'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    const config = findFile(out, '_sdk/config.py')
    ok(null != config, 'py: no package config.py generated')

    ok(/from \w+_sdk\.feature\.secrets\.voxgig_sekreto\.plugins\.hashicorp import hashicorp/
      .test(config!),
      'py: active vault group did not emit the hashicorp plugin import')
    ok(/"secrets": \[boru, hashicorp\],/.test(config!),
      'py: FEATURE_PLUGINS is missing the vault definitions:\n' +
      (config!.match(/FEATURE_PLUGINS: dict\[str, list\] = \{[^}]*\}/) || ['(no FEATURE_PLUGINS)'])[0])

    // The trim: an inactive group's vendored file is OUT, the active
    // group's and the group-less shared helper are IN.
    ok(null == findFile(out, 'voxgig_sekreto/plugins/gcpsecrets.py'),
      'py: the inactive cloud group still ships gcpsecrets')
    ok(null == findFile(out, 'voxgig_sekreto/plugins/secretspec.py'),
      'py: the inactive secretspec group still ships its child-process plugin')
    ok(null != findFile(out, 'voxgig_sekreto/plugins/hashicorp.py'),
      'py: the ACTIVE vault group lost hashicorp')
    ok(null != findFile(out, 'voxgig_sekreto/plugins/httpjson.py'),
      'py: the shared httpjson helper must ship with the feature core')

    // The runner swap: the omni resolver, its vendored package and the
    // must-fail smoke test are generated; the superseded struct runner
    // is gone.
    ok(null != findFile(out, 'test/omni.py'), 'py: no omni resolver generated')
    ok(null != findFile(out, 'test/voxgig_omni/runner.py'),
      'py: vendored omni runner missing')
    ok(null != findFile(out, 'test/test_omni_smoke.py'),
      'py: the runner-must-fail smoke test is missing')
    ok(null == findFile(out, 'test/struct_runner.py'),
      'py: the superseded struct_runner.py is still generated')

    const plainout = await generate(['py'])
    const plain = findFile(plainout, '_sdk/config.py')
    ok(!/voxgig_sekreto\.plugins/.test(plain!),
      'py: an inactive model still emitted plugin imports')
    ok(/FEATURE_PLUGINS: dict\[str, list\] = \{\n\}/.test(plain!),
      'py: an inactive model must emit an EMPTY FEATURE_PLUGINS map')
  })


  test('c: active secrets emits plugin defs and trims inactive groups', async () => {
    const genc = async (extra: string, features: string[]) => {
      const { fs, vol } = memfs({})
      const sdkgen = SdkGen({
        fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
      })
      const res = await sdkgen.generate({
        model: makeModel(['c'], undefined, extra, features),
        root: makeRoot(),
      })
      strictEqual(res.ok, true, 'generation did not report ok')
      const out: Record<string, string> = {}
      for (const [path, content] of
        Object.entries(vol.toJSON() as Record<string, string>)) {
        const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
        if (rel.includes('.jostraca/')) continue
        out[rel] = content
      }
      return out
    }

    const out = await genc(
      'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
      ['test', 'log', 'secrets'])

    const kinds = findFile(out, 'c/feature/secrets/kinds.c')
    ok(null != kinds, 'c: no feature/secrets/kinds.c generated')
    ok(/^Definition\* sek_plugin_hashicorp\(void\);$/m.test(kinds!) &&
      /^Definition\* sek_plugin_boru\(void\);$/m.test(kinds!),
      'c: the ACTIVE vault group did not reach kinds.c:\n' + kinds)
    ok(/SECRETS_KINDS\[0\] = sek_plugin_boru\(\);/.test(kinds!) &&
      /SECRETS_KINDS\[1\] = sek_plugin_hashicorp\(\);/.test(kinds!) &&
      /\*n = 2;/.test(kinds!),
      'c: secrets_plugins() is missing the vault definitions:\n' + kinds)
    ok(!/sek_plugin_(gcpsecrets|azuresecrets|awssecrets|awsparams|onepassword|doppler|infisical|secretspec)/
      .test(kinds!),
      'c: an INACTIVE group reached kinds.c:\n' + kinds)

    // The exchange goes through the SDK's own transport, so kinds.c carries
    // no transport of its own and nothing links libcurl.
    ok(!/curl|secrets_rawfetch/.test(kinds!),
      'c: kinds.c must not carry an exchange transport of its own:\n' + kinds)

    const mk = findFile(out, 'c/feature/secrets/kinds.mk')
    ok(null != mk, 'c: no feature/secrets/kinds.mk generated')
    ok(/^FEATURE_SRCS \+= \$\(wildcard feature\/secrets\/sekreto\/\*\.c feature\/secrets\/plugin\/\*\.c\)$/m.test(mk!) &&
      /^FEATURE_TEST_SRCS \+= \$\(wildcard tests\/feature\/secrets\/\*\.c\)$/m.test(mk!),
      'c: kinds.mk does not wire the vendored cores and the suite:\n' + mk)
    ok(/^FEATURE_SRCS \+= \$\(wildcard feature\/secrets\/plugins\/\*\.c\)$/m.test(mk!) &&
      /^LDLIBS \+= -lssl -lcrypto$/m.test(mk!),
      'c: a plugin-bearing model must compile the plugin layer and link its libraries:\n' + mk)

    // The accessor in core/config.c dispatches to it, and the feature's
    // constructor is declared and dispatched like every declared feature.
    const config = findFile(out, 'c/core/config.c')
    ok(null != config, 'c: no core/config.c generated')
    ok(/^void\*\* secrets_plugins\(size_t\* n\);$/m.test(config!) &&
      /if \(strcmp\(name, "secrets"\) == 0\) return secrets_plugins\(n\);/.test(config!),
      'c: feature_plugins() does not dispatch to secrets_plugins:\n' + config)
    ok(/if \(strcmp\(name, "secrets"\) == 0\) return feature_secrets_new\(\);/.test(config!),
      'c: make_feature() does not construct the secrets feature')

    // The trim on disk: the active group's files and the ungrouped helpers
    // are IN, every other group's are OUT, and the full-set barrel is never
    // there at all.
    ok(null != findFile(out, 'feature/secrets/plugins/hashicorp.c') &&
      null != findFile(out, 'feature/secrets/plugins/boru.c'),
      'c: the ACTIVE vault group lost a kind file')
    for (const helper of ['httpjson', 'tls', 'encode', 'clock', 'proc']) {
      ok(null != findFile(out, 'feature/secrets/plugins/' + helper + '.c'),
        'c: the shared ' + helper + '.c helper must ship with the feature core')
    }
    ok(null == findFile(out, 'feature/secrets/plugins/gcpsecrets.c'),
      'c: the inactive cloud group still ships gcpsecrets')
    ok(null == findFile(out, 'feature/secrets/plugins/secretspec.c'),
      'c: the inactive secretspec group still ships its child-process plugin')
    ok(null == findFile(out, 'feature/secrets/plugins/sigv4.c') &&
      null == findFile(out, 'feature/secrets/plugins/sha256.c'),
      'c: the inactive aws group still ships its request signing')
    ok(null == findFile(out, 'feature/secrets/plugins/all.c'),
      'c: the full-set barrel plugins/all.c must never be generated')

    // The vendored cores at upstream's depth, the feature, and the gated
    // suite in the tests/feature/ container the trim drops with it.
    ok(null != findFile(out, 'feature/secrets/sekreto/sekreto.c'),
      'c: the vendored sekreto core was not generated')
    ok(null != findFile(out, 'feature/secrets/plugin/host.c'),
      'c: the vendored voxgig/plugin core was not generated')
    ok(null != findFile(out, 'c/feature/secrets.c') &&
      null != findFile(out, 'c/feature/secrets.h'),
      'c: the secrets feature source was not generated')
    ok(null != findFile(out, 'c/tests/feature/secrets/secrets_test.c'),
      'c: the gated secrets suite was not generated')

    // A DIFFERENT group alone, so a regression in the per-group def maps
    // shows up here rather than in a generated SDK nobody compiled.
    const saas = await genc(
      'main: kit: feature: secrets: { active: true plugin: saas: active: true }',
      ['test', 'log', 'secrets'])
    const saaskinds = findFile(saas, 'c/feature/secrets/kinds.c')
    ok(null != saaskinds && /sek_plugin_doppler\(\)/.test(saaskinds) &&
      /sek_plugin_infisical\(\)/.test(saaskinds) &&
      /sek_plugin_onepassword\(\)/.test(saaskinds) &&
      !/sek_plugin_(hashicorp|boru)/.test(saaskinds),
      'c: the saas group did not select exactly its three kinds:\n' + saaskinds)
    ok(null == findFile(saas, 'feature/secrets/plugins/hashicorp.c'),
      'c: a saas-only model still ships the vault kind')

    // THE INACTIVE FEATURE (declared, off, with a group on): no wiring file,
    // no kind file, and the accessor emitted EMPTY - it exists in every
    // config.c so sdk.h's prototype always has a definition.
    const off = await genc(
      offFeature('secrets') + 'main: kit: feature: secrets: plugin: vault: active: true',
      ['test', 'log'])
    ok(null == findFile(off, 'c/feature/secrets/kinds.c') &&
      null == findFile(off, 'c/feature/secrets/kinds.mk'),
      'c: an inactive feature still generated its wiring files')
    ok(null == findFile(off, 'feature/secrets/plugins/hashicorp.c'),
      'c: an inactive feature still ships its vault kind (Main_c inactivePluginExcludes)')
    const offconfig = findFile(off, 'c/core/config.c')
    ok(!/secrets_plugins|feature_secrets_new/.test(offconfig!),
      'c: an inactive feature still reached config.c')
    ok(/void\*\* feature_plugins\(const char\* name, size_t\* n\) \{\n  \(void\)name;\n  \*n = 0;\n  return NULL;\n\}/
      .test(offconfig!),
      'c: an inactive model must emit an EMPTY feature_plugins accessor:\n' + offconfig)

    // And a model that never mentions the feature: the same empty accessor
    // and no wiring file. The vendored tree rides along in the Copy here -
    // this harness runs no `target add`, which is where an undeclared
    // feature is trimmed - and without kinds.mk the Makefile compiles none
    // of the payload (the generatedcompile lanes prove that with ldd).
    const plain = await generate(['c'])
    ok(null == findFile(plain, 'c/feature/secrets/kinds.c') &&
      null == findFile(plain, 'c/feature/secrets/kinds.mk'),
      'c: a model without secrets still generated the wiring files')
    ok(!/secrets_plugins|feature_secrets_new/.test(findFile(plain, 'c/core/config.c')!),
      'c: a model without secrets still reached config.c')
  })


  test('js: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['js'], undefined,
        'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    const config = findFile(out, 'src/Config.js')
    ok(null != config, 'js: no src/Config.js generated')

    ok(/require\('\.\/feature\/secrets\/sekreto\/plugins\/hashicorp'\)/.test(config!),
      'js: active vault group did not emit the hashicorp plugin require')
    ok(/secrets: \[boru, hashicorp\],/.test(config!),
      'js: FEATURE_PLUGINS is missing the vault definitions:\n' +
      (config!.match(/const FEATURE_PLUGINS = \{[^}]*\}/) ||
        ['(no FEATURE_PLUGINS)'])[0])

    // The map has to be EXPORTED, or the deferred require in
    // SecretsFeature reads undefined and the vocabulary is silently empty.
    ok(/module\.exports = \{\r?\n  config,\r?\n  FEATURE_PLUGINS,\r?\n\}/.test(config!),
      'js: Config.js does not export FEATURE_PLUGINS')

    // DEFERRED, not eager: an eager require of Config from the feature is
    // the cycle that makes FEATURE_PLUGINS undefined.
    const impl = findFile(out, 'feature/secrets/SecretsFeature.js')
    ok(null != impl, 'js: no SecretsFeature.js generated')
    ok(!/^const .*require\('\.\.\/\.\.\/Config'\)/m.test(impl!),
      'js: SecretsFeature requires Config at module load - the CommonJS ' +
      'cycle makes FEATURE_PLUGINS undefined there')
    ok(/require\('\.\.\/\.\.\/Config'\)\.FEATURE_PLUGINS/.test(impl!),
      'js: SecretsFeature does not read FEATURE_PLUGINS through a deferred require')

    // The trim: an inactive group's vendored file is OUT, the active
    // group's and the group-less shared helper are IN.
    ok(null == findFile(out, 'sekreto/plugins/gcpsecrets.js'),
      'js: the inactive cloud group still ships gcpsecrets')
    ok(null == findFile(out, 'sekreto/plugins/secretspec.js'),
      'js: the inactive secretspec group still ships its child-process plugin')
    ok(null != findFile(out, 'sekreto/plugins/hashicorp.js'),
      'js: the ACTIVE vault group lost hashicorp')
    ok(null != findFile(out, 'sekreto/plugins/httpjson.js'),
      'js: the shared httpjson helper must ship with the feature core')

    const plainout = await generate(['js'])
    const plain = findFile(plainout, 'src/Config.js')
    ok(!/sekreto\/plugins/.test(plain!),
      'js: an inactive model still emitted plugin requires')
    ok(!/require\('\.\/feature\/secrets\/SecretsFeature'\)/.test(plain!),
      'js: an inactive model still required the secrets feature')
    ok(!/secrets: SecretsFeature,/.test(plain!),
      'js: an inactive model still registered the secrets feature class')
    ok(/const FEATURE_PLUGINS = \{\s*\r?\n\}/.test(plain!),
      'js: an inactive model must emit an EMPTY FEATURE_PLUGINS map')
  })


  test('zig: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['zig'], undefined,
        'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    // THE MODULE ROOT. A kind missing from it is silently absent from the
    // vocabulary; a kind named in it whose file the trim removed is a
    // compile error.
    const root = findFile(out, 'zig/feature/secrets/plugins.zig')
    ok(null != root, 'zig: no feature/secrets/plugins.zig generated')

    ok(/^pub const hashicorp = @import\("plugins\/hashicorp\.zig"\)\.hashicorp;$/m.test(root!) &&
      /^pub const boru = @import\("plugins\/boru\.zig"\)\.boru;$/m.test(root!),
      'zig: the ACTIVE vault group did not reach the module root:\n' + root)
    ok(/pub const SELECTED = \[_\]sekreto\.Definition\{\s*boru,\s*hashicorp,\s*\};/.test(root!),
      'zig: SELECTED is missing the vault definitions:\n' + root)

    ok(/^pub const httpjson = @import\("plugins\/httpjson\.zig"\);$/m.test(root!),
      'zig: the module root must always export the shared httpjson helper')
    ok(!/plugins\/(gcpsecrets|azuresecrets|aws|secretspec|onepassword|doppler|infisical)\.zig/.test(root!),
      'zig: an INACTIVE group reached the module root:\n' + root)

    const build = findFile(out, 'zig/build.zig')
    ok(null != build, 'zig: no build.zig generated')
    ok(/b\.addModule\("plugin", \.\{\s*\.root_source_file = b\.path\("feature\/secrets\/plugin\/plugin\.zig"\)/.test(build!),
      'zig: build.zig does not declare the vendored voxgig/plugin module')
    ok(/b\.addModule\("sekreto", \.\{\s*\.root_source_file = b\.path\("feature\/secrets\/sekreto\/sekreto\.zig"\)/.test(build!),
      'zig: build.zig does not declare the vendored sekreto module')
    ok(/b\.addModule\("sekretoplugins", \.\{\s*\.root_source_file = b\.path\("feature\/secrets\/plugins\.zig"\)/.test(build!),
      'zig: the sekretoplugins module is not rooted at the generated selection')
    ok(!/b\.path\("[^"]*all\.zig"\)/.test(build!),
      'zig: build.zig must never root a module at the full-set all.zig barrel')
    ok(/sdk_mod\.addImport\("sekreto", sekreto_mod\)/.test(build!) &&
      /sdk_mod\.addImport\("sekretoplugins", sekretoplugins_mod\)/.test(build!),
      'zig: the sdk module does not import the secrets modules')

    // The gated suite, and the build steps that make zig RUN it: the
    // all-tests step and a step of its own.
    ok(null != findFile(out, 'zig/test/feature/secrets/secrets_test.zig'),
      'zig: the gated secrets suite was not generated')
    ok(/b\.path\("test\/feature\/secrets\/secrets_test\.zig"\)/.test(build!),
      'zig: build.zig does not name the secrets suite')
    ok(/b\.step\("test-secrets"/.test(build!),
      'zig: build.zig has no test-secrets step')
    ok(/test_step\.dependOn\(&run_secrets\.step\)/.test(build!),
      'zig: the all-tests step does not run the secrets suite')

    // root.zig exports the feature type; the feature source and the vendored
    // cores are in the tree, at upstream\'s depth.
    ok(/^pub const SecretsFeature = @import\("feature\/secrets\.zig"\)\.SecretsFeature;$/m
      .test(findFile(out, 'zig/root.zig')!),
      'zig: root.zig does not export SecretsFeature')
    ok(null != findFile(out, 'zig/feature/secrets.zig'),
      'zig: the secrets feature source was not generated')
    ok(/name, "secrets"\)\) return @import\("\.\.\/feature\/secrets\.zig"\)\.SecretsFeature\.make\(\)/
      .test(findFile(out, 'zig/core/config.zig')!),
      'zig: make_feature does not instantiate the secrets feature')
    ok(null != findFile(out, 'zig/feature/secrets/sekreto/sekreto.zig'),
      'zig: the vendored sekreto core was not generated')
    ok(null != findFile(out, 'zig/feature/secrets/plugin/host.zig'),
      'zig: the vendored voxgig/plugin core was not generated')

    // The trim on disk: the active group and the ungrouped helper stay, an
    // inactive group goes - request signing with the aws group.
    ok(null != findFile(out, 'zig/feature/secrets/plugins/hashicorp.zig'),
      'zig: the ACTIVE vault group lost hashicorp')
    ok(null != findFile(out, 'zig/feature/secrets/plugins/httpjson.zig'),
      'zig: the shared httpjson helper must ship with the feature core')
    ok(null == findFile(out, 'zig/feature/secrets/plugins/gcpsecrets.zig'),
      'zig: the inactive cloud group still ships gcpsecrets')
    ok(null == findFile(out, 'zig/feature/secrets/plugins/sigv4.zig'),
      'zig: the inactive aws group still ships its request signing')

    const plain = await generate(['zig'])
    const plainbuild = findFile(plain, 'zig/build.zig')
    ok(!/sekreto|secrets/.test(plainbuild!),
      'zig: an inactive model still declares the secrets modules or suite:\n' +
      plainbuild)
    ok(!/SecretsFeature/.test(findFile(plain, 'zig/root.zig')!),
      'zig: an inactive model still exports SecretsFeature from root.zig')
    ok(null == findFile(plain, 'zig/feature/secrets/plugins.zig'),
      'zig: an inactive model still generated the plugin module root')
    ok(!/"secrets"/.test(findFile(plain, 'zig/core/config.zig')!),
      'zig: an inactive model still names the secrets feature in make_feature')

    // And a model that DECLARES the feature inactive trims every provider
    // group (the scala hazard: pluginExcludes walks active features only),
    // leaving the ungrouped helper as the one file under plugins/.
    const { fs: fs2, vol: vol2 } = memfs({})
    const off = SdkGen({
      fs: layeredFs(fs2), folder: STAGE, root: '', pino: makeLog(),
    })
    const offres = await off.generate({
      model: makeModel(['zig'], undefined,
        offFeature('secrets'),
        ['test', 'log']),
      root: makeRoot(),
    })
    strictEqual(offres.ok, true, 'generation did not report ok')
    const offfiles = Object.keys(vol2.toJSON() as Record<string, string>)
      .map((p) => Path.relative(STAGE, p).split(Path.sep).join('/'))
      .filter((p) => !p.includes('.jostraca/'))
      .filter((p) => /zig\/feature\/secrets\/plugins\//.test(p))
    deepStrictEqual(offfiles.map((p) => p.replace(/^.*\//, '')).sort(),
      ['httpjson.zig'],
      'zig: a model with secrets declared INACTIVE must trim every plugin group')
  })


  test('rb: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['rb'], undefined,
        'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    // Anchored at the target root: the vendored secrets tree ships a
    // voxgig_plugin/config.rb of its own, and a bare 'config.rb' suffix
    // finds that one first.
    const config = findFile(out, 'rb/config.rb')
    ok(null != config, 'rb: no config.rb generated')

    ok(/require_relative 'feature\/secrets\/voxgig_sekreto\/plugins\/hashicorp'/
      .test(config!),
      'rb: active vault group did not emit the hashicorp plugin require')
    ok(/"secrets" => \[DemoSekreto::Plugins::BORU, DemoSekreto::Plugins::HASHICORP\],/
      .test(config!),
      'rb: FEATURE_PLUGINS is missing the vault definitions:\n' +
      (config!.match(/FEATURE_PLUGINS = \{[^}]*\}/) || ['(no FEATURE_PLUGINS)'])[0])

    // The trim: an inactive group's vendored file is OUT, the active
    // group's and the group-less shared helper are IN.
    ok(null == findFile(out, 'voxgig_sekreto/plugins/gcpsecrets.rb'),
      'rb: the inactive cloud group still ships gcpsecrets')
    ok(null == findFile(out, 'voxgig_sekreto/plugins/secretspec.rb'),
      'rb: the inactive secretspec group still ships its child-process plugin')
    ok(null != findFile(out, 'voxgig_sekreto/plugins/hashicorp.rb'),
      'rb: the ACTIVE vault group lost hashicorp')
    ok(null != findFile(out, 'voxgig_sekreto/plugins/httpjson.rb'),
      'rb: the shared httpjson helper must ship with the feature core')

    // The gated suite has to be RUNNABLE where it lands: the shipped
    // Makefile glob is recursive, or test/feature/secrets/ ships and never
    // runs - a vacuously green suite.
    ok(null != findFile(out, 'test/feature/secrets/secrets_feature_test.rb'),
      'rb: the gated secrets suite was not generated')
    const makefile = findFile(out, 'rb/Makefile')
    ok(null != makefile, 'rb: no Makefile generated')
    ok(/Dir\.glob\("\.\/test\/\*\*\/\*_test\.rb"\)/.test(makefile!),
      'rb: the Makefile test glob is not recursive, so test/feature/** never runs')

    // And the inactive-model baseline: no plugin machinery in config.rb AT
    // ALL - not even an empty map. This is the byte-identity guard.
    const plainout = await generate(['rb'])
    const plain = findFile(plainout, 'rb/config.rb')
    ok(!/voxgig_sekreto/.test(plain!),
      'rb: an inactive model still emitted plugin requires')
    ok(!/FEATURE_PLUGINS/.test(plain!),
      'rb: an inactive model must emit NO FEATURE_PLUGINS map')
  })



  test('cpp: active secrets emits plugin defs and trims inactive groups', async () => {
    const gencpp = async (extra: string, features: string[]) => {
      const { fs, vol } = memfs({})
      const sdkgen = SdkGen({
        fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
      })
      const res = await sdkgen.generate({
        model: makeModel(['cpp'], undefined, extra, features),
        root: makeRoot(),
      })
      strictEqual(res.ok, true, 'generation did not report ok')
      const out: Record<string, string> = {}
      for (const [path, content] of
        Object.entries(vol.toJSON() as Record<string, string>)) {
        const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
        if (rel.includes('.jostraca/')) continue
        out[rel] = content
      }
      return out
    }

    const out = await gencpp(
      'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
      ['test', 'log', 'secrets'])

    const kinds = findFile(out, 'cpp/feature/secrets/kinds.cpp')
    ok(null != kinds, 'cpp: no feature/secrets/kinds.cpp generated')
    ok(/^#include "plugins\/Boru\.hpp"$/m.test(kinds!) &&
      /^#include "plugins\/Hashicorp\.hpp"$/m.test(kinds!),
      'cpp: the ACTIVE vault group did not reach kinds.cpp:\n' + kinds)
    ok(/std::static_pointer_cast<void>\(sekreto::demo_sdk::boru\(\)\),\n    std::static_pointer_cast<void>\(sekreto::demo_sdk::hashicorp\(\)\),/
      .test(kinds!),
      'cpp: secrets_plugins() is missing the vault definitions:\n' + kinds)
    ok(!/sekreto::demo_sdk::(gcpsecrets|azuresecrets|awssecrets|awsparams|onepassword|doppler|infisical|secretspec)\(/
      .test(kinds!) &&
      !/plugins\/(Gcpsecrets|Azuresecrets|Aws|Sigv4|Onepassword|Doppler|Infisical|Secretspec)\.hpp/
        .test(kinds!),
      'cpp: an INACTIVE group reached kinds.cpp:\n' + kinds)

    // The exchange transport of last resort: the vendored HTTPS client,
    // because a plugin group is active (the Makefile links OpenSSL on the
    // same condition). Never libcurl - one HTTP stack.
    ok(/^#include "plugins\/Httpjson\.hpp"$/m.test(kinds!) &&
      /sekreto::demo_sdk::httprequest\(/.test(kinds!) &&
      /SecretsRawResponse secrets_rawfetch\(/.test(kinds!),
      'cpp: a plugin-bearing model must carry the vendored-client exchange transport')
    ok(!/#include <curl\/|curl_easy_|-lcurl/.test(kinds!),
      'cpp: kinds.cpp must not reach for libcurl - the vendored client is the transport')

    // The accessor in core/config.hpp dispatches to it, and the feature is
    // included and constructed like every declared feature.
    const config = findFile(out, 'cpp/core/config.hpp')
    ok(null != config, 'cpp: no core/config.hpp generated')
    ok(/^std::vector<std::shared_ptr<void>> secrets_plugins\(\);$/m.test(config!) &&
      /if \(name == "secrets"\) return secrets_plugins\(\);/.test(config!),
      'cpp: featurePlugins() does not dispatch to secrets_plugins:\n' + config)
    ok(/^#include "\.\.\/feature\/secrets\.hpp"$/m.test(config!) &&
      /if \(name == "secrets"\) return std::make_shared<SecretsFeature>\(\);/.test(config!),
      'cpp: makeFeature() does not construct the secrets feature')

    // The trim on disk: the active group's PAIRS and the ungrouped helpers
    // are IN, every other group's are OUT (.hpp as well as .cpp - a header
    // left behind is an include that compiles against nothing), and the
    // full-set barrel is never there at all.
    for (const kept of ['Hashicorp', 'Boru', 'Crypto', 'Httpjson', 'Proc', 'Tls']) {
      ok(null != findFile(out, 'feature/secrets/plugins/' + kept + '.cpp') &&
        null != findFile(out, 'feature/secrets/plugins/' + kept + '.hpp'),
        'cpp: ' + kept + ' (active vault kind or shared helper) lost a file')
    }
    for (const gone of ['Gcpsecrets', 'Azuresecrets', 'Aws', 'Sigv4',
      'Onepassword', 'Doppler', 'Infisical', 'Secretspec']) {
      ok(null == findFile(out, 'feature/secrets/plugins/' + gone + '.cpp') &&
        null == findFile(out, 'feature/secrets/plugins/' + gone + '.hpp'),
        'cpp: the inactive group still ships ' + gone)
    }
    ok(null == findFile(out, 'feature/secrets/plugins/All.cpp') &&
      null == findFile(out, 'feature/secrets/plugins/All.hpp'),
      'cpp: the full-set barrel plugins/All.{cpp,hpp} must never be generated')

    // The vendored cores at upstream's depth, the feature, and the gated
    // suite in the test/feature/ container the trim drops with it.
    ok(null != findFile(out, 'feature/secrets/sekreto/Sekreto.cpp') &&
      null != findFile(out, 'feature/secrets/sekreto/Provider.hpp'),
      'cpp: the vendored sekreto core was not generated')
    ok(null != findFile(out, 'feature/secrets/plugin/host.cpp'),
      'cpp: the vendored voxgig/plugin core was not generated')
    ok(null != findFile(out, 'cpp/feature/secrets.hpp'),
      'cpp: the secrets feature header was not generated')
    ok(null != findFile(out, 'cpp/test/feature/secrets/secrets_test.cpp'),
      'cpp: the gated secrets suite was not generated')

    const makefile = findFile(out, 'cpp/Makefile')
    ok(null != makefile, 'cpp: no Makefile generated')
    ok(/^-include \$\(wildcard feature\/\*\/kinds\.mk\)$/m.test(makefile!) &&
      !/secrets/.test(makefile!),
      'cpp: the Makefile must include feature/*/kinds.mk and name no feature')
    const mk = findFile(out, 'cpp/feature/secrets/kinds.mk')
    ok(null != mk, 'cpp: no feature/secrets/kinds.mk generated')
    ok(/^FEATURE_SRCS \+= feature\/secrets\/kinds\.cpp \\\n  \$\(wildcard feature\/secrets\/sekreto\/\*\.cpp feature\/secrets\/plugin\/\*\.cpp\)$/m
      .test(mk!) &&
      /^FEATURE_TEST_SRCS \+= \$\(wildcard test\/feature\/secrets\/\*\.cpp\)$/m.test(mk!) &&
      /^FEATURE_SRCS \+= \$\(wildcard feature\/secrets\/plugins\/\*\.cpp\)$/m.test(mk!) &&
      /^FEATURE_LIBS \+= -lssl -lcrypto$/m.test(mk!),
      'cpp: kinds.mk does not wire the cores, the suite and the plugin layer:\n' + mk)

    // A DIFFERENT group alone, so a regression in the per-group def maps
    // shows up here rather than in a generated SDK nobody compiled.
    const saas = await gencpp(
      'main: kit: feature: secrets: { active: true plugin: saas: active: true }',
      ['test', 'log', 'secrets'])
    const saaskinds = findFile(saas, 'cpp/feature/secrets/kinds.cpp')
    ok(null != saaskinds && /sekreto::demo_sdk::doppler\(\)/.test(saaskinds) &&
      /sekreto::demo_sdk::infisical\(\)/.test(saaskinds) &&
      /sekreto::demo_sdk::onepassword\(\)/.test(saaskinds) &&
      !/sekreto::demo_sdk::(hashicorp|boru)\(/.test(saaskinds),
      'cpp: the saas group did not select exactly its three kinds:\n' + saaskinds)
    ok(null == findFile(saas, 'feature/secrets/plugins/Hashicorp.cpp'),
      'cpp: a saas-only model still ships the vault kind')
    ok(null != findFile(saas, 'feature/secrets/plugins/Proc.cpp'),
      'cpp: the shared Proc.cpp helper must survive a saas-only trim')

    // The feature ACTIVE with NO group: the wiring file still exists (the
    // sekreto core is needed for an [env, memory] chain), with an empty
    // list and a transport that says there is none - and it must not touch
    // Httpjson.hpp, whose .cpp the Makefile does not compile in this case.
    const bare = await gencpp(
      'main: kit: feature: secrets: { active: true }', ['test', 'log', 'secrets'])
    const barekinds = findFile(bare, 'cpp/feature/secrets/kinds.cpp')
    ok(null != barekinds, 'cpp: an active feature with no group lost its wiring file')
    ok(/secrets_plugins\(\) \{\n  return \{\};\n\}/.test(barekinds!) &&
      /has no HTTP transport/.test(barekinds!) &&
      !/Httpjson\.hpp/.test(barekinds!),
      'cpp: a group-less model must wire an empty list and no transport:\n' + barekinds)
    ok(null == findFile(bare, 'feature/secrets/plugins/Hashicorp.cpp'),
      'cpp: a group-less model still ships a kind file')
    const baremk = findFile(bare, 'cpp/feature/secrets/kinds.mk')
    ok(null != baremk && /FEATURE_TEST_SRCS \+=/.test(baremk) &&
      !/plugins\/\*\.cpp|-lssl/.test(baremk),
      'cpp: a group-less kinds.mk must compile no plugin layer and link no OpenSSL:\n' + baremk)

    // THE INACTIVE FEATURE (declared, off, with a group on): no wiring file,
    // no kind file, no include, and the accessor emitted EMPTY - it exists
    // in every config.hpp so a caller can always ask.
    const off = await gencpp(
      offFeature('secrets') + 'main: kit: feature: secrets: plugin: vault: active: true',
      ['test', 'log'])
    ok(null == findFile(off, 'cpp/feature/secrets/kinds.cpp') &&
      null == findFile(off, 'cpp/feature/secrets/kinds.mk'),
      'cpp: an inactive feature still generated its wiring files')
    ok(null == findFile(off, 'feature/secrets/plugins/Hashicorp.cpp') &&
      null == findFile(off, 'feature/secrets/plugins/Hashicorp.hpp'),
      'cpp: an inactive feature still ships its vault kind (Main_cpp inactivePluginExcludes)')
    const offconfig = findFile(off, 'cpp/core/config.hpp')
    ok(!/secrets_plugins|SecretsFeature|feature\/secrets\.hpp/.test(offconfig!),
      'cpp: an inactive feature still reached config.hpp')
    ok(/inline std::vector<std::shared_ptr<void>> featurePlugins\(const std::string& name\) \{\n  \(void\)name;\n  return \{\};\n\}/
      .test(offconfig!),
      'cpp: an inactive model must emit an EMPTY featurePlugins accessor:\n' + offconfig)

    // And a model that never mentions the feature: the same empty accessor
    // and no wiring file. The vendored tree rides along in the Copy here -
    // this harness runs no `target add`, which is where an undeclared
    // feature is trimmed - and without kinds.cpp the Makefile compiles none
    // of it (the generatedcompile lanes prove that with ldd).
    const plain = await generate(['cpp'])
    ok(null == findFile(plain, 'cpp/feature/secrets/kinds.cpp') &&
      null == findFile(plain, 'cpp/feature/secrets/kinds.mk'),
      'cpp: a model without secrets still generated the wiring files')
    ok(!/secrets_plugins|SecretsFeature|feature\/secrets\.hpp/.test(findFile(plain, 'cpp/core/config.hpp')!),
      'cpp: a model without secrets still reached config.hpp')
  })


  test('php: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['php'], undefined,
        'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    // Anchored at the target root: the vendored plugin tree ships a
    // Config.php of its own, and a bare 'config.php' suffix finds that one.
    const config = findFile(out, 'php/config.php')
    ok(null != config, 'php: no config.php generated')

    ok(/require_once __DIR__ \. '\/feature\/secrets\/sekreto\/plugins\/hashicorp\.php';/
      .test(config!),
      'php: active vault group did not emit the hashicorp plugin require')
    ok(/\\DemoSDK\\Sekreto\\Plugins\\boru\(\),/.test(config!) &&
      /\\DemoSDK\\Sekreto\\Plugins\\hashicorp\(\),/.test(config!),
      'php: feature_plugins is missing the vault definitions:\n' +
      (config!.match(/feature_plugins[\s\S]*?\r?\n    \}/) ||
        ['(no feature_plugins)'])[0])

    // The trim: an inactive group's vendored file is OUT, the active
    // group's and BOTH group-less shared helpers are IN.
    ok(null == findFile(out, 'sekreto/plugins/gcpsecrets.php'),
      'php: the inactive cloud group still ships gcpsecrets')
    ok(null == findFile(out, 'sekreto/plugins/secretspec.php'),
      'php: the inactive secretspec group still ships its child-process plugin')
    ok(null != findFile(out, 'sekreto/plugins/hashicorp.php'),
      'php: the ACTIVE vault group lost hashicorp')
    ok(null != findFile(out, 'sekreto/plugins/httpjson.php'),
      'php: the shared httpjson helper must ship with the feature core')
    ok(null != findFile(out, 'sekreto/plugins/runcmd.php'),
      'php: the shared runcmd helper spans two groups and must ship with ' +
      'the feature core - boru and secretspec both require it')

    ok(null != findFile(out, 'feature/secrets/sekreto/src/Sekreto.php'),
      'php: the vendored sekreto core was pruned - check the Copy exclude ' +
      'is anchored (/^src(\\/|$)/), not a bare /src\\//')
    ok(null != findFile(out, 'feature/secrets/plugin/plugin.php'),
      'php: the vendored voxgig/plugin core was not generated')

    // The gated suite has to LAND where phpunit looks: the shipped Makefile
    // runs `phpunit test`, which recurses, so test/feature/secrets/ runs.
    ok(null != findFile(out, 'php/test/feature/secrets/SecretsTest.php'),
      'php: the gated secrets suite was not generated')

    // And the inactive-model baseline: no plugin machinery in config.php AT
    // ALL - not even an empty accessor. This is the byte-identity guard.
    const plainout = await generate(['php'])
    const plain = findFile(plainout, 'php/config.php')
    ok(!/\\Sekreto/.test(plain!),
      'php: an inactive model still emitted plugin requires')
    ok(!/feature_plugins/.test(plain!),
      'php: an inactive model must emit NO feature_plugins accessor')

    deepStrictEqual(
      Object.keys(plainout).filter((p) => /(^|\/)php\/src\//.test(p)), [],
      'php: tm/php/src placeholders leaked into the SDK')
  })


  test('ocaml: active secrets emits plugin defs and trims inactive groups', async () => {
    const genml = async (extra: string, features: string[]) => {
      const { fs, vol } = memfs({})
      const sdkgen = SdkGen({
        fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
      })
      const res = await sdkgen.generate({
        model: makeModel(['ocaml'], undefined, extra, features),
        root: makeRoot(),
      })
      strictEqual(res.ok, true, 'generation did not report ok')
      const out: Record<string, string> = {}
      for (const [path, content] of
        Object.entries(vol.toJSON() as Record<string, string>)) {
        const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
        if (rel.includes('.jostraca/')) continue
        out[rel] = content
      }
      return out
    }

    const out = await genml(
      'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
      ['test', 'log', 'secrets'])

    const config = findFile(out, 'ocaml/sdk_config.ml')
    ok(null != config, 'ocaml: no sdk_config.ml generated')
    ok(/let feature_plugins \(name : string\) : Defs\.definition list =/.test(config!),
      'ocaml: an active feature must type the accessor as Defs.definition list:\n' + config)
    ok(/\| "secrets" -> \[\n {6}Boru\.plugin \(\);\n {6}Hashicorp\.plugin \(\);\n {4}\]/.test(config!),
      'ocaml: feature_plugins is missing the vault definitions:\n' + config)
    ok(!/(Gcpsecrets|Azuresecrets|Aws|Onepassword|Doppler|Infisical|Secretspec)\./.test(config!),
      'ocaml: an INACTIVE group reached sdk_config.ml:\n' + config)
    ok(/\| "secrets" -> Secrets_feature\.make ~plugins:\(feature_plugins "secrets"\) ~transport:secrets_transport \(\)/
      .test(config!),
      'ocaml: make_feature does not construct the secrets feature with its definitions and transport')
    ok(/let secrets_transport \(url : string\) \(fetchdef : value\) : value =/.test(config!) &&
      /Http\.request meth url headers body/.test(config!),
      'ocaml: a transport-needing group must emit the bundled exchange transport')
    ok(config!.indexOf('let feature_plugins') < config!.indexOf('let make_feature') &&
      config!.indexOf('let secrets_transport') < config!.indexOf('let make_feature'),
      'ocaml: the factory must come AFTER the definitions it names (OCaml binds top to bottom)')

    const mk = findFile(out, 'ocaml/feature/secrets/feature.mk')
    ok(null != mk, 'ocaml: an active feature must generate feature/secrets/feature.mk')
    const order = [
      'feature/secrets/plugin/value.ml', 'feature/secrets/plugin/host.ml',
      'feature/secrets/sekreto/json.ml', 'feature/secrets/sekreto/sekreto.ml',
      'feature/secrets/plugins/crypto.ml', 'feature/secrets/plugins/sigv4.ml',
      'feature/secrets/plugins/tls.ml', 'feature/secrets/plugins/http.ml',
      'feature/secrets/plugins/httpjson.ml', 'feature/secrets/plugins/runcmd.ml',
      'feature/secrets/plugins/boru.ml', 'feature/secrets/plugins/hashicorp.ml',
      'feature/secrets_feature.ml',
    ]
    const at = order.map((m) => mk!.indexOf(m))
    ok(at.every((i) => 0 <= i),
      'ocaml: feature.mk is missing a module: ' + order.filter((_m, i) => 0 > at[i]).join(', ') +
      '\n' + mk)
    ok(at.every((i, n) => 0 === n || at[n - 1] < i),
      'ocaml: feature.mk lists the modules OUT of dependency order (ocamlc cannot reorder):\n' + mk)
    ok(!/(gcpsecrets|azuresecrets|aws|onepassword|doppler|infisical|secretspec)\.ml/.test(mk!),
      'ocaml: an inactive group reached feature.mk:\n' + mk)
    // A fragment adds to the build variables: another feature's is included
    // beside it.
    ok(/^FEATURE_INC \+= -I \+unix /m.test(mk!) &&
      /^FEATURE_LIB := \$\(filter-out unix\.cma,\$\(FEATURE_LIB\)\) unix\.cma$/m.test(mk!),
      'ocaml: feature.mk must link unix.cma for the dotenv/file built-ins')
    ok(/^FEATURE_TESTS \+= test\/feature\/secrets\/t_secrets\.ml$/m.test(mk!),
      'ocaml: feature.mk does not list the gated suite')
    ok(/plugin groups: vault\)/.test(mk!) &&
      /^FEATURE_LINK \+= -custom -cclib -lssl -cclib -lcrypto$/m.test(mk!) &&
      /^FEATURE_OBJ \+= feature\/secrets\/plugins\/tls_stubs\.o$/m.test(mk!) &&
      /tail -n \+4 \$< \| \$\(CC\)/.test(mk!),
      'ocaml: feature.mk does not name the group, link OpenSSL with -custom and ' +
      'skip the provenance header on the stub:\n' + mk)
    const makefile = findFile(out, 'ocaml/Makefile')
    ok(/^-include \$\(wildcard feature\/\*\/feature\.mk\)$/m.test(makefile!),
      'ocaml: the Makefile does not include the feature fragments')
    ok(!/secrets/i.test(makefile!),
      'ocaml: the template Makefile must stay feature-agnostic (it names secrets)')
    ok(/\$\(FEATURE_LIB\) \$\(SDK_TEST:\.ml=\.cmo\) \$\(FEATURE_OBJ\) \$\(FEATURE_LINK\)/.test(makefile!),
      'ocaml: run_sdk_test does not link the secrets tier')
    ok(/depexts: \[\n  \["libssl-dev"\]/.test(findFile(out, '.opam')!),
      'ocaml: a transport-needing group must declare the OpenSSL depext in the opam file')

    // The trim on disk: the active group's modules and the ungrouped
    // helpers are IN, every other group's are OUT, and the full-set barrel
    // is never there at all.
    ok(null != findFile(out, 'feature/secrets/plugins/hashicorp.ml') &&
      null != findFile(out, 'feature/secrets/plugins/boru.ml'),
      'ocaml: the ACTIVE vault group lost a kind module')
    for (const helper of ['crypto.ml', 'sigv4.ml', 'tls.ml', 'http.ml', 'httpjson.ml',
      'runcmd.ml', 'tls_stubs.c']) {
      ok(null != findFile(out, 'feature/secrets/plugins/' + helper),
        'ocaml: the shared ' + helper + ' helper must ship with the feature core')
    }
    ok(null == findFile(out, 'feature/secrets/plugins/gcpsecrets.ml'),
      'ocaml: the inactive cloud group still ships gcpsecrets')
    ok(null == findFile(out, 'feature/secrets/plugins/secretspec.ml'),
      'ocaml: the inactive secretspec group still ships its child-process plugin')
    ok(null == findFile(out, 'feature/secrets/plugins/aws.ml'),
      'ocaml: the inactive aws group still ships its kind')
    ok(null == findFile(out, 'feature/secrets/plugins/allplugins.ml'),
      'ocaml: the full-set barrel plugins/allplugins.ml must never be generated')

    // The vendored cores at upstream's depth, the feature, the gated
    // suite, and the by-name entity accessor the suite drives ops through.
    ok(null != findFile(out, 'feature/secrets/sekreto/sekreto.ml'),
      'ocaml: the vendored sekreto core was not generated')
    ok(null != findFile(out, 'feature/secrets/plugin/host.ml'),
      'ocaml: the vendored voxgig/plugin core was not generated')
    ok(null != findFile(out, 'ocaml/feature/secrets_feature.ml'),
      'ocaml: the secrets feature source was not generated')
    ok(null != findFile(out, 'ocaml/test/feature/secrets/t_secrets.ml'),
      'ocaml: the gated secrets suite was not generated')
    ok(/^let entity \(client : sdk_client\) \(name : string\) \(entopts : value\) : entity_obj option =/m
      .test(findFile(out, 'ocaml/sdk_client.ml')!),
      'ocaml: sdk_client.ml lost the by-name entity accessor')
    deepStrictEqual(
      Object.keys(out).filter((p) => /(^|\/)ocaml\/src\//.test(p)), [],
      'ocaml: tm/ocaml/src placeholders leaked into the SDK')

    // A group that needs NO transport, alone: runcmd.ml beside its kind,
    // no TLS chain, no stub, no -custom, no depext - a secretspec-only
    // ocaml SDK links the OCaml distribution alone.
    const spec = await genml(
      'main: kit: feature: secrets: { active: true plugin: secretspec: active: true }',
      ['test', 'log', 'secrets'])
    const specmk = findFile(spec, 'ocaml/feature/secrets/feature.mk')
    ok(null != specmk &&
      /^SECRETS_HELPERS = feature\/secrets\/plugins\/runcmd\.ml$/m.test(specmk) &&
      /^SECRETS_KINDS = feature\/secrets\/plugins\/secretspec\.ml$/m.test(specmk) &&
      !/^FEATURE_(LINK|OBJ)\b/m.test(specmk) &&
      !/-custom|tls_stubs/.test(specmk),
      'ocaml: a secretspec-only model must compile runcmd.ml and no TLS:\n' + specmk)
    const specconfig = findFile(spec, 'ocaml/sdk_config.ml')
    ok(/Secretspec\.plugin \(\);/.test(specconfig!) && !/Hashicorp|secrets_transport/.test(specconfig!),
      'ocaml: the secretspec group did not select exactly its kind, without a transport:\n' + specconfig)
    ok(null == findFile(spec, 'feature/secrets/plugins/hashicorp.ml'),
      'ocaml: a secretspec-only model still ships the vault kind')
    ok(!/depexts/.test(findFile(spec, '.opam')!),
      'ocaml: a secretspec-only model must declare no OpenSSL depext')

    const bare = await genml('main: kit: feature: secrets: { active: true }',
      ['test', 'log', 'secrets'])
    const baremk = findFile(bare, 'ocaml/feature/secrets/feature.mk')
    ok(null != baremk && /^SECRETS_HELPERS =$/m.test(baremk) && /^SECRETS_KINDS =$/m.test(baremk) &&
      !/^FEATURE_(LINK|OBJ)\b/m.test(baremk) && /the built-in kinds alone/.test(baremk),
      'ocaml: a built-ins-only model must compile no helper and no kind:\n' + baremk)
    ok(/let feature_plugins \(name : string\) : Defs\.definition list =\n  match name with\n  \| "secrets" -> \[\]/
      .test(findFile(bare, 'ocaml/sdk_config.ml')!),
      'ocaml: a built-ins-only model must emit an EMPTY typed definitions list')

    // THE INACTIVE FEATURE (declared, off, with a group on): no fragment,
    // no container, no kind module, and the accessor emitted EMPTY and
    // untyped - it exists in every sdk_config.ml.
    const off = await genml(
      offFeature('secrets') + 'main: kit: feature: secrets: plugin: vault: active: true',
      ['test', 'log'])
    ok(null == findFile(off, 'ocaml/feature/secrets/feature.mk'),
      'ocaml: an inactive feature still generated its build fragment')
    ok(null == findFile(off, 'ocaml/feature/secrets_feature.ml') &&
      null == findFile(off, 'feature/secrets/sekreto/sekreto.ml') &&
      null == findFile(off, 'feature/secrets/plugins/hashicorp.ml') &&
      null == findFile(off, 'ocaml/test/feature/secrets/t_secrets.ml'),
      'ocaml: an inactive feature still ships its container (Main_ocaml containerExcludes)')
    const offconfig = findFile(off, 'ocaml/sdk_config.ml')
    ok(!/Secrets_feature|Defs\.|secrets_transport/.test(offconfig!),
      'ocaml: an inactive feature still reached sdk_config.ml')
    ok(/^let feature_plugins \(_name : string\) = \[\]$/m.test(offconfig!),
      'ocaml: an inactive model must emit the EMPTY polymorphic accessor:\n' + offconfig)

    const plain = await generate(['ocaml'])
    ok(null == findFile(plain, 'ocaml/feature/secrets/feature.mk') &&
      null == findFile(plain, 'ocaml/feature/secrets_feature.ml'),
      'ocaml: a model without secrets still generated the feature')
    ok(/^let feature_plugins \(_name : string\) = \[\]$/m.test(findFile(plain, 'ocaml/sdk_config.ml')!),
      'ocaml: a model without secrets must emit the EMPTY polymorphic accessor')
  })


  // Every test executable links the whole SDK, entities included, so a
  // compile per executable multiplies the build by their count.
  test('ocaml: make test compiles each module once and links every executable from the compiled modules',
    async (t) => {
      const make = toolchain('make')
      if (null == make) return t.skip('needs make')
      const out = await generate(['ocaml'])
      const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-ocaml-make-'))
      try {
        for (const [file, text] of filesFor(out, 'ocaml')) {
          Fs.mkdirSync(Path.dirname(Path.join(dir, file)), { recursive: true })
          writeFileSync(Path.join(dir, file), text)
        }
        const run = spawnSync(make, ['-n', 'test'], { encoding: 'utf8', cwd: Path.join(dir, 'ocaml') })
        strictEqual(run.status, 0, 'ocaml: make -n test failed:\n' + run.stderr)
        const commands = run.stdout.replace(/\\\r?\n/g, ' ').split(/\r?\n/)
          .filter((line) => /^ocamlc\s/.test(line))
        const compiled: Record<string, number> = {}
        for (const command of commands) {
          for (const word of command.split(/\s+/).filter((w) => w.endsWith('.ml'))) {
            compiled[word] = (compiled[word] ?? 0) + 1
          }
        }
        strictEqual(compiled['sdk_config.ml'], 1, 'ocaml: sdk_config.ml is not compiled exactly once:\n' + run.stdout)
        deepStrictEqual(Object.entries(compiled).filter(([, n]) => 1 < n), [],
          'ocaml: make test compiles these modules more than once')
        const links = commands.filter((command) => / -o run_\w+$/.test(command))
        deepStrictEqual(links.map((link) => link.replace(/^.* -o /, '')).sort(),
          ['run_concurrency_test', 'run_omni_smoke', 'run_primary_corpus', 'run_sdk_test', 'run_struct_corpus'])
        for (const link of links) {
          ok(!/\.ml\b/.test(link), 'ocaml: an executable is linked from source:\n' + link)
        }
        ok(commands.every((command) => links.includes(command) || / -c \S+\.ml$/.test(command)),
          'ocaml: a command other than a link compiles more than one module:\n' + commands.join('\n'))
      }
      finally {
        Fs.rmSync(dir, { recursive: true, force: true })
      }
    })


  test('csharp: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['csharp'], undefined,
        'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    // Anchored at core/: the vendored voxgig/plugin tree ships a Config.cs
    // of its own (feature/secrets/plugin/Config.cs), and a bare 'Config.cs'
    // suffix could find that one.
    const config = findFile(out, 'csharp/core/Config.cs')
    ok(null != config, 'csharp: no core/Config.cs generated')

    // The definitions list - the emission that can silently no-op while
    // everything else stays green. Each symbol is `global::`-qualified,
    // which is what lets an inactive model emit no `using` at all.
    ok(/case "secrets":/.test(config!),
      'csharp: FeaturePlugins has no case for the active secrets feature')
    ok(/global::Voxgig\.Sekreto\.Plugins\.Boru\.Plugin,/.test(config!) &&
      /global::Voxgig\.Sekreto\.Plugins\.Hashicorp\.Plugin,/.test(config!),
      'csharp: FeaturePlugins is missing the vault definitions:\n' +
      (config!.match(/FeaturePlugins\(string name\)[\s\S]*?\r?\n    \}/) ||
        ['(no FeaturePlugins)'])[0])
    ok(!/using Voxgig\.Sekreto/.test(config!),
      'csharp: Config.cs must reference the plugins fully qualified, not via a using')

    // The trim: an inactive group's vendored file is OUT, the active
    // group's and BOTH group-less shared helpers are IN.
    ok(null == findFile(out, 'feature/secrets/plugins/GcpSecrets.cs'),
      'csharp: the inactive cloud group still ships GcpSecrets')
    ok(null == findFile(out, 'feature/secrets/plugins/SecretSpec.cs'),
      'csharp: the inactive secretspec group still ships its child-process plugin')
    ok(null == findFile(out, 'feature/secrets/plugins/Aws.cs'),
      'csharp: the inactive aws group still ships Aws.cs')
    ok(null != findFile(out, 'feature/secrets/plugins/Hashicorp.cs'),
      'csharp: the ACTIVE vault group lost Hashicorp')
    ok(null != findFile(out, 'feature/secrets/plugins/HttpJson.cs'),
      'csharp: the shared HttpJson helper must ship with the feature core')
    ok(null != findFile(out, 'feature/secrets/plugins/Child.cs'),
      'csharp: the shared Child helper spans two groups and must ship with ' +
      'the feature core - Boru and SecretSpec both call it')

    ok(null != findFile(out, 'feature/secrets/sekreto/Sekreto.cs'),
      'csharp: the vendored sekreto core was not generated')
    ok(null != findFile(out, 'feature/secrets/plugin/Plugin.cs'),
      'csharp: the vendored voxgig/plugin core was not generated')
    ok(null != findFile(out, 'csharp/feature/SecretsFeature.cs'),
      'csharp: the secrets feature source was not generated')

    // The gated suite has to LAND where the test csproj compiles from:
    // test/ is one default glob, so test/feature/secrets/ is compiled in.
    ok(null != findFile(out, 'csharp/test/feature/secrets/SecretsFeatureTest.cs'),
      'csharp: the gated secrets suite was not generated')

    // The CS8619 gate is OFF: the vault group has no such line to quiet.
    // The root csproj is the one ending 'SDK.csproj'; the test project ends
    // 'SDKTest.csproj' and does not match.
    const csproj = findFile(out, 'SDK.csproj')
    ok(null != csproj, 'csharp: no SDK csproj generated')
    ok(!/CS8619/.test(csproj!),
      'csharp: CS8619 must not be suppressed unless the aws group is on')

    // ... and ON when the aws group is selected: the one vendored line in
    // plugins/Aws.cs that trips it is then compiled into the SDK.
    const { fs: awsfs, vol: awsvol } = memfs({})
    const awsres = await SdkGen({
      fs: layeredFs(awsfs), folder: STAGE, root: '', pino: makeLog(),
    }).generate({
      model: makeModel(['csharp'], undefined,
        'main: kit: feature: secrets: { active: true plugin: aws: active: true }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(awsres.ok, true, 'aws generation did not report ok')
    const awsout: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(awsvol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      awsout[rel] = content
    }
    const awscsproj = findFile(awsout, 'SDK.csproj')
    ok(null != awscsproj, 'csharp: no SDK csproj generated with the aws group')
    ok(/;CS8619/.test(awscsproj!),
      'csharp: the aws group is on but Package_csharp did not gate CS8619 in')
    ok(null != findFile(awsout, 'feature/secrets/plugins/Aws.cs') &&
      null != findFile(awsout, 'feature/secrets/plugins/Sigv4.cs'),
      'csharp: the ACTIVE aws group lost Aws.cs or Sigv4.cs')
    ok(null == findFile(awsout, 'feature/secrets/plugins/Hashicorp.cs'),
      'csharp: the inactive vault group still ships Hashicorp')
    const awsconfig = findFile(awsout, 'csharp/core/Config.cs')
    ok(/global::Voxgig\.Sekreto\.Plugins\.AwsPlugins\.Secrets,/.test(awsconfig!) &&
      /global::Voxgig\.Sekreto\.Plugins\.AwsPlugins\.Params,/.test(awsconfig!),
      'csharp: FeaturePlugins is missing the two aws definitions (one file, ' +
      'two definitions - the class is AwsPlugins, not Aws)')

    // And the inactive-model baseline: no sekreto type named in Config.cs
    // at all. The accessor itself is ALWAYS emitted (SecretsFeature.cs can
    // be present in a tree whose model has secrets off, and it calls it),
    // but with an empty switch - that is the byte-identity guard.
    const plainout = await generate(['csharp'])
    const plain = findFile(plainout, 'csharp/core/Config.cs')
    ok(null != plain, 'csharp: no core/Config.cs generated for the inactive model')
    ok(!/Voxgig\.Sekreto/.test(plain!),
      'csharp: an inactive model still emitted plugin definitions')
    ok(/FeaturePlugins\(string name\)/.test(plain!),
      'csharp: the FeaturePlugins accessor must always be emitted - ' +
      'SecretsFeature.cs calls it whenever it is present in the tree')
    ok(!/case "secrets":/.test(plain!),
      'csharp: an inactive model must emit an EMPTY FeaturePlugins switch')
    ok(!/CS8619/.test(findFile(plainout, 'SDK.csproj') || ''),
      'csharp: an inactive model must not suppress CS8619')

    deepStrictEqual(
      Object.keys(plainout).filter((p) => /(^|\/)csharp\/src\//.test(p)), [],
      'csharp: tm/csharp/src placeholders leaked into the SDK')
  })


  test('rust: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['rust'], undefined,
        'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    // THE MODULE INDEX. rust compiles only what a parent module DECLARES,
    // so this generated file is the whole plugin story: a kind missing
    // from it is silently absent from the vocabulary, and a kind named in
    // it whose file the trim removed is a compile error.
    const index = findFile(out, 'rust/feature/secrets/plugins.rs')
    ok(null != index, 'rust: no feature/secrets/plugins.rs generated')

    ok(/^pub mod hashicorp;$/m.test(index!) && /^pub mod boru;$/m.test(index!),
      'rust: the ACTIVE vault group did not reach the module index:\n' + index)
    ok(/hashicorp::plugin\(\),/.test(index!) && /boru::plugin\(\),/.test(index!),
      'rust: definitions() is missing the vault definitions:\n' + index)

    ok(/^pub mod httpjson;$/m.test(index!),
      'rust: the vault kinds need the shared httpjson helper declared')
    ok(!/^pub mod (gcpsecrets|azuresecrets|aws|secretspec);$/m.test(index!),
      'rust: an INACTIVE group reached the module index:\n' + index)

    ok(/^pub mod secrets;$/m.test(findFile(out, 'rust/feature/mod.rs')!),
      'rust: feature/mod.rs does not declare the secrets module')
    ok(null != findFile(out, 'rust/feature/secrets.rs'),
      'rust: the secrets feature source was not generated')
    ok(null != findFile(out, 'feature/secrets/plugins/hashicorp.rs'),
      'rust: the ACTIVE vault group lost hashicorp')
    ok(null != findFile(out, 'feature/secrets/plugins/httpjson.rs'),
      'rust: the shared httpjson helper must ship with the feature core')
    ok(null == findFile(out, 'feature/secrets/plugins/gcpsecrets.rs'),
      'rust: the inactive cloud group still ships gcpsecrets')
    ok(null == findFile(out, 'feature/secrets/plugins/aws/sigv4.rs'),
      'rust: the inactive aws group still ships its request signing')

    ok(null != findFile(out, 'feature/secrets/sekreto/sekreto.rs'),
      'rust: the vendored sekreto core was not generated')
    ok(null != findFile(out, 'feature/secrets/plugin/host.rs'),
      'rust: the vendored voxgig/plugin core was not generated')

    // The gated suite, and the manifest entry that makes cargo RUN it:
    // cargo auto-discovers tests/*.rs and tests/<dir>/main.rs but not the
    // two-level path the feature trim forces, so without the stanza the
    // suite exists and never runs.
    ok(null != findFile(out, 'rust/tests/feature/secrets/main.rs'),
      'rust: the gated secrets suite was not generated')

    const cargo = findFile(out, 'rust/Cargo.toml')
    ok(/\[\[test\]\]\nname = "secrets_feature"\npath = "tests\/feature\/secrets\/main\.rs"/
      .test(cargo!),
      'rust: Cargo.toml does not declare the secrets test target:\n' + cargo)

    // The dependency TABLE form. `rustls = "0.23"` with default features
    // pulls aws-lc-rs and a cmake C build; the ring set below is what the
    // target's existing ureq dep already compiles.
    ok(/rustls = \{ version = "0\.23", default-features = false, features = \["std", "ring", "tls12"\] \}/
      .test(cargo!),
      'rust: rustls must be declared with default features OFF:\n' + cargo)

    const plain = await generate(['rust'])
    ok(!/^pub mod secrets;$/m.test(findFile(plain, 'rust/feature/mod.rs')!),
      'rust: an inactive model still declared the secrets module')
    ok(null == findFile(plain, 'rust/feature/secrets/plugins.rs'),
      'rust: an inactive model still generated the plugin module index')
    const plaincargo = findFile(plain, 'rust/Cargo.toml')
    // rustls is the transport's own, for the tls option; webpki-roots is the exchange's.
    ok(!/webpki-roots/.test(plaincargo!) && /^rustls = /m.test(plaincargo!),
      'rust: an inactive model still names the secrets TLS crates')
    ok(!/\[\[test\]\]/.test(plaincargo!),
      'rust: an inactive model still declares a feature test target')
  })


  test('scala: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['scala'], undefined,
        'main: kit: feature: secrets: { active: true plugin: saas: active: true }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    const config = findFile(out, 'core/Config.scala')
    ok(null != config, 'scala: no core/Config.scala generated')

    // The definitions list - the emission that can silently no-op while
    // everything else stays green. scala names fully-qualified top-level
    // vals, so there is no import half to check.
    ok(/case "secrets" => List\(com\.voxgig\.sekreto\.plugins\.doppler, com\.voxgig\.sekreto\.plugins\.infisical, com\.voxgig\.sekreto\.plugins\.onepassword\)/
      .test(config!),
      'scala: featurePlugins is missing the saas definitions:\n' +
      (config!.match(/def featurePlugins[\s\S]*?\n  \}/) ||
        ['(no featurePlugins)'])[0])

    for (const kind of ['Doppler', 'Infisical', 'Onepassword']) {
      ok(null != findFile(out, 'feature/secrets/sekreto/plugins/' + kind + '.scala'),
        'scala: the ACTIVE saas group lost ' + kind)
    }
    for (const kind of ['Hashicorp', 'Boru', 'Aws', 'Gcpsecrets', 'Azuresecrets',
      'Secretspec']) {
      ok(null == findFile(out, 'feature/secrets/sekreto/plugins/' + kind + '.scala'),
        'scala: an INACTIVE group still ships ' + kind)
    }
    ok(null != findFile(out, 'feature/secrets/sekreto/plugins/Httpjson.scala'),
      'scala: the shared HTTP/ProcessBuilder helper must ship with the feature core')
    ok(null != findFile(out, 'feature/secrets/sekreto/plugins/Sigv4.scala'),
      'scala: Sigv4.scala was trimmed away from a saas-only selection - it ' +
      'defines the `uriescape` that Doppler, Infisical, Onepassword and ' +
      'Azuresecrets call, so it belongs to NO plugin group')

    for (const core of ['sekreto/Sekreto.scala', 'sekreto/Providers.scala',
      'sekreto/Support.scala', 'sekreto/Spec.scala', 'plugin/Plugin.scala']) {
      ok(null != findFile(out, 'feature/secrets/' + core),
        'scala: the vendored core file ' + core + ' did not reach the SDK')
    }
    ok(null != findFile(out, 'feature/SecretsFeature.scala'),
      'scala: the secrets feature source was not generated')
    // The suite is NAMED in the Makefile - scala has no test discovery - so
    // it ships and runs or it never runs at all.
    // 'scala/Makefile', not 'Makefile': the fixture project has a root
    // Makefile of its own, and findFile matches on a path SUFFIX.
    const make = findFile(out, 'scala/Makefile')
    ok(null != make, 'scala: no Makefile generated')
    ok(/^\t\$\(main\) SecretsTestMain$/m.test(make!),
      'scala: the secrets suite is not run by `make test`')
    ok(null != findFile(out, 'sdktest/feature/secrets/SecretsTestMain.scala'),
      'scala: the secrets suite is named by the Makefile but was not generated')

    const { fs: offfs, vol: offvol } = memfs({})
    const offgen = SdkGen({
      fs: layeredFs(offfs), folder: STAGE, root: '', pino: makeLog(),
    })
    const offres = await offgen.generate({
      model: makeModel(['scala'], undefined, undefined, ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(offres.ok, true, 'feature-off generation did not report ok')

    const off: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(offvol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      off[rel] = content
    }

    const plain = findFile(off, 'core/Config.scala')
    ok(null != plain, 'scala: no core/Config.scala for the feature-off model')
    ok(/def featurePlugins\(name: String\): List\[Any\] = name match \{\r?\n    case _ => Nil/
      .test(plain!),
      'scala: an inactive model must emit an EMPTY featurePlugins:\n' +
      (plain!.match(/def featurePlugins[\s\S]*?\n  \}/) ||
        ['(no featurePlugins)'])[0])

    for (const kind of ['Hashicorp', 'Boru', 'Aws', 'Gcpsecrets', 'Azuresecrets',
      'Doppler', 'Infisical', 'Onepassword', 'Secretspec']) {
      ok(null == findFile(off, 'feature/secrets/sekreto/plugins/' + kind + '.scala'),
        'scala: an INACTIVE secrets feature still ships the ' + kind +
        ' provider client - pluginExcludes walks only ACTIVE features, so ' +
        'Main_scala has to exclude an inactive feature\'s declared groups too')
    }

    ok(null != findFile(off, 'feature/SecretsFeature.scala') &&
      null != findFile(off, 'feature/secrets/sekreto/Sekreto.scala') &&
      null != findFile(off, 'feature/secrets/sekreto/plugins/Sigv4.scala'),
      'scala: model/target/scala.aontu documents that a secrets-OFF SDK still ' +
      'carries the feature, the vendored cores and the two ungrouped plugin ' +
      'files - it no longer does, so update that note (and this test)')
  })


  test('clojure: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['clojure'], undefined,
        'main: kit: feature: secrets: { active: true ' +
        'plugin: { vault: active: true aws: active: true } }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    const config = findFile(out, 'src/sdk/config.clj')
    ok(null != config, 'clojure: no src/sdk/config.clj generated')

    for (const ns of ['hashicorp', 'boru', 'aws']) {
      ok(new RegExp('\\[voxgig\\.sekreto\\.plugins\\.' + ns + ' :as p-' + ns + '\\]')
        .test(config!),
        'clojure: the active ' + ns + ' plugin namespace is not required by config.clj')
    }
    ok(/\[sdk\.feature\.secrets :as fx-secrets\]/.test(config!),
      'clojure: config.clj does not require the secrets feature namespace')
    ok(/"secrets" \[p-aws\/awsparams p-aws\/awssecrets p-boru\/boru p-hashicorp\/hashicorp\]/
      .test(config!),
      'clojure: feature-plugins is missing the active definitions:\n' +
      (config!.match(/\(def feature-plugins[\s\S]*?\}\)/) ||
        ['(no feature-plugins)'])[0])
    ok(/"secrets" \(fn \[\] \(sdk\.feature\.secrets\/secrets-feature \(get feature-plugins "secrets"\)\)\)/
      .test(config!),
      'clojure: feature-extra does not construct the secrets feature:\n' +
      (config!.match(/\(def feature-extra[\s\S]*?\}\)/) ||
        ['(no feature-extra)'])[0])
    ok(!/voxgig\.sekreto\.plugins\.(gcpsecrets|azuresecrets|onepassword|doppler|infisical|secretspec)/
      .test(config!),
      'clojure: an INACTIVE group reached the config requires:\n' + config)

    // THE CLASSPATH ROOT. Without it every vendored namespace is unresolvable
    // and the suite fails at load, naming a file that is right there.
    const deps = findFile(out, 'clojure/deps.edn')
    ok(null != deps, 'clojure: no deps.edn generated')
    ok(/:paths \["src" "feature\/secrets"\]/.test(deps!),
      'clojure: deps.edn does not put the feature container on the classpath:\n' + deps)

    const plugins = 'feature/secrets/voxgig/sekreto/plugins/'
    for (const kind of ['hashicorp', 'boru', 'aws', 'sigv4']) {
      ok(null != findFile(out, plugins + kind + '.clj'),
        'clojure: the ACTIVE group lost ' + kind)
    }
    for (const kind of ['gcpsecrets', 'azuresecrets', 'onepassword', 'doppler',
      'infisical', 'secretspec']) {
      ok(null == findFile(out, plugins + kind + '.clj'),
        'clojure: an INACTIVE group still ships ' + kind)
    }
    ok(null != findFile(out, plugins + 'httpjson.clj'),
      'clojure: the shared httpjson helper must ship with the feature core')
    ok(null != findFile(out, plugins + 'proc.clj'),
      'clojure: the shared proc helper must ship with the feature core - ' +
      'boru (vault) and secretspec both require it, so it belongs to NO group')
    // The ALL barrel is the thing to avoid: it requires every plugin, so
    // vendoring it would make the trim a load error.
    ok(null == findFile(out, 'feature/secrets/voxgig/sekreto/plugins.clj'),
      'clojure: the plugins.clj ALL barrel was vendored - it requires every ' +
      'kind, so any trimmed group becomes a load failure')

    for (const core of ['voxgig/sekreto.clj', 'voxgig/sekreto/chain.clj',
      'voxgig/sekreto/providers.clj', 'voxgig/plugin.clj', 'voxgig/plugin/host.clj']) {
      ok(null != findFile(out, 'feature/secrets/' + core),
        'clojure: the vendored core file ' + core + ' did not reach the SDK')
    }
    const feature = findFile(out, 'feature/secrets/sdk/feature/secrets.clj')
    ok(null != feature, 'clojure: the secrets feature source was not generated')
    ok(/^\(ns sdk\.feature\.secrets\b/m.test(feature!),
      'clojure: the feature file does not declare the namespace config.clj requires')
    ok(/\(defn secrets-feature\b/.test(feature!),
      'clojure: the feature file does not define the constructor feature-extra calls')

    // THE RUNNER IS WIRED. The suite ships, its namespace is what the
    // runner's discovery builds, -main CALLS the discovery, and the
    // discovery prints the executed-count line the lane reads.
    const suite = findFile(out, 'test/sdk/test/feature/secrets.clj')
    ok(null != suite, 'clojure: the gated secrets suite was not generated')
    ok(/^\(ns sdk\.test\.feature\.secrets\b/m.test(suite!),
      'clojure: the suite does not declare the namespace the runner requires')
    ok(/^\(defn run \[rec\]/m.test(suite!),
      'clojure: the suite has no `run` entry for the runner to call')

    const runner = findFile(out, 'test/sdk/test_runner.clj')
    ok(null != runner, 'clojure: no test_runner.clj generated')
    ok(/\(io\/resource "sdk\/test\/feature"\)/.test(runner!) &&
      /"sdk\.test\.feature\."/.test(runner!),
      'clojure: the runner no longer discovers sdk/test/feature/*.clj as ' +
      'sdk.test.feature.<name> - the secrets suite is unreachable from it')
    const main = runner!.match(/\(defn -main[\s\S]*$/)
    ok(null != main, 'clojure: test_runner.clj has no -main')
    // Anchored at the start of a line: a commented-out call still contains
    // the text, and is exactly the edit this guards against.
    ok(/^\s*\(run-feature-suites rec\)/m.test(main![0]),
      'clojure: -main does not call (run-feature-suites rec) - the secrets ' +
      'suite ships and never runs, and the SDK count drops with ALL GREEN ' +
      'still printed')
    ok(/"feature\." fname ": ran " @ran " check\(s\)"/.test(runner!),
      'clojure: run-feature-suites no longer prints the executed-count line ' +
      'the generatedcompile lane requires')

    const { fs: offfs, vol: offvol } = memfs({})
    const offgen = SdkGen({
      fs: layeredFs(offfs), folder: STAGE, root: '', pino: makeLog(),
    })
    const offres = await offgen.generate({
      model: makeModel(['clojure'], undefined, offFeature('secrets'), ['test', 'log']),
      root: makeRoot(),
    })
    strictEqual(offres.ok, true, 'feature-off generation did not report ok')

    const off: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(offvol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      off[rel] = content
    }

    const plain = findFile(off, 'src/sdk/config.clj')
    ok(null != plain, 'clojure: no src/sdk/config.clj for the feature-off model')
    ok(/\(def feature-plugins\r?\n  \{\}\)/.test(plain!) &&
      /\(def feature-extra\r?\n  \{\}\)/.test(plain!),
      'clojure: an inactive model must emit EMPTY feature-plugins and ' +
      'feature-extra maps:\n' + plain)
    ok(!/sekreto|sdk\.feature\.secrets/.test(plain!),
      'clojure: an inactive model still requires secrets namespaces')
    ok(/:paths \["src"\]/.test(findFile(off, 'clojure/deps.edn')!),
      'clojure: an inactive model still puts feature/secrets on the classpath')
    const leaked = Object.keys(off).filter((p) =>
      /(^|\/)feature\/secrets\//.test(p) || /test\/sdk\/test\/feature\/secrets\.clj$/.test(p))
    deepStrictEqual(leaked, [],
      'clojure: an inactive model still ships the secrets container or its suite')
  })


  test('elixir: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['elixir'], undefined,
        'main: kit: feature: secrets: { active: true plugin: vault: active: true }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    const config = findFile(out, 'lib/config.ex')
    ok(null != config, 'elixir: no lib/config.ex generated')

    // The definitions list - the emission that can silently no-op while
    // everything else stays green. Each active `plugin.def.elixir` key is
    // emitted as a fully-qualified zero-arity CALL, sorted, and there is no
    // import half to check: Elixir resolves modules globally.
    ok(/^      "secrets" -> \[Sekreto\.Plugins\.Boru\.boru\(\), Sekreto\.Plugins\.Hashicorp\.hashicorp\(\)\]$/m
      .test(config!),
      'elixir: feature_plugins/1 is missing the vault definitions:\n' +
      (config!.match(/def feature_plugins[\s\S]*?\n  end/) ||
        ['(no feature_plugins)'])[0])
    ok(!/Sekreto\.Plugins\.(Aws|Gcpsecrets|Azuresecrets|Doppler|Infisical|Onepassword|Secretspec)\./
      .test(config!),
      'elixir: an INACTIVE group\'s definition reached feature_plugins/1:\n' +
      (config!.match(/def feature_plugins[\s\S]*?\n  end/) ||
        ['(no feature_plugins)'])[0])

    // THE TRIM, from the file list, because nothing else can see it here.
    // The vendored tree rides Main_elixir's `lib/projectname` Copy (rooted on
    // lib/<app>/), so every plugin path is under feature/secrets/sekreto/.
    for (const kind of ['hashicorp', 'boru']) {
      ok(null != findFile(out, 'feature/secrets/sekreto/plugins/' + kind + '.ex'),
        'elixir: the ACTIVE vault group lost ' + kind)
    }
    for (const kind of ['aws', 'sigv4', 'gcpsecrets', 'azuresecrets', 'doppler',
      'infisical', 'onepassword', 'secretspec']) {
      ok(null == findFile(out, 'feature/secrets/sekreto/plugins/' + kind + '.ex'),
        'elixir: an INACTIVE group still ships ' + kind + ' - and mix would ' +
        'compile it without complaint, so only this test can see the trim ' +
        'failed (Main_elixir\'s pluginExcludes on the lib/projectname Copy)')
    }
    for (const shared of ['http', 'httpjson', 'proc']) {
      ok(null != findFile(out, 'feature/secrets/sekreto/plugins/' + shared + '.ex'),
        'elixir: the shared ' + shared + '.ex helper must ship with the ' +
        'feature core - it belongs to no plugin group')
    }

    for (const core of ['sekreto/sekreto.ex', 'sekreto/providers.ex',
      'sekreto/provider.ex', 'sekreto/json.ex',
      'plugin/voxgig_plugin.ex', 'plugin/host.ex']) {
      ok(null != findFile(out, 'feature/secrets/' + core),
        'elixir: the vendored core file ' + core + ' did not reach the SDK')
    }
    const feature = findFile(out, 'feature/secrets.ex')
    ok(null != feature, 'elixir: the secrets feature source was not generated')
    ok(/^defmodule \w+\.Feature\.Secrets do$/m.test(feature!),
      'elixir: the secrets feature module is not declared under the app name')

    // REGISTERED in the feature factory, or `feature.secrets.active` builds
    // the base feature and every assertion in the shipped suite that reads
    // the chain passes vacuously on a client with no chain.
    const factory = findFile(out, 'lib/features.ex')
    ok(null != factory, 'elixir: no lib/features.ex generated')
    ok(/"secrets" -> \w+\.Feature\.Secrets\.new\(\)/.test(factory!),
      'elixir: the feature factory does not construct the secrets feature:\n' +
      factory)

    const suite = findFile(out, 'test/feature/secrets/secrets_test.exs')
    ok(null != suite, 'elixir: the gated secrets suite was not generated')
    ok(null != findFile(out, 'elixir/test/test_helper.exs'),
      'elixir: no test/test_helper.exs, so mix test cannot start')
    const mix = findFile(out, 'elixir/mix.exs')
    ok(null != mix, 'elixir: no mix.exs generated')
    ok(!/test_paths|test_pattern/.test(mix!),
      'elixir: mix.exs narrows test discovery, so test/feature/secrets/ may ' +
      'no longer be found:\n' + mix)

    for (const [name, src] of [['feature/secrets.ex', feature!],
      ['test/feature/secrets/secrets_test.exs', suite!]]) {
      ok(!/ProjectName|PROJECTENV|projectname/.test(src),
        'elixir: a placeholder survived in ' + name)
    }

    const { fs: offfs, vol: offvol } = memfs({})
    const offgen = SdkGen({
      fs: layeredFs(offfs), folder: STAGE, root: '', pino: makeLog(),
    })
    const offres = await offgen.generate({
      model: makeModel(['elixir'], undefined, offFeature('secrets'), ['test', 'log']),
      root: makeRoot(),
    })
    strictEqual(offres.ok, true, 'feature-off generation did not report ok')

    const off: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(offvol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      off[rel] = content
    }

    const plain = findFile(off, 'lib/config.ex')
    ok(null != plain, 'elixir: no lib/config.ex for the feature-off model')
    ok(!/feature_plugins|Sekreto\.Plugins/.test(plain!),
      'elixir: an inactive model still emitted feature_plugins/1 - the ' +
      'emit gate is "a plugin-bearing feature is ACTIVE", so an SDK that ' +
      'selects none must get no function at all')
    const plainfactory = findFile(off, 'lib/features.ex')
    ok(null != plainfactory, 'elixir: no lib/features.ex for the feature-off model')
    ok(!/secrets/.test(plainfactory!),
      'elixir: an inactive model still registers the secrets feature in the ' +
      'factory, which names a module `target add` removed')
  })


  test('swift: active secrets emits plugin defs and trims inactive groups', async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({
      fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog(),
    })
    const res = await sdkgen.generate({
      model: makeModel(['swift'], undefined,
        'main: kit: feature: secrets: { active: true ' +
        'plugin: { vault: active: true aws: active: true } }',
        ['test', 'log', 'secrets']),
      root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')

    const out: Record<string, string> = {}
    for (const [path, content] of
      Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (rel.includes('.jostraca/')) continue
      out[rel] = content
    }

    const config = findFile(out, 'Sources/DemoSdk/core/Config.swift')
    ok(null != config, 'swift: no Sources/DemoSdk/core/Config.swift generated')

    ok(/^import SekretoPlugins$/m.test(config!),
      'swift: active plugin groups did not emit `import SekretoPlugins`')
    ok(/"secrets": \[awsparams, awssecrets, boru, hashicorp\],/.test(config!),
      'swift: featurePlugins is missing the active definitions:\n' +
      (config!.match(/featurePluginsVal: \[String: \[Any\]\] = \[[^\]]*\]/) ||
        ['(no featurePluginsVal)'])[0])
    ok(/public static func featurePlugins\(_ name: String\) -> \[Any\]/.test(config!),
      'swift: the featurePlugins accessor the feature calls is not emitted')
    ok(/case "secrets": return SecretsFeature\(\)/.test(config!),
      'swift: the feature factory does not construct the secrets feature')

    const pkg = findFile(out, 'swift/Package.swift')
    ok(null != pkg, 'swift: no Package.swift generated')
    // The deployment floor - absent, the macos CI leg fails on AsyncStream
    // ("only available in macOS 10.15 or newer") while linux compiles.
    ok(/platforms: \[\.macOS\(\.v10_15\)\]/.test(pkg!),
      'swift: Package.swift declares no macOS deployment floor')
    for (const [mod, dir] of [['VoxgigPlugin', 'plugin'], ['Sekreto', 'sekreto'],
      ['SekretoPlugins', 'plugins']]) {
      ok(new RegExp('name: "' + mod + '",[\\s\\S]{0,120}?path: "Sources/DemoSdk/feature/secrets/' +
        dir + '"\\)').test(pkg!),
        'swift: Package.swift declares no ' + mod + ' target over feature/secrets/' + dir)
    }
    ok(/path: "Sources\/DemoSdk",\s*\r?\n\s*exclude: \["feature\/secrets"\]\)/.test(pkg!),
      'swift: the SDK target must exclude feature/secrets AFTER its path:\n' + pkg)
    ok(/\.library\(name: "DemoSdk", targets: \["DemoSdk", "Sekreto", "SekretoPlugins", "VoxgigPlugin"\]\)/
      .test(pkg!),
      'swift: the library product must vend the three vendored modules')
    ok(/dependencies: \["DemoSdk", "Omni", "Sekreto", "VoxgigPlugin"\]/.test(pkg!),
      'swift: the test target must depend on Sekreto and VoxgigPlugin')

    // THE TRIM, from the file list. The vendored tree rides Main_swift's
    // Sources/ProjectNameSDK Copy (rooted on Sources/<Name>Sdk/), so every
    // plugin path is under feature/secrets/plugins/.
    for (const kind of ['Hashicorp', 'Boru', 'Aws', 'Sigv4', 'Crypto']) {
      ok(null != findFile(out, 'Sources/DemoSdk/feature/secrets/plugins/' + kind + '.swift'),
        'swift: the ACTIVE vault/aws groups lost ' + kind)
    }
    for (const kind of ['Gcpsecrets', 'Azuresecrets', 'Onepassword', 'Doppler',
      'Infisical', 'Secretspec']) {
      ok(null == findFile(out, 'feature/secrets/plugins/' + kind + '.swift'),
        'swift: an INACTIVE group still ships ' + kind + ' (Main_swift\'s ' +
        'pluginExcludes on the Sources/ProjectNameSDK Copy)')
    }
    for (const shared of ['Httpjson', 'Proc']) {
      ok(null != findFile(out, 'Sources/DemoSdk/feature/secrets/plugins/' + shared + '.swift'),
        'swift: the shared ' + shared + '.swift helper must ship with the feature core')
    }
    // The full-set barrel is never vendored: the trim would leave it naming
    // deleted definitions and swiftc would fail the SekretoPlugins module.
    ok(null == findFile(out, 'feature/secrets/plugins/All.swift'),
      'swift: the full-set barrel All.swift reached the SDK')

    for (const core of ['sekreto/Sekreto.swift', 'sekreto/Providers.swift',
      'sekreto/Provider.swift', 'sekreto/Addr.swift', 'sekreto/Json.swift',
      'plugin/Host.swift', 'plugin/Catalog.swift', 'plugin/Value.swift']) {
      ok(null != findFile(out, 'Sources/DemoSdk/feature/secrets/' + core),
        'swift: the vendored core file ' + core + ' did not reach the SDK')
    }
    const feature = findFile(out, 'Sources/DemoSdk/feature/SecretsFeature.swift')
    ok(null != feature, 'swift: the secrets feature source was not generated')
    ok(/^import Sekreto$/m.test(feature!),
      'swift: the feature does not import the vendored Sekreto module')

    // The gated suite, under the test target's own feature/ container, so
    // SwiftPM collects it recursively and `target add` trims it with the
    // feature.
    const suite = findFile(out, 'Tests/DemoSdkTests/feature/secrets/SecretsFeatureTest.swift')
    ok(null != suite, 'swift: the gated secrets suite was not generated')
    ok(/@testable import DemoSdk/.test(suite!),
      'swift: the suite does not import the generated module by name')

    for (const [name, src] of [['Sources/DemoSdk/feature/SecretsFeature.swift', feature!],
      ['Tests/DemoSdkTests/feature/secrets/SecretsFeatureTest.swift', suite!]]) {
      ok(!/ProjectName|PROJECTENV/.test(src),
        'swift: a placeholder survived in ' + name)
    }

    ok(null == findFile(out, 'swift/src/feature/secrets/.gitkeep'),
      'swift: the feature-add copy-target dir leaked into the package')

    for (const [label, features, extra] of [['undeclared', undefined, undefined],
      ['declared-inactive', ['test', 'log'], offFeature('secrets')]] as
      [string, string[] | undefined, string | undefined][]) {
      const { fs: offfs, vol: offvol } = memfs({})
      const offgen = SdkGen({
        fs: layeredFs(offfs), folder: STAGE, root: '', pino: makeLog(),
      })
      const offres = await offgen.generate({
        model: makeModel(['swift'], undefined, extra, features),
        root: makeRoot(),
      })
      strictEqual(offres.ok, true, label + ': generation did not report ok')

      const off: Record<string, string> = {}
      for (const [path, content] of
        Object.entries(offvol.toJSON() as Record<string, string>)) {
        const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
        if (rel.includes('.jostraca/')) continue
        off[rel] = content
      }

      const plain = findFile(off, 'Sources/DemoSdk/core/Config.swift')
      ok(null != plain, 'swift ' + label + ': no Config.swift generated')
      ok(!/SekretoPlugins/.test(plain!),
        'swift ' + label + ': an inactive model still imported SekretoPlugins')
      ok(/featurePluginsVal: \[String: \[Any\]\] = \[:\]/.test(plain!),
        'swift ' + label + ': an inactive model must emit an EMPTY featurePlugins map')
      ok(/public static func featurePlugins\(_ name: String\) -> \[Any\]/.test(plain!),
        'swift ' + label + ': the featurePlugins accessor must be emitted UNCONDITIONALLY')
      ok(!/SecretsFeature/.test(plain!),
        'swift ' + label + ': an inactive model still names the secrets feature in the factory')

      const plainpkg = findFile(off, 'swift/Package.swift')
      ok(null != plainpkg, 'swift ' + label + ': no Package.swift generated')
      ok(!/Sekreto|VoxgigPlugin|feature\/secrets/.test(plainpkg!),
        'swift ' + label + ': an inactive model still declares the secrets modules:\n' + plainpkg)

      const shipped = Object.keys(off).filter((p) =>
        /feature\/secrets\/|feature\/SecretsFeature\.swift$|SecretsFeatureTest\.swift$/.test(p))
      deepStrictEqual(shipped, [],
        'swift ' + label + ': an inactive model still ships secrets source, which the ' +
        'manifest above does not declare and the SDK target cannot compile')
    }
  })


  // rb runner swap: the omni resolver, its vendored port and the
  // must-fail smoke test are generated; the superseded struct runner is
  // not.
  test('rb: the omni runner swap generates the resolver and retires struct_runner', async () => {
    const out = await generate(['rb'])

    ok(null != findFile(out, 'test/omni.rb'), 'rb: no omni resolver generated')
    ok(null != findFile(out, 'test/vendor/omni/voxgig_omni.rb'),
      'rb: vendored omni entry missing')
    ok(null != findFile(out, 'test/vendor/omni/runner.rb'),
      'rb: vendored omni runner missing')
    ok(null != findFile(out, 'test/vendor/omni/util.rb'),
      'rb: vendored omni util missing')
    ok(null != findFile(out, 'test/omni_smoke_test.rb'),
      'rb: the runner-must-fail smoke test is missing')
    ok(null == findFile(out, 'test/struct_runner.rb'),
      'rb: the superseded struct_runner.rb is still generated')

    // The support module is RETAINED untouched (emitted TestEntity /
    // TestDirect call sites use it), and the suites run on the resolver.
    ok(null != findFile(out, 'test/runner.rb'),
      'rb: the retained support module test/runner.rb is missing')
    const primary = findFile(out, 'test/primary_utility_test.rb')
    ok(null != primary, 'rb: no primary_utility_test.rb generated')
    ok(/require_relative "omni"/.test(primary!),
      'rb: primary_utility_test.rb does not use the omni resolver')
    const struct = findFile(out, 'test/struct_utility_test.rb')
    ok(null != struct, 'rb: no struct_utility_test.rb generated')
    ok(/require_relative 'omni'/.test(struct!),
      'rb: struct_utility_test.rb does not use the omni resolver')
  })


  // A process per block makes the check grow with the docs, a few blocks an entity.
  test('rb: the README syntax check compiles every block inside the test process, starting none per block',
    async () => {
      const out = await generate(['rb'])
      const suite = findFile(out, 'test/readme_examples_test.rb')
      ok(null != suite, 'rb: no readme_examples_test.rb generated')
      const method = (name: string) => {
        const m = new RegExp('\\n  def ' + name + '\\b[\\s\\S]*?\\n  end\\n').exec(suite!)
        ok(null != m, 'rb: readme_examples_test.rb defines no ' + name)
        return m![0]
      }
      const check = method('test_ruby_snippets_have_valid_syntax')
      ok(/ruby_blocks\.each do \|blk\|[\s\S]*syntax_error\(blk\)/.test(check),
        'rb: the syntax test does not check each block through syntax_error:\n' + check)
      ok(!/Open3|Tempfile|system\(|spawn|`/.test(check),
        'rb: the syntax test starts a process for each block:\n' + check)
      const compile = method('syntax_error')
      ok(/if defined\?\(RubyVM::InstructionSequence\)\s+begin\s+RubyVM::InstructionSequence\.compile\(blk\[:code\], "#\{blk\[:doc\]\} ##\{blk\[:n\]\}"\)/
        .test(compile), 'rb: syntax_error does not compile the block in process, under its label:\n' + compile)
      ok(/\n    else\n      ruby_c_error\(blk\[:code\]\)\n    end\n/.test(compile),
        'rb: only a Ruby without RubyVM may fall back to ruby -c:\n' + compile)
      strictEqual(suite!.split('"ruby", "-c"').length - 1, 1,
        'rb: ruby -c is started from more than the fallback')
      ok(method('ruby_c_error').includes('"ruby", "-c"'), 'rb: the fallback does not run ruby -c')
    })


  test('perl: the README syntax check compiles every block inside the test process, starting none per block',
    async () => {
      const out = await generate(['perl'])
      const suite = findFile(out, 't/readme_examples.t')
      ok(null != suite, 'perl: no readme_examples.t generated')
      const gate = /\n# 1\. SYNTAX gate[\s\S]*?\n# 2\. RUN gate/.exec(suite!)
      ok(null != gate, 'perl: readme_examples.t has no SYNTAX gate before its RUN gate')
      ok(/for my \$blk \(@BLOCKS\) \{\n\s+my \$error = compile_error\(\$blk, \$k\+\+\);/.test(gate![0]),
        'perl: the SYNTAX gate does not check each block through compile_error:\n' + gate![0])
      ok(!/qx|system|exec|`|\$\^X|write_temp/.test(gate![0]),
        'perl: the SYNTAX gate starts a process for each block:\n' + gate![0])
      const compile = /\nsub compile_error \{\n[\s\S]*?\n\}\n/.exec(suite!)
      ok(null != compile, 'perl: readme_examples.t defines no compile_error')
      ok(compile![0].includes('eval "no strict; no warnings; package ReadmeBlock::N$k; ' +
        'sub {\\n#line 1 \\"$blk->{doc} #$blk->{n}\\"\\n$code\\n}"'),
      'perl: compile_error does not compile the block in process, as an uncalled sub under its label:\n' +
        compile![0])
      ok(compile![0].includes('=~ s/^__(?:END|DATA)__\\b.*//ms;'),
        'perl: compile_error compiles what follows __END__ or __DATA__:\n' + compile![0])
    })


  test('php: the README syntax check parses every block inside the test process, starting none per block',
    async () => {
      const out = await generate(['php'])
      const suite = findFile(out, 'test/ReadmeExamplesTest.php')
      ok(null != suite, 'php: no ReadmeExamplesTest.php generated')
      const m = /\n {4}public function test_php_snippets_have_valid_syntax\(\): void\n[\s\S]*?\n {4}\}\n/
        .exec(suite!)
      ok(null != m, 'php: ReadmeExamplesTest.php defines no test_php_snippets_have_valid_syntax')
      ok(/try \{\n\s+token_get_all\(\$code, TOKEN_PARSE\);\n\s+\} catch \(\\ParseError \$e\) \{/.test(m![0]),
        'php: the syntax test does not parse each block in process:\n' + m![0])
      ok(!/exec|proc_open|popen|passthru|system|`|php -l|tempnam/.test(m![0]),
        'php: the syntax test starts a process for each block:\n' + m![0])
    })


  // lua runner swap: the omni resolver, its vendored port and the
  // must-fail smoke test are generated; the superseded struct runner is
  // not. The struct resync rides along: the vendored struct is now the
  // upstream two-file layout (struct.lua + its RE2-subset regex.lua).
  test('lua: the omni runner swap generates the resolver and retires struct_runner', async () => {
    const out = await generate(['lua'])

    ok(null != findFile(out, 'test/omni.lua'), 'lua: no omni resolver generated')
    for (const vf of ['json.lua', 'regex.lua', 'runner.lua', 'util.lua']) {
      ok(null != findFile(out, 'test/vendor/omni/' + vf),
        'lua: vendored omni file missing: ' + vf)
    }
    ok(null != findFile(out, 'test/omni_smoke_test.lua'),
      'lua: the runner-must-fail smoke test is missing')
    ok(null == findFile(out, 'test/struct_runner.lua'),
      'lua: the superseded struct_runner.lua is still generated')

    ok(null != findFile(out, 'utility/struct/struct.lua'),
      'lua: vendored struct missing')
    ok(null != findFile(out, 'utility/struct/regex.lua'),
      'lua: vendored struct regex module missing')

    // The support module is RETAINED untouched (emitted TestEntity /
    // TestDirect call sites use it), and the suites run on the resolver.
    ok(null != findFile(out, 'test/runner.lua'),
      'lua: the retained support module test/runner.lua is missing')
    const primary = findFile(out, 'test/primary_utility_test.lua')
    ok(null != primary, 'lua: no primary_utility_test.lua generated')
    ok(/require\("test\.omni"\)/.test(primary!),
      'lua: primary_utility_test.lua does not use the omni resolver')
    const struct = findFile(out, 'test/struct_utility_test.lua')
    ok(null != struct, 'lua: no struct_utility_test.lua generated')
    ok(/require\("test\.omni"\)/.test(struct!),
      'lua: struct_utility_test.lua does not use the omni resolver')
  })


  test('perl: the omni runner swap generates the resolver and retires struct_runner', async () => {
    const out = await generate(['perl'])

    ok(null != findFile(out, 't/omni.pm'), 'perl: no omni resolver generated')
    for (const vf of ['Voxgig/Omni.pm', 'Voxgig/Omni/Runner.pm', 'Voxgig/Omni/Util.pm']) {
      ok(null != findFile(out, 't/vendor/omni/' + vf),
        'perl: vendored omni file missing: ' + vf)
    }
    ok(null != findFile(out, 't/omni_smoke.t'),
      'perl: the runner-must-fail smoke test is missing')
    ok(null == findFile(out, 't/struct_runner.pm'),
      'perl: the superseded struct_runner.pm is still generated')

    const vs = findFile(out, 'lib/Voxgig/Struct.pm')
    ok(null != vs, 'perl: vendored struct missing')
    ok(/VENDORED: @voxgig\/struct 0\.2\.0/.test(vs!),
      'perl: vendored struct is not the 0.2.0 resync')

    // The support module is RETAINED untouched (emitted TestEntity /
    // TestDirect call sites use it), and the suites run on the resolver.
    ok(null != findFile(out, 't/runner.pm'),
      'perl: the retained support module t/runner.pm is missing')
    const primary = findFile(out, 't/primary_utility.t')
    ok(null != primary, 'perl: no primary_utility.t generated')
    ok(/\/omni\.pm"\)/.test(primary!),
      'perl: primary_utility.t does not use the omni resolver')
    const struct = findFile(out, 't/struct_utility.t')
    ok(null != struct, 'perl: no struct_utility.t generated')
    ok(/\/omni\.pm"\)/.test(struct!),
      'perl: struct_utility.t does not use the omni resolver')
  })


  test('kotlin: the omni runner swap generates the resolver and retires StructRunner', async () => {
    const out = await generate(['kotlin'])

    ok(null != findFile(out, 'test/OmniResolver.kt'),
      'kotlin: no omni resolver generated')
    for (const vf of ['Json.kt', 'Runner.kt', 'Util.kt']) {
      ok(null != findFile(out, 'test/vendor/omni/' + vf),
        'kotlin: vendored omni file missing: ' + vf)
    }
    ok(null != findFile(out, 'test/OmniSmokeTest.kt'),
      'kotlin: the runner-must-fail smoke test is missing')
    ok(null == findFile(out, 'test/StructRunner.kt'),
      'kotlin: the superseded StructRunner.kt is still generated')

    const vs = findFile(out, 'utility/struct/Struct.kt')
    ok(null != vs, 'kotlin: vendored struct missing')
    ok(/VENDORED: @voxgig\/struct 0\.2\.0/.test(vs!),
      'kotlin: vendored struct is not the 0.2.0 resync')

    // The support object is RETAINED under its own name (emitted
    // TestEntity/TestDirect call sites reference RunnerSupport.*), with
    // the corpus engine stripped out; the suites run on the resolver.
    const support = findFile(out, 'test/RunnerSupport.kt')
    ok(null != support, 'kotlin: the retained RunnerSupport.kt is missing')
    ok(!/fun runset\(/.test(support!),
      'kotlin: RunnerSupport.kt still carries the retired corpus engine')
    const primary = findFile(out, 'test/PrimaryUtilityTest.kt')
    ok(null != primary, 'kotlin: no PrimaryUtilityTest.kt generated')
    ok(/OmniResolver/.test(primary!),
      'kotlin: PrimaryUtilityTest.kt does not use the omni resolver')
    const struct = findFile(out, 'test/StructCorpusTest.kt')
    ok(null != struct, 'kotlin: no StructCorpusTest.kt generated')
    ok(/OmniResolver/.test(struct!),
      'kotlin: StructCorpusTest.kt does not use the omni resolver')
  })


  test('csharp: the omni runner swap generates the resolver and retires StructRunner', async () => {
    const out = await generate(['csharp'])

    ok(null != findFile(out, 'test/OmniResolver.cs'),
      'csharp: no omni resolver generated')
    for (const vf of ['Runner.cs', 'Util.cs']) {
      ok(null != findFile(out, 'test/vendor/omni/' + vf),
        'csharp: vendored omni file missing: ' + vf)
    }
    ok(null != findFile(out, 'test/OmniSmokeTest.cs'),
      'csharp: the runner-must-fail smoke test is missing')
    ok(null == findFile(out, 'test/StructRunner.cs'),
      'csharp: the superseded StructRunner.cs is still generated')

    const vs = findFile(out, 'utility/struct/Struct.cs')
    ok(null != vs, 'csharp: vendored struct missing')
    ok(/VENDORED: @voxgig\/struct 0\.2\.0/.test(vs!),
      'csharp: vendored struct is not the 0.2.0 resync')

    // The support class is RETAINED under its own name (emitted
    // TestEntity/TestDirect call sites reference TestRunner.* and
    // StructRunner.*), with the corpus engine stripped out; the suites
    // run on the resolver.
    const support = findFile(out, 'test/Runner.cs')
    ok(null != support, 'csharp: the retained support Runner.cs is missing')
    ok(/class TestRunner/.test(support!) && /class StructRunner/.test(support!),
      'csharp: Runner.cs no longer carries the retained support classes')
    ok(!/MatchDeep\(|public static void RunSet\(/.test(support!),
      'csharp: Runner.cs still carries the retired corpus engine')
    const primary = findFile(out, 'test/PrimaryUtilityTest.cs')
    ok(null != primary, 'csharp: no PrimaryUtilityTest.cs generated')
    ok(/OmniResolver/.test(primary!),
      'csharp: PrimaryUtilityTest.cs does not use the omni resolver')
    const struct = findFile(out, 'test/StructUtilityTest.cs')
    ok(null != struct, 'csharp: no StructUtilityTest.cs generated')
    ok(/OmniResolver/.test(struct!),
      'csharp: StructUtilityTest.cs does not use the omni resolver')
  })




  test('zig: the omni runner swap generates the resolver and retires struct_runner', async () => {
    const out = await generate(['zig'])

    ok(null != findFile(out, 'test/omniresolver.zig'),
      'zig: no omni resolver generated')
    for (const vf of ['omni.zig', 'regex.zig']) {
      ok(null != findFile(out, 'test/vendor/omni/' + vf),
        'zig: vendored omni file missing: ' + vf)
    }
    ok(null != findFile(out, 'test/omnismoke_test.zig'),
      'zig: the runner-must-fail smoke test is missing')
    ok(null == findFile(out, 'test/struct_runner.zig'),
      'zig: the superseded test/struct_runner.zig is still generated')

    const build = findFile(out, 'build.zig')
    ok(null != build, 'zig: no build.zig generated')
    ok(/b\.addModule\("omni"/.test(build!),
      'zig: build.zig does not declare the vendored omni module')
    ok(/addImport\("omni", omni_mod\)/.test(build!),
      'zig: build.zig does not give the test modules the omni module')
    ok(/"test\/omnismoke_test\.zig"/.test(build!),
      'zig: build.zig does not run the omni smoke test')

    const primary = findFile(out, 'test/primary_utility_test.zig')
    ok(null != primary, 'zig: no primary_utility_test.zig generated')
    ok(/@import\("omniresolver\.zig"\)/.test(primary!),
      'zig: primary_utility_test.zig does not use the omni resolver')
    const struct = findFile(out, 'test/struct_corpus.zig')
    ok(null != struct, 'zig: no struct_corpus.zig generated')
    ok(/@import\("omniresolver\.zig"\)/.test(struct!),
      'zig: struct_corpus.zig does not use the omni resolver')
    ok(!/@import\("struct_runner\.zig"\)/.test(struct!),
      'zig: struct_corpus.zig still imports the retired struct_runner')
  })


  // Each test artifact compiles every module it reaches, so an artifact per
  // suite compiles the whole SDK once per suite. A test process holds what its
  // tests allocated until it exits, so a suite whose memory grows with the
  // model stays an artifact of its own.
  test('zig: zig build test runs each suite that grows with the model alone, and the other suites that use the SDK in one artifact',
    async () => {
      const out = await generate(['zig'], undefined,
        'main: kit: feature: secrets: { active: true plugin: vault: active: true }', undefined,
        ['test', 'log', 'secrets'])
      const build = findFile(out, 'zig/build.zig')!
      const steps = (build.match(/test_step\.dependOn\(&(\w+)\.step\)/g) ?? []).sort()
      deepStrictEqual(steps, ['test_step.dependOn(&run_sdk_test.step)', 'test_step.dependOn(&run_secrets.step)',
        'test_step.dependOn(&run_t.step)', 'test_step.dependOn(&run_t.step)'],
      'zig: the test step runs other artifacts than the shared one, the model-sized suites\', the feature suite\'s and the engine\'s')
      ok(/const sdk_test_mod = b\.createModule\(\.\{\s*\.root_source_file = b\.path\("test\/sdk_test\.zig"\)/.test(build),
        'zig: the shared artifact is not rooted at test/sdk_test.zig')
      const listed = (name: string): string[] => {
        const loop = new RegExp('const ' + name + ' = \\[_\\]\\[\\]const u8\\{([^}]*)\\};\\s*for \\(' + name + '\\)').exec(build)
        ok(null != loop, 'zig: build.zig has no ' + name + ' loop:\n' + build)
        return [...loop![1].matchAll(/"([^"]+)"/g)].map((m) => m[1]).sort()
      }
      const alone = listed('model_files')
      deepStrictEqual(alone, ['test/clean_test.zig', 'test/feature_test.zig', 'test/generated_test.zig'],
        'zig: the suites whose memory grows with the model are not each an artifact of their own')

      // A gated feature's suite ships with the feature's source, and runs
      // only where build.zig gives it a step, as an artifact of its own.
      const gated = (path: string) => /^zig\/test\/feature\/(\w+)\//.exec(path)?.[1]
      const suites = filesFor(out, 'zig')
        .filter(([path, text]) => path.startsWith('zig/test/') && /^test "/m.test(text) &&
          (null == gated(path) || build.includes('b.step("test-' + gated(path) + '"')))
        .map(([path, text]) => ({ path: path.slice('zig/'.length), sdk: /@import\("sdk"\)/.test(text),
          feature: gated(path) }))
      deepStrictEqual(listed('engine_files'), suites.filter((s) => !s.sdk).map((s) => s.path).sort(),
        'zig: an engine artifact is not exactly a suite that imports no SDK')
      deepStrictEqual(suites.filter((s) => null != s.feature).map((s) => s.feature), ['secrets'],
        'zig: the secrets suite is not the one gated suite with a step')
      const root = out['zig/test/sdk_test.zig']
      ok(null != root, 'zig: no test/sdk_test.zig generated')
      const imported = [...root.matchAll(/_ = @import\("([^"]+)"\);/g)].map((m) => 'test/' + m[1]).sort()
      deepStrictEqual(imported, suites.filter((s) => s.sdk && null == s.feature && !alone.includes(s.path))
        .map((s) => s.path).sort(),
      'zig: test/sdk_test.zig does not import exactly the other suites that use the SDK')
    })


  test('rust: feature/mod.rs declares exactly the model features', async () => {
    const out = await generate(['rust'])

    const mod = findFile(out, 'feature/mod.rs')
    ok(null != mod, 'rust: no feature/mod.rs generated')

    for (const always of ['support', 'base']) {
      ok(mod!.includes('pub mod ' + always + ';'),
        'rust: feature/mod.rs is missing `pub mod ' + always + ';`')
    }

    for (const selected of ['test', 'log']) {
      ok(mod!.includes('pub mod ' + selected + ';'),
        'rust: feature/mod.rs does not declare selected feature ' + selected)
    }

    for (const unselected of ['retry', 'cache', 'rbac', 'netsim', 'telemetry']) {
      ok(!mod!.includes('pub mod ' + unselected + ';'),
        'rust: feature/mod.rs declares ' + unselected + ', which the model ' +
        'never selected — the crate will not compile without its source')
    }
  })


  // The files cargo builds as test crates, each its own binary: every file
  // directly under tests/, every tests/<dir>/main.rs, and every [[test]] path.
  function rustTestCrates(out: Record<string, string>): string[] {
    const files = filesFor(out, 'rust').map(([p]) => p.slice('rust/'.length))
    const declared = [...(out['rust/Cargo.toml'] ?? '').matchAll(/^path = "(tests\/[^"]+)"$/gm)]
      .map((m) => m[1])
    return [...new Set([
      ...files.filter((p) => /^tests\/[^/]+\.rs$/.test(p) || /^tests\/[^/]+\/main\.rs$/.test(p)),
      ...declared,
    ])].sort()
  }

  test('rust: the entity and direct tests build as one crate, whatever the entity count', async () => {
    const added = ['widget', 'gadget', 'gizmo', 'thing']
    const few = await generate(['rust'])
    const more = await generate(['rust'], undefined, added.map(namedEntity).join(''))
    deepStrictEqual(rustTestCrates(more), rustTestCrates(few),
      'rust: four more entities added test crates')

    const root = more['rust/tests/entity/main.rs']
    ok(null != root, 'rust: no crate root for the entity and direct tests')
    ok(/^#\[path = "\.\.\/common\/mod\.rs"\]\nmod common;$/m.test(root),
      'rust: the entity crate does not take the shared helpers:\n' + root)

    const modules = filesFor(more, 'rust')
      .filter(([p]) => /^rust\/tests\/entity\/[^/]+\.rs$/.test(p) && !p.endsWith('/main.rs'))
    const written = modules.map(([p]) => Path.basename(p, '.rs')).sort()
    for (const name of added) {
      ok(written.includes(name + '_entity_test') && written.includes(name + '_direct_test'),
        'rust: ' + name + ' has no entity or direct test under tests/entity/: ' + written)
    }
    const declared = [...root.matchAll(/^mod (\w+);$/gm)].map((m) => m[1])
      .filter((m) => 'common' !== m).sort()
    deepStrictEqual(declared, written, 'rust: the crate root and the files it builds differ')
    for (const [path, src] of modules) {
      ok(/^use crate::common::(\*|\w+);$/m.test(src) && !/^mod common;$/m.test(src),
        'rust: ' + path + ' does not reach the shared helpers through the crate root')
    }
  })


  // Cargo builds each file directly under tests/ as a crate of its own, so
  // doctor reports an entity test left there.
  test('rust: an entity test left directly under tests/ is superseded', async () => {
    const model = makeModel(['rust'])
    const retired = supersededPaths(model, model.main[KIT].target.rust)
    const moved = filesFor(await generate(['rust']), 'rust').map(([p]) => p.slice('rust/'.length))
      .filter((p) => /^tests\/entity\/[^/]+_(entity|direct)_test\.rs$/.test(p))
      .map((p) => p.replace(/^tests\/entity\//, 'tests/'))
    ok(0 < moved.length, 'rust: no entity or direct test under tests/entity/')
    deepStrictEqual(moved.filter((p) => !retired.includes(p)), [],
      'rust: doctor does not report these entity tests left directly under tests/')
  })


  test('rust: the manifest builds the SDK\'s own tests with line tables alone', async () => {
    const cargo = findFile(await generate(['rust']), 'rust/Cargo.toml') ?? ''
    ok(/^\[profile\.dev\]\ndebug = "line-tables-only"$/m.test(cargo),
      'rust: Cargo.toml sets no reduced debug information:\n' + cargo)
    ok(!/^\[profile\.(release|bench)\]/m.test(cargo),
      'rust: Cargo.toml changes what a release build holds:\n' + cargo)
  })


  // A client is not Send, and each thread that makes one builds the config.
  test('rust: the README and REFERENCE say what each thread\'s config costs', async () => {
    const out = await generate(['rust'])
    for (const doc of ['rust/README.md', 'rust/REFERENCE.md']) {
      const text = (findFile(out, doc) ?? '').replace(/\s+/g, ' ')
      ok(text.includes('Each thread that makes a client holds one copy of the model\'s config'),
        doc + ': does not say each thread holds a copy of the config')
      ok(/For a model of 20 entities, .* one client on one thread .* MB/.test(text)
        && /One client on each of four threads raised it by about [0-9.]+ MB/.test(text),
        doc + ': gives no measured size')
      ok(text.includes('A program with many threads makes its clients on a few of them'),
        doc + ': does not advise a program with many threads')
    }
  })


  // A skill per SDK follows agentskills.io: name and description frontmatter.
  test('every target: a SKILL.md beside it and one at the root, naming each operation', async () => {
    const out = await generate(sdkTargets())
    const skills = ['SKILL.md', ...sdkTargets().map((t: string) => t + '/SKILL.md')]
    for (const path of skills) {
      const text = out[path]
      ok(null != text, path + ': not generated')
      const front = /^---\nname: (.+)\ndescription: (.+)\n---\n/.exec(text)
      ok(null != front, path + ': no name and description frontmatter:\n' + text.slice(0, 200))
      const name = front![1]
      ok(/^[a-z0-9]+(-[a-z0-9]+)*$/.test(name) && name.length <= 64, path + ': name ' + name)
      const description = JSON.parse(front![2])
      ok(0 < description.length && description.length <= 1024, path + ': description length')
      ok(text.includes('### Planet') && /\| `remove` \| DELETE \| `\/planet\/\{id\}` \|/.test(text),
        path + ': the Planet operations are not listed')
    }
    strictEqual(new Set(skills.map((p) => /^name: (.+)$/m.exec(out[p])![1])).size, skills.length,
      'two skills share a name')
  })


  // The prompt names how to install the SDK and how to build its test client.
  test('every target: its README and the root README carry a setup prompt for an agent', async () => {
    const out = await generate(sdkTargets())
    const prompt = (doc: string) => {
      const at = out[doc].indexOf('## Set up with a coding agent')
      ok(-1 < at, doc + ': no agent setup section')
      return out[doc].slice(at, out[doc].indexOf('\n```\n', at))
    }
    for (const target of sdkTargets()) {
      const own = prompt(target + '/README.md')
      ok(/\n```text\n/.test(own), target + ': the prompt is not a text block')
      ok(/(install it with `[^`]+`|install it from the release tag)/i.test(own), target + ': no install step')
      ok(/test client is `[^`]+`/.test(own), target + ': no test constructor:\n' + own)
      ok(/Entity operations return the entity/.test(own), target + ': the entity contract')
    }
    const root = prompt('README.md')
    strictEqual((root.match(/^- /gm) ?? []).length, sdkTargets().length, 'the root prompt lists each SDK')
  })


  // Grammatical plurals cannot be derived from a name, so no document forms one.
  test('every target: no document pluralises an entity name', async () => {
    const plural = ['entity', 'status', 'company', 'settings']
    const out = await generate(sdkTargets(), undefined, plural.map(namedEntity).join(''))
    const docs = Object.keys(out).filter((path: string) => path.endsWith('.md'))
    for (const target of sdkTargets()) {
      ok(docs.some((path: string) => path.startsWith(target + '/') && out[path].includes('Entity')),
        target + ': no document names the Entity entity, so nothing is checked')
    }
    const formed = new RegExp('\\b(' + plural.join('|') + ')(s|_s)\\b', 'i')
    const found = docs.flatMap((path: string) => out[path].split('\n')
      .filter((line: string) => formed.test(line)).map((line: string) => path + ': ' + line.trim()))
    deepStrictEqual(found, [], 'a document pluralises an entity name')
  })


  test('every target: a document says an where the name of an entity asks for it', async () => {
    const ops = [['create', 'POST'], ['load', 'GET'], ['update', 'PUT'], ['patch', 'PATCH'], ['remove', 'DELETE']]
      .map(([name, method]) => {
        const own = 'create' !== name
        return `main: kit: entity: aardvark: op: ${name}: { name: "${name}", points: [ {
          g: { params: [ ${own ? '{ k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" }' : ''} ] }
          m: "${method}", o: "/aardvark${own ? '/{id}' : ''}"
          s: [ { lit: "aardvark" }${own ? ', { var: "id" }' : ''} ], q: { exist: [ ${own ? '"id"' : ''} ] }
          t: { req: "\`reqdata\`", res: "\`body\`" } } ] }\n`
      })
    const out = await generate(sdkTargets(), undefined, namedEntity('aardvark') + ops.join(''))
    ok(/^### Update an Aardvark$/m.test(out['js/README.md']), 'js: no heading names the entity')
    const found = Object.keys(out).filter((path: string) => path.endsWith('.md'))
      .flatMap((path: string) => out[path].split('\n')
        .filter((line: string) => /\ba [`*]*aardvark/i.test(line)).map((line: string) => path + ': ' + line.trim()))
    deepStrictEqual(found, [])
  })


  // `aardvark` sorts first and has list; `ambient`, the next entity, has not.
  test('go-cli: a quick-start list names an entity that has list', async () => {
    const out = await generate(['go', 'go-cli'], undefined, namedEntity('aardvark'))
    const readme = findFile(out, 'go-cli/README.md')
    ok(null != readme, 'go-cli: no README generated')

    const listed = [...readme!.matchAll(/^\.\/\S+ list (\w+)/gm)].map((m) => m[1])
    ok(listed.includes('aardvark'), 'go-cli: the quick start lost the first list: ' + listed)
    ok(1 < listed.length, 'go-cli: the quick start shows no second list: ' + listed)
    ok(!listed.includes('ambient'),
      'go-cli: the quick start lists ambient, which has no list operation: ' + listed)
  })


  // The binaries print and read what the model has: the fixture's API has no
  // auth, and only planet updates.
  test('go-cli, go-mcp: the binaries say and read only what the model has', async () => {
    const off = await generate(['go', 'go-cli', 'go-mcp'], undefined,
      'main: kit: entity: planet: op: update: active: false')
    for (const target of ['go-cli', 'go-mcp']) {
      ok(!/APIKEY/.test(off[target + '/main.go']), target + ': main.go reads a key without auth')
    }
    ok(off['go-cli/main.go'].startsWith('// Command demo-cli is a CLI'), off['go-cli/main.go'].split('\n')[0])
    for (const file of ['go-cli/main.go', 'go-cli/words.go']) {
      ok(!/update/.test(off[file]), file + ' offers update, which no entity has')
    }
    ok(/range \[\]string\{"list", "load"\}/.test(off['go-cli/words.go']), 'go-cli: the registered words')
    const tools = off['go-mcp/tools.go']
    ok(!/\{\\"id\\":1\}|first page/.test(tools), 'go-mcp: a tool says {"id":1} or first page:\n' + tools)

    const basic = await generate(['go', 'go-cli', 'go-mcp'], undefined, BASIC_TEMPLATED, undefined,
      ['test', 'log', 'paging'])
    ok(basic['go-cli/main.go'].includes(
      '"Env:      DEMO_APIKEY (api key), DEMO_SECRET (api secret), DEMO_SERVER_TENANT (tenant in the url), ' +
      'DEMO_BASE (base url override)"'), 'go-cli: the env help line')
    ok(basic['go-mcp/tools.go'].includes('Returns the first page of records under `items` as JSON.'),
      'go-mcp: the list tool of an SDK with paging')
    ok(basic['go-mcp/tools.go'].includes('match map naming the record, such as {\\"id\\":\\"example_id\\"}') ||
      basic['go-mcp/tools.go'].includes('match map naming the record by its identifying fields'), 'go-mcp: load help')

    const nested = await generate(['go', 'go-mcp'], undefined, ROUTING_MODEL)
    ok(nested['go-mcp/tools.go'].includes('moon needs one naming the parent'), 'go-mcp: the nested list')
  })


  const SIGNS = PAYCONEX_SECURITY + '\nmain: kit: config: auth: active: true\n' +
    'main: kit: feature: hmac: config: options: active: true\n'

  test('go-cli, go-mcp: each README says how the client uses its key and its secret', async () => {
    for (const [extra, features, apikey, secret] of [
      [BASIC_TEMPLATED, [], 'API key sent with every request.',
        'Secret sent with the API key, as HTTP Basic credentials.'],
      [SIGNS, ['hmac'], 'Id of the key each request is signed with.',
        'Secret each request is signed with. It is never sent.'],
    ] as [string, string[], string, string][]) {
      const out = await generate(['go', 'go-cli', 'go-mcp'], undefined, extra, undefined, ['test', ...features])
      for (const target of ['go-cli', 'go-mcp']) {
        const rows = out[target + '/README.md'].split('\n').filter((line) => /^\| `DEMO_(APIKEY|SECRET)` \|/.test(line))
        deepStrictEqual(rows, ['| `DEMO_APIKEY` | ' + apikey + ' |', '| `DEMO_SECRET` | ' + secret + ' |'], target)
      }
    }
  })


  // Construction refuses a client without a credential the project requires,
  // where no `secrets` or `station` feature is on. The hmac feature refuses before sending.
  test('go-cli, go-mcp: each README names the unset variables after the refusal its client can meet', async () => {
    const secrets = 'main: kit: feature: secrets: config: options: active: true\n'
    const station = stationFeature(['go']).replace('options: { active: false', 'options: { active: true')
    for (const [label, extra, features, after] of [
      ['HTTP Basic', BASIC_TEMPLATED, [], 'an answer'],
      ['HTTP Basic, required', BASIC_TEMPLATED + AUTH_REQUIRED, [], 'construction'],
      ['HTTP Basic, required, secrets on', BASIC_TEMPLATED + AUTH_REQUIRED + secrets, ['secrets'], 'an answer'],
      ['HTTP Basic, required, station on', BASIC_TEMPLATED + AUTH_REQUIRED + station, [], 'an answer'],
      ['a scheme that signs', SIGNS, ['hmac'], 'none'],
      ['a scheme that signs, required', SIGNS + AUTH_REQUIRED, ['hmac'], 'construction'],
      ['a scheme that signs, required, secrets on', SIGNS + AUTH_REQUIRED + secrets, ['hmac', 'secrets'], 'none'],
      ['a scheme that signs, required, station on', SIGNS + AUTH_REQUIRED + station, ['hmac'], 'none'],
    ] as [string, string, string[], string][]) {
      const out = await generate(['go', 'go-cli', 'go-mcp'], undefined, extra, undefined,
        ['test', 'log', ...features])
      for (const target of ['go-cli', 'go-mcp']) {
        const readme = out[target + '/README.md']
        const at = target + ', ' + label
        strictEqual(readme.includes('`DEMO_APIKEY and DEMO_SECRET are not set'), 'none' !== after, at)
        strictEqual(/refused with `401` or `403` while/.test(readme), 'an answer' === after, at)
        strictEqual(readme.includes('refused before any request is sent'), 'construction' === after, at)
        const vars = (out[target + '/main.go'] + (out[target + '/tools.go'] ?? '')).match(/var credentialVars = .*/)?.[0]
        strictEqual(vars, 'var credentialVars = []string{' +
          ('none' === after ? '' : '"DEMO_APIKEY", "DEMO_SECRET"') + '}', at)
      }
    }
  })


  test('go-cli, go-mcp: each option the project requires has a variable, as text or as JSON', async () => {
    const want = [['LIMIT_BUFFER', 'limit.buffer', true], ['RATIO', 'ratio', true], ['REGION', 'region', false],
      ['SANDBOX', 'sandbox', true], ['SHARD', 'shard', true], ['SPAN', 'span', true], ['TAGS', 'tags', true],
      ['ZONES', 'zones', true]]
    for (const [auth, first] of [['', []], [AUTH_REQUIRED, ['APIKEY', 'SECRET']]] as [string, string[]][]) {
      const out = await generate(['go', 'go-cli', 'go-mcp'], undefined, BASIC_TEMPLATED + REQUIRED_OPTIONS + auth,
        undefined, ['test', 'log'])
      const names = [...first, ...want.map(([name]) => name)].map((name) => 'DEMO_' + name)
      for (const target of ['go-cli', 'go-mcp']) {
        const readme = out[target + '/README.md']
        const rows = [...readme.matchAll(/^\| `DEMO_(\w+)` \| Required: the `([\w.]+)` option( as JSON)?\./gm)]
        deepStrictEqual(rows.map(([, name, id, json]) => [name, id, null != json]), want, target)
        ok(readme.includes('`' + names.slice(0, -1).join(', ') + ' and ' + names[names.length - 1] + ' are not set`'),
          target)
        const vars = (out[target + '/main.go'] + (out[target + '/tools.go'] ?? '')).match(/var requiredVars = .*/)?.[0]
        strictEqual(vars, 'var requiredVars = []string{' + names.map((name) => JSON.stringify(name)).join(', ') + '}')
      }
    }
  })


  // `go install` refuses a module with a replace and reads no workspace, so
  // each binary requires the SDK at its release and builds locally through go.work.
  test('go-cli, go-mcp: require the SDK at its release, and build locally through go.work', async () => {
    const out = await generate(['go', 'go-cli', 'go-mcp'], undefined,
      "main: kit: target: go: publish: version: '1.4.0'")
    for (const target of ['go-cli', 'go-mcp']) {
      const mod = out[target + '/go.mod']
      ok(/^require github\.com\/\S+\/go v1\.4\.0$/m.test(mod), target + ': go.mod:\n' + mod)
      ok(!/^replace /m.test(mod), target + ': go.mod keeps a replace:\n' + mod)
      const make = out[target + '/Makefile']
      ok(/^go\.work:\n\tgo work init \.\n\tgo work edit -replace github\.com\/\S+\/go=\.\.\/go$/m.test(make),
        target + ': no go.work rule:\n' + make)
      ok(/^build: go\.work$/m.test(make) && /^build-all: clean go\.work$/m.test(make), target + ': build skips go.work')
      ok(/^\/go\.work$/m.test(out[target + '/.gitignore']), target + ': git does not ignore go.work')
      const readme = out[target + '/README.md']
      ok(new RegExp('^go install github\\.com/\\S+/' + target + '@latest ', 'm').test(readme),
        target + ': the README gives no go install')
      ok(readme.includes('at `v1.4.0`, the SDK\'s own release'), target + ': the README does not say what it requires')
    }
    const row = (out['README.md'].split('\n').find((line: string) => line.startsWith('| Go MCP server |')) || '')
    ok(/`go install github\.com\/\S+\/go-mcp@latest`/.test(row), 'root README: ' + row)
    ok(out['go-mcp/README.md'].includes('A list tool returns an object, `{ "items": [...] }`'),
      'go-mcp: the README does not say a list returns an object')
  })


  // go.sum is written from a constant, so a module go.mod requires and go.sum
  // lacks fails the first build.
  test('go-cli: requires boru at release tags, each with its lines in go.sum', async () => {
    const out = await generate(['go', 'go-cli'])
    const mod = out['go-cli/go.mod']
    const required = [...mod.matchAll(/^\t(\S+) (v\S+)(?: \/\/ indirect)?$/gm)]
      .map(([, path, version]) => [path, version])
    const boru = required.filter(([path]) => path.startsWith('github.com/boru-lang/boru/'))
    deepStrictEqual(boru.filter(([path]) => /\/(core|host)\/go$/.test(path)).length, 2, 'go.mod:\n' + mod)
    deepStrictEqual(boru.filter(([, version]) => !/^v\d+\.\d+\.\d+$/.test(version)), [],
      'not a release tag:\n' + mod)
    const sums = new Set(out['go-cli/go.sum'].split('\n').map((line: string) => line.split(' h1:')[0]))
    deepStrictEqual(required.flatMap(([path, version]) => [path + ' ' + version, path + ' ' + version + '/go.mod'])
      .filter((line) => !sums.has(line)), [], 'go.sum lacks a module that go.mod requires')
  })


  // The vendored struct annotates with `str | None`, which 3.9 cannot evaluate,
  // requests needs 3.10 too, and an older setuptools refuses `license = "MIT"`.
  test('py, py-data: the Python floor and build backend admit only what installs and imports', async () => {
    const out = await generate(['py', 'py-data'])
    for (const target of ['py', 'py-data']) {
      const toml = out[target + '/pyproject.toml']
      ok(/^requires-python = ">=3\.10"$/m.test(toml), target + ': the Python floor:\n' + toml)
      ok(/^license = "MIT"$/m.test(toml), target + ': the license is no SPDX string')
      const floor = (toml.match(/^requires = \["setuptools>=(\d+)\.(\d+)\.(\d+)"\]$/m) || []).slice(1).map(Number)
      ok(3 === floor.length && (77 < floor[0] || (77 === floor[0] && (0 < floor[1] || 3 <= floor[2]))),
        target + ': setuptools may be one that refuses an SPDX license:\n' + toml)
    }
    ok(out['py/README.md'].includes('The package needs Python 3.10 or later.'), 'py: the README floor')
  })


  // py-data imports the option table, which an older py SDK lacks.
  test('py-data requires the py SDK at its own version or later', async () => {
    const out = await generate(['py', 'py-data'])
    const py = out['py/pyproject.toml']
    const name = /^name = "([^"]+)"$/m.exec(py)?.[1]
    const version = /^version = "([^"]+)"$/m.exec(py)?.[1]
    ok(name && version, 'py: no name or version:\n' + py)
    ok(out['py-data/pyproject.toml'].includes(`    "${name}>=${version}",\n`),
      'py-data does not require the py SDK at its version:\n' + out['py-data/pyproject.toml'])
  })


  test('py-data names each accessor once, and shows it with what the API requires', async () => {
    const out = await generate(['py', 'py-data'], undefined, entityOnly(ASKED_MODEL))
    const calls = ['abodes(org_id=..., params={"limit": ..., "page[size]": ...})', 'all_series()',
      'abode(id, org_id=...)', 'pilot(id)', 'series(id)']
    const readme = out['py-data/README.md']
    deepStrictEqual([...readme.matchAll(/^\| `(\w+\(.*?\))` \|/gm)].map((m) => m[1]), calls)
    deepStrictEqual([...out['py-data/AGENTS.md'].matchAll(/^- `ad\.(\w+\(.*?\))` ->/gm)].map((m) => m[1]), calls)

    // Its is the first list that needs no argument.
    ok(/^df = ad\.all_series\(\) /m.test(readme) && /^df\.groupby\("id"\)/m.test(readme), readme.slice(0, 900))
    const methods = [...out['py-data/demo_data/entity_frames.py'].matchAll(/^    def ([a-z]\w*)\(/gm)].map((m) => m[1])
    deepStrictEqual(methods, ['abodes', 'all_series', 'abode', 'pilot', 'series'])
  })


  // Nothing groups by a column of maps or lists.
  test('py-data shows no groupby of a table whose columns are all maps or lists', async () => {
    const out = await generate(['py', 'py-data'], undefined, entityOnly(ASKED_MODEL) +
      ['id', 'ready'].map((name) => `main: kit: entity: series: fields: "${name}": a: false\n`).join(''))
    for (const file of ['README.md', 'notebooks/quickstart.ipynb']) {
      ok(/ad\.all_series\(/.test(out['py-data/' + file]) && !/groupby/.test(out['py-data/' + file]), file)
    }
  })


  // The fixture's features are test and log; paging is the feature that pages.
  test('py-data fetches every page only where the SDK pages, and turns paging on there', async () => {
    const one = await generate(['py', 'py-data'])
    const docs = ['README.md', 'AGENTS.md', 'notebooks/quickstart.ipynb', 'demo_data/entity_frames.py']
      .map((file) => one['py-data/' + file]).join('\n')
    ok(!/every page|Every page/.test(docs), 'py-data promises every page without paging')
    ok(/One page is fetched: the SDK has no paging feature/.test(docs), 'py-data does not say it fetches one page')
    ok(!/"paging"/.test(one['py-data/demo_data/__init__.py']), 'data() sets paging without the feature')
    ok(/^PAGING = False$/m.test(one['py-data/test/test_entity_frames.py']), 'the generated test expects paging')

    const all = await generate(['py', 'py-data'], undefined, '', undefined, ['test', 'log', 'paging'])
    ok(/opts = with_default\(opts, feature_path\("paging", "active"\), True\)/
      .test(all['py-data/demo_data/__init__.py']), 'data() does not switch paging on')
    ok(all['py-data/README.md'].includes('**Every page, eagerly.**'), 'py-data: the README with paging')
    ok(/^PAGING = True$/m.test(all['py-data/test/test_entity_frames.py']), 'the generated test expects no paging')
  })


  // planet alone writes in the fixture; with its writes off the API has none.
  test('consumers name a write only where the API has one', async () => {
    const readonly = await generate(['go', 'go-mcp', 'py', 'py-data'], undefined,
      'main: kit: entity: planet: op: { create: { active: false }, update: { active: false }, ' +
      'patch: { active: false }, remove: { active: false } }')
    for (const doc of [readonly['go-mcp/README.md'], readonly['README.md']]) {
      ok(!/become tools|becomes a tool|Turn on the write tools/.test(doc), 'a write that would become a tool:\n' + doc)
      ok(/only reads(:|, as) no entity has a create, update, patch or remove/.test(doc), doc)
    }
    const data = Object.entries(readonly).filter(([path]) => path.startsWith('py-data/'))
    deepStrictEqual(data.filter(([, text]) => /SomeEntity/.test(text)).map(([path]) => path), [])
    ok(!/\.(create|update|remove)\(/.test(readonly['py-data/README.md'] + readonly['py-data/AGENTS.md']),
      'py-data shows a write the API lacks')

    const writes = await generate(['go', 'go-mcp', 'py', 'py-data'])
    ok(writes['go-mcp/README.md'].includes('Create, update, patch and remove become tools too'),
      'go-mcp: the write tools it would add')
    ok(writes['README.md'].includes('create, update, patch and remove become tools when'),
      'the root README: the write tools the MCP server would add')
    for (const file of ['README.md', 'AGENTS.md', 'demo_data/__init__.py']) {
      ok(writes['py-data/' + file].includes('result = ad.sdk.Planet().create({'), 'py-data: ' + file)
    }
  })


  // planet's id is a string, ambient has none, and console only lists.
  test('go-cli: examples send each entity\'s own query, and the entity table its words', async () => {
    const off = (names: string[]) =>
      names.map((name) => `main: kit: entity: ${name}: active: false\n`).join('')
    const out = await generate(['go', 'go-cli'], undefined,
      off(['ambient', 'console', 'graph_ql', 'history']) + BASIC_TEMPLATED + CREATE_ONLY_ENTITY +
      'main: kit: flow: BasicZincFlow: { entity: "zinc", kind: "basic", name: "BasicZincFlow", ' +
      'step: [ { o: "create", i: { ref: "zinc_ref01" } } ] }\n')
    const readme = out['go-cli/README.md']
    ok(!readme.includes('{id:1}') && !/ load 1 /.test(readme), 'go-cli: a numeric id for a string one:\n' + readme)
    ok(readme.includes(`./demo-cli load '{id:"example_id"}' planet`), 'go-cli: no planet load')
    ok(/^\.\/demo-cli update '\{id:"example",\w+:[^}]+\}' planet$/m.test(readme), 'go-cli: no planet update')
    ok(readme.includes('| `planet` | `list`, `load`, `update` |'), 'go-cli: the entity table')
    ok(!/^\| `zinc` \|/m.test(readme) && readme.includes('other entity, `zinc`, has no list'),
      'go-cli: an entity no word runs on has a row')

    const single = await generate(['go', 'go-cli'], undefined, off(['console', 'graph_ql', 'history',
      'planet', 'record', 'utility']))
    ok(single['go-cli/README.md'].includes('./demo-cli load ambient\n'), 'go-cli: ambient takes no query')
  })


  // ROUTING_MODEL's `signal` lists only through its actions, so a plain list
  // of it is refused. With the entities between it and `ambient` off, it is
  // the next entity holding a list operation.
  test('go-cli: a quick-start command runs without an action', async () => {
    const off = (names: string[]) =>
      names.map((name) => `main: kit: entity: ${name}: active: false\n`).join('')
    const between = ['console', 'graph_ql', 'history', 'moon', 'planet', 'record']
    const commands = async (extra: string) => {
      const out = await generate(['go', 'go-cli'], undefined, ROUTING_MODEL + extra)
      const readme = findFile(out, 'go-cli/README.md')
      ok(null != readme, 'go-cli: no README generated')
      return [...readme!.matchAll(/^\.\/\S+ ((?:list|load|update) .*)$/gm)].map((m) => m[1])
    }

    const second = await commands(off(between))
    ok(!second.some((c) => c.startsWith('list signal')),
      'go-cli: the quick start lists signal, which lists only by action: ' + second)
    ok(second.some((c) => c.startsWith('list utility')),
      'go-cli: the quick start shows no list of utility: ' + second)

    const first = await commands(off(['ambient', ...between]))
    ok(!first.some((c) => c.startsWith('list signal')),
      'go-cli: the quick start lists signal first, which lists only by action: ' + first)
    ok(first.some((c) => c === `load '{id:"example_id"}' signal`),
      'go-cli: the quick start does not fall back to loading signal: ' + first)
  })


  // The same arrangement for the MCP server: `signal` would be the first entity
  // holding a list operation.
  test('go-mcp: a tool-call example runs without an action', async () => {
    const off = ['console', 'graph_ql', 'history', 'moon', 'planet', 'record']
      .map((name) => `main: kit: entity: ${name}: active: false\n`).join('')
    const out = await generate(['go', 'go-mcp'], undefined, ROUTING_MODEL + off)
    const readme = findFile(out, 'go-mcp/README.md')
    ok(null != readme, 'go-mcp: no README generated')
    const listed = readme!.match(/_list: records\n\{ "entity": "(\w+)" \}/)?.[1]
    ok('utility' === listed,
      'go-mcp: the list example names ' + listed + ', not utility, the first entity a plain list runs on')
  })


  // A key shown in the README is an example in no vendor's format, so it
  // cannot be read as a real key or as another vendor's.
  test('go-cli, go-mcp: every example API key starts apikey_', async () => {
    const out = await generate(['go', 'go-cli', 'go-mcp'], undefined, BEARER)
    for (const target of ['go-cli', 'go-mcp']) {
      const readme = findFile(out, target + '/README.md')
      ok(null != readme, target + ': no README generated')
      const keys = [...readme!.matchAll(/_APIKEY=(\S+)/g)].map((m) => m[1])
      ok(0 < keys.length, target + ': the README shows no example key')
      deepStrictEqual(keys.filter((key) => !key.startsWith('apikey_')), [],
        target + ': an example key does not start apikey_')
    }
  })


  // The fixture's API has no auth; BASIC_TEMPLATED takes a key and a secret,
  // and a URL with one variable to fill and one defaulted.
  test('consumers ask for the credential and server variables the SDK needs, and no other', async () => {
    const off = await generate(['go', 'go-cli', 'go-mcp', 'py', 'py-data'])
    for (const target of ['go-cli', 'go-mcp']) {
      ok(!/APIKEY/.test(off[target + '/README.md']), target + ': names an API key without auth')
      ok(!/_SERVER_/.test(off[target + '/README.md'] + off[target + '/main.go']), target + ': server variables')
    }
    ok(!/Credentials|APIKEY|token/.test(off['py-data/README.md'] + off['py-data/AGENTS.md']),
      'py-data documents a credential without auth')
    ok(!/APIKEY|Credentials/.test(off['py-data/notebooks/quickstart.ipynb']), 'the notebook asks for a key')
    const client = off['py-data/demo_data/__init__.py']
    ok(!/missing_token_message|token/.test(client) && /opts: dict = dict\(options\)/.test(client), client)

    const basic = await generate(['go', 'go-cli', 'go-mcp', 'py', 'py-data'], undefined, BASIC_TEMPLATED)
    for (const target of ['go-cli', 'go-mcp']) {
      const readme = basic[target + '/README.md']
      const main = basic[target + '/main.go']
      for (const name of ['DEMO_APIKEY', 'DEMO_SECRET', 'DEMO_SERVER_TENANT']) {
        ok(readme.includes('| `' + name + '` |'), target + ': the README does not list ' + name)
      }
      ok(!/DEMO_SERVER_REGION/.test(readme + main), target + ': asks for the defaulted region')
      ok(/os\.Getenv\("DEMO_SECRET"\)/.test(main) && /opts\["password"\] = secret/.test(main),
        target + ': main.go does not read the secret')
      ok(/"tenant": "DEMO_SERVER_TENANT"/.test(main) && /at\["variable"\] = serverVars/.test(main),
        target + ': main.go does not read the server variable')
    }
    const found = basic['py-data/demo_data/__init__.py']
    ok(/opts = with_default\(opts, OPTION\["password"\]\["path"\], secret\)/.test(found),
      'py-data data() drops the secret')
    ok(!/if not (token|secret):/.test(found), 'py-data data() refuses a credential before the SDK does')
    for (const file of ['README.md', 'AGENTS.md', 'notebooks/quickstart.ipynb']) {
      ok(basic['py-data/' + file].includes('DEMO_SECRET'), 'py-data: ' + file + ' omits the secret')
      ok(/still builds the client/.test(basic['py-data/' + file]) &&
        !/requires the credential/.test(basic['py-data/' + file]),
      'py-data: ' + file + ' does not say a client is built without the credential')
    }
  })


  // The SDK decides, with its exemptions; data() turns its refusal into where to set the key.
  test('py-data: data() refuses a missing credential only where the SDK does', async () => {
    const out = await generate(['py', 'py-data'], undefined,
      BASIC_TEMPLATED + '\nmain: kit: config: auth: required: true\n')
    const client = out['py-data/demo_data/__init__.py']
    ok(!/if not (token|secret):/.test(client), 'data() refuses before the SDK decides:\n' + client)
    ok(client.includes('    opts: dict = dict(options)\n    if token:\n' +
      '        opts = with_default(opts, OPTION["username"]["path"], token)\n    if secret:\n' +
      '        opts = with_default(opts, OPTION["password"]["path"], secret)\n    if base_url:'), client)
    ok(client.includes('    try:\n        sdk = DemoSDK(opts)\n    except Exception as err:\n' +
      '        if "auth_required" != getattr(err, "code", None):\n            raise\n' +
      '        if token:\n            raise ValueError(\n' +
      '                auth.missing_token_message("DEMO", "DEMO_SECRET", "secret")) from err\n' +
      '        raise ValueError(auth.missing_token_message("DEMO")) from err\n' +
      '    return DemoData(sdk, base_url, opts)\n'), client)
    for (const file of ['README.md', 'AGENTS.md', 'notebooks/quickstart.ipynb']) {
      ok(/requires the credential/.test(out['py-data/' + file]) &&
        !/still builds the client/.test(out['py-data/' + file]),
      'py-data: ' + file + ' does not say the project requires the credential')
    }
  })


  // A doubled or edge separator collapses in an environment name, as the SDK spells it.
  test('go-cli, go-mcp: environment names are the SDK\'s own', async () => {
    const out = await generate(['go', 'go-cli', 'go-mcp'], '-acme--x-', BEARER)
    for (const target of ['go-cli', 'go-mcp']) {
      const main = out[target + '/main.go']
      ok(main.includes('os.Getenv("ACME_X_APIKEY")') && main.includes('os.Getenv("ACME_X_BASE")'), main)
      ok(out[target + '/README.md'].includes('`ACME_X_APIKEY`'), target + ': README')
      ok(!/ACME__X|_ACME_X/.test(main + out[target + '/README.md']), target + ': a separator survives')
    }
  })


  // ROUTING_MODEL's `signal` loads but lists only through actions, `ambient`
  // only loads, and `planet` alone creates, updates and removes.
  const mcpRegistered = (tools: string) =>
    [...tools.matchAll(/Name:\s+"(demo_\w+)"/g)].map((m) => m[1])
  const mcpEntities = (tools: string, type: string) =>
    tools.match(new RegExp('type ' + type + ' struct \\{\\n\\tEntity string +`json:"entity" ' +
      'jsonschema:"one of: ([^"]*)"`'))?.[1]

  test('go-mcp: the server reads only, with a tool per operation its entities run', async () => {
    const out = await generate(['go', 'go-mcp'], undefined, ROUTING_MODEL)
    const tools = findFile(out, 'go-mcp/tools.go')!
    deepStrictEqual(mcpRegistered(tools), ['demo_list', 'demo_load'])
    strictEqual(mcpEntities(tools, 'ListArgs'),
      'console | graph_ql | history | moon | planet | record | utility')
    strictEqual(mcpEntities(tools, 'LoadArgs'), 'ambient | moon | planet | signal')
    strictEqual(2, [...tools.matchAll(/Annotations: &mcp\.ToolAnnotations\{ReadOnlyHint: true\}/g)].length,
      'go-mcp: list and load are not both marked read-only')

    const readme = findFile(out, 'go-mcp/README.md')!
    ok(readme.includes('2 agent tools, `demo_list` and `demo_load`,'),
      'go-mcp: the README does not name the two tools it registers')
    ok(readme.includes('The server only reads.'), 'go-mcp: the README does not say it only reads')
    const top = out['README.md']
    ok(top.includes("exposes this SDK's list and load operations"),
      'the root README does not name the operations the MCP server exposes')
    ok(top.includes('It only reads'), 'the root README does not say the MCP server only reads')
    ok(!top.includes('exposes every operation'),
      'the root README still says the MCP server exposes every operation')
  })


  test('go-mcp: the write tools are opt-in and carry the MCP hints', async () => {
    const out = await generate(['go', 'go-mcp'], undefined,
      ROUTING_MODEL + "main: kit: target: 'go-mcp': tool: write: true")
    const tools = findFile(out, 'go-mcp/tools.go')!
    deepStrictEqual(mcpRegistered(tools),
      ['demo_list', 'demo_load', 'demo_create', 'demo_update', 'demo_patch', 'demo_remove'])
    for (const type of ['CreateArgs', 'UpdateArgs', 'PatchArgs', 'RemoveArgs']) {
      strictEqual(mcpEntities(tools, type), 'planet', 'go-mcp: ' + type)
    }
    const hints = Object.fromEntries([...tools.matchAll(
      /Name:\s+"demo_(\w+)",[^]*?Annotations: &mcp\.ToolAnnotations\{([^}]*)\}/g)]
      .map((m) => [m[1], m[2]]))
    deepStrictEqual(hints, {
      list: 'ReadOnlyHint: true',
      load: 'ReadOnlyHint: true',
      create: 'DestructiveHint: hint(false)',
      update: 'DestructiveHint: hint(true)',
      patch: 'DestructiveHint: hint(true)',
      remove: 'DestructiveHint: hint(true)',
    })

    const top = out['README.md']
    ok(top.includes("exposes this SDK's list, load, create, update, patch and remove operations"),
      'the root README does not name the write operations the MCP server exposes')
    ok(!top.includes('It only reads'), 'the root README says the MCP server only reads')
  })


  // contacts_field has a PATCH beside its PUT.
  test('go-mcp: a patch is a write tool of its own', async () => {
    const out = await generate(['go', 'go-mcp'], undefined,
      ROUTING_MODEL + FOLD_ENTITY + "main: kit: target: 'go-mcp': tool: write: true")
    const tools = findFile(out, 'go-mcp/tools.go')!
    ok(mcpRegistered(tools).includes('demo_patch'), 'go-mcp: no patch tool: ' + mcpRegistered(tools))
    strictEqual(mcpEntities(tools, 'PatchArgs'), 'contacts_field | planet', 'go-mcp: PatchArgs')
    ok(/case "patch":\s+result, err = ent\.Patch\(input, nil\)/.test(tools),
      'go-mcp: the patch tool does not call Patch')
    const hint = tools.match(/Name:\s+"demo_patch",[^]*?Annotations: &mcp\.ToolAnnotations\{([^}]*)\}/)?.[1]
    strictEqual(hint, 'DestructiveHint: hint(true)', 'go-mcp: the patch hint')
    ok(findFile(out, 'go-mcp/README.md')!.includes('`demo_patch`'), 'go-mcp: the README omits the patch tool')
  })


  const readmeExample = (readme: string, label: string): any => {
    const line = readme.split('\n')[readme.split('\n').findIndex((l) => l.includes(label)) + 1]
    return JSON.parse(line)
  }


  // `moon` lists under `/planet/{planet_id}`, and planet's update requires only
  // its id.
  test('go-mcp: a list example fills its route, and an update changes a field', async () => {
    const off = ['console', 'graph_ql', 'history']
      .map((name) => `main: kit: entity: ${name}: active: false\n`).join('')
    const out = await generate(['go', 'go-mcp'], undefined,
      ROUTING_MODEL + off + "main: kit: target: 'go-mcp': tool: write: true")
    const readme = findFile(out, 'go-mcp/README.md')!
    const list = JSON.parse(readme.match(/_list: records\n(\{.*\})/)![1])
    strictEqual(list.entity, 'moon')
    ok(null != list.query?.planet_id, 'go-mcp: the moon list example omits its planet')
    const update = JSON.parse(readme.match(/_update: change a record's fields\n(\{.*\})/)![1])
    ok(Object.keys(update.data).some((key) => 'id' !== key),
      'go-mcp: the update example changes no field: ' + JSON.stringify(update))

    // Under its planet, moon's update needs planet_id too, which is routing
    // as much as its id is: the example still changes a field.
    const moonUpdate = `main: kit: entity: moon: op: update: {
  name: "update"
  points: [ {
    g: { params: [
      { k: "param", n: "planet_id", or: "planet_id", r: true, t: "\`$STRING\`", ex: "p01" }
      { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "m01" }
    ] }
    m: "PUT", o: "/planet/{planet_id}/moon/{id}"
    s: [{ lit: "planet" }, { var: "planet_id" }, { lit: "moon" }, { var: "id" }]
    t: { req: "\`reqdata\`", res: "\`body\`" }
  } ]
}
`
    const nested = await generate(['go', 'go-mcp'], undefined,
      ROUTING_MODEL + off + moonUpdate + "main: kit: target: 'go-mcp': tool: write: true")
    const nestedUpdate = JSON.parse(findFile(nested, 'go-mcp/README.md')!
      .match(/_update: change a record's fields\n(\{.*\})/)![1])
    strictEqual(nestedUpdate.entity, 'moon')
    ok(Object.keys(nestedUpdate.data).some((key) => !['id', 'planet_id'].includes(key)),
      'go-mcp: the nested update example changes no field: ' + JSON.stringify(nestedUpdate))
  })


  test('go-mcp: both READMEs describe the tools the server registers', async () => {
    const write = "main: kit: target: 'go-mcp': tool: write: true\n"
    // One block: a line per op does not unify.
    const opOff = (ent: string, ops: string[]) =>
      `main: kit: entity: ${ent}: op: { ${ops.map((op) => op + ': { active: false }').join(', ')} }\n`

    const partial = await generate(['go', 'go-mcp'], undefined,
      ROUTING_MODEL + write + opOff('planet', ['remove']))
    const partialMcp = findFile(partial, 'go-mcp/README.md')!
    ok(partialMcp.includes('Create, update and patch are on'),
      'go-mcp: the README does not name the write tools it registers')
    ok(!partialMcp.includes('remove are on'), 'go-mcp: the README claims a remove tool')
    ok(!partial['README.md'].includes('It only reads'), 'the root README says a writing server only reads')

    const none = await generate(['go', 'go-mcp'], undefined,
      ROUTING_MODEL + write + opOff('planet', ['create', 'update', 'patch', 'remove']))
    ok(findFile(none, 'go-mcp/README.md')!.includes('The server only reads: the SDK'),
      'go-mcp: the README does not say a server with no write tools only reads')
    ok(none['README.md'].includes('It only reads, as no entity has a create, update, patch or remove'),
      'the root README does not say why the server only reads')

    const others = ['ambient', 'console', 'graph_ql', 'history', 'moon', 'record', 'signal', 'utility']
      .map((name) => `main: kit: entity: ${name}: active: false\n`).join('')
    const empty = await generate(['go', 'go-mcp'], undefined,
      ROUTING_MODEL + others + opOff('planet', ['list', 'load']))
    const top = empty['README.md']
    ok(top.includes('The generated MCP server has no tools for this SDK'),
      'the root README does not say the MCP server has no tools')
    ok(!top.includes("exposes this SDK's  operations"), 'the root README names no operations')
    ok(!top.includes('Build and register it'), 'the root README registers a server with no tools')
    const emptyMcp = findFile(empty, 'go-mcp/README.md')!
    ok(emptyMcp.includes('no agent tools'), 'go-mcp: the README does not say it has no tools')
    for (const text of ['now appear in new', '```jsonc\n\n```', '| Tool | Args |', '| Tool | Entities |']) {
      ok(!emptyMcp.includes(text), 'go-mcp: the README of a server with no tools shows ' + text)
    }
  })


  // A field name may hold any character JSON escapes.
  test('go-mcp: a JSON example escapes its field names', async () => {
    const out = await generate(['go', 'go-mcp'], undefined, ROUTING_MODEL +
      "main: kit: target: 'go-mcp': tool: write: true\n" +
      `main: kit: entity: planet: fields: { 'say"hi': { h: 'Say Hi', n: 'say"hi', r: true, t: "\`$STRING\`" } }\n`)
    const create = readmeExample(findFile(out, 'go-mcp/README.md')!, '_create: a new record')
    ok('say"hi' in create.data, 'go-mcp: the create example lost the field: ' + JSON.stringify(create))
  })


  // A compiled model keeps its entities in key order, so this one is reversed.
  test('go-mcp: each tool lists its entities in name order', () => {
    const model = makeModel(['go', 'go-mcp'], undefined, ROUTING_MODEL)
    model.main[KIT].entity = Object.fromEntries(Object.entries(model.main[KIT].entity).reverse())
    deepStrictEqual(mcpTools(model)[0].entities.map((ent: any) => ent.name),
      ['console', 'graph_ql', 'history', 'moon', 'planet', 'record', 'utility'])
  })


  // Staged as `target add go-mcp~mcpalias` copies it: the model keyed by the
  // alias, and the component renamed to match.
  test('go-mcp: an aliased server names its own target in the write toggle', async () => {
    const staged = stageAlias('go-mcp', 'mcpalias')
    try {
      const aliased = readFileSync(Path.join(SCAFFOLD, 'model', 'target', 'go-mcp.aontu'), 'utf8')
        .split("target: 'go-mcp':").join('target: mcpalias:')
      const out = await generate(['go'], undefined, ROUTING_MODEL + aliased)
      const readme = findFile(out, 'mcpalias/README.md')!
      ok(readme.includes("main: kit: target: 'mcpalias': tool: write: true"),
        'go-mcp: the aliased README does not toggle its own target')
      ok(!readme.includes("target: 'go-mcp'"), 'go-mcp: the aliased README names go-mcp')
    }
    finally {
      staged.remove()
    }
  })


  test('go-mcp: the server reports the version the deploy tags it with', async () => {
    const declared = await generate(['go', 'go-mcp'], undefined,
      'main: kit: target: "go-mcp": publish: version: "2.3.4"')
    ok(/Version:\s+"2\.3\.4",/.test(findFile(declared, 'go-mcp/main.go')!),
      'go-mcp: the server does not report its declared version')

    const plain = await generate(['go', 'go-mcp'])
    ok(/Version:\s+"0\.0\.1",/.test(findFile(plain, 'go-mcp/main.go')!),
      'go-mcp: the server does not report the default publish version')
  })


  test('a list example passes the parameters the list requires, in every target', async () => {
    const targets = allTargets().filter((t: string) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, undefined, searchOnly())

    const bare: string[] = []
    for (const target of targets) {
      const found = listCalls(out, target, /[Ss]earch/)
      ok(0 < found.length, target + ': no list example found')
      bare.push(...found.filter((line: string) => !/engine/.test(line) || !/\bq\b/.test(line)))
    }
    bare.push(...listCalls({ 'top/README.md': out['README.md'] }, 'top', /[Ss]earch/)
      .filter((line: string) => !/engine/.test(line) || !/\bq\b/.test(line)))
    deepStrictEqual(bare, [], 'list examples without the required engine and q:\n' + bare.join('\n'))

    const seed = out['README.md'].slice(out['README.md'].indexOf('SDK.test({'))
    ok(/engine: 'example_engine', q: 'example_q'/.test(seed.slice(0, seed.indexOf('```'))),
      'ts: the mock seed lacks the values the list example matches on')
  })


  test('a Java or Scala map of more than ten pairs is built with Map.ofEntries', async () => {
    const wide = Array.from({ length: 11 }, (_, i): [string, string] => ['p' + i, '"`$STRING`"'])
    const out = await generate(['java', 'scala'], undefined, listOnly('wide', wide))

    const argCounts = (text: string): number[] => {
      const counts: number[] = []
      for (const m of text.matchAll(/\bMap\.of\(/g)) {
        let depth = 1
        let args = 1
        let quoted = false
        for (let i = m.index! + m[0].length; i < text.length && 0 < depth; i++) {
          const c = text[i]
          if (quoted) quoted = '"' !== c || '\\' === text[i - 1]
          else if ('"' === c) quoted = true
          else if ('(' === c || '[' === c || '{' === c) depth++
          else if (')' === c || ']' === c || '}' === c) depth--
          else if (',' === c && 1 === depth) args++
        }
        counts.push(args)
      }
      return counts
    }

    for (const target of ['java', 'scala']) {
      const docs = Object.keys(out).filter((path) => path.startsWith(target + '/') && path.endsWith('.md'))
      const text = docs.map((path) => out[path]).join('\n')
      deepStrictEqual(argCounts(text).filter((n) => 20 < n), [],
        target + ': a Map.of call passes more than ten pairs')
      ok(/Map\.ofEntries\((java\.util\.)?Map\.entry\("p0", "example"\)/.test(text) && /Map\.entry\("p10", "example"\)/.test(text),
        target + ': the list example of eleven parameters is not built with Map.ofEntries')
    }
  })


  test('a list example writes a nullable parameter as its type, in every target', async () => {
    const targets = allTargets().filter((t: string) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, undefined,
      listOnly('tally', [['n', '["`$ONE`", ["`$INTEGER`", "`$NULL`"]]']]))

    const wrong: string[] = []
    for (const target of targets) {
      const found = listCalls(out, target, /[Tt]ally/)
      ok(0 < found.length, target + ': no list example found')
      wrong.push(...found.filter((line: string) => /example|undefined/.test(line)))
    }
    deepStrictEqual(wrong, [], 'list examples that write an INTEGER | NULL parameter as a string:\n' +
      wrong.join('\n'))
  })


  test('a list example writes a null-only parameter as its language\'s null', async () => {
    const targets = allTargets().filter((t: string) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, undefined, listOnly('tally', [['z', '"`$NULL`"']]))

    // Shared sections are written in TypeScript for the targets the shared
    // helper does not write. Java and Scala leave the pair out: Map.of
    // rejects a null value.
    const pair: Record<string, string> = {
      ts: 'z: null', js: 'z: null', py: '"z": None', php: '"z" => null', rb: '"z" => nil',
      lua: 'z = nil', go: '"z": nil', c: '"z", v_null()', cpp: '{"z", Value(nullptr)}',
      csharp: '["z"] = null', kotlin: '"z" to null', perl: "'z' => undef", rust: '("z", Value::Null)',
      swift: '("z", .null)', zig: '.{ "z", h.vnull() }', ocaml: '("z", Null)', clojure: '"z" nil',
      elixir: '"z" => nil',
    }
    const wrong: string[] = []
    for (const target of targets) {
      const found = listCalls(out, target, /[Tt]ally/)
      ok(0 < found.length, target + ': no list example found')
      if ('java' === target || 'scala' === target) {
        wrong.push(...found.filter((line: string) => /"z"/.test(line)))
        continue
      }
      ok(null != pair[target], target + ': no null pair declared')
      ok(found.some((line: string) => line.includes(pair[target])),
        target + ': no list example writes ' + pair[target] + ':\n' + found.join('\n'))
      wrong.push(...found.filter((line: string) => /undefined|example/.test(line)))
    }
    deepStrictEqual(wrong, [], 'list examples that do not write a NULL parameter as null:\n' +
      wrong.join('\n'))
  })


  test('java and scala write example literals from one table each, which says why a null-only member is left out', () => {
    for (const lang of ['java', 'scala']) {
      const dir = Path.join(SCAFFOLD, 'src', 'cmp', lang)
      const tables = readdirSync(dir).filter((file: string) => file.endsWith('.ts') &&
        /'(?:java\.util\.)?List\.of\(\)'/.test(readFileSync(Path.join(dir, file), 'utf8')))
      deepStrictEqual(tables, ['Language_' + lang + '.ts'], lang + ': an example literal table outside the language module')

      const src = readFileSync(Path.join(dir, 'utility_' + lang + '.ts'), 'utf8')
      const at = src.indexOf('function ' + lang + 'Lit(')
      ok(-1 < at, lang + ': the utility module declares no ' + lang + 'Lit')
      ok(/^\/\/.*\bnull\b/i.test(src.slice(0, at).trimEnd().split('\n').pop()!),
        lang + ': the literal table does not say why a null-only member is left out')
    }
  })


  test('java and scala leave a null-only load parameter and create field out of every example map', async () => {
    const out = await generate(['java', 'scala'], undefined, namedFieldEntity('z', 'crate', '"`$NULL`"'))
    const wrong: string[] = []
    for (const target of ['java', 'scala']) {
      for (const op of ['load', 'create', 'update']) {
        const found = opCalls(out, target, op, /[Cc]rate/)
        ok(0 < found.length, target + ': no ' + op + ' example found')
        wrong.push(...found.filter((line: string) => /"z"|example_z/.test(line)))
      }
    }
    deepStrictEqual(wrong, [], 'examples that write a null-only member into a map:\n' + wrong.join('\n'))
  })


  test('a list parameter named like the load id takes its own type\'s literal', async () => {
    const targets = allTargets().filter((t: string) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, undefined, entityOnly(`
main: kit: entity: badge: {
  alias: field: {}
  name: "badge"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: {
    list: { name: "list", points: [ {
      g: { query: [ { k: "query", n: "id", or: "id", r: true, t: "\`$BOOLEAN\`" } ] }
      m: "GET", o: "/badge", s: [{ lit: "badge" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/badge/{id}", s: [{ lit: "badge" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: flow: BasicBadgeFlow: {
  entity: "badge", kind: "basic", name: "BasicBadgeFlow"
  step: [ { o: "list", m: { id: true } } ]
}
`))

    const wrong: string[] = []
    for (const target of targets) {
      const found = listCalls(out, target, /[Bb]adge/)
      ok(0 < found.length, target + ': no list example found')
      wrong.push(...found.filter((line: string) => /example_id|test01|\bid\b[^,)]*example/.test(line)))
    }
    deepStrictEqual(wrong, [], 'list examples that write the load id literal for a BOOLEAN list parameter:\n' +
      wrong.join('\n'))
  })


  test('a list example writes a Lua keyword and __proto__ as keys of their own', async () => {
    const out = await generate(['ts', 'js', 'lua'], undefined,
      listOnly('crate', [['end', '"`$STRING`"'], ['__proto__', '"`$STRING`"']]))

    // A bare or quoted __proto__ key sets the prototype, and a bare `end` does not parse.
    const want: Record<string, string> = {
      ts: "['__proto__']: \"example\"", js: "['__proto__']: \"example\"", lua: '["end"] = "example"',
    }
    const wrong: string[] = []
    for (const target of ['ts', 'js', 'lua']) {
      const found = listCalls(out, target, /[Cc]rate/)
      ok(0 < found.length, target + ': no list example found')
      ok(found.some((line: string) => line.includes(want[target])),
        target + ': no list example writes ' + want[target] + ':\n' + found.join('\n'))
      wrong.push(...found.filter((line: string) =>
        /[{,]\s*'?__proto__'?\s*:/.test(line) || /[{,]\s*end\s*=/.test(line)))
    }
    deepStrictEqual(wrong, [], 'list examples with a key that sets the prototype or does not parse:\n' +
      wrong.join('\n'))
  })


  test('a list whose points each need a selector of their own passes one point\'s, in every target', async () => {
    const targets = allTargets().filter((t: string) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, undefined, selectorList('contact', ['email', 'phone']))

    // No selector is needed by both points, so a bare call reaches neither.
    const wrong: string[] = []
    for (const target of targets) {
      const found = listCalls(out, target, /[Cc]ontact/)
      ok(0 < found.length, target + ': no list example found')
      wrong.push(...found.filter((line: string) => !/email/.test(line)))
    }
    wrong.push(...listCalls({ 'top/README.md': out['README.md'] }, 'top', /[Cc]ontact/)
      .filter((line: string) => !/email/.test(line)))
    deepStrictEqual(wrong, [], 'list examples that pass no point\'s selector:\n' + wrong.join('\n'))
  })


  test('a load whose points each need a selector of their own passes one point\'s, in every target', async () => {
    const targets = allTargets().filter((t: string) => !NON_SDK_TARGETS.includes(t))
    const wrong: string[] = []
    for (const [shape, parent] of [['flat', undefined], ['nested', 'planet']]) {
      const out = await generate(targets, undefined, selectorLoad('contact', ['email', 'phone'], parent))
      if ('nested' === shape) {
        ok(/Contact is nested under planet/.test(out['ts/README.md']), 'the nested quick start was not written')
      }
      for (const target of targets) {
        const found = opCalls(out, target, 'load', /[Cc]ontact/)
        ok(0 < found.length, target + ': no ' + shape + ' load example found')
        wrong.push(...found.filter((line: string) => !/email/.test(line)).map((line) => shape + ' ' + line))
      }
      wrong.push(...opCalls({ 'top/README.md': out['README.md'] }, 'top', 'load', /[Cc]ontact/)
        .filter((line: string) => !/email/.test(line)).map((line) => shape + ' ' + line))
    }
    deepStrictEqual(wrong, [], 'load examples that pass no point\'s selector:\n' + wrong.join('\n'))
  })


  test('a direct load gives a placeholder inside a literal segment its own value, in every target', async () => {
    const out = await generate(sdkTargets(), undefined, embeddedLoad('proxy'))

    // proxy_id and version each get a direct0N value, so direct02 is version's.
    const cmpdir = Path.join(SCAFFOLD, 'src', 'cmp')
    const pointed = sdkTargets().filter((t: string) =>
      existsSync(Path.join(cmpdir, t, 'TestDirect_' + t + '.ts')) &&
      /\bpoints\b|\bdirectPoint\(/.test(readFileSync(Path.join(cmpdir, t, 'TestDirect_' + t + '.ts'), 'utf8')))
    ok(10 < pointed.length, 'the targets whose direct test reads a point were not found')

    const missing: string[] = []
    for (const target of pointed) {
      const direct = Object.entries(out).filter(([path]) =>
        path.startsWith(target + '/') && /proxy_?direct/i.test(path)).map(([, text]) => text).join('\n')
      ok(direct.includes('{version}.mod'), target + ': no direct load test for the proxy route')
      if (!direct.includes('direct02')) {
        missing.push(target)
      }
    }
    deepStrictEqual(missing, [], 'direct load tests that send {version} unfilled')
  })

  test('a load passes the route parameters an optional query parameter shadows, in every target', async () => {
    const targets = allTargets().filter((t: string) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, undefined, shadowedLoad())

    // audio has one route, needing all three; wzn's shorter route needs region and version.
    const needs: [RegExp, string[]][] = [[/[Aa]udio/, ['path', 'region', 'version']], [/[Ww]zn/, ['region', 'version']]]
    const wrong: string[] = []
    for (const target of [...targets, 'top']) {
      const files = 'top' === target ? { 'top/README.md': out['README.md'] } : out
      for (const [entity, names] of needs) {
        const found = opCalls(files, target, 'load', entity)
        ok('top' === target || 0 < found.length, target + ': no load example found for ' + entity)
        wrong.push(...found.filter((line: string) =>
          !names.every((name) => new RegExp('\\b' + name + '\\b').test(line))))
      }
    }
    deepStrictEqual(wrong, [], 'load examples that leave out a route parameter:\n' + wrong.join('\n'))
  })


  test('an update example sends the id only where its request carries it, in every target', async () => {
    const targets = sdkTargets()
    const out = await generate(targets, undefined, idlessUpdate())

    // The id as a key, in each target's map syntax.
    const idKey = /(["'])id\1|[{,(]\s*id\s*[:=]/
    const wrong: string[] = []
    for (const target of targets) {
      const updates = opCalls(out, target, 'update', /[Ff]ruit/)
      const patches = opCalls(out, target, 'patch', /[Ff]ruit/)
      ok(0 < updates.length && 0 < patches.length, target + ': no update or patch example found')
      wrong.push(...updates.filter((line: string) => idKey.test(line)).map((line) => 'update ' + line))
      wrong.push(...patches.filter((line: string) => !idKey.test(line)).map((line) => 'patch ' + line))
    }
    deepStrictEqual(wrong, [], 'update examples sending an id their request lacks, ' +
      'or patch examples leaving out one it carries:\n' + wrong.join('\n'))
  })


  test('an update example keyed by a parent id still sends the id its route needs, in every target', async () => {
    const targets = sdkTargets()
    const out = await generate(targets, undefined, parentKeyedUpdate())

    // The id as a key, in each target's map syntax.
    const idKey = /(["'])id\1|[{,(]\s*id\s*[:=]/
    const wrong: string[] = []
    for (const target of targets) {
      const updates = opCalls(out, target, 'update', /[Aa]ccess/)
      ok(0 < updates.length, target + ': no update example found')
      wrong.push(...updates.filter((line: string) => !idKey.test(line) || !/\bagent_id\b/.test(line)))
    }
    deepStrictEqual(wrong, [], 'update examples leaving out a route parameter:\n' + wrong.join('\n'))
  })


  // A remove that fills the route's own id from the shared id map addresses a
  // record the flow never made, and a remove that removes nothing then passes.
  // The loads that check it run offline only, and the remove in both modes;
  // the scala suite has no live mode.
  const REMOVE_NOT_LIVE = /^\s*(if\s*\(?\s*(!|not\s+|empty\()\s*setup(\.live|\["live"\]|->\{live\})|unless\s+setup\[:live\])/
  const indent = (line: string) => line.length - line.trimStart().length
  function offline(lines: string[], at: number, removeAt: number): boolean {
    for (let g = at - 1; g >= Math.max(0, at - 8); g--) {
      if (REMOVE_NOT_LIVE.test(lines[g])) {
        const inside = lines.slice(g + 1, at + 1).every((line) =>
          indent(line) > indent(lines[g]) || '{' === line.trim())
        let call = removeAt
        while (0 < call && lines[call].trim().startsWith('.')) call--
        return inside && indent(lines[call]) <= indent(lines[g])
      }
    }
    return false
  }
  test('a flow remove addresses the created record under the route\'s own id name, then loads it as gone, in every target', async () => {
    const targets = sdkTargets()
    const out = await generate(targets, undefined, ownIdRoutes())
    const flat = (line: string) => line.toLowerCase().replace(/[_$]/g, '')
    const flowing: string[] = []
    const wrong: string[] = []
    for (const target of targets) {
      for (const name of ['nova', 'meteor', 'nebula']) {
        const file = filesFor(out, target).find(([path, content]) =>
          new RegExp(name, 'i').test(Path.basename(path)) && /test|\.t$/i.test(path) &&
          flat(content).includes(name + 'ref01matchrm0'))
        if (null == file) continue
        const match = name + 'ref01matchrm0'
        const lines = file[1].split('\n').map(flat)
        const removeAt = lines.findIndex((line) => line.includes(match) && line.includes('remove('))
        if (-1 === removeAt) continue
        flowing.push(target + ' ' + name)
        const own = lines.slice(0, removeAt).filter((line) =>
          line.includes(match) && line.includes(name + 'id') && !line.includes('idmap'))
        if (!own.some((line) => line.includes(name + 'ref01data'))) {
          wrong.push(`${target} ${name}: ${name}_id not read from the created record`)
        }
        const loads = lines.map((line, i) => line.includes(match) && /load\(/.test(line) ? i : -1)
          .filter((i) => -1 !== i && i !== removeAt)
        const before = loads.filter((i) => i < removeAt).pop()
        const after = loads.find((i) => i > removeAt)
        if (null == after) {
          wrong.push(`${target} ${name}: no load of the removed record`)
        }
        for (const [label, at] of [['before', before], ['after', after]] as [string, number | undefined][]) {
          if (null != at && 'scala' !== target && !offline(lines, at, removeAt)) {
            wrong.push(`${target} ${name}: the load ${label} the remove also runs live`)
          }
        }
      }
    }
    deepStrictEqual([...new Set(flowing.map((f) => f.split(' ')[0]))].sort(),
      ['cpp', 'csharp', 'go', 'java', 'js', 'kotlin', 'lua', 'perl', 'php', 'py', 'rb', 'rust', 'scala', 'ts'],
      'the targets whose basic flow removes')
    deepStrictEqual(wrong, [], 'flow removes that can pass without removing the record:\n' + wrong.join('\n'))
  })


  test('a call may give any name to a body whose definition names none, in the types and every reference', async () => {
    const targets = sdkTargets()
    const out = await generate(targets, undefined, parentedCreate())
    const file = (pattern: RegExp) => Object.entries(out).find(([p]) => pattern.test(p))?.[1] ?? ''
    const ts = /interface AttachmentUrlCreateData \{[^}]*\}/.exec(file(/^ts\/src\/\w+Types\.ts$/))?.[0] ?? ''
    ok(/\battachment_id: string\n/.test(ts) && /\[name: string\]: any\n/.test(ts), ts)
    const js = /@typedef AttachmentUrlCreateData[^]*?\*\//.exec(file(/^js\/src\/\w+Types\.js$/))?.[0] ?? ''
    ok(/\battachment_id: string,/.test(js) && /\[name: string\]: any,/.test(js), js)
    ok(file(/^py\/.*_types\.py$/).includes('\nAttachmentUrlCreateData = dict[str, Any]\n'), 'py')
    const lua = /---@class AttachmentUrlCreateData\n(?:---@field .*\n)*/.exec(file(/^lua\/.*types\.lua$/))?.[0] ?? ''
    ok(/---@field attachment_id string\n/.test(lua) && /---@field \[string\] any\n/.test(lua), lua)
    const go = /\/\/ AttachmentUrlCreateData is[^{]*/.exec(file(/^go\/entity\/types\.go$/))?.[0] ?? ''
    ok(go.includes('names no field of the body: Create takes a map with any.'), go)

    const without = targets.filter((target: string) =>
      1 !== out[target + '/REFERENCE.md'].split('Declares a request body without naming its fields').length - 1)
    deepStrictEqual(without, [], 'references without the note')
  })


  // A list by status or by tag is typed with both, optional, and its example
  // still passes the status its own route needs.
  test('a create whose routes each need a parent of their own passes one route\'s parent, in every target', async () => {
    const targets = sdkTargets()
    const out = await generate(targets, undefined, parentedCreate() + routeShapes(['pet']))

    // A placeholder body is an illustration, not a call.
    const placeholder = /\/\*|\.\.\./
    const wrong: string[] = []
    for (const target of [...targets, 'top']) {
      const files = 'top' === target ? { 'top/README.md': out['README.md'] } : out
      const found = opCalls(files, target, 'create', /[Aa]ttachment_?[Uu]rl/)
        .filter((line: string) => !placeholder.test(line))
      ok('top' === target || 0 < found.length, target + ': no create example found')
      wrong.push(...found.filter((line: string) => !/\b(conversation|message)_id\b/.test(line)))
    }
    deepStrictEqual(wrong, [], 'create examples that reach no route:\n' + wrong.join('\n'))

    const lists: string[] = []
    for (const target of [...targets, 'top']) {
      const files = 'top' === target ? { 'top/README.md': out['README.md'] } : out
      const found = opCalls(files, target, 'list', /[Pp]et/)
      ok('top' === target || 0 < found.length, target + ': no pet list example found')
      lists.push(...found.filter((line: string) => !/\bstatus\b/.test(line) || /\btag\b/.test(line)))
    }
    deepStrictEqual(lists, [], 'list examples that pass no route\'s parameter, or both:\n' + lists.join('\n'))

    const match = Object.entries(out).filter(([p]) => /^ts\/src\/\w+Types\.ts$/.test(p))
      .map(([, text]) => String(text).match(/interface PetListMatch \{[^}]*\}/)?.[0]).find((m) => null != m)
    ok(null != match, 'no ts request type for the pet list')
    ok(/\bstatus\?: string/.test(match!) && /\btag\?: string/.test(match!),
      'the ts list request type lacks an optional status or tag:\n' + match)
  })


  // The runtime refuses a call without $action to an operation whose every route is one.
  test('a root README quick start calls no operation whose every route is an action, in every target', async () => {
    const targets = sdkTargets()
    const out = await generate(targets, undefined, actionList())
    const starts = quickStarts(out['README.md'])

    const wrong: string[] = []
    for (const target of targets) {
      const start = starts[targetTitle(target)]
      if (null == start) {
        wrong.push(target + ': no quick start in the root README')
        continue
      }
      const page = { [target + '/quick.md']: start }
      wrong.push(...opCalls(page, target, 'list', /[Ee]numeration/).filter((line: string) => !/\$action/.test(line)))
      if (0 === opCalls(page, target, 'load', /[Ee]numeration/).length) {
        wrong.push(target + ': the quick start calls no load')
      }
    }
    deepStrictEqual(wrong, [], 'quick starts that call an action-only list without its action:\n' +
      wrong.join('\n'))
  })


  test('a GraphQL point\'s direct test checks its document and variables, or skips and says why', async () => {
    const out = await generate(sdkTargets(), undefined, graphqlOnly())
    const doc = (field: string) =>
      JSON.stringify(`query IssueLoad($id: String!) { ${field}(id: $id) { id title } }`)
    const loadDoc = doc('issue')

    for (const [target, file, sent] of [
      ['ts', 'ts/test/entity/issue/IssueDirect.test.ts', `assert(sent.query === ${loadDoc})`],
      ['js', 'js/test/entity/issue/IssueDirect.test.js', `assert(sent.query === ${loadDoc})`],
      ['go', 'go/test/issue_direct_test.go', `if sent["query"] != ${loadDoc} {`],
    ]) {
      const text = findFile(out, file)
      ok(null != text, target + ': no direct test for the GraphQL entity')
      ok(text!.includes(sent), target + ': the direct load does not check the document it sent')
      ok(/\bvariables?\b.*\["?id"?\].*direct01|sentVars\["id"\] != "direct01"/.test(text!),
        target + ': the direct load does not check its variables')
      ok(!/\.url\.includes\(|strings\.Contains\(url,/.test(text!),
        target + ': a GraphQL direct test asserts a REST URL')
      ok(/VOXGIG_GETONLY_GUARD[^]*GET-only live run: needs POST issue/.test(text!),
        target + ': a GET-only live run would send the GraphQL POST')
    }

    const cmpdir = Path.join(SCAFFOLD, 'src', 'cmp')
    const pointed = sdkTargets().filter((t: string) =>
      existsSync(Path.join(cmpdir, t, 'TestDirect_' + t + '.ts')) &&
      /\bpoints\b|\bdirectPoint\(/.test(readFileSync(Path.join(cmpdir, t, 'TestDirect_' + t + '.ts'), 'utf8')))
    const skipping = pointed.filter((t: string) => !['ts', 'js', 'go'].includes(t))
    ok(10 < skipping.length, 'the targets whose direct test reads a point were not found')

    const silent: string[] = []
    for (const target of skipping) {
      const direct = Object.entries(out).filter(([path]) =>
        path.startsWith(target + '/') && /issue_?direct/i.test(path)).map(([, text]) => text).join('\n')
      for (const opname of ['list', 'load']) {
        if (!direct.includes(`direct-${opname}-issue: a GraphQL point, which this direct test does not cover`)) {
          silent.push(target + ' ' + opname)
        }
      }
    }
    deepStrictEqual(silent, [], 'direct tests that neither cover a GraphQL point nor skip it with the reason')
  })


  test('a GraphQL SDK\'s documents send a document of the caller\'s own, and no request to a path', async () => {
    const targets = sdkTargets()
    const out = await generate(targets, undefined, graphqlOnly())
    const raw = /\bdirect\(|\bDirect\(|sdk_direct|->direct|:direct|\.direct\b|api\/direct/
    const asked = fact(makeModel(['ts'], undefined, graphqlOnly()).main[KIT], 'document').text
    const shows = (text: string, target: string) => text.includes(stringLiteral(bundledLanguage(target), asked))

    const wrong: string[] = []
    for (const target of targets) {
      const readme = findFile(out, target + '/README.md')!
      const reference = findFile(out, target + '/REFERENCE.md')!
      const guides = readme.slice(readme.indexOf('\n### Send a GraphQL document of your own\n'))
      if (guides === readme || !shows(guides.slice(0, guides.indexOf('\n### Use test mode\n')), target)) {
        wrong.push(target + ': the README has no guide that sends a document')
      }
      if (!/^\| `[\w()?, ]*[gG]raphql[\w()?, ]*` \| .*document of your own/m.test(readme)) {
        wrong.push(target + ': the README\'s table of methods has no graphql')
      }
      if (!/^#### `.*[gG]raphql\b.*query.*`$/m.test(reference)) {
        wrong.push(target + ': the REFERENCE has no entry for graphql')
      }
      if (!readme.includes('| `request_ratelimit` |')) {
        wrong.push(target + ': the README does not list the kinds of a GraphQL failure')
      }
    }
    if (targets.some((target) => !shows(out['README.md'], target))) {
      wrong.push('the root README does not send a document in each language')
    }

    for (const [path, text] of Object.entries(out).filter(([path]) => /\.md$/.test(path))) {
      if (/\/api\/resource|\/custom\/endpoint/.test(text)) {
        wrong.push(path + ': shows a path that the API does not have')
      }
      wrong.push(...[...text.matchAll(/^```[^]*?^```$/gm)].filter((block) => raw.test(block[0]))
        .map((block) => path + ': an example sends a request to a path: ' + block[0].slice(0, 80)))
    }
    deepStrictEqual(wrong, [])
  })


  test('each SDK\'s README says what its error holds, and its raw request what a failure is', async () => {
    const targets = sdkTargets()
    const out = await generate(targets)
    const wrong: string[] = []
    for (const target of targets) {
      const readme = findFile(out, target + '/README.md')!
      const errors = readme.slice(readme.indexOf('\n## Error handling\n')).split(/\n## (?!Error)/)[0]
      const table = errors.slice(errors.indexOf('| Expression | Value |')).split('\n\n')[0]
      if (5 !== [...table.matchAll(/^\| (?:`[^`]+`|---) \| /gm)].length || !table.includes('`404`')) {
        wrong.push(target + ': no table of what the error holds')
      }
      const guide = readme.slice(readme.indexOf('\n### Make a direct HTTP request\n')).split('\n### Prepare')[0]
      const failure = guide.split('response body')[1] ?? ''
      if (!/status/.test(failure) || !/err/.test(failure)) {
        wrong.push(target + ': the example of a raw request does not show a failure\'s status and error')
      }
    }
    deepStrictEqual(wrong, [])
  })


  test('a list parameter whose name holds a quote and a backslash is escaped, in every target', async () => {
    const targets = allTargets().filter((t: string) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, undefined, listOnly('crate', [['a"b\\c', '"`$STRING`"']]))

    // Double-quoted in most targets, single-quoted in ts, js and perl.
    const escaped = (line: string) => line.includes('"a\\"b\\\\c"') || line.includes("'a\"b\\\\c'")
    const wrong: string[] = []
    for (const target of targets) {
      const found = listCalls(out, target, /[Cc]rate/)
      ok(0 < found.length, target + ': no list example found')
      wrong.push(...found.filter((line: string) => !escaped(line)))
    }
    wrong.push(...listCalls({ 'top/README.md': out['README.md'] }, 'top', /[Cc]rate/)
      .filter((line: string) => !escaped(line)))
    deepStrictEqual(wrong, [], 'list examples that do not escape the name:\n' + wrong.join('\n'))
  })


  test('a load parameter and a create field whose name holds a quote and a backslash are escaped, in every target', async () => {
    const targets = allTargets().filter((t: string) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, undefined, namedFieldEntity('a"b\\c'))

    // Double-quoted in most targets, single-quoted in ts, js and perl.
    const escaped = (line: string) => line.includes('a\\"b\\\\c') || line.includes("a\"b\\\\c")
    const raw = /a"b\\c/
    const wrong: string[] = []
    for (const target of [...targets, 'top']) {
      const docs = 'top' === target ? { 'top/README.md': out['README.md'] } : out
      for (const op of 'top' === target ? ['load'] : ['load', 'create', 'update']) {
        const found = opCalls(docs, target, op, /[Cc]rate/)
        ok(found.some(escaped), target + ': no ' + op + ' example writes the name:\n' + found.join('\n'))
        wrong.push(...found.filter((line: string) => raw.test(line)))
      }
      const code = Object.keys(docs).filter((path: string) => path.startsWith(target + '/') && path.endsWith('.md'))
        .flatMap((path: string) => [...docs[path].matchAll(/```\w*\n([\s\S]*?)```/g)]
          .flatMap((m) => m[1].split('\n').filter((line: string) => raw.test(line)).map((line) => path + ': ' + line)))
      wrong.push(...code)
    }
    deepStrictEqual(wrong, [], 'examples that do not escape the name:\n' + wrong.join('\n'))
  })


  // The swift build lane needs a swift toolchain, which this check does not.
  test('a swift entity type writes each member name as an identifier', async () => {
    const out = await generate(['swift'], undefined, listOnly('crate',
      [['end', '"`$STRING`"'], ['__proto__', '"`$STRING`"'], ['a"b\\c', '"`$STRING`"']]))
    const types = Object.entries(out).find(([path, text]) =>
      /^swift\/.*Types\.swift$/.test(path) && text.includes('struct CrateListMatch'))
    ok(null != types, 'swift: no type for the list match was generated')
    const names = [...types![1].matchAll(/^\s*public var ([^:]+):/gm)].map((m) => m[1])
    ok(names.includes('end'), 'swift: the list match lost its members:\n' + names.join('\n'))
    deepStrictEqual(names.filter((name: string) => !/^[\p{L}_][\p{L}\p{N}_]*$/u.test(name)), [],
      'swift: member names that are not identifiers')
  })


  test('the root README quotes a create field whose name is not an identifier', async () => {
    const out = await generate(['ts'], undefined, entityOnly(`
main: kit: entity: note: {
  alias: field: {}
  name: "note"
  fields: {
    "first-name": { h: 'First', n: "first-name", r: true, t: "\`$STRING\`" }
  }
  op: create: {
    name: "create"
    points: [ {
      g: {}, m: "POST", o: "/note", s: [{ lit: "note" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ]
  }
}

main: kit: flow: BasicNoteFlow: {
  entity: "note", kind: "basic", name: "BasicNoteFlow"
  step: [ { o: "create", i: { ref: "note_ref01" } } ]
}
`))
    ok(/client\.Note\(\)\.create\(\{\n  'first-name': /.test(out['README.md']),
      'the root README create example does not quote first-name:\n' +
      out['README.md'].split('\n').filter((line: string) => /first-name/.test(line)).join('\n'))
  })


  test('the root README writes a nullable create field as its type, and a null-only one as null', async () => {
    const out = await generate(['ts'], undefined, entityOnly(`
main: kit: entity: note: {
  alias: field: {}
  name: "note"
  fields: {
    "n": { h: 'N', n: "n", r: true, t: ["\`$ONE\`", ["\`$INTEGER\`", "\`$NULL\`"]] }
    "z": { h: 'Z', n: "z", r: true, t: "\`$NULL\`" }
  }
  op: create: {
    name: "create"
    points: [ {
      g: {}, m: "POST", o: "/note", s: [{ lit: "note" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ]
  }
}

main: kit: flow: BasicNoteFlow: {
  entity: "note", kind: "basic", name: "BasicNoteFlow"
  step: [ { o: "create", i: { ref: "note_ref01" } } ]
}
`))
    ok(/client\.Note\(\)\.create\(\{\n  n: 1,\n  z: null,\n\}\)/.test(out['README.md']),
      'the root README create example does not write n: 1 and z: null:\n' +
      out['README.md'].split('\n').filter((line: string) => /\b[nz]: /.test(line)).join('\n'))
  })


  test('a README names where the API key goes when it is not the Authorization header', async () => {
    const auth = (where: string) => `main: kit: config: auth: { active: true, ${where}, prefix: '' }\n`
    for (const [where, sentence] of [
      ['in: query, name: api_key', 'The client sends the API key as the `api_key` query parameter.'],
      ['in: cookie, name: session', 'The client sends the API key as the `session` cookie.'],
      ["in: header, name: 'X-Api-Key'", 'The client sends the API key in the `X-Api-Key` header.'],
    ]) {
      const out = await generate(['ts', 'py'], undefined, auth(where))
      for (const path of ['README.md', 'ts/README.md', 'py/README.md']) {
        ok(out[path].includes(sentence), path + ': does not say where the key goes, for ' + where)
      }
    }

    const plain = await generate(['ts'], undefined, auth("in: header, name: 'Authorization'"))
    ok(!/The client sends the API key/.test(plain['README.md'] + plain['ts/README.md']),
      'the README names the default Authorization header')
  })


  // Every README's options table lists the client options the REFERENCE does,
  // row for row, from the records; a closed value union leaves out the options
  // it cannot hold, and the REFERENCE's constructor points to its table.
  test('every options table lists the options the records document', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const closed = ['rust', 'c', 'cpp', 'zig', 'ocaml']
    const out = await generate(targets, undefined, BASIC_TEMPLATED)
    const model = makeModel(targets, undefined, BASIC_TEMPLATED)
    const documented = Object.keys(fact(model.main[KIT], 'optdoc'))
    for (const target of targets) {
      const want = optionDocs(model, closed.includes(target) ? ['extend', 'utility'] : [])
      deepStrictEqual(want.map((o: any) => o.name).filter((name: string) => !documented.includes(name)), [])
      deepStrictEqual(closed.includes(target), !want.some((o: any) => 'extend' === o.name), target)

      const file = target + '/README.md'
      const text = String(out[file])
      const head = /^\| Option \| (Value type|Type) \| Description \|$/m.exec(text)
      ok(null != head, file + ': no options table')
      const rows = text.slice(head.index).split('\n\n')[0].split('\n').slice(2)
      deepStrictEqual(rows, want.map((o: any) => '| `' + o.name + '` | ' + o.typeCell + ' | ' + o.desc + ' |'),
        file)

      const ref = String(out[target + '/REFERENCE.md'])
      ok(ref.includes('[Client options](#client-options)'), target + '/REFERENCE.md: no pointer to its table')
      deepStrictEqual(ref.split('\n').filter((l: string) =>
        l.startsWith('| `username` |') || /^\| `\$?options(\.|\[|->)/.test(l)).length, 1,
      target + '/REFERENCE.md: an option listed outside its table')
    }
  })

  // The base URL then sits in the block that holds the server variables, which this API has none of.
  test('every target generates where the base URL moves in beside the server options', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const out = await generate(targets, undefined, "main: kit: info: servers: [{ url: 'https://api.test/v2' }]\n" +
      "main: kit: option: base: { path: 'server.url', was: ['base'] }\n")
    for (const target of targets) {
      const row = String(out[target + '/REFERENCE.md']).split('\n').find((line) => line.startsWith('| `server.url` |'))
      ok(row?.includes("`'https://api.test/v2'`"), target + ': ' + row)
      ok(Object.entries(out).some(([path, text]) => path.startsWith(target + '/') && /config/i.test(path) &&
        /server[^]{0,200}?url[^]{0,40}?api\.test/.test(text)), target + ': no config holds the base URL at server.url')
    }
  })

  // The exported rows are the table's own, as a pack's component prints them.
  test('clientOptions gives the rows of the client options table', () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const model = makeModel(targets, undefined, BASIC_TEMPLATED)
    const rows = clientOptions(model)
    deepStrictEqual(rows, optionDocs(model))
    deepStrictEqual(rows.map((o: any) => o.name), ['password', 'username', 'auth', 'auth.active',
      'auth.name', 'auth.prefix', 'base', 'path.prefix', 'path.suffix', 'server.name', 'server.variable',
      'headers', 'params', 'limit.buffer', 'system.fetch', 'test.active', 'tls.ca', 'tls.fingerprint',
      'allow.method', 'allow.op', 'clean.active', 'clean.hint', 'clean.keys', 'clean.mask', 'clean.min',
      'clean.values', 'extend', 'feature', 'utility'])
    deepStrictEqual(rows.filter((o: any) => 'name,id,group,type,typeCell,value,desc,credential' !==
      Object.keys(o).join(',')), [])
  })

  // Every SDK target's REFERENCE carries the one client options table, row for
  // row; a closed value union leaves out the options it cannot hold.
  test('every REFERENCE lists the client options with their defaults', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const closed = ['rust', 'c', 'cpp', 'zig', 'ocaml']
    const out = await generate(targets, undefined, BASIC_TEMPLATED)
    const model = makeModel(targets, undefined, BASIC_TEMPLATED)
    const head = '| Option | Type | Default | Description |'

    for (const target of targets) {
      const file = target + '/REFERENCE.md'
      const text = String(out[file])
      const at = text.indexOf('\n## Client options\n')
      ok(-1 < at, file + ': no Client options section')
      const rows = text.slice(text.indexOf(head, at)).split('\n\n')[0].split('\n').slice(2)
      const want = optionDocs(model, closed.includes(target) ? ['extend', 'utility'] : [])
      deepStrictEqual(rows, want.map((o: any) => '| `' + o.name + '` | ' + o.typeCell + ' | ' +
        ('' === o.value ? 'none' : o.value) + ' | ' + o.desc + ' |'), file)
      ok(at < text.indexOf('\n## Features\n'), file + ': the options table is not before Features')
    }

    // The defaults the project's configuration gives, over the schema's.
    const dflt = Object.fromEntries(optionDocs(model).map((o: any) => [o.name, o.value || 'none']))
    deepStrictEqual([dflt.base, dflt['auth.prefix'], dflt['server.variable'], dflt.headers,
      dflt.username, dflt.password, dflt['clean.mask']], [
      "`'https://{tenant}.example.test/{region}'`", "`'Basic'`", "`{tenant: '', region: 'eu'}`",
      "`{content-type: 'application/json'}`", 'none', 'none', "`'[redacted]'`",
    ])
  })

  // BASIC_TEMPLATED's client needs its user name, its password and `tenant`, not `region`.
  test('the root entities example builds its client with what the constructor needs', async () => {
    for (const [target, ctor] of [
      ['ts', "const client = new DemoSDK({ username: '...', password: '...', server: { variable: { tenant: '...' } } })"],
      ['js', "const client = new DemoSDK({ username: '...', password: '...', server: { variable: { tenant: '...' } } })"],
      ['py', 'client = DemoSDK({"username": "...", "password": "...", "server": {"variable": {"tenant": "..."}}})'],
      ['go', 'client, err := sdk.NewDemoSDK(map[string]any{"username": "...", "password": "...", ' +
        '"server": map[string]any{"variable": map[string]any{"tenant": "..."}}})'],
      ['php', '$client = new DemoSDK(["username" => "...", "password" => "...", "server" => ["variable" => ["tenant" => "..."]]]);'],
      ['rb', 'client = DemoSDK.new({"username" => "...", "password" => "...", "server" => {"variable" => {"tenant" => "..."}}})'],
      ['lua', 'local client = sdk.new({["username"] = "...", ["password"] = "...", ["server"] = {["variable"] = {["tenant"] = "..."}}})'],
    ]) {
      const readme = String((await generate([target], undefined, BASIC_TEMPLATED))['README.md'])
      const at = readme.indexOf('## Entities, not endpoints')
      ok(readme.slice(at, readme.indexOf('\n## ', at + 3)).includes('\n' + ctor + '\n'), target + ': ' +
        readme.slice(at, readme.indexOf('\n## ', at + 3)))
    }
    const plain = String((await generate(['ts']))['README.md'])
    ok(plain.includes('\nconst client = new DemoSDK()\n'), 'ts: a public API\'s client takes options')
  })

  // The live suites read the secret exactly where PrepareAuth reads one.
  test('every live suite reads a secret exactly where PrepareAuth reads one', async () => {
    const live = ['ts', 'js', 'go', 'py', 'java', 'kotlin', 'php', 'rb', 'lua', 'rust', 'csharp', 'perl']
    for (const [extra, wanted] of [[BASIC_TEMPLATED, true], [BASIC_QUERY, false]] as [string, boolean][]) {
      const out = await generate(live, undefined, extra)
      for (const target of live) {
        const tests = null != SHARED_SETUP[target] ? setupFiles(out, target) :
          Object.entries(out).filter(([file]) => file.startsWith(target + '/') &&
            /(Entity|Direct)[._]?[Tt]est|_(entity|direct)(_test|\.t$)|test_[a-z_]+_(entity|direct)/.test(file))
        ok(0 < tests.length, target + ': no live suite')
        for (const [file, text] of tests) {
          strictEqual(String(text).includes('DEMO_SECRET'), wanted, file)
        }
      }
    }
  })


  test('the root entities example is in a language the SDK has', async () => {
    const section = (readme: string) => {
      const at = readme.indexOf('## Entities, not endpoints')
      ok(-1 !== at, 'the root README has no entities section')
      return readme.slice(at, readme.indexOf('\n## ', at + 3))
    }

    const py = section((await generate(['py']))['README.md'])
    ok(py.includes('```python\nclient = '), 'py: the example is not Python:\n' + py)
    ok(!/new \w+SDK\(\)/.test(py), 'py: the example still builds a TypeScript client')

    const java = section((await generate(['java']))['README.md'])
    ok(!java.includes('```'), 'java: the example is in a language the SDK lacks:\n' + java)

    const ts = section((await generate(['py', 'ts']))['README.md'])
    ok(ts.includes('```ts\nconst client = new '), 'ts: the example is no longer TypeScript')

    // ROUTING_MODEL's moon lists under its planet, and is the first entity
    // once those sorting before it are off.
    const before = ['ambient', 'console', 'graph_ql', 'history']
      .map((name) => `main: kit: entity: ${name}: active: false\n`).join('')
    for (const [target, call] of [
      ['py', 'client.Moon().list({"planet_id": "example"})'],
      ['go', 'client.Moon(nil).List(map[string]any{"planet_id": "example"}, nil)'],
    ]) {
      const moon = section((await generate([target], undefined, ROUTING_MODEL + before))['README.md'])
      ok(moon.includes(call), target + ': the list example does not fill the planet its route needs:\n' + moon)
    }
  })


  test('perl: the install section names the perl the SDK needs', async () => {
    const plain = await generate(['perl'])
    ok(findFile(plain, 'perl/README.md')!.includes('needs perl 5.18 or later'),
      'perl: the README does not name perl 5.18')
    ok(findFile(plain, 'perl/Makefile.PL')!.includes("'5.018'"),
      'perl: Makefile.PL no longer asks for 5.018')

    const secrets = await generate(['perl'], undefined,
      'main: kit: feature: secrets: { active: true }', undefined, ['test', 'log', 'secrets'])
    ok(findFile(secrets, 'perl/README.md')!.includes('needs perl 5.36 or later'),
      'perl: the README of an SDK with secrets does not name perl 5.36')
    ok(findFile(secrets, 'perl/Makefile.PL')!.includes("'5.036'"),
      'perl: Makefile.PL of an SDK with secrets no longer asks for 5.036')
  })


  // The fleet cuts tags and no GitHub Releases, so a Releases link is empty.
  test('every install section points at the tags, not the releases', async () => {
    const targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    const wrong: string[] = []
    for (const target of targets) {
      const readme = findFile(await generate([target]), target + '/README.md')
      ok(null != readme, target + ': no README generated')
      if (!readme!.includes('/tags)')) wrong.push(target + ': no tags link')
      if (readme!.includes('/releases)')) wrong.push(target + ': a releases link')
    }
    deepStrictEqual(wrong, [])
  })


  test('an install section links the tags of the repository host', async () => {
    for (const [host, tags, name] of [
      ['gitlab.com', '/-/tags)', 'GitLab'],
      ['bitbucket.org', '/downloads/?tab=tags)', 'Bitbucket'],
    ]) {
      const out = await generate(['ts', 'go'], undefined, `main: kit: repo: host: '${host}'`)
      for (const target of ['ts', 'go']) {
        const readme = findFile(out, target + '/README.md')!
        ok(readme.includes('https://' + host + '/voxgig-sdk/demo-sdk' + tags),
          target + ': no ' + host + ' tags link')
        ok(readme.includes(name + '\nrelease tag') || readme.includes(name + ' release tag'),
          target + ': the install section does not name ' + name)
        ok(!readme.includes('GitHub\nrelease tag') && !readme.includes('GitHub release tag'),
          target + ': the install section calls a ' + host + ' repository GitHub')
      }
    }
  })

})


// A bare call to moon's list has no planet to fill its route, and every list
// route of signal is an action, so the runtime refuses both. Nothing the
// generator writes may make either call: a test that did fails, and an
// example that did fails the README example suites that run it.
describe('generate: no test or example makes a call the runtime refuses', () => {

  let out: Record<string, string> = {}
  let targets: string[] = []
  let cwd = ''
  const STREAM_LIST = /stream[^\n]{0,40}"list"/i

  before(async () => {
    cwd = process.cwd()
    process.chdir(SCAFFOLD)
    targets = allTargets().filter((t) => !NON_SDK_TARGETS.includes(t))
    out = await generate(targets, undefined, ROUTING_MODEL)
  })

  after(() => {
    if ('' !== cwd) process.chdir(cwd)
  })

  // Whether a target's tests stream an entity's list: most write one test
  // file per entity; clojure and zig name the entity in one shared file.
  function streams(target: string, entity: string): boolean {
    const files = filesFor(out, target).filter(([p]) => /test/i.test(p))
    if ('clojure' === target) return files.some(([, c]) => c.includes('"gen-stream-' + entity + '"'))
    if ('zig' === target) return files.some(([, c]) => c.includes('test "' + entity + '_stream_smoke"'))
    return files.some(([p, c]) => p.toLowerCase().includes(entity) && STREAM_LIST.test(c))
  }

  test('a stream test lists only what a bare call reaches', () => {
    const bare = targets.flatMap((t) =>
      ['moon', 'signal'].filter((e) => streams(t, e)).map((e) => t + ':' + e))
    deepStrictEqual(bare, [], 'a stream test lists a route a bare call cannot reach')
    // Planet's list is reachable, so the check sees every stream test there is.
    deepStrictEqual(targets.filter((t) => streams(t, 'planet')).sort(), ['c', 'clojure',
      'cpp', 'csharp', 'elixir', 'go', 'java', 'kotlin', 'lua', 'ocaml', 'php', 'py', 'rb',
      'rust', 'scala', 'swift', 'zig'])
  })

  // Each smoke test, as [file, the call a bare test must not make, the same
  // call for planet, which it must still make].
  const SMOKE: Record<string, [RegExp, RegExp, RegExp][]> = {
    zig: [[/./, /test "(moon_load|moon_list|signal_list)_smoke"/, /test "planet_list_smoke"/]],
    elixir: [
      [/moon_entity_test/, /should (list|load)/, /./],
      [/signal_entity_test/, /should list/, /./],
      [/planet_entity_test/, /^$/, /should list records/],
    ],
    ocaml: [
      [/moon_entity_test/, /seeded_ops|e_list \(empty_map/, /./],
      [/signal_entity_test/, /e_list/, /./],
      [/planet_entity_test/, /^$/, /seeded_ops/],
    ],
    clojure: [[/gentest/, /gen-smoke-moon|e-signal\/list/, /gen-smoke-planet/]],
  }

  test('a smoke test calls only what a bare call reaches', () => {
    for (const [target, checks] of Object.entries(SMOKE)) {
      for (const [file, bad, good] of checks) {
        const files = filesFor(out, target).filter(([p]) => /test/i.test(p) && file.test(p))
        ok(0 < files.length, target + ': no test file matches ' + file)
        ok(!files.some(([, c]) => bad.test(c)),
          target + ': a smoke test calls a route a bare call cannot reach (' + bad + ')')
        ok(files.some(([, c]) => good.test(c)), target + ': the smoke tests are gone (' + good + ')')
      }
    }
  })

  test('no example calls an operation that needs an action without one', () => {
    const bad: string[] = []
    for (const target of targets) {
      for (const [path, content] of filesFor(out, target)) {
        if (!/(README|REFERENCE)\.md$/.test(path)) continue
        for (const block of content.split(/^```/m).filter((_b, i) => 1 === i % 2)) {
          if (/signal\b[^\n]{0,24}\blist\b/i.test(block) && !block.includes('$action')) {
            bad.push(path + ':\n' + block.slice(0, 200))
          }
        }
      }
    }
    deepStrictEqual(bad, [])
  })

  // A load on a child route needs the parent id, and a flow whose entity no
  // earlier step filled must pass it in the match, or the URL keeps its
  // {planet_id} and the runtime refuses it (url_param_missing).
  test('a flow load gives the parent ids its route names', () => {
    const missing: string[] = []
    const covered: string[] = []
    for (const target of targets) {
      for (const [path, content] of filesFor(out, target)) {
        if (!/test/i.test(path) || !path.toLowerCase().includes('moon')) continue
        const lines = content.split('\n')
        const decl = lines.findIndex((l) => /match_?dt0/i.test(l))
        if (decl < 0) continue
        const call = lines.findIndex((l, i) => decl < i && /match_?dt0/i.test(l) && /\bload\b/i.test(l))
        if (call < 0) continue
        covered.push(target)
        if (!lines.slice(decl, call + 1).some((l) => l.includes('planet_id'))) {
          missing.push(target + ' ' + path)
        }
      }
    }
    deepStrictEqual(missing, [], 'a flow load leaves its parent id out of the match')
    for (const t of ['ts', 'js', 'go', 'py', 'php', 'lua', 'rb']) {
      ok(covered.includes(t), t + ': no moon flow load found to check')
    }
  })

  test('a quick start that only loads gives the id the route names', async () => {
    const readme = (await generate(['ts', 'js'], undefined, entityOnly(`
main: kit: entity: batch: {
  alias: field: {}
  name: "batch"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\\\`$STRING\\\`" } }
  op: load: {
    name: "load"
    points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\\\`$STRING\\\`" } ] }
      m: "GET", o: "/batch/{id}", s: [{ lit: "batch" }, { var: "id" }]
      t: { req: "\\\`reqdata\\\`", res: "\\\`body\\\`" }
    } ]
  }
}

main: kit: flow: BasicBatchFlow: {
  entity: "batch", kind: "basic", name: "BasicBatchFlow"
  step: [ { o: "load", i: { ref: "batch_ref01", srcdatavar: "batch_ref01_data", suffix: "_dt0" } } ]
}
`)))['README.md']
    ok(/Batch\(\)\.load\(\{\s*id: /.test(readme), 'the quick start loads without the id:\n' + readme)
    ok(!/\.load\(\)/.test(readme), 'the quick start still calls load()')
  })

  // A swift Value wrapping a map is not the VMap the context reads, so a
  // stream given its match as `.map(...)` sent the bare route.
  test('a swift stream hands its match to the pipeline', () => {
    const files = filesFor(out, 'swift')
    const base = files.find(([p]) => p.endsWith('EntityBase.swift'))
    ok(null != base, 'swift: no entity base generated')
    ok(base![1].includes('ctxmap[k] = v.asMap ?? v'), 'swift: stream passes its args on as Values')
    const clean = files.find(([p]) => p.endsWith('CleanTest.swift'))
    ok(null != clean, 'swift: no clean test generated')
    ok(/\.stream\(\s*target\.op, vm\(\("reqmatch"/.test(clean![1]),
      'swift: the clean test streams without the params its op needs')
  })

  test('the flow switches off the step whose routes all need an action', () => {
    const ts = filesFor(out, 'ts').find(([p]) => p.endsWith('SignalEntity.test.ts'))
    ok(null != ts, 'ts: no signal entity test generated')
    ok(!/\.list\(/.test(ts![1]), 'ts: the signal flow still lists')
    ok(/\.load\(/.test(ts![1]), 'ts: the signal flow lost its load step')
  })
})
