import { test, describe } from 'node:test'
import { strictEqual, deepStrictEqual, ok } from 'node:assert'

import { Jostraca, Project, Folder, File, names } from 'jostraca'
import { memfs } from 'memfs'

import {
  ReadmeRefFiles, ReadmeEntityFiles, bodyNote, fieldsComment, fileMethods, slotMedia, entitySlots,
  fileExampleVarName,
} from '../dist/sdkgen.js'
import { ReadmeFeatures } from '../dist/cmp/ReadmeFeatures.js'
import { ReadmeRefSession } from '../dist/cmp/ReadmeFiles.js'

import { bundledLanguage, makeModel } from './generateharness'
import {
  CODEC_MODEL, INDIRECT_MODEL, LEDGER_MODEL, LINK_SESSION_MODEL, PARTS_SESSION_MODEL, SESSION_MODEL,
} from './codeccases'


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

  describe('an upload in parts', () => {
    const IN_PARTS = ['digest', 'indirect', 'session-parts']
    const SHAPES = ['batch', 'bundle', 'crate', 'relay', 'tape']
    const inParts = (plugins = IN_PARTS, extra = '', prepare?: (entity: any) => void) =>
      makeModel(['ts'], undefined, withPlugins(plugins, PARTS_SESSION_MODEL + extra), ['test', 'log', 'binary'],
        undefined, undefined, (model: any) => prepare?.(model.main.kit.entity))
    const section = async (model: any, name: string, lang = RESUMING) => (await render(model, () =>
      ReadmeRefSession({ target: model.main.kit.target.ts, entity: entity(model, name), lang }))).replace(/\s+/g, ' ')
    const shown = async (model: any) => {
      const out: string[] = []
      for (const name of SHAPES) {
        if ('' !== await section(model, name)) out.push(name)
      }
      return out
    }

    test('its section says what send() calls, how large a part is, what goes again, and how to give it up', async () => {
      const model = inParts()
      const said: Record<string, string[]> = {}
      for (const name of SHAPES) {
        const [head, rows, rest] = (await section(model, name))
          .split(/(?=\| Method \|)|(?<=\| resume-desc \|) (?=SSEND)|(?<=\| sresume-desc \|) /).filter((one) => '' !== one)
        strictEqual(head, '### Upload session This entity is an upload session: an upload that survives a broken ' +
          'connection, in numbered parts. Beside its operations it has three methods, which drive the upload through ' +
          'the API\'s operations, so every pipeline hook and every active feature applies to each call. Each takes its ' +
          'arguments from the entity\'s record, from what the entity was created or loaded with, and from its match. ')
        for (const m of ['ssend', 'stoken', 'sresume']) {
          ok(rows.includes('| `' + m + '-sig` | `R\\|' + m + '` | ' + m + '-desc |'), m + ':\n' + rows)
        }
        const [note, example] = rest.split(' Send content, and resume the upload from its token: ')
        ok(example.startsWith('```zz SESSION-EXAMPLE ```'), name + ': ' + example)
        said[name] = note.split(/(?<=\.) /)
      }
      const every = said.tape.filter((one) => SHAPES.every((name) => said[name].includes(one)))
      deepStrictEqual(every, [
        'A part that fails goes again, until as many attempts in a row have failed as the feature\'s ' +
          '`session.attempts` option allows.',
        'Where the upload fails for good, pass what STOKEN answers to SRESUME, in this client or another: ' +
          'its SSEND with the same content sends the rest.',
        'A resumed session refuses, with `binary_resume_invalid` before any part, content whose size differs from ' +
          'the session\'s, or whose bytes up to the token\'s offset, where they can be read again, differ from ' +
          'those the token binds.',
      ])
      deepStrictEqual(Object.fromEntries(SHAPES.map((name) => [name, said[name].filter((one) => !every.includes(one))])), {
        batch: [
          'SSEND cuts the content into parts and calls `create` of `Slice` for each.',
          'Once every part is there, it calls `create` (action `complete`), which completes the upload.',
          'Each part but the last is as large as the feature\'s `session.chunk` option says, within the limits of the API.',
          'To give the upload up instead, call `create` (action `cancel`).',
        ],
        bundle: [
          'SSEND cuts the content into parts and calls `create` of `Piece` for each, and uploads the part to the ' +
            'link that it answers with.',
          'Once every part is there, it calls `create` of `Film`, which completes the upload.',
          'Each part but the last is as large as the record\'s `part_size` says.',
          'Where the API refuses to complete the upload, each part that `list` of `Piece` does not name goes again, once.',
          'To give the upload up instead, call `remove`.',
        ],
        crate: [
          'SSEND cuts the content into parts and calls `update` for each.',
          'Once every part is there, it calls `create` (action `commit`), which completes the upload.',
          'Each part but the last is as large as the record\'s `part_size` says.',
          'Where the API refuses to complete the upload, each part that `list` of `CratePart` does not name goes again, once.',
          'To give the upload up instead, call `remove`.',
        ],
        relay: [
          'SSEND cuts the content into parts and calls `load` of `Gate` for each, and uploads the part to the ' +
            'link that it answers with.',
          'Once every part is there, it calls `create` (action `finish`), which completes the upload.',
          'Each part but the last is as large as the record\'s `ticket.chunk` says.',
          'To give the upload up instead, call `remove`.',
        ],
        tape: [
          'SSEND cuts the content into parts and calls `update` for each.',
          'The last part completes the upload.',
          'Each part but the last is as large as the feature\'s `session.chunk` option says.',
        ],
      })
      strictEqual(await section(model, 'crate', LANG), '', 'a target that supplies no session rows shows some')
    })


    test('a part of a size that the model fixes has it stated, and a list of parts plays no role without a completion',
      async () => {
        const model = inParts(IN_PARTS, '', ({ tape }) => {
          Object.assign(tape.session, { size: { part: 524288, min: 1024 }, held: { entity: 'crate_part', op: 'list' } })
        })
        const text = await section(model, 'tape')
        ok(text.includes(' Each part but the last has 524288 bytes. '), text)
        ok(!/API refuses to complete/.test(text), text)
        ok(/API refuses to complete/.test(await section(model, 'crate')))
      })


    test('its section is there only with each plugin that the upload needs', async () => {
      const found: Record<string, string[]> = {}
      for (const plugins of [IN_PARTS, ['digest', 'session-parts'], ['indirect', 'session-parts'], ['digest', 'indirect']]) {
        found[plugins.join()] = await shown(inParts(plugins))
      }
      deepStrictEqual(found, {
        'digest,indirect,session-parts': SHAPES, 'digest,session-parts': ['batch', 'crate', 'tape'],
        'indirect,session-parts': ['batch', 'bundle', 'relay', 'tape'], 'digest,indirect': [],
      })
      const hashed = async (fields: any, item?: any) => shown(inParts(['indirect', 'session-parts'], '', ({ batch }) => {
        Object.assign(batch.session.complete, { fields, ...(null == item ? {} : { item }) })
      }))
      deepStrictEqual(await shown(inParts(['indirect', 'session-parts'], '', ({ batch }) => {
        batch.session.part.fields.sum = '{sha1:hex}'
      })), ['bundle', 'relay', 'tape'])
      for (const [fields, item] of [[{ md5: '{md5:hex}' }], [{}, '{sha256}'], [{}, { sum: 'sha={sha512}' }]]) {
        deepStrictEqual(await hashed(fields, item), ['bundle', 'relay', 'tape'], JSON.stringify([fields, item]))
      }
      deepStrictEqual(await hashed({ size: '{size}' }, { no: '{number}' }), ['batch', 'bundle', 'relay', 'tape'])
    })


    test('what the model switches off goes from its section, or takes that with it', async () => {
      const off = (...paths: string[]) =>
        inParts(IN_PARTS, paths.map((path) => `\nmain: kit: entity: ${path}: active: false`).join(''))
      const less = off('crate: op: remove', 'piece: op: list')
      ok(/API refuses to complete/.test(await section(less, 'crate')) && !/give the upload up/.test(await section(less, 'crate')))
      ok(!/API refuses to complete/.test(await section(less, 'bundle')) && /give the upload up/.test(await section(less, 'bundle')))
      deepStrictEqual(await shown(less), SHAPES)
      deepStrictEqual(await shown(off('crate: op: update', 'slice', 'film', 'relay: session')), ['tape'])
    })


    test('it has an example only where the create that a page shows opens it', async () => {
      const example = async (prepare: (entity: any) => void) =>
        (await section(inParts(IN_PARTS, '', prepare), 'batch')).includes('SESSION-EXAMPLE')
      const points = ({ batch }: any) => batch.op.create.points
      strictEqual(await example(() => {}), true)
      strictEqual(await example((all) => { points(all).shift() }), false, 'an action opens none')
      const lone = (all: any) => {
        const [, complete] = points(all).splice(0, 3)
        delete complete.q.$action
        delete all.batch.session.complete.action
        points(all).push(complete)
      }
      strictEqual(await example((all) => { lone(all); delete all.batch.session.complete }), true)
      strictEqual(await example(lone), false, 'nor does the endpoint that completes it')
    })


    test('its example says what it gives for an entity tag that an operation of the upload requires', async () => {
      const tagged = async (op: string) => /With `\*` for `if_match`/.test(await section(inParts(IN_PARTS, '', ({ crate, crate_part }) => {
        const [point] = ({ ...crate.op, list: crate_part.op.list } as any)[op]?.points ?? []
        point?.g.header?.push({ k: 'header', n: 'if_match', or: 'If-Match', r: true, t: '`$STRING`' })
      }), 'crate'))
      deepStrictEqual([await tagged('none'), await tagged('update')], [false, true])
    })


    test('fileMethods holds the entities for a target that sends one, and else nothing of it', () => {
      const model = inParts()
      const { ts } = model.main.kit.target
      strictEqual(fileMethods(model, ts).parts.piece, model.main.kit.entity.piece)
      strictEqual('parts' in fileMethods(inParts(['digest', 'indirect']), ts), false)
      const go = makeModel(['go'], undefined, withPlugins(IN_PARTS, PARTS_SESSION_MODEL), ['test', 'log', 'binary'])
      strictEqual('parts' in fileMethods(go, go.main.kit.target.go), false)
    })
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
    for (const row of ['| `audio` | `load` (action `audio`), by a link |', '| `cover` | `load`, by a link |',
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
    ok(flat.includes('For a file at a URL that you hold, FAR(url) has these methods too, except LINK.'), out)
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
    for (const row of ['(action `audio`), by a link | `create` (action `audio_upload_link`), by a link |',
      '| `cover` | `load`, by a link | `load`, by a link |', '(action `export_link`), by a link |  |',
      '| `preview` | `create`, by a link | `create`, by a link |']) {
      ok(clip.includes(row), row + '\n' + clip)
    }
    ok(flat.includes('The slots `audio`, `cover` and `preview` are written by a link: an operation answers with a ' +
      'URL that takes the file'), clip)
    strictEqual(flat.split('After it uploads').length, 2, clip)
    ok(flat.includes('After it uploads `audio`, the handle calls `update` (action `audio_done`), which ends the upload. ' +
      'A program that uploads the file itself makes that call, with what the `complete` of the link holds.'), clip)
    ok(flat.includes('The link of `preview` is only in'), clip)
    ok(flat.includes('too, except LINK. FAR-OPTIONS '), clip)

    const reel = (await files('reel')).replace(/\s+/g, ' ')
    ok(reel.includes('| `master` | `load` | `update`; above the size bound, `update` (action `master_upload_link`), ' +
      'by a link | `video/mp4` | 2097152 |'), reel)
    ok(reel.includes('The slot `master` is written by a link where the file is above the size bound: an operation'), reel)
    ok(!/read by a link|After it uploads|moved by a link|only in the record/.test(reel), reel)
    ok(reel.includes('| `link-sig` |'), reel)
  })


  test('a link that no call of the handle takes is said to be there, and what ends its upload', async () => {
    const free = INDIRECT_MODEL.replace('bn: { max: 2097152 }', '')
    const ended = 'url: "url", slot: "master", dir: "write", '
    const reference = async (text: string) => {
      const model = makeModel(['ts'], undefined, withPlugins(['fs', 'indirect'], text), ['test', 'log', 'binary'])
      const out = await render(model, () => ReadmeRefFiles({
        target: model.main.kit.target.ts, entity: entity(model, 'reel'), lang: LINKING }))
      return out.replace(/\s+/g, ' ')
    }
    const aside = 'Operations also answer with a link to write `master`. The handle moves those bytes directly, and LINK ' +
      'resolves to the link, for a program that hands the transfer to a browser or to another process. '
    const far = 'For a file at a URL that you hold, FAR(url) has these methods too, except LINK.'

    const one = await reference(free)
    ok(one.includes('| `master` | `load` | `update` | `video/mp4` | ' + aside + far), one)
    ok(one.includes('| `link-sig` | `R\\|link` | link-desc |') && !/by a link|A host that is not|args/.test(one), one)
    const both = await reference(free.replace(ended, ended + 'complete: { op: "update", action: "master_done" }, '))
    ok(both.includes('another process. Once `master` is uploaded by its link, call `update` (action `master_done`) ' +
      'with what the `complete` of the link holds, which ends the upload. ' + far), both)
    ok(!(await reference(INDIRECT_MODEL)).includes('Operations also answer'))
  })


  test('without the plugin, or in a target that has none, nothing is said of links', async () => {
    const files = async (model: any, target: any, name: string) =>
      await render(model, () => ReadmeRefFiles({ target, entity: entity(model, name), lang: LINKING })) +
      await render(model, () => ReadmeEntityFiles({ target, entity: entity(model, name), lang: LINKING }))
    for (const [name, plugins] of [['ts', ['fs']], ['go', ['fs', 'indirect']]] as [string, string[]][]) {
      const model = makeModel([name], undefined, withPlugins(plugins, INDIRECT_MODEL), ['test', 'log', 'binary'])
      const target = model.main.kit.target[name]
      if ('ts' !== name) {
        delete model.main.kit.feature.binary.plugin.indirect.def[name]
      }
      deepStrictEqual(fileMethods(model, target),
        { feature: true, plugins: ['fs'], methods: ['bytes', 'put', 'info', 'save', 'saveInto'] }, name)
      strictEqual(await files(model, target, 'clip'), '', name)
      const episode = await files(model, target, 'episode')
      ok(episode.includes('save-sig') && !/link/i.test(episode), name + ':\n' + episode)
      const features = await render(model, () => ReadmeFeatures({ target }))
      ok(features.includes('`Artwork`, `Episode` and `Reel` keep file content'), name + ':\n' + features)
    }
  })


  const DIALECT_PLUGINS = ['session-google', 'session-graph', 'session-rufh', 'session-tus']

  const UPLOADING: any = {
    ...LINKING,
    methods: { ...LINKING.methods, token: { name: 'TOKEN', sig: 'token-sig', returns: 'R|token', desc: 'token-desc' } },
    upload: { resume: 'RESUME-OPT', abort: 'ABORT(token)', far: 'FAR-SESSION', example: 'UPLOAD-EXAMPLE' },
  }

  const hauled = (plugins: string[], extra = '') => {
    const model = makeModel(['ts'], undefined, withPlugins(plugins, LINK_SESSION_MODEL + extra), ['test', 'log', 'binary'])
    const target = model.main.kit.target.ts
    const flat = async (what: any, lang: any) =>
      (await render(model, () => what({ target, entity: entity(model, 'haul'), lang }))).replace(/\s+/g, ' ')
    return { target, model, reference: (lang: any) => flat(ReadmeRefFiles, lang),
      readme: (lang: any) => flat(ReadmeEntityFiles, lang) }
  }

  const RULE = 'Without that option PUT writes only to a session that holds nothing yet: one with bytes in it is ' +
    'refused with `binary_session_conflict`.'


  test('a slot written in an upload session says in whose protocol, and how its upload goes on', async () => {
    const { model, target, reference, readme } = hauled(['fs', 'indirect', 'resume', ...DIALECT_PLUGINS])
    deepStrictEqual((fileMethods(model, target) as any).sessions, ['tus', 'ietf', 'graph', 'google'])

    const ref = await reference(UPLOADING)
    for (const row of [
      '| `content` | `load` | `update`; above the size bound, `update` (action `content_session`), by a link or in an ' +
        'upload session | `application/octet-stream` | 2097152 |',
      '| `draft` | | `load`, in an upload session |', '| `intake` | | `create`, in an upload session |',
      '| `film` | `load`, by a link | `create` (action `film_session`), in an upload session |',
      '| `sound` | | `create` (action `sound_session`), in an upload session |']) {
      ok(ref.includes(row), row + '\n' + ref)
    }
    const said = ['The slots `content`, `draft`, `film`, `intake` and `sound` are written in an upload session ' +
      '(`content` where the file is above the size bound): an operation answers with the URL of the session, and the ' +
      'handle sends the file there in appends, in the same call. ' +
      'The session of `content` and `film` is in the protocol of Microsoft Graph. ' +
      'The session of `draft` is in the protocol of the IETF draft "Resumable Uploads for HTTP". ' +
      'The session of `intake` is in the protocol of `tus` 1.0.0. The session of `sound` is in the protocol of Google. ' +
      'For `content`, a URL in the answer that takes the whole file comes first. After a failed append the handle asks ' +
      'the session how much it holds and goes on from there, as often as the feature\'s `session.attempts` option allows. ' +
      'Where the upload fails for good, TOKEN answers what takes it up again: PUT with it as the RESUME-OPT option, ' +
      'from this client or another, sends the rest of the same file to the same session. ABORT(token) ends the session ' +
      'instead. The token holds the URL of the session, which is a secret. ' + RULE,
    'The slot `content` is written by a link where the file is above the size bound: an operation answers with a URL ' +
      'that takes the file',
    'After it uploads `film`, the handle calls `update` (action `film_done`), which ends the upload.',
    'The handle asks for another link to a file where one is refused',
    'The link of `intake` is only in the record that its operation answered with',
    'too, except LINK. Where the URL is an upload session\'s, FAR-SESSION names the protocol: `tus` (`tus` 1.0.0), ' +
      '`ietf` (the IETF draft "Resumable Uploads for HTTP"), `graph` (Microsoft Graph) or `google` (Google).']
    for (const one of said) {
      strictEqual(ref.split(one).length, 2, one + '\n' + ref)
    }
    ok(ref.includes('Write a slot: ```zz WRITE-EXAMPLE ``` '), ref)
    ok(ref.includes('Write a slot in an upload session: ```zz UPLOAD-EXAMPLE ``` '), ref)
    ok(ref.includes('| `token-sig` | `R\\|token` | token-desc |'), ref)

    const short = await readme(UPLOADING)
    strictEqual(short.split(said[0]).length, 2, short)
    ok(short.includes('Write a slot in an upload session: ```zz UPLOAD-EXAMPLE ``` [REFERENCE.md]'), short)

    // The example that a slot's write shows already is not shown again.
    for (const page of [reference, readme]) {
      const once = await page({ ...UPLOADING, read: undefined, write: 'UPLOAD-EXAMPLE' })
      strictEqual(once.split('UPLOAD-EXAMPLE').length, 2, once)
    }
  })


  test('a slot\'s token has its row without the resume plugin, which alone resumes a download', async () => {
    const without = await hauled(['fs', 'indirect', 'session-graph']).reference({ ...RESUMING, ...UPLOADING })
    ok(without.includes('| `token-sig` | `R\\|token` | token-desc |'), without)
    ok(without.includes('INFO and TOKEN answer nothing'), without)
    ok(!/RESUME-EXAMPLE|KEEP/.test(without), without)
    const resumes = await hauled(['fs', 'indirect', 'resume', 'session-graph']).reference({ ...RESUMING, ...UPLOADING })
    ok(resumes.includes('RESUME-EXAMPLE') && resumes.includes('KEEP'), resumes)
    strictEqual(resumes.split('| `token-sig` |').length, 2, resumes)
  })


  test('nothing is said of an upload session in a dialect whose plugin is off, nor without a target\'s words', async () => {
    const graph = hauled(['fs', 'indirect', 'session-graph'])
    deepStrictEqual((fileMethods(graph.model, graph.target) as any).sessions, ['graph'])
    const only = await graph.reference(UPLOADING) + await graph.readme(UPLOADING)
    ok(only.includes('The slots `content` and `film` are written in an upload session'), only)
    ok(only.includes('The session is in the protocol of Microsoft Graph.'), only)
    ok(only.includes('FAR-SESSION names the protocol: `graph` (Microsoft Graph).'), only)
    ok(!/Google|IETF|tus|draft|intake|sound/.test(only), only)

    for (const plugins of [['fs', 'indirect'], ['fs', ...DIALECT_PLUGINS]]) {
      const { model, target, reference, readme } = hauled(plugins)
      ok(0 === ((fileMethods(model, target) as any).sessions ?? []).length, plugins.join())
      const none = await reference(UPLOADING) + await readme(UPLOADING)
      ok(none.includes('| `content` |') && !/upload session|UPLOAD-EXAMPLE|RESUME-OPT|ABORT|TOKEN|token-sig/.test(none),
        plugins.join() + ':\n' + none)
    }
    const { upload: _upload, ...wordless } = UPLOADING
    const { reference, readme } = graph
    ok(!/protocol|RESUME-OPT|token-sig/.test(await reference(wordless) + await readme(wordless)))

    const model = makeModel(['ts'], undefined, withPlugins(['fs', 'indirect'], INDIRECT_MODEL), ['test', 'log', 'binary'])
    const clip = await render(model, () =>
      ReadmeRefFiles({ target: model.main.kit.target.ts, entity: entity(model, 'clip'), lang: UPLOADING }))
    ok(clip.replace(/\s+/g, ' ').includes('The handle asks for another link where one is refused'), clip)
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
