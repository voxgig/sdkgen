
import Fs, { writeFileSync } from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'
import { spawnSync } from 'node:child_process'

import { ok, strictEqual } from 'node:assert'

import { Aontu } from 'aontu'
import { each, names, Project, Folder } from 'jostraca'
import { memfs } from 'memfs'

import {
  cmp,
  Main, Entity, Feature, Readme, Test as TestCmp, AgentGuide,
  ReadmeTop, AgentGuideTop, License, Security, Changelog, Deploy,
  registerComponent, applyFacts, fact, SdkGen,
} from '../dist/sdkgen.js'
import { provenanceReplace } from '../dist/helpers/stdrep.js'
import { BUNDLED } from '../dist/action/resolve.js'
import { kindDef } from '../dist/action/kind.js'
import { aliasCmpText } from '../dist/action/target.js'
import { bindTargets } from '../dist/helpers/targetLanguage.js'


const KIT = 'kit'

const STAGE = Path.resolve(__dirname, '..', 'dist-test-scaffold')

// Components copy their template tree with a CWD-RELATIVE path
// (`Copy({ from: 'tm/<lang>' })`, as a consumer runs generation from its
// `.sdk/`), so generation runs with the shipped scaffold as the working
// directory. Nothing is written there — writes go to memfs.
const SCAFFOLD = Path.resolve(__dirname, '..', 'project', '.sdk')


// The language module a bundled target supplies, as staged for the suite:
// `LANG` and the helpers beside it.
function bundledModule(target: string): any {
  return require(Path.join(STAGE, '.sdk', 'dist', 'cmp', target, 'Language_' + target + '.js'))
}

function bundledLanguage(target: string): any {
  return bundledModule(target).LANG
}

function bundledTargets(): string[] {
  return Fs.readdirSync(Path.join(SCAFFOLD, 'src', 'cmp'), { withFileTypes: true })
    .filter((d: any) => d.isDirectory()).map((d: any) => d.name).sort()
}


// Binds a hand-built model as a generation does. An alias gets what
// `target add` copies for it: its origin's language and wording modules.
function bindBundled(model: any): any {
  const folder = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-bind-'))
  try {
    for (const [name, target] of Object.entries<any>(model?.main?.[KIT]?.target ?? {})) {
      const origin = target?.origname || name
      for (const kind of ['Language', 'Wording']) {
        const staged = Path.join(STAGE, '.sdk', 'dist', 'cmp', origin, kind + '_' + origin + '.js')
        if (Fs.existsSync(staged)) {
          const dir = Path.join(folder, '.sdk', 'dist', 'cmp', name)
          Fs.mkdirSync(dir, { recursive: true })
          Fs.writeFileSync(Path.join(dir, kind + '_' + name + '.js'),
            'module.exports = require(' + JSON.stringify(staged) + ')\n')
        }
      }
    }
    bindTargets(model, folder)
  }
  finally {
    Fs.rmSync(folder, { recursive: true, force: true })
  }
  return model
}


// Keep generator chatter out of the test output. SdkGen builds its logger with
// prettyPino, which hands back `opts.pino` when one is supplied — so a silent
// stub here replaces the whole log tree (sdkgen's own child and jostraca's).
const noop = () => { }
const makeLog = (sink?: any[], warnings?: any[]): any => {
  const record = (entry: any) => { if (sink) sink.push(entry) }
  const warn = (entry: any) => {
    record(entry)
    if (warnings) warnings.push(entry)
  }
  const log: any = {
    info: record, debug: record, warn, error: record,
    trace: noop, fatal: noop,
  }
  log.child = () => log
  return log
}


const RUNNABLE = ['.com', '.exe', '.bat', '.cmd']

// Walks the search path as a shell does, needing no `which`; on Windows it
// tries the runnable PATHEXT extensions. A missing toolchain is skipped.
function toolchain(name: string, searchPath = process.env.PATH ?? ''): string | null {
  const win = 'win32' === process.platform
  const exts = !win || RUNNABLE.some((e) => name.toLowerCase().endsWith(e)) ? [''] :
    (process.env.PATHEXT || RUNNABLE.join(';')).toLowerCase().split(';')
      .filter((e) => RUNNABLE.includes(e))
  const dirs = Path.basename(name) !== name ? [''] : searchPath.split(Path.delimiter)
    .map((d) => d.replace(/^"(.*)"$/, '$1'))
    .filter((d) => '' !== d)

  for (const dir of dirs) {
    for (const ext of exts) {
      const file = Path.join(dir, name + ext)
      if (runnable(file, win)) {
        return file
      }
    }
  }

  return null
}


// The C locale, where Ruby, and Python with UTF-8 mode off, read files as ASCII.
function rubyEnv(env: NodeJS.ProcessEnv = process.env): NodeJS.ProcessEnv {
  return { ...env, LANG: 'C', LC_ALL: 'C' }
}


function pythonEnv(env: NodeJS.ProcessEnv = process.env): NodeJS.ProcessEnv {
  return { ...rubyEnv(env), PYTHONUTF8: '0' }
}


function runnable(file: string, win: boolean): boolean {
  try {
    if (!Fs.statSync(file).isFile()) {
      return false
    }
    if (!win) {
      Fs.accessSync(file, Fs.constants.X_OK)
    }
    return true
  }
  catch {
    return false
  }
}


function layeredFs(mem: any): any {
  const readThrough = (name: string) => (path: any, ...rest: any[]) => {
    const target = mem.existsSync(path) ? mem : Fs
    return (target as any)[name](path, ...rest)
  }

  return {
    ...mem,
    existsSync: (path: any) => mem.existsSync(path) || Fs.existsSync(path),
    readFileSync: readThrough('readFileSync'),
    readdirSync: readThrough('readdirSync'),
    statSync: readThrough('statSync'),
    realpathSync: readThrough('realpathSync'),
  }
}


const API_MODEL = `
name: 'demo'

main: kit: info: { title: 'Demo', version: '1.0.0', auth: false }
main: kit: config: headers: { 'content-type': 'application/json' }


main: kit: entity: planet: {
  alias: field: {}
  name: "planet"

  # The entity-level id BINDING (distinct from the id field). TestEntity_<lang>
  # keys its generated assertions off this: without it the flow tests never
  # dereference \`.id\` on an op result, which is exactly the code that broke
  # when operations began resolving to entities. The fixture carried the field
  # but not the binding, so the suite generated a WEAKER test than any real
  # SDK, and missed the regression.
  id: { field: "id", name: "id" }
  field: {
    id:     { name: "id",     kind: "field", type: "\`$STRING\`", required: true }
    title:  { name: "title",  kind: "field", type: "\`$STRING\`", required: true }
    radius: { name: "radius", kind: "field", type: "\`$NUMBER\`" }
  }
  # The ORDERED field list the typed-model emitters read. Without it every
  # generated interface is empty, and a test asserting on a typed field
  # compiles against an empty object type instead of the real shape.
  fields: {
    "id": { h: 'Id', n: "id",     r: true,  t: "\`$STRING\`" }
    "radius": { h: 'Radius', n: "radius", r: false, t: "\`$NUMBER\`" }
    "title": { h: 'Title', n: "title",  r: true,  t: "\`$STRING\`" }
  }
  op: {
    list: {
      name: "list"
      points: [ {
        g: {}, m: "GET", o: "/planet", s: [{ lit: "planet" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    load: {
      name: "load"
      points: [ {
        g: { params: [
          { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "p01" }
        ] }
        m: "GET", o: "/planet/{id}", s: [{ lit: "planet" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    create: {
      name: "create"
      points: [
        {
          g: {}, m: "POST", o: "/planet", s: [{ lit: "planet" }]
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
        # A CUSTOM ACTION folded into create, selected by \`$action\` at call
        # time. apidef produces these for POST routes that are not the
        # entity's own create (e.g. /planet/{id}/terraform), and they sort
        # FIRST — which is how the root README came to advertise an action
        # route as the entity's API path.
        {
          g: { params: [
            { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "p01" }
          ] }
          m: "POST", o: "/planet/{id}/terraform", s: [{ lit: "planet" }, { var: "id" }, { lit: "terraform" }]
          q: { "$action": "terraform", exist: ["id"] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
      ]
    }
    update: {
      name: "update"
      points: [ {
        g: { params: [
          { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "p01" }
        ] }
        m: "PUT", o: "/planet/{id}", s: [{ lit: "planet" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    patch: {
      name: "patch"
      points: [ {
        g: { params: [
          { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "p01" }
        ] }
        m: "PATCH", o: "/planet/{id}", s: [{ lit: "planet" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    remove: {
      name: "remove"
      points: [ {
        g: { params: [
          { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "p01" }
        ] }
        m: "DELETE", o: "/planet/{id}", s: [{ lit: "planet" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}


# Singleton: a load with no path params at all. There is nothing to pass it.
main: kit: entity: ambient: {
  alias: field: {}
  name: "ambient"
  field: {
    temperature: { name: "temperature", kind: "field", type: "\`$NUMBER\`" }
    flow:        { name: "flow",        kind: "field", type: "\`$NUMBER\`" }
  }
  fields: {
    "flow": { h: 'Flow', n: "flow",        r: false, t: "\`$NUMBER\`" }
    "temperature": { h: 'Temperature', n: "temperature", r: false, t: "\`$NUMBER\`" }
  }
  op: {
    load: {
      name: "load"
      points: [ {
        g: {}, m: "GET", o: "/ambient", s: [{ lit: "ambient" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}


# List-only: nothing can be fetched, created or removed by id.
main: kit: entity: history: {
  alias: field: {}
  name: "history"
  field: {
    id:   { name: "id",   kind: "field", type: "\`$STRING\`", required: true }
    year: { name: "year", kind: "field", type: "\`$INTEGER\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id",   r: true,  t: "\`$STRING\`" }
    "year": { h: 'Year', n: "year", r: false, t: "\`$INTEGER\`" }
  }
  op: {
    list: {
      name: "list"
      points: [ {
        g: {}, m: "GET", o: "/history", s: [{ lit: "history" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}


# RESERVED NAMES. These four entity names collide with something that
# already exists in the generated code, and each one shipped a broken SDK:
#
#   utility  -> php private $_utility on the SDK class (fatal redeclare)
#   graph_ql -> php graphql(), added by the 2.x GraphQL rollout. PHP method
#               names are CASE-INSENSITIVE, so GraphQl() collides (fatal)
#   console  -> the JS/TS global. A generated for (const console of ...)
#               shadows it, and the example's own console.log then resolves
#               to the entity: "console.log is not a function"
#   record   -> the TS builtin generic Record<K,V>. export interface
#               Record {...} shadows it for the rest of the file, so
#               canonToType's own Record<string, any> (a generic-object
#               field) breaks: "Type 'Record' is not generic" — found
#               converting Airtable, whose record entity has exactly
#               this shape.
#
# The generator owns helpers for exactly this (safeVarName, isReservedName,
# exampleVarName, entityClassName); these entities prove they are actually
# applied, in the emitted source AND in the emitted documentation examples.
main: kit: entity: utility: {
  alias: field: {}
  name: "utility"
  field: {
    id:   { name: "id",   kind: "field", type: "\`$STRING\`", required: true }
    tool: { name: "tool", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id",   r: true,  t: "\`$STRING\`" }
    "tool": { h: 'Tool', n: "tool", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: {
      name: "list"
      points: [ {
        g: {}, m: "GET", o: "/utility", s: [{ lit: "utility" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: entity: graph_ql: {
  alias: field: {}
  name: "graph_ql"
  field: {
    id:    { name: "id",    kind: "field", type: "\`$STRING\`", required: true }
    query: { name: "query", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id",    r: true,  t: "\`$STRING\`" }
    "query": { h: 'Query', n: "query", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: {
      name: "list"
      points: [ {
        g: {}, m: "GET", o: "/graphql", s: [{ lit: "graphql" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: entity: console: {
  alias: field: {}
  name: "console"
  field: {
    id:    { name: "id",    kind: "field", type: "\`$STRING\`", required: true }
    maker: { name: "maker", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id",    r: true,  t: "\`$STRING\`" }
    "maker": { h: 'Maker', n: "maker", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: {
      name: "list"
      points: [ {
        g: {}, m: "GET", o: "/console", s: [{ lit: "console" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

# fields carries an OBJECT-typed field, canonToType's own "Record<string,
# any>" — the self-shadowing half of the collision, not just the name.
main: kit: entity: record: {
  alias: field: {}
  name: "record"
  field: {
    id:     { name: "id",     kind: "field", type: "\`$STRING\`", required: true }
    fields: { name: "fields", kind: "field", type: "\`$OBJECT\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id",     r: true,  t: "\`$STRING\`" }
    "fields": { h: 'Fields', n: "fields", r: false, t: "\`$OBJECT\`" }
  }
  op: {
    list: {
      name: "list"
      points: [ {
        g: {}, m: "GET", o: "/record", s: [{ lit: "record" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}


main: kit: flow: BasicUtilityFlow: {
  entity: "utility", kind: "basic", name: "BasicUtilityFlow"
  step: [
    { o: "list", i: { ref: "utility_ref01", srcdatavar: "utility_ref01_data", suffix: "_dt0" } }
  ]
}

main: kit: flow: BasicGraphQlFlow: {
  entity: "graph_ql", kind: "basic", name: "BasicGraphQlFlow"
  step: [
    { o: "list", i: { ref: "graph_ql_ref01", srcdatavar: "graph_ql_ref01_data", suffix: "_dt0" } }
  ]
}

main: kit: flow: BasicConsoleFlow: {
  entity: "console", kind: "basic", name: "BasicConsoleFlow"
  step: [
    { o: "list", i: { ref: "console_ref01", srcdatavar: "console_ref01_data", suffix: "_dt0" } }
  ]
}

main: kit: flow: BasicRecordFlow: {
  entity: "record", kind: "basic", name: "BasicRecordFlow"
  step: [
    { o: "list", i: { ref: "record_ref01", srcdatavar: "record_ref01_data", suffix: "_dt0" } }
  ]
}


main: kit: flow: BasicPlanetFlow: {
  entity: "planet", kind: "basic", name: "BasicPlanetFlow"
  step: [
    # Shaped like a REAL apidef-derived flow (voxgig-solardemo-sdk's
    # BasicPlanetFlow), not a hand-simplified one: create, list, update,
    # load, remove, with the srcdatavar/suffix bindings apidef actually
    # emits. A weaker fixture generated a weaker test, and missed a
    # regression that broke every consumer's flow suite.
    { o: "create", i: { ref: "planet_ref01" } }
    { o: "list" }
    { o: "update", i: {
        ref: "planet_ref01", srcdatavar: "planet_ref01_data",
        suffix: "_up0", textfield: "kind" } }
    # apidef writes no patch step; this one is shaped as its update steps
    # are, mark included, so every flow test calls the patch it documents.
    { o: "patch", i: {
        ref: "planet_ref01", srcdatavar: "planet_ref01_data",
        suffix: "_pt0", textfield: "title" }
      s: [{ apply: "TextFieldMark", def: { mark: "Mark01-planet_ref01" } }] }
    { o: "load", i: {
        ref: "planet_ref01", srcdatavar: "planet_ref01_data", suffix: "_dt0" } }
    { o: "remove", i: { ref: "planet_ref01", suffix: "_rm0" } }
  ]
}

main: kit: flow: BasicAmbientFlow: {
  entity: "ambient", kind: "basic", name: "BasicAmbientFlow"
  step: [
    { o: "load", i: { ref: "ambient_ref01", srcdatavar: "ambient_ref01_data", suffix: "_dt0" } }
  ]
}

main: kit: flow: BasicHistoryFlow: {
  entity: "history", kind: "basic", name: "BasicHistoryFlow"
  step: [
    { o: "list", i: { ref: "history_ref01", srcdatavar: "history_ref01_data", suffix: "_dt0" } }
  ]
}
`


// An entity with no create: its flow loads the record its own list returns.
const CREATELESS_ENTITY = `
main: kit: entity: metric: {
  alias: field: {}
  name: "metric"
  id: { field: "id", name: "id" }
  field: {
    id: { name: "id", kind: "field", type: "\`$STRING\`", required: true }
    count: { name: "count", kind: "field", type: "\`$NUMBER\`" }
  }
  fields: {
    "count": { h: 'Count', n: "count", r: false, t: "\`$NUMBER\`" }
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
  }
  op: {
    list: { name: "list", points: [ { g: {}, m: "GET", o: "/metric", s: [{ lit: "metric" }],
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/metric/{id}", s: [{ lit: "metric" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: flow: BasicMetricFlow: {
  entity: "metric", kind: "basic", name: "BasicMetricFlow"
  step: [
    { o: "list", i: { ref: "metric_ref01" } }
    { o: "load", i: { ref: "metric_ref01", srcdatavar: "metric_ref01_data", suffix: "_dt0" } }
  ]
}
`


const STEPLESS_ENTITY = `
main: kit: entity: quiet: {
  alias: field: {}
  name: "quiet"
  id: { field: "id", name: "id" }
  field: {
    id: { name: "id", kind: "field", type: "\`$STRING\`", required: true }
  }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: {
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/quiet/{id}", s: [{ lit: "quiet" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: flow: BasicQuietFlow: {
  entity: "quiet", kind: "basic", name: "BasicQuietFlow"
}
`


// Required parameters a live run can only take from their examples: a list
// under a path parameter, a list requiring a query parameter, and an
// id-less load requiring a query parameter.
const EXAMPLE_PARAM_ENTITIES = `
main: kit: entity: release: {
  alias: field: {}
  name: "release"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: list: { name: "list", points: [
    { g: { params: [ { k: "param", n: "slug", or: "slug", r: true, t: "\`$STRING\`", ex: "php" } ] }
      m: "GET", o: "/api/{slug}.json", s: [{ lit: "api" }, { lit: "{slug}.json" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } }
    { g: {}, m: "GET", o: "/api/products.json", s: [{ lit: "api" }, { lit: "products.json" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } }
  ] }
}

main: kit: entity: offer: {
  alias: field: {}
  name: "offer"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: list: { name: "list", points: [ {
    g: { query: [
      { k: "query", n: "asset", or: "asset", r: true, t: "\`$STRING\`", ex: "BTC" }
      { k: "query", n: "chain", or: "chain", r: false, t: "\`$STRING\`", ex: "eth" }
    ] }
    m: "GET", o: "/offers", s: [{ lit: "offers" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: entity: guess: {
  alias: field: {}
  name: "guess"
  fields: { "age": { h: 'Age', n: "age", r: false, t: "\`$NUMBER\`" } }
  op: load: { name: "load", points: [ {
    g: { query: [ { k: "query", n: "name", or: "name", r: true, t: "\`$STRING\`", ex: "michael" } ] }
    m: "GET", o: "/"
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: flow: BasicReleaseFlow: {
  entity: "release", kind: "basic", name: "BasicReleaseFlow"
  step: [ { o: "list" } ]
}

main: kit: flow: BasicOfferFlow: {
  entity: "offer", kind: "basic", name: "BasicOfferFlow"
  step: [ { o: "list" } ]
}

main: kit: flow: BasicGuessFlow: {
  entity: "guess", kind: "basic", name: "BasicGuessFlow"
  step: [ { o: "load", i: { ref: "guess_ref01", srcdatavar: "guess_ref01_data", suffix: "_dt0" } } ]
}
`


function exampleParams(): string {
  return entityOnly(EXAMPLE_PARAM_ENTITIES)
}


