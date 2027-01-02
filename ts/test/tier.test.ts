
import { test, describe, before, after } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import Path from 'node:path'

import { memfs } from 'memfs'
import { KIT } from '@voxgig/apidef'

import { SdkGen, CODECS, CODEC_DIR, CODEC_TIERS, atTier, bodyNote, codecTier } from '../dist/sdkgen'

import { STAGE, layeredFs, makeLog, makeModel, makeRoot } from './generateharness'
import { CODEC_MODEL } from './codeccases'


// Each target declares, in its model, how far it has come in moving bodies
// that are not JSON (`codec.tier`). What a tier claims is checked here: a
// target at `encoded` ships a source per codec and a suite that drives them,
// and has a lane that runs that suite; a target below it ships neither, and
// its reference says it does not encode yet.

const SDK = Path.resolve(__dirname, '..', 'project', '.sdk')
const TM = Path.join(SDK, 'tm')

const SUITE = /^(test_?codec|codec[._-]?test)(\.[^/.]+)+$/i


function allTargets(): string[] {
  return readdirSync(Path.join(SDK, 'model', 'target'))
    .filter((f: string) => f.endsWith('.aontu') && 'target-index.aontu' !== f)
    .map((f: string) => f.replace(/\.aontu$/, ''))
    .sort()
}

const MODEL = makeModel(allTargets(), undefined, '', [])
const TARGETS: Record<string, any> = MODEL.main[KIT].target

// The SDK targets: a consumer wraps another target's codecs.
const SDK_TARGETS = Object.keys(TARGETS).filter((t) => '' === TARGETS[t].consumes).sort()


function walk(dir: string, rel = ''): string[] {
  if (!existsSync(dir)) return []
  return readdirSync(dir).sort().flatMap((name: string) => {
    const abs = Path.join(dir, name)
    const sub = '' === rel ? name : rel + '/' + name
    return statSync(abs).isDirectory() ? walk(abs, sub) : [sub]
  })
}


// The codec sources and the suite a target's templates hold.
function shipped(target: string): { codecs: string[], suites: string[] } {
  const files = walk(Path.join(TM, target))
  const codecs = files.filter((f) => f.split('/').slice(0, -1).includes(CODEC_DIR))
    .map((f) => f.split('/').pop()!.replace(/(\.[^.]+)+$/, '').toLowerCase()
      .replace(/[_-]?codec$/, ''))
  const suites = files.filter((f) => !f.split('/').includes(CODEC_DIR) &&
    SUITE.test(f.split('/').pop()!))
  return { codecs: [...new Set(codecs)].sort(), suites }
}


// The targets with a row in the codec lane of the compile suite.
function laneTargets(): string[] {
  const src = readFileSync(Path.resolve(__dirname, '..', 'test', 'generatedcompile.test.ts'), 'utf8')
  const start = src.indexOf('const CODEC_LANES')
  ok(0 <= start, 'the compile suite has no CODEC_LANES')
  const block = src.slice(start, src.indexOf('\n]\n', start))
  return [...block.matchAll(/^\s{4}target: '([\w-]+)'/gm)].map((m) => m[1]).sort()
}


// The targets with a row in the binary lane of the compile suite.
function binaryLaneTargets(): string[] {
  const src = readFileSync(Path.resolve(__dirname, '..', 'test', 'generatedcompile.test.ts'), 'utf8')
  const start = src.indexOf('const BINARY_LANES')
  ok(0 <= start, 'the compile suite has no BINARY_LANES')
  const block = src.slice(start, src.indexOf('\n]\n', start))
  return [...block.matchAll(/^\s{4}target: '([\w-]+)'/gm)].map((m) => m[1]).sort()
}


// What the streamed tier requires of a target, as data: the binary feature
// gated to it, the feature's own source and every plugin's declared paths in
// its templates, one shipped suite, a lane, and a reference that says a
// binary body streams. A target below the tier has none of it, and its
// reference says it does not stream.
const BINARY_MODEL = makeModel(['ts'], undefined, '', ['binary'])
const BINARY_FEATURE: any = BINARY_MODEL.main[KIT].feature.binary
const BINARY_SUITE = /^(binary[._-]?test|test_?binary)(\.[^/.]+)+$/i
const RAW_BINARY_OP = {
  points: [{ rb: { kind: 'raw', media: 'audio/wav', binary: true } }],
}

