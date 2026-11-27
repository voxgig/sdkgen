import { test, describe } from 'node:test'
import { strictEqual, deepStrictEqual, ok } from 'node:assert'

import { Jostraca, Project, Folder, File, names } from 'jostraca'
import { memfs } from 'memfs'

import {
  ReadmeRefFiles, ReadmeEntityFiles, bodyNote, fileMethods, slotMedia, entitySlots,
} from '../dist/sdkgen.js'
import { ReadmeFeatures } from '../dist/cmp/ReadmeFeatures.js'

import { makeModel } from './generateharness'
import { CODEC_MODEL } from './codeccases'


const PLUGINS = ['digest', 'fs', 'stream']

const withPlugins = (plugins: string[]) =>
  CODEC_MODEL + '\n' + plugins.map((p) => `main: kit: feature: binary: plugin: ${p}: active: true`).join('\n')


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
    ok(!/`binary`|Binary/.test(out), 'the feature is named in an SDK without it:\n' + out)

    const none = await render(model, () =>
      ReadmeRefFiles({ target, entity: { name: 'plain', op: {} }, lang: LANG }))
    strictEqual(none, '')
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


  test('the features section names the entities with files, only with the feature', async () => {
    const on = makeModel(['ts'], undefined, CODEC_MODEL, ['test', 'log', 'binary'])
    const target = on.main.kit.target.ts
    const out = await render(on, () => ReadmeFeatures({ target }))
    ok(out.includes('In this SDK, `Artwork` and `Episode` keep file content in\nbinary slots'), out)

    const off = makeModel(['ts'], undefined, CODEC_MODEL, ['test', 'log'])
    const without = await render(off, () => ReadmeFeatures({ target: off.main.kit.target.ts }))
    ok(!without.includes('file content'), without)
  })
})
