'use strict'

const { test } = require('node:test')
const assert = require('node:assert/strict')
const Fs = require('node:fs')
const Os = require('node:os')
const Path = require('node:path')
const Child = require('node:child_process')

const shapes = require('./auth-shapes.cjs')

const SCRIPT = Path.join(__dirname, 'auth-shapes.cjs')

const run = (...args) => Child.spawnSync(process.execPath, [SCRIPT, ...args], { encoding: 'utf8' })

const op = (security) => (undefined === security ? {} : { security })

const oas3 = (schemes, paths, security) => ({
  openapi: '3.0.0',
  components: { securitySchemes: schemes },
  ...(undefined === security ? {} : { security }),
  paths,
})

const KEY = { key: { type: 'apiKey', in: 'header', name: 'X-Key' } }

const row = (input) => {
  const r = shapes.classify({ slug: 'x', ...input })
  return [r.kind, r.scheme, r.shape, r.ops, r.required, r.open]
}


test('the definition-wide security applies to every operation that sets none', () => {
  const def = oas3(KEY, { '/a': { get: op(), post: op() } }, [{ key: [] }])
  assert.deepEqual(row({ def }), ['static', 'apikey/header', 'all', 2, 2, 0])
})


test("an operation's own security overrides the definition's", () => {
  const def = oas3(KEY, {
    '/a': { get: op([]), post: op() },
    '/b': { put: op([{ key: [] }]) },
  }, [{ key: [] }])
  assert.deepEqual(row({ def }), ['static', 'apikey/header', 'some', 3, 2, 1])

  const nothingGlobal = oas3(KEY, { '/a': { get: op([{ key: [] }]), post: op() } })
  assert.deepEqual(row({ def: nothingGlobal }), ['static', 'apikey/header', 'some', 2, 1, 1])
})


test('an empty {} alternative leaves the operation open', () => {
  const def = oas3(KEY, { '/a': { get: op([{ key: [] }, {}]), post: op() } }, [{}, { key: [] }])
  assert.deepEqual(row({ def }), ['static', 'apikey/header', 'none-required', 2, 0, 2])
})


test('a declared scheme no operation lists requires nothing', () => {
  const def = oas3(KEY, { '/a': { get: op(), delete: op() }, '/b': { head: op() } })
  assert.deepEqual(row({ def }), ['static', 'apikey/header', 'none-required', 3, 0, 3])
})


test('Swagger 2 securityDefinitions are read as OpenAPI 3 schemes are', () => {
  const def = {
    swagger: '2.0',
    securityDefinitions: { basic: { type: 'basic' } },
    security: [{ basic: [] }],
    paths: { '/a': { get: op(), patch: op([]) } },
  }
  assert.deepEqual(row({ def }), ['static', 'basic/header', 'some', 2, 1, 1])
})


test('a cookie key, oauth2 and openIdConnect are declared but not static', () => {
  const paths = { '/a': { get: op() } }
  const cookie = oas3({ c: { type: 'apiKey', in: 'cookie', name: 's' } }, paths, [{ c: [] }])
  const oauth = oas3({ o: { type: 'oauth2', flows: {} } }, paths, [{ o: [] }])
  const oidc = oas3({ o: { type: 'openIdConnect', openIdConnectUrl: 'u' } }, paths, [{ o: [] }])
  assert.deepEqual(row({ def: cookie }), ['other', 'apikey/cookie', '', 1, 1, 0])
  assert.deepEqual(row({ def: oauth }), ['other', 'oauth2/header', '', 1, 1, 0])
  assert.deepEqual(row({ def: oidc }), ['other', 'openidconnect/header', '', 1, 1, 0])
})


test('no scheme, and no operations, are counted as such', () => {
  assert.deepEqual(row({ def: { openapi: '3.0.0', paths: { '/a': { get: {} } } } }),
    ['none', '', '', 1, 0, 1])
  assert.deepEqual(row({ def: oas3(KEY, {}, [{ key: [] }]) }),
    ['static', 'apikey/header', 'none-required', 0, 0, 0])
  assert.deepEqual(row({ def: { openapi: '3.0.0' } }), ['none', '', '', 0, 0, 0])
})