// Query and path parameters whose model name (n) differs from the wire's (or).
const WIRE_NAME_ENTITIES = `
main: kit: entity: rating: {
  alias: field: {}
  name: "rating"
  fields: { "change": { h: 'Change', n: "change", r: false, t: "\`$INTEGER\`" } }
  op: {
    load: { name: "load", points: [ {
      g: { query: [
        { k: "query", n: "opponent_rating", or: "opponentRating", r: true, t: "\`$INTEGER\`", ex: 1400 }
        { k: "query", n: "k_factor", or: "kFactor", r: false, t: "\`$INTEGER\`", ex: 32 }
      ] }
      m: "GET", o: "/elo-calculator", s: [{ lit: "elo-calculator" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    list: { name: "list", points: [ {
      g: { query: [
        { k: "query", n: "player_rating", or: "playerRating", r: true, t: "\`$INTEGER\`", ex: 1500 }
      ] }
      m: "GET", o: "/ratings", s: [{ lit: "ratings" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: entity: player: {
  alias: field: {}
  name: "player"
  fields: { "name": { h: 'Name', n: "name", r: false, t: "\`$STRING\`" } }
  op: load: { name: "load", points: [ {
    g: { params: [ { k: "param", n: "player_id", or: "playerId", r: true, t: "\`$STRING\`", ex: "p1" } ] }
    m: "GET", o: "/player/{playerId}", s: [{ lit: "player" }, { var: "player_id" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: flow: BasicRatingFlow: {
  entity: "rating", kind: "basic", name: "BasicRatingFlow"
  step: [ { o: "list" } ]
}

main: kit: flow: BasicPlayerFlow: {
  entity: "player", kind: "basic", name: "BasicPlayerFlow"
  step: [ { o: "load", i: { ref: "player_ref01", srcdatavar: "player_ref01_data", suffix: "_dt0" } } ]
}
`


function wireNameParams(): string {
  return entityOnly(WIRE_NAME_ENTITIES)
}


// Django routes: each ends with a slash, which its segments do not hold.
const SLASH_ENTITIES = `
main: kit: entity: lobby: {
  alias: field: {}
  name: "lobby"
  fields: { "name": { h: 'Name', n: "name", r: false, t: "\`$STRING\`" } }
  op: {
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$INTEGER\`", ex: 391 } ] }
      m: "GET", o: "/api/lobby/{id}/", s: [{ lit: "api" }, { lit: "lobby" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    list: { name: "list", points: [ {
      m: "GET", o: "/api/lobby/", s: [{ lit: "api" }, { lit: "lobby" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: flow: BasicLobbyFlow: {
  entity: "lobby", kind: "basic", name: "BasicLobbyFlow"
  step: [ { o: "list" } ]
}
`


function slashRoutes(): string {
  return entityOnly(SLASH_ENTITIES)
}


// Flows a GET-only live run cannot make whole, and a required enum query.
// Entities whose only operation is a DELETE: a flow that lists a create the
// entity lacks beside the remove, and a flow with no step at all.
const WRITE_ONLY_ENTITIES = ['token', 'session'].map((name) => {
  const Name = name[0].toUpperCase() + name.slice(1)
  return `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  fields: {}
  op: remove: { name: "remove", points: [ { g: {}, m: "DELETE", o: "/${name}", s: [{ lit: "${name}" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: flow: Basic${Name}Flow: {
  entity: "${name}", kind: "basic", name: "Basic${Name}Flow"
  step: [` + ('token' === name ? ` { o: "create", i: { ref: "token_ref01" } }
    { o: "remove", i: { ref: "token_ref01", suffix: "_rm0" } } ` : '') + `]
}
`
}).join('')


const GETONLY_ENTITIES = WRITE_ONLY_ENTITIES + `
main: kit: entity: game: {
  alias: field: {}
  name: "game"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" } }
  op: create: { name: "create", points: [ { g: {}, m: "POST", o: "/game", s: [{ lit: "game" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  op: load: { name: "load", points: [ {
    g: { params: [ { k: "param", n: "id", or: "gameId", r: true, t: "\`$STRING\`" } ] }
    m: "GET", o: "/game/{gameId}", q: { exist: ["id"] }, r: { param: { gameId: "id" } }
    s: [{ lit: "game" }, { var: "id" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: entity: chart: {
  alias: field: {}
  name: "chart"
  fields: { "angle": { h: 'Angle', n: "angle", r: false, t: "\`$NUMBER\`" } }
  op: create: { name: "create", points: [ { g: {}, m: "POST", o: "/chart", s: [{ lit: "chart" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  op: load: { name: "load", points: [ { g: {}, m: "GET", o: "/sky", s: [{ lit: "sky" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: entity: estimate: {
  alias: field: {}
  name: "estimate"
  fields: { "size": { h: 'Size', n: "size", r: false, t: "\`$NUMBER\`" } }
  op: create: { name: "create", points: [ { g: {}, m: "POST", o: "/estimate", s: [{ lit: "estimate" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  op: list: { name: "list", points: [ { g: {}, m: "GET", o: "/estimate", s: [{ lit: "estimate" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: entity: router: {
  alias: field: {}
  name: "router"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" } }
  op: create: { name: "create", points: [ { g: {}, m: "POST", o: "/router", s: [{ lit: "router" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  op: remove: { name: "remove", points: [ {
    g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" } ] }
    m: "DELETE", o: "/router/{id}", q: { exist: ["id"] }
    s: [{ lit: "router" }, { var: "id" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: entity: quote: {
  alias: field: {}
  name: "quote"
  fields: { "price": { h: 'Price', n: "price", r: false, t: "\`$NUMBER\`" } }
  op: list: { name: "list", points: [ {
    g: { query: [ { k: "query", n: "asset", or: "asset", r: true, t: "\`$STRING\`" } ] }
    m: "GET", o: "/quote", s: [{ lit: "quote" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: flow: BasicGameFlow: {
  entity: "game", kind: "basic", name: "BasicGameFlow"
  step: [ { o: "create", i: { ref: "game_ref01" } }
    { o: "load", m: { id: "game01" }, i: { ref: "game_ref01", srcdatavar: "game_ref01_data", suffix: "_dt0" } } ]
}

main: kit: flow: BasicChartFlow: {
  entity: "chart", kind: "basic", name: "BasicChartFlow"
  step: [ { o: "create", i: { ref: "chart_ref01" } }
    { o: "load", i: { ref: "chart_ref01", srcdatavar: "chart_ref01_data", suffix: "_dt0" } } ]
}

main: kit: flow: BasicEstimateFlow: {
  entity: "estimate", kind: "basic", name: "BasicEstimateFlow"
  step: [ { o: "create", i: { ref: "estimate_ref01" } }, { o: "list", i: { ref: "estimate_ref01" } } ]
}

main: kit: flow: BasicRouterFlow: {
  entity: "router", kind: "basic", name: "BasicRouterFlow"
  step: [ { o: "create", i: { ref: "router_ref01" } }
    { o: "remove", m: { id: "router01" }, i: { ref: "router_ref01" } } ]
}

main: kit: flow: BasicQuoteFlow: {
  entity: "quote", kind: "basic", name: "BasicQuoteFlow"
  step: [ { o: "list" } ]
}
`


const GETONLY_FACTS: Record<string, any> = {
  'GET /quote': { protocol: 'http', parameters: [
    { name: 'asset', in: 'query', required: true, schema: { type: 'string', enum: ['BTC', 'ETH'] } }] },
}


function getOnlyFlows(): string {
  return entityOnly(GETONLY_ENTITIES)
}


function getOnlyBuildctx(): any {
  return { resolved: { operation: (m: string, o: string) => GETONLY_FACTS[m.toUpperCase() + ' ' + o] } }
}


// Loads of a listed record: by its lang and id beside a parameterless route, and under its company.
const MULTIROUTE_ENTITIES = `
main: kit: entity: proverb: {
  alias: field: {}
  name: "proverb"
  id: { field: "id", from: { id: "id", lang: "lang" }, name: "id", parts: ["lang", "id"], sep: "/" }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "lang": { h: 'Lang', n: "lang", r: true, t: "\`$STRING\`" }
    "text": { h: 'Text', n: "text", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: { name: "list", points: [ { g: {}, m: "GET", o: "/proverbs", q: { exist: [] }
      s: [{ lit: "proverbs" }], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    load: { name: "load", points: [
      { g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" }
          { k: "param", n: "lang", or: "lang", r: true, t: "\`$STRING\`" } ] }
        m: "GET", o: "/proverbs/{lang}/{id}", q: { exist: ["id", "lang"] }
        s: [{ lit: "proverbs" }, { var: "lang" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" } }
      { g: {}, m: "GET", o: "/proverbs/random", q: { exist: [] }
        s: [{ lit: "proverbs" }, { lit: "random" }], t: { req: "\`reqdata\`", res: "\`body\`" } }
    ] }
  }
}

main: kit: entity: job: {
  alias: field: {}
  name: "job"
  id: { field: "id", name: "id" }
  fields: {
    "company": { h: 'Company', n: "company", r: false, t: "\`$STRING\`" }
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: { name: "list", points: [ {
      g: { params: [ { k: "param", n: "company", or: "company", r: true, t: "\`$STRING\`", ex: "acme" } ] }
      m: "GET", o: "/board/{company}/job", q: { exist: ["company"] }
      s: [{ lit: "board" }, { var: "company" }, { lit: "job" }], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "company", or: "company", r: true, t: "\`$STRING\`", ex: "acme" }
          { k: "param", n: "id", or: "idOrSlug", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/board/{company}/job/{idOrSlug}", q: { exist: ["company", "id"] }, r: { param: { idOrSlug: "id" } }
      s: [{ lit: "board" }, { var: "company" }, { lit: "job" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: flow: BasicProverbFlow: {
  entity: "proverb", kind: "basic", name: "BasicProverbFlow"
  step: [
    { o: "list", v: [{ apply: "ItemExists", def: { ref: "proverb_ref01" } }] }
    { o: "load", i: { ref: "proverb_ref01", srcdatavar: "proverb_ref01_data", suffix: "_dt0" } }
  ]
}

main: kit: flow: BasicJobFlow: {
  entity: "job", kind: "basic", name: "BasicJobFlow"
  step: [
    { o: "list", m: { company: "company01" }, v: [{ apply: "ItemExists", def: { ref: "job_ref01" } }] }
    { o: "load", m: { company: "company01", id: "job01" }
      i: { ref: "job_ref01", srcdatavar: "job_ref01_data", suffix: "_dt0" } }
  ]
}
`


function multiRouteLoad(): string {
  return entityOnly(MULTIROUTE_ENTITIES)
}


const KEYLESS_ENTITIES = `
main: kit: entity: slug: {
  alias: field: {}
  name: "slug"
  fields: {
    "name": { h: 'Name', n: "name", r: true, t: "\`$STRING\`" }
    "slug": { h: 'Slug', n: "slug", r: true, t: "\`$STRING\`" }
  }
  op: {
    load: { name: "load", points: [
      { g: { params: [ { k: "param", n: "slug", or: "slug", r: true, t: "\`$STRING\`" } ] }
        m: "GET", o: "/colleges/{slug}.json", q: { exist: ["slug"] }
        s: [{ lit: "colleges" }, { lit: "{slug}.json" }], t: { req: "\`reqdata\`", res: "\`body\`" } }
      { g: { params: [ { k: "param", n: "slug", or: "slug", r: true, t: "\`$STRING\`" } ] }
        m: "GET", o: "/majors/{slug}.json", q: { exist: ["slug"] }
        s: [{ lit: "majors" }, { lit: "{slug}.json" }], t: { req: "\`reqdata\`", res: "\`body\`" } }
    ] }
  }
}

main: kit: entity: rate: {
  alias: field: {}
  name: "rate"
  fields: {
    "amount": { h: 'Amount', n: "amount", r: true, t: "\`$INTEGER\`" }
    "base": { h: 'Base', n: "base", r: true, t: "\`$STRING\`" }
    "label": { h: 'Label', n: "label", r: false, t: "\`$STRING\`" }
  }
  op: {
    load: { name: "load", points: [
      { g: { params: [ { k: "param", n: "amount", or: "amount", r: true, t: "\`$INTEGER\`" }
          { k: "param", n: "base", or: "base", r: true, t: "\`$STRING\`" } ] }
        m: "GET", o: "/rates/{amount}-{base}", q: { exist: ["amount", "base"] }
        s: [{ lit: "rates" }, { lit: "{amount}-{base}" }], t: { req: "\`reqdata\`", res: "\`body\`" } }
    ] }
  }
}

main: kit: flow: BasicSlugFlow: {
  entity: "slug", kind: "basic", name: "BasicSlugFlow"
  step: [
    { o: "load", m: { slug: "slug01" }
      i: { ref: "slug_ref01", srcdatavar: "slug_ref01_data", suffix: "_dt0" } }
  ]
}

main: kit: flow: BasicRateFlow: {
  entity: "rate", kind: "basic", name: "BasicRateFlow"
  step: [
    { o: "load", m: { amount: "amount01", base: "base01" }
      i: { ref: "rate_ref01", srcdatavar: "rate_ref01_data", suffix: "_dt0" } }
  ]
}
`


function keylessLoad(): string {
  return entityOnly(KEYLESS_ENTITIES)
}


// Direct loads found by listing (bank, vault) and not (price, setting).
const DISCOVERY_ENTITIES = `
main: kit: entity: price: {
  alias: field: {}
  name: "price"
  fields: { "price": { h: 'Price', n: "price", r: false, t: "\`$NUMBER\`" } }
  op: {
    list: { name: "list", points: [ { g: {}, m: "GET", o: "/fixings", s: [{ lit: "fixings" }],
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    load: { name: "load", points: [ {
      g: { query: [ { k: "query", n: "gpu", or: "gpu", r: true, t: "\`$STRING\`", ex: "h100" } ] }
      m: "GET", o: "/availability", s: [{ lit: "availability" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: entity: bank: {
  alias: field: {}
  name: "bank"
  fields: {
    "name": { h: 'Name', n: "name", r: false, t: "\`$STRING\`" }
    "slug": { h: 'Slug', n: "slug", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: { name: "list", points: [ { g: {}, m: "GET", o: "/banks", s: [{ lit: "banks" }],
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "slug", or: "slug", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/banks/{slug}", s: [{ lit: "banks" }, { var: "slug" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: entity: vault: {
  alias: field: {}
  name: "vault"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: {
    list: { name: "list", points: [ { g: {}, m: "GET", o: "/vaults", s: [{ lit: "vaults" }],
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/vaults/{id}", s: [{ lit: "vaults" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: entity: setting: {
  alias: field: {}
  name: "setting"
  fields: { "mode": { h: 'Mode', n: "mode", r: false, t: "\`$STRING\`" } }
  op: {
    list: { name: "list", points: [ {
      g: { params: [ { k: "param", n: "org_id", or: "org_id", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/orgs/{org_id}/settings", s: [{ lit: "orgs" }, { var: "org_id" }, { lit: "settings" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "org_id", or: "org_id", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/orgs/{org_id}/setting", s: [{ lit: "orgs" }, { var: "org_id" }, { lit: "setting" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: flow: BasicPriceFlow: { entity: "price", kind: "basic", name: "BasicPriceFlow", step: [ { o: "list" } ] }
main: kit: flow: BasicBankFlow: { entity: "bank", kind: "basic", name: "BasicBankFlow", step: [ { o: "list" } ] }
main: kit: flow: BasicVaultFlow: { entity: "vault", kind: "basic", name: "BasicVaultFlow", step: [ { o: "list" } ] }
main: kit: flow: BasicSettingFlow: {
  entity: "setting", kind: "basic", name: "BasicSettingFlow"
  step: [ { o: "list", m: { org_id: "org01" } } ]
}
`

// Flows a live run fills from route examples where *_ENTID gives none.
const LIVE_FALLBACK_ENTITIES = `
main: kit: entity: repo: {
  alias: field: {}
  name: "repo"
  fields: { "name": { h: 'Name', n: "name", r: false, t: "\`$STRING\`" } }
  op: load: { name: "load", points: [ {
    g: { params: [ { k: "param", n: "slug", or: "slug", r: true, t: "\`$STRING\`", ex: "supabase-supabase" } ] }
    m: "GET", o: "/repos/{slug}.json", q: { exist: ["slug"] }
    s: [{ lit: "repos" }, { lit: "{slug}.json" }], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: entity: profile: {
  alias: field: {}
  name: "profile"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$INTEGER\`" } }
  op: load: { name: "load", points: [ {
    g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$INTEGER\`", ex: 4489 } ] }
    m: "GET", o: "/profile/{id}/", q: { exist: ["id"] }
    s: [{ lit: "profile" }, { var: "id" }], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: entity: lobbyist: {
  alias: field: {}
  name: "lobbyist"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: list: { name: "list", points: [ {
    g: { params: [ { k: "param", n: "chamber", or: "chamber", r: true, t: "\`$STRING\`", ex: "sf" } ] }
    m: "GET", o: "/lobbyists-{chamber}.json", q: { exist: ["chamber"] }
    s: [{ lit: "lobbyists-{chamber}.json" }], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: entity: geo: {
  alias: field: {}
  name: "geo"
  fields: { "name": { h: 'Name', n: "name", r: false, t: "\`$STRING\`" } }
  op: load: { name: "load", points: [ {
    g: { query: [ { k: "query", n: "locale", or: "locale", r: true, t: "\`$STRING\`", ex: "en" } ] }
    m: "GET", o: "/geo/bootstrap", q: { "$action": "bootstrap", exist: ["locale"] }
    s: [{ lit: "geo" }, { lit: "bootstrap" }], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: entity: suggestion: {
  alias: field: {}
  name: "suggestion"
  fields: { "name": { h: 'Name', n: "name", r: false, t: "\`$STRING\`" } }
  op: list: { name: "list", points: [ {
    g: { query: [ { k: "query", n: "q", or: "q", r: true, t: "\`$STRING\`", ex: "mitte" } ] }
    m: "GET", o: "/search/suggest", q: { "$action": "suggest", exist: ["q"] }
    s: [{ lit: "search" }, { lit: "suggest" }], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: entity: trending: {
  alias: field: {}
  name: "trending"
  fields: { "name": { h: 'Name', n: "name", r: false, t: "\`$STRING\`" } }
  op: list: { name: "list", points: [ {
    g: { query: [
      { k: "query", n: "lang", or: "lang", r: true, t: "\`$STRING\`", ex: "uk" }
      { k: "query", n: "limit", or: "limit", r: false, t: "\`$INTEGER\`", ex: 3 }
      { k: "query", n: "site_id", or: "siteId", r: true, t: "\`$INTEGER\`", ex: 1 }
    ] }
    m: "GET", o: "/news/getTrendingNews", q: { exist: ["lang", "site_id"] }
    s: [{ lit: "news" }, { lit: "getTrendingNews" }], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: flow: BasicTrendingFlow: {
  entity: "trending", kind: "basic", name: "BasicTrendingFlow"
  step: [ { o: "list" } ]
}

main: kit: flow: BasicRepoFlow: {
  entity: "repo", kind: "basic", name: "BasicRepoFlow"
  step: [ { o: "load", m: { slug: "slug01" }, i: { ref: "repo_ref01", srcdatavar: "repo_ref01_data", suffix: "_dt0" } } ]
}

main: kit: flow: BasicProfileFlow: {
  entity: "profile", kind: "basic", name: "BasicProfileFlow"
  step: [ { o: "load", m: { id: "profile01" }
    i: { ref: "profile_ref01", srcdatavar: "profile_ref01_data", suffix: "_dt0" } } ]
}

main: kit: flow: BasicLobbyistFlow: {
  entity: "lobbyist", kind: "basic", name: "BasicLobbyistFlow"
  step: [ { o: "list", m: { chamber: "chamber01" } } ]
}

main: kit: flow: BasicGeoFlow: {
  entity: "geo", kind: "basic", name: "BasicGeoFlow"
  step: [ { o: "load", i: { ref: "geo_ref01", srcdatavar: "geo_ref01_data", suffix: "_dt0" } } ]
}

main: kit: flow: BasicSuggestionFlow: {
  entity: "suggestion", kind: "basic", name: "BasicSuggestionFlow"
  step: [ { o: "list" } ]
}
`


function directDiscovery(): string {
  return entityOnly(DISCOVERY_ENTITIES)
}

function liveFallbacks(): string {
  return entityOnly(LIVE_FALLBACK_ENTITIES)
}


