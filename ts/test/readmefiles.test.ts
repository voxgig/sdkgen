import { test, describe } from 'node:test'
import { strictEqual, deepStrictEqual, ok } from 'node:assert'

import { Jostraca, Project, Folder, File, names } from 'jostraca'
import { memfs } from 'memfs'

import {
  ReadmeRefFiles, ReadmeEntityFiles, bodyNote, fieldsComment, fileEntities, fileMethods, slotMedia, entitySlots,
  fileExampleVarName,
} from '../dist/sdkgen.js'
import { ReadmeFeatures } from '../dist/cmp/ReadmeFeatures.js'
import { ReadmeRefSession } from '../dist/cmp/ReadmeFiles.js'

import { bundledLanguage, madeFileEntities, makeModel } from './generateharness'
import { CODEC_MODEL, INDIRECT_MODEL, LEDGER_MODEL, SESSION_MODEL } from './codeccases'


const PLUGINS = ['digest', 'fs', 'stream']

const withPlugins = (plugins: string[], extra = '') =>
  CODEC_MODEL + '\n' + extra + '\n' +
  plugins.map((p) => `main: kit: feature: binary: plugin: '${p}': active: true`).join('\n')


const HELD = 'The entity\'s match gives the endpoint\'s arguments: path parameters, which the record can ' +
  'give too, and any in the query, a header or a cookie.'


// A stand-in for a target's own spelling, so a test can tell which of its
// parts the shared component wrote.
const LANG: any = {
  fence: 'zz',
  data: '`DATA`',
  handle: (slot: string) => 'HANDLE(' + slot + ')',
  control: 'CONTROL.',
  read: 'READ-EXAMPLE',
  made: 'MADE-EXAMPLE',
  write: 'WRITE-EXAMPLE',
  methods: Object.fromEntries(['bytes', 'put', 'info', 'stream', 'open', 'pipe', 'save', 'saveInto']
    .map((m) => [m, { name: m.toUpperCase(), sig: m + '-sig', returns: 'R|' + m, desc: m + '-desc' }])),
}


// The same, with the rows and examples of a resumed download and an upload
// session.
const RESUMING: any = {
  ...LANG,
  methods: { ...LANG.methods, token: { name: 'TOKEN', sig: 'token-sig', returns: 'R|token', desc: 'token-desc' } },
  resumeOption: { keep: 'KEEP', resume: 'RESUME-OPT', error: 'ERR-TOKEN' },
  resume: 'RESUME-EXAMPLE',
  session: Object.fromEntries(['send', 'token', 'resume']
    .map((m) => ['s' + m, m]).map(([k, m]) =>
      [m, { name: k.toUpperCase(), sig: k + '-sig', returns: 'R|' + k, desc: k + '-desc' }])),
  sessionExample: 'SESSION-EXAMPLE',
}


async function render(model: any, fn: () => void): Promise<string> {
  const { fs, vol } = memfs({})
  const log: any = { info() {}, warn() {}, debug() {}, trace() {}, error() {}, fatal() {} }
  log.child = () => log
  await Jostraca().generate({ fs: () => fs, folder: '/x', model, log }, () => {
    Project({ folder: 'p' }, () => Folder({ name: 'd' }, () => File({ name: 'out.md' }, fn)))
  })
  return String(vol.toJSON()['/x/p/d/out.md'] ?? '')
}


function entity(model: any, name: string): any {
  const ent = model.main.kit.entity[name]
  names(ent, ent.name)
  return ent
}


