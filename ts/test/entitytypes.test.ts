
import { test, describe } from 'node:test'
import { ok, strictEqual, deepStrictEqual } from 'node:assert'

import { readFileSync } from 'node:fs'
import Path from 'node:path'

import { transform } from 'sucrase'
import { Jostraca, Project } from 'jostraca'
import { memfs } from 'memfs'

import { withoutGoColumns } from './generateharness'

const sdkgen = require('../dist/sdkgen.js')
const { KIT, getModelPath } = require('../dist/types.js')


const CMP_DIR = Path.resolve(__dirname, '..', 'project', '.sdk', 'src', 'cmp')


const _modCache: Record<string, any> = {}

function scaffoldLoad(file: string): any {
  const full = Path.resolve(file)
  if (_modCache[full]) {
    return _modCache[full].exports
  }

  const src = readFileSync(full, 'utf8')
  const js = transform(src, { transforms: ['typescript', 'imports'], filePath: full }).code

  const mod: any = { exports: {} }
  _modCache[full] = mod

  const req = (p: string) => {
    if ('@voxgig/sdkgen' === p) {
      return sdkgen
    }
    if ('@voxgig/apidef' === p) {
      return { KIT, getModelPath }
    }
    if (p.startsWith('.')) {
      let rp = Path.resolve(Path.dirname(full), p)
      if (!rp.endsWith('.ts')) {
        rp = rp + '.ts'
      }
      return scaffoldLoad(rp)
    }
    return require(p)
  }

  // eslint-disable-next-line no-new-func
  const fn = new Function('exports', 'require', 'module', '__dirname', '__filename', js)
  fn(mod.exports, req, mod, Path.dirname(full), full)
  return mod.exports
}


// A capturing logger: each call's level and entry, and the warnings by themselves.
function makeLog() {
  const warnings: any[] = []
  const lines: [string, any][] = []
  const at = (level: string) => (x: any) => { lines.push([level, x]) }
  const log: any = {
    info: at('info'), debug: at('debug'), error: at('error'), trace: at('trace'), fatal: at('fatal'),
    warn: (x: any) => { warnings.push(x); lines.push(['warn', x]) },
    child() { return log },
  }
  return { log, warnings, lines }
}


// Fixture model. Field/param `type` values use the exact sentinel forms
// apidef stores (backtick-quoted, unions as ['`$ONE`', [members]]).
// Passed through the fact pass, whose JVM package the java, kotlin and scala
// emitters read.
function makeModel() {
  return sdkgen.applyFacts({
    name: 'demo',
    origin: 'voxgig-sdk',
    const: { Name: 'Demo', name: 'demo' },
    main: {
      [KIT]: {
        entity: {
          sun: {
            active: true, name: 'sun',
            fields: {
              id: { n: 'id', t: '`$STRING`' },
              size: { n: 'size', t: '`$INTEGER`', r: false },
              hot: { n: 'hot', t: '`$BOOLEAN`' },
              'wave-len': { n: 'wave-len', t: '`$NUMBER`', r: false },
              nil0: { n: 'nil0', t: '`$NULL`', r: false },
              uni: { n: 'uni', t: ['`$ONE`', ['`$STRING`', '`$INTEGER`']], r: false },
              meta: { n: 'meta', t: '`$OBJECT`', r: false },
              tags: { n: 'tags', t: '`$ARRAY`', r: false },
            },
            op: {
              load: {
                active: true,
                points: [{ g: { params: [{ n: 'id', t: '`$STRING`' }] } }],
              },
              list: { active: true, points: [] },
              create: { active: true, points: [] },
            },
          },
          // Inactive: the consumer scaffold still generates its entity code,
          // so the typed model MUST include it.
          moon: {
            active: false, name: 'moon',
            fields: { id: { n: 'id', t: '`$STRING`' } },
            op: {
              load: {
                points: [{ g: { params: [{ n: 'id', t: '`$STRING`' }] } }],
              },
            },
          },
          // Fieldless placeholder: Name derivation must not depend on another
          // component having run first.
          pluto: { active: true, name: 'pluto' },
        },
      },
    },
  })
}


async function render(lang: string, target: any, model?: any): Promise<{
  files: Record<string, string>, warnings: any[], lines: [string, any][],
}> {
  const EntityTypes =
    scaffoldLoad(Path.join(CMP_DIR, lang, `EntityTypes_${lang}.ts`)).EntityTypes

  const { fs, vol } = memfs({})
  const jostraca = Jostraca()
  const { log, warnings, lines } = makeLog()

  await jostraca.generate(
    { fs: () => fs, folder: '/x', model: model ?? makeModel(), log },
    () => {
      Project({ folder: 'p' }, () => {
        EntityTypes({ target })
      })
    },
  )

  const json: any = vol.toJSON()
  const files: Record<string, string> = {}
  for (const k of Object.keys(json)) {
    files[k] = json[k]
  }
  return { files, warnings, lines }
}


