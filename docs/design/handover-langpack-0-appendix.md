# Handover appendix: delivery langpack-0, comparing generated output

The scripts that compared what the generator writes, branch against main,
for voxgig/sdkgen#834. They are kept here so that the next change to what a
generator asks of a target can be measured the same way. Neither is part of
the suite. Each reads the test build, `dist-test/generateharness.js` and the
staged scaffold, so build first.

## How a comparison runs

Build the branch, and build main in a second worktree:

```bash
git worktree add ../sdkgen-main origin/main
(cd ../sdkgen-main/ts && npm ci && npm run build)
(cd ts && npm run build)
```

Generate both sides into two folders outside either checkout, then compare
them variant by variant:

```bash
node baseline.js ../sdkgen-main/ts <out>/main
node baseline.js ts <out>/branch
for d in <out>/main/*/; do
  v=$(basename "$d")
  diff -rq "$d" "<out>/branch/$v" > /dev/null || echo "$v differs"
done
```

`baseline.js` takes a third argument, a regular expression that keeps only
the variants whose key matches. With `BASELINE_LEGACY=1` the generator finds
no language or wording module, so every answer comes from the frozen tables
in `ts/src/legacy/`. Comparing that run with an ordinary one shows whether a
target's modules and the frozen tables still agree. At the end of a run it
prints the names the generator looked up in the frozen tables, which for the
bundled targets should be none.

A variant whose model does not suit every target is generated one target at
a time, under `__single__/`, with the error of any target that fails. A rerun
must give the same errors.

`outtree.js` generates each SDK target out of tree in turn, with an
`output.path` and an `output.repo`, beside the other SDK targets in tree, and
each consumer beside the target it wraps. Files written out of tree go under
`OUT/`, the rest under `IN/`. Between two worktrees, the relative paths from
an out-of-tree target back to its checkout differ, so normalise them before
comparing.

On #834's last head, against main at `6346be31`, `baseline.js` gave 89
variants and 178,336 files, and `outtree.js` 23 variants and 66,562 files.

## baseline.js

