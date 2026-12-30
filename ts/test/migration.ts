/* Copyright (c) 2026 Voxgig Ltd, MIT License */

// Each option key that moves, takes another type or retires at sdkgen 5, read
// from a model that uses every record, and the reference page listing them.

import Fs from 'node:fs'
import Path from 'node:path'

import { fact } from '../dist/sdkgen.js'
import { EXCHANGE_IDS, KIND_SLOTS, STATIC_KINDS } from '../dist/helpers/credential'
import { optionTable } from '../dist/helpers/optspec'
import { makeModel, SCAFFOLD } from './generateharness'


const PAGE = Path.resolve(__dirname, '..', '..', 'docs', 'reference', 'option-migration.md')

const MIGRATION_FEATURES = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
  .filter((f: string) => f.endsWith('.aontu') && 'feature-index.aontu' !== f)
  .map((f: string) => f.replace(/\.aontu$/, ''))

// A scheme of every kind but the API key, so `apikey` is a key that moved and
// every credential record is in the table.
const MIGRATION_MODEL = `
main: kit: info: security: {
  scheme: 'bearerAuth', type: 'http', in: 'header', name: 'Authorization', prefix: 'Bearer'
  alternatives: [
    [ { scheme: 'basicAuth', type: 'http', in: 'header', name: 'Authorization', prefix: 'Basic' } ]
    [ {
      scheme: 'signed', type: 'hmac'
      hmac: {
        header: 'authorization'
        value: 'Hmac id="{id}", nonce="{nonce}", timestamp="{timestamp}", response="{signature}"'
        sign: '{method} {path}\\n{nonce}\\n{timestamp}\\n\\n{bodyhash}'
        digest: 'sha256', key: 'utf8', output: 'hex'
        body: { digest: 'sha256', output: 'hex' }
        nonce: { bytes: 32, output: 'hex' }
        time: 'unix', path: 'path'
      }
    } ]
  ]
}
main: kit: info: servers: [
  { url: 'https://api.example.test', name: 'prod' }
  { url: 'https://{tenant}.example.test', name: 'tenant', variables: { tenant: { default: 'acme' } } }
]
main: kit: feature: secrets: { active: true plugin: vault: active: true }
main: kit: config: auth: active: true
`

// The SDKs a credential no scheme reads is refused in, each given each key:
// one whose API declares no scheme, and one whose HTTP Basic options take
// `apikey` and `secret` over, so it refuses those as moved.
const UNUSED_SDKS: Record<string, string> = {
  'no scheme': '',
  'an HTTP Basic scheme': `
main: kit: info: security: {
  scheme: 'basicAuth', type: 'http', in: 'header', name: 'Authorization', prefix: 'Basic'
}
main: kit: config: auth: active: true
`,
}

// The keys of 4.x, and one of 5.0.0 that neither SDK reads.
const UNUSED_KEYS = ['apikey', 'secret', 'token']

const KIND_WHERE: Record<string, string> = {
  bearer: 'a bearer scheme',
  basic: 'an HTTP Basic scheme',
  hmac: 'an HMAC scheme',
}

const KIND_NAMES: Record<string, string> = {
  string: 'a string', map: 'a map', list: 'a list', number: 'a number', boolean: 'a boolean',
  null: '`null`',
}


type Moved = { from: string, kind: string, to: string, where: string, value: string }
type Retyped = { key: string, was: string, form: string, text: string }
type Retired = { key: string, reason: string }
type Migration = { moved: Moved[], retyped: Retyped[], retired: Retired[] }
type MigrationCase = { name: string, opts: any, code?: string, at?: string, text?: string }


// The static kinds alone: an exchange kind reads its records where secrets refreshes a token.
const ROLE_KIND = new Map<string, string>(STATIC_KINDS
  .flatMap((kind) => KIND_SLOTS[kind].map(([, id]) => [id, kind] as [string, string])))


function migrationModel(target: string): any {
  return makeModel([target], undefined, MIGRATION_MODEL, MIGRATION_FEATURES)
}


function compare(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0
}