function findFile(files: Record<string, string>, re: RegExp): string {
  const key = Object.keys(files).find((k) => re.test(k))
  ok(key, `types file matching ${re} in ${Object.keys(files).join(', ')}`)
  return files[key!]
}


describe('EntityTypes emitters — fixture model output', () => {

  test('ts: typed interfaces, unions, optionality, inactive included', async () => {
    const { files } = await render('ts', { name: 'ts', ext: 'ts' })
    const out = findFile(files, /DemoTypes\.ts$/)

    ok(out.includes('export interface Sun {'), 'Sun interface')
    ok(out.includes('export interface Moon {'), 'inactive Moon interface present')
    ok(out.includes('export interface Pluto {'), 'fieldless Pluto interface')
    ok(out.includes('export interface SunLoadMatch {'), 'op match type')
    ok(out.includes('export interface SunCreateData {'), 'op data type')
    ok(out.includes('  id: string'), 'required field')
    ok(out.includes('  size?: number'), 'optional field')
    ok(out.includes('  uni?: string | number'), 'union field renders as TS union')
    ok(out.includes('"wave-len"?: number'), 'non-identifier field quoted, kept')
    ok(out.includes('  meta?: Record<string, any>'), 'object field')
  })

  test('ts: the match type takes each field and each path parameter, a shared name either type', async () => {
    const model = makeModel()
    model.main[KIT].entity.project = {
      active: true, name: 'project',
      fields: {
        id: { n: 'id', t: '`$INTEGER`' },
        title: { n: 'title', t: '`$STRING`', r: false },
        gone: { n: 'gone', t: '`$STRING`', a: false },
      },
      op: {
        load: {
          points: [
            { g: { params: [{ n: 'id', t: '`$STRING`' }] } },
            { q: { $action: 'snapshot' }, g: { params: [{ n: 'group_id', t: '`$STRING`' },
              { n: 'id', t: '`$STRING`' }], query: [{ n: 'statistics', t: '`$BOOLEAN`' }] } },
            { a: false, g: { params: [{ n: 'off', t: '`$STRING`' }] } },
          ],
        },
        remove: { points: [{ g: { params: [{ n: 'page_number', t: '`$INTEGER`' }] } }] },
      },
    }
    const { files } = await render('ts', { name: 'ts', ext: 'ts' }, model)
    const out = findFile(files, /DemoTypes\.ts$/)
    ok(out.includes(`export interface ProjectMatch {
  id?: number | string
  title?: string
  group_id?: string
  page_number?: number
}`), 'ProjectMatch:\n' + out)
    ok(out.includes('export interface MoonMatch {'), 'inactive Moon has a match type')
    ok(out.includes('export interface PlutoMatch {\n}'), 'fieldless Pluto has an empty match type')
  })

  test('js: JSDoc typedefs with bracketed optionals', async () => {
    const { files } = await render('js', { name: 'js', ext: 'js' })
    const out = findFile(files, /DemoTypes\.js$/)
    ok(out.includes('@typedef {Object} Sun'), 'Sun typedef')
    ok(out.includes('@typedef {Object} Moon'), 'inactive Moon typedef present')
    ok(out.includes('string|number'), 'union renders in JSDoc')
  })

  test('py: TypedDicts with required/optional split and py unions', async () => {
    const { files, lines } = await render('py', { name: 'py', ext: 'py' })
    const out = findFile(files, /demo_types\.py$/)
    ok(out.includes('class Sun'), 'Sun TypedDict')
    ok(out.includes('class Moon'), 'inactive Moon present')
    ok(out.includes('str | int'), 'union renders in python syntax')
    ok(out.includes(`"wave-len": `), 'non-identifier field kept, in the functional form')
    ok(!lines.some(([, x]) => String(x.point).startsWith('entity-types-skip')), 'no field skipped')
  })

  test('php: $NULL and unions degrade to mixed — never `?null`', async () => {
    const { files } = await render('php', { name: 'php', ext: 'php' })
    const out = findFile(files, /DemoTypes\.php$/)
    ok(out.includes('class Sun'), 'Sun class')
    ok(out.includes('class Moon'), 'inactive Moon present')
    ok(!out.includes('?null'), 'no invalid `?null` property type')
    ok(out.includes('public mixed $nil0 = null;'), '$NULL field degrades to mixed')
    ok(out.includes('public mixed $uni = null;'), 'union degrades to mixed')
    ok(out.includes('public ?int $size = null;'), 'optional int field')
  })

  test('java: boxed component types, non-identifier fields left out and named', async () => {
    const { files } = await render('java', { name: 'java', ext: 'java' })
    const out = findFile(files, /DemoTypes\.java$/)
    ok(out.includes('public record Sun('), 'Sun record')
    ok(out.includes('public record Moon('), 'inactive Moon present')
    ok(out.includes('Long size'), 'boxed Long (matches README mapping)')
    ok(!/ wave-len[,)]/.test(out), 'non-identifier field omitted')
    ok(out.includes('  // Also holds these, whose names are not identifiers: "wave-len".\n  public record Sun('),
      'and named on the type')
  })

  test('csharp: nullable optionals', async () => {
    const { files } = await render('csharp', { name: 'csharp', ext: 'cs' })
    const out = findFile(files, /DemoTypes\.cs$/)
    ok(out.includes('public record Sun'), 'Sun record')
    ok(out.includes('public record Moon'), 'inactive Moon present')
    ok(out.includes('public long? size { get; init; }'), 'optional -> nullable')
  })

  // A comma ends a name in a Go json tag, so go leaves such a name out as the others do `wave-len`.
  for (const [lang, ext, name] of [
    ['java', 'java', 'wave-len'], ['csharp', 'cs', 'wave-len'], ['kotlin', 'kt', 'wave-len'],
    ['scala', 'scala', 'wave-len'], ['cpp', 'hpp', 'wave-len'], ['php', 'php', 'wave-len'],
    ['go', 'go', 'wave,len'],
  ]) {
    test(`${lang}: one line counts the members left out, and warns of none`, async () => {
      const model: any = makeModel()
      model.main[KIT].entity.sun.fields.wave = { n: name, t: '`$NUMBER`', r: false }
      model.main[KIT].entity.moon.fields[name] = { n: name, t: '`$NUMBER`', r: false }
      if ('wave-len' === name) {
        delete model.main[KIT].entity.sun.fields.wave
      }
      const { warnings, lines } = await render(lang, { name: lang, ext }, model)
      const about = (point: string) => lines.filter(([, x]) => point === x.point)

      const each = about('entity-types-skip-field')
      ok(1 < each.length && each.every(([level, x]) => 'debug' === level && lang === x.target && name === x.field),
        JSON.stringify(each))
      deepStrictEqual(about('entity-types-skipped').map(([level, x]) => [level, x.target, x.count]),
        [['info', lang, each.length]])
      deepStrictEqual(warnings, [])
    })
  }

  test('rust: OBJECT renders as concrete HashMap, Option<T> optionality', async () => {
    const { files } = await render('rust', { name: 'rust', ext: 'rs' })
    const out = findFile(files, /types\.rs$/)
    ok(out.includes('pub struct Sun {'), 'Sun struct')
    ok(out.includes('pub struct Moon {'), 'inactive Moon present')
    ok(
      out.includes('Option<std::collections::HashMap<String, Value>>'),
      'object field is a concrete map type',
    )
    ok(out.includes('pub id: String'), 'required field plain')
  })

  test('cpp: std::map object mapping and the <map> include', async () => {
    const { files } = await render('cpp', { name: 'cpp', ext: 'hpp' })
    const out = findFile(files, /demo_types\.hpp$/)
    ok(out.includes('#include <map>'), '<map> included')
    ok(out.includes('std::map<std::string, Value>'), 'object field concrete map')
    ok(out.includes('struct Moon'), 'inactive Moon present')
  })

  test('elixir: shared-derived snake_case names, typespec unions', async () => {
    const { files } = await render('elixir', { name: 'elixir', ext: 'ex' })
    const out = findFile(files, /demo_types\.ex$/)
    ok(out.includes('@type sun ::'), 'sun alias')
    ok(out.includes('@type moon ::'), 'inactive moon alias present')
    ok(out.includes('@type sun_load_match ::'), 'op alias (shared OP_SUFFIX derived)')
    ok(out.includes('@type sun_create_data ::'), 'data op alias')
    ok(out.includes('String.t() | integer()'), 'union renders as typespec union')
  })

  // `@type mfa :: ...` stops the compile: mfa/0 is a built-in type.
  test('elixir: an entity named after a built-in type declares one it can', async () => {
    const model: any = makeModel()
    model.main[KIT].entity.mfa = {
      active: true, name: 'mfa',
      fields: { code: { n: 'code', t: '`$STRING`', r: false } },
      op: { create: { active: true, points: [] } },
    }
    model.main[KIT].entity.node = {
      active: false, name: 'node', op: { list: { active: true, points: [] } },
    }

    const { files } = await render('elixir', { name: 'elixir', ext: 'ex' }, model)
    const out = findFile(files, /demo_types\.ex$/)
    ok(out.includes('@type mfa_type ::'), 'mfa takes the safe name')
    ok(!/@type mfa ::/.test(out), 'no built-in redefined')
    ok(out.includes('@type mfa_create_data ::'), 'the op type keeps the plain stem')
    ok(out.includes('@type node_type ::'), 'an inactive entity is guarded too')
    ok(out.includes('@type node_list_match ::'), 'its op type keeps the plain stem')
    ok(out.includes('@type sun ::'), 'an ordinary name is untouched')
  })

  // `mfa` would take `mfa_type`, which an entity of that name already declares.
  test('elixir: a safe type name another entity holds is not declared twice', async () => {
    const model: any = makeModel()
    model.main[KIT].entity.mfa = {
      active: true, name: 'mfa', op: { create: { active: true, points: [] } },
    }
    model.main[KIT].entity.mfa_type = {
      active: false, name: 'mfa_type', op: { list: { active: true, points: [] } },
    }

    const { files } = await render('elixir', { name: 'elixir', ext: 'ex' }, model)
    const out = findFile(files, /demo_types\.ex$/)
    const declared = [...out.matchAll(/@type (\w+) ::/g)].map((m) => m[1])
    deepStrictEqual(declared.filter((t, i) => declared.indexOf(t) !== i), [],
      'types declared twice')
    ok(declared.includes('mfa_type2'), 'mfa takes the next free name')
    ok(declared.includes('mfa_type'), 'the mfa_type entity keeps its name')
    ok(declared.includes('mfa_create_data') && declared.includes('mfa_type_list_match'))
  })

  test('rb: a nameless field is dropped, not emitted as an empty symbol', async () => {
    const model = makeModel()
    const sun: any = model.main[KIT].entity.sun
    sun.fields[''] = { n: '', t: '`$STRING`', r: false }
    sun.op.load.points[0].g.params.push({ n: '', t: '`$STRING`' })

    const { files } = await render('rb', { name: 'rb', ext: 'rb' }, model)
    const out = findFile(files, /Demo_types\.rb$/)

    ok(!out.includes(':""'), 'no empty symbol reaches the output')
    ok(!/@!attribute \[rw\]\s*$/m.test(out), 'no nameless attribute doc line')
    ok(out.includes('Sun = Struct.new('), 'Sun struct still emitted')
    ok(out.includes(':id,'), 'real members survive')
    ok(out.includes('SunLoadMatch = Struct.new('), 'op match struct still emitted')
  })


  test('go: structs for every entity incl. inactive', async () => {
    const { files } = await render('go', { name: 'go', ext: 'go' })
    const out = findFile(files, /types\.go$/)
    ok(out.includes('type Sun struct {'), 'Sun struct')
    ok(out.includes('type Moon struct {'), 'inactive Moon present')
    ok(out.includes('type Pluto struct {'), 'fieldless Pluto present')
  })

  // An inactive entity has no entity class, so no Typed method to name.
  test('go: a request type names the Typed method only an active entity has', async () => {
    const { files } = await render('go', { name: 'go', ext: 'go' })
    const out = findFile(files, /types\.go$/)
    ok(out.includes('// SunLoadMatch is the typed request payload for SunEntity.LoadTyped.\n'),
      'active Sun names its entity class method')
    ok(out.includes('// MoonLoadMatch is the typed request payload for the load operation.\n'),
      'inactive Moon names the operation')
    ok(!/Moon\w*\.\w+Typed/.test(out), 'no Typed method named on Moon')
  })

  test('c: a request type names an entity operation only an active entity has', async () => {
    const { files } = await render('c', { name: 'c', ext: 'h' })
    const out = findFile(files, /types\.h$/)
    ok(out.includes('// SunLoadMatch is the typed request payload for Sun.load.\n'), 'active Sun')
    ok(out.includes('// MoonLoadMatch is the typed request payload for the load operation.\n'),
      'inactive Moon names the operation')
    ok(!out.includes('Moon.load'), 'no operation named on Moon')
  })

  for (const [lang, target, re] of [
    ['rb', { name: 'rb', ext: 'rb' }, /Demo_types\.rb$/],
    ['lua', { name: 'lua', ext: 'lua' }, /demo_types\.lua$/],
    ['kotlin', { name: 'kotlin', ext: 'kt' }, /DemoTypes\.kt$/],
    ['scala', { name: 'scala', ext: 'scala' }, /DemoTypes\.scala$/],
    ['swift', { name: 'swift', ext: 'swift' }, /DemoTypes\.swift$/],
    ['c', { name: 'c', ext: 'h' }, /types\.h$/],
  ] as const) {
    test(`${lang}: all entities emitted (include-all filter)`, async () => {
      const { files } = await render(lang as string, target)
      const out = findFile(files, re as RegExp)
      for (const marker of ['Sun', 'Moon', 'Pluto']) {
        ok(
          out.includes(marker) || out.includes(marker.toLowerCase()),
          `${lang}: ${marker} present`,
        )
      }
    })
  }
})