test('the primary scheme is the one every secured operation lists first, as apidef picks it', () => {
  const schemes = {
    a: { type: 'apiKey', in: 'query', name: 'k' },
    b: { type: 'http', scheme: 'bearer' },
  }
  const def = oas3(schemes, { '/x': { get: op([{ b: [] }, { a: [] }]), post: op([{ b: [] }]) } })
  assert.equal(shapes.classify({ slug: 'x', def }).scheme, 'http/header')
  const split = oas3(schemes, { '/x': { get: op([{ a: [] }]), post: op([{ b: [] }]) } }, [{ b: [] }])
  assert.equal(shapes.classify({ slug: 'x', def: split }).scheme, 'http/header')
  assert.equal(shapes.classify({ slug: 'x', def: oas3(schemes, {}) }).scheme, 'apikey/query')
})


test('the model record wins over the definition, and a guide scheme counts as declared', () => {
  const def = oas3(KEY, { '/a': { get: op() } }, [{ key: [] }])
  assert.deepEqual(row({ def, info: { security: { type: 'oauth2', in: 'header' } } }),
    ['other', 'oauth2/header', '', 1, 1, 0])
  assert.deepEqual(row({ def, info: { auth: false } }), ['none', '', '', 1, 1, 0])

  const open = { openapi: '3.0.0', paths: { '/a': { get: op() } } }
  const guide = { bearer: { type: 'http', scheme: 'bearer' } }
  assert.deepEqual(row({ def: open, info: { auth: false }, guide }),
    ['static', 'http/header', 'none-required', 1, 0, 1])
  assert.equal(shapes.classify({ slug: 'x', def: open, guide }).from, 'guide')
  assert.equal(shapes.classify({ slug: 'x', def, guide }).scheme, 'apikey/header')
  const primary = { k: { type: 'apiKey', in: 'query', primary: true } }
  assert.equal(shapes.classify({ slug: 'x', def, guide: primary }).scheme, 'apikey/query')
})


test('the derive.auth.static rule: a cookie excluded, hmac included, config.auth.active with no type', () => {
  const info = (type, where) => ({ security: { type, in: where } })
  assert.equal(shapes.classify({ slug: 'x', info: info('hmac') }).kind, 'static')
  assert.equal(shapes.classify({ slug: 'x', info: info('hmac') }).scheme, 'hmac/header')
  assert.equal(shapes.classify({ slug: 'x', info: info('apiKey', 'Cookie') }).kind, 'other')
  assert.equal(shapes.classify({ slug: 'x', info: info('mutualTLS') }).kind, 'other')
  assert.equal(shapes.classify({ slug: 'x', info: {}, config: { auth: { active: true } } }).kind, 'static')
  assert.equal(shapes.classify({ slug: 'x', info: {}, config: {} }).kind, 'none')
})


test('an unread definition is unread, and unknown without a model', () => {
  const r = shapes.classify({ slug: 'x', unread: 'why', info: { security: { type: 'http' } } })
  assert.deepEqual([r.kind, r.shape, r.ops, r.note], ['static', 'unread', 0, 'why'])
  assert.deepEqual([shapes.classify({ slug: 'x', unread: 'why' }).kind], ['unknown'])
})


test('the seed rules refuse what they say', () => {
  const rows = [
    { kind: 'static', shape: 'all', open: 0 },
    { kind: 'static', shape: 'some', open: 2 },
    { kind: 'static', shape: 'none-required', open: 3 },
    { kind: 'static', shape: 'unread', open: 0 },
    { kind: 'other', shape: '', open: 1 },
    { kind: 'none', shape: '', open: 1 },
  ]
  const refused = (name) => rows.map((r) => shapes.RULES[name].refuses(r))
  assert.deepEqual(refused('declared'), [true, true, true, true, false, false])
  assert.deepEqual(refused('all-required'), [true, false, false, false, false, false])
  assert.deepEqual(refused('opt-in'), [false, false, false, false, false, false])
  assert.deepEqual(refused('py-data'), [true, true, true, true, true, false])
  assert.deepEqual(refused('unused'), [false, false, false, false, false, true])
  for (const rule of Object.values(shapes.RULES)) assert.ok(0 < rule.says.length)
})