```js
// Generates every bundled target under a set of model variants and writes
// each generated file to <out>/<variant>/<path>, so two runs can be diffed.
//
//   node baseline.js <sdkgen/ts dir> <out dir> [variant-filter-regex]

const Fs = require('node:fs')
const Path = require('node:path')

const TS = Path.resolve(process.argv[2])
const OUT = Path.resolve(process.argv[3])
const FILTER = process.argv[4] ? new RegExp(process.argv[4]) : null

// BASELINE_LEGACY=1: the generator finds no target's language or wording
// module, so every answer it asks for itself comes from the legacy tables.
if ('1' === process.env.BASELINE_LEGACY) {
  const U = require(Path.join(TS, 'dist', 'utility.js'))
  const load = U.loadOptional
  U.loadOptional = (ctx, path) => /\/(Language|Wording)_[^/]+$/.test(path) ? undefined : load(ctx, path)
}

const H = require(Path.join(TS, 'dist-test', 'generateharness.js'))
const { SdkGen } = require(Path.join(TS, 'dist', 'sdkgen.js'))
const { memfs } = require(Path.join(TS, 'node_modules', 'memfs'))

async function generateIn(model, root, cwdDir) {
  const { fs, vol } = memfs({})
  const generator = SdkGen({ fs: H.layeredFs(fs), folder: H.STAGE, root: '', pino: H.makeLog() })
  const cwd = process.cwd()
  try {
    process.chdir(cwdDir)
    const res = await generator.generate({ model, root })
    if (true !== res.ok) throw new Error('generation did not report ok')
  }
  finally { process.chdir(cwd) }
  const files = {}
  for (const [file, content] of Object.entries(vol.toJSON())) {
    const rel = Path.relative(H.STAGE, file).split(Path.sep).join('/')
    if (null != content && !rel.includes('.jostraca/') && !rel.startsWith('.sdk/') && !rel.startsWith('../')) {
      files[rel] = content
    }
  }
  return files
}

const KIT = H.KIT

function shipped(kind) {
  return Fs.readdirSync(Path.join(H.SCAFFOLD, 'model', kind))
    .filter((f) => f.endsWith('.aontu') && !f.includes('-index'))
    .map((f) => f.replace(/\.aontu$/, ''))
    .sort()
}

const ALL = shipped('target')
const FEATURES = shipped('feature')

const siblings = Object.fromEntries(
  Object.entries(H.makeModel(ALL, undefined, '', []).main[KIT].target)
    .filter(([, t]) => '' !== t.consumes)
    .map(([name, t]) => [name, t.consumes]))
const CONSUMERS = Object.keys(siblings)
const SDKS = ALL.filter((t) => !CONSUMERS.includes(t))

const BEARER = "main: kit: config: auth: { active: true, prefix: 'Bearer', in: 'header', name: 'Authorization' }"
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

function ex(name, fn) {
  try { return fn() } catch (e) { console.log('SKIP extra ' + name + ': ' + e.message); return null }
}

const EXTRAS = {
  builtin: () => H.BUILTIN_TYPE_ENTITY,
  safetype: () => H.SAFE_TYPE_ENTITY,
  escaped: () => H.ESCAPED_TYPE_ENTITY,
  keyword: () => H.KEYWORD_ACCESSOR_ENTITY,
  newprefix: () => H.NEW_PREFIX_ENTITY,
  fold: () => H.FOLD_ENTITY + H.UNGENERATED_OP,
  opless: () => H.OPLESS_ENTITY,
  createonly: () => H.CREATE_ONLY_ENTITY,
  patchonly: () => H.PATCH_ONLY_ENTITY,
  reqshaped: () => H.REQUEST_SHAPED_ENTITY,
  crud: () => H.CRUD_MODEL,
  templated: () => H.BASIC_TEMPLATED,
  query: () => H.BASIC_QUERY,
  quoted: () => H.quotedRoute(),
  nested: () => H.nestedEntity(),
  nestedq: () => H.nestedEntity(true, true),
  exparams: () => H.exampleParams(),
  wirenames: () => H.wireNameParams(),
  slash: () => H.slashRoutes(),
  underscore: () => H.underscoreKeyed(),
  action: () => H.actionList(),
  parented: () => H.parentedCreate(),
  ownid: () => H.ownIdRoutes(),
  split: () => H.splitCreate(),
  routeshapes: () => H.routeShapes(),
  idless: () => H.idlessUpdate(),
  parentkeyed: () => H.parentKeyedUpdate(),
  namedfield: () => H.namedFieldEntity('end'),
  retyped: () => H.retypedList(),
  seedable: () => H.seedableList(),
  graphql: () => H.graphqlOnly(),
  multiroute: () => H.multiRouteLoad(),
  keyless: () => H.keylessLoad(),
  discovery: () => H.directDiscovery(),
  livefallback: () => H.liveFallbacks(),
  slugkeyed: () => H.slugKeyed(),
  liveident: () => H.liveIdentities(),
  search: () => H.searchOnly(),
  getonly: () => H.getOnlyFlows(),
  matchslot: () => H.matchSlotModel(),
  matchslotseeded: () => H.matchSlotModel(true),
  createless: () => H.CREATELESS_ENTITY,
  stepless: () => H.STEPLESS_ENTITY,
  bearer: () => BEARER,
  authrequired: () => BEARER + '\n' + H.AUTH_REQUIRED,
  digit: () => DIGIT_ENTITY,
  shadowed: () => H.shadowedLoad(),
  embedded: () => H.embeddedLoad('crate'),
  selectorlist: () => H.selectorList('crate', ['a', 'b']),
  selectorload: () => H.selectorLoad('crate', ['a', 'b']),
  listonly: () => H.listOnly('crate', [['q', 'x']]),
}

const variants = []
variants.push({ key: 'default', targets: SDKS })
variants.push({ key: 'allfeatures', targets: SDKS, features: FEATURES })
variants.push({ key: 'nofeatures', targets: SDKS, features: [] })
variants.push({ key: 'hyphenname', targets: SDKS, name: 'voxgig-solardemo' })
variants.push({ key: 'routing', targets: SDKS, extra: H.ROUTING_MODEL })
for (const [key, fn] of Object.entries(EXTRAS)) {
  const extra = ex(key, fn)
  if (null != extra) variants.push({ key: 'x-' + key, targets: SDKS, extra })
}
for (const c of CONSUMERS) {
  variants.push({ key: 'consumer-' + c, targets: [siblings[c], c] })
  variants.push({ key: 'consumer-' + c + '-routing', targets: [siblings[c], c], extra: H.ROUTING_MODEL })
  variants.push({ key: 'consumer-' + c + '-allfeatures', targets: [siblings[c], c], features: FEATURES })
}
variants.push({ key: 'everything', targets: ALL })
for (const t of ALL) {
  variants.push({ key: 'alias-' + t, targets: [], alias: t })
}

async function main() {
  Fs.rmSync(OUT, { recursive: true, force: true })
  const run = variants.filter((v) => null == FILTER || FILTER.test(v.key))
  const summary = {}
  let n = 0
  for (const v of run) {
    n++
    const t0 = Date.now()
    let files
    const gen = async (targets) => {
      let staged = []
      let work = null
      try {
        let extra = v.extra
        let names = targets
        let cwdDir = H.SCAFFOLD
        if (null != v.alias) {
          const sib = siblings[v.alias]
          const alias = v.alias + 'x'
          staged = [H.stageAlias(v.alias, alias)]
          extra = staged[0].model
          names = null == sib ? [] : [sib]
          work = Fs.mkdtempSync(Path.join(H.STAGE, 'alias-'))
          Fs.cpSync(Path.join(H.SCAFFOLD, 'tm', v.alias), Path.join(work, 'tm', alias), { recursive: true })
          if (null != sib) {
            Fs.cpSync(Path.join(H.SCAFFOLD, 'tm', sib), Path.join(work, 'tm', sib), { recursive: true })
          }
          cwdDir = work
        }
        const model = null != v.api ? H.makeModel(names, v.name, extra, v.features, 'target', v.api) :
          H.makeModel(names, v.name, extra, v.features)
        return await generateIn(model, H.makeRoot(), cwdDir)
      }
      finally {
        staged.forEach((s) => s.remove())
        if (null != work) Fs.rmSync(work, { recursive: true, force: true })
      }
    }
    try {
      files = await gen(v.targets)
    }
    catch (e) {
      // Some fixtures suit only some targets: record each target on its own,
      // and the error of one that fails, which a rerun must reproduce.
      const whole = 'ERROR ' + String(e.message).split('\n')[0].slice(0, 300)
      files = { '__whole__.txt': whole + '\n' }
      for (const t of v.targets) {
        try {
          const one = await gen([t])
          for (const [rel, content] of Object.entries(one)) files['__single__/' + t + '/' + rel] = content
        }
        catch (e1) {
          files['__single__/' + t + '.ERROR.txt'] = String(e1.message).split('\n')[0].slice(0, 300) + '\n'
        }
      }
    }
    for (const [rel, content] of Object.entries(files)) {
      const full = Path.join(OUT, v.key, rel)
      Fs.mkdirSync(Path.dirname(full), { recursive: true })
      Fs.writeFileSync(full, content)
    }
    summary[v.key] = Object.keys(files).length
    console.log(`[${n}/${run.length} ${Math.round(100 * n / run.length)}%] ${v.key}: ${summary[v.key]} files, ${Date.now() - t0} ms`)
  }
  Fs.writeFileSync(Path.join(OUT, 'SUMMARY.json'), JSON.stringify(summary, null, 1) + '\n')
  try {
    const legacy = require(Path.join(TS, 'dist', 'legacy', 'language.js'))
    console.log('legacy uses: ' + JSON.stringify(legacy.legacyUses()))
  }
  catch (e) { console.log('legacy uses: n/a') }
}

main().catch((e) => { console.error(e); process.exit(1) })
```

