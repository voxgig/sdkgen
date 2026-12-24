import { test, describe, before } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { applyFacts, fact } from '../dist/sdkgen'

import {
  BASIC_TEMPLATED, CRUD_MODEL, DOC_MODELS, SCAFFOLD, docsRoot, generateFiles, makeModel,
} from './generateharness'


// What a quick start shows of the credential, in the shapes the real
// definitions of test/authshape.test.ts do not have: a scheme that sends a
// secret beside the key, and calls that differ between the root README's
// quick start and a target README's.
const KIT = 'kit'
const TARGETS = Fs.readdirSync(Path.join(SCAFFOLD, 'src', 'cmp'))
  .filter((t: string) => Fs.existsSync(Path.join(SCAFFOLD, 'src', 'cmp', t, `ReadmeQuick_${t}.ts`))).sort()

// Planet first, with a satellite nested in it.
const NESTED = DOC_MODELS.find(([name]: [string, string | undefined]) => 'nested' === name)![1]!
const KEY_HEADER = "main: kit: config: auth: { active: true, prefix: '', in: 'header', name: 'X-Key' }\n"
const REQUIRED = 'main: kit: config: auth: required: true\n'
const SAID = /need no credential|does not record which calls need it/g
const COOKIE = "main: kit: config: auth: { active: true, prefix: '', in: 'cookie', name: 'sid' }\n"
const OAUTH = "main: kit: config: auth: active: true\nmain: kit: info: security: { type: 'oauth2' }\n"
const OWN_WORDS = "main: kit: quickdoc: optional: 'No call here needs {credential}.'\n"
const secretsOn = (on: boolean) => 'main: kit: feature: secrets: config: options: active: ' + on + '\n'
// From its own package, so declared here.
const STATION_ON = "main: kit: feature: station: { name: 'station', title: 'Station', active: true, " +
  "config: options: { active: true } }\n"


// Sets what each point's definition says of its credential, then the facts again.
function saying(model: any, cr: (entity: string, op: string) => string): any {
  for (const [ename, entity] of Object.entries(model.main[KIT].entity) as [string, any][]) {
    for (const [opname, op] of Object.entries(entity.op ?? {}) as [string, any][]) {
      for (const pt of Object.values(op?.points ?? {}) as any[]) {
        pt.cr = cr(ename, opname)
      }
    }
  }
  return applyFacts(model)
}

function section(doc: string, heading: string): string {
  const at = doc.indexOf('\n' + heading + '\n')
  ok(-1 < at, 'no "' + heading + '"')
  const rest = doc.slice(at + 1)
  const next = rest.indexOf('\n## ', heading.length)
  return -1 === next ? rest : rest.slice(0, next)
}

// One language's block among the root README's quick starts.
function subsection(root: string, title: string): string {
  const others = section(root, '## Quickstart in other languages')
  const rest = others.slice(others.indexOf('\n### ' + title + '\n') + 1)
  return rest.slice(0, rest.indexOf('\n### ', 4))
}

// The root README's quick starts and each target README's tutorial.
function quickStarts(files: Record<string, string>): { top: string, readme: Record<string, string> } {
  const root = files['README.md']
  return {
    top: section(root, '## Quickstart') + section(root, '## Quickstart in other languages') +
      section(root, '## Entities, not endpoints'),
    readme: Object.fromEntries(TARGETS.map((t: string) =>
      [t, section(files[t + '/README.md'], '## Tutorial: your first API call')])),
  }
}

const READS = ['list', 'load']

// The model with no table: every `list` off, before the facts are read.
function listsOff(model: any): any {
  for (const entity of Object.values(model.main[KIT].entity) as any[]) {
    if (null != entity.op?.list) entity.op.list.active = false
  }
  return model
}

function dataNotebook(files: Record<string, string>): any {
  const nb = files['py-data/notebooks/quickstart.ipynb']
  ok(null != nb, 'no py-data notebook')
  return JSON.parse(nb)
}