// A keyword the language can escape keeps its field.
describe('EntityTypes emitters — a field named with a keyword', () => {
  function keywordModel(): any {
    const model: any = makeModel()
    model.main[KIT].entity.sun.fields.type = { n: 'type', t: '`$STRING`', r: false }
    model.main[KIT].entity.sun.fields.in = { n: 'in', t: '`$STRING`', r: false }
    model.main[KIT].entity.sun.fields.default = { n: 'default', t: '`$STRING`', r: false }
    return model
  }

  async function sunLine(lang: string, ext: string, re: RegExp, decl: RegExp) {
    const { files, lines } = await render(lang, { name: lang, ext }, keywordModel())
    const line = findFile(files, re).split('\n').find((l) => decl.test(l))
    ok(line, `${lang}: no Sun declaration`)
    ok(!lines.some(([, x]) => 'entity-types-skip-field' === x.point &&
      ('type' === x.field || 'in' === x.field)), `${lang}: a keyword field was skipped`)
    return line!
  }

  test('scala: a keyword is backquoted, not dropped', async () => {
    const line = await sunLine('scala', 'scala', /DemoTypes\.scala$/, /final case class Sun\(/)
    ok(line.includes('`type`: String'), line)
    ok(line.includes(' in: String'), line)
  })

  test('kotlin: a hard keyword is backquoted, not dropped', async () => {
    const line = await sunLine('kotlin', 'kt', /DemoTypes\.kt$/, /data class Sun\(/)
    ok(line.includes('val `in`: String?'), line)
    ok(line.includes('val type: String?'), line)
  })

  test('java: a keyword takes a trailing underscore', async () => {
    const line = await sunLine('java', 'java', /DemoTypes\.java$/, /public record Sun\(/)
    ok(line.includes('String default_'), line)
    ok(!/String default[,)]/.test(line), line)
    ok(line.includes('String type'), line)
  })

  test('cpp: a keyword takes a trailing underscore', async () => {
    const { files } = await render('cpp', { name: 'cpp', ext: 'hpp' }, keywordModel())
    const hpp = findFile(files, /demo_types\.hpp$/)
    const start = hpp.indexOf('struct Sun {')
    const sun = hpp.slice(start, hpp.indexOf('};', start))
    ok(/ default_;/.test(sun), sun)
    ok(!/ default;/.test(sun), sun)
    ok(/ type;/.test(sun), sun)
  })
})


// Kotlin reads a property through a getter, whose name `Data` and `data` would share.
describe('EntityTypes emitters — kotlin names that share a getter', () => {
  async function sharing(names: string[], more = 0): Promise<string[]> {
    const model: any = makeModel()
    const all = names.concat(Array.from({ length: more }, (_, f) => 'f' + f))
    model.main[KIT].entity.sun.fields = Object.fromEntries(all.map((n) => [n, { n, t: '`$STRING`' }]))
    const { files } = await render('kotlin', { name: 'kotlin', ext: 'kt' }, model)
    const out = findFile(files, /DemoTypes\.kt$/)
    const body = section(out, /^ {2}(data )?class Sun\b/m, /^ {2}[})]$|\)$/m)
    return names.map((n) => (body.match(new RegExp('(@JvmField )?va[lr] ' + n + ': ')) ?? [])[0] ?? 'no ' + n)
  }

  test('a data class keeps one getter and makes the other name a field', async () => {
    deepStrictEqual(await sharing(['Data', 'data', 'is_on', 'Is_on', 'on', 'isolated']),
      ['val Data: ', '@JvmField val data: ', 'val is_on: ', 'val Is_on: ', 'val on: ', 'val isolated: '])
  })

  test('a class of properties has setters to share as well', async () => {
    deepStrictEqual(await sharing(['Data', 'data', '_on', 'is_on'], 245),
      ['var Data: ', '@JvmField var data: ', 'var _on: ', '@JvmField var is_on: '])
  })
})