// The kind of value a client option takes, as a sample of it is built.
function valueKind(rec: any, entry: any): string {
  const dflt = undefined !== entry.default ? entry.default : rec.default
  const type = rec.type
  if ('`$FUNCTION`' === type) return 'function'
  if (Array.isArray(dflt) || (Array.isArray(type) && '`$CHILD`' === type[0])) return 'list'
  if (null != type && 'object' === typeof type && !Array.isArray(type)) return 'map'
  if ('number' === typeof dflt || /\$(NUMBER|INTEGER)/.test(JSON.stringify(type ?? ''))) {
    return 'number'
  }
  if ('boolean' === typeof dflt || '`$BOOLEAN`' === type) return 'boolean'
  return 'string'
}


function migration(target: string = 'ts'): Migration {
  const model = migrationModel(target)
  const records = fact(model.main.kit, 'option') as Record<string, any>
  const moved: Moved[] = []
  const retyped: Retyped[] = []
  const retired: Retired[] = []

  for (const entry of optionTable(model, target)) {
    const rec = records[entry.id]
    const kind = ROLE_KIND.get(entry.id)
    const where = null != kind ? KIND_WHERE[kind] ?? '' :
      EXCHANGE_IDS.includes(entry.id) ? 'the `secrets` feature' : ''
    for (const from of entry.active ? entry.was : []) {
      moved.push({ from, kind: '', to: entry.path, where, value: valueKind(rec, entry) })
    }
    const earlier = entry.earlier
    if ('option_moved' === earlier?.code) {
      moved.push({ from: earlier.at, kind: earlier.from, to: entry.path, where,
        value: earlier.from })
    }
    else if ('option_retyped' === earlier?.code) {
      retyped.push({ key: earlier.at, was: rec.retyped.was, form: rec.retyped.form,
        text: earlier.text })
    }
    if (null != entry.retired) {
      retired.push({ key: entry.path, reason: entry.retired })
    }
  }

  moved.sort((a, b) => compare(a.from, b.from) || compare(a.kind, b.kind) || compare(a.to, b.to))
  retyped.sort((a, b) => compare(a.key, b.key))
  retired.sort((a, b) => compare(a.key, b.key))
  return { moved, retyped, retired }
}


// Where an option set at `from` is set now, as the refusal names it.
function movedTo(rows: Moved[], row: Moved): string {
  return rows.filter((r) => r.from === row.from && r.kind === row.kind)
    .map((r) => r.to).sort().join(' or ')
}


function code(text: string): string {
  return '`' + text + '`'
}


function movedRows(rows: Moved[], where: boolean): string[] {
  const old = (r: Moved) => code(r.from) + ('' === r.kind ? '' : ', ' + KIND_NAMES[r.kind])
  return where ? [
    '| Key before 5.0.0 | Key in 5.0.0 | Where |',
    '| --- | --- | --- |',
    ...rows.map((r) => '| ' + old(r) + ' | ' + code(r.to) + ' | ' +
      ('' === r.where ? 'every SDK' : 'an SDK with ' + r.where) + ' |'),
  ] : [
    '| Key before 5.0.0 | Key in 5.0.0 |',
    '| --- | --- |',
    ...rows.map((r) => '| ' + old(r) + ' | ' + code(r.to) + ' |'),
  ]
}


