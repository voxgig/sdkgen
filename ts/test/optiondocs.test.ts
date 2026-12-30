
import { test, describe } from 'node:test'
import { ok, strictEqual, deepStrictEqual } from 'node:assert'

import { Jostraca, Project, Folder, File } from 'jostraca'
import { memfs } from 'memfs'

import { ReadmeRefOptions, optionDocs, applyFacts, fact } from '../dist/sdkgen.js'

import { KIT, makeModel, BASIC_TEMPLATED, BASIC_QUERY } from './generateharness'


const BT = String.fromCharCode(96)
const S = (name: string) => `'${BT}$${name}${BT}'`

const BEARER = "main: kit: config: auth: { active: true, prefix: 'Bearer', in: 'header', name: 'Authorization' }"

// Options this suite declares in its own model alone: a block, a union with a
// map member, a described row and a credential.
const PROBE = `
main: kit: option: {
  'probe.depth': { default: 2, desc: 'How deep the probe goes.' }
  'probe.label': default: 'x'
  'probe.mode': type: [${S('NOF')}, { min: 1 }, ${S('STRING')}, { ${S('CHILD')}: ${S('NUMBER')} }]
  'probe.token': { default: 'not-printed-1', secret: true, desc: 'A credential the probe sends.' }
}
`

const CREDENTIALS = ['apikey', 'token', 'username', 'password', 'key.id', 'key.secret']


async function render(model: any, omit?: string[]): Promise<string> {
  const quiet: any = { info() {}, debug() {}, warn() {}, error() {}, trace() {}, fatal() {} }
  quiet.child = () => quiet
  const { fs, vol } = memfs({})
  await Jostraca().generate({ fs: () => fs, folder: '/x', model, log: quiet }, () => {
    Project({ folder: 'p' }, () => Folder({ name: 'd' }, () => File({ name: 'out.md' }, () => {
      ReadmeRefOptions({ target: { name: 'ts' }, omit })
    })))
  })
  const json: any = vol.toJSON()
  const file = Object.keys(json).find((k: string) => k.endsWith('out.md'))
  return null == file ? '' : String(json[file] ?? '')
}