// The JVM caps a method's parameter slots at 255, so a record, data class or
// case class past its target's limit becomes a class of properties.
describe('EntityTypes emitters — a type past the JVM parameter limit', () => {
  function wideModel(fields: number): any {
    const model: any = makeModel()
    model.main[KIT].entity.wide = {
      active: true, name: 'wide',
      fields: Object.fromEntries(['id', ...Array.from({ length: fields - 1 }, (_, f) => 'f' + f)]
        .map((n) => [n, { n, t: '`$STRING`' }])),
      op: {},
    }
    return model
  }

  for (const [lang, ext, re, most, kept, past, member] of [
    ['java', 'java', /DemoTypes\.java$/, 254, 'public record Wide(', 'public static final class Wide {',
      /^ {4}public String f\d+;$/gm],
    ['kotlin', 'kt', /DemoTypes\.kt$/, 245, 'data class Wide(', '  class Wide {',
      /^ {4}var f\d+: String\? = null$/gm],
    ['scala', 'scala', /DemoTypes\.scala$/, 254, 'final case class Wide(', 'final class Wide {',
      /^ {4}var f\d+: String = null$/gm],
  ] as const) {
    test(`${lang}: a type of ${most} fields keeps its shape, and one of more is a class of properties`,
      async () => {
        const at = findFile((await render(lang, { name: lang, ext }, wideModel(most))).files, re)
        ok(at.includes(kept) && !at.includes(past), `${lang}: ${most} fields changed shape`)

        const out = findFile((await render(lang, { name: lang, ext }, wideModel(most + 1))).files, re)
        ok(!out.includes(kept), `${lang}: ${most + 1} fields kept the shape that cannot hold them`)
        const body = section(out, new RegExp(past.trim().replace(/[.*+?^${}()|[\]\\]/g, '\\$&')), /^ {2}\}$/m)
        strictEqual((body.match(member) || []).length, most, `${lang}: a member is missing:\n${body}`)
      })
  }
})