test('YAML reads as its JSON twin does', () => {
  const yaml = [
    '---',
    'openapi: 3.0.0  # a comment',
    'info: {title: "T: one", version: \'1.0\', x: [1, 2.5, true, null, ~]}',
    'components:',
    '  securitySchemes:',
    '    key: &scheme',
    '      type: apiKey',
    '      in: header',
    '      name: X-Key',
    '    again: *scheme',
    'security:',
    '- key: []',
    'paths:',
    "  '/a':",
    '    get:',
    '      description: |',
    '        line one',
    '          kept',
    '',
    '        line two',
    '      summary: >-',
    '        folded',
    '        text',
    '      security: []',
    '    post:',
    '      tags:',
    '        - a',
    '        - "b\\tc"',
    '      x-plain: a plain',
    '        scalar on two lines',
    '      x-flow: {',
    '        a: 1, "b": [x, y]',
    '      }',
    '  ? /b',
    '  : delete: {}',
  ].join('\n')
  assert.deepEqual(shapes.readYaml(yaml), {
    openapi: '3.0.0',
    info: { title: 'T: one', version: '1.0', x: [1, 2.5, true, null, null] },
    components: {
      securitySchemes: {
        key: { type: 'apiKey', in: 'header', name: 'X-Key' },
        again: { type: 'apiKey', in: 'header', name: 'X-Key' },
      },
    },
    security: [{ key: [] }],
    paths: {
      '/a': {
        get: {
          description: 'line one\n  kept\n\nline two\n',
          summary: 'folded text',
          security: [],
        },
        post: {
          tags: ['a', 'b\tc'],
          'x-plain': 'a plain scalar on two lines',
          'x-flow': { a: 1, b: ['x', 'y'] },
        },
      },
      '/b': { delete: {} },
    },
  })
})


test('YAML outside the subset fails rather than misreads', () => {
  for (const bad of [
    'a: !!str 1',
    'a: b: c',
    'a: 1\na: 2',
    'a: *nowhere',
    'a:\n\t- b',
    'a: 1\n---\nb: 2',
    'a: "open',
  ]) assert.throws(() => shapes.readYaml(bad), /^Error: YAML /, JSON.stringify(bad))
})


test('aontu data reads as its literal values, paths and repeated keys merged', () => {
  const read = shapes.readAontu([
    '# API Information',
    'main: {',
    '  kit: {',
    '    info: {',
    '      description: `two',
    'lines with a \\` and {braces}`',
    '      security: { in: "header", type: "http", prefix: \'Bearer\' }',
    '      servers: [ { url: "https://x" } ]',
    '    }',
    '  }',
    '}',
    'main: kit: info: auth: false',
    'main: kit: config: auth: { active: true }',
    "guide: security: bearer: { type: 'http', scheme: 'bearer' }",
    'other: match(maybe($.a), "", { x: 1 }, 2)',
    'n: 12',
  ].join('\n'))
  assert.deepEqual(read.main.kit.info.security, { in: 'header', type: 'http', prefix: 'Bearer' })
  assert.equal(read.main.kit.info.description, 'two\nlines with a ` and {braces}')
  assert.equal(read.main.kit.info.auth, false)
  assert.deepEqual(read.main.kit.info.servers, [{ url: 'https://x' }])
  assert.equal(read.main.kit.config.auth.active, true)
  assert.deepEqual(read.guide.security.bearer, { type: 'http', scheme: 'bearer' })
  assert.equal(read.n, 12)
  assert.equal(undefined, read.x)
})


function tempTree(files) {
  const root = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'auth-shapes-'))
  for (const [rel, text] of Object.entries(files)) {
    Fs.mkdirSync(Path.dirname(Path.join(root, rel)), { recursive: true })
    Fs.writeFileSync(Path.join(root, rel), 'string' === typeof text ? text : JSON.stringify(text))
  }
  return root
}


const INFO = (body) => 'main: { kit: { info: { ' + body + ' } } }\n'