// The plugins the streamed tier needs; a later tier's are its own.
const STREAMED_PLUGINS = ['digest', 'fs', 'stream']

function shippedPlugins(files: string[], names: string[]): string[] {
  return names.filter((name) => (BINARY_FEATURE.plugin[name].path || []).some((p: string) =>
    files.some((f) => f.startsWith(p) || f === p)))
}

function streamedShipped(target: string): { feature: boolean, plugins: string[], suites: string[] } {
  const files = walk(Path.join(TM, target))
  const plugins = STREAMED_PLUGINS.filter((name) =>
    (BINARY_FEATURE.plugin[name].path || []).some((p: string) =>
      files.some((f) => f.startsWith(p) || f === p)))
  const suites = files.filter((f) => f.split('/').includes('binary') &&
    BINARY_SUITE.test(f.split('/').pop()!))
  return {
    feature: files.some((f) => f.startsWith('src/feature/binary/') && !f.includes('/plugin/')),
    plugins,
    suites,
  }
}


// What the resumable tier adds, as data: the binary plugins only it requires
// (the streamed tier does not), and the lines its binary suite prints, which
// the binary lane requires of the targets named in RESUME_TARGETS. A target
// below the tier may ship them: the reference does until both halves land.
const RESUMABLE_PLUGINS = ['resume']
const RESUMABLE_LINES = ['binary: resume ran']

function resumeTargets(): string[] {
  const src = readFileSync(Path.resolve(__dirname, '..', 'test', 'generatedcompile.test.ts'), 'utf8')
  const m = /const RESUME_TARGETS = \[([^\]]*)\]/.exec(src)
  ok(null != m, 'the compile suite has no RESUME_TARGETS')
  return [...m![1].matchAll(/'([\w-]+)'/g)].map((x) => x[1]).sort()
}


// What the resumable tier requires of a target's upload sessions, as data:
// both dialect plugins' declared paths in its templates, and a row in the
// compile suite's SESSION_TARGETS, whose lane requires the suite's
// `binary: session ran N case(s), 0 failed` line. A target that ships either
// dialect has both and the lane, whatever its tier says yet.
const SESSION_PLUGINS = ['session-rufh', 'session-tus']

function sessionLaneTargets(): string[] {
  const src = readFileSync(Path.resolve(__dirname, '..', 'test', 'generatedcompile.test.ts'), 'utf8')
  const m = /const SESSION_TARGETS = \[([^\]]*)\]/.exec(src)
  ok(null != m, 'the compile suite has no SESSION_TARGETS')
  return [...m![1].matchAll(/'([\w-]+)'/g)].map((x) => x[1]).sort()
}


// Which targets move a file by a link that an API hands out, as data: a `def`
// for the plugin in its model, its declared paths in the templates, and a row
// in the compile suite's INDIRECT_TARGETS, whose lane requires the suite's
// `binary: indirect ran N case(s), 0 failed` line. The reference goes first.
const INDIRECT_PLUGIN = 'indirect'

function indirectLaneTargets(): string[] {
  const src = readFileSync(Path.resolve(__dirname, '..', 'test', 'generatedcompile.test.ts'), 'utf8')
  const m = /const INDIRECT_TARGETS = \[([^\]]*)\]/.exec(src)
  ok(null != m, 'the compile suite has no INDIRECT_TARGETS')
  return [...m![1].matchAll(/'([\w-]+)'/g)].map((x) => x[1]).sort()
}


// The dialects of an upload session that no entity's own operations speak, only
// a URL that an answer hands out: for the targets that move a file by a link.
const LINK_SESSION_PLUGINS = ['session-google', 'session-graph']


// An upload that goes in numbered parts, each by an operation of the API: for the
// targets that move a file by a link, since a part's own bytes can go to one.
const PARTS_PLUGIN = 'session-parts'