// Records addressed by their slug: a device carries no id, an article an
// unrelated one beside the slug.
const SLUG_KEYED_ENTITIES = ['device', 'article'].map((name: string) => `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "slug", name: "id" }
  fields: {${'article' === name ? `
    "id": { h: 'Id', n: "id", r: true, t: "\`$INTEGER\`" }` : ''}
    "name": { h: 'Name', n: "name", r: true, t: "\`$STRING\`" }
    "slug": { h: 'Slug', n: "slug", r: true, t: "\`$STRING\`" }
  }
  op: {
    list: { name: "list", points: [ { g: {}, m: "GET", o: "/${name}s", q: { exist: [] }
      s: [{ lit: "${name}s" }], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "id", or: "slug", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/${name}s/{slug}", q: { exist: ["id"] }, r: { param: { slug: "id" } }
      s: [{ lit: "${name}s" }, { var: "id" }], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: flow: Basic${name[0].toUpperCase() + name.slice(1)}Flow: {
  entity: "${name}", kind: "basic", name: "Basic${name[0].toUpperCase() + name.slice(1)}Flow"
  step: [
    { o: "list", v: [{ apply: "ItemExists", def: { ref: "${name}_ref01" } }] }
    { o: "load", m: { id: "${name}01" }
      i: { ref: "${name}_ref01", srcdatavar: "${name}_ref01_data", suffix: "_dt0" } }
  ]
}
`).join('')


function slugKeyed(): string {
  return entityOnly(SLUG_KEYED_ENTITIES)
}


const identityPoint = (path: string, param: string, ex?: string | number, type = 'STRING') => `{
      g: { params: [ { k: "param", n: "id", or: "${param}", r: true, t: "\`$${type}\`"${
  undefined === ex ? '' : ', ex: ' + JSON.stringify(ex)} } ] }
      m: "GET", o: "${path}/{${param}}", q: { exist: ["id"] }, r: { param: { ${param}: "id" } }
      s: [${path.slice(1).split('/').map((lit) => `{ lit: "${lit}" }, `).join('')}{ var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } }`