test('a corpus scan reads each api/<slug>/ folder, with or without a model', (t) => {
  const keyed = oas3(KEY, { '/a': { get: op(), post: op([]) } }, [{ key: [] }])
  const dir = tempTree({
    'api/beta/beta_0.1.0.json': keyed,
    'api/beta/source.meta.json': { not: 'a definition' },
    'api/beta/model/api/beta-api-info.aontu': INFO('security: { type: "apiKey", in: "query" }'),
    'api/alpha/alpha_0.1.0.json': keyed,
    'api/gamma/gamma_0.1.0.yaml': 'openapi: 3.0.0\npaths:\n  /a:\n    get: {}\n',
    'api/gamma/model/api/gamma-api-info.aontu': INFO('auth: false'),
    'api/delta/delta_0.1.0.yaml': 'paths: !!map {}\n',
    'api/delta/model/api/delta-api-info.aon': INFO('security: { type: "http" }'),
    'api/empty/source.meta.json': {},
  })
  t.after(() => Fs.rmSync(dir, { recursive: true, force: true }))

  const rows = shapes.scanCorpus(dir)
  assert.deepEqual(rows.map((r) => [r.slug, r.kind, r.scheme, r.shape, r.ops, r.required, r.from]), [
    ['alpha', 'static', 'apikey/header', 'some', 2, 1, 'definition'],
    ['beta', 'static', 'apikey/query', 'some', 2, 1, 'model'],
    ['delta', 'static', 'http/header', 'unread', 0, 0, 'model'],
    ['gamma', 'none', '', '', 1, 0, 'model'],
  ])
  assert.match(rows[2].note, /^YAML tag at line 1$/)
})


test('an SDK scan reads .sdk/def/ and the model, guide included', (t) => {
  const open = { openapi: '3.0.0', paths: { '/a': { get: op() }, '/b': { get: op() } } }
  const dir = tempTree({
    'one-sdk/.sdk/def/one-openapi.json': open,
    'one-sdk/.sdk/def/other.json': oas3(KEY, {}, [{ key: [] }]),
    'one-sdk/.sdk/def/README.md': '# not a definition',
    'one-sdk/.sdk/model/sdk.aontu': "name: 'one'\ndef: 'one-openapi.json'\n",
    'one-sdk/.sdk/model/api/api-info.aontu': INFO('auth: false'),
    'one-sdk/.sdk/model/api/api-info.aon': INFO('security: { type: "oauth2" }'),
    'one-sdk/.sdk/model/guide/guide.aontu': "guide: security: bearer: { type: 'http', scheme: 'bearer' }\n",
    'two-sdk/.sdk/def/two.graphql': 'type Query { a: Int }',
    'two-sdk/.sdk/model/project.aontu': "main: kit: info: security: { type: 'apiKey', in: 'header' }\n",
  })
  t.after(() => Fs.rmSync(dir, { recursive: true, force: true }))

  const one = shapes.scanSdk(Path.join(dir, 'one-sdk'))
  assert.deepEqual([one.slug, one.kind, one.scheme, one.shape, one.ops, one.from],
    ['one', 'static', 'http/header', 'none-required', 2, 'guide'])
  const two = shapes.scanSdk(Path.join(dir, 'two-sdk'))
  assert.deepEqual([two.slug, two.kind, two.shape, two.from], ['two', 'static', 'unread', 'model'])
  assert.match(two.note, /GraphQL/)
})


test('the snapshot parses, is sorted, and its rows add up', () => {
  const snap = shapes.readSnapshot()
  assert.match(snap.taken, /^\d{4}-\d{2}-\d{2}$/)
  assert.equal(snap.source, shapes.SOURCE)
  assert.ok(0 < snap.rows.length)

  const slugs = snap.rows.map((r) => r.slug)
  assert.deepEqual(slugs, [...slugs].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0)))
  assert.equal(new Set(slugs).size, slugs.length)

  for (const r of snap.rows) {
    assert.deepEqual(Object.keys(r),
      ['slug', 'scheme', 'kind', 'shape', 'ops', 'required', 'open', 'from', 'note'], r.slug)
    assert.ok(Object.hasOwn(shapes.KINDS, r.kind), r.slug)
    assert.equal(r.ops, r.required + r.open, r.slug)
    assert.ok(0 <= r.required && 0 <= r.open, r.slug)
    assert.equal('static' === r.kind, '' !== r.shape, r.slug)
    if ('static' === r.kind) assert.ok(Object.hasOwn(shapes.SHAPES, r.shape), r.slug)
    if (['none', 'unknown'].includes(r.kind)) assert.equal(r.scheme, '', r.slug)
    if ('other' === r.kind) assert.notEqual(r.scheme, '', r.slug)
    if ('all' === r.shape) assert.ok(0 < r.ops && r.required === r.ops, r.slug)
    if ('some' === r.shape) assert.ok(0 < r.required && r.required < r.ops, r.slug)
    if ('none-required' === r.shape) assert.equal(r.required, 0, r.slug)
    if ('unread' === r.shape) assert.notEqual(r.note, '', r.slug)
  }

  // A Windows checkout carries CRLF; the tool writes LF.
  const text = Fs.readFileSync(shapes.SNAPSHOT, 'utf8').replace(/\r\n/g, '\n')
  assert.equal(shapes.snapshotText([...snap.rows].reverse(), snap.taken), text)
})