describe('entityTypeCollisions', () => {
  const { entityTypeCollisions, warnEntityTypeCollisions, names } = sdkgen

  function coll(entities: Record<string, any>) {
    const entityColl: any = entities
    Object.values(entityColl).forEach((e: any) => names(e, e.name))
    return entityColl
  }

  test('two entities with the same PascalCase Name collide', () => {
    const entityColl = coll({
      'foo-bar': { name: 'foo-bar', op: { load: {} } },
      foo_bar: { name: 'foo_bar', op: { load: {} } },
    })
    const dups = entityTypeCollisions(entityColl)
    ok(dups.includes('FooBar'), 'data type collision detected')
    ok(dups.includes('FooBarLoadMatch'), 'op type collision detected')
  })

  test('distinct names -> no collisions; memoised per collection', () => {
    const entityColl = coll({
      sun: { name: 'sun', op: { load: {} } },
      moon: { name: 'moon', op: { load: {} } },
    })
    strictEqual(entityTypeCollisions(entityColl).length, 0)
    strictEqual(entityTypeCollisions(entityColl).length, 0)
  })

  test('warnEntityTypeCollisions logs once with the duplicate names', () => {
    const entityColl = coll({
      'foo-bar': { name: 'foo-bar' },
      foo_bar: { name: 'foo_bar' },
    })
    const { log, warnings } = makeLog()
    const dups = warnEntityTypeCollisions(entityColl, log, 'ts')
    ok(dups.includes('FooBar'))
    strictEqual(warnings.length, 1)
    strictEqual(warnings[0].point, 'entity-types-name-collision')
    ok(warnings[0].note.includes('FooBar'))
  })
})


