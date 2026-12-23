import { test, describe, before, after } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'
import { spawnSync } from 'node:child_process'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { generateFiles, generateLoadable, makeModel, makeRoot } from './generateharness'
import { SDKS, TYPED, asDeclared, requestSource, typeMembers } from './requestharness'


// What each request takes by its own definition, `?` after a member it leaves
// out. A body no definition names holds the record's fields, all optional.
const REQUESTS: Record<string, string[]> = {
  ItemCreateData: ['box_id', 'files', 'extraTag?', 'note?'],
  OrderCreateData: ['currency', 'expand[]?', 'line-count?'],
  SessionCreateData: ['id?', 'note?', 'token?'],
  SnapshotCreateData: ['id?', 'size?'],
  TranscriptCreateData: ['file', 'granularities[]', 'photo-file', 'image[]?', 'text?', 'user.name?'],

  TraceListMatch: ['cursor?', 'limit?', 'match?', 'project_id?', 'start_time?', 'tags?', 'trace_id?'],
  SpanQueryLoadMatch: ['trace_id', 'fields?', 'limit?', 'project_id?'],
  ThreadIssueSummaryListMatch: ['project_id', 'thread_ids?'],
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

  for (const target of SDKS) {
    test(target + ': no example passes a member of the answer alone', () => {
      const blocks = ['README.md', 'REFERENCE.md'].flatMap((page) =>
        files[target + '/' + page].match(/```[^\n]*\n[\s\S]*?```/g) ?? [])
      ok(blocks.some((block) => /\bfiles\b/.test(block)), target + ': no example creates an item')
      deepStrictEqual(blocks.filter((block) => /\b(?:queued|linecount|photofile)\b/.test(block)), [])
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
})


// Calls a caller writes, compiled against the generated ts SDK.
const CALLS = `
import { RequestsSDK } from './RequestsSDK'
import type {
  ItemCreateData, SessionCreateData, SnapshotCreateData, SpanQueryLoadMatch, TraceListMatch, TranscriptCreateData,
} from './RequestsTypes'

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

// The definition names no member of these.
export async function unnamed(client: RequestsSDK, snapshot: SnapshotCreateData, session: SessionCreateData) {
  await client.Snapshot().create({ $body: new Uint8Array(1) })
  await client.Snapshot().create({ $body: new Uint8Array(1), id: 'i1', size: 1 })
  await client.Snapshot().create(snapshot)
  await client.Session().create({})
  await client.Session().create({ id: 'i1', token: 't1', note: 'n' })
  await client.Session().create(session)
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

interface Upload extends ItemCreateData { trace: string }
interface Search extends TraceListMatch { limit: number }

export async function extended(client: RequestsSDK, upload: Upload, parts: TranscriptCreateData, search: Search) {
  await client.Item().create(upload)
  await client.Transcript().create({ ...parts, text: 't' })
  await client.Trace().list(search)
}
`


describe('ts: the calls of a request typed by its own definition', () => {
  let tmp = ''
  let root = ''

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-requestcalls-'))
    root = (await generateLoadable(
      makeModel(['ts'], undefined, '', ['test'], undefined, await requestSource()), tmp)).ts
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  test('each compiles, and each call a request does not take is refused', () => {
    Fs.writeFileSync(Path.join(root, 'src', 'calls.ts'), CALLS)
    const res = spawnSync(process.execPath,
      [Path.resolve(__dirname, '..', 'node_modules/typescript/bin/tsc'), '--build', 'src'],
      { cwd: root, encoding: 'utf8', timeout: 120000 })
    strictEqual(res.status, 0, res.stdout + res.stderr)
  })
})