test("the report's numbers are a recount of the snapshot", () => {
  const snap = shapes.readSnapshot()
  const done = run()
  assert.equal(done.status, 0, done.stderr)
  const lines = done.stdout.split('\n')

  const count = (label) => {
    const line = lines.find((l) => l.trim().startsWith(label))
    assert.ok(line, label)
    return Number(line.slice(label.length + line.indexOf(label)).trim().split(/\s+/)[0])
  }
  const rows = snap.rows
  const where = (f) => rows.filter(f).length

  assert.equal(lines[0], 'auth shapes: ' + rows.length + ' APIs (snapshot ' + snap.taken + ')')
  for (const [kind, label] of Object.entries(shapes.KINDS)) {
    if ('unknown' === kind && 0 === where((r) => 'unknown' === r.kind)) {
      assert.ok(!lines.some((l) => l.includes(label)))
      continue
    }
    assert.equal(count(label), where((r) => kind === r.kind), label)
  }
  for (const [shape, label] of Object.entries(shapes.SHAPES)) {
    assert.equal(count(label), where((r) => 'static' === r.kind && shape === r.shape), label)
  }
  const refusing = {
    declared: (r) => 'static' === r.kind,
    'all-required': (r) => 'static' === r.kind && 'all' === r.shape,
    'opt-in': () => false,
  }
  for (const [name, refuses] of Object.entries(refusing)) {
    const line = lines.find((l) => l.startsWith(name + ' '))
    assert.ok(line, name)
    const [, refused, open] = line.split(/\s+/).map(Number)
    assert.equal(refused, where(refuses), name)
    assert.equal(open, where((r) => refuses(r) && 0 < r.open), name)
  }
  assert.equal(count(shapes.KINDS.static), count(shapes.SHAPES.all) + count(shapes.SHAPES.some) +
    count(shapes.SHAPES['none-required']) + count(shapes.SHAPES.unread))
})


test('--list and --rule print the slugs of a class and of a refusal', () => {
  const rows = shapes.readSnapshot().rows
  const out = (...args) => {
    const done = run(...args)
    assert.equal(done.status, 0, done.stderr)
    return done.stdout.split('\n').filter(Boolean)
  }
  assert.deepEqual(out('--list', 'some'),
    rows.filter((r) => 'static' === r.kind && 'some' === r.shape).map((r) => r.slug))
  assert.deepEqual(out('--list', 'other'), rows.filter((r) => 'other' === r.kind).map((r) => r.slug))
  assert.deepEqual(out('--rule', 'all-required'),
    rows.filter((r) => shapes.RULES['all-required'].refuses(r)).map((r) => r.slug))
  assert.deepEqual(JSON.parse(run('--json').stdout), rows)
})


test('a usage error exits non-zero, and nothing else does', () => {
  for (const args of [
    ['--bogus'], ['--list', 'everything'], ['--rule', 'nope'], ['--write'],
    ['--corpus'], ['--sdk', 'a', '--corpus', 'b', '--write'], ['--taken', 'today'],
  ]) {
    const done = run(...args)
    assert.equal(done.status, 2, args.join(' '))
    assert.match(done.stderr, /^auth-shapes: /, args.join(' '))
  }
  assert.equal(run('--help').status, 0)
})