const MULTIPART_OP = {
  points: [{ rb: { kind: 'multipart', media: 'multipart/form-data',
    fields: [{ name: 'file', binary: true }] } }],
}


// The calls that read an entity's slots, or what they need, and pass no options.
function unasked(source: string): string[] {
  const readers = /(?<![\w.])(?:entitySlots|entityMatchItems|handlePoints|modelCodecs|codecsUsed|codecExcludes)\(/g
  return [...source.matchAll(readers)].flatMap((m) => {
    let depth = 1, end = m.index! + m[0].length, args = 1
    for (; 0 < depth; end++) {
      const c = source[end]
      depth += '([{'.includes(c) ? 1 : ')]}'.includes(c) ? -1 : 0
      args += ',' === c && 1 === depth ? 1 : 0
    }
    return 1 < args ? [] : [source.slice(m.index, end)]
  })
}


describe('codec tier', () => {

  test('every target declares a tier the table knows', () => {
    for (const t of Object.keys(TARGETS)) {
      const tier = TARGETS[t].codec?.tier
      ok(CODEC_TIERS.includes(tier), t + ': codec.tier is ' + JSON.stringify(tier))
    }
  })

  test('the tier table: every target encodes', () => {
    const table = Object.fromEntries(SDK_TARGETS.map((t) => [t, codecTier(TARGETS[t])]))
    const encoded = SDK_TARGETS.filter((t) => atTier(TARGETS[t], 'encoded'))
    deepStrictEqual(encoded, ['c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java', 'js', 'kotlin', 'lua', 'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'scala', 'swift', 'ts', 'zig'], JSON.stringify(table))
  })

  test('the tier table: every target streams', () => {
    deepStrictEqual(SDK_TARGETS.filter((t) => atTier(TARGETS[t], 'streamed')), ['c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java', 'js', 'kotlin', 'lua', 'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'scala', 'swift', 'ts', 'zig'])
  })

  test('the tier table: every target resumes', () => {
    deepStrictEqual(SDK_TARGETS.filter((t) => atTier(TARGETS[t], 'resumable')), ['c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java', 'js', 'kotlin', 'lua', 'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'scala', 'swift', 'ts', 'zig'])
  })

  for (const t of SDK_TARGETS) {
    test(t + ': streams exactly when its tier says so', () => {
      const shipped = streamedShipped(t)
      const lane = binaryLaneTargets().includes(t)
      const gated = true === TARGETS[t].provides?.binary
      const note = bodyNote(RAW_BINARY_OP, { values: 'x', tier: codecTier(TARGETS[t]) })
      if (atTier(TARGETS[t], 'streamed')) {
        ok(gated, t + ': the binary feature is not gated to it (provides.binary)')
        ok(shipped.feature, t + ': no binary feature source')
        deepStrictEqual(shipped.plugins, STREAMED_PLUGINS,
          t + ': a binary plugin\'s declared paths are missing')
        strictEqual(shipped.suites.length, 1, t + ': no binary suite, or more than one: ' + shipped.suites)
        ok(lane, t + ': no binary lane in generatedcompile.test.ts')
        ok(note.includes('at constant memory') && !note.includes('does not stream'), t + ': ' + note)
      }
      else {
        ok(!gated, t + ': provides binary below the streamed tier')
        deepStrictEqual(shipped, { feature: false, plugins: [], suites: [] },
          t + ': ships binary source below the streamed tier')
        ok(!lane, t + ': has a binary lane below the streamed tier')
        ok(note.includes('does not stream a body yet'), t + ': ' + note)
      }
    })
  }

  test('the resumable tier names plugins the feature declares', () => {
    for (const name of RESUMABLE_PLUGINS) {
      ok(null != BINARY_FEATURE.plugin[name], 'no binary plugin ' + name)
    }
  })

  for (const t of SDK_TARGETS) {
    test(t + ': ships what the resumable tier requires when its tier says so', () => {
      if (!atTier(TARGETS[t], 'resumable')) {
        return
      }
      const shipped = streamedShipped(t)
      const resumable = shippedPlugins(walk(Path.join(TM, t)), RESUMABLE_PLUGINS)
      for (const name of RESUMABLE_PLUGINS) {
        ok(resumable.includes(name), t + ': no ' + name + ' plugin')
      }
      // A suite may be split over the files of its directory.
      const dir = shipped.suites[0].slice(0, shipped.suites[0].lastIndexOf('/') + 1)
      const suite = walk(Path.join(TM, t)).filter((f) => f.startsWith(dir))
        .map((f) => readFileSync(Path.join(TM, t, f), 'utf8')).join('\n')
      for (const line of RESUMABLE_LINES) {
        ok(suite.includes(line), t + ': its binary suite never prints ' + line)
      }
      ok(resumeTargets().includes(t), t + ': not in RESUME_TARGETS')
    })
  }

  for (const t of SDK_TARGETS) {
    test(t + ': drives upload sessions exactly where it ships them', () => {
      const shipped = shippedPlugins(walk(Path.join(TM, t)), SESSION_PLUGINS)
      const lane = sessionLaneTargets().includes(t)
      if (atTier(TARGETS[t], 'resumable') || 0 < shipped.length || lane) {
        deepStrictEqual(shipped, SESSION_PLUGINS, t + ': a session dialect plugin\'s paths are missing')
        ok(lane, t + ': ships session dialects with no row in SESSION_TARGETS')
        ok(atTier(TARGETS[t], 'streamed'), t + ': sessions below the streamed tier')
      }
    })
  }

  test('the targets that move a file by a link', () => {
    deepStrictEqual(Object.keys(BINARY_FEATURE.plugin[INDIRECT_PLUGIN].def).sort(), ['go', 'java', 'js', 'kotlin', 'lua', 'perl', 'php', 'py', 'rb', 'scala', 'ts'])
  })

  for (const t of SDK_TARGETS) {
    test(t + ': moves a file by a link exactly where the model names its plugin', () => {
      const named = null != BINARY_FEATURE.plugin[INDIRECT_PLUGIN].def[t]
      const files = walk(Path.join(TM, t))
      const suites = files.filter((f) => f.split('/').includes('binary') && /link[._-]?test|test_link\./i.test(f))
      deepStrictEqual({
        source: shippedPlugins(files, [INDIRECT_PLUGIN]).length, suites: suites.length,
        lane: indirectLaneTargets().includes(t),
      }, named ? { source: 1, suites: 1, lane: true } : { source: 0, suites: 0, lane: false })
      ok(!named || atTier(TARGETS[t], 'resumable'), t + ': links below the resumable tier')
    })
  }

  // A component that leaves the options out sees no slot that a link alone serves.
  test('a target that moves a file by a link asks for such slots wherever its components read them', () => {
    deepStrictEqual(unasked("entitySlots(entity).some((s) => f(s, 1)), codecsUsed(model, o)"), ['entitySlots(entity)'])
    for (const t of Object.keys(BINARY_FEATURE.plugin[INDIRECT_PLUGIN].def)) {
      const dir = Path.join(SDK, 'src', 'cmp', t)
      const sources = walk(dir).filter((f) => f.endsWith('.ts')).map((f) => readFileSync(Path.join(dir, f), 'utf8'))
      ok(sources.some((source) => source.includes('entitySlots(')), t + ': no component reads a slot')
      deepStrictEqual(sources.flatMap(unasked), [], t)
    }
  })

  test('the targets that write a file in an upload session at a link, in a vendor\'s own dialect', () => {
    for (const name of LINK_SESSION_PLUGINS) {
      const { def, path } = BINARY_FEATURE.plugin[name]
      deepStrictEqual(Object.keys(def).sort(), Object.keys(BINARY_FEATURE.plugin[INDIRECT_PLUGIN].def).sort(), name)
      ok(0 < path.length, name + ': no path to leave out where it is off')
    }
  })

  for (const t of SDK_TARGETS) {
    test(t + ': ships each vendor\'s dialect exactly where the model names its plugin, with one suite', () => {
      const files = walk(Path.join(TM, t))
      const named = LINK_SESSION_PLUGINS.filter((name) => null != BINARY_FEATURE.plugin[name].def[t])
      deepStrictEqual(shippedPlugins(files, LINK_SESSION_PLUGINS), named)
      const lines = files.filter((f) => f.split('/').includes('binary') && /^(sdk)?t(est)?\//.test(f))
        .map((f) => readFileSync(Path.join(TM, t, f), 'utf8')).filter((text) => text.includes('linked sessions'))
      strictEqual(lines.length, 0 < named.length ? 1 : 0, t + ': the suite of sessions at a link')
    })
  }

  test('the targets that send a file in numbered parts', () => {
    const { def, path } = BINARY_FEATURE.plugin[PARTS_PLUGIN]
    deepStrictEqual(Object.keys(def).sort(), Object.keys(BINARY_FEATURE.plugin[INDIRECT_PLUGIN].def).sort())
    ok(0 < path.length, 'no path to leave out where it is off')
  })

  for (const t of SDK_TARGETS) {
    test(t + ': sends a file in parts exactly where the model names the plugin, with one suite', () => {
      const files = walk(Path.join(TM, t))
      const named = null != BINARY_FEATURE.plugin[PARTS_PLUGIN].def[t]
      deepStrictEqual(shippedPlugins(files, [PARTS_PLUGIN]), named ? [PARTS_PLUGIN] : [])
      const suites = files.filter((f) => f.split('/').includes('binary') && /^(sdk)?t(est)?\//.test(f))
        .map((f) => readFileSync(Path.join(TM, t, f), 'utf8')).filter((text) => text.includes('uploads in parts'))
      strictEqual(suites.length, named ? 1 : 0, t + ': the suite of uploads in parts')
    })
  }

  for (const t of SDK_TARGETS) {
    test(t + ': ships what its tier claims, and claims what it ships', () => {
      const { codecs, suites } = shipped(t)
      const lane = laneTargets().includes(t)
      if (atTier(TARGETS[t], 'encoded')) {
        deepStrictEqual(codecs, [...CODECS].sort(), t + ': a codec source is missing')
        strictEqual(suites.length, 1, t + ': no codec suite, or more than one: ' + suites)
        ok(lane, t + ': no codec lane in generatedcompile.test.ts')
        ok(!bodyNote(MULTIPART_OP, { values: 'x', tier: codecTier(TARGETS[t]) })
          .includes('does not encode yet'), t + ': the reference still says it does not encode')
      }
      else {
        deepStrictEqual(codecs, [], t + ': ships codec source below the encoded tier')
        deepStrictEqual(suites, [], t + ': ships a codec suite below the encoded tier')
        ok(!lane, t + ': has a codec lane below the encoded tier')
        ok(bodyNote(MULTIPART_OP, { values: 'x', tier: codecTier(TARGETS[t]) })
          .includes('does not encode yet'), t + ': the reference must say it does not encode yet')
      }
    })
  }
})


describe('codec tier: the generated reference reads it', () => {

  let cwd = ''

  before(() => {
    cwd = process.cwd()
    process.chdir(SDK)
  })

  after(() => {
    if ('' !== cwd) process.chdir(cwd)
  })

  for (const t of ['ts', 'js', 'go']) {
    test(t + ': the multipart create is documented by its tier', async () => {
      const { fs, vol } = memfs({})
      const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
      const res = await sdkgen.generate({ model: makeModel([t], undefined, CODEC_MODEL),
        root: makeRoot() })
      strictEqual(res.ok, true)
      const files = vol.toJSON() as Record<string, string>
      const ref = Object.keys(files).find((p) => p.endsWith('/' + t + '/REFERENCE.md'))
      ok(null != ref, t + ': no REFERENCE.md')
      const text = String(files[ref!])
      if (atTier(TARGETS[t], 'encoded')) {
        ok(!text.includes('does not encode yet'), t + ': ' + ref)
        ok(text.includes('as multipart parts, as `multipart/form-data`'), t + ': ' + ref)
      }
      else {
        ok(text.includes('`multipart/form-data` body, which this SDK does not encode yet'), t + ': ' + ref)
      }
    })
  }
})