// The py-data notebook's credentials step: its prose, and the code cell after
// it, if the step has one.
function credentialsStep(files: Record<string, string>): { prose: string, code: string | null } {
  const cells = dataNotebook(files).cells
  const at = cells.findIndex((c: any) => 'markdown' === c.cell_type && /^## \d+\. Credentials/.test(c.source[0]))
  ok(-1 < at, 'no credentials step')
  const next = cells[at + 1]
  return { prose: cells[at].source.join(''), code: 'code' === next.cell_type ? next.source.join('') : null }
}


describe('a quick start shows the key its calls need: hand-built models', () => {
  const files: Record<string, Record<string, string>> = {}
  const model: Record<string, any> = {}

  before(async () => {
    const make = (extra: string, cr: (entity: string, op: string) => string) =>
      saying(makeModel(TARGETS, undefined, extra, ['test']), cr)
    model.basic = make(BASIC_TEMPLATED, () => 'optional')
    model.basicRequired = make(BASIC_TEMPLATED + REQUIRED, () => 'optional')
    model.worded = make(BASIC_TEMPLATED + OWN_WORDS, () => 'optional')
    model.cookie = make(COOKIE, () => 'none')
    model.cookieRequired = make(COOKIE + REQUIRED, () => 'none')
    model.secretsRequired = saying(makeModel(TARGETS, undefined, BASIC_TEMPLATED + REQUIRED + secretsOn(true),
      ['test', 'secrets']), () => 'optional')
    model.stationRequired = make(BASIC_TEMPLATED + REQUIRED + STATION_ON, () => 'optional')
    model.oauth = make(OAUTH, () => 'none')
    model.writes = make(CRUD_MODEL + KEY_HEADER, (_e, op) => READS.includes(op) ? 'none' : 'required')
    model.nested = make(NESTED + KEY_HEADER,
      (entity) => 'satellite' === entity ? 'required' : 'none')
    for (const name of Object.keys(model)) {
      files[name] = await generateFiles(model[name], docsRoot({ nodes: [] }))
    }
  })

  test('every SDK target has a quick start here', () => {
    strictEqual(TARGETS.length, 20, TARGETS.join(' '))
  })

  test('Basic whose calls need no credential: neither the user name nor the password, and the ' +
    'sentence names both options', () => {
    const quick = fact(model.basic.main[KIT], 'quick')
    deepStrictEqual([quick.top.key, quick.top.note, quick.readme.key, quick.readme.note],
      [false, 'optional', false, 'optional'])
    const env = fact(model.basic.main[KIT], 'env')
    const shown = quickStarts(files.basic)
    const said = 'The calls shown here need no credential, though the API also accepts one, ' +
      'as the `username` and `password` options.'
    for (const text of [shown.top, ...Object.values(shown.readme)]) {
      ok(!text.includes(env.apikey) && !text.includes(env.secret), text)
    }
    ok(!shown.top.includes('username:') && !shown.top.includes('password:'), shown.top)
    ok(section(files.basic['README.md'], '## Quickstart').includes('\n' + said + '\n'))
    for (const t of TARGETS) {
      ok(shown.readme[t].includes(' ' + said + '\n'), t + ':\n' + shown.readme[t])
    }
  })

  test('a project\'s own sentence replaces the base wording', () => {
    const said = 'No call here needs the `username` and `password` options.'
    ok(section(files.worded['README.md'], '## Quickstart').includes('\n' + said + '\n'))
    for (const t of TARGETS) {
      ok(quickStarts(files.worded).readme[t].includes(' ' + said + '\n'), t)
    }
    strictEqual((files.worded['README.md'].match(SAID) ?? []).length, 0)
  })

  test('Basic where the project requires the credential: the user name and the password, and above ' +
    'the steps the variables to set first', () => {
    const env = fact(model.basicRequired.main[KIT], 'env')
    const shown = quickStarts(files.basicRequired)
    const first = 'Set the `' + env.apikey + '` and `' + env.secret + '` environment variables first: ' +
      'making a client without its credential fails with the code `auth_required`.'
    for (const [t, text] of Object.entries(shown.readme)) {
      ok(text.includes(env.apikey) && text.includes(env.secret), t + ':\n' + text)
      strictEqual((text.match(SAID) ?? []).length, 0, t)
      const at = text.indexOf(' ' + first + '\n')
      ok(-1 < at && at < text.indexOf('```'), t + ':\n' + text)
    }
    ok(shown.top.includes(env.apikey) && shown.top.includes(env.secret))
    const root = files.basicRequired['README.md']
    strictEqual((root.match(SAID) ?? []).length, 0)
    for (const heading of ['## Quickstart', '## Quickstart in other languages']) {
      ok(section(root, heading).startsWith(heading + '\n\n' + first + '\n\n### '), section(root, heading))
    }
  })

  // Sys.getenv raises Not_found, so no client is made for the constructor to refuse.
  test('ocaml passes an unset variable on to the constructor', () => {
    const root = subsection(files.basicRequired['README.md'], 'OCaml')
    const own = files.basicRequired['ocaml/README.md']
    for (const text of [root, quickStarts(files.basicRequired).readme.ocaml, section(own, '## How-to guides')]) {
      strictEqual((text.match(/Sys\.getenv_opt "DEMO_/g) ?? []).length, 2, text)
    }
    ok(!/Sys\.getenv "/.test(root + own), root + own)
  })

  // The API sets a cookie itself, and the secrets feature finds the credential.
  for (const [shape, why] of [['cookieRequired', 'the client does not take'],
    ['secretsRequired', 'the secrets feature, on by default, supplies'],
    ['stationRequired', 'the station feature, on by default, places']]) {
    test('a project that requires a credential ' + why + ': nothing to set first', () => {
      const quick = fact(model[shape].main[KIT], 'quick')
      deepStrictEqual([quick.top.before.text, quick.readme.before.text], ['', ''])
      deepStrictEqual(Object.keys(files[shape])
        .filter((path) => files[shape][path].includes('fails with the code `auth_required`')), [])
    })
  }

  test('a project that requires its credential and has the secrets feature off: the variables to set first', () => {
    const extra = BASIC_TEMPLATED + REQUIRED + secretsOn(false)
    const quick = fact(makeModel(['ts'], undefined, extra, ['test', 'secrets']).main[KIT], 'quick')
    ok(quick.top.before.text.startsWith('Set the `'), quick.top.before.text)
  })

  test('open reads and keyed writes: the root quick start reads without the key, and a ' +
    'target README, whose client also writes, shows it', () => {
    const quick = fact(model.writes.main[KIT], 'quick')
    deepStrictEqual(quick.top.calls.map((c: any) => c.op + ':' + c.credential), ['list:none', 'load:none'])
    deepStrictEqual([quick.top.key, quick.top.note, quick.readme.key, quick.readme.note],
      [false, '', true, ''])
    const env = fact(model.writes.main[KIT], 'env').apikey
    const shown = quickStarts(files.writes)
    ok(!shown.top.includes(env), shown.top)
    const placement = 'The client sends the API key in the `X-Key` header.'
    ok(!files.writes['README.md'].includes(placement))
    for (const t of TARGETS) {
      ok(shown.readme[t].includes(env), t + ':\n' + shown.readme[t])
      ok(shown.readme[t].includes(' ' + placement + '\n'), t)
    }
    strictEqual((files.writes['README.md'].match(SAID) ?? []).length, 0)
  })

  for (const shape of ['cookie', 'oauth']) {
    test(shape + ', whose credential the client does not take at construction: the key shows ' +
      'as before, though no call needs it, and no sentence', () => {
      const quick = fact(model[shape].main[KIT], 'quick')
      deepStrictEqual([quick.top.credential, quick.top.key, quick.top.note, quick.readme.key],
        ['none', true, '', true])
      const env = fact(model[shape].main[KIT], 'env').apikey
      const shown = quickStarts(files[shape])
      ok(shown.top.includes(env), shown.top)
      for (const t of TARGETS) {
        ok(shown.readme[t].includes(env), t + ':\n' + shown.readme[t])
      }
      strictEqual((files[shape]['README.md'].match(SAID) ?? []).length, 0)
    })
  }

  test('a nested load the root quick start makes needs the key: the root quick start shows it', () => {
    const quick = fact(model.nested.main[KIT], 'quick')
    deepStrictEqual(quick.top.calls.map((c: any) => c.entity + '.' + c.op + ':' + c.credential),
      ['planet.list:none', 'planet.load:none', 'satellite.load:required'])
    strictEqual(quick.top.key, true)
    ok(quickStarts(files.nested).top.includes(fact(model.nested.main[KIT], 'env').apikey))
  })
})



// A nested entity is one whose path needs a parent's id: a link by path
// parameter, held as a string or as a record of kind `param`.
describe('a quick start takes its nested entity from the links by path parameter', () => {
  const PLANET = '$.main.kit.entity.planet'
  const PARAM = { kind: 'param', entity: PLANET }
  const OTHERS = [
    { kind: 'segment', entity: PLANET },
    { kind: 'query', via: 'planet_id', entity: PLANET },
    { kind: 'body', via: 'planet_id', entity: PLANET },
    { kind: 'field', via: 'planet_id', entity: PLANET },
  ]

  type Run = { calls: string[], shown: { top: string, readme: Record<string, string> }, files: Record<string, string> }
  const run: Record<string, Run> = {}

  before(async () => {
    const make = async (ancestors?: any[]) => {
      const model = makeModel(TARGETS, undefined, NESTED, ['test'])
      if (null != ancestors) {
        model.main[KIT].entity.satellite.relations = { ancestors, area: '$.main.kit.area.core' }
        model.main[KIT].area = { core: { name: 'core', segment: 'core' } }
        applyFacts(model)
      }
      const calls = fact(model.main[KIT], 'quick').top.calls.map((c: any) => c.entity + '.' + c.op)
      const files = await generateFiles(model, docsRoot({ nodes: [] }))
      return { calls, shown: quickStarts(files), files }
    }
    run.plain = await make()
    run.typed = await make([[PARAM]])
    run.mixed = await make([[OTHERS[0]], [OTHERS[1], PARAM, OTHERS[2]], [OTHERS[3]]])
    run.others = await make(OTHERS.map((link) => [link]))
    run.unlinked = await make([])
  })

  // The root README's entity diagram is the one place that draws links of every kind.
  const DIAGRAM = /The semantic entities [^\n]*\n\n```mermaid\n[\s\S]*?\n```\n\n/
  const undrawn = (file: string, text: string) => 'README.md' === file ? text.replace(DIAGRAM, '') : text
  const moved = (a: Run, b: Run) => Object.keys(a.files)
    .filter((file) => undrawn(file, a.files[file]) !== undrawn(file, b.files[file]))
  const arrows = (r: Run) => r.files['README.md'].match(/^ {2}e_\w+ -- \w+ --> e_\w+$/gm) ?? []

  // go and js show a nested load in the root quick start alone.
  const ROOT_ONLY = ['go', 'js']

  test('the string form shows the nested load, in the root quick start and the tutorials', () => {
    deepStrictEqual(run.plain.calls, ['planet.list', 'planet.load', 'satellite.load'])
    deepStrictEqual(run.unlinked.calls, ['planet.list', 'planet.load'])
    ok(run.plain.shown.top !== run.unlinked.shown.top, 'the root quick start shows no nested load')
    deepStrictEqual(TARGETS.filter((t: string) =>
      run.plain.shown.readme[t] === run.unlinked.shown.readme[t]), ROOT_ONLY)
    deepStrictEqual(TARGETS.filter((t: string) =>
      !ROOT_ONLY.includes(t) && !/satellite/i.test(run.plain.shown.readme[t])), [])
  })

  for (const form of ['typed', 'mixed']) {
    test('a `param` record, ' + ('typed' === form ? 'alone' : 'among links of the other kinds') +
      ', writes every document as the string form does, but for the arrow the diagram draws', () => {
      deepStrictEqual(run[form].calls, run.plain.calls)
      deepStrictEqual(Object.keys(run[form].files), Object.keys(run.plain.files))
      deepStrictEqual(moved(run[form], run.plain), [])
      deepStrictEqual(arrows(run.plain), ['  e_planet -- param --> e_satellite'])
      deepStrictEqual(arrows(run[form]), ['typed' === form ?
        '  e_planet -- param --> e_satellite' : '  e_planet -- segment --> e_satellite'])
    })
  }

  test('links of the other kinds alone write every document as no link does, but for the diagram', () => {
    deepStrictEqual(run.others.calls, run.unlinked.calls)
    deepStrictEqual(Object.keys(run.others.files), Object.keys(run.unlinked.files))
    deepStrictEqual(moved(run.others, run.unlinked), [])
    deepStrictEqual(arrows(run.unlinked), [])
    deepStrictEqual(arrows(run.others), ['  e_planet -- segment --> e_satellite'])
  })
})



// Every call a quick start makes is one its scope's fact judges. The judged
// calls need no credential here and every other operation needs one, so the
// key is off; switching every other operation off must then leave the scope's
// quick starts as they were, or one of them makes a call the fact never judged.
describe('a quick start makes only the calls its scope judges', () => {
  const SCOPES = ['top', 'readme', 'data']
  const MODELS = DOC_MODELS.filter(([name]: [string, string | undefined]) =>
    ['singleton', 'nested', 'create-first'].includes(name))

  // The code a scope's quick starts show, by where it is shown: the prose may
  // list every operation. The root README's blocks go by their language tag.
  const blocks = (text: string): string[] => text.match(/```[a-z]*\n[\s\S]*?```/g) ?? []
  const shown = (files: Record<string, string>, scope: string): Record<string, string> => {
    const at: Record<string, string> = {}
    const add = (where: string, block: string) => { at[where] = (at[where] ?? '') + block + '\n' }
    if ('top' === scope) {
      for (const block of blocks(quickStarts(files).top)) add('README.md ' + block.slice(3, block.indexOf('\n')), block)
    }
    else if ('data' === scope) {
      // The notebook's code as it runs, and the README's first example: the
      // write either shows is a comment or sits under what it does not do.
      for (const cell of dataNotebook(files).cells.filter((c: any) => 'code' === c.cell_type)) {
        add('py-data notebook', cell.source.join('').split('\n').filter((l: string) => !/^\s*#/.test(l)).join('\n'))
      }
      add('py-data README', blocks(files['py-data/README.md'])[0])
    }
    else {
      for (const [t, text] of Object.entries(quickStarts(files).readme)) for (const block of blocks(text)) add(t, block)
    }
    return at
  }

  const ops = (model: any): string[] =>
    Object.entries(model.main[KIT].entity).filter(([, e]: [string, any]) => false !== e.active)
      .flatMap(([ename, e]: [string, any]) => Object.entries(e.op ?? {})
        .filter(([, op]: [string, any]) => null != op && false !== op.active)
        .map(([opname]) => ename + '.' + opname))

  const judged = (model: any, scope: string): string[] =>
    fact(applyFacts(model).main[KIT], 'quick')[scope].calls.map((c: any) => c.entity + '.' + c.op)

  // Generation changes the model it is given, so each run takes a copy.
  const without = (model: any, calls: string[]): any => {
    const copy = structuredClone(model)
    for (const call of calls) {
      const [ename, opname] = call.split('.')
      copy.main[KIT].entity[ename].op[opname].active = false
    }
    return copy
  }

  for (const [name, extra] of MODELS) {
    for (const scope of SCOPES) {
      test(name + ', ' + scope + ': no quick start calls an operation its fact does not judge', async () => {
        const model = makeModel('data' === scope ? ['py', 'py-data'] : TARGETS, undefined, extra, ['test'])
        const calls = judged(model, scope)
        saying(model, (entity, op) => calls.includes(entity + '.' + op) ? 'none' : 'required')
        strictEqual(fact(model.main[KIT], 'quick')[scope].key, false)
        const others = ops(model).filter((call) => !calls.includes(call))
        ok(0 < others.length, 'every operation is judged, so nothing is tested')

        const quickstarts = async (off: string[]) => {
          const copy = without(model, off)
          deepStrictEqual(judged(copy, scope), calls, 'switching operations off moved the judged calls')
          return shown(await generateFiles(copy, docsRoot({ nodes: [] })), scope)
        }
        const before = await quickstarts([])
        ok(0 < Object.keys(before).length, 'no quick start found, so nothing is tested')
        const after = await quickstarts(others)

        const moved = Object.keys(before).filter((at) => before[at] !== after[at])
        const blame: string[] = []
        for (const call of 0 < moved.length ? others : []) {
          const one = await quickstarts([call])
          blame.push(...moved.filter((at) => before[at] !== one[at]).map((at) => at + ' shows ' + call))
        }
        deepStrictEqual(blame.concat(moved.filter((at) => !blame.some((b) => b.startsWith(at + ' ')))
          .map((at) => at + ' changed with every other operation off')), [])
      })
    }
  }

  // A package with no table shows no call, so its credentials step serves
  // whatever the reader calls next: the fact judges every operation.
  test('no table, data: the fact judges every operation, and its key follows them', () => {
    const model = listsOff(makeModel(['py', 'py-data'], undefined, CRUD_MODEL + KEY_HEADER, ['test']))
    const every = ops(model).filter((call) => !call.endsWith('.list'))
    ok(0 < every.length, 'no operation left')
    deepStrictEqual([...judged(model, 'data')].sort(), [...every].sort())
    const decide = (cr: (entity: string, op: string) => string) => {
      const quick = fact(saying(model, cr).main[KIT], 'quick').data
      return [quick.key, quick.note]
    }
    deepStrictEqual(decide(() => 'optional'), [false, 'optional'])
    deepStrictEqual(decide(() => 'none'), [false, ''])
    for (const [one, note] of [['required', ''], ['unspecified', 'unspecified']]) {
      for (const call of every) {
        deepStrictEqual(decide((e, op) => call === e + '.' + op ? one : 'optional'), [true, note],
          call + ' ' + one)
      }
    }
  })
})


// py-data's notebook and README by the `data` scope: the placeholder key only
// where the facts show the key, and the sentence where they give one.
describe('py-data shows the key its first table needs', () => {
  const files: Record<string, Record<string, string>> = {}
  const env: Record<string, string> = {}

  before(async () => {
    const make = async (name: string, extra: string, cr: string) => {
      const model = saying(makeModel(['py', 'py-data'], undefined, CRUD_MODEL + KEY_HEADER + extra, ['test']),
        () => cr)
      env[name] = fact(model.main[KIT], 'env').apikey
      files[name] = await generateFiles(model, docsRoot({ nodes: [] }))
    }
    await make('needed', '', 'required')
    await make('optional', '', 'optional')
    await make('none', '', 'none')
    await make('requiredProject', REQUIRED, 'optional')

    const tableless = async (name: string, cr: (entity: string, op: string) => string) => {
      const model = saying(listsOff(makeModel(['py', 'py-data'], undefined, CRUD_MODEL + KEY_HEADER, ['test'])), cr)
      env[name] = fact(model.main[KIT], 'env').apikey
      files[name] = await generateFiles(model, docsRoot({ nodes: [] }))
    }
    await tableless('tablelessOptional', () => 'optional')
    await tableless('tablelessNeeded', (_e, op) => 'load' === op ? 'required' : 'optional')
  })

  const placeholder = (name: string) => `os.environ["${env[name]}"] = "your-api-key"`

  for (const name of ['needed', 'requiredProject', 'tablelessNeeded']) {
    test(name + ': the step sets the placeholder key, and the README shows how', () => {
      const step = credentialsStep(files[name])
      ok(null != step.code && step.code.includes(placeholder(name)), JSON.stringify(step))
      ok(step.prose.includes('the cell below covers both.'), step.prose)
      strictEqual((step.prose.match(SAID) ?? []).length, 0, step.prose)
      const readme = files[name]['py-data/README.md']
      ok(readme.includes(placeholder(name)), section(readme, '## Credentials'))
      strictEqual((readme.match(SAID) ?? []).length, 0)
      strictEqual('requiredProject' === name,
        step.prose.includes('This project requires the credential: without it, `data()` raises.'), step.prose)
    })
  }

  test('optional: no placeholder, and the sentence names the variable', () => {
    const step = credentialsStep(files.optional)
    const said = 'The calls shown here need no credential, though the API also accepts one, as the `' +
      env.optional + '` environment variable.'
    strictEqual(step.code, null, 'a code cell follows the credentials step')
    ok(step.prose.includes('\n' + said + '\n'), step.prose)
    ok(!step.prose.includes('the cell below'), step.prose)
    ok(!files.optional['py-data/notebooks/quickstart.ipynb'].includes('your-api-key'))
    const readme = files.optional['py-data/README.md']
    ok(!readme.includes('your-api-key'), section(readme, '## Credentials'))
    ok(section(readme, '## Credentials').includes(said), section(readme, '## Credentials'))
  })

  test('no table, every operation optional: no placeholder, and no sentence of calls it does not show', () => {
    ok(!files.tablelessOptional['py-data/notebooks/quickstart.ipynb'].includes('Load a table'),
      'the model has a table')
    const step = credentialsStep(files.tablelessOptional)
    strictEqual(step.code, null, 'a code cell follows the credentials step')
    strictEqual((step.prose.match(SAID) ?? []).length, 0, step.prose)
    ok(step.prose.includes('`' + env.tablelessOptional + '`'), step.prose)
    ok(!files.tablelessOptional['py-data/notebooks/quickstart.ipynb'].includes('your-api-key'))
    const readme = files.tablelessOptional['py-data/README.md']
    ok(!readme.includes('your-api-key'), section(readme, '## Credentials'))
    strictEqual((readme.match(SAID) ?? []).length, 0)
  })

  test('none: no placeholder and no sentence', () => {
    const step = credentialsStep(files.none)
    strictEqual(step.code, null, 'a code cell follows the credentials step')
    strictEqual((step.prose.match(SAID) ?? []).length, 0, step.prose)
    ok(!files.none['py-data/notebooks/quickstart.ipynb'].includes('your-api-key'))
    const readme = files.none['py-data/README.md']
    ok(!readme.includes('your-api-key'), section(readme, '## Credentials'))
    strictEqual((readme.match(SAID) ?? []).length, 0)
  })
})