describe('readme files', () => {

  test('slotMedia reads each direction\'s media type and the smallest size bound', () => {
    const ent = {
      op: {
        load: { points: [
          { q: { $action: 'audio' }, rs: { kind: 'raw', media: 'audio/wav', binary: true }, bn: { max: 900 } },
          { q: { $action: 'other' }, rs: { kind: 'raw', media: 'image/png', binary: true } },
          { a: false, q: { $action: 'audio' }, rs: { kind: 'raw', media: 'audio/off', binary: true } },
        ] },
        update: { points: [
          { q: { $action: 'audio' }, rb: { kind: 'raw', media: 'audio/x-wav', binary: true }, bn: { max: 500 } },
        ] },
      },
    }
    const audio = entitySlots(ent).find((s: any) => 'audio' === s.name) as any
    deepStrictEqual(slotMedia(ent, audio), { read: 'audio/wav', write: 'audio/x-wav', max: 500 })
    deepStrictEqual(slotMedia(ent, entitySlots(ent).find((s: any) => 'other' === s.name) as any),
      { read: 'image/png' })
  })


  test('bodyNote names the binary feature only where the SDK has it', () => {
    const op = { points: [{ rb: { kind: 'raw', media: 'audio/wav', binary: true } }] }
    ok(bodyNote(op, { values: 'x', tier: 'streamed' }).includes('`binary` feature'))
    ok(bodyNote(op, { values: 'x', tier: 'streamed', feature: true }).includes('`binary` feature'))
    const without = bodyNote(op, { values: 'x', tier: 'streamed', feature: false })
    ok(!without.includes('binary'), without)
    ok(without.startsWith('Sends its body unencoded'), without)
  })


  test('bodyNote says where an operation declares no body', () => {
    const note = (points: any) => bodyNote({ points }, { values: 'x' })
    const none = 'Declares no request body: a call sends one, as JSON, only for a name that is ' +
      'none of the operation\'s arguments.\n\n'
    deepStrictEqual(note([{ m: 'POST', nb: true }]), none)
    deepStrictEqual(note([{ m: 'POST', nb: true }, { m: 'POST', a: false }]), none)
    // Nor where another endpoint declares one, the model does not say, or a GraphQL document goes out.
    deepStrictEqual(note([{ m: 'POST', nb: true }, { m: 'PUT', bf: ['title'] }]), '')
    deepStrictEqual(note([{ m: 'POST' }]), '')
    deepStrictEqual(note([{ m: 'POST', k: 'graphql', nb: true }]), '')
    deepStrictEqual(note([]), '')
  })


  test('bodyNote says where a body names no field', () => {
    const note = (points: any, action = '') => bodyNote({ points }, { values: 'x' }, action)
    const any = 'Declares a request body without naming its fields: a call may give any name, and each ' +
      'that is none of the operation\'s arguments goes out in the body, as JSON.\n\n'
    deepStrictEqual(note([{ m: 'PUT', bf: false }]), any)
    deepStrictEqual(note([{ m: 'PUT', bf: false }, { m: 'PUT', bf: ['title'], q: { $action: 'close' } }]), any)
    deepStrictEqual(note([{ m: 'PUT', bf: false }, { m: 'PUT', bf: ['title'] }]), '')
    deepStrictEqual(note([{ m: 'PUT', bf: false, q: { $action: 'close' } }], 'close'), '')
    deepStrictEqual(note([{ m: 'POST', k: 'graphql', bf: false }]), '')
  })


  test('fieldsComment ends an update\'s example, but one that declares no body', () => {
    const update = { points: [{ m: 'PUT', bf: ['title'] }, { m: 'PUT', nb: true }] }
    strictEqual(fieldsComment(update, 'update', '  // '), '  // Fields to update\n')
    strictEqual(fieldsComment(update, 'patch', '  (* ', ' *)'), '  (* Only the fields to change *)\n')
    strictEqual(fieldsComment({ points: [{ m: 'PUT', nb: true }] }, 'update', '  // '), '')
    strictEqual(fieldsComment(undefined, 'update', '  // '), '  // Fields to update\n')
  })


  test('the handle carries core\'s methods, then the feature\'s and its plugins\'', () => {
    const plain = makeModel(['ts'], undefined, CODEC_MODEL, ['test', 'log'])
    deepStrictEqual(fileMethods(plain, plain.main.kit.target.ts),
      { feature: false, plugins: [], methods: ['bytes', 'put'] })

    const bare = makeModel(['ts'], undefined, CODEC_MODEL, ['test', 'log', 'binary'])
    deepStrictEqual(fileMethods(bare, bare.main.kit.target.ts),
      { feature: true, plugins: [], methods: ['bytes', 'put', 'info'] })

    const full = makeModel(['ts'], undefined, withPlugins(PLUGINS), ['test', 'log', 'binary'])
    deepStrictEqual(fileMethods(full, full.main.kit.target.ts), {
      feature: true, plugins: PLUGINS,
      methods: ['bytes', 'put', 'info', 'save', 'saveInto', 'stream', 'open', 'pipe'],
    })
  })


  test('the reference shows the slots, the methods and both examples, and no feature without it', async () => {
    const model = makeModel(['ts'], undefined, CODEC_MODEL, ['test', 'log'])
    const audio = model.main.kit.entity.episode.op.load.points
      .find((pt: any) => 'audio' === pt.q?.$action)
    audio.bn = { max: 4096 }
    const target = model.main.kit.target.ts
    const out = await render(model, () =>
      ReadmeRefFiles({ target, entity: entity(model, 'episode'), lang: LANG }))

    ok(out.startsWith('### Files\n'), out)
    ok(out.includes('| `audio` | `load` | `update` | `audio/wav` | 4096 |'), out)
    ok(out.includes('Size bound (bytes)'), out)
    ok(out.includes('`HANDLE(audio)`'), out)
    ok(out.includes('| `bytes-sig` | `R\\|bytes` | bytes-desc |'), out)
    ok(out.includes('| `put-sig` | `R\\|put` | put-desc |'), out)
    ok(!out.includes('info-sig') && !out.includes('stream-sig'), out)
    ok(out.includes('```zz\nREAD-EXAMPLE\n```') && out.includes('```zz\nWRITE-EXAMPLE\n```'), out)
    ok(out.includes('CONTROL.'), out)
    ok(out.replace(/\s+/g, ' ').includes('applies to it. ' + HELD), out)
    ok(!/`binary`|Binary/.test(out), 'the feature is named in an SDK without it:\n' + out)

    const none = await render(model, () =>
      ReadmeRefFiles({ target, entity: { name: 'plain', op: {} }, lang: LANG }))
    strictEqual(none, '')
  })


  test('the reference lists a header or a cookie that a slot takes, and says from where', async () => {
    const taken = 'A slot\'s handle, or an upload session, takes it from the entity\'s match.'
    const model = makeModel(['ts'], undefined, CODEC_MODEL + '\n' + LEDGER_MODEL, ['test', 'log'])
    const target = model.main.kit.target.ts
    const out = await render(model, () =>
      ReadmeRefFiles({ target, entity: entity(model, 'ledger'), lang: LANG }))
    ok(out.startsWith('### Headers and cookies\n'), out)
    ok(out.replace(/\s+/g, ' ').includes('as the header or cookie named. ' + taken), out)
    ok(out.includes('| `x_region` | header `X-Region` | `load` (action `content`), `update` (action `content`) | Yes |'),
      out)
    ok(out.includes('| `viewer_token` | cookie `viewerToken` | `load` (action `content`) | No |'), out)

    // A plain operation's alone is its caller's to pass.
    const ledger = entity(model, 'ledger')
    for (const op of ['load', 'update']) {
      ledger.op[op].points.forEach((pt: any) => { delete pt.rs; delete pt.rb })
    }
    const plain = await render(model, () => ReadmeRefFiles({ target, entity: ledger, lang: LANG }))
    ok(plain.startsWith('### Headers and cookies\n') && !plain.includes(taken), plain)
  })


  test('with the feature, the reference lists what its plugins add', async () => {
    const model = makeModel(['ts'], undefined, withPlugins(['stream']), ['test', 'log', 'binary'])
    const target = model.main.kit.target.ts
    const out = await render(model, () =>
      ReadmeRefFiles({ target, entity: entity(model, 'artwork'), lang: LANG }))

    ok(out.includes('| (unnamed) | `load` | `update` | `image/png` |'), out)
    ok(!out.includes('Size bound'), out)
    for (const m of ['bytes', 'put', 'info', 'stream', 'open', 'pipe']) {
      ok(out.includes(m + '-sig'), m + ':\n' + out)
    }
    ok(!out.includes('save-sig'), out)
    ok(out.includes('While the `binary` feature is inactive, BYTES reads the whole content'), out)
    ok(out.includes('This SDK carries the `stream` plugin of the feature.'), out)
  })


  test('the README names an entity\'s slots and shows one call', async () => {
    const model = makeModel(['ts'], undefined, CODEC_MODEL, ['test', 'log'])
    const target = model.main.kit.target.ts
    const episode = await render(model, () =>
      ReadmeEntityFiles({ target, entity: entity(model, 'episode'), lang: LANG }))
    ok(episode.includes('`Episode` keeps file content beside its record, in its binary slot `audio`.'),
      episode)
    ok(episode.includes('Read the slot:\n\n```zz\nREAD-EXAMPLE\n```'), episode)

    const artwork = await render(model, () =>
      ReadmeEntityFiles({ target, entity: entity(model, 'artwork'), lang: { ...LANG, read: undefined } }))
    ok(artwork.includes('in its unnamed binary slot.'), artwork)
    ok(artwork.includes('Write the slot:\n\n```zz\nWRITE-EXAMPLE\n```'), artwork)
  })


  test('an example that gives If-Match `*` is followed by what that asks', async () => {
    const note = 'With `*` for `if_match`, the request succeeds only where a file is there\n' +
      'already; with that file\'s ETag, only while the file is unchanged.\n\n'
    const model = makeModel(['ts'], undefined, CODEC_MODEL, ['test', 'log'])
    const target = model.main.kit.target.ts
    const episode = entity(model, 'episode')
    const point = episode.op.update.points.find((pt: any) => 'audio' === pt.q?.$action)
    point.g = { ...point.g, header: [{ k: 'header', n: 'if_match', or: 'If-Match', r: true, t: '`$STRING`' }] }
    point.q = { ...point.q, exist: [...point.q.exist, 'if_match'] }

    const out = await render(model, () => ReadmeRefFiles({ target, entity: episode, lang: LANG }))
    ok(out.includes('```zz\nWRITE-EXAMPLE\n```\n\n' + note), out)
    strictEqual(out.split('With `*`').length, 2, out)

    const read = await render(model, () => ReadmeEntityFiles({ target, entity: episode, lang: LANG }))
    ok(read.includes('READ-EXAMPLE') && !read.includes('With `*`'), read)
    const written = await render(model, () =>
      ReadmeEntityFiles({ target, entity: episode, lang: { ...LANG, read: undefined } }))
    ok(written.includes('```zz\nWRITE-EXAMPLE\n```\n\n' + note + '[REFERENCE.md]'), written)
  })


  test('the features section names the entities with files, only with the feature', async () => {
    const on = makeModel(['ts'], undefined, CODEC_MODEL, ['test', 'log', 'binary'])
    const target = on.main.kit.target.ts
    const out = await render(on, () => ReadmeFeatures({ target }))
    ok(out.includes('In this SDK, `Artwork` and `Episode` keep file content in\nbinary slots'), out)

    const off = makeModel(['ts'], undefined, CODEC_MODEL, ['test', 'log'])
    const without = await render(off, () => ReadmeFeatures({ target: off.main.kit.target.ts }))
    ok(!without.includes('file content'), without)
  })


  test('the resume plugin adds the handle\'s token', () => {
    const model = makeModel(['ts'], undefined, withPlugins(['fs', 'resume']), ['test', 'log', 'binary'])
    deepStrictEqual(fileMethods(model, model.main.kit.target.ts), {
      feature: true, plugins: ['fs', 'resume'],
      methods: ['bytes', 'put', 'info', 'save', 'saveInto', 'token'],
    })
  })


  test('with the resume plugin, the reference shows the token, how a download resumes, and an example', async () => {
    const model = makeModel(['ts'], undefined, withPlugins(['fs', 'resume']), ['test', 'log', 'binary'])
    const target = model.main.kit.target.ts
    const out = await render(model, () =>
      ReadmeRefFiles({ target, entity: entity(model, 'episode'), lang: RESUMING }))
    const flat = out.replace(/\s+/g, ' ')

    ok(out.includes('| `token-sig` | `R\\|token` | token-desc |'), out)
    ok(flat.includes('INFO and TOKEN answer nothing, and every other method fails'), out)
    ok(flat.includes('With the `resume` plugin, a SAVE whose download breaks asks again'), out)
    ok(flat.includes('With KEEP, a SAVE that fails for good'), out)
    ok(flat.includes('which TOKEN returns and ERR-TOKEN carries'), out)
    ok(flat.includes('to SAVE as its RESUME-OPT option, from this client or another'), out)
    ok(out.includes('Resume a download:\n\n```zz\nRESUME-EXAMPLE\n```'), out)
    ok(!out.includes('Upload session'), out)
  })


  test('a target that resumes by a call of its own names the call, and no option of save', async () => {
    const model = makeModel(['ts'], undefined, withPlugins(['fs', 'resume']), ['test', 'log', 'binary'])
    const target = model.main.kit.target.ts
    const lang = { ...RESUMING, resumeOption: { keep: 'KEEP', call: 'RESUME-CALL', error: 'ERR-TOKEN' } }
    const out = await render(model, () =>
      ReadmeRefFiles({ target, entity: entity(model, 'episode'), lang }))
    const flat = out.replace(/\s+/g, ' ')

    ok(flat.includes('carries. Passed to RESUME-CALL, from this client or another, the token continues'), out)
    ok(!flat.includes('as its'), out)
  })


  test('without the resume plugin, or a target\'s rows for it, the reference says nothing of resuming', async () => {
    const without = makeModel(['ts'], undefined, withPlugins(['fs']), ['test', 'log', 'binary'])
    const off = await render(without, () =>
      ReadmeRefFiles({ target: without.main.kit.target.ts, entity: entity(without, 'episode'), lang: RESUMING }))
    ok(!/token|TOKEN|resum|RESUME|KEEP/.test(off), off)

    const model = makeModel(['ts'], undefined, withPlugins(['fs', 'resume']), ['test', 'log', 'binary'])
    const unported = await render(model, () =>
      ReadmeRefFiles({ target: model.main.kit.target.ts, entity: entity(model, 'episode'), lang: LANG }))
    const before = await render(without, () =>
      ReadmeRefFiles({ target: without.main.kit.target.ts, entity: entity(without, 'episode'), lang: LANG }))
    strictEqual(unported.replace('`fs` and `resume` plugins', '`fs` plugin'), before)
  })


  // Speech answers its file to a plain create, bill to an action of each operation, and macro takes
  // what it runs as its body. Clip keeps an audio beside a preview that a create answers.
  const clipPoint = (m: string, action: string, more: any) => ({
    m, o: '/clip/{id}/' + action, s: [{ lit: 'clip' }, { var: 'id' }, { lit: action }], q: { $action: action, exist: ['id'] },
    g: { params: [{ k: 'param', n: 'id', or: 'id', r: true, t: '`$STRING`' }] }, ...more,
  })
  const AUDIO = { kind: 'raw', media: 'audio/mpeg', binary: true }
  const MADE = CODEC_MODEL + madeFileEntities() + `
main: kit: entity: clip: ${JSON.stringify({
    alias: { field: {} }, name: 'clip', id: { field: 'id', name: 'id' }, fields: { id: { h: 'id', n: 'id', r: false, t: '`$STRING`' } },
    op: {
      load: { name: 'load', points: [clipPoint('GET', 'audio', { rs: AUDIO })] },
      update: { name: 'update', points: [clipPoint('PUT', 'audio', { rb: AUDIO })] },
      create: { name: 'create', points: [clipPoint('POST', 'preview', { bf: ['length'], br: ['length'], rs: AUDIO })] },
    },
  })}
main: kit: flow: BasicClipFlow: { entity: "clip", kind: "basic", name: "BasicClipFlow", step: [] }
`

  const flat = (text: string) => text.replace(/\s+/g, ' ')
  const SENT = 'sends the entity\'s match as the data of that operation'
  const examples = (text: string) => text.match(/\w+-EXAMPLE/g)


  test('the reference says of a slot that data reads what it sends, and what it refuses', async () => {
    const written = async (features: string[], plugins: string[]) => {
      const model = makeModel(['ts'], undefined, MADE + withPlugins(plugins).slice(CODEC_MODEL.length), features)
      const target = model.main.kit.target.ts
      return async (name: string) =>
        await render(model, () => ReadmeRefFiles({ target, entity: entity(model, name), lang: RESUMING }))
    }

    const core = await written(['test', 'log'], [])
    const speech = await core('speech')
    ok(flat(speech).includes('### Files An operation of this entity answers a file, which a binary slot reads.'), speech)
    ok(speech.includes('`HANDLE()`') && speech.includes('| (unnamed) | `create` |  | `audio/mpeg` |'), speech)
    ok(flat(speech).includes('A slot read by `create` ' + SENT), speech)
    ok(speech.includes('Read the file that `create` answers:\n\n```zz\nMADE-EXAMPLE\n```'), speech)
    deepStrictEqual(examples(speech), ['MADE-EXAMPLE'])
    ok(!/one piece|binary_range_invalid|`binary`/.test(speech), speech)

    const bill = await core('bill')
    ok(flat(bill).includes('Operations of this entity answer files, which binary slots read.'), bill)
    for (const [slot, op] of [['archive', 'remove'], ['crop', 'patch'], ['render', 'create'], ['sign', 'update'],
      ['stamp', 'create']]) {
      ok(bill.includes('| `' + slot + '` | `' + op + '` |  |'), slot + ':\n' + bill)
    }
    ok(flat(bill).includes('A slot read by `remove`, `patch`, `create` or `update` ' + SENT), bill)

    const macro = await core('macro')
    ok(macro.includes('| `run` | `create` | `create` | `text/plain` |'), macro)
    deepStrictEqual(examples(macro), ['MADE-EXAMPLE', 'WRITE-EXAMPLE'])

    const clip = await core('clip')
    ok(flat(clip).includes('This entity keeps file content in binary slots beside its record.'), clip)
    ok(clip.includes('`HANDLE(audio)`') && clip.includes('| `preview` | `create` |  | `audio/mpeg` |'), clip)
    deepStrictEqual(examples(clip), ['READ-EXAMPLE', 'MADE-EXAMPLE', 'WRITE-EXAMPLE'])

    const PIECE = 'The file comes back in one piece. '
    const bare = await written(['test', 'log', 'binary'], [])
    ok(flat(await bare('speech')).includes(PIECE + 'A range is refused before anything is sent, with ' +
      '`binary_range_invalid`.'), await bare('speech'))

    const full = await written(['test', 'log', 'binary'], ['fs', 'resume'])
    const refused = PIECE + 'A range, a resume token and a partial file to keep are refused before anything is ' +
      'sent, with `binary_range_invalid` or `binary_resume_invalid`.'
    for (const [name, resumes] of [['speech', false], ['bill', false], ['clip', true]] as [string, boolean][]) {
      const text = await full(name)
      ok(flat(text).includes(refused), text)
      // No token of a slot that is not resumed, and no word on how one is.
      strictEqual(text.includes('token-sig'), resumes, text)
      strictEqual(text.includes('RESUME-EXAMPLE'), resumes, text)
      strictEqual(text.includes('refuses a range'), resumes, text)
    }
    ok(!flat(await full('artwork')).includes(PIECE), await full('artwork'))
  })


  test('the README shows how data reads a file, beside a slot that a load reads and alone', async () => {
    const model = makeModel(['ts'], undefined, MADE, ['test', 'log'])
    const target = model.main.kit.target.ts
    const shown = async (name: string) =>
      await render(model, () => ReadmeEntityFiles({ target, entity: entity(model, name), lang: LANG }))

    const speech = await shown('speech')
    ok(flat(speech).includes('An operation of `Speech` answers a file, which its unnamed binary slot reads.'), speech)
    ok(flat(speech).includes('`HANDLE()`, sends the entity\'s match as the data of `create`, and reads them.'), speech)
    deepStrictEqual(examples(speech), ['MADE-EXAMPLE'])

    const bill = await shown('bill')
    ok(flat(bill).includes('Operations of `Bill` answer files, which its binary slots `archive`, `crop`, `render`, ' +
      '`sign` and `stamp` read.'), bill)

    const clip = await shown('clip')
    ok(flat(clip).includes('`Clip` keeps file content beside its record, in its binary slot `audio`.'), clip)
    ok(flat(clip).includes('What `create` answers is a file too, which its binary slot `preview` reads. The handle ' +
      SENT), clip)
    deepStrictEqual(examples(clip), ['READ-EXAMPLE'])

    // The first entity with a slot, and each that only a handle calls.
    const names = (...list: string[]) => fileEntities(list.map((name) => entity(model, name))).map((e) => e.name)
    deepStrictEqual(names('planet', 'clip', 'artwork', 'bill', 'macro', 'speech'), ['clip', 'macro', 'speech'])
    deepStrictEqual(names('planet', 'speech', 'artwork'), ['speech'])
    deepStrictEqual(names('planet'), [])
  })


  test('a session entity gets its upload session section, only with its dialect\'s plugin', async () => {
    const model = makeModel(['ts'], undefined,
      withPlugins(['fs', 'resume', 'session-tus'], SESSION_MODEL), ['test', 'log', 'binary'])
    const target = model.main.kit.target.ts
    const upload = await render(model, () =>
      ReadmeRefSession({ target, entity: entity(model, 'upload'), lang: RESUMING }))
    ok(upload.startsWith('### Upload session\n'), upload)
    strictEqual(await render(model, () =>
      ReadmeRefFiles({ target, entity: entity(model, 'upload'), lang: RESUMING })), upload)
    ok(upload.replace(/\s+/g, ' ').includes('an upload that survives a broken connection, in `tus` 1.0.0.'), upload)
    ok(upload.replace(/\s+/g, ' ').includes('applies to each request. ' + HELD), upload)
    for (const m of ['ssend', 'stoken', 'sresume']) {
      ok(upload.includes('| `' + m + '-sig` | `R\\|' + m + '` | ' + m + '-desc |'), m + ':\n' + upload)
    }
    ok(upload.includes('SSEND finishes only when the server confirms'), upload)
    ok(upload.includes('```zz\nSESSION-EXAMPLE\n```'), upload)

    // The IETF dialect's plugin is not active, so its entity gets nothing.
    strictEqual(await render(model, () =>
      ReadmeRefSession({ target, entity: entity(model, 'part'), lang: RESUMING })), '')
    // An entity with a slot is no session.
    strictEqual(await render(model, () =>
      ReadmeRefSession({ target, entity: entity(model, 'episode'), lang: RESUMING })), '')
    // A target that supplies no session rows shows none.
    strictEqual(await render(model, () =>
      ReadmeRefSession({ target, entity: entity(model, 'upload'), lang: LANG })), '')

    const without = makeModel(['ts'], undefined, withPlugins(['fs'], SESSION_MODEL),
      ['test', 'log', 'binary'])
    strictEqual(await render(without, () => ReadmeRefSession({
      target: without.main.kit.target.ts, entity: entity(without, 'upload'), lang: RESUMING })), '')
  })

  const LINKING: any = {
    ...LANG, far: 'FAR(url)',
    methods: { ...LANG.methods, link: { name: 'LINK', sig: 'link-sig', returns: 'R|link', desc: 'link-desc' } },
  }

  test('a slot that a link moves says so, and what of it is the caller\'s to give', async () => {
    const model = makeModel(['ts'], undefined, withPlugins(['fs', 'indirect'], INDIRECT_MODEL), ['test', 'log', 'binary'])
    const target = model.main.kit.target.ts
    const { methods, links } = fileMethods(model, target) as any
    ok(methods.includes('link') && links.includes('read'), JSON.stringify({ methods, links }))

    const out = await render(model, () => ReadmeRefFiles({ target, entity: entity(model, 'clip'), lang: LINKING }))
    const flat = out.replace(/\s+/g, ' ')
    for (const row of ['| `audio` | `load` (action `audio_link`), by a link |', '| `cover` | `load`, by a link |',
      '| `export` | `update` (action `export_link`), by a link |', '| `preview` | `create`, by a link |']) {
      ok(out.includes(row), row + '\n' + out)
    }
    ok(/^\| `cover` \|.*\| `image\/\*` \|$/m.test(out), out)
    ok(out.includes('| `link-sig` | `R\\|link` | link-desc |'), out)
    const link = { ...LINKING.methods.link, sig: "link('a' | 'b')" }
    const either = { ...LINKING, methods: { ...LINKING.methods, link } }
    ok((await render(model, () => ReadmeRefFiles({ target, entity: entity(model, 'clip'), lang: either })))
      .includes("| `link('a' \\| 'b')` | `R\\|link` | link-desc |"))
    ok(flat.includes('read by a link: an operation answers with the URL of the file'), out)
    ok(flat.includes('The link of `preview` is only in the record that its operation answered with'), out)
    ok(flat.includes('For a file at a URL that you hold, FAR(url) has these methods too, except `link()`.'), out)
    ok(flat.includes('fails with `binary_feature_inactive`, as BYTES and PUT do for a slot moved by a link.'), out)

    const read = await render(model, () => ReadmeEntityFiles({ target, entity: entity(model, 'clip'), lang: LINKING }))
    ok(read.includes('in its binary slots `audio`, `cover`, `export`, `poster` and `preview`.'), read)
    ok(read.includes('Read the slot:\n\n```zz\nREAD-EXAMPLE\n```'), read)
  })


  test('a slot that a link writes says so, what ends the write, and from which size', async () => {
    const model = makeModel(['ts'], undefined, withPlugins(['fs', 'indirect'], INDIRECT_MODEL), ['test', 'log', 'binary'])
    const target = model.main.kit.target.ts
    deepStrictEqual((fileMethods(model, target) as any).links, ['read', 'write'])
    const files = async (name: string) =>
      render(model, () => ReadmeRefFiles({ target, entity: entity(model, name), lang: { ...LINKING, farOptions: 'FAR-OPTIONS' } }))

    const clip = await files('clip')
    const flat = clip.replace(/\s+/g, ' ')
    for (const row of ['(action `audio_link`), by a link | `create` (action `audio_upload_link`), by a link |',
      '| `cover` | `load`, by a link | `load`, by a link |', '(action `export_link`), by a link |  |',
      '| `preview` | `create`, by a link | `create`, by a link |']) {
      ok(clip.includes(row), row + '\n' + clip)
    }
    ok(flat.includes('The slots `audio`, `cover` and `preview` are written by a link: an operation answers with a ' +
      'URL that takes the file'), clip)
    strictEqual(flat.split('After it uploads').length, 2, clip)
    ok(flat.includes('After it uploads `audio`, the handle calls `update` (action `audio_done`), which ends the upload.'), clip)
    ok(flat.includes('The link of `preview` is only in'), clip)
    ok(flat.includes('too, except `link()`. FAR-OPTIONS '), clip)

    const reel = (await files('reel')).replace(/\s+/g, ' ')
    ok(reel.includes('| `master` | `load` | `update`; above the size bound, `update` (action `master_upload_link`), ' +
      'by a link | `application/octet-stream` | 2097152 |'), reel)
    ok(reel.includes('The slot `master` is written by a link where the file is above the size bound: an operation'), reel)
    ok(!/read by a link|After it uploads|moved by a link|only in the record/.test(reel), reel)
    ok(reel.includes('| `link-sig` |'), reel)
  })


  test('without the plugin, or in a target that has none, nothing is said of links', async () => {
    const files = async (model: any, target: any, name: string) =>
      await render(model, () => ReadmeRefFiles({ target, entity: entity(model, name), lang: LINKING })) +
      await render(model, () => ReadmeEntityFiles({ target, entity: entity(model, name), lang: LINKING }))
    for (const [name, plugins] of [['ts', ['fs']], ['go', ['fs', 'indirect']]] as [string, string[]][]) {
      const model = makeModel([name], undefined, withPlugins(plugins, INDIRECT_MODEL), ['test', 'log', 'binary'])
      const target = model.main.kit.target[name]
      deepStrictEqual(fileMethods(model, target),
        { feature: true, plugins: ['fs'], methods: ['bytes', 'put', 'info', 'save', 'saveInto'] }, name)
      strictEqual(await files(model, target, 'clip'), '', name)
      const episode = await files(model, target, 'episode')
      ok(episode.includes('save-sig') && !/link/i.test(episode), name + ':\n' + episode)
      const features = await render(model, () => ReadmeFeatures({ target }))
      ok(features.includes('`Artwork`, `Episode` and `Reel` keep file content'), name + ':\n' + features)
    }
  })


  // An entity called what an example calls its handle or its content would be
  // declared again by the example that shows it.
  test('a file example names its entity apart from its own variables', () => {
    const locals = ['client', 'client_', 'handle', 'content']
    const ts = bundledLanguage('ts')
    strictEqual(fileExampleVarName('artwork', ts, locals), 'artwork')
    strictEqual(fileExampleVarName('content', ts, locals), 'content_')
    strictEqual(fileExampleVarName('handle', bundledLanguage('go'), locals), 'handle_')
    strictEqual(fileExampleVarName('client', ts, locals), 'client__')
    strictEqual(fileExampleVarName('content', ts, []), 'content')
  })
})
