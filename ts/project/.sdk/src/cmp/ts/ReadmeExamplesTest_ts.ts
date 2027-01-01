
import {
  cmp, Content, File, fact, featureDocs, entitySession, optionPairs, optionPath,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { fileSeed } from './fileexample_ts'

import { jsObject } from './Language_ts'


const ReadmeExamplesTest = cmp(function ReadmeExamplesTest(props: any) {
  const { target, ctx$: { model } } = props
  // The root README where the run writes one beside this target, and the
  // target's own documents where it writes them.
  const link = fact(target, 'link').readme
  const own = fact(target, 'phase').readme
  if ('' === link && !own) {
    return
  }
  const Name = model.const.Name

  // Seed a fixture for every active entity so list()/load() resolve
  // offline in test mode with no network. Keyed by the entity's model
  // name (the same key the test-mode transport looks up), and the record
  // carries the entity's declared identity field as well as `id`.
  const entity = getModelPath(model, `main.${KIT}.entity`)
  const seedEntities: Record<string, any> = {}
  Object.values(entity).forEach((e: any) => {
    if (e && false !== e.active && 'string' === typeof e.name) {
      const idField = e.id?.field
      seedEntities[e.name] = {
        test01: 'string' === typeof idField && '' !== idField
          ? { id: 'test01', [idField]: 'test01' } : { id: 'test01' },
      }
    }
  })
  // The records and slot content the file examples read.
  const files = fileSeed(model, Object.values(entity)
    .filter((e: any) => e && false !== e.active && 'string' === typeof e.name), target)
  for (const [name, records] of Object.entries(files.entity)) {
    seedEntities[name] = { ...seedEntities[name], ...records }
  }
  const seedLiteral = JSON.stringify({
    entity: seedEntities,
    ...(0 < Object.keys(files.binary).length ? { binary: files.binary } : {}),
    ...(null == files.net ? {} : { net: files.net }),
  })
  const sessions = Object.values(entity)
    .filter((e: any) => e && false !== e.active && null != entitySession(e))
    .map((e: any) => e.Name).sort()
  // The examples of an SDK with the binary feature turn it on.
  const sdkopts = featureDocs(model, target).some((f: any) => 'binary' === f.name) ?
    jsObject(optionPairs(model, [['feature.binary.active', 'true']])) : 'undefined'
  const authActive = optionPath(model, 'auth.active')
  const credhint = null == authActive ? '\'Pass the credential it names.\'' :
    '\'Pass the credential it names, or set ' + authActive + ' to false for a client that calls only \' +\n' +
    '      \'operations needing none.\''
  const kit = model.main[KIT]
  const credentials = [...new Set([fact(kit, 'auth'), ...fact(kit, 'schemes')]
    .flatMap((s: any) => s.needs))].sort()

  File({ name: 'readme_examples.test.ts' }, () => {
    Content(`// Completeness gate over every TypeScript example in this SDK's docs.
//
// Covers all THREE documentation files — the repo root README.md, this
// target's README.md, and its REFERENCE.md. Every fenced \`\`\`ts block in
// every one is put through the same pipeline:
//
//  (1) TYPE-CHECK — every block is compiled with the repo's local
//      \`tsc --noEmit\` against the real SDK types. A block that misuses the
//      SDK types (e.g. \`.data\` on a \`list()\` array, or a string id where a
//      number is required) is a compile error.
//  (2) EXECUTE — every RUNNABLE block (one that constructs the SDK or
//      drives \`client.\`) is transpiled to JS and run offline. A block that
//      makes its own mock client, \`${Name}SDK.test(...)\`, runs as printed;
//      any other is rewritten to seeded test mode. A programming error
//      (undefined method, wrong-arg-count, bad symbol) fails the test; only
//      an expected domain error (a 404 / "Not found" for an unseeded id) is
//      tolerated, and none in a block that makes its own mock client, which
//      must seed what it loads, or in a file example, whose record and
//      content are seeded. A block that drives an entity which is an upload
//      session other than one in parts is type-checked only: the mock answers no
//      such session. Each
//      \`new ${Name}SDK(...)\` the block runs is also built as written, outside
//      test mode, and a client the SDK refuses with its own error fails the
//      block: a reader running it would get that error.
//      An environment variable the block reads, unset here, and a credential
//      option it passes empty, hold a placeholder for that build. A
//      construction whose arguments are all names the block never assigns is
//      a signature, and runs seeded only; one whose arguments cannot be
//      evaluated here, or that fails with any other error, is not judged.
//  (3) COMPLETENESS — every block is partitioned into exactly one of
//      { executed, typechecked-only, illustration } and the counts must sum
//      to the total. A block that does NOT type-check is allowed ONLY if it
//      matches the NARROW illustration allowlist (a bare method signature
//      \`?:\`, a \`/* placeholder */\` value, or a type-SHAPE block). Any other
//      non-type-checking block FAILS the test, quoting the block — it is
//      never silently skipped.
//
// Generated by @voxgig/sdkgen — do not edit by hand.

import { after, describe, it } from 'node:test'
import assert from 'node:assert'
import * as Fs from 'node:fs'
import * as Os from 'node:os'
import * as Path from 'node:path'
import { createRequire } from 'node:module'
import { spawnSync } from 'node:child_process'

import { ${Name}SDK } from '..'


const SDK_NAME = '${Name}SDK'

// The package root, by absolute path: the snippets compile outside the SDK.
const SDK_ROOT = Path.join(__dirname, '..').split(Path.sep).join('/')

// A fixture for every entity, so list()/load() resolve offline with no
// network. Snippet client construction is rewritten to seed this, but for a
// mock client a snippet makes itself.
const TEST_SEED = ${seedLiteral}
const SEED_ARG = JSON.stringify(TEST_SEED)
const SDK_OPTS: any = ${sdkopts}
const SEEDED_CTOR = SDK_NAME + '.test(' + SEED_ARG +
  (undefined === SDK_OPTS ? '' : ', ' + JSON.stringify(SDK_OPTS)) + ')'

// The options a scheme of this SDK authenticates with. A block's own
// construction is built as written, and where it passes one of these empty, or
// reads an environment variable unset here, the build gets this placeholder: a
// reader has the real value.
const CREDENTIALS: string[] = ${JSON.stringify(credentials)}
const PLACEHOLDER = 'readme-placeholder'
const AS_WRITTEN = '__readmeAsWritten'
const VALUES = ['undefined', 'null', 'true', 'false', 'this', 'NaN', 'Infinity']
const ENV_READ = /\\bprocess\\.env(?:\\.([A-Za-z_$][\\w$]*)|\\[\\s*(['"\`])([^'"\`]+)\\2\\s*\\])/g

// The client VARIABLE, not the word: a package name carries the word between
// hyphens (@voxgig-sdk/multifon-client-sdk).
const CLIENT = /(?<![\\w$.\\-\\/'"\`])client(?![\\w$\\-\\/'"\`])/
const CLIENT_CALL = new RegExp(CLIENT.source + '\\\\s*\\\\.')

// A block that drives an entity which is an upload session, which the mock does
// not answer, but for one in parts.
const SESSION_CALL: RegExp | null = ${0 === sessions.length ? 'null' :
    "/\\bclient\\.(?:" + sessions.join('|') + ")\\(\\)[\\s\\S]*\\.(?:send|resume)\\(/"}


// The three docs this gate covers, resolved relative to dist-test/.
const DOCS: Array<{ label: string; key: string; path: string }> = [
${'' === link ? '' : `  { label: 'root README.md', key: 'root_readme', path: Path.join(__dirname, '..', ${link.split('/')
    .map((seg: string) => "'" + seg + "'").join(', ')}) },
`}${own ? `  { label: 'ts/README.md', key: 'lang_readme', path: Path.join(__dirname, '..', 'README.md') },
  { label: 'ts/REFERENCE.md', key: 'reference', path: Path.join(__dirname, '..', 'REFERENCE.md') },
` : ''}]


// Pull out the body of every \`\`\`ts fenced code block.
function extractTsBlocks(md: string): string[] {
  const blocks: string[] = []
  const re = /\`\`\`ts\\n([\\s\\S]*?)\`\`\`/g
  let m: RegExpExecArray | null
  while ((m = re.exec(md)) !== null) {
    blocks.push(m[1])
  }
  return blocks
}


// Snippet import lines reference the published package name, which is not
// resolvable from inside the repo; the SDK symbol is supplied by the one
// module-level import we emit / inject instead.
function stripImports(code: string): string {
  return code.replace(/^\\s*import\\s+[^\\n]*$/gm, '')
}


// A block is an ILLUSTRATION shape — documentation, not runnable code — if
// it matches this NARROW allowlist. These are the ONLY shapes a
// non-type-checking block is allowed to be; anything else that fails to
// type-check is a real bug and fails the gate. Three shapes:
//   1. a bare method / constructor signature with a typed-parameter
//      signature ("?:", e.g. \`options?: { base?: string }\`);
//   2. a placeholder-comment value ("/*", e.g. \`field: /* string */\`);
//   3. a type-SHAPE block that lists fields as \`name: TypeKeyword\` with the
//      type standing alone as the value — e.g. the DirectResult / FetchDef
//      shape \`{ ok: boolean; status: number; ... }\`. Those bare keywords
//      are undeclared VALUES (TS2693 "only refers to a type"). Matched
//      only at the START of a line, so a genuine annotation inside runnable
//      code (e.g. \`(ctx: any) => ...\`) is NOT matched.
const SHAPE_ILLUSTRATION =
  /^\\s*[A-Za-z_$][\\w$]*\\??\\s*:\\s*(?:boolean|number|string|object|any|unknown|never|void|symbol|bigint|Record<|Partial<|Array<|Map<|Set<)/m
function isIllustrationShape(code: string): boolean {
  if (code.includes('?:')) {
    return true
  }
  if (code.includes('/*')) {
    return true
  }
  if (SHAPE_ILLUSTRATION.test(code)) {
    return true
  }
  return false
}


// A block is RUNNABLE if it constructs the SDK (\`new <Sdk>SDK\` /
// \`<Sdk>SDK.test\`) or drives a \`client.\` — those are the blocks the execute
// gate rewrites to seeded test mode and runs.
function isRunnable(code: string): boolean {
  return !drivesSession(code) && (
    /new\\s+${Name}SDK\\b/.test(code) ||
    /\\b${Name}SDK\\.test\\b/.test(code) ||
    CLIENT_CALL.test(code)
  )
}


function drivesSession(code: string): boolean {
  return null != SESSION_CALL && SESSION_CALL.test(code)
}


// Wrap ONE block as a self-contained temp module: the block goes in its own
// scope inside an async function with a shared seeded \`client\`.
const SNIPPET_HEAD = [
  'import { ' + SDK_NAME + ' } from ' + JSON.stringify(SDK_ROOT),
  '',
  'async function __ex() {',
  // Shared client for snippets that reference \`client\` without constructing
  // one (e.g. the direct() example).
  '  const client = ' + SDK_NAME + '.test()',
  '  void client',
  '  {',
]
const SNIPPET_INDENT = '    '

function buildSnippetModule(block: string): string {
  const inner = stripImports(block).split('\\n').map((l) => SNIPPET_INDENT + l).join('\\n')
  return [
    ...SNIPPET_HEAD,
    inner,
    '  }',
    '}',
    'void __ex',
    '',
  ].join('\\n')
}


// A tsc position in a wrapped module, as a line and column of the block itself.
function blockPosition(line: number, col: number): string {
  const at = line - SNIPPET_HEAD.length
  return 0 < at
    ? 'line ' + at + ', col ' + Math.max(1, col - SNIPPET_INDENT.length)
    : 'wrapper line ' + line + ', col ' + col
}


// Compile a batch of blocks in ONE tsc pass — one temp file per block, so
// each is an isolated program entry — and return which snippet indices
// errored. NOTE: tsc suppresses ALL semantic diagnostics program-wide as
// soon as any file has a SYNTAX error, so a single batch cannot be trusted;
// \`typeCheckBlocks\` drives this in a fixpoint that removes erroring blocks
// and recompiles the rest until a pass is clean.
function compileBatch(indices: number[], blocks: string[], key: string): {
  errored: Set<number>; diagnostics: Map<number, string[]>; raw: string; unattributed: boolean
} {
  const tsDir = Path.join(__dirname, '..')
  // Outside the SDK's tree, so a run leaves nothing there even when it is
  // interrupted. \`.cts\` keeps them CommonJS whatever package.json is above.
  const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'readme-examples-'))
  const files: string[] = []

  try {
    for (const i of indices) {
      const f = Path.join(dir, 'examples_' + key + '_snippet' + i + '.gen.cts')
      Fs.writeFileSync(f, buildSnippetModule(blocks[i]), 'utf8')
      files.push(f)
    }

    const requireFrom = createRequire(__filename)
    // Every TypeScript exports its package.json; TypeScript 7 exports no
    // ./bin/tsc, so the binary is found through the manifest's bin.
    const tsPackage = requireFrom.resolve('typescript/package.json')
    const tsc = Path.join(Path.dirname(tsPackage), requireFrom(tsPackage).bin.tsc)

    const res = spawnSync(process.execPath, [
      tsc,
      '--noEmit',
      '--strict',
      '--pretty', 'false',
      '--target', 'ES2022',
      '--module', 'nodenext',
      '--moduleResolution', 'nodenext',
      '--esModuleInterop',
      '--resolveJsonModule',
      '--skipLibCheck',
      '--types', 'node',
      ...files,
    ], { cwd: tsDir, encoding: 'utf8' })

    const raw = ((res.stdout || '') + (res.stderr || '')).trim()
    const errored = new Set<number>()
    // Each snippet's own diagnostics, so a report quotes only those of the
    // blocks it names; tsc's indented follow-on lines stay with theirs.
    const diagnostics = new Map<number, string[]>()
    let current: string[] | null = null
    let unattributed = false

    if (0 !== res.status) {
      for (const line of raw.split('\\n')) {
        const m = /_snippet(\\d+)\\.gen\\.cts\\((\\d+),(\\d+)\\):\\s*(error[\\s\\S]*)$/.exec(line)
        if (null == m) {
          // A genuine error diagnostic not attributable to a snippet file
          // (e.g. inside the SDK itself) is an anomaly.
          if (/:\\s*error\\s+TS\\d+/.test(line)) {
            unattributed = true
            current = null
          }
          else if (null != current && /^\\s/.test(line)) {
            current.push(line)
          }
          continue
        }
        const i = parseInt(m[1], 10)
        errored.add(i)
        current = diagnostics.get(i) || []
        diagnostics.set(i, current)
        current.push(blockPosition(parseInt(m[2], 10), parseInt(m[3], 10)) + ': ' + m[4])
      }
    }

    return { errored, diagnostics, raw, unattributed }
  } finally {
    Fs.rmSync(dir, { recursive: true, force: true })
  }
}


// Determine, robustly, which of a doc's blocks fail to type-check. Because
// one syntax error suppresses semantic diagnostics for the whole batch, we
// iterate: compile the still-unresolved blocks, record the ones that
// errored, drop them, and recompile the rest — until a pass reports no
// errors. Each erroring pass strictly shrinks the working set, so this
// terminates. \`globalError\` flags an unattributable tsc error, surfaced
// verbatim by the caller.
function typeCheckBlocks(blocks: string[], key: string): {
  failing: Set<number>; diagnostics: Map<number, string[]>; raw: string; globalError: boolean
} {
  const failing = new Set<number>()
  const diagnostics = new Map<number, string[]>()
  const raws: string[] = []
  let globalError = false
  let remaining = blocks.map((_b, i) => i)

  // Guard: at most one pass per block plus a final clean pass.
  for (let pass = 0; pass <= blocks.length && 0 < remaining.length; pass++) {
    const batch = compileBatch(remaining, blocks, key)
    const { errored, raw, unattributed } = batch
    raws.push(raw)
    batch.diagnostics.forEach((lines, i) => diagnostics.set(i, lines))
    if (unattributed) {
      globalError = true
    }
    if (0 === errored.size) {
      break
    }
    for (const i of errored) {
      failing.add(i)
    }
    remaining = remaining.filter((i) => !errored.has(i))
  }

  return { failing, diagnostics, raw: raws.filter(Boolean).join('\\n'), globalError }
}


// Replace each call \`head\` matches up to its opening parenthesis with \`to\`,
// reading the arguments to the parenthesis that balances that one.
function replaceCalls(code: string, head: RegExp, to: string | ((args: string) => string)): string {
  let out = ''
  let at = 0
  let m: RegExpExecArray | null
  while (null != (m = head.exec(code))) {
    let depth = 0
    let end = m.index + m[0].length - 1
    for (; end < code.length; end++) {
      if ('(' === code[end]) depth++
      else if (')' === code[end] && 0 === --depth) break
    }
    if (end === code.length) break
    out += code.slice(at, m.index) +
      ('string' === typeof to ? to : to(code.slice(m.index + m[0].length, end)))
    at = head.lastIndex = end + 1
  }
  return out + code.slice(at)
}


// Turn a documented snippet into an offline-runnable one: strip imports,
// keep each mock client it makes, \`<Sdk>SDK.test(...)\`, as printed, rewrite
// each signature to a seeded test-mode client and any other
// \`new <Sdk>SDK(...)\` to a build as written that answers one, and give
// snippets that reference \`client\` without constructing one a shared seeded
// client.
function rewriteForRun(code: string): { src: string, signatures: number, mocks: number } {
  let signatures = 0
  let mocks = 0
  let out = stripImports(code)
  out = replaceCalls(out, /${Name}SDK\\.test\\s*\\(/g, (args: string) =>
    isSignature(args, code) ? SEEDED_CTOR : (mocks++, SDK_NAME + '.test(' + args + ')'))
  out = replaceCalls(out, /\\bnew\\s+${Name}SDK\\s*\\(/g, (args: string) =>
    isSignature(args, code) ? (signatures++, SEEDED_CTOR) : AS_WRITTEN + '(() => [' + args + '])')
  if (CLIENT.test(out) && !/\\b(?:const|let|var)\\s+client\\b/.test(out)) {
    out = 'const client = ' + SEEDED_CTOR + '\\n' + out
  }
  return { src: out, signatures, mocks }
}


// A construction whose arguments are all names the block never assigns is a
// signature, the parameters named under its heading.
function isSignature(args: string, code: string): boolean {
  return args.split(',').map((arg) => arg.trim()).every((name) => {
    if (!/^[A-Za-z_$][\\w$]*$/.test(name) || VALUES.includes(name)) {
      return false
    }
    const at = name.replace(/\\$/g, '\\\\$')
    return !new RegExp('\\\\b(?:const|let|var|function|class)\\\\s+' + at + '(?![\\\\w$])|' +
      '\\\\b(?:const|let|var)\\\\s*[{[][^=]*(?<![\\\\w$])' + at + '(?![\\\\w$])|' +
      '(?<![\\\\w$.])' + at + '\\\\s*=(?!=)').test(code)
  })
}


// The environment variables a block reads.
function envRead(code: string): string[] {
  return [...new Set([...code.matchAll(ENV_READ)].map((m) => m[1] ?? m[3]))]
}


type Builds = { built: number, unjudged: number, refused: any[] }

// Builds a client from the block's own arguments, outside test mode, and
// answers the seeded client in its place. Only the SDK's own error is a
// refusal; arguments that cannot be evaluated here, or any other error, leave
// the construction unjudged.
function asWritten(builds: Builds) {
  return (args: () => any[]) => {
    let argv: any[]
    try {
      argv = args()
    } catch {
      builds.unjudged++
      return ${Name}SDK.test(TEST_SEED, SDK_OPTS)
    }
    const [options, ...rest] = argv
    const given = null != options && 'object' === typeof options && !Array.isArray(options)
      ? { ...options } : options
    for (const name of CREDENTIALS) {
      if (given !== options && Object.hasOwn(given, name) && (null == given[name] || '' === given[name])) {
        given[name] = PLACEHOLDER
      }
    }
    try {
      new (${Name}SDK as any)(given, ...rest)
      builds.built++
    } catch (err: any) {
      if (true === err?.is${Name}Error && 'string' === typeof err.code && '' !== err.code) {
        builds.built++
        builds.refused.push(err)
      } else {
        builds.unjudged++
      }
    }
    return ${Name}SDK.test(TEST_SEED, SDK_OPTS)
  }
}


// What a reader running the block gets, and what to change.
function refusal(err: any): string {
  const said = err.code + ': ' + String(err.message)
  return 'builds a client the SDK refuses outside test mode, as a reader running it would ' +
    'see:\\n    ' + said + '\\n  ' + ('auth_required' === err?.code
    ? ${credhint}
    : 'Change the options as the error says.')
}


// What the runs built as written, over every doc, for the summary line.
const TALLY = { built: 0, signatures: 0, unjudged: 0 }


// Run every runnable, non-illustration block from a doc offline in seeded
// test mode. Returns the failure descriptions (none when all passed).
async function executeBlocks(blocks: string[]): Promise<string[]> {
  const requireFrom = createRequire(__filename)
  // Node strips a snippet's types itself from 22.13; before that TypeScript 5
  // does, through an API TypeScript 7 no longer ships.
  const strip = requireFrom('node:module').stripTypeScriptTypes
  const ts = 'function' === typeof strip ? null : requireFrom('typescript')
  if (null == strip && 'function' !== typeof ts.transpileModule) {
    throw new Error('running the examples needs node 22.13 or TypeScript 5 to strip their types')
  }

  const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor
  const silentConsole = { log() {}, error() {}, warn() {}, info() {} }

  const failures: string[] = []

  for (let i = 0; i < blocks.length; i++) {
    // Illustration shapes are documentation, not runnable code.
    if (!isRunnable(blocks[i]) || isIllustrationShape(blocks[i])) {
      continue
    }

    const { src, signatures, mocks } = rewriteForRun(blocks[i])
    if ('' === src.trim()) {
      continue
    }
    TALLY.signatures += signatures

    // Strip the snippet's types so it runs under node exactly as a real
    // caller would.
    const js = null != strip
      ? strip(src, { mode: 'transform' })
      : ts.transpileModule(src, {
        compilerOptions: {
          target: ts.ScriptTarget.ES2020,
          module: ts.ModuleKind.ESNext,
        },
      }).outputText

    let runner: any
    try {
      runner = new AsyncFunction(SDK_NAME, 'console', AS_WRITTEN, js)
    } catch (err: any) {
      failures.push('snippet ' + i + ' failed to compile as runnable JS: ' +
        String((err && err.message) || err))
      continue
    }

    // A file example writes where it runs: a directory of its own, removed after.
    const cwd = process.cwd()
    const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'readme-run-'))
    process.chdir(dir)
    const unset = envRead(blocks[i]).filter((name) => null == process.env[name] || '' === process.env[name])
      .map((name) => [name, process.env[name]] as [string, string | undefined])
    unset.forEach(([name]) => { process.env[name] = PLACEHOLDER })
    const builds: Builds = { built: 0, unjudged: 0, refused: [] }
    try {
      await runner(${Name}SDK, silentConsole, asWritten(builds))
    } catch (err: any) {
      const msg = String((err && err.message) || err)
      // Tolerate the one expected domain error: no fixture seeded for the
      // requested id (a 404 / "Not found" from test mode). A programming
      // error (undefined method/symbol, wrong arg count) is a real doc bug
      // and is NOT tolerated. Nor is a 404 from a mock client the block makes
      // itself, or from a file example, whose record is seeded.
      if (/\\b(?:404|not found)\\b/i.test(msg) && 0 === mocks && !/\\.(?:binary|send)\\(/.test(blocks[i])) {
        continue
      }
      failures.push('snippet ' + i + ' threw at runtime: ' + msg + '\\n\\n' + indentBlock(blocks[i]))
    } finally {
      process.chdir(cwd)
      Fs.rmSync(dir, { recursive: true, force: true })
      unset.forEach(([name, was]) => {
        if (undefined === was) delete process.env[name]
        else process.env[name] = was
      })
      TALLY.built += builds.built
      TALLY.unjudged += builds.unjudged
      builds.refused.forEach((err) =>
        failures.push('snippet ' + i + ' ' + refusal(err) + '\\n\\n' + indentBlock(blocks[i])))
    }
  }

  return failures
}


function indentBlock(code: string): string {
  return code.replace(/^/gm, '    ').replace(/\\s+$/, '')
}


describe('README examples', () => {
  after(() => {
    console.log('readme: built ' + TALLY.built + ' as written, ' + TALLY.signatures +
      ' signatures, ' + TALLY.unjudged + ' not evaluable')
  })

  for (const doc of DOCS) {
    it(doc.label + ' — every example type-checks or is a known illustration', () => {
      // A target without this doc has nothing to check.
      if (!Fs.existsSync(doc.path)) {
        return
      }
      const md = Fs.readFileSync(doc.path, 'utf8')
      const blocks = extractTsBlocks(md)
      assert(blocks.length > 0, 'No TypeScript code blocks found in ' + doc.label)

      const { failing, diagnostics, raw, globalError } = typeCheckBlocks(blocks, doc.key)
      assert(!globalError,
        'tsc reported an error outside any snippet in ' + doc.label +
        ' — the harness could not attribute it:\\n\\n' + raw + '\\n')

      let executed = 0
      let typecheckedOnly = 0
      let illustration = 0
      const unrecognized: string[] = []
      const ran: number[] = []
      const sessionOnly: number[] = []

      blocks.forEach((b, i) => {
        const typechecks = !failing.has(i)
        const shape = isIllustrationShape(b)
        const runnable = isRunnable(b) && !shape

        if (!typechecks && shape) {
          illustration++
        } else if (!typechecks && !shape) {
          unrecognized.push('  snippet ' + i + ':\\n' + indentBlock(b) + '\\n\\n  tsc:\\n' +
            indentBlock((diagnostics.get(i) || []).join('\\n')))
        } else if (typechecks && runnable) {
          executed++
          ran.push(i)
        } else {
          typecheckedOnly++
          if (drivesSession(b)) {
            sessionOnly.push(i)
          }
        }
      })

      // Emit the coverage summary FIRST so it is always visible, even when
      // an assertion below fails.
      console.log('README examples [' + doc.label + ']: total=' + blocks.length +
        ' executed=' + executed + ' typechecked=' + typecheckedOnly +
        ' illustration=' + illustration)
      console.log('README examples [' + doc.label + ']: executed blocks ' +
        (0 === ran.length ? 'none' : ran.join(', ')) + (0 === sessionOnly.length ? '' :
          '; type-checked only, as the mock answers no such upload session: ' +
          sessionOnly.join(', ')))

      assert.strictEqual(unrecognized.length, 0,
        'These ' + doc.label + ' \`\`\`ts blocks neither type-check nor match the ' +
        'illustration allowlist. Fix the snippet (or the SDK), or — if it is ' +
        'genuinely illustrative — reshape it to the allowlist:\\n\\n' +
        unrecognized.join('\\n\\n') + '\\n')

      assert.strictEqual(blocks.length, executed + typecheckedOnly + illustration,
        'completeness partition mismatch for ' + doc.label + ': ' + blocks.length +
        ' total != ' + executed + ' executed + ' + typecheckedOnly +
        ' typechecked + ' + illustration + ' illustration')
    })

    it(doc.label + ' — every runnable example executes in test mode', async () => {
      if (!Fs.existsSync(doc.path)) {
        return
      }
      const md = Fs.readFileSync(doc.path, 'utf8')
      const blocks = extractTsBlocks(md)
      assert(blocks.length > 0, 'No TypeScript code blocks found in ' + doc.label)

      const failures = await executeBlocks(blocks)
      assert.strictEqual(failures.length, 0,
        doc.label + ' runnable TypeScript snippets failed:\\n\\n' +
        failures.join('\\n\\n') + '\\n')
    })
  }
})
`)
  })
})


export {
  ReadmeExamplesTest
}