// Every bundled emitter, with its types file and how it spells a type name.
const EMITTERS: [string, any, RegExp, (name: string) => string][] = [
  ['ts', { name: 'ts', ext: 'ts' }, /DemoTypes\.ts$/, (n) => n],
  ['js', { name: 'js', ext: 'js' }, /DemoTypes\.js$/, (n) => n],
  ['py', { name: 'py', ext: 'py' }, /demo_types\.py$/, (n) => n],
  ['php', { name: 'php', ext: 'php' }, /DemoTypes\.php$/, (n) => n],
  ['rb', { name: 'rb', ext: 'rb' }, /Demo_types\.rb$/, (n) => n],
  ['lua', { name: 'lua', ext: 'lua' }, /demo_types\.lua$/, (n) => n],
  ['go', { name: 'go', ext: 'go' }, /types\.go$/, (n) => n],
  ['java', { name: 'java', ext: 'java' }, /DemoTypes\.java$/, (n) => n],
  ['kotlin', { name: 'kotlin', ext: 'kt' }, /DemoTypes\.kt$/, (n) => n],
  ['scala', { name: 'scala', ext: 'scala' }, /DemoTypes\.scala$/, (n) => n],
  ['csharp', { name: 'csharp', ext: 'cs' }, /DemoTypes\.cs$/, (n) => n],
  ['swift', { name: 'swift', ext: 'swift' }, /DemoTypes\.swift$/, (n) => n],
  ['rust', { name: 'rust', ext: 'rs' }, /types\.rs$/, (n) => n],
  ['c', { name: 'c', ext: 'h' }, /types\.h$/, (n) => n],
  ['cpp', { name: 'cpp', ext: 'hpp' }, /demo_types\.hpp$/, (n) => n],
  ['elixir', { name: 'elixir', ext: 'ex' }, /demo_types\.ex$/,
    (n) => n.replace(/(?<=[a-z0-9])([A-Z])/g, '_$1').toLowerCase()],
]

// A record whose load takes no id (`GET /workspace`) beside one whose load
// route names it (`GET /tenant/{id}`), with the same fields.
function guardModel(): any {
  const model: any = makeModel()
  const fields = () => ({
    id: { n: 'id', t: '`$STRING`', r: false },
    slug: { n: 'slug', t: '`$STRING`', r: false },
    kiloq: { n: 'kiloq', t: '`$INTEGER`', r: true },
  })
  model.main[KIT].entity.workspace = {
    active: true, name: 'workspace', fields: fields(),
    op: { load: { active: true, points: [{ m: 'GET', o: '/workspace' }] } },
  }
  model.main[KIT].entity.tenant = {
    active: true, name: 'tenant', fields: fields(),
    op: {
      load: {
        active: true,
        points: [{
          m: 'GET', o: '/tenant/{id}',
          g: {
            params: [{ n: 'id', t: '`$STRING`' }],
            query: [{ n: 'slug', t: '`$STRING`', r: false }],
          },
        }],
      },
    },
  }
  return model
}