const identityEntity = (name: string, id: string, fields: [string, string, boolean?][], load: string,
  list = false) => `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "${id}", name: "id" }
  fields: {${fields.map(([n, t, syn]) => `
    "${n}": { h: '${n}', n: "${n}", r: false, t: "\`$${t}\`"${syn ? ', syn: true' : ''} }`).join('')}
  }
  op: {${list ? `
    list: { name: "list", points: [ { g: {}, m: "GET", o: "/${name}", q: { exist: [] }
      s: [{ lit: "${name}" }], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }` : ''}
    load: { name: "load", points: [ ${load} ] }
  }
}

main: kit: flow: Basic${name[0].toUpperCase() + name.slice(1)}Flow: {
  entity: "${name}", kind: "basic", name: "Basic${name[0].toUpperCase() + name.slice(1)}Flow"
  step: [${list ? ' { o: "list" }' : ''}
    { o: "load", m: { id: "${name}01" }
      i: { ref: "${name}_ref01", srcdatavar: "${name}_ref01_data", suffix: "_dt0" } }
  ]
}
`


const pathParam = (name: string, or: string, ex: string | number, type = 'STRING') =>
  `{ k: "param", n: "${name}", or: "${or}", r: true, t: "\`$${type}\`", ex: ${JSON.stringify(ex)} }`

const listPoint = (path: string, params: string[], exist: string[], rename = '') => `{
      g: { params: [ ${params.join(' ')} ] }
      m: "GET", o: "${path}", q: { exist: ${JSON.stringify(exist)} }${rename ? `, r: { param: { ${rename} } }` : ''}
      s: [${path.slice(1).split('/').map((part) => part.startsWith('{') ?
    `{ var: "${exist[0]}" }` : `{ lit: "${part}" }`).join(', ')}]
      t: { req: "\`reqdata\`", res: "\`body\`" } }`

const PARTS_ENTITY = `
main: kit: entity: announcement: {
  alias: field: {}
  name: "announcement"
  id: { field: "id", name: "id", parts: ["currency", "indicator"]
    from: { currency: "currency", indicator: "indicator" }, sep: "/" }
  fields: {
    "currency": { h: 'Currency', n: "currency", r: true, t: "\`$STRING\`" }
    "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" }
    "indicator": { h: 'Indicator', n: "indicator", r: true, t: "\`$STRING\`" }
    "name": { h: 'Name', n: "name", r: false, t: "\`$STRING\`" }
  }
  op: load: { name: "load", points: [ {
    g: { params: [ ${pathParam('currency', 'currency', 'USD')} ${pathParam('indicator', 'indicator', 'inflation')} ] }
    m: "GET", o: "/announcements/{currency}/{indicator}", q: { exist: ["currency", "indicator"] }
    s: [{ lit: "announcements" }, { var: "currency" }, { var: "indicator" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } }
    { g: {}, m: "GET", o: "/announcements/latest", q: { exist: [] }
      s: [{ lit: "announcements" }, { lit: "latest" }], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
}

main: kit: flow: BasicAnnouncementFlow: {
  entity: "announcement", kind: "basic", name: "BasicAnnouncementFlow"
  step: [ { o: "load", i: { ref: "announcement_ref01", srcdatavar: "announcement_ref01_data", suffix: "_dt0" } } ]
}
`

const UNROUTED_ENTITIES = `
main: kit: entity: episode: {
  alias: field: {}
  name: "episode"
  fields: {
    "episode_number": { h: 'Episode Number', n: "episode_number", r: false, t: "\`$INTEGER\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: list: { name: "list", points: [
    ${listPoint('/episodes/random/{count}', [pathParam('count', 'count', 1, 'INTEGER')], ['count'])}
    ${listPoint('/episode/{episodeNumber}', [pathParam('episode_number', 'episodeNumber', 420, 'INTEGER')],
    ['episode_number'], 'episodeNumber: "episode_number"')}
    ${listPoint('/episodes/{episodeNumbers}', [pathParam('episode_number', 'episodeNumbers', '666,667')],
    ['episode_number'], 'episodeNumbers: "episode_number"')}
  ] }
}

main: kit: flow: BasicEpisodeFlow: {
  entity: "episode", kind: "basic", name: "BasicEpisodeFlow"
  step: [ { o: "list", m: { episode_number: "episode_number01" }
    v: [{ apply: "ItemExists", def: { ref: "episode_ref01" } }] } ]
}

main: kit: entity: track: {
  alias: field: {}
  name: "track"
  id: { field: "id", name: "id" }
  fields: {
    "album_id": { h: 'Album Id', n: "album_id", r: false, t: "\`$STRING\`" }
    "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" }
    "name": { h: 'Name', n: "name", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: { name: "list", points: [
      ${listPoint('/tracks/random/{count}', [pathParam('count', 'count', 1, 'INTEGER')], ['count'])}
      {
        g: { params: [ { k: "param", n: "album_id", or: "albumId", r: true, t: "\`$STRING\`" } ] }
        m: "GET", o: "/albums/{albumId}/tracks", q: { exist: ["album_id"] }, r: { param: { albumId: "album_id" } }
        s: [{ lit: "albums" }, { var: "album_id" }, { lit: "tracks" }], t: { req: "\`reqdata\`", res: "\`body\`" } }
    ] }
    load: { name: "load", points: [ ${identityPoint('/tracks', 'trackId', 't1')} ] }
  }
}

main: kit: flow: BasicTrackFlow: {
  entity: "track", kind: "basic", name: "BasicTrackFlow"
  step: [
    { o: "list", m: { album_id: "album01" } }
    { o: "load", m: { id: "track01" }, i: { ref: "track_ref01", srcdatavar: "track_ref01_data", suffix: "_dt0" } }
  ]
}
`


const GROUP_ENTITY = `
main: kit: entity: group: {
  alias: field: {}
  name: "group"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" }
    "name": { h: 'Name', n: "name", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: { name: "list", points: [
      {
        g: { params: [ { k: "param", n: "group_name", or: "group-name", r: true, t: "\`$STRING\`" } ] }
        m: "GET", o: "/api/all/group/{group-name}", q: { exist: ["group_name"] }
        r: { param: { "group-name": "group_name" } }
        s: [{ lit: "api" }, { lit: "all" }, { lit: "group" }, { var: "group_name" }]
        t: { req: "\`reqdata\`", res: "\`body\`" } }
      { g: {}, m: "GET", o: "/api/groups", q: { exist: [] }
        s: [{ lit: "api" }, { lit: "groups" }], t: { req: "\`reqdata\`", res: "\`body\`" } }
    ] }
    load: { name: "load", points: [ ${identityPoint('/api/random/group', 'groupName')} ] }
  }
}

main: kit: flow: BasicGroupFlow: {
  entity: "group", kind: "basic", name: "BasicGroupFlow"
  step: [
    { o: "list" }
    { o: "load", m: { id: "group01" }
      i: { ref: "group_ref01", srcdatavar: "group_ref01_data", suffix: "_dt0" } }
  ]
}
`


// Live identities unlike the fixture's: by slug (venue), position (saying), absent
// from listed records (pokemon), with no example (badge), an integer (year), `_id`
// (box), only a model-added field (motto), route parts (announcement); lists whose
// first route takes no binding (episode, track) or has no example for it (group).
const LIVE_IDENTITY_ENTITIES = [
  identityEntity('venue', 'slug', [['id', 'INTEGER'], ['name', 'STRING'], ['slug', 'STRING']],
    identityPoint('/v1/venues', 'slug', 'hq')),
  identityEntity('saying', 'id', [['author', 'STRING'], ['quote', 'STRING']],
    identityPoint('/quotes', 'index', 2, 'INTEGER')),
  identityEntity('pokemon', 'id', [['id', 'INTEGER'], ['name', 'STRING']],
    identityPoint('/pokemon', 'idOrName', '1'), true),
  identityEntity('badge', 'id', [['id', 'STRING'], ['name', 'STRING']],
    identityPoint('/badges', 'id'), true),
  identityEntity('year', 'year', [['year', 'INTEGER'], ['summary', 'STRING']],
    identityPoint('/year', 'year', '1969')),
  identityEntity('box', '_id', [['_id', 'STRING'], ['name', 'STRING']],
    identityPoint('/boxes', 'boxId', '5a0c347b9fd3c2001111b701'), true),
  identityEntity('motto', 'id', [['author', 'STRING'], ['id', 'STRING', true], ['quote', 'STRING']],
    identityPoint('/mottos', 'index', 2, 'INTEGER'), true),
  PARTS_ENTITY,
  UNROUTED_ENTITIES,
  GROUP_ENTITY,
].join('')


function liveIdentities(): string {
  return entityOnly(LIVE_IDENTITY_ENTITIES)
}


// A list whose route requires the query parameters engine and q.
const SEARCH_ENTITY = `
main: kit: entity: search: {
  alias: field: {}
  name: "search"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: list: {
    name: "list"
    points: [ {
      g: { query: [
        { k: "query", n: "engine", or: "engine", r: true, t: "\`$STRING\`", ex: "google" }
        { k: "query", n: "q", or: "q", r: true, t: "\`$STRING\`", ex: "coffee" }
      ] }
      m: "GET", o: "/search"
      s: [{ lit: "search" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ]
  }
}

main: kit: flow: BasicSearchFlow: {
  entity: "search", kind: "basic", name: "BasicSearchFlow"
  step: [ { o: "list", m: { engine: "google", q: "coffee" } } ]
}
`


function searchOnly(): string {
  return entityOnly(SEARCH_ENTITY)
}


// A list-only entity requiring the given [name, type] query parameters.
function listOnly(name: string, params: [string, string][]): string {
  const flow = 'Basic' + name[0].toUpperCase() + name.slice(1) + 'Flow'
  return entityOnly(`
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: list: {
    name: "list"
    points: [ {
      g: { query: [${params.map(([n, t]) => `
        { k: "query", n: ${JSON.stringify(n)}, or: ${JSON.stringify(n)}, r: true, t: ${t} }`).join('')}
      ] }
      m: "GET", o: "/${name}"
      s: [{ lit: "${name}" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ]
  }
}

main: kit: flow: ${flow}: {
  entity: "${name}", kind: "basic", name: "${flow}"
  step: [ { o: "list", m: {} } ]
}
`)
}


// An API whose key is a required parameter of each route, by the name `my_key`.
function keyedRoutes(place: string, name: string): string {
  const arg = (k: string, n: string, or: string) =>
    `{ k: "${k}", n: "${n}", or: "${or}", r: true, t: "\`$STRING\`" }`
  const point = (m: string, o: string, more = '') => {
    const names = [...o.matchAll(/\{(\w+)\}/g)].map((found) => found[1])
    const segs = o.split('/').filter((s) => '' !== s)
      .map((s) => s.startsWith('{') ? `{ var: "${s.slice(1, -1)}" }` : `{ lit: "${s}" }`)
    return `{
      g: { params: [ ${names.map((n) => arg('param', n, n)).join(' ')} ], ${place}: [ ${arg(place, 'my_key', name)} ] }
      m: "${m}", o: "${o}", s: [ ${segs.join(' ')} ]${more}
      q: { exist: ${JSON.stringify([...names, 'my_key'])} }
      t: { req: "\`reqdata\`", res: "\`body\`" } }`
  }
  const scheme = `in: "${place}", name: "${name}"`
  return entityOnly(`
main: kit: config: auth: { active: true, prefix: "", ${scheme} }
main: kit: info: security: { type: "apiKey", ${scheme} }

main: kit: entity: book: {
  alias: field: {}
  name: "book"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: true, t: "\`$STRING\`" }
  }
  op: {
    create: { name: "create", points: [ ${point('POST', '/books', ', bf: ["title"]')} ] }
    list: { name: "list", points: [ ${point('GET', '/authors/{author_id}/books')} ${point('GET', '/books')} ] }
    load: { name: "load", points: [ ${point('GET', '/books/{id}')} ] }
  }
}

main: kit: flow: BasicBookFlow: {
  entity: "book", kind: "basic", name: "BasicBookFlow"
  step: [
    { o: "create", i: { ref: "book_ref01" } }
    { o: "list", i: { ref: "book_ref01" } }
    { o: "load", i: { ref: "book_ref01", srcdatavar: "book_ref01_data", suffix: "_dt0" } }
  ]
}
`)
}


// A list-only entity on one route whose points each require one of the given query parameters.
function selectorList(name: string, selectors: string[]): string {
  const flow = 'Basic' + name[0].toUpperCase() + name.slice(1) + 'Flow'
  return entityOnly(`
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: list: {
    name: "list"
    points: [${selectors.map((sel) => `
      {
        g: { query: [ { k: "query", n: "${sel}", or: "${sel}", r: true, t: "\`$STRING\`" } ] }
        m: "GET", o: "/${name}"
        s: [{ lit: "${name}" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
        q: { exist: ["${sel}"] }
      }`).join('')}
    ]
  }
}

main: kit: flow: ${flow}: {
  entity: "${name}", kind: "basic", name: "${flow}"
  step: [ { o: "list", m: {} } ]
}
`)
}


// A load-only entity whose route holds a placeholder inside a literal
// segment, as a Go module proxy's `/@v/{version}.mod` does.
function embeddedLoad(name: string): string {
  const flow = 'Basic' + name[0].toUpperCase() + name.slice(1) + 'Flow'
  return entityOnly(`
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: load: {
    name: "load"
    points: [ {
      g: { params: [
        { k: "param", n: "${name}_id", or: "${name}_id", r: true, t: "\`$STRING\`" }
        { k: "param", n: "version", or: "version", r: true, t: "\`$STRING\`" }
      ] }
      m: "GET", o: "/${name}/{${name}_id}/@v/{version}.mod"
      s: [{ lit: "${name}" }, { var: "${name}_id" }, { lit: "@v" }, { lit: "{version}.mod" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ]
  }
}

main: kit: flow: ${flow}: {
  entity: "${name}", kind: "basic", name: "${flow}"
  step: [ { o: "load", i: { ref: "${name}_ref01", srcdatavar: "${name}_ref01_data", suffix: "_dt0" } } ]
}
`)
}


// A load-only entity on one route whose points each require one of the given
// query parameters; with `parent`, a route nested under that entity's id.
function selectorLoad(name: string, selectors: string[], parent?: string): string {
  const flow = 'Basic' + name[0].toUpperCase() + name.slice(1) + 'Flow'
  const pid = parent + '_id'
  const nest = null == parent ? null : {
    param: `{ k: "param", n: "${pid}", or: "${pid}", r: true, t: "\`$STRING\`" }`,
    path: `/${parent}/{${pid}}`,
    seg: `{ lit: "${parent}" }, { var: "${pid}" }, `,
  }
  return entityOnly(`
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
${null == nest ? '' : `  relations: ancestors: [[{ kind: "param", entity: path($.main.kit.entity.${parent}) }]]\n`}  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: load: {
    name: "load"
    points: [${selectors.map((sel) => `
      {
        g: {${null == nest ? '' : ` params: [ ${nest.param} ],`} query: [ { k: "query", n: "${sel}", or: "${sel}", r: true, t: "\`$STRING\`" } ] }
        m: "GET", o: "${null == nest ? '' : nest.path}/${name}"
        s: [${null == nest ? '' : nest.seg}{ lit: "${name}" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
        q: { exist: ["${sel}"] }
      }`).join('')}
    ]
  }
}

main: kit: flow: ${flow}: {
  entity: "${name}", kind: "basic", name: "${flow}"
  step: [ { o: "load", i: { ref: "${name}_ref01", srcdatavar: "${name}_ref01_data", suffix: "_dt0" } } ]
}
`)
}


// region and version are path and optional query parameters (audio, and wzn's full and short routes).
function shadowedLoad(): string {
  const param = (n: string) => `{ k: "param", n: "${n}", or: "${n}", r: true, t: "\`$STRING\`" }`
  const query = (n: string) => `{ k: "query", n: "${n}", or: "${n}", r: false, t: "\`$STRING\`" }`
  const deep = (lit: string) => `{
        g: { params: [ ${param('path')}, ${param('region')}, ${param('version')} ]
          query: [ ${query('region')}, ${query('version')} ] }
        m: "GET", o: "/wz/${lit}{region}/{version}/{path}"
        s: [{ lit: "wz" }, ${'' === lit ? '' : `{ lit: "${lit.slice(0, -1)}" }, `}{ var: "region" }, { var: "version" }, { var: "path" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
        q: { exist: ["path", "region", "version"] }
      }`
  const entity = (name: string, points: string[]) => `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id", parts: ["region", "version", "path"], sep: "/" }
  fields: { "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" } }
  op: load: { name: "load", points: [ ${points.join(' ')} ] }
}

main: kit: flow: Basic${name[0].toUpperCase() + name.slice(1)}Flow: {
  entity: "${name}", kind: "basic", name: "Basic${name[0].toUpperCase() + name.slice(1)}Flow"
  step: [ { o: "load", i: { ref: "${name}_ref01", srcdatavar: "${name}_ref01_data", suffix: "_dt0" } } ]
}
`
  return entityOnly(entity('audio', [deep('audio/')]) + entity('wzn', [deep(''), `{
        g: { params: [ ${param('region')}, ${param('version')} ] }
        m: "GET", o: "/wz", s: [{ lit: "wz" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
        q: { exist: ["region", "version"] }
      }`]))
}


// An update whose route has no id, and a patch whose body has it (fruityvice).
function idlessUpdate(): string {
  const body = (op: string, bf: string[]) => `${op}: { name: "${op}", points: [ {
      bf: ${JSON.stringify(bf)}
      m: "${'update' === op ? 'PUT' : 'PATCH'}", o: "/fruit", s: [{ lit: "fruit" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }`
  return entityOnly(`
main: kit: entity: fruit: {
  alias: field: {}
  name: "fruit"
  id: { field: "id", name: "id" }
  fields: {
    "family": { h: 'Family', n: "family", r: false, t: "\`$STRING\`" }
    "genus": { h: 'Genus', n: "genus", r: false, t: "\`$STRING\`" }
    "id": { h: 'Id', n: "id", r: false, t: "\`$INTEGER\`" }
  }
  op: {
    list: { name: "list", points: [ { g: {}, m: "GET", o: "/fruit/all", s: [{ lit: "fruit" }, { lit: "all" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$INTEGER\`" } ] }
      m: "GET", o: "/fruit/{id}", s: [{ lit: "fruit" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    ${body('update', ['family', 'genus'])}
    ${body('patch', ['id', 'family', 'genus'])}
  }
}

main: kit: flow: BasicFruitFlow: {
  entity: "fruit", kind: "basic", name: "BasicFruitFlow"
  step: [
    { o: "list", i: { ref: "fruit_ref01" } }
    { o: "load", i: { ref: "fruit_ref01", srcdatavar: "fruit_ref01_data", suffix: "_dt0" } }
  ]
}
`)
}


// Artil's access rules: matched by `agent_id`, updated per channel at a route that also needs `id`.
function parentKeyedUpdate(): string {
  const param = (n: string) => `{ k: "param", n: "${n}", or: "${n}", r: true, t: "\`$STRING\`" }`
  return entityOnly(`
main: kit: entity: access: {
  alias: field: {}
  name: "access"
  id: { field: "agent_id", name: "id" }
  fields: {
    "admit": { h: 'Admit', n: "admit", r: false, t: "\`$STRING\`" }
    "agent_id": { h: 'AgentId', n: "agent_id", r: false, t: "\`$STRING\`" }
  }
  op: {
    load: { name: "load", points: [ {
      g: { params: [ ${param('agent_id')} ] }
      m: "GET", o: "/agents/{agent_id}/access", s: [{ lit: "agents" }, { var: "agent_id" }, { lit: "access" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
      q: { exist: ["agent_id"] } } ] }
    update: { name: "update", points: [ {
      bf: ["admit"]
      g: { params: [ ${param('agent_id')}, ${param('id')} ] }
      m: "PUT", o: "/agents/{agent_id}/access/{id}"
      s: [{ lit: "agents" }, { var: "agent_id" }, { lit: "access" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
      q: { exist: ["agent_id", "id"] } } ] }
  }
}

main: kit: flow: BasicAccessFlow: {
  entity: "access", kind: "basic", name: "BasicAccessFlow"
  step: [ { o: "load", i: { ref: "access_ref01" } } ]
}
`)
}


// Entities whose routes name their own id after themselves, `/nova/{nova_id}`
// and `/planet/{planet_id}/meteor/{meteor_id}`, with flows binding it so. `nebula`
// has no list to show a remove left its record behind, `nova` is updated too, and
// `comet` is updated and never created. `pulsar`, `asteroid` and `quasar` are
// those shapes as apidef writes them, the placeholder renamed `id`.
function ownIdRoutes(names?: string[]): string {
  return entityOnly(ownIdEntities(names))
}


// The same entities beside the fixture's own.
function ownIdEntities(names: string[] = ['nova', 'meteor', 'nebula']): string {
  const S = '"`$STRING`"'
  const point = (m: string, segs: string[], own?: string) => {
    const vn = (s: string) => own === s.slice(1, -1) ? 'id' : s.slice(1, -1)
    return `{
        g: { params: [ ${segs.filter((s) => s.startsWith('{')).map((s) =>
      `{ k: "param", n: "${vn(s)}", or: "${s.slice(1, -1)}", r: true, t: ${S} }`).join(', ')} ] }
        m: "${m}", o: "/${segs.join('/')}"
        s: [ ${segs.map((s) => s.startsWith('{') ? `{ var: "${vn(s)}" }` : `{ lit: "${s}" }`).join(', ')} ]
        ${null != own && segs.includes(`{${own}}`) ? `r: { param: { ${own}: "id" } }` : ''}
        t: { req: "\`reqdata\`", res: "\`body\`" } }`
  }
  const entity = (name: string, base: string[], parents: string[], list: boolean, renamed = false,
    update = false, create = true) => {
    const coll = [...base, name]
    const rec = [...coll, `{${name}_id}`]
    const own = renamed ? `${name}_id` : undefined
    const pm = parents.map((p) => `${p}: "${p.replace(/_id$/, '')}01"`).join(', ')
    const m = `{ ${renamed ? 'id' : name + '_id'}: "${name}01"${pm ? ', ' + pm : ''} }`
    const Name = name[0].toUpperCase() + name.slice(1)
    return `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  fields: {
    ${['id', 'name', ...parents].map((f) => `"${f}": { h: '${f}', n: "${f}", r: ${'id' === f}, t: ${S} }`).join('\n    ')}
  }
  op: {
    ${create ? `create: { name: "create", points: [ ${point('POST', coll, own)} ] }` : ''}
    ${list ? `list: { name: "list", points: [ ${point('GET', coll, own)} ] }` : ''}
    ${update ? `update: { name: "update", points: [ ${point('PUT', rec, own)} ] }` : ''}
    load: { name: "load", points: [ ${point('GET', rec, own)} ] }
    ${create ? `remove: { name: "remove", points: [ ${point('DELETE', rec, own)} ] }` : ''}
  }
}

main: kit: flow: Basic${Name}Flow: {
  entity: "${name}", kind: "basic", name: "Basic${Name}Flow"
  step: [
    ${create ? `{ o: "create", m: { ${pm} }, i: { ref: "${name}_ref01" } }` : ''}
    ${list ? `{ o: "list", m: { ${pm} }, v: [ { apply: "ItemExists", def: { ref: "${name}_ref01" } } ] }` : ''}
    ${update ? `{ o: "update", m: ${m}
      i: { ref: "${name}_ref01", srcdatavar: "${name}_ref01_data", suffix: "_up0", textfield: "name" }
      s: [ { apply: "TextFieldMark", def: { mark: "Mark01-${name}_ref01" } } ] }` : ''}
    { o: "load", m: ${m}, i: { ref: "${name}_ref01", suffix: "_dt0", srcdatavar: "${name}_ref01_data" } }
    ${create ? `{ o: "remove", m: ${m}, i: { ref: "${name}_ref01", suffix: "_rm0" } }` : ''}
    ${create && list ? `{ o: "list", m: { ${pm} }, i: { suffix: "_rt0" }, v: [ { apply: "ItemNotExists", def: { ref: "${name}_ref01" } } ] }` : ''}
  ]
}
`
  }
  const all: Record<string, string> = {
    nova: entity('nova', [], [], true, false, true),
    comet: entity('comet', [], [], true, false, true, false),
    meteor: entity('meteor', ['planet', '{planet_id}'], ['planet_id'], true),
    nebula: entity('nebula', [], [], false),
    pulsar: entity('pulsar', [], [], true, true),
    asteroid: entity('asteroid', ['planet', '{planet_id}'], ['planet_id'], true, true),
    quasar: entity('quasar', [], [], false, true),
  }
  return names.map((name) => all[name]).join('')
}


// A create whose routes are each nested under a parent of their own, so the
// parameter every route needs reaches none of them, as loppee's attachment URL.
function parentedCreate(): string {
  const param = (n: string) => `{ k: "param", n: "${n}", or: "${n}", r: true, t: "\`$STRING\`" }`
  const point = (parent: string) => `{
          bf: false
          g: { params: [ ${param('attachment_id')}, ${param(parent + '_id')} ] }
          m: "POST", o: "/${parent}/{${parent}_id}/attachment/{attachment_id}/url"
          s: [{ lit: "${parent}" }, { var: "${parent}_id" }, { lit: "attachment" }, { var: "attachment_id" }, { lit: "url" }]
          t: { req: "\`reqdata\`", res: "\`body\`" }
          q: { exist: ["attachment_id", "${parent}_id"] }
        }`
  return entityOnly(`
main: kit: entity: attachment_url: {
  alias: field: {}
  name: "attachment_url"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "signed_url": { h: 'SignedUrl', n: "signed_url", r: true, t: "\`$STRING\`" }
  }
  op: create: { name: "create", points: [ ${point('conversation')} ${point('message')} ] }
}

main: kit: flow: BasicAttachmentUrlFlow: {
  entity: "attachment_url", kind: "basic", name: "BasicAttachmentUrlFlow"
  step: [ { o: "create", i: { ref: "attachment_url_ref01" } } ]
}
`)
}


// Operations of several routes, each route with parameters of its own: by
// status or by tag (a), by its own id or a cross-reference (b, d), bare or
// under a parent (c), as actions (e), and controls on one path (f).
const ROUTE_SHAPE_SOURCE: Record<string, string> = (() => {
  const S = '"`$STRING`"'
  const seg = (path: string) => '[' + path.split('/').filter(Boolean).map((p) =>
    /^\{.*\}$/.test(p) ? `{ var: "${p.slice(1, -1)}" }` : `{ lit: "${p}" }`).join(', ') + ']'
  const point = (m: string, path: string, opts: { query?: string[], action?: string } = {}) => {
    const names = [...path.matchAll(/\{([^}]+)\}/g)].map((x) => x[1])
    const g = []
    if (names.length) g.push(`params: [ ${names.map((n) =>
      `{ k: "param", n: "${n}", or: "${n}", r: true, t: ${S} }`).join(' ')} ]`)
    if (opts.query) g.push(`query: [ ${opts.query.map((n) =>
      `{ k: "query", n: "${n}", or: "${n}", r: true, t: ${S} }`).join(' ')} ]`)
    const q = [`exist: ${JSON.stringify(names.concat(opts.query || []))}`]
    if (opts.action) q.unshift(`"$action": "${opts.action}"`)
    return `{ g: { ${g.join(' ')} }, m: "${m}", o: "${path}", s: ${seg(path)}
        q: { ${q.join(', ')} }, t: { req: "\`reqdata\`", res: "\`body\`" } }`
  }
  const op = (name: string, points: string[]) =>
    `${name}: { name: "${name}", points: [ ${points.join('\n      ')} ] }`
  const entity = (name: string, fields: [string, boolean][], ops: string[], steps: string[]) => {
    const flow = 'Basic' + name[0].toUpperCase() + name.slice(1) + 'Flow'
    return `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  fields: {
${fields.map(([n, r]) => `    "${n}": { h: '${n}', n: "${n}", r: ${r}, t: ${S} }`).join('\n')}
  }
  op: {
    ${ops.join('\n    ')}
  }
}

main: kit: flow: ${flow}: {
  entity: "${name}", kind: "basic", name: "${flow}"
  step: [ ${steps.join('\n    ')} ]
}
`
  }
  const load = (name: string) =>
    `{ o: "load", i: { ref: "${name}_ref01", srcdatavar: "${name}_ref01_data", suffix: "_dt0" } }`
  return {
    pet: entity('pet', [['id', true], ['status', false], ['tag', false]], [
      op('list', [point('GET', '/pet/findByStatus', { query: ['status'] }),
        point('GET', '/pet/findByTags', { query: ['tag'] })]),
      op('load', [point('GET', '/pet/{id}')]),
    ], [`{ o: "list", m: { status: "available" } }`, load('pet')]),
    board: entity('board', [['id', true], ['name', false]], [
      op('create', [point('POST', '/boards'), point('POST', '/cards/{card_id}/board'),
        point('POST', '/notifications/{notification_id}/board')]),
      op('load', [point('GET', '/boards/{id}'), point('GET', '/cards/{card_id}/board'),
        point('GET', '/notifications/{notification_id}/board')]),
      op('remove', [point('DELETE', '/boards/{id}'), point('DELETE', '/cards/{card_id}/board')]),
    ], [`{ o: "create", i: { ref: "board_ref01" } }`, load('board'), `{ o: "remove", i: { ref: "board_ref01" } }`]),
    issue: entity('issue', [['id', true], ['org', false], ['owner', false], ['repo', false]], [
      op('list', [point('GET', '/issues'), point('GET', '/orgs/{org}/issues'),
        point('GET', '/repos/{owner}/{repo}/issues')]),
      op('load', [point('GET', '/repos/{owner}/{repo}/issues/{id}')]),
    ], [`{ o: "list" }`]),
    toy: entity('toy', [['id', true], ['kind', false], ['tag', false]], [
      op('list', [point('GET', '/toy/findByKind', { query: ['kind'], action: 'bykind' }),
        point('GET', '/toy/findByTags', { query: ['tag'], action: 'bytag' })]),
      op('load', [point('GET', '/toy/{id}')]),
    ], [load('toy')]),
    card: entity('card', [['colour', false], ['id', true], ['size', false]], [
      op('list', [point('GET', '/cards', { query: ['colour'] }), point('GET', '/cards', { query: ['size'] })]),
      op('load', [point('GET', '/cards/{id}'), point('GET', '/decks/{deck_id}/cards/{id}')]),
    ], [`{ o: "list", m: { colour: "red" } }`, load('card')]),
  }
})()


function routeShapes(names: string[] = Object.keys(ROUTE_SHAPE_SOURCE)): string {
  return entityOnly(names.map((name) => ROUTE_SHAPE_SOURCE[name]).join(''))
}


// GitLab's approval: each create route requires a body field the other omits.
function splitCreate(): string {
  const param = (n: string) => `{ k: "param", n: "${n}", or: "${n}", r: true, t: "\`$STRING\`" }`
  const point = (parent: string, bf: string[]) => `{
          bf: ${JSON.stringify(bf)}
          g: { params: [ ${param('project_id')}, ${param(parent + '_id')} ] }
          m: "POST", o: "/projects/{project_id}/${parent}/{${parent}_id}/approval"
          s: [{ lit: "projects" }, { var: "project_id" }, { lit: "${parent}" }, { var: "${parent}_id" }, { lit: "approval" }]
          t: { req: "\`reqdata\`", res: "\`body\`" }
          q: { exist: ["project_id", "${parent}_id"] }
        }`
  const req = 'op: { create: { req: true } }'
  return entityOnly(`
main: kit: entity: approval: {
  alias: field: {}
  name: "approval"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" }
    "approvals_required": { h: 'ApprovalsRequired', n: "approvals_required", r: false, t: "\`$INTEGER\`", ${req} }
    "comment": { h: 'Comment', n: "comment", r: false, t: "\`$STRING\`" }
    "sha": { h: 'Sha', n: "sha", r: false, t: "\`$STRING\`", ${req} }
    "status": { h: 'Status', n: "status", r: false, t: "\`$STRING\`", ${req} }
  }
  op: create: { name: "create", points: [
    ${point('deployment', ['comment', 'sha', 'status'])}
    ${point('merge_request', ['approvals_required', 'sha'])} ] }
}

main: kit: flow: BasicApprovalFlow: {
  entity: "approval", kind: "basic", name: "BasicApprovalFlow"
  step: [ { o: "create", i: { ref: "approval_ref01" } } ]
}
`)
}


// Bluefin PayConex's payment iframe: every operation is nested under
// an account, whose `{accountId}` is renamed `account_id`. The flow passes it
// in the data, so the generated tests reach the other route themselves.
// `unnested` adds a create route after it, as petstore's `POST /pet`.
function nestedEntity(query = false, unnested = false): string {
  const param = (n: string, or: string) => `{ k: "param", n: "${n}", or: "${or}", r: true, t: "\`$STRING\`" }`
  const body = `{ currency: "\`reqdata.currency\`", label: "\`reqdata.label\`" }`
  const pageSize = `, query: [ { k: "query", n: "page_size", or: "pageSize", r: false, t: "\`$INTEGER\`" } ]`
  const point = (m: string, own: boolean, bf: boolean) => `{${bf ? `
      bf: ["currency", "label"]` : ''}
      g: { params: [ ${param('account_id', 'accountId')}${own ? ', ' + param('id', 'iframeId') : ''} ]${query && !own ? pageSize : ''} }
      m: "${m}", o: "/accounts/{accountId}/payment-iframe${own ? '/{iframeId}' : ''}"
      r: { param: { accountId: "account_id"${own ? ', iframeId: "id"' : ''} } }
      s: [{ lit: "accounts" }, { var: "account_id" }, { lit: "payment-iframe" }${own ? ', { var: "id" }' : ''}]
      t: { req: ${bf ? body : '"`reqdata`"'}, res: "\`body\`" }
      q: { exist: ["account_id"${own ? ', "id"' : ''}] } }`
  return entityOnly(`
main: kit: entity: iframe: {
  alias: field: {}
  name: "iframe"
  id: { field: "id", name: "id" }
  fields: {
    "account_id": { h: 'AccountId', n: "account_id", r: false, t: "\`$STRING\`" }
    "currency": { h: 'Currency', n: "currency", r: false, t: "\`$STRING\`" }
    "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" }
    "label": { h: 'Label', n: "label", r: false, t: "\`$STRING\`" }
  }
  op: {
    create: { name: "create", points: [ ${point('POST', false, true)}${unnested ? ` {
      bf: ["currency", "label"], g: {}, m: "POST", o: "/payment-iframe", s: [{ lit: "payment-iframe" }]
      t: { req: ${body}, res: "\`body\`" } }` : ''} ] }
    list: { name: "list", points: [ ${point('GET', false, false)} ] }
    load: { name: "load", points: [ ${point('GET', true, false)} ] }
    update: { name: "update", points: [ ${point('PUT', true, true)} ] }
    patch: { name: "patch", points: [ ${point('PATCH', true, true)} ] }
    remove: { name: "remove", points: [ ${point('DELETE', true, false)} ] }
  }
}

main: kit: flow: BasicIframeFlow: {
  entity: "iframe", kind: "basic", name: "BasicIframeFlow"
  step: [
    { o: "create", i: { ref: "iframe_ref01" } }
    { o: "list", i: { ref: "iframe_ref01" } }
    { o: "load", i: { ref: "iframe_ref01", srcdatavar: "iframe_ref01_data", suffix: "_dt0" } }
  ]
}
`)
}


// openSenseMap's box: CRUD on a record keyed by `_id`, its `{boxId}` renamed `id`.
function underscoreKeyed(): string {
  const byId = (m: string) => `{${'PUT' === m ? '\n      bf: ["exposure", "name"]' : ''}
      g: { params: [ { k: "param", n: "id", or: "boxId", r: true, t: "\`$STRING\`" } ] }
      m: "${m}", o: "/boxes/{boxId}", q: { exist: ["id"] }, r: { param: { boxId: "id" } }
      s: [{ lit: "boxes" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } }`
  return entityOnly(`
main: kit: entity: box: {
  alias: field: {}
  name: "box"
  id: { field: "_id", name: "id" }
  fields: {
    "_id": { h: 'Id', n: "_id", r: false, t: "\`$STRING\`" }
    "exposure": { h: 'Exposure', n: "exposure", r: false, t: "\`$STRING\`"
      op: { create: { req: true, type: "\`$STRING\`" }, update: { req: true, type: "\`$STRING\`" } } }
    "name": { h: 'Name', n: "name", r: false, t: "\`$STRING\`"
      op: { create: { req: true, type: "\`$STRING\`" }, update: { req: true, type: "\`$STRING\`" } } }
  }
  op: {
    create: { name: "create", points: [ { bf: ["exposure", "name"], g: {}, m: "POST", o: "/boxes", s: [{ lit: "boxes" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    list: { name: "list", points: [ { g: {}, m: "GET", o: "/boxes", s: [{ lit: "boxes" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    load: { name: "load", points: [ ${byId('GET')} ] }
    update: { name: "update", points: [ ${byId('PUT')} ] }
    remove: { name: "remove", points: [ ${byId('DELETE')} ] }
  }
}

main: kit: flow: BasicBoxFlow: {
  entity: "box", kind: "basic", name: "BasicBoxFlow"
  step: [
    { o: "create", i: { ref: "box_ref01" } }
    { o: "load", i: { ref: "box_ref01", srcdatavar: "box_ref01_data", suffix: "_dt0" } }
  ]
}
`)
}


// An entity, alone in the model, that loads by id and lists only through its actions.
function actionList(): string {
  const action = (name: string) => `{
          g: {}, m: "GET", o: "/enumeration/${name}", s: [{ lit: "enumeration" }, { lit: "${name}" }]
          q: { "$action": "${name}", exist: [] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }`
  return entityOnly(`
main: kit: entity: enumeration: {
  alias: field: {}
  name: "enumeration"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: { name: "list", points: [ ${action('basic')} ${action('country')} ] }
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/enumeration/basic/{id}", s: [{ lit: "enumeration" }, { lit: "basic" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
  }
}

main: kit: flow: BasicEnumerationFlow: {
  entity: "enumeration", kind: "basic", name: "BasicEnumerationFlow"
  step: [ { o: "load", i: { ref: "enumeration_ref01", srcdatavar: "enumeration_ref01_data", suffix: "_dt0" } } ]
}
`)
}


// An entity whose load requires the query parameter `key` and whose create and
// update require the field `key`, beside the id, each of the given type.
function namedFieldEntity(key: string | string[], name: string = 'crate', type: string = '"`$STRING`"'): string {
  const flow = 'Basic' + name[0].toUpperCase() + name.slice(1) + 'Flow'
  const id = '{ k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" }'
  const keys = [key].flat().map((k) => JSON.stringify(k))
  return entityOnly(`
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
${keys.map((k) => `    ${k}: { h: 'Key', n: ${k}, r: true, t: ${type} }\n`).join('')}  }
  op: {
    load: { name: "load", points: [ {
      g: { params: [ ${id} ], query: [ ${keys.map((k) => `{ k: "query", n: ${k}, or: ${k}, r: true, t: ${type} }`)
        .join(', ')} ] }
      m: "GET", o: "/${name}/{id}", s: [{ lit: "${name}" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    create: { name: "create", points: [ {
      g: {}, m: "POST", o: "/${name}", s: [{ lit: "${name}" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    update: { name: "update", points: [ {
      g: { params: [ ${id} ] }, m: "PUT", o: "/${name}/{id}", s: [{ lit: "${name}" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: flow: ${flow}: {
  entity: "${name}", kind: "basic", name: "${flow}"
  step: [
    { o: "create", i: { ref: "${name}_ref01" } }
    { o: "update", i: { ref: "${name}_ref01", srcdatavar: "${name}_ref01_data", suffix: "_up0" } }
    { o: "load", i: { ref: "${name}_ref01", srcdatavar: "${name}_ref01_data", suffix: "_dt0" } }
  ]
}
`)
}


// A list requiring string id, q and tag, whose create requires q as an integer.
// With `load`, a load by id too, which every test-mode block seeds.
function retypedList(name: string = 'crate', load: boolean = false): string {
  const flow = 'Basic' + name.split('_').map((w: string) => w[0].toUpperCase() + w.slice(1)).join('') + 'Flow'
  return entityOnly(`
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "q": { h: 'Q', n: "q", r: true, t: "\`$INTEGER\`" }
  }
  op: {
    list: { name: "list", points: [ {
      g: { query: [
        { k: "query", n: "id", or: "id", r: true, t: "\`$STRING\`" }
        { k: "query", n: "q", or: "q", r: true, t: "\`$STRING\`" }
        { k: "query", n: "tag", or: "tag", r: true, t: "\`$STRING\`" }
      ] }
      m: "GET", o: "/${name}", s: [{ lit: "${name}" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    create: { name: "create", points: [ {
      g: {}, m: "POST", o: "/${name}", s: [{ lit: "${name}" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
${load ? `    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/${name}/{id}", s: [{ lit: "${name}" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
` : ''}  }
}

main: kit: flow: ${flow}: {
  entity: "${name}", kind: "basic", name: "${flow}"
  step: [ { o: "list", m: {} } ]
}
`)
}


// A snake_case retypedList with a load, so every block that seeds the mock seeds it.
function seedableList(): string {
  return retypedList('crate_box', true)
}


// An entity with one op alone, reached by its own id, of the given type, under a parent whose id
// is text.
function soleOp(op: string, type: string = 'INTEGER'): string {
  const method: Record<string, string> =
    { list: 'GET', load: 'GET', create: 'POST', update: 'PUT', patch: 'PATCH', remove: 'DELETE' }
  const own = 'list' !== op && 'create' !== op
  const param = (n: string, t: string) => `{ k: "param", n: "${n}", or: "${n}", r: true, t: "\`$${t}\`" }`
  return entityOnly(`
main: kit: entity: leaf: {
  alias: field: {}
  name: "leaf"
  id: { field: "id", name: "id" }
  relations: ancestors: [[{ kind: "param", entity: path($.main.kit.entity.planet) }]]
  fields: {
    "colour": { h: 'Colour', n: "colour", r: true, t: "\`$STRING\`" }
    "id": { h: 'Id', n: "id", r: true, t: "\`$${type}\`" }
    "planet_id": { h: 'PlanetId', n: "planet_id", r: true, t: "\`$STRING\`" }
  }
  op: ${op}: { name: "${op}", points: [ {
    g: { params: [ ${param('planet_id', 'STRING')}${own ? ', ' + param('id', type) : ''} ] }
    m: "${method[op]}", o: "/planet/{planet_id}/leaf${own ? '/{id}' : ''}"
    s: [{ lit: "planet" }, { var: "planet_id" }, { lit: "leaf" }${own ? ', { var: "id" }' : ''}]
    t: { req: "\`reqdata\`", res: "\`body\`" }
  } ] }
}

main: kit: flow: BasicLeafFlow: {
  entity: "leaf", kind: "basic", name: "BasicLeafFlow"
  step: [ { o: "${op}", i: { ref: "leaf_ref01", srcdatavar: "leaf_ref01_data", suffix: "_dt0" } } ]
}
`)
}


function gqlPoint(field: string, opname: string, args: [string, string, boolean][],
  page: boolean, exist?: string): string {
  const doc = 'query Issue' + opname[0].toUpperCase() + opname.slice(1) +
    (0 < args.length ? '(' + args.map(([n, g]) => '$' + n + ': ' + g).join(', ') + ')' : '') +
    ' { ' + field + (0 < args.length ? '(' + args.map(([n]) => n + ': $' + n).join(', ') + ')' : '') +
    (page ? ' { nodes { id title } pageInfo { endCursor hasNextPage } }' : ' { id title }') + ' }'
  return `
      {
        g: { params: [${args.map(([n, g, r]) => `
          { k: "param", n: "${n}", or: "${n}", r: ${r}, t: "\`${'Int' === g ? '$INTEGER' : '$STRING'}\`" }`).join('')}
        ] }
        gq: {
          doc: ${JSON.stringify(doc)}
          field: "${field}"
          optype: "query"
          vars: [${args.map(([n, g]) => `
            { from: "${n}", gqltype: "${g}", name: "${n}" }`).join('')}
          ]${page ? `
          page: { cursor: "pageInfo.endCursor", more: "pageInfo.hasNextPage", nodes: "nodes", style: "relay" }` : ''}
        }
        k: "graphql", m: "POST", o: "${field}"${null == exist ? '' : `
        q: { exist: ["${exist}"] }`}
        t: { req: "\`reqdata\`", res: "\`body.data.${field}${page ? '.nodes' : ''}\`" }
      }`
}


// A GraphQL API whose own collection and record fields sort after a search,
// a cross-entity lookup and a narrower collection, as Linear's do.
const GRAPHQL_ENTITY = `
main: kit: entity: issue: {
  alias: field: {}
  name: "issue"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: { name: "list", points: [${gqlPoint('issueSearch', 'list', [['query', 'String', false]], true)}${gqlPoint('issues', 'list', [['after', 'String', false], ['first', 'Int', false]], true)}
    ] }
    load: { name: "load", points: [${gqlPoint('attachmentIssue', 'load', [['id', 'String!', true]], false, 'id')}${gqlPoint('issue', 'load', [['id', 'String!', true]], false, 'id')}
    ] }
  }
}

main: kit: entity: team: {
  alias: field: {}
  name: "team"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: list: { name: "list", points: [${gqlPoint('administrableTeams', 'list', [], true)}${gqlPoint('teams', 'list', [], true)}
  ] }
}

main: kit: flow: BasicIssueFlow: {
  entity: "issue", kind: "basic", name: "BasicIssueFlow"
  step: [ { o: "list", m: {} } ]
}

main: kit: flow: BasicTeamFlow: {
  entity: "team", kind: "basic", name: "BasicTeamFlow"
  step: [ { o: "list", m: {} } ]
}
`


function graphqlOnly(): string {
  return entityOnly(GRAPHQL_ENTITY)
}


// A record of a GraphQL API with each operation, as apidef builds one: a list
// whose arguments may all be left out, and an input object beside an update's id.
const GRAPHQL_RECORD = (() => {
  const op = (name: string, field: string, args: [string, string][], input: string, picked: string, more = '') => {
    const vars = [...args.map(([n, type]) => [n, n, type]), ...('' === input ? [] : [['input', '', input]])]
    const optype = ['list', 'load'].includes(name) ? 'query' : 'mutation'
    const doc = `${optype} Tier(${vars.map(([n, , type]) => `$${n}: ${type}`).join(', ')}) ` +
      `{ ${field}(${vars.map(([n]) => `${n}: $${n}`).join(', ')}) ` + picked.split('*').join('{ ...TierFields }') + ' }' +
      (picked.includes('*') ? ' fragment TierFields on Tier { archivedAt displayName id position }' : '')
    const held = /\{ (\w+) \*/.exec(picked)
    return `
    ${name}: { name: "${name}", points: [ {
      cr: "unspecified"${more}
      g: { params: [${args.map(([n, type]) => `{ k: "param", n: "${n}", or: "${n}", r: ${type.endsWith('!')}, ` +
      `t: "\`${'Int' === type ? '$INTEGER' : '$STRING'}\`" }`).join(', ')}] }
      gq: {
        doc: ${JSON.stringify(doc)}, field: "${field}", optype: "${optype}"
        vars: [${vars.map(([n, from, type]) => `{ name: "${n}", from: "${from}", gqltype: "${type}" }`).join(', ')}]${
      'list' === name ? `
        page: { cursor: "pageInfo.endCursor", more: "pageInfo.hasNextPage", nodes: "nodes", style: "relay" }` : ''}
      }
      k: "graphql", m: "POST", o: "${field}"${args.some(([n]) => 'id' === n) ? ', q: { exist: ["id"] }' : ''}
      t: { req: "\`reqdata\`", res: "\`body.data.${field}${null == held ? '' : '.' + held[1]}\`" }
    } ] }`
  }
  const field = (n: string, type: string, r: boolean, ...ops: string[]) =>
    `"${n}": { h: "${n}", n: "${n}", r: ${r}, t: "\`${type}\`"${0 === ops.length ? '' : ', op: { ' +
      ops.map((name) => `${name}: { req: false, type: "\`${type}\`" }`).join(', ') + ' }'} }`
  const ref = 'ref: "tier_ref01"'
  const held = ref + ', srcdatavar: "tier_ref01_data"'
  const mark = '[ { apply: "TextFieldMark", def: { mark: "Mark01-tier_ref01" } } ]'
  return `
main: kit: entity: tier: {
  alias: field: {}
  name: "tier"
  id: { field: "id", name: "id" }
  fields: {
    ${field('archivedAt', '$ANY', false)}
    ${field('displayName', '$STRING', true, 'create', 'update')}
    ${field('id', '$STRING', true, 'create')}
    ${field('position', '$NUMBER', true, 'create', 'update')}
  }
  op: {${op('create', 'tierCreate', [], 'TierCreateInput!', '{ tier * success }',
    ', bf: ["displayName", "id", "position"], br: ["displayName"]')}${
    op('list', 'tiers', [['after', 'String'], ['first', 'Int']], '', '{ nodes * pageInfo { endCursor hasNextPage } }')}${
    op('load', 'tier', [['id', 'String!']], '', '*')}${
    op('remove', 'tierDelete', [['id', 'String!']], '', '{ entityId success }')}${
    op('update', 'tierUpdate', [['id', 'String!']], 'TierUpdateInput!', '{ tier * success }',
      ', bf: ["displayName", "position"], br: false')}
  }
}

main: kit: flow: BasicTierFlow: {
  entity: "tier", kind: "basic", name: "BasicTierFlow"
  step: [
    { o: "create", i: { ${ref} } }
    { o: "list", v: [ { apply: "ItemExists", def: { ${ref} } } ] }
    { o: "update", i: { ${held}, suffix: "_up0", textfield: "displayName" }, s: ${mark} }
    { o: "load", i: { ${held}, suffix: "_dt0" }, m: { id: "tier01" }, v: ${mark} }
    { o: "remove", i: { ${ref}, suffix: "_rm0" }, m: { id: "tier01" } }
    { o: "list", i: { suffix: "_rt0" }, v: [ { apply: "ItemNotExists", def: { ${ref} } } ] }
  ]
}
`
})()


// A record that keeps its key under `_id`, where the paths have another name for it.
const KEYED_RECORD = (() => {
  const op = (name: string, m: string, item: boolean, body: boolean) => `
    ${name}: { name: "${name}", points: [ {
      cr: "unspecified"${body ? ', bf: ["_id", "label", "size"], br: ["label"]' : ''}
      g: { params: [${item ? '{ k: "param", n: "id", or: "boxId", r: true, t: "\`$STRING\`" }' : ''}] }
      m: "${m}", o: "/box${item ? '/{boxId}", q: { exist: ["id"] }, r: { param: { boxId: "id" } }' : '"'}
      s: [ { lit: "box" }${item ? ', { var: "id" }' : ''} ]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }`
  const ref = 'ref: "box_ref01"'
  const held = ref + ', srcdatavar: "box_ref01_data"'
  const mark = '[ { apply: "TextFieldMark", def: { mark: "Mark01-box_ref01" } } ]'
  return `
main: kit: entity: box: {
  alias: field: {}
  name: "box"
  id: { field: "_id", name: "id" }
  fields: {
    "_id": { h: "Id", n: "_id", r: false, t: "\`$STRING\`" }
    "label": { h: "Label", n: "label", r: true, t: "\`$STRING\`" }
    "size": { h: "Size", n: "size", r: false, t: "\`$INTEGER\`" }
  }
  op: {${op('create', 'POST', false, true)}${op('list', 'GET', false, false)}${op('load', 'GET', true, false)}${
    op('remove', 'DELETE', true, false)}${op('update', 'PUT', true, true)}
  }
}

main: kit: flow: BasicBoxFlow: {
  entity: "box", kind: "basic", name: "BasicBoxFlow"
  step: [
    { o: "create", i: { ${ref} } }
    { o: "list", v: [ { apply: "ItemExists", def: { ${ref} } } ] }
    { o: "update", i: { ${held}, suffix: "_up0", textfield: "label" }, s: ${mark} }
    { o: "load", i: { ${held}, suffix: "_dt0" }, m: { id: "box01" }, v: ${mark} }
    { o: "remove", i: { ${ref}, suffix: "_rm0" }, m: { id: "box01" } }
    { o: "list", i: { suffix: "_rt0" }, v: [ { apply: "ItemNotExists", def: { ${ref} } } ] }
  ]
}
`
})()


// Shapes that real definitions declare, one to an entity: an action alone, a record read as a page, a create that
// only an action reaches, a text body beside a read, creates chosen by a call's fields, one with a file in a form,
// a file read at a route of no record or of more than its id, writes that answer text, a raw body with such an answer
// or a record's, a file of a type that its read does not declare, a path parameter named as a secret beside fields that
// differ in case alone, routes told apart by a query in the path, a load at the root, and an upload with an argument.
const DECLARED_SHAPES = (() => {
  type More = { action?: string, asks?: string[], header?: string, query?: string, sides?: string }
  const arg = (kind: string, name: string) =>
    `{ k: "${kind}", n: "${name}", or: "${name}", r: true, t: "\`$STRING\`" }`
  const point = (at: string, more: More = {}) => {
    const [method, path] = at.split(' ')
    const params = [...path.matchAll(/\{(\w+)\}/g)].map((m) => m[1])
    const header = null == more.header ? [] : [more.header]
    const query = null == more.query ? [] : [more.query]
    return `{
      g: { params: [ ${params.map((n) => arg('param', n)).join(' ')} ]
        header: [ ${header.map((n) => arg('header', n)).join(' ')} ]
        query: [ ${query.map((n) => arg('query', n)).join(' ')} ] }
      m: "${method}", o: "${path}"
      s: [ ${path.split('/').filter((part) => '' !== part).map((part) => /^\{\w+\}$/.test(part) ?
      `{ var: "${part.slice(1, -1)}" }` : `{ lit: "${part}" }`).join(' ')} ]
      q: { ${null == more.action ? '' : `"$action": "${more.action}", `}exist: ${
      JSON.stringify([...params, ...header, ...query, ...(more.asks ?? [])].sort())} }
      t: { req: "\`reqdata\`", res: "\`body\`" }
      ${more.sides ?? 'rs: { kind: "json", media: "application/json" }'}
    }`
  }
  const cap = (name: string) => name.split('_').map((w) => w[0].toUpperCase() + w.slice(1)).join('')
  const entity = (
    name: string, fields: Record<string, string>, op: Record<string, string[]>, file = '', basic = '',
  ) => `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  fields: {
${Object.entries({ id: 'STRING', title: 'STRING', ...fields }).map(([n, type]) =>
    `    "${n}": { h: "${cap(n)}", n: "${n}", r: ${'id' === n}, t: "\`$${type}\`" }`).join('\n')}
  }
  op: {
${Object.entries(op).map(([opname, points]) =>
    `    ${opname}: { name: "${opname}", points: [ ${points.join(' ')} ] }`).join('\n')}
  }
}

main: kit: flow: Basic${cap(name)}Flow: { entity: "${name}", kind: "basic", name: "Basic${cap(name)}Flow", step: [${basic}] }
${'' === file ? '' : `
main: kit: flow: File${cap(name)}Flow: { entity: "${name}", kind: "file", name: "File${cap(name)}Flow", step: [${file}] }
`}`

  const text = 'rb: { kind: "raw", media: "text/plain", binary: true }'
  const bytes = (media: string, ...others: string[]) => `rs: { kind: "raw", media: "${media}", binary: true${
    0 === others.length ? '' : ', alternatives: [ ' +
      others.map((other) => `{ kind: "raw", media: "${other}", binary: true }`).join(' ') + ' ]'} }`
  const said = { sides: 'rs: { kind: "raw", media: "text/plain" }' }
  const key = { header: 'apikey' }
  const scan = '{ name: "scan", binary: true, media: "image/png" }'
  const encoded = (kind: string, media: string) => (...fields: string[]) =>
    `rb: { kind: "${kind}", media: "${media}", fields: [ { name: "title" } ${fields.join(' ')} ] }`
  const form = encoded('multipart', 'multipart/form-data')
  const post = encoded('form', 'application/x-www-form-urlencoded')
  return entity('abode_history', {}, {
    load: [point('GET /abode/{id}/history', { action: 'history' })],
  }) + entity('about_page', {}, {
    create: [
      point('POST /about_page/import', { action: 'import', sides: form('{ name: "page", binary: true }') }),
      point('POST /about_page'),
    ],
    load: [point('GET /about_page/{id}', { sides: 'rs: { kind: "raw", media: "text/html" }' })],
  }, `
  { o: "create", i: { ref: "about_page_ref01" } }
  { o: "load", i: { ref: "about_page_ref01", suffix: "_tf0" }, m: { id: "about_page01" }
    f: [ { via: "body", action: "", dir: "get", content: "text" } ] }
`) + entity('absence', {}, {
    create: [point('POST /absence/{id}/approve', { action: 'approve' })],
    list: [point('GET /absence')],
    load: [point('GET /absence/{id}')],
    patch: [point('PATCH /absence/{id}')],
    remove: [point('DELETE /absence/{id}')],
  }) + entity('access_note', {}, {
    create: [point('POST /access_note')],
    list: [point('GET /access_note')],
    load: [point('GET /access_note/{id}', { sides: text })],
    remove: [point('DELETE /access_note/{id}', { sides: text })],
  }) + entity('batch', { rows: 'ARRAY', template_id: 'STRING' }, {
    create: [point('POST /template/{template_id}/batch', { asks: ['rows'] }), point('POST /batch')],
  }) + entity('bridge', {}, {
    create: [point('POST /bridge')],
    load: [point('GET /bridge/download', { sides: bytes('application/zip') })],
  }, `
  { o: "create", i: { ref: "bridge_ref01" } }
  { o: "create", i: { ref: "bridge_ref01", suffix: "_tf0" } }
  { o: "load", i: { ref: "bridge_ref01", suffix: "_tf1" }
    f: [ { via: "slot", action: "", dir: "get", content: "bytes" } ] }
`) + entity('cipher', {}, {
    create: [point('POST /cipher', said)],
    load: [point('GET /cipher/key', said)],
    update: [point('PUT /cipher/{id}', said)],
    remove: [point('DELETE /cipher/{id}', said)],
  }) + entity('clip', {}, {
    create: [point('POST /clip', { sides: form('{ name: "audio", binary: true }') })],
    load: [
      point('GET /clip/{id}/audio', { action: 'audio', sides: bytes('audio/mpeg') }),
      point('GET /clip/{id}/cover', { action: 'cover', sides: bytes('image/jpeg', 'image/png') }),
      point('GET /clip/{id}'),
    ],
    update: [point('PUT /clip/{id}/cover', { action: 'cover',
      sides: 'rb: { kind: "raw", media: "application/octet-stream", binary: true }' })],
  }, `
  { o: "create", i: { ref: "clip_ref01" }
    f: [ { via: "field", action: "", field: "audio", dir: "put", content: "bytes", size: 512, seed: 1 } ] }
  { o: "load", i: { ref: "clip_ref01", suffix: "_tf0" }, m: { id: "clip01" }
    f: [ { via: "slot", action: "audio", dir: "get", content: "bytes", size: 512, seed: 1 } ] }
  { o: "update", i: { ref: "clip_ref01", suffix: "_tf1" }, m: { id: "clip01" }
    f: [ { via: "slot", action: "cover", dir: "put", content: "bytes", size: 512, seed: 2 } ] }
  { o: "load", i: { ref: "clip_ref01", suffix: "_tf2" }, m: { id: "clip01" }
    f: [ { via: "slot", action: "cover", dir: "get", content: "bytes", size: 512, seed: 2 } ] }
`) + entity('deed', {}, {
    create: [
      point('POST /deed', said),
      point('POST /deed/scan', { action: 'scan', sides: form(scan) + '\n' + said.sides }),
    ],
    load: [point('GET /deed/{id}')],
  }) + entity('flag', { project_key: 'STRING', Label: 'STRING', label: 'STRING' }, {
    create: [point('POST /project/{project_key}/flag')],
    load: [point('GET /project/{project_key}/flag/{id}')],
  }) + entity('gauge', {}, {
    list: ['city={city}&country={country}', 'lat={lat}&lon={lon}', 'postal_code={postal_code}'].map((query) =>
      point('GET /gauge?' + query, { query: 'key' })),
    load: [point('GET /gauge/{id}.json')],
  }, '', `
  { o: "list", m: { postal_code: "postal_code01" }, v: [ { apply: "ItemExists", def: { ref: "gauge_ref01" } } ] }
  { o: "load", i: { ref: "gauge_ref01", srcdatavar: "gauge_ref01_data", suffix: "_dt0" }, m: { id: "gauge01" }
    v: [ { apply: "TextFieldMark", def: { mark: "Mark01-gauge_ref01" } } ] }
`) + entity('health', {}, {
    load: [point('GET /')],
  }) + entity('letter', { sender_id: 'STRING' }, {
    create: [
      point('POST /sender/{sender_id}/letter', { sides: post() }),
      point('POST /letter', { sides: post('{ name: "photo", binary: true }') }),
    ],
  }) + entity('member', { project_id: 'STRING', user_id: 'STRING' }, {
    create: [point('POST /project/{project_id}/member', { asks: ['user_id'] }), point('POST /user/{user_id}/member')],
  }) + entity('poster', {}, {
    load: [
      point('GET /poster/{id}/render/{format}', { sides: bytes('image/png') }),
      point('GET /poster/{id}'),
    ],
  }, `
  { o: "load", i: { ref: "poster_ref01", suffix: "_tf0" }, m: { id: "poster01" }
    f: [ { via: "slot", action: "", dir: "get", content: "bytes" } ] }
`) + entity('receipt', { folder: 'STRING' }, {
    create: [
      point('POST /receipt', {
        ...key, query: 'part', sides: form(scan, '{ name: "Page/Plan file", binary: true }'),
      }),
      point('POST /receipt/check', { ...key, query: 'folder', action: 'check', sides: form(scan) }),
    ],
    load: [
      point('GET /receipt/{id}/scan', { ...key, action: 'scan', sides: bytes('image/png') }),
      point('GET /receipt/{id}', key),
    ],
    update: [point('PUT /receipt', { ...key, query: 'part', sides: form(scan) })],
    remove: [point('DELETE /receipt/{id}', key)],
  }, `
  { o: "create", i: { ref: "receipt_ref01" }
    f: [ { via: "field", action: "", field: "scan", dir: "put", content: "bytes", size: 512, seed: 1 } ] }
  { o: "load", i: { ref: "receipt_ref01", suffix: "_tf0" }, m: { id: "receipt01" }
    f: [ { via: "slot", action: "scan", dir: "get", content: "bytes", size: 512, seed: 1 } ] }
  { o: "update", i: { ref: "receipt_ref01", suffix: "_tf1" }
    f: [ { via: "field", action: "", field: "scan", dir: "put", content: "bytes", size: 512, seed: 2 } ] }
  { o: "create", i: { ref: "receipt_ref01", suffix: "_tf2" }
    f: [ { via: "field", action: "check", field: "scan", dir: "put", content: "bytes", size: 512, seed: 3 } ] }
  { o: "remove", i: { ref: "receipt_ref01", suffix: "_rm0" }, m: { id: "receipt01" } }
`) + entity('seal', { weight: 'INTEGER' }, {
    create: [point('POST /vault/{vault_id}/seal', { sides: text + '\n' + said.sides })],
  }) + entity('ticket', { expires: 'INTEGER' }, {
    create: [point('POST /ticket', { query: 'callback', sides: `
      rb: { kind: "raw", media: "application/jwt", binary: true }
      rs: { kind: "json", media: "application/json" }` })],
  }) + entity('track', { album_id: 'STRING' }, {
    create: [point('POST /album/{album_id}/track')],
    load: [point('GET /album/{album_id}/track/{code}.json')],
    remove: [point('DELETE /album/{album_id}/track/{code}.json')],
  }, '', `
  { o: "create", i: { ref: "track_ref01" }, m: { album_id: "album01" } }
  { o: "load", i: { ref: "track_ref01", srcdatavar: "track_ref01_data", suffix: "_dt0" }
    m: { album_id: "album01", code: "track01" } }
  { o: "remove", i: { ref: "track_ref01", suffix: "_rm0" }, m: { album_id: "album01", code: "track01" } }
`) + entity('tune', {}, {
    load: [
      point('GET /tune/{id}/take/{name}.{format}', { action: 'take', sides: bytes('audio/wav') }),
      point('GET /tune/{id}.mp3', { sides: bytes('audio/mpeg') }),
    ],
  }, `
  { o: "load", i: { ref: "tune_ref01", suffix: "_tf0" }, m: { id: "tune01" }
    f: [ { via: "slot", action: "", dir: "get", content: "bytes" } ] }
  { o: "load", i: { ref: "tune_ref01", suffix: "_tf1" }, m: { id: "tune01", name: "name01", format: "format01" }
    f: [ { via: "slot", action: "take", dir: "get", content: "bytes" } ] }
`)
})()


// The fixture's own entities made inactive, but those kept, beside the given source.
function entityOnly(source: string, ...kept: string[]): string {
  return source + [...API_MODEL.matchAll(/^main: kit: entity: (\w+): \{$/gm)].map((m) => m[1])
    .filter((name: string) => !kept.includes(name))
    .map((name: string) => `main: kit: entity: ${name}: active: false\n`).join('')
}


// Entities a data consumer reaches only by what the API requires: a list and a load beneath
// a parent, a query argument whose name an accessor keeps for itself, one whose name is no
// Python identifier, one name for a table and its record, and a number id found by a text.
const ASKED_MODEL = [
  { name: 'abode', list: '/org/{org_id}/abode', load: '/org/{org_id}/abode/{id}', query: ['limit', 'page[size]'] },
  { name: 'pilot', load: '/pilot/{id}', id: '`$INTEGER`' },
  { name: 'series', list: '/series', load: '/series/{id}' },
].map(({ name, list, load, query, id }: Record<string, any>) => {
  const Name = name[0].toUpperCase() + name.slice(1)
  const op = (opname: string, path: string, asked: string[]) => {
    const params = [...path.matchAll(/\{(\w+)\}/g)].map((m) => m[1])
    return `
  op: ${opname}: { name: "${opname}", points: [ {
    g: {
      params: [${params.map((n) => `{ k: "param", n: "${n}", or: "${n}", r: true, t: "\`$STRING\`", ex: "x01" }`).join(', ')}]
      query: [${asked.map((n) => `{ k: "query", n: "${n}", or: "${n}", r: true, t: "\`$STRING\`" }`).join(', ')}]
    }
    q: { exist: [${[...params, ...asked].map((n) => `"${n}"`).join(', ')}] }
    m: "GET", o: "${path}"
    s: [${path.slice(1).split('/').map((s) => s.startsWith('{') ? `{ var: "${s.slice(1, -1)}" }` : `{ lit: "${s}" }`).join(', ')}]
    t: { req: "\`reqdata\`", res: "\`body\`" }
    rs: { kind: "json", media: "application/json" }
  } ] }`
  }
  return `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  fields: {
    "facts": { h: 'Facts', n: "facts", r: false, t: "\`$OBJECT\`" }
    "id": { h: 'Id', n: "id", r: true, t: "${id ?? '`$STRING`'}" }
    "ready": { h: 'Ready', n: "ready", r: false, t: "\`$BOOLEAN\`" }
  }${null == list ? '' : op('list', list, query ?? [])}${op('load', load, [])}
}

main: kit: flow: Basic${Name}Flow: { entity: "${name}", kind: "basic", name: "Basic${Name}Flow", step: [] }
`
}).join('')


// Calls the runtime refuses when made bare: moon lists and loads under its
// planet, and every list route of signal is an action.
const ROUTING_MODEL = `
main: kit: entity: moon: {
  alias: field: {}
  name: "moon"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "planet_id": { h: 'PlanetId', n: "planet_id", r: false, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: {
      name: "list"
      points: [ {
        g: { params: [ { k: "param", n: "planet_id", or: "planet_id", r: true, t: "\`$STRING\`", ex: "p01" } ] }
        m: "GET", o: "/planet/{planet_id}/moon"
        s: [{ lit: "planet" }, { var: "planet_id" }, { lit: "moon" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    load: {
      name: "load"
      points: [ {
        g: { params: [
          { k: "param", n: "planet_id", or: "planet_id", r: true, t: "\`$STRING\`", ex: "p01" }
          { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "m01" }
        ] }
        m: "GET", o: "/planet/{planet_id}/moon/{id}"
        s: [{ lit: "planet" }, { var: "planet_id" }, { lit: "moon" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: entity: signal: {
  alias: field: {}
  name: "signal"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "level": { h: 'Level', n: "level", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: {
      name: "list"
      points: [
        {
          g: {}, m: "GET", o: "/signal/strong", s: [{ lit: "signal" }, { lit: "strong" }]
          q: { "$action": "strong", exist: [] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
        {
          g: {}, m: "GET", o: "/signal/weak", s: [{ lit: "signal" }, { lit: "weak" }]
          q: { "$action": "weak", exist: [] }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
      ]
    }
    load: {
      name: "load"
      points: [ {
        g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "s01" } ] }
        m: "GET", o: "/signal/{id}", s: [{ lit: "signal" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: flow: BasicMoonFlow: {
  entity: "moon", kind: "basic", name: "BasicMoonFlow"
  step: [
    { o: "list", m: { planet_id: "planet01" } }
    { o: "load", m: { planet_id: "planet01" }, i: { ref: "moon_ref01", srcdatavar: "moon_ref01_data", suffix: "_dt0" } }
  ]
}

main: kit: flow: BasicSignalFlow: {
  entity: "signal", kind: "basic", name: "BasicSignalFlow"
  step: [
    { o: "list" }
    { o: "load", i: { ref: "signal_ref01", srcdatavar: "signal_ref01_data", suffix: "_dt0" } }
  ]
}
`


// The entity test data create-sdkgen writes to .sdk/test/entity/<name>/: existing
// records with every field and path parameter, and a new one; strings are not ASCII.
function entityTestData(entity: any): any {
  const fields: any[] = Object.values(entity.fields || {})
  const fill = (start: number, rec: any) => {
    let num = start * fields.length * 10
    for (const f of fields) {
      rec[f.n] = f.n.endsWith('_id') ? f.n.slice(0, -3).toUpperCase() + '01' :
        ['`$NUMBER`', '`$INTEGER`'].includes(f.t) ? num : 's' + num.toString(16) + '—'
      num++
    }
    return rec
  }

  const params = new Map<string, string>()
  for (const op of Object.values(entity.op || {}) as any[]) {
    for (const point of op.points || []) {
      for (const p of point.g?.params || []) {
        if ('id' !== p.n && !params.has(p.n)) params.set(p.n, p.n.replace(/_id$/, '').toUpperCase() + '01')
      }
    }
  }

  const existing: any = {}
  for (let i = 0; i < 3; i++) {
    const id = (entity.name + String(i).padStart(2, '0')).toUpperCase()
    const rec = fill(i + 1, {})
    for (const [k, v] of params) if (undefined === rec[k]) rec[k] = v
    existing[id] = { ...rec, id }
  }
  const created = fill(4, {})
  delete created.id

  return {
    existing: { [entity.name]: existing },
    new: { [entity.name]: { [entity.name + '_ref01']: created } },
    requests: {},
  }
}


const UNGENERATED_OP = `
main: kit: entity: contacts_field: op: copy: {
  name: "copy"
  points: [ {
    g: { params: [
      { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "cf01" }
    ] }
    m: "POST", o: "/contacts/fields/{id}/copy"
    s: [{ lit: "contacts" }, { lit: "fields" }, { var: "id" }, { lit: "copy" }]
    t: { req: "\`reqdata\`", res: "\`body\`" }
  } ]
}
`


// SMSAPI's pair, whose classes differ only in case, and a PATCH beside a PUT.
const FOLD_ENTITY = `
main: kit: entity: contacts_field: {
  alias: field: {}
  name: "contacts_field"
  id: { field: "id", name: "id" }
  field: {
    id:    { name: "id",    kind: "field", type: "\`$STRING\`", required: true }
    label: { name: "label", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "label": { h: 'Label', n: "label", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: {
      name: "list"
      points: [ {
        g: {}, m: "GET", o: "/contacts/fields", s: [{ lit: "contacts" }, { lit: "fields" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    update: {
      name: "update"
      points: [ {
        g: { params: [
          { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "cf01" }
        ] }
        m: "PUT", o: "/contacts/fields/{id}"
        s: [{ lit: "contacts" }, { lit: "fields" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    patch: {
      name: "patch"
      points: [ {
        g: { params: [
          { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "cf01" }
        ] }
        m: "PATCH", o: "/contacts/fields/{id}"
        s: [{ lit: "contacts" }, { lit: "fields" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: entity: contactsfield: {
  alias: field: {}
  name: "contactsfield"
  id: { field: "id", name: "id" }
  field: {
    id:   { name: "id",   kind: "field", type: "\`$STRING\`", required: true }
    kind: { name: "kind", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "kind": { h: 'Kind', n: "kind", r: false, t: "\`$STRING\`" }
  }
  op: {
    create: {
      name: "create"
      points: [ {
        g: {}, m: "POST", o: "/contacts/fields", s: [{ lit: "contacts" }, { lit: "fields" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    remove: {
      name: "remove"
      points: [ {
        g: { params: [
          { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "cf01" }
        ] }
        m: "DELETE", o: "/contacts/fields/{id}"
        s: [{ lit: "contacts" }, { lit: "fields" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: flow: BasicContactsFieldFlow: {
  entity: "contacts_field", kind: "basic", name: "BasicContactsFieldFlow"
  step: [ { o: "list" } ]
}

main: kit: flow: BasicContactsfieldFlow: {
  entity: "contactsfield", kind: "basic", name: "BasicContactsfieldFlow"
  step: [ { o: "create", i: { ref: "contactsfield_ref01" } } ]
}
`


// A tutorial shows the first active entity: a load-only singleton, a
// list-only one, one with every operation (patch too), and one nested in it.
const PLANET_FIRST = ['ambient', 'console', 'graph_ql', 'history']
  .map((name) => 'main: kit: entity: ' + name + ': active: false').join('\n')

const SATELLITE = `
main: kit: entity: satellite: {
  alias: field: {}
  name: "satellite"
  id: { field: "id", name: "id" }
  relations: ancestors: [[{ kind: "param", entity: path($.main.kit.entity.planet) }]]
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "planet_id": { h: 'PlanetId', n: "planet_id", r: false, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {
    list: {
      name: "list"
      points: [ {
        g: { params: [ { k: "param", n: "planet_id", or: "planet_id", r: true, t: "\`$STRING\`", ex: "p01" } ] }
        m: "GET", o: "/planet/{planet_id}/satellite"
        s: [{ lit: "planet" }, { var: "planet_id" }, { lit: "satellite" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    load: {
      name: "load"
      points: [ {
        g: { params: [
          { k: "param", n: "planet_id", or: "planet_id", r: true, t: "\`$STRING\`", ex: "p01" }
          { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "s01" }
        ] }
        m: "GET", o: "/planet/{planet_id}/satellite/{id}"
        s: [{ lit: "planet" }, { var: "planet_id" }, { lit: "satellite" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: flow: BasicSatelliteFlow: {
  entity: "satellite", kind: "basic", name: "BasicSatelliteFlow"
  step: [
    { o: "list", m: { planet_id: "planet01" } }
    { o: "load", m: { planet_id: "planet01" }, i: { ref: "satellite_ref01", srcdatavar: "satellite_ref01_data", suffix: "_dt0" } }
  ]
}
`

const PLANET_PATCH = `
main: kit: entity: planet: op: patch: {
  name: "patch"
  points: [ {
    g: { params: [
      { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "p01" }
    ] }
    m: "PATCH", o: "/planet/{id}", s: [{ lit: "planet" }, { var: "id" }]
    t: { req: "\`reqdata\`", res: "\`body\`" }
  } ]
}
`

const CRUD_MODEL = PLANET_FIRST + PLANET_PATCH

// The constructor fields a README prints: a secret, and a server URL with one
// variable the caller must supply and one defaulted.
const BASIC_TEMPLATED = `
main: kit: config: auth: { active: true, prefix: 'Basic', basic: true, in: 'header', name: 'Authorization' }
main: kit: info: servers: [{ url: 'https://{tenant}.example.test/{region}', variables: { tenant: { default: '' }, region: { default: 'eu' } } }]
`

// Basic declared with the key in the query, where no runtime reads a secret.
const BASIC_QUERY = `
main: kit: config: auth: { active: true, prefix: 'Basic', basic: true, in: 'query', name: 'api_key' }
`

const REQUIRED_OPTIONS = `
main: kit: option: {
  'limit.buffer': required: true
  ratio: { type: '\`$NUMBER\`', required: true, example: 0.5 }
  region: { type: '\`$STRING\`', required: true, example: 'eu-west-1' }
  sandbox: { type: '\`$BOOLEAN\`', required: true }
  shard: { type: '\`$INTEGER\`', required: true }
  span: { type: { from: '\`$STRING\`', count: '\`$INTEGER\`' }, required: true }
  tags: { type: '\`$MAP\`', required: true }
  zones: { type: '\`$LIST\`', required: true, example: ['west', { name: 'east', weight: 2 }] }
}
`

// Named to sort before every other entity, and only created.
const CREATE_FIRST = `
main: kit: entity: acid: {
  alias: field: {}
  name: "acid"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: true, t: "\`$STRING\`" }
    "note": { h: 'Note', n: "note", r: false, t: "\`$STRING\`" }
  }
  op: {
    create: { name: "create", points: [ { g: {}, m: "POST", o: "/acid", s: [{ lit: "acid" }],
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: flow: BasicAcidFlow: {
  entity: "acid", kind: "basic", name: "BasicAcidFlow"
  step: [ { o: "create", i: { ref: "acid_ref01" } } ]
}
`

const DOC_MODELS: [string, string | undefined][] = [
  ['singleton', undefined],
  ['list', 'main: kit: entity: ambient: active: false'],
  ['crud', CRUD_MODEL],
  ['nested', PLANET_FIRST + SATELLITE],
  ['basic-templated', BASIC_TEMPLATED],
  ['basic-query', BASIC_QUERY],
  ['create-first', CREATE_FIRST],
  ['create-only', entityOnly(CREATE_FIRST)],
  ['load-only', entityOnly('', 'ambient')],
]


// A target only the project defines: its model file records no provenance.
const OWNED_TARGET = `
main: kit: target: bash: { title: 'Bash', ext: 'sh', comment: line: "#", module: name: 'demo' }
`


const BUILTIN_TYPE_ENTITY = `
main: kit: entity: mfa: {
  alias: field: {}
  name: "mfa"
  field: { code: { name: "code", kind: "field", type: "\`$STRING\`" } }
  fields: { "code": { h: 'Code', n: "code", r: false, t: "\`$STRING\`" } }
  op: {
    create: {
      name: "create"
      points: [ {
        g: {}, m: "POST", o: "/mfa/codes/verifications"
        s: [{ lit: "mfa" }, { lit: "codes" }, { lit: "verifications" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: entity: node: {
  alias: field: {}
  name: "node"
  field: { id: { name: "id", kind: "field", type: "\`$STRING\`", required: true } }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: {
    list: {
      name: "list"
      points: [ {
        g: {}, m: "GET", o: "/nodes", s: [{ lit: "nodes" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}
`


// Inactive, and already named the type elixir gives `mfa` in its place: the
// types module declares a type for every entity, active or not.
const SAFE_TYPE_ENTITY = `
main: kit: entity: mfa_type: {
  active: false
  alias: field: {}
  name: "mfa_type"
  field: { id: { name: "id", kind: "field", type: "\`$STRING\`", required: true } }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: {
    list: {
      name: "list"
      points: [ {
        g: {}, m: "GET", o: "/mfa-types", s: [{ lit: "mfa-types" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}
`


function makeModel(
  targetNames: string[], name?: string, extra?: string, features?: string[],
  targetDir = 'target', api = API_MODEL, prepare?: (model: any) => void,
): any {
  const src = [
    '@"@voxgig/apidef/model/apidef.aontu"',
    '@"../../../model/sdkgen.aontu"',
    ...targetNames.map((t) => `@"${targetDir}/${t}.aontu"`),
    ...(features || ['test', 'log']).map((f) => `@"feature/${f}.aontu"`),
    null == name ? api : api.replace(/^name: '[^']*'/m, `name: '${name}'`),
    extra || '',
  ].join('\n')

  const path = Path.join(STAGE, '.sdk', 'model', 'generate-test.aontu')
  writeFileSync(path, src)

  const errs: any[] = []
  const model = new Aontu().generate(src, { path, errs })

  strictEqual(errs.length, 0,
    'fixture model did not compile: ' +
    errs.map((e: any) => `[${e.why}] ${e.msg}`).join(' | '))

  prepare?.(model)
  bindTargets(model, STAGE)
  return applyFacts(model)
}


// The fixture's target files as `target add` writes them, beside the owned
// target. Unstamped, every file carries `base: 'BASE'`, so no provenance rule
// can fail on the plain fixture.
function makeStampedModel(targetNames: string[], extra?: string): any {
  const stamped = Path.join(STAGE, '.sdk', 'model', 'stamped')
  Fs.mkdirSync(stamped, { recursive: true })

  for (const t of targetNames) {
    const replace = provenanceReplace(
      { base: BUNDLED, name: t, origname: t, package: '@voxgig/sdkgen' })
    let src = Fs.readFileSync(Path.join(STAGE, '.sdk', 'model', 'target', t + '.aontu'), 'utf8')
    for (const [from, to] of Object.entries(replace)) {
      src = src.split(from).join(to)
    }
    writeFileSync(Path.join(stamped, t + '.aontu'), src)
  }

  return makeModel(targetNames, undefined, OWNED_TARGET + (extra || ''), undefined, 'stamped')
}


// The model file `target add <origin>~<alias>` writes: keyed by the alias,
// with its origin recorded.
function aliasModel(origin: string, alias: string): string {
  let model = kindDef('target').rename!(
    Fs.readFileSync(Path.join(SCAFFOLD, 'model', 'target', origin + '.aontu'), 'utf8'), origin, alias)
  const replace = provenanceReplace(
    { base: BUNDLED, name: alias, origname: origin, package: '@voxgig/sdkgen' })
  for (const [at, to] of Object.entries(replace)) {
    model = model.split(at).join(to)
  }
  return model
}


// What the same add installs, staged for a generate run: the components
// renamed to the alias, their fragments, and the model file. `remove` deletes
// the staged trees.
function stageAlias(origin: string, alias: string): { model: string, remove: () => void } {
  const sdk = Path.join(STAGE, '.sdk')
  const from = Path.join(sdk, 'dist', 'cmp', origin)
  const dirs = [Path.join(sdk, 'dist', 'cmp', alias), Path.join(sdk, 'src', 'cmp', alias)]
  Fs.mkdirSync(dirs[0], { recursive: true })
  for (const file of Fs.readdirSync(from).filter((name: string) => name.endsWith('.js'))) {
    writeFileSync(Path.join(dirs[0], file.replace('_' + origin + '.js', '_' + alias + '.js')),
      aliasCmpText(Fs.readFileSync(Path.join(from, file), 'utf8'), origin, alias))
  }
  const fragment = Path.join(sdk, 'src', 'cmp', origin, 'fragment')
  if (Fs.existsSync(fragment)) {
    Fs.cpSync(fragment, Path.join(dirs[1], 'fragment'), { recursive: true })
  }

  return {
    model: aliasModel(origin, alias),
    remove: () => dirs.forEach((dir) => Fs.rmSync(dir, { recursive: true, force: true })),
  }
}


// Stand-ins for a project's own components. `ReadmeTopQuick` is implemented
// by every target, so it proves dispatch; nothing implements `NoSuchThing`,
// so it proves a target that opts out is skipped rather than fatal.
const RegisteredQuick = registerComponent('ReadmeTopQuick')
const RegisteredAbsent = registerComponent('NoSuchThing')


// Generates the model's active targets as a checkout holds them, each in
// `<dir>/<target>` with this package's node_modules beside it, and compiles a
// ts target's source so the SDK loads as a consumer's would. Answers the roots.
async function generateLoadable(model: any, dir: string): Promise<Record<string, string>> {
  const { fs, vol } = memfs({})
  const generator = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
  const cwd = process.cwd()
  try {
    process.chdir(SCAFFOLD)
    await generator.generate({ model, root: makeRoot() })
  }
  finally { process.chdir(cwd) }

  const roots: Record<string, string> = Object.fromEntries((fact(model.main[KIT], 'active') as string[])
    .map((target: string) => [target, Path.join(dir, target)]))
  for (const [file, content] of Object.entries(vol.toJSON())) {
    const rel = Path.relative(STAGE, file).split(Path.sep).join('/')
    const target = rel.slice(0, rel.indexOf('/'))
    if (null == roots[target] || null == content) continue
    const dest = Path.join(roots[target], rel.slice(target.length + 1))
    Fs.mkdirSync(Path.dirname(dest), { recursive: true })
    Fs.writeFileSync(dest, content)
  }
  for (const [target, root] of Object.entries(roots)) {
    Fs.symlinkSync(Path.resolve(__dirname, '..', 'node_modules'), Path.join(root, 'node_modules'), 'dir')
    if ('ts' === target) {
      const compiled = spawnSync(process.execPath,
        [Path.resolve(__dirname, '..', 'node_modules/typescript/bin/tsc'), '--build', 'src'],
        { cwd: root, encoding: 'utf8', timeout: 120000 })
      strictEqual(compiled.status, 0, compiled.stdout + compiled.stderr)
    }
  }
  return roots
}


// The rows of each feature's option tables in a README or a REFERENCE: the
// name, and the cell beside it, which is a default in a code span or a type.
function featureOptionRows(doc: string, features: string[]): { feature: string, name: string, cell: string }[] {
  const rows: { feature: string, name: string, cell: string }[] = []
  let feature = ''
  for (const line of doc.split('\n')) {
    if (line.startsWith('#')) {
      const name = /^#+ `?(\w+)`?$/.exec(line)?.[1] ?? ''
      feature = features.includes(name) ? name : ''
    }
    const row = '' === feature ? null : /^\| `([^`]+)` \| (.+) \|$/.exec(line)
    if (null != row) rows.push({ feature, name: row[1], cell: row[2] })
  }
  return rows
}


// Real definitions in test/fixture/authshape/, one per way an API treats its credential.
type AuthShape = {
  file: string
  slug: string
  // A call the API answers, through the client's direct().
  call: { path: string, method: string, params?: Record<string, string> }
  // Where the definition places its credential, which the call must not carry.
  absent: { query?: string, header?: string }
  // What a project requiring the credential is refused without, or the words naming each set.
  needs: string[]
  either?: string
}

const AUTH_SHAPES: AuthShape[] = [
  {
    file: 'no-scheme.random-fox.json', slug: 'random-fox',
    call: { path: '/floof', method: 'GET' },
    absent: { header: 'authorization' }, needs: [],
  },
  {
    file: 'optional-key.agifyio.json', slug: 'agifyio',
    call: { path: '/', method: 'GET' },
    absent: { query: 'apikey' }, needs: ['apikey'],
  },
  {
    file: 'mixed.ip-intelligence.json', slug: 'ip-intelligence',
    call: { path: '/api/{ip}', method: 'GET', params: { ip: '8.8.8.8' } },
    absent: { header: 'x-api-key' }, needs: ['apikeyauth'],
    either: 'set `apikeyauth`, or `apikeyquery`, or',
  },
  {
    file: 'all-required.hq-live-sports.json', slug: 'hq-live-sports',
    call: { path: '/api/v1/{sport}/{feature}', method: 'GET', params: { sport: 'nba', feature: 'odds' } },
    absent: { header: 'authorization' }, needs: ['token'],
  },
]

const AUTH_REQUIRED = 'main: kit: config: auth: required: true\n'


// apidef over a definition as a fresh project in `dir` runs it, building the
// model in memory, with `guide` as the project's own guide lines. Answers the
// API's kit.
async function apiKit(
  dir: string, shape: { file: string, slug: string, dir?: string }, guide = ''): Promise<any> {
  // Loaded here, as only the tests reading a definition need it.
  const { ApiDef } = require('@voxgig/apidef')
  const pkg = Path.resolve(__dirname, '..')
  const base = Path.join(dir, 'model')
  Fs.mkdirSync(Path.join(base, 'guide'), { recursive: true })
  Fs.mkdirSync(Path.join(dir, 'def'), { recursive: true })
  Fs.copyFileSync(Path.join(pkg, 'test', 'fixture', shape.dir ?? 'authshape', shape.file),
    Path.join(dir, 'def', shape.file))
  Fs.writeFileSync(Path.join(base, 'guide', 'guide.aontu'),
    '@"@voxgig/apidef/model/guide.aontu"\n@"./base-guide.aontu"\n' + guide)
  Fs.symlinkSync(Path.join(pkg, 'node_modules'), Path.join(dir, 'node_modules'), 'dir')

  const cwd = process.cwd()
  let res: any
  try {
    process.chdir(dir)
    res = await ApiDef({ folder: base, def: shape.file, pino: makeLog() }).generate({
      model: { name: shape.slug, def: shape.file, main: { [KIT]: {} } },
      build: { spec: { base } },
      ctrl: { step: { generate: false } },
    })
  }
  finally {
    process.chdir(cwd)
  }
  ok(res.ok && null != res.apimodel, shape.file + ': apidef did not build the model: ' + res.err?.message)
  return res.apimodel.main[KIT]
}


// The source makeModel takes as `api`, for an API's kit.
// apidef's result names a linked entity or area alone, where its model files
// write the address as a path, which JSON cannot hold: mark each, then
// write it as apidef's own writer does.
function kitSource(slug: string, kit: any): string {
  const paths: string[] = []
  const mark = (address: string) => '\u0001' + (paths.push(address) - 1)
  const copy = JSON.parse(JSON.stringify(kit))
  for (const entity of Object.values<any>(copy.entity ?? {})) {
    const relations = entity?.relations
    for (const chain of relations?.ancestors ?? []) {
      for (const link of chain) {
        if ('string' === typeof link?.entity) {
          link.entity = mark('$.main.kit.entity.' + link.entity)
        }
      }
    }
    if ('string' === typeof relations?.area) {
      relations.area = mark('$.main.kit.area.' + relations.area)
    }
  }
  const text = JSON.stringify(copy)
    .replace(/"\\u0001(\d+)"/g, (_all, at) => 'path(' + JSON.stringify(paths[Number(at)]) + ')')
  return `name: '${slug}'\n` +
    `main: ${KIT}: ${text}\n` +
    `main: ${KIT}: config: headers: { 'content-type': 'application/json' }\n`
}


async function apiSource(
  dir: string, shape: { file: string, slug: string, dir?: string }): Promise<string> {
  return kitSource(shape.slug, await apiKit(dir, shape))
}


function makeRoot(registered: any[] = []): any {
  return cmp(function Root(props: any) {
    const { model, ctx$ } = props

    model.const = { name: model.name }
    names(model.const, model.name)
    model.const.year = 2026
    names(model, model.name)

    ctx$.model = model
    ctx$.stdrep = {}
    names(ctx$.stdrep, model.Name, 'ProjectName')

    const kit = model.main[KIT]
    const target = kit.target || {}
    const feature = kit.feature || {}
    const entity = kit.entity || {}

    Project({}, () => {

      // The repo-root phase, which the real Root reaches through Top(). It is
      // not optional coverage: ReadmeTop is the ONLY route to the
      // ReadmeTopQuick_<lang> components, where the elixir defect lived.
      if (fact(kit, 'top')) {
        ReadmeTop({})
        AgentGuideTop({})
        License({})
        Security({})
        Changelog({})
        Deploy({})
      }

      each(target).filter((target: any) => false !== target.active).map((target: any) => {
        names(target, target.name)

        const phase = fact(target, 'phase')
        const phases = () => {
          if (phase.entity) {
            each(entity).filter((entity: any) => entity.active).map((entity: any) => {
              names(entity, entity.name)
              Entity({ target, entity })
            })
          }

          if (phase.feature) {
            each(feature)
              .filter((f: any) => f.active)
              .map((f: any) => {
                names(f, f.name)
                Feature({ target, feature: f })
              })
          }

          Main({ target })

          RegisteredQuick({ target })
          RegisteredAbsent({ target })
          registered.forEach((Registered: any) => Registered({ target }))

          if (phase.readme) Readme({ target })
          if (phase.agentguide) AgentGuide({ target })
          if (phase.test) TestCmp({ target })
        }

        if ('root' === fact(target, 'place')) {
          phases()
        }
        else {
          Folder({ name: target.name }, phases)
        }
      })
    })
  })
}



// A Root that writes only documents, reading the root-plan facts: root
// documents when the top phase is on, inactive targets skipped, consumers
// through their Main, which is where their documents come from.
// generate runs the Root once per pass, so the holder keeps every pass's tree.
function docsRoot(holder: { nodes: any[] }, control?: () => void): any {
  return cmp(function Root(props: any) {
    const { model, ctx$ } = props
    holder.nodes.push(ctx$.node)

    model.const = { name: model.name }
    names(model.const, model.name)
    model.const.year = 2026
    names(model, model.name)
    ctx$.model = model
    ctx$.stdrep = {}
    names(ctx$.stdrep, model.Name, 'ProjectName')

    // The entity and feature phases derive these names before Readme runs, so
    // the documents match the full Root's whichever phases are on.
    const kit = model.main[KIT]
    each(kit.entity).filter((e: any) => false !== e.active).map((e: any) => names(e, e.name))
    each(kit.feature).filter((f: any) => f.active).map((f: any) => names(f, f.name))

    Project({}, () => {
      if (fact(kit, 'top')) {
        ReadmeTop({})
        AgentGuideTop({})
        Security({})
        Changelog({})
      }
      each(kit.target).filter((t: any) => false !== t.active).map((target: any) => {
        names(target, target.name)
        const phase = fact(target, 'phase')
        const docs = () => {
          if (!phase.readme && !phase.agentguide) {
            Main({ target })
            return
          }
          if (phase.readme) Readme({ target })
          if (phase.agentguide) AgentGuide({ target })
        }
        if ('root' === fact(target, 'place')) docs()
        else Folder({ name: target.name }, docs)
      })
      if (control) control()
    })
  })
}


// Only the root README, which needs no target's own components.
const TopOnly = cmp(function TopOnly(props: any) {
  const { model, ctx$ } = props
  model.const = { name: model.name }
  names(model.const, model.name)
  names(model, model.name)
  ctx$.model = model
  ctx$.stdrep = {}
  Project({}, () => ReadmeTop({}))
})


async function rootReadme(extra = '', change?: (model: any) => void): Promise<string> {
  const { fs, vol } = memfs({})
  const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog([]) })
  const model = makeModel(['ts', 'go'], undefined, extra)
  if (null != change) {
    change(model)
  }
  await sdkgen.generate({ model, root: TopOnly })
  const files = vol.toJSON() as Record<string, string>
  const path = Object.keys(files).find((file) => 'README.md' === Path.relative(STAGE, file))
  return files[path as string]
}


// The files a Root writes for the model, by path under the project, in memory.
// `edited` stands a project's own text in for a file of the staged scaffold.
async function generateFiles(model: any, root: any, edited: Record<string, string> = {}):
  Promise<Record<string, string>> {
  const { fs, vol } = memfs({})
  for (const [file, text] of Object.entries(edited)) {
    fs.mkdirSync(Path.dirname(file), { recursive: true })
    fs.writeFileSync(file, text)
  }
  const generator = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
  const cwd = process.cwd()
  try {
    process.chdir(SCAFFOLD)
    const res = await generator.generate({ model, root })
    strictEqual(res.ok, true, 'generation did not report ok')
  }
  finally { process.chdir(cwd) }

  const files: Record<string, string> = {}
  for (const [file, content] of Object.entries(vol.toJSON() as Record<string, string>)) {
    const rel = Path.relative(STAGE, file).split(Path.sep).join('/')
    if (null != content && !rel.includes('.jostraca/') && !rel.startsWith('.sdk/') && !rel.startsWith('../')) {
      files[rel] = content
    }
  }
  return files
}


// A project's own copy of a bundled feature model, switched off: its include.
function offFeature(name: string): string {
  const dir = Path.join(STAGE, '.sdk', 'model', 'feature-off')
  Fs.mkdirSync(dir, { recursive: true })
  const src = Fs.readFileSync(Path.join(STAGE, '.sdk', 'model', 'feature', name + '.aontu'), 'utf8')
  ok(/^ {2}active: true$/m.test(src), name + ': the feature model does not declare itself active')
  writeFileSync(Path.join(dir, name + '.aontu'), src.replace(/^ {2}active: true$/m, '  active: false'))
  return `@"feature-off/${name}.aontu"\n`
}


function namedEntity(name: string): string {
  const Flow = 'Basic' + name.split('_').map((s) => s.charAt(0).toUpperCase() + s.slice(1)).join('') + 'Flow'
  return `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  field: { id: { name: "id", kind: "field", type: "\`$STRING\`", required: true } }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: {
    list: {
      name: "list"
      points: [ {
        g: {}, m: "GET", o: "/${name}", s: [{ lit: "${name}" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: flow: ${Flow}: {
  entity: "${name}", kind: "basic", name: "${Flow}"
  step: [
    { o: "list" }
  ]
}
`
}


// Pairs meeting once a reserved name is escaped, plus PHP's one-class-name pair.
const ESCAPED_TYPE_ENTITY = ['map', 'map_type', 'array', 'array_type',
  'value', 'value_type', 'foo', 'fooentity'].map(namedEntity).join('')


// elixir: a reserved word, beside the entity holding the name it would take.
const KEYWORD_ACCESSOR_ENTITY = namedEntity('end') + namedEntity('end_entity')


// The methods of Object that take no parameter, and the members of Product a
// scala case class holds, each a field and a load parameter of one entity
// through namedFieldEntity.
const INHERITED_FIELDS = ['clone', 'finalize', 'getClass', 'hashCode', 'notify', 'notifyAll', 'toString', 'wait',
  'productArity', 'productElementNames', 'productIterator', 'productPrefix']


// c: types sdk.h declares, beside the entity holding the name an escape takes.
const C_SDK_TYPE_ENTITY = ['context', 'context_type', 'entity', 'feature', 'spec']
  .map(namedEntity).join('')


// rust: the Value entity/types.rs imports, beside the entity holding the name
// an escape takes.
const RUST_SDK_TYPE_ENTITY = ['value', 'value_type'].map(namedEntity).join('')


// zig: names the client declares or binds (an import, a field, a method, a
// parameter, locals), the parameter of an accessor, and a primitive.
const ZIG_MEMBER_ENTITY = ['config', 'mode', 'new', 'query', 'role', 'self', 'status', 'type']
  .map(namedEntity).join('')


// Names the client's own members, a language's keywords or the types its files
// name would take.
const CLIENT_NAME_ENTITY = ['any', 'array', 'binary', 'copy', 'data', 'definition', 'direct', 'entities', 'error',
  'features', 'if', 'int', 'list', 'map', 'mode', 'new', 'none', 'object', 'option', 'options', 'place', 'prepare',
  'raw_request', 'secrets', 'signer', 'string', 'type', 'types', 'value'].map(namedEntity).join('')


// go: `new_licence`'s class is the constructor name `licence` would take.
const NEW_PREFIX_ENTITY = namedEntity('licence') + namedEntity('new_licence')


// A CRUD entity of `fields` string fields beside its id.
function crudEntity(name: string, fields: string[]): string {
  const str = (s: string) => JSON.stringify(s)
  const id = '{ k: "param", n: "id", or: "id", r: true, t: "`$STRING`" }'
  const point = (m: string, o: string, g: string) => `{ g: { ${g} }, m: "${m}", o: "${o}"
      s: [${o.split('/').slice(1).map((seg) => seg.startsWith('{') ? '{ var: "id" }' : `{ lit: "${seg}" }`)
    .join(', ')}]
      t: { req: "\`reqdata\`", res: "\`body\`" } }`
  const flow = 'Basic' + name[0].toUpperCase() + name.slice(1) + 'Flow'
  return `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  fields: {
${['id', ...fields].map((f) => `    ${str(f)}: { h: 'F', n: ${str(f)}, r: false, t: "\`$STRING\`" }`).join('\n')}
  }
  op: {
    list: { name: "list", points: [ ${point('GET', '/' + name, '')} ] }
    load: { name: "load", points: [ ${point('GET', '/' + name + '/{id}', 'params: [ ' + id + ' ]')} ] }
    create: { name: "create", points: [ ${point('POST', '/' + name, '')} ] }
    update: { name: "update", points: [ ${point('PUT', '/' + name + '/{id}', 'params: [ ' + id + ' ]')} ] }
    remove: { name: "remove", points: [ ${point('DELETE', '/' + name + '/{id}', 'params: [ ' + id + ' ]')} ] }
  }
}

main: kit: flow: ${flow}: {
  entity: "${name}", kind: "basic", name: "${flow}"
  step: [ { o: "list" } ]
}
`
}


// `entities` CRUD entities of `fields` fields each, in place of the fixture's.
function largeModel(entities: number, fields: number): string {
  return entityOnly(Array.from({ length: entities }, (_, i) => {
    const name = 'box' + String.fromCharCode(97 + i % 26) + Math.floor(i / 26)
    return crudEntity(name, Array.from({ length: fields }, (_, f) => 'f' + f))
  }).join(''))
}


// One CRUD entity per width, named wide and a letter from a on, each with that
// many fields beside its id.
function wideModel(widths: number[]): string {
  return entityOnly(widths.map((fields, i) => crudEntity('wide' + String.fromCharCode(97 + i),
    Array.from({ length: fields }, (_, f) => 'f' + f))).join(''))
}


// Records whose fields differ in the case of their first letter, one to a width.
function casedModel(widths: number[]): string {
  return widths.map((fields, i) => crudEntity('cased' + String.fromCharCode(97 + i),
    ['Data', 'data', ...Array.from({ length: fields }, (_, f) => 'f' + f)])).join('')
}


// Each JVM target's widest type that keeps its shape, beside one a field wider.
// Each width is the fields beside the id.
const WIDE_WIDTHS: Record<string, number[]> = {
  java: [253, 254],
  kotlin: [244, 245],
  scala: [253, 254],
}


// Named to sort after the fixture's own entities.
const OPLESS_ENTITY = `
main: kit: entity: zone: {
  alias: field: {}
  name: "zone"
  field: { id: { name: "id", kind: "field", type: "\`$STRING\`", required: true } }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
}
`

const CREATE_ONLY_ENTITY = `
main: kit: entity: zinc: {
  alias: field: {}
  name: "zinc"
  field: { id: { name: "id", kind: "field", type: "\`$STRING\`", required: true } }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: {
    create: { name: "create", points: [ { g: {}, m: "POST", o: "/zinc", s: [{ lit: "zinc" }],
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}
`

const PATCH_ONLY_ENTITY = `
main: kit: entity: zest: {
  alias: field: {}
  name: "zest"
  field: { id: { name: "id", kind: "field", type: "\`$STRING\`", required: true } }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: {
    patch: { name: "patch", points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "zest01" } ] }
      m: "PATCH", o: "/zest/{id}", s: [{ lit: "zest" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}
`


// A create whose request body is not the record its response returns.
const REQUEST_SHAPED_ENTITY = `
main: kit: entity: asset: {
  alias: field: {}
  name: "asset"
  id: { field: "id", name: "id" }
  field: { id: { name: "id", kind: "field", type: "\`$STRING\`", required: true } }
  fields: {
    "created_at": { h: 'Created At', n: "created_at", r: true, ro: true, t: "\`$STRING\`" }
    "id": { h: 'Id', n: "id", r: true, ro: true, t: "\`$STRING\`" }
    "inputs": { h: 'Inputs', n: "inputs", r: false, t: "\`$ARRAY\`" }
    "status": { h: 'Status', n: "status", r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: true, t: "\`$STRING\`" }
  }
  op: {
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "a01" } ] }
      m: "GET", o: "/asset/{id}", s: [{ lit: "asset" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
    create: { name: "create", points: [ {
      g: {}, m: "POST", o: "/asset", s: [{ lit: "asset" }]
      bf: ["created_at", "id", "inputs", "title"]
      t: { req: "\`reqdata\`", res: "\`body\`" } } ] }
  }
}

main: kit: flow: BasicAssetFlow: {
  entity: "asset", kind: "basic", name: "BasicAssetFlow"
  step: [
    { o: "create", i: { ref: "asset_ref01" } }
    { o: "load", i: { ref: "asset_ref01", srcdatavar: "asset_ref01_data", suffix: "_dt0" } }
  ]
}
`


// A route and a required query parameter whose text every target's string
// literal must escape or keep from interpolating, as OData routes do.
const QUOTED_SEGMENT = `Items('a"b\\c$d*#$e%s#@f')`
const QUOTED_LIST_PATH = 'odata/' + QUOTED_SEGMENT
const QUOTED_QUERY = '$filter'
const QUOTED_EXAMPLE = `it's "x" \\ $y #@z`

function quotedRoute(segment = QUOTED_SEGMENT): string {
  const str = (s: string) => JSON.stringify(s)
  const point = (load: boolean) => `{
      g: { ${load ? 'params: [ { k: "param", n: "id", or: "id", r: true, t: "`$STRING`" } ]' :
    `query: [ { k: "query", n: ${str(QUOTED_QUERY)}, or: ${str(QUOTED_QUERY)}, r: true, t: "\`$STRING\`", ex: ${str(QUOTED_EXAMPLE)} } ]`} }
      m: "GET", o: ${str('/odata/' + segment + (load ? '/{id}' : ''))}
      s: [ { lit: "odata" }, { lit: ${str(segment)} }${load ? ', { var: "id" }' : ''} ]
      t: { req: "\`reqdata\`", res: "\`body\`" } }`
  return entityOnly(`
main: kit: entity: quirk: {
  alias: field: {}
  name: "quirk"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" } }
  op: {
    list: { name: "list", points: [ ${point(false)} ] }
    load: { name: "load", points: [ ${point(true)} ] }
  }
}

main: kit: flow: BasicQuirkFlow: {
  entity: "quirk", kind: "basic", name: "BasicQuirkFlow"
  step: [
    { o: "list", i: { ref: "quirk_ref01" } }
    { o: "load", i: { ref: "quirk_ref01", srcdatavar: "quirk_ref01_data", suffix: "_dt0" } }
  ]
}
`)
}


// Slots an example reaches through match(): under a parent route with and
// without an id of its own, by an id typed otherwise than the record's, by a
// number, by an id a later parameter follows, by a code, and by a record's
// declared id field. The first two of those are written too, where data()
// declares neither the parent nor the id as the route types it.
function matchSlotModel(): string {
  const param = (n: string, t: string) =>
    `{ k: "param", n: "${n}", or: "${n}", r: true, t: "\`$${t}\`" }`
  const entity = (name: string, idType: string, route: [string, string, string?][], action: string,
    idField = 'id', written = false) => {
    const path = route.map(([seg, p]) => '/' + seg + (p ? '/{' + p + '}' : '')).join('')
    const segs = route.flatMap(([seg, p]) => p ? [`{ lit: "${seg}" }`, `{ var: "${p}" }`] :
      [`{ lit: "${seg}" }`])
    const params = route.filter(([, p]) => p).map(([, p, t]) => param(p, t ?? 'STRING')).join(', ')
    const exist = route.filter(([, p]) => p).map(([, p]) => '"' + p + '"').join(', ')
    const op = (opname: string, method: string, body: string) => `
    ${opname}: {
      name: "${opname}"
      points: [
        {
          g: { params: [ ${params} ] }
          m: "${method}", o: "${path}", s: [${segs.join(', ')}]
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
        {
          g: { params: [ ${params} ] }
          m: "${method}", o: "${path}/${action}", s: [${segs.join(', ')}, { lit: "${action}" }]
          q: { "$action": "${action}", exist: [${exist}] }
          ${body}: { kind: "raw", media: "application/octet-stream", binary: true }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
      ]
    }`
    return `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "${idField}", name: "id" }
  field: {
    ${idField}: { name: "${idField}", kind: "field", type: "\`$${idType}\`" }
    title: { name: "title", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "${idField}": { h: 'Id', n: "${idField}", r: false, t: "\`$${idType}\`" }
    "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`" }
  }
  op: {${op('load', 'GET', 'rs')}${written ? op('update', 'PUT', 'rb') : ''}
  }
}

main: kit: flow: Basic${name.replace(/(^|_)(.)/g, (_m, _u, c) => c.toUpperCase())}Flow: {
  entity: "${name}", kind: "basic", step: []
  name: "Basic${name.replace(/(^|_)(.)/g, (_m, _u, c) => c.toUpperCase())}Flow"
}
`
  }
  return entity('project', 'INTEGER', [['project', 'id']], 'snapshot', 'id', true) +
    entity('photo', 'STRING', [['album', 'album_id'], ['photo', 'id']], 'image', 'id', true) +
    entity('item_page', 'STRING',
      [['box', 'box_id'], ['item', 'item_id'], ['page', 'page_number', 'INTEGER']], 'image') +
    entity('export_job', 'STRING', [['box', 'box_id'], ['export', '']], 'download') +
    entity('scan', 'INTEGER', [['scan', 'id', 'INTEGER']], 'preview') +
    entity('snippet_file', 'STRING',
      [['workspace', 'id'], ['snippet', 'secret'], ['file', 'filename']], 'content') +
    entity('voucher', 'STRING', [['voucher', 'code']], 'barcode') +
    entity('vault', 'STRING', [['vault', 'id']], 'backup', '_id')
}

const neededArg = (k: string, n: string, type = 'STRING') => ({ k, n, or: n, r: true, t: '`$' + type + '`' })


// An endpoint with the arguments it requires, an action where it is given one's name.
function neededPoint(route: string, action: string, args: any[] = [], more: any = {}, exist: string[] = []): any {
  const [m, o] = route.split(' ')
  const placed = (k: string) => args.filter((a) => k === a.k)
  return {
    g: { params: placed('param'), query: placed('query'), header: placed('header') }, m, o,
    s: o.slice(1).split('/').map((seg) => seg.startsWith('{') ? { var: seg.slice(1, -1) } : { lit: seg }),
    q: { ...('' === action ? {} : { $action: action }), exist: [...args.map((a) => a.n), ...exist] },
    t: { req: '`reqdata`', res: '`body`' },
    ...more,
  }
}


// Entities of these endpoints by operation, each with an id, a text where no type is named, and a title.
function entitiesOf(entities: Record<string, Record<string, any[]>>, ids: Record<string, string> = {}): string {
  const field = (n: string, type = 'STRING') => ({ h: n, n, r: false, t: '`$' + type + '`' })
  return Object.entries(entities).map(([name, ops]) => {
    const flow = 'Basic' + name.replace(/(^|_)(.)/g, (_m, _u, c) => c.toUpperCase()) + 'Flow'
    return `
main: kit: entity: ${name}: ${JSON.stringify({
      alias: { field: {} }, name, id: { field: 'id', name: 'id' },
      fields: { id: field('id', ids[name]), title: field('title') },
      op: Object.fromEntries(Object.entries(ops).map(([op, points]) => [op, { name: op, points }])),
    })}
main: kit: flow: ${flow}: { entity: "${name}", kind: "basic", name: "${flow}", step: [] }
`
  }).join('')
}


// Entities whose endpoints are actions, each entity's first of another
// operation. They take an argument of every type, names that are no
// identifiers, a header, a body that is an array or a text, and a file, and
// two of them share a name.
function actionEntities(): string {
  const id = neededArg('param', 'id')
  return entitiesOf({
    badge: {
      update: [neededPoint('PUT /badge/{id}/name', 'rename', [id, neededArg('header', 'X-Reason')], { bf: ['title'] })],
    },
    crew: {
      create: [neededPoint('POST /crew/createWithList', 'create_with_list', [],
        { bf: ['members'], t: { req: '`reqdata.members`', res: '`body`' } }, ['members'])],
    },
    depot: { load: [neededPoint('GET /depot/inventory', 'inventory')] },
    lease: { remove: [neededPoint('DELETE /lease/{id}/hold', 'release', [id])] },
    note: {
      patch: [neededPoint('PATCH /note/{id}/text', 'append', [id], { rb: { kind: 'raw', media: 'text/plain' } })],
    },
    parcel: {
      list: [neededPoint('GET /parcel/track', 'track', [
        neededArg('query', 'codes', 'ARRAY'), neededArg('query', 'area', 'OBJECT'),
        neededArg('query', 'limit', 'INTEGER'), neededArg('query', 'weight', 'NUMBER'),
        neededArg('query', 'open', 'BOOLEAN'), neededArg('query', '$filter'),
        neededArg('query', 'page[size]', 'ANY')])],
      load: [neededPoint('GET /parcel/{id}', '', [id])],
    },
    roster: {
      create: [neededPoint('POST /roster/{id}/clone', 'clone', [id]),
        neededPoint('POST /league/{league_id}/roster/{id}/clone', 'clone', [neededArg('param', 'league_id'), id])],
    },
    scan: {
      load: [neededPoint('GET /scan/{id}/image', 'image', [id],
        { rs: { kind: 'raw', media: 'image/png', binary: true } })],
      create: [neededPoint('POST /scan/{id}/upload', 'upload', [id], { rb: { kind: 'multipart',
        media: 'multipart/form-data', fields: [{ name: 'title' }, { name: 'file', binary: true }] } })],
    },
  })
}


// An API shaped as Petstore's. Every list and load needs an argument, and none
// an `id` alone: `pet` lists through an action and loads by a number beneath its
// shop, and `pet_owner` loads by a `username`. Its one file is a part of a form.
function argumentEntities(): string {
  const id = neededArg('param', 'id', 'INTEGER')
  return entitiesOf({
    pet: {
      create: [
        neededPoint('POST /pet/{id}/uploadImage', 'upload_image', [id], { rb: { kind: 'multipart',
          media: 'multipart/form-data', fields: [{ name: 'additionalMetadata' }, { name: 'file', binary: true }] } }),
        neededPoint('POST /pet', ''),
      ],
      list: [neededPoint('GET /pet/findByStatus', 'find_by_status', [neededArg('query', 'status', 'ARRAY')])],
      load: [neededPoint('GET /shop/{shop_id}/pet/{id}', '', [neededArg('param', 'shop_id'), id])],
    },
    pet_owner: { load: [neededPoint('GET /owner/{username}', '', [neededArg('param', 'username')])] },
  }, { pet: 'INTEGER' })
}


const TS_CONFIG_LITERAL = /^\s*entity: Record<string, any> = \{/m


function withoutGoColumns(text: string): string {
  return text.replace(/(\S) {2,}/g, '$1 ')
}


export {
  KIT,
  TS_CONFIG_LITERAL,
  withoutGoColumns,
  largeModel,
  wideModel,
  casedModel,
  WIDE_WIDTHS,
  matchSlotModel,
  actionEntities,
  argumentEntities,
  STAGE,
  SCAFFOLD,
  toolchain,
  rubyEnv,
  pythonEnv,
  API_MODEL,
  ASKED_MODEL,
  CREATELESS_ENTITY,
  STEPLESS_ENTITY,
  ROUTING_MODEL,
  SEARCH_ENTITY,
  searchOnly,
  exampleParams,
  wireNameParams,
  slashRoutes,
  getOnlyFlows,
  getOnlyBuildctx,
  WRITE_ONLY_ENTITIES,
  multiRouteLoad,
  liveFallbacks,
  slugKeyed,
  liveIdentities,
  LIVE_IDENTITY_ENTITIES,
  MULTIROUTE_ENTITIES,
  keylessLoad,
  KEYLESS_ENTITIES,
  directDiscovery,
  DISCOVERY_ENTITIES,
  listOnly,
  keyedRoutes,
  selectorList,
  selectorLoad,
  embeddedLoad,
  shadowedLoad,
  actionList,
  parentedCreate,
  ownIdEntities,
  ownIdRoutes,
  splitCreate,
  routeShapes,
  ROUTE_SHAPE_SOURCE,
  nestedEntity,
  quotedRoute,
  QUOTED_SEGMENT,
  QUOTED_LIST_PATH,
  QUOTED_QUERY,
  QUOTED_EXAMPLE,
  underscoreKeyed,
  idlessUpdate,
  parentKeyedUpdate,
  namedFieldEntity,
  retypedList,
  seedableList,
  soleOp,
  graphqlOnly,
  GRAPHQL_ENTITY,
  GRAPHQL_RECORD,
  KEYED_RECORD,
  DECLARED_SHAPES,
  entityOnly,
  entityTestData,
  FOLD_ENTITY,
  UNGENERATED_OP,
  BUILTIN_TYPE_ENTITY,
  SAFE_TYPE_ENTITY,
  ESCAPED_TYPE_ENTITY,
  KEYWORD_ACCESSOR_ENTITY,
  ZIG_MEMBER_ENTITY,
  C_SDK_TYPE_ENTITY,
  RUST_SDK_TYPE_ENTITY,
  INHERITED_FIELDS,
  NEW_PREFIX_ENTITY,
  CLIENT_NAME_ENTITY,
  CRUD_MODEL,
  CREATE_FIRST,
  DOC_MODELS,
  BASIC_TEMPLATED,
  BASIC_QUERY,
  REQUIRED_OPTIONS,
  OWNED_TARGET,
  OPLESS_ENTITY,
  CREATE_ONLY_ENTITY,
  PATCH_ONLY_ENTITY,
  REQUEST_SHAPED_ENTITY,
  bindBundled,
  bundledLanguage,
  bundledModule,
  bundledTargets,
  makeLog,
  layeredFs,
  generateLoadable,
  featureOptionRows,
  AUTH_SHAPES,
  AUTH_REQUIRED,
  apiKit,
  kitSource,
  apiSource,
  generateFiles,
  rootReadme,
  docsRoot,
  makeModel,
  makeStampedModel,
  aliasModel,
  stageAlias,
  makeRoot,
  namedEntity,
  offFeature,
}
