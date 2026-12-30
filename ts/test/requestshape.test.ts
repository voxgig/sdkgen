import { test, describe, before, after } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'
import { spawnSync } from 'node:child_process'
import { createServer } from 'node:http'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { generateFiles, generateLoadable, makeModel, makeRoot } from './generateharness'
import { FILE, SDKS, SENT, TYPED, asDeclared, memberDecl, requestSource, typeMembers } from './requestharness'


const TSC = Path.resolve(__dirname, '..', 'node_modules/typescript/bin/tsc')

function tsc(root: string, ...args: string[]): { status: number | null, out: string } {
  const res = spawnSync(process.execPath, [TSC, ...args], { cwd: root, encoding: 'utf8', timeout: 120000 })
  return { status: res.status, out: res.stdout + res.stderr }
}


// What each request takes by its own definition, `?` after a member it leaves
// out. A body whose members the definition does not name holds the record's
// fields, all optional, and an operation that declares no body has none.
const REQUESTS: Record<string, string[]> = {
  ItemCreateData: ['box_id', 'files', 'extraTag?', 'note?'],
  ItemListMatch: ['box_id', '$top', 'class', 'page[size]', 'X-Request-Id', 'filter.name?', 'pageSize?',
    'page_size?', 'session-id?'],
  OrderCreateData: ['currency', 'expand[]?', 'line-count?'],
  SessionCreateData: [],
  SessionUpdateData: ['id'],
  PosterCreateData: ['title', 'art?', 'team_id?'],
  PosterUpdateData: ['id', 'art?', 'title?'],
  SnapshotCreateData: ['id?', 'size?', '$body?'],
  TranscriptCreateData: ['file', 'granularities[]', 'photo-file', 'image[]?', 'text?', 'user.name?'],

  TraceListMatch: ['cursor?', 'limit?', 'match?', 'project_id?', 'start_time?', 'tags?', 'trace_id?'],
  SpanQueryLoadMatch: ['trace_id', 'fields?', 'limit?', 'project_id?'],
  ThreadIssueSummaryListMatch: ['project_id', 'thread_ids?'],

  PhotoLoadMatch: ['id', 'X-Tenant'],
  PhotoUpdateData: ['id', 'size?', 'X-Tenant', '$body?'],
  ThingCreateData: ['name', 'note?', 'Idempotency-Key', 'tenant?'],
  ThingListMatch: ['id?', 'name?', 'note?', 'X-Session-Affinity?'],
  ThingLoadMatch: ['id'],
  ThingUpdateData: ['id', 'name?', 'note?', 'Idempotency-Key'],
  ThingRemoveMatch: ['id', 'Idempotency-Key'],
}

const CONTENT = 'Uint8Array | ArrayBuffer | globalThis.Blob | BinarySourceBase'
const CONTENT_JS = "Uint8Array|ArrayBuffer|globalThis.Blob|InstanceType<typeof import('./utility/BinaryUtility')" +
  '.BinarySourceBase>'
const CONTENT_PY = 'bytes | bytearray | memoryview | BinarySourceBase'