// A list whose arguments are no identifiers, a keyword beside the form a language
// gives it, or meet in one identifier.
function argumentModel(): any {
  const model: any = makeModel()
  const args = (names: string[], t: string, r?: string) => names.map((n) => ({ n, t, r: n === r }))
  model.main[KIT].entity.box = {
    active: true, name: 'box',
    fields: { id: { n: 'id', t: '`$STRING`' } },
    op: {
      list: {
        active: true,
        points: [{
          m: 'GET', o: '/boxes', g: {
            query: args(['page[size]', 'pageSize', 'page_size', '$top', 'class', 'class_', '2fa'],
              '`$INTEGER`', '$top'),
            header: args(['X-Request-Id'], '`$STRING`', 'X-Request-Id'),
          },
        }],
      },
    },
  }
  return model
}

// What each emitter declares for them, in that order.
const COMMENTED = 'Also holds these, whose names are not identifiers: '
const ARGUMENTS: Record<string, string[]> = {
  ts: ['  "page[size]"?: number\n', '  pageSize?: number\n', '  page_size?: number\n',
    '  $top: number\n', '  class?: number\n', '  class_?: number\n', '  "2fa"?: number\n',
    '  "X-Request-Id": string\n'],
  js: [' "page[size]"?: number,', ' pageSize?: number,', ' page_size?: number,',
    ' $top: number,', ' class?: number,', ' class_?: number,', ' "2fa"?: number,', ' "X-Request-Id": string,'],
  py: ['    "$top": int,\n    "X-Request-Id": str,\n})', '    "page[size]": int,\n    "pageSize": int,\n' +
    '    "page_size": int,\n    "class": int,\n    "class_": int,\n    "2fa": int,\n}, total=False)'],
  php: [COMMENTED + '"page[size]", "$top" (required), "2fa", "X-Request-Id" (required).',
    '  public ?int $pageSize = null;', '  public ?int $page_size = null;', '  public ?int $class = null;',
    '  public ?int $class_ = null;'],
  rb: [' :"page[size]",', ' :pageSize,', ' :page_size,', ' :"$top",', ' :class,', ' :class_,', ' :"2fa",',
    ' :"X-Request-Id",'],
  lua: ['---@field ["page[size]"]? number\n', '---@field pageSize? number\n', '---@field page_size? number\n',
    '---@field ["$top"] number\n', '---@field class? number\n', '---@field class_? number\n',
    '---@field ["2fa"]? number\n',
    '---@field ["X-Request-Id"] string\n'],
  go: ['\tPageSize *int `json:"page[size],omitempty"`', '\tPageSize2 *int `json:"pageSize,omitempty"`',
    '\tPageSize3 *int `json:"page_size,omitempty"`', '\tTop int `json:"$top"`',
    '\tClass *int `json:"class,omitempty"`', '\tClass2 *int `json:"class_,omitempty"`',
    '\tF2fa *int `json:"2fa,omitempty"`',
    '\tXRequestId string `json:"X-Request-Id,omitempty"`'],
  java: [COMMENTED + '"page[size]", "2fa", "X-Request-Id" (required).',
    '  // On the wire, class_2 is "class".\n', '(Long pageSize, Long page_size, Long $top, Long class_2, Long class_)'],
  kotlin: [COMMENTED + '"page[size]", "$top" (required), "2fa", "X-Request-Id" (required).',
    '(val pageSize: Long?, val page_size: Long?, val `class`: Long?, val class_: Long?)'],
  scala: [COMMENTED + '"page[size]", "$top" (required), "2fa", "X-Request-Id" (required).',
    '(pageSize: java.lang.Long, page_size: java.lang.Long, `class`: java.lang.Long, `class_`: java.lang.Long)'],
  csharp: [COMMENTED + '"page[size]", "$top" (required), "2fa", "X-Request-Id" (required).',
    ' public long? pageSize {', ' public long? page_size {', ' public long? @class {', ' public long? class_ {'],
  swift: [' var pageSize2: Int?  // "page[size]"\n', ' var pageSize: Int?\n', ' var pageSize3: Int?  // "page_size"\n',
    ' var top: Int  // "$top"\n', ' var class_2: Int?  // "class"\n', ' var class_: Int?\n',
    ' var _2fa: Int?  // "2fa"\n',
    ' var xRequestId: String  // "X-Request-Id"\n'],
  rust: [' pub page_size2: Option<i64>,  // "page[size]"\n', ' pub page_size3: Option<i64>,  // "pageSize"\n',
    ' pub page_size: Option<i64>,\n', ' pub top: i64,  // "$top"\n', ' pub class: Option<i64>,\n',
    ' pub class_: Option<i64>,\n',
    ' pub _2fa: Option<i64>,  // "2fa"\n', ' pub x_request_id: String,  // "X-Request-Id"\n'],
  c: [' page_size2;  // optional; "page[size]"\n', ' page_size3;  // optional; "pageSize"\n',
    ' page_size;  // optional\n', ' top;  // "$top"\n', ' class;  // optional\n', ' class_;  // optional\n',
    ' _2fa;  // optional; "2fa"\n', 'char*x_request_id;  // "X-Request-Id"\n'],
  cpp: [COMMENTED + '"page[size]", "$top" (required), "2fa", "X-Request-Id" (required).',
    ' int64_t pageSize;  // optional\n', ' int64_t page_size;  // optional\n',
    ' int64_t class_2;  // optional; "class"\n', ' int64_t class_;  // optional\n'],
  elixir: ['* `"page[size]"` — integer() (optional)', '* `"pageSize"` — integer() (optional)',
    '* `"page_size"` — integer() (optional)', '* `"$top"` — integer() (required)',
    '* `"class"` — integer() (optional)', '* `"class_"` — integer() (optional)', '* `"2fa"` — integer() (optional)',
    '* `"X-Request-Id"` — String.t() (required)'],
}