function migrationPage(m: Migration): string {
  const client = m.moved.filter((r) => !r.to.startsWith('feature.'))
  const feature = m.moved.filter((r) => r.to.startsWith('feature.'))
  return [
    '# Option keys that 5.0.0 moves, retypes and retires',
    '',
    'This page lists each client and feature option whose key or type 5.0.0',
    'changes, and each option it retires. From 5.0.0 an option sits at its id',
    'unless a project moves it, and the constructor of a generated SDK refuses',
    'an option set where an earlier release took it, before it validates',
    'anything, naming the key to set now. The page is generated from the',
    'option records of the base model and the bundled features, which are',
    'what a constructor refuses by.',
    '',
    'A generated SDK raises each refusal as an error of its own, which carries',
    'the code. `ts/test/generatedcompile.test.ts` tries each key on this page',
    'against a client of every SDK target it has a migration probe for, and',
    'requires the refusal the page names. `ts/test/migration.test.ts` fails',
    'while this page differs from the records, and `npm run migration-update`,',
    'run in `ts/`, rewrites it.',
    '',
    '## How a refusal reads',
    '',
    '| Code | Raised for | Message, after the SDK\'s name |',
    '| --- | --- | --- |',
    '| `option_moved` | an option set at a key it has left | `the <key> option has moved: set <new key> instead` |',
    '| `option_retyped` | a value of the type an option had | `the <key> option is <kind> now: pass <new form> in place of <old form>` |',
    '| `option_retired` | a retired option | `the <key> option is retired: <reason>` |',
    '| `option_unused` | a credential option no scheme of the SDK reads | `the <key> option is not used: <reason>` |',
    '',
    'Where several options take over one key, the message names each of them,',
    'joined by `or`. An SDK refuses a key only where none of its own options',
    'uses it, so an SDK whose API declares an API key scheme keeps `apikey` as',
    'its credential. Given several such keys, a constructor refuses the deepest,',
    'and of keys as deep, the first in its option table.',
    '',
    '## Credential options an SDK does not use',
    '',
    'An SDK takes the credential options its API\'s schemes read. Any other',
    'credential key, of 4.x or of 5.0.0, is refused with `option_unused`,',
    'whose reason says why:',
    '',
    '| The SDK | Reason |',
    '| --- | --- |',
    '| Its API declares no scheme, and its project configures none | `this API declares no credential` |',
    '| Its project switches auth off | `this SDK sends no credential` |',
    '| Its API\'s schemes read other options | `this API\'s credential is set with the apikey option`, naming each option they read |',
    '',
    'A key that one of the SDK\'s own options took over is refused as moved',
    'instead: under an HTTP Basic scheme, `apikey` is refused with',
    '`option_moved`, naming `username`.',
    '',
    '## Client options',
    '',
    ...movedRows(client, true),
    '',
    'An API that declares more than one scheme of a kind gives each scheme an',
    'option of its own, named for the scheme: its name, or its name and the',
    'slot where the kind takes a pair, such as `<scheme>.user`. The keys',
    '`apikey` and `secret` move to those.',
    '',
    '## Feature options',
    '',
    'A feature\'s source reads the keys it always read. The key a caller sets',
    'is what moves.',
    '',
    ...movedRows(feature, false),
    '',
    '## Options with a new type',
    '',
    '| Option | Value before 5.0.0 | Value in 5.0.0 |',
    '| --- | --- | --- |',
    ...m.retyped.map((r) => '| ' + code(r.key) + ' | ' + code(r.was) + ' | ' + code(r.form) + ' |'),
    '',
    '## Retired options',
    '',
    '| Option | Why it is retired |',
    '| --- | --- |',
    ...m.retired.map((r) => '| ' + code(r.key) + ' | ' + r.reason + ' |'),
    '',
    '## Related',
    '',
    '- [Upgrade the generator in a project](../how-to/upgrade-the-generator.md#upgrade-to-500)',
    '- [Model schema](./model.md)',
    '- [The feature catalogue](./features.md)',
    '',
  ].join('\n')
}


// Each case's options build one client, and the line it prints is what the
// constructor raised, or that it made the client.
const MIGRATION_PROBE = `const Fs = require('node:fs')
const { SDK } = require('SDK_MODULE')

const live = (v) => '#FN' === v ? () => null : Array.isArray(v) ? v.map(live) :
  null != v && 'object' === typeof v ?
    Object.fromEntries(Object.entries(v).map(([k, x]) => [k, live(x)])) : v

for (const c of JSON.parse(Fs.readFileSync('migration-cases.json', 'utf8'))) {
  let out
  try {
    new SDK(live(c.opts))
    out = { name: c.name, made: true }
  }
  catch (err) {
    out = { name: c.name, code: err.code ?? null, message: String(err.message) }
  }
  console.log('migration ' + JSON.stringify(out))
}
`

// A value of each kind a sample option takes; '#FN' is a function in the probe.
// The string names a server of the model, so a client takes it as `server.name`.
const MIGRATION_SAMPLE: Record<string, any> = {
  string: 'prod', number: 1, boolean: true, list: ['sample'], map: { sample: 'sample' },
  function: '#FN',
}

function placed(path: string, value: any): any {
  return path.split('.').reduceRight((inner: any, key: string) => ({ [key]: inner }), value)
}