// How each target declares the poster's art: a file in its update, a file or a
// text by the endpoint in its create, and a text in its record. Then the raw
// body of a snapshot, where the target's member can have that name.
const ART: Record<string, string[]> = {
  c: ['BinarySource art;  // optional', 'voxgig_value*art;  // optional', 'char*art;',
    'BinarySource body;  // optional; "$body"'],
  cpp: ['std::string art;  // optional', 'Value art;  // optional', 'std::string art;', ''],
  csharp: ['public byte[]? art { get; init; }', 'public object? art { get; init; }',
    'public string art { get; init; }', ''],
  elixir: ['* `"art"` — binary() | struct() (optional)', '* `"art"` — String.t() | binary() | struct() (optional)',
    '* `"art"` — String.t() (required)', '* `"$body"` — binary() | struct() (optional)'],
  go: ['Art []byte `json:"art,omitempty"`', 'Art *any `json:"art,omitempty"`', 'Art string `json:"art"`',
    'Body []byte `json:"$body,omitempty"`'],
  java: ['byte[] art;', 'Object art;', 'String art;', 'byte[] $body;'],
  js: [`* @property {${CONTENT_JS}|string} [art]`, `* @property {string|${CONTENT_JS}} [art]`,
    '* @property {string} art',
    `* @property {${CONTENT_JS}|string|ReadableStream|AsyncIterable<Uint8Array>} [$body]`],
  kotlin: ['val art: ByteArray?', 'val art: Any?', 'val art: String?', ''],
  lua: ['---@field art? string|table', '---@field art? string|table', '---@field art string',
    '---@field ["$body"]? string|table'],
  php: ['public ?string $art = null;', 'public mixed $art = null;', 'public string $art;', ''],
  py: [`art: ${CONTENT_PY} | str`, `art: str | ${CONTENT_PY}`, 'art: str', `"$body": ${CONTENT_PY} | str | IO[bytes],`],
  rb: ['# @!attribute [rw] art @return [String, nil]', '# @!attribute [rw] art @return [Object, nil]',
    '# @!attribute [rw] art @return [String]', '# @!attribute [rw] $body @return [String, nil]'],
  rust: ['pub art: Option<Vec<u8>>,', 'pub art: Option<Value>,', 'pub art: String,',
    'pub body: Option<Vec<u8>>,  // "$body"'],
  scala: ['art: Array[Byte]', 'art: Object', 'art: String', ''],
  swift: ['public var art: Data?', 'public var art: Value?', 'public var art: String',
    'public var body: Data?  // "$body"'],
  ts: [`art?: ${CONTENT} | string`, `art?: string | ${CONTENT}`, 'art: string',
    `$body?: ${CONTENT} | string | ReadableStream | AsyncIterable<Uint8Array>`],
}

// The reference's rows for the headers and cookies of an entity's calls. The
// one that carries the client's own credential has none.
const CARRIED: Record<string, string[]> = {
  Item: [
    '| `X-Request-Id` | header `X-Request-Id` | `list` | Yes |',
    '| `session-id` | cookie `session-id` | `list` | No |',
  ],
  Job: ['| `Idempotency-Key` | header `Idempotency-Key` | `create` (action `schedule`) | Yes |'],
  Photo: ['| `X-Tenant` | header `X-Tenant` | `load`, `update` | Yes |'],
  Thing: [
    '| `Idempotency-Key` | header `Idempotency-Key` | `create`, `update`, `remove` | Yes |',
    '| `X-Session-Affinity` | header `X-Session-Affinity` | `list` | No |',
    '| `tenant` | cookie `tenant` | `create` | No |',
  ],
}


// A file read and written at one route, whose calls have nothing to name.
const LOGO = `
main: kit: entity: logo: {
  active: true, alias: field: {}, name: "logo", field: {}
  fields: id: { n: "id", r: false, t: "\`$STRING\`", h: "Id." }
  fields: size: { n: "size", r: false, t: "\`$INTEGER\`", h: "Size." }
  op: load: { name: "load", points: [ {
    g: {}, m: "GET", o: "/logo", s: [{ lit: "logo" }], rs: { kind: "raw", media: "image/png", binary: true }
    t: { req: "\`reqdata\`", res: "\`body\`" }
  } ] }
  op: update: { name: "update", points: [ {
    g: {}, m: "PUT", o: "/logo", s: [{ lit: "logo" }], rb: { kind: "raw", media: "image/png", binary: true }
    t: { req: "\`reqdata\`", res: "\`body\`" }
  } ] }
}
main: kit: flow: BasicLogoFlow: { entity: "logo", kind: "basic", name: "BasicLogoFlow", step: [] }
`