## outtree.js

```js
// Each SDK target in turn out of tree, in a repository of its own, beside the
// other SDK targets in tree; writes every generated file, both sides.
//   node outtree.js <sdkgen/ts dir> <out dir>
const Fs = require('node:fs')
const Path = require('node:path')
const TS = Path.resolve(process.argv[2])
const OUT = Path.resolve(process.argv[3])
const H = require(Path.join(TS, 'dist-test', 'generateharness.js'))
const { SdkGen } = require(Path.join(TS, 'dist', 'sdkgen.js'))
const { memfs } = require(Path.join(TS, 'node_modules', 'memfs'))
const KIT = H.KIT
const ALL = Fs.readdirSync(Path.join(H.SCAFFOLD, 'model', 'target'))
  .filter((f) => f.endsWith('.aontu') && !f.includes('-index')).map((f) => f.replace(/\.aontu$/, '')).sort()
const sib = Object.fromEntries(Object.entries(H.makeModel(ALL, undefined, '', []).main[KIT].target)
  .filter(([, t]) => '' !== t.consumes).map(([n, t]) => [n, t.consumes]))
const SDKS = ALL.filter((t) => null == sib[t])
const variants = []
for (const t of SDKS) variants.push({ key: 'out-' + t, targets: SDKS, out: t })
for (const c of Object.keys(sib)) variants.push({ key: 'out-' + c, targets: [sib[c], c], out: c })
async function main() {
  Fs.rmSync(OUT, { recursive: true, force: true })
  let n = 0
  for (const v of variants) {
    n++
    const t0 = Date.now()
    const extra = `main: kit: target: '${v.out}': output: { path: '/elsewhere/${v.out}-sdk', repo: 'acme/${v.out}-sdk' }`
    const { fs, vol } = memfs({})
    const gen = SdkGen({ fs: H.layeredFs(fs), folder: H.STAGE, root: '', pino: H.makeLog() })
    const cwd = process.cwd()
    let count = 0
    try {
      process.chdir(H.SCAFFOLD)
      const res = await gen.generate({ model: H.makeModel(v.targets, undefined, extra), root: H.makeRoot() })
      if (true !== res.ok) throw new Error('not ok')
      for (const [file, content] of Object.entries(vol.toJSON())) {
        if (null == content || file.includes('.jostraca/') || file.includes('/.sdk/')) continue
        const rel = file.startsWith('/elsewhere/') ? 'OUT/' + file.slice('/elsewhere/'.length)
          : 'IN/' + Path.relative(H.STAGE, file).split(Path.sep).join('/')
        if (rel.startsWith('IN/..')) continue
        const full = Path.join(OUT, v.key, rel)
        Fs.mkdirSync(Path.dirname(full), { recursive: true })
        Fs.writeFileSync(full, content)
        count++
      }
    }
    catch (e) {
      Fs.mkdirSync(Path.join(OUT, v.key), { recursive: true })
      Fs.writeFileSync(Path.join(OUT, v.key, 'ERROR.txt'), String(e.message).split('\n')[0] + '\n')
    }
    finally { process.chdir(cwd) }
    console.log(`[${n}/${variants.length} ${Math.round(100 * n / variants.length)}%] ${v.key}: ${count} files, ${Date.now() - t0} ms`)
  }
}
main().catch((e) => { console.error(e); process.exit(1) })
```