// The text from the first mention of a type to the first of `to`, or the end.
function section(out: string, from: RegExp, to?: RegExp): string {
  const start = out.search(from)
  ok(0 <= start, `${from} in output`)
  const rest = out.slice(start + 1)
  const end = null == to ? -1 : rest.search(to)
  return out.slice(start, start + 1 + (0 <= end ? end : rest.length))
}


function dataSection(out: string, Name: string, spell: (n: string) => string): string {
  const loadRe = new RegExp(`${Name}LoadMatch|${spell(Name + 'LoadMatch')}|${Name}[#. ]load\\b`)
  return section(out, new RegExp(`\\b${Name}(Required|Optional)?\\b`), loadRe)
}


function matchSection(out: string, Name: string, next: string | null,
  spell: (n: string) => string): string {
  const loadRe = new RegExp(`${Name}LoadMatch|${spell(Name + 'LoadMatch')}|${Name}[#. ]load\\b`)
  return section(out, loadRe, null == next ? undefined : new RegExp(`\\b${next}\\b`))
}


// How one member renders, with its own name blanked: the line that names it
// (its own part of a one-line record), a YARD `@return` line under it, and
// the class it sits in, which is how a py TypedDict says required.
function memberShape(block: string, name: string, other: string): string {
  const lines = block.split('\n')
  const word = (n: string) => new RegExp(`\\b${n}\\b`, 'i')
  const at = lines.findIndex((line) => word(name).test(line))
  ok(0 <= at, `member ${name} in:\n${block}`)
  const line = lines[at]
  const own = word(other).test(line) ?
    (line.split(/[(,)]/).find((part) => word(name).test(part)) as string).trim() : line
  const owner = lines.slice(0, at).reverse().find((l) => /^\s*class\s/.test(l)) ?? ''
  const shape = [owner, own]
  if (/@return/.test(lines[at + 1] || '')) shape.push(lines[at + 1])
  return withoutGoColumns(shape.join('\n')).replace(word(name), 'X').replace(new RegExp(`\\b${name}\\b`, 'gi'), 'X')
}


// The JVM emitters box every component, so a required member reads as an optional one.
const OPTIONALITY_UNSEEN = new Set(['java', 'kotlin', 'scala'])

const GUARD_FIELDS: Record<string, string[]> = {
  Sun: ['id', 'size', 'hot', 'nil0', 'uni', 'meta', 'tags'],
  Workspace: ['id', 'slug', 'kiloq'],
  Tenant: ['id', 'slug', 'kiloq'],
}


describe('EntityTypes emitters — the same fixture through every emitter', () => {
  for (const [lang, target, re, spell] of EMITTERS) {
    test(`${lang}: an entity's data type carries every field of its model`, async () => {
      const { files } = await render(lang, target, guardModel())
      const out = findFile(files, re)
      for (const Name of Object.keys(GUARD_FIELDS)) {
        const block = dataSection(out, Name, spell)
        for (const field of GUARD_FIELDS[Name]) {
          ok(new RegExp(`\\b${field}\\b`, 'i').test(block),
            `${lang}: ${Name} lacks field ${field}:\n${block}`)
        }
      }
    })

    test(`${lang}: a load with no id route takes id as optional as its siblings`, async () => {
      const { files } = await render(lang, target, guardModel())
      const out = findFile(files, re)
      const noid = matchSection(out, 'Workspace', null, spell)
      strictEqual(memberShape(noid, 'id', 'slug'), memberShape(noid, 'slug', 'id'),
        `${lang}: WorkspaceLoadMatch id is not optional:\n${noid}`)
      if (!OPTIONALITY_UNSEEN.has(lang)) {
        const byid = matchSection(out, 'Tenant', 'Workspace', spell)
        ok(memberShape(byid, 'id', 'slug') !== memberShape(byid, 'slug', 'id'),
          `${lang}: TenantLoadMatch id is not required:\n${byid}`)
      }
    })

    test(`${lang}: each argument keeps a member or a mention of its own under its declared name`, async () => {
      const { files } = await render(lang, target, argumentModel())
      const text = findFile(files, re)
      const out = 'go' === lang ? withoutGoColumns(text) : text
      for (const member of ARGUMENTS[lang]) {
        strictEqual(out.split(member).length, 2, `${lang}: not once in the types: ${member}\n${out}`)
      }
    })
  }
})