describe('a request is typed by its own definition, not by the record it answers with', () => {
  let files: Record<string, string> = {}

  before(async () => {
    files = await generateFiles(
      makeModel(SDKS, undefined, '', ['test'], undefined, await requestSource()), makeRoot())
  })

  for (const target of Object.keys(TYPED)) {
    test(target + ': the types hold each request\'s own members', () => {
      for (const [type, members] of Object.entries(REQUESTS)) {
        deepStrictEqual(typeMembers(target, files, type), asDeclared(target, members), target + ': ' + type)
      }
    })
  }

  test('each target types a file by its content, and leaves the record its text', () => {
    deepStrictEqual(Object.fromEntries(Object.keys(TYPED).map((target) => [target, [
      ['PosterUpdateData', 'art'], ['PosterCreateData', 'art'], ['Poster', 'art'], ['SnapshotCreateData', '$body'],
    ].map(([type, name]) => memberDecl(target, files, type, name))])), ART)
  })

  test('an API whose writes all declare no body shows none with fields', async () => {
    const model = makeModel(SDKS, undefined, '', ['test'], undefined, await requestSource())
    for (const entity of Object.values<any>(model.main.kit.entity)) entity.active = 'session' === entity.name
    const lone = await generateFiles(model, makeRoot())
    const shown = SDKS.flatMap((target) => ['README.md', 'REFERENCE.md'].flatMap((page) =>
      lone[target + '/' + page].split('\n').filter((line) => /create|update/i.test(line))
        .map((line) => target + ': ' + line.trim())))
    ok(shown.length > 5 * SDKS.length)
    deepStrictEqual(shown.filter((line) => /\bfields\b/i.test(line)), [])
  })

  for (const target of SDKS) {
    test(target + ': no example passes a member of the answer alone', () => {
      const blocks = ['README.md', 'REFERENCE.md'].flatMap((page) =>
        files[target + '/' + page].match(/```[^\n]*\n[\s\S]*?```/g) ?? [])
      ok(blocks.some((block) => /\bfiles\b/.test(block)), target + ': no example creates an item')
      deepStrictEqual(blocks.filter((block) => /\b(?:queued|linecount|photofile)\b/.test(block)), [])
    })

    test(target + ': the reference lists each header and cookie argument, and an example passes a required one', () => {
      const page = files[target + '/REFERENCE.md']
      const sections = page.split(/^(?=## )/m)
      const tables = Object.fromEntries(sections
        .map((text) => [/^## (?:\w+\.)*(\w+?)(?:Entity)?\b/.exec(text)?.[1],
          /^### Headers and cookies$[^]*?(?=^#)/m.exec(text)?.[0]])
        .filter(([, table]) => null != table)
        .map(([name, table]) => [name, table!.split('\n').filter((line) => line.startsWith('| `'))]))
      deepStrictEqual(tables, CARRIED)

      const blocks = page.match(/```[^\n]*\n[\s\S]*?```/g) ?? []
      strictEqual(blocks.filter((block) => /\bIdempotency-Key\b/.test(block)).length, 3)
      deepStrictEqual(blocks.filter((block) => /\b(?:tenant|X-Session-Affinity|X-Api-Key)\b/.test(block)), [])
    })

    test(target + ': the update that declares no body is shown without a field, or a word of one', () => {
      const section = files[target + '/REFERENCE.md'].split(/^(?=## )/m)
        .find((text) => /^## (?:\w+\.)*Session(?:Entity)?\b/.test(text)) ?? ''
      const shown = (section.match(/```[^\n]*\n[\s\S]*?```/g) ?? []).filter((block) => /update/i.test(block))
      strictEqual(shown.length, 1, section)
      ok(/\bid\b/.test(shown[0]) && !/\b(?:token|note)\b|fields? to/i.test(shown[0]), shown[0])
      strictEqual(section.split('Declares no request body').length, 3)
    })

    test(target + ': a file\'s own examples give the header its route requires', () => {
      const shown = ['README.md', 'REFERENCE.md'].flatMap((page) =>
        files[target + '/' + page].match(/```[^\n]*\n[\s\S]*?```/g) ?? [])
        .filter((block) => /\bphoto_id\b/.test(block))
      deepStrictEqual([shown.length, shown.filter((block) => /\bX-Tenant\b/.test(block)).length], [4, 4])
    })
  }

  test('an example with nothing to name passes an empty record, with no gap in it', async () => {
    const model = makeModel(SDKS, undefined, LOGO, ['test'], undefined, await requestSource())
    Object.values(model.main.kit.entity).forEach((ent: any) => { ent.active = 'logo' === ent.name })
    const pages = await generateFiles(model, makeRoot())
    const lines = (rel: string) => (pages[rel].match(/```[^\n]*\n[\s\S]*?```/g) ?? []).join('\n').split('\n')
    for (const rel of ['README.md', ...SDKS.flatMap((t) => [t + '/README.md', t + '/REFERENCE.md'])]) {
      ok(lines(rel).some((line) => /logo/i.test(line) && /update|data/i.test(line)), rel + ': no example of the logo')
      deepStrictEqual(lines(rel).filter((line) => /\{ {2}\}|\([^\s()]+ \)/.test(line)), [], rel)
    }
  })

  test('ts: the record a test client is seeded with holds no header', async () => {
    const model = makeModel(['ts'], undefined, '', ['test'], undefined, await requestSource())
    Object.values(model.main.kit.entity).forEach((ent: any) => { ent.active = 'thing' === ent.name })
    const readme = (await generateFiles(model, makeRoot()))['README.md']
    strictEqual(/^ +test01: .*$/m.exec(readme)?.[0].trim(), "test01: { id: 'test01', name: 'example_name' },")
  })

  test('go-cli: the map of a file word gives the header its route requires', async () => {
    const out = await generateFiles(makeModel(['go', 'go-cli'], undefined,
      `main: kit: feature: binary: plugin: 'fs': active: true`, ['test', 'binary'], undefined,
      await requestSource()), makeRoot())
    const words = out['go-cli/README.md'].match(/^\.\/\S+ (?:save|saveinto|put) .*$/gm)
      ?.map((line) => line.replace(/^\S+ /, ''))
    deepStrictEqual(words, [
      `save '{id:"example_id","X-Tenant":"example","$to":"./photo.bin"}' photo`,
      `saveinto '{id:"example_id","X-Tenant":"example","$dir":"./downloads"}' photo`,
      `put '{id:"example_id","X-Tenant":"example","$from":"./photo.bin"}' photo`,
    ])
  })

  test('js: the typedefs admit what each request sends, and no less', () => {
    const root = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-requesttypes-'))
    try {
      for (const name of ['jsconfig.json', 'src/RequestsTypes.js', 'src/utility/BinaryUtility.js',
        'src/utility/MediaUtility.js']) {
        Fs.mkdirSync(Path.dirname(Path.join(root, name)), { recursive: true })
        Fs.writeFileSync(Path.join(root, name), files['js/' + name])
      }
      Fs.writeFileSync(Path.join(root, 'src', 'use.js'), TYPEDEFS)
      deepStrictEqual(tsc(root, '-p', 'jsconfig.json', '--noEmit'), { status: 0, out: '' })
    }
    finally {
      Fs.rmSync(root, { recursive: true, force: true })
    }
  })

  test('no generated file holds the mark of an argument the client sends itself', () => {
    deepStrictEqual(Object.keys(files).filter((name) => /\bfact\b[^a-z]{1,12}\bsent\b/.test(files[name])), [])
  })
})


const TYPEDEFS = `// @ts-check
const { binary } = require('./utility/BinaryUtility')
/** @type {import('./RequestsTypes').ItemListMatch} */
exports.items = { box_id: 'b1', $top: 5, class: 'a', 'page[size]': 2, pageSize: 4, 'X-Request-Id': 'r1' }
/** @type {import('./RequestsTypes').ItemCreateData} */
exports.item = { box_id: 'b1', files: ['a'], note: 'n' }
/** @type {import('./RequestsTypes').TranscriptCreateData} */
exports.script = { file: 'f', 'photo-file': 'p', 'granularities[]': ['word'], 'user.name': 'u' }
/** @typedef {import('./RequestsTypes').JobCreateData|import('./RequestsTypes').JobCreateAction} JobCreate */
/** @type {JobCreate[]} */
exports.jobs = [
  { box_id: 'b1', name: 'n' },
  { box_id: 'b1', $action: 'launch' },
  { box_id: 'b1', $action: 'schedule', 'Idempotency-Key': 'k1', when: 'noon', dry: true },
]
/** @type {JobCreate[]} */
exports.wrong = [
  // @ts-expect-error the plain create requires name
  { box_id: 'b1' },
  // @ts-expect-error so does one whose action the definition does not have
  { box_id: 'b1', $action: 'lunch' },
  // @ts-expect-error the action's own route requires box_id
  { $action: 'launch' },
  // @ts-expect-error and this one's the header
  { box_id: 'b1', $action: 'schedule' },
]
/** @type {import('./RequestsTypes').TraceListMatch} */
exports.traces = { cursor: 'c1', match: { kind: 'none' }, project_id: 'p1' }
/** @type {import('./RequestsTypes').ThingCreateData} */
exports.thing = { name: 'n', 'Idempotency-Key': 'k1', tenant: 't1' }
/** @type {import('./RequestsTypes').TranscriptCreateData} */
exports.upload = { file: new Uint8Array(1), 'photo-file': new Blob(['a']), 'granularities[]': ['word'] }
/** @type {import('./RequestsTypes').PosterUpdateData} */
exports.poster = { id: 'p1', art: binary.bytes('a', { name: 'a.txt' }) }
/** @type {import('./RequestsTypes').SnapshotCreateData} */
exports.snapshot = { $body: new ReadableStream() }
/** @type {import('./RequestsTypes').PosterUpdateData} */
// @ts-expect-error a file is no number
exports.number = { id: 'p1', art: 1 }
/** @type {import('./RequestsTypes').ItemCreateData} */
// @ts-expect-error the request requires files
exports.bare = { box_id: 'b1' }
/** @type {import('./RequestsTypes').ThingCreateData} */
// @ts-expect-error the definition requires Idempotency-Key
exports.keyless = { name: 'n' }
`


// Calls a caller writes, compiled against the generated ts SDK.
const CALLS = `
import { RequestsSDK } from './RequestsSDK'
import type { Control } from './types'
import type {
  ItemCreateData, JobCreateAction, JobCreateData, JobLoadMatch, SessionCreateData, SnapshotCreateData,
  SpanQueryLoadMatch, ThingCreateData, ThingListMatch, TraceListMatch, TranscriptCreateData,
} from './RequestsTypes'
import { JobEntity } from './entity/JobEntity'
import { ThingEntity } from './entity/ThingEntity'

export async function multipart(client: RequestsSDK, file: string, data: ItemCreateData) {
  await client.Item().create({ box_id: 'b1', files: [client.binary.bytes(new Uint8Array(1), { name: 'a.pdf' })] })
  await client.Item().create({ box_id: 'b1', files: [file], note: 'n', extraTag: 't' })
  await client.Item().create(data)
  await client.Transcript().create({ file, 'photo-file': file, 'granularities[]': ['word'], 'user.name': 'u' })
  await client.Order().create({ currency: 'eur', 'line-count': 2, 'expand[]': ['lines'] })
  // @ts-expect-error the request requires files
  await client.Item().create({ box_id: 'b1' })
  // @ts-expect-error the answer's count is no part of the request
  await client.Item().create({ box_id: 'b1', files: [], count: 1 })
  // @ts-expect-error the request requires photo-file
  await client.Transcript().create({ file, 'granularities[]': [] })
}

// A file goes as bytes, a Blob, a source or its text, and only a raw body as a stream.
export async function content(client: RequestsSDK, bytes: Uint8Array, blob: Blob, stream: ReadableStream<Uint8Array>) {
  for (const file of [bytes, new ArrayBuffer(1), blob, client.binary.bytes(bytes, { type: 'image/png' }), 'text']) {
    await client.Transcript().create({ file, 'photo-file': file, 'granularities[]': [], 'image[]': [file] })
    await client.Poster().create({ title: 't', art: file })
    await client.Poster().update({ id: 'p1', art: file })
    await client.Snapshot().create({ $body: file })
    await client.Photo().update({ id: 'i1', 'X-Tenant': 't1', $body: file })
  }
  await client.Snapshot().create({ $body: stream })
  // @ts-expect-error a part takes no bare stream
  await client.Poster().update({ id: 'p1', art: stream })
  // @ts-expect-error nor a number
  await client.Poster().update({ id: 'p1', art: 1 })
  // @ts-expect-error nor the record of an entity of the platform's name
  await client.Poster().update({ id: 'p1', art: { id: 'b1' } })
  // @ts-expect-error a raw body takes no number
  await client.Snapshot().create({ $body: 1 })
}

// An argument has the name the definition declares, in whatever characters.
export async function named(client: RequestsSDK) {
  await client.Item().list({ box_id: 'b1', $top: 5, class: 'a', 'page[size]': 2, 'X-Request-Id': 'r1',
    pageSize: 4, page_size: 3, 'filter.name': 'n', 'session-id': 's1' })
  // @ts-expect-error the definition requires page[size]
  await client.Item().list({ box_id: 'b1', $top: 5, class: 'a', pageSize: 2, 'X-Request-Id': 'r1' })
  await client.Item().list({ box_id: 'b1', $top: 5, class: 'a', 'page[size]': 2, 'X-Request-Id': 'r1',
    // @ts-expect-error and declares no filter_name
    filter_name: 'n' })
}

// The definition names no member of this body, and declares none for a session.
export async function unnamed(client: RequestsSDK, snapshot: SnapshotCreateData, session: SessionCreateData) {
  await client.Snapshot().create({ $body: new Uint8Array(1) })
  await client.Snapshot().create({ $body: new Uint8Array(1), id: 'i1', size: 1 })
  await client.Snapshot().create(snapshot)
  await client.Session().create({})
  await client.Session().create(session)
  const bare: [keyof SessionCreateData] extends [never] ? true : false = true
}

// A read that sends its match as a JSON body.
export async function reads(client: RequestsSDK, trace: TraceListMatch, spans: SpanQueryLoadMatch) {
  await client.Trace().list({ project_id: 'p1', match: { kind: 'none' }, limit: 20, tags: ['slow'] })
  await client.Trace().list({ start_time: 's1', trace_id: 't1' })
  await client.Trace().list({ ...trace, cursor: 'c1' })
  await client.Trace().list()
  await client.SpanQuery().load({ trace_id: 't1', project_id: 'p1', fields: ['name'], limit: 5 })
  await client.SpanQuery().load(spans)
  await client.ThreadIssueSummary().list({ project_id: 'p1', thread_ids: ['x1'] })
  // @ts-expect-error the route requires trace_id
  await client.SpanQuery().load({ project_id: 'p1' })
  // @ts-expect-error the body declares no such name
  await client.ThreadIssueSummary().list({ project_id: 'p1', issue_ids: [] })
}

// A header or a cookie goes beside the other arguments, or with the call's own headers.
export async function carried(client: RequestsSDK, thing: ThingCreateData, match: ThingListMatch, ctrl: Control) {
  await client.Thing().create({ name: 'n', 'Idempotency-Key': 'k1' })
  await client.Thing().create({ ...thing, tenant: 't1' })
  await client.Thing().list({ 'X-Session-Affinity': 's1' })
  await client.Thing().list(match)
  await client.Thing().list()
  await client.Thing().load({ id: 'i1' })
  await client.Thing().update({ id: 'i1', note: 'n', 'Idempotency-Key': 'k1' })
  await client.Thing().remove({ id: 'i1', 'Idempotency-Key': 'k1' })
  await client.Thing().create({ name: 'n' }, { headers: { 'Idempotency-Key': 'k1' } })
  await client.Thing().update({ id: 'i1', note: 'n' }, ctrl)
  await client.Thing().remove({ id: 'i1' }, { headers: { 'Idempotency-Key': 'k1' } })
  // @ts-expect-error the definition requires Idempotency-Key
  await client.Thing().create({ name: 'n' })
  // @ts-expect-error the request requires name, wherever its headers are
  await client.Thing().create({ note: 'n' }, { headers: { 'Idempotency-Key': 'k1' } })
  // @ts-expect-error so does an update, whose arguments no action widens
  await client.Thing().update({ note: 'n' }, { headers: { 'Idempotency-Key': 'k1' } })
  // @ts-expect-error the client sends its own credential
  await client.Thing().load({ id: 'i1', 'X-Api-Key': 'k1' })
}

// An action takes what its own route requires, not what the plain call does.
export async function actions(client: RequestsSDK, action: string, job: JobCreateData, match: JobLoadMatch) {
  await client.Job().create({ box_id: 'b1', $action: 'launch' })
  await client.Job().create({ box_id: 'b1', $action: 'schedule', 'Idempotency-Key': 'k1', when: 'noon', dry: true })
  await client.Job().load({ box_id: 'b1', $action: 'schema' })
  const launch: JobCreateAction = { $action: 'launch', box_id: 'b1' }
  await client.Job().create(launch)
  await client.Job().create({ box_id: 'b1', name: 'n', $action: action })
  await client.Job().create({ box_id: 'b1', name: 'n', $action: 'launch', priority: { level: 5 } })
  await client.Job().create({ ...job, $action: action })
  await client.Thing().create({ $action: 'archive', id: 'i1' })
  await client.Thing().create({ id: 'i1', name: 'n', $action: action })
  await client.Job().create(job)
  await client.Job().load(match)
  // @ts-expect-error the plain create requires name
  await client.Job().create({ box_id: 'b1' })
  // @ts-expect-error so does one whose action the definition does not have
  await client.Job().create({ box_id: 'b1', $action: 'lunch' })
  // @ts-expect-error the action's own route requires box_id
  await client.Job().create({ $action: 'launch' })
  // @ts-expect-error and this one's the header
  await client.Job().create({ box_id: 'b1', $action: 'schedule' })
  // @ts-expect-error the plain load requires id
  await client.Job().load({ box_id: 'b1' })
}

export class OwnThing extends ThingEntity {
  async create(this: any, reqdata?: ThingCreateData): Promise<ThingEntity> {
    return super.create(reqdata)
  }
}

interface Labelled extends JobCreateData { label: string }

export class OwnJob extends JobEntity {
  async create(this: any, reqdata?: JobCreateData): Promise<JobEntity> {
    const data: Parameters<JobEntity['create']>[0] = reqdata
    return super.create({ ...data, label: data?.name } as Labelled)
  }
}

interface Upload extends ItemCreateData { trace: string }
interface Search extends TraceListMatch { limit: number }

export async function extended(client: RequestsSDK, upload: Upload, parts: TranscriptCreateData, search: Search) {
  await client.Item().create(upload)
  await client.Transcript().create({ ...parts, text: 't' })
  await client.Trace().list(search)
}
`


// An entity whose type hides the platform's class of its name.
const BLOB = `
main: kit: entity: blob: {
  active: true, alias: field: {}, name: "blob", field: {}, op: {}
  fields: id: { n: "id", r: true, t: "\`$STRING\`", h: "Id." }
}
main: kit: flow: BasicBlobFlow: { entity: "blob", kind: "basic", name: "BasicBlobFlow", step: [] }
`


describe('ts: the calls of a request typed by its own definition', () => {
  let tmp = ''
  let root = ''

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-requestcalls-'))
    root = (await generateLoadable(
      makeModel(['ts'], undefined, BLOB, ['test', 'validate'], undefined, await requestSource()), tmp)).ts
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  test('each compiles, and each call a request does not take is refused', () => {
    Fs.writeFileSync(Path.join(root, 'src', 'calls.ts'), CALLS)
    deepStrictEqual(tsc(root, '--build', 'src'), { status: 0, out: '' })
  })

  test('each member goes out where the definition puts it, with validate on as with it off', async () => {
    const { RequestsSDK } = require(Path.join(root, 'dist', 'RequestsSDK.js'))
    let sent: string[] = []
    const server = createServer(async (req, res) => {
      const chunks: Buffer[] = []
      for await (const chunk of req) chunks.push(chunk)
      const body = Buffer.concat(chunks).toString('latin1')
      const names = [...body.matchAll(/ name="([^"]+)"/g)].map((part) => part[1])
        .concat(body.startsWith('{') ? Object.keys(JSON.parse(body)) : [])
      const held = body.split(Buffer.from(FILE).toString('latin1')).length - 1
      const url = new URL(req.url!, 'http://requests.test')
      const query = [...url.searchParams].map(([name, value]) => name + '=' + value).sort().join('&')
      sent.push([req.method, url.pathname + ('' === query ? '' : '?' + query),
        ...['Idempotency-Key', 'X-Session-Affinity', 'X-Request-Id', 'Cookie'].flatMap((name) =>
          null == req.headers[name.toLowerCase()] ? [] : [name + '=' + req.headers[name.toLowerCase()]]),
        [...new Set(names)].filter((name) => !['id', 'box_id'].includes(name)).sort().join(',')]
        .filter((text) => '' !== text).join(' ') + (0 < held ? ` with ${held} files` : ''))
      res.setHeader('content-type', 'application/json')
      res.end('GET' === req.method ? '[]' : '{}')
    })
    await new Promise<void>((done) => server.listen(0, '127.0.0.1', done))
    try {
      for (const active of [false, true]) {
        sent = []
        const client = new RequestsSDK({
          apikey: 'K', base: 'http://127.0.0.1:' + (server.address() as any).port, feature: { validate: { active } },
        })
        const file = Uint8Array.from(FILE)
        await client.Item().list({ box_id: 'b1', $top: 5, class: 'a', 'filter.name': 'n', pageSize: 4,
          'page[size]': 2, page_size: 3, 'X-Request-Id': 'r1', 'session-id': 's1' })
        await client.Item().create({ box_id: 'b1', files: ['a'], note: 'n' })
        await client.Transcript().create({ file, 'photo-file': new Blob([file]), 'granularities[]': ['word'],
          'image[]': [client.binary.bytes(file), file] })
        await client.Poster().create({ title: 't' })
        await client.Poster().create({ title: 't', art: 'https://art', team_id: 't1' })
        await client.Poster().update({ id: 'p1', art: file })
        await client.Snapshot().create({ $body: file })
        await client.Trace().list({ cursor: 'c1', project_id: 'p1' })
        await client.Thing().create({ name: 'n', 'Idempotency-Key': 'k1', tenant: 't1' })
        await client.Thing().list({ 'X-Session-Affinity': 's1' })
        await client.Thing().remove({ id: 'i1', 'Idempotency-Key': 'k1' })
        deepStrictEqual(sent, SENT, 'validate ' + active)
      }
    }
    finally {
      server.close()
    }
  })
})