// The table's rows by option name: type, default and description cells.
function table(out: string): Record<string, string[]> {
  const head = '| Option | Type | Default | Description |'
  const at = out.indexOf(head)
  ok(-1 < at, 'no options table:\n' + out)
  const lines = out.slice(at).split('\n')
  strictEqual(lines[1], '| --- | --- | --- | --- |')
  const rows: Record<string, string[]> = {}
  for (const line of lines.slice(2)) {
    if (!line.startsWith('|')) break
    const cells = line.split(/(?<!\\)\|/).slice(1, -1).map((c: string) => c.trim())
    strictEqual(cells.length, 4, 'a row of other than four cells: ' + line)
    ok(/^`[^`]+`$/.test(cells[0]), 'an option name outside a code span: ' + line)
    rows[cells[0].slice(1, -1)] = cells.slice(1)
  }
  return rows
}


describe('client options table', () => {

  test('every option of the assembled spec is a row, a block by its dotted members', async () => {
    const model = makeModel(['ts'], undefined, BASIC_TEMPLATED + PROBE)
    const rows = table(await render(model))
    const names = Object.keys(rows)

    deepStrictEqual(rows['probe.depth'], ['number', '`2`', 'How deep the probe goes.'])
    deepStrictEqual(rows['probe.label'], ['string', "`'x'`", ''])
    deepStrictEqual(rows['probe.mode'], ['string \\| map', 'none', ''])
    for (const block of ['probe', 'clean', 'allow', 'tls', 'system', 'test', 'path', 'limit', 'server']) {
      ok(!names.includes(block), block + ' is a row, not a block of rows')
    }
    for (const leaf of ['auth.prefix', 'auth.active', 'clean.mask', 'allow.op', 'tls.ca', 'system.fetch',
      'test.active', 'server.name', 'path.prefix', 'limit.buffer']) {
      ok(names.includes(leaf), leaf + ' has no row')
    }

    // A map the caller keys is one row, whatever it holds.
    for (const open of ['headers', 'server.variable', 'feature', 'utility']) {
      ok(names.includes(open), open + ' has no row')
      ok(!names.some((n: string) => n.startsWith(open + '.')), open + ' is expanded')
    }
    strictEqual(rows.feature[0], 'map')
    strictEqual(rows['allow.method'][0], 'list')
    strictEqual(rows['clean.hint'][0], 'integer')

    // A retired or moved option has no row.
    for (const gone of ['entity', 'test.entity', 'auth.basic', 'auth.in', 'prefix', 'suffix',
      'maxBuffer', 'server', 'apikey', 'secret']) {
      ok(!names.includes(gone), gone + ' has a row')
    }

    deepStrictEqual(names.filter((n: string) => n.startsWith('auth')),
      ['auth', 'auth.active', 'auth.name', 'auth.prefix'])
    ok(names.indexOf('password') < names.indexOf('auth') &&
      names.indexOf('auth.prefix') < names.indexOf('base'), 'rows out of group order')
  })


  // The block a reader switches the credential off in has a row of its own,
  // ahead of its members.
  test('a block a record describes is a row too, with its members\' defaults as its own', async () => {
    const rows = table(await render(makeModel(['ts'], undefined, BASIC_TEMPLATED)))
    deepStrictEqual(rows.auth, ['map', "`{active: true, name: '', prefix: 'Basic', scheme: ''}`",
      'How the client sends its credential, set key by key in the rows that follow it.'])

    const described = table(await render(makeModel(['ts'], undefined,
      PROBE + "main: kit: option: probe: { type: {}, desc: 'The probe.' }")))
    deepStrictEqual(described.probe, ['map', "`{depth: 2, label: 'x'}`", 'The probe.'])
    ok(described['probe.depth'], 'a described block lost its members')
  })

  // A client is refused without its credential only in a project that requires it.
  test('the auth.active row says a client is created without a credential only where one is required', async () => {
    const plain = table(await render(makeModel(['ts'], undefined, BASIC_TEMPLATED)))
    strictEqual(plain['auth.active'][2], 'Whether the client sends its credential. False sends none, ' +
      'even where one is set.')

    const required = table(await render(makeModel(['ts'], undefined,
      BASIC_TEMPLATED + 'main: kit: config: auth: required: true\n')))
    strictEqual(required['auth.active'][2], 'Whether the client sends its credential. False sends none, ' +
      'so a client that calls only endpoints needing none is created without one.')
    strictEqual(fact(makeModel(['ts'], undefined, BASIC_TEMPLATED).main[KIT], 'optdoc')['auth.active'].required,
      undefined, 'the required text is left beside the desc')
  })

  test('a default is the project configuration where it sets one, else the schema\'s', async () => {
    const model = makeModel(['ts'], undefined, BASIC_TEMPLATED)
    const out = await render(model)
    const rows = table(out)

    strictEqual(rows.base[1], "`'https://{tenant}.example.test/{region}'`")
    ok(!out.includes('localhost:8000'), 'the schema\'s base shows through the configuration\'s')
    strictEqual(rows['auth.prefix'][1], "`'Basic'`")
    strictEqual(rows['auth.active'][1], '`true`')
    strictEqual(rows['server.variable'][1], "`{tenant: '', region: 'eu'}`")
    strictEqual(rows.headers[1], "`{content-type: 'application/json'}`")

    strictEqual(rows['clean.mask'][1], "`'[redacted]'`")
    strictEqual(rows['test.active'][1], '`false`')
    strictEqual(rows.extend[1], 'none')

    // A record typed apart from its default shows the default.
    strictEqual(rows['allow.method'][1], "`['GET', 'PUT', 'POST', 'PATCH', 'DELETE', 'OPTIONS']`")
    strictEqual(rows['clean.values'][1], '`[]`')
    strictEqual(rows['clean.min'][1], '`4`')

    const token = table(await render(makeModel(['ts'], undefined,
      BEARER.replace("'Bearer'", "'Token'"))))
    strictEqual(token['auth.prefix'][1], "`'Token'`")
    strictEqual(token['auth.active'][1], '`true`')
  })

  test('a moved option keeps the project configuration as its default', async () => {
    const moves: Record<string, string> = {
      base: 'endpoint.base', headers: 'request.headers', 'server.variable': 'endpoint.vars', auth: 'security',
      'auth.active': 'security.active', 'auth.name': 'security.name', 'auth.prefix': 'security.prefix',
      'auth.scheme': 'security.scheme',
    }
    const named = BASIC_TEMPLATED.replace("name: 'Authorization'", "name: 'X-Key'")
    const rows = table(await render(makeModel(['ts'], undefined, named)))
    const moved = table(await render(makeModel(['ts'], undefined, named + 'main: kit: option: {\n' +
      Object.entries(moves).map(([id, path]) => `  '${id}': path: '${path}'\n`).join('') + '}\n')))
    for (const [id, path] of Object.entries(moves).filter(([id]) => null != rows[id])) {
      deepStrictEqual(moved[path], rows[id], path)
    }
    deepStrictEqual([moved['endpoint.base'][1], moved['security.name'][1]],
      ["`'https://{tenant}.example.test/{region}'`", "`'X-Key'`"])
  })

  test('a credential\'s default is never printed', async () => {
    const out = await render(makeModel(['ts'], undefined, BASIC_TEMPLATED + PROBE))
    const rows = table(out)
    deepStrictEqual(rows['probe.token'], ['string', 'none', 'A credential the probe sends.'])
    ok(!out.includes('not-printed-1'), 'a credential default is printed')
    strictEqual(rows.username[1], 'none')
    strictEqual(rows.password[1], 'none')
    ok(out.includes('A credential\'s default is never printed.'))

    const open = await render(makeModel(['ts']))
    ok(!open.includes('credential\'s default'), 'the credential rule is stated with no credential listed')
  })

  test('a credential and its placement are listed only where the client takes one', async () => {
    const listed = async (extra: string) => Object.keys(table(await render(makeModel(['ts'], undefined, extra))))
      .filter((n: string) => [...CREDENTIALS, 'auth'].includes(n) || n.startsWith('auth.'))

    deepStrictEqual(await listed(''), [])
    deepStrictEqual(await listed(BEARER),
      ['token', 'auth', 'auth.active', 'auth.name', 'auth.prefix'])
    deepStrictEqual(await listed(BASIC_TEMPLATED),
      ['password', 'username', 'auth', 'auth.active', 'auth.name', 'auth.prefix'])
    // Basic placed outside the header sends its one credential as a key.
    deepStrictEqual(await listed(BASIC_QUERY),
      ['apikey', 'auth', 'auth.active', 'auth.name', 'auth.prefix'])
  })

  test('a target leaves out what it names, a block with all its members', async () => {
    const model = makeModel(['ts'], undefined, BASIC_TEMPLATED)
    const names = Object.keys(table(await render(model, ['extend', 'utility', 'clean'])))
    ok(!names.includes('extend') && !names.includes('utility'))
    ok(!names.some((n: string) => n.startsWith('clean')))
    ok(names.includes('base'))
    deepStrictEqual(optionDocs(model, ['extend', 'utility', 'clean']).map((o: any) => o.name), names)
  })

  test('a default is escaped for its cell', async () => {
    const rows = table(await render(makeModel(['ts'], undefined,
      "main: kit: config: headers: { 'x-sep': 'a|b' }")))
    strictEqual(rows.headers[1], "`{content-type: 'application/json', x-sep: 'a\\|b'}`")
  })

  test('with no option to list there is no section and no table', async () => {
    const bare = applyFacts({ name: 'demo', main: { [KIT]: { feature: {} } } })
    deepStrictEqual(fact(bare.main[KIT], 'optdoc'), {})
    strictEqual(await render(bare), '')

    const model = makeModel(['ts'])
    const all = Object.values(fact(model.main[KIT], 'optdoc')).map((row: any) => row.id)
    strictEqual(await render(model, all), '')
  })

  // A record's group places its row: the concerns in their order, then any
  // other group by name, then rows with none; by name within each.
  test('the rows run by group, and a target leaves out an option by its id', async () => {
    const model = makeModel(['ts'], undefined, BASIC_TEMPLATED + PROBE +
      "main: kit: option: 'path.suffix': group: 'zone'\n")
    const docs = optionDocs(model)
    const groups = docs.map((o: any) => o.group)
    deepStrictEqual([...new Set(groups)], ['credential', 'auth', 'endpoint', 'request', 'transport',
      'policy', 'redaction', 'extension', 'zone', ''])
    for (const group of new Set(groups)) {
      const names = docs.filter((o: any) => group === o.group).map((o: any) => o.name)
      deepStrictEqual(names, [...names].sort(), group + ' is out of name order')
    }
    strictEqual(docs.find((o: any) => 'path.suffix' === o.name)?.group, 'zone')

    const moved = makeModel(['ts'], undefined, BASIC_TEMPLATED +
      "main: kit: option: utility: path: 'seam.utility'\n")
    const names = Object.keys(table(await render(moved, ['extend', 'utility'])))
    ok(!names.includes('seam.utility') && !names.includes('utility'), names.join())
    ok(Object.keys(table(await render(moved))).includes('seam.utility'))
  })

  // The text guard reads the model through a proxy that wraps each value it
  // returns; a pass that wrote back what it read would nest the proxy.
  test('the fact pass completes over a model read through a wrapping proxy', () => {
    const model = makeModel(['ts'], undefined, BASIC_TEMPLATED)
    const cache = new WeakMap<object, any>()
    const wrap = (obj: any): any => {
      if (null == obj || 'object' !== typeof obj) return obj
      if (!cache.has(obj)) {
        cache.set(obj, new Proxy(obj, { get: (t: any, p: any, r: any) => wrap(Reflect.get(t, p, r)) }))
      }
      return cache.get(obj)
    }
    applyFacts(wrap(model))
    deepStrictEqual(optionDocs(model).map((o: any) => o.name), Object.keys(fact(model.main[KIT], 'optdoc'))
      .filter((name: string) => fact(model.main[KIT], 'optdoc')[name].listed))
  })

  test('each row escapes its type, default and description beside its fact', () => {
    const rows = fact(makeModel(['ts'], undefined, BASIC_TEMPLATED).main[KIT], 'optdoc')
    strictEqual(rows['limit.buffer'].type.cell, 'number \\| nil')
    strictEqual(rows['limit.buffer'].value, undefined)
    strictEqual(rows.password.value, undefined)
    strictEqual(rows.password.credential, true)
    strictEqual(rows.base.value.codecell, "`'https://{tenant}.example.test/{region}'`")
    ok(rows['allow.op'].desc.cell.includes('`<entity>.<op>`'))
  })
})