// A feature option set in the array form of `feature`.
function listed(path: string, value: any): any {
  const [, name, ...rest] = path.split('.')
  return { feature: [{ name, ...placed(rest.join('.'), value) }] }
}

// A literal as the option records write one: a string, a number, a list or a map.
function literal(text: string): any {
  return Function('"use strict"; return (' + text + ')')()
}

function migrationCases(m: Migration, group: string): MigrationCase[] {
  if ('moved' === group) {
    const seen = new Set<string>()
    return m.moved.flatMap((row) => {
      const control = { name: 'set ' + row.to, opts: placed(row.to, MIGRATION_SAMPLE[row.value]) }
      const key = row.from + '/' + row.kind
      if (seen.has(key)) return [control]
      seen.add(key)
      const value = MIGRATION_SAMPLE[row.value]
      const refused = { code: 'option_moved', at: row.from,
        text: 'has moved: set ' + movedTo(m.moved, row) + ' instead' }
      return [
        { name: 'set ' + row.from + ('' === row.kind ? '' : ' to ' + row.kind), ...refused,
          opts: placed(row.from, value) },
        ...(row.from.startsWith('feature.') ?
          [{ name: 'list ' + row.from, ...refused, opts: listed(row.from, value) }] : []),
        control,
      ]
    })
  }
  if ('retyped' === group) {
    return m.retyped.flatMap((row) => [
      { name: 'pass ' + row.key + ' ' + row.was, code: 'option_retyped', at: row.key,
        text: row.text, opts: placed(row.key, literal(row.was)) },
      { name: 'pass ' + row.key + ' ' + row.form, opts: placed(row.key, literal(row.form)) },
    ])
  }
  return m.retired.map((row) => ({ name: 'set ' + row.key, code: 'option_retired', at: row.key,
    text: 'is retired: ' + row.reason, opts: placed(row.key, true) }))
}

// Each key alone, as the SDK's own table refuses it: as moved where one of its
// options took the key over, as not used where a credential no scheme reads
// lists it, else not at all; and a client given no credential.
function unusedCases(target: string, sdk: string): MigrationCase[] {
  const table = optionTable(makeModel([target], undefined, UNUSED_SDKS[sdk]), target)
  return [{ name: 'set no credential', opts: {} }, ...UNUSED_KEYS.map((key): MigrationCase => {
    const name = 'set ' + key
    const opts = placed(key, 'k1')
    const to = table.filter((e) => e.active && e.was.includes(key)).map((e) => e.path).sort()
    if (0 < to.length) {
      return { name, code: 'option_moved', at: key, text: 'has moved: set ' + to.join(' or ') +
        ' instead', opts }
    }
    const unused = table.find((e) => null != e.unused && (key === e.path || e.was.includes(key)))
    return null == unused ? { name, opts } :
      { name, code: 'option_unused', at: key, text: 'is not used: ' + unused.unused, opts }
  })]
}

// What the probe printed against what each case asks: '' where they agree.
function migrationFailures(cases: MigrationCase[], out: string): string[] {
  const got = new Map(out.split('\n').filter((line) => line.startsWith('migration '))
    .map((line) => JSON.parse(line.slice('migration '.length)))
    .map((r: any) => [r.name, r]))
  return cases.map((c) => {
    const r = got.get(c.name)
    if (null == r) {
      return c.name + ': the probe printed nothing'
    }
    if (null == c.code) {
      return true === r.made ? '' : c.name + ': wanted a client, got ' + r.code + ': ' + r.message
    }
    const words = ': the ' + c.at + ' option ' + c.text
    return c.code === r.code && String(r.message).endsWith(words) ? '' :
      c.name + ': wanted ' + c.code + ' ending "' + words + '", got ' +
      (true === r.made ? 'a client' : r.code + ': ' + r.message)
  }).filter((f) => '' !== f)
}


export {
  MIGRATION_FEATURES,
  MIGRATION_MODEL,
  MIGRATION_PROBE,
  PAGE,
  UNUSED_KEYS,
  UNUSED_SDKS,
  migration,
  migrationCases,
  migrationFailures,
  migrationModel,
  migrationPage,
  movedTo,
  unusedCases,
}

export type {
  Migration,
  MigrationCase,
  Moved,
  Retired,
  Retyped,
}
