
import { test, describe } from 'node:test'
import { strictEqual, deepStrictEqual, ok, throws } from 'node:assert'

import { existsSync, readdirSync, readFileSync } from 'node:fs'
import Path from 'node:path'
import { isDeepStrictEqual } from 'node:util'

import { Aontu } from 'aontu'

import {
  optionSpec, optionTable, featureOptionSpec, entitySpecMap,
} from '../dist/helpers/optspec'
import { sentinel } from '../dist/helpers/canonSpec'
import { applyFacts, fact } from '../dist/helpers/facts'
import { configDefinition } from '../dist/sdkgen'

import { CLEAN_DEFAULTS, sandboxLoad, struct, schema } from './featureharness'
import { API_MODEL, makeModel } from './generateharness'


const ctxerror = (code: string, msg: string) => Object.assign(new Error(msg), { code })


const MODEL = Path.resolve(__dirname, '..', 'model', 'sdkgen.aontu')


// The shipped schema, unified the way a project's model unifies it.
let _base: any = null
function baseModel(): any {
  if (null == _base) {
    const src = readFileSync(MODEL, 'utf8')
    const errs: any[] = []
    _base = new Aontu().generate(src, { path: MODEL, errs })
    strictEqual(errs.length, 0, 'model errors: ' + errs.map((e: any) => e.msg).join(' | '))
  }
  return _base
}


function isMap(v: any): boolean {
  return null != v && 'object' === typeof v && !Array.isArray(v)
}


// makeOptions sets, where the caller leaves it out, the default of each
// option typed apart from its default, before it validates.
let _typed: any[] | null = null
function typedDefaults(): any[] {
  if (null == _typed) {
    _typed = optionTable(modelWith({}), 'ts').filter((e: any) => e.active && undefined !== e.default)
  }
  return _typed
}

function fillAt(data: any, path: string[], value: any): any {
  const at = isMap(data) ? data : {}
  const [key, ...rest] = path
  if (0 < rest.length) {
    return { ...at, [key]: fillAt(at[key], rest, value) }
  }
  return undefined === at[key] ? { ...at, [key]: JSON.parse(JSON.stringify(value)) } : at
}

// A client spec is checked as makeOptions checks it.
function filled(data: any, spec: any): any {
  return isMap(spec) && isMap(spec.clean) ? typedDefaults().reduce((d: any, e: any) =>
    fillAt(d, e.path.split('.'), e.default), data ?? {}) : data
}


function check(data: any, spec: any): string[] {
  const errs: string[] = []
  try {
    struct.validate(filled(data, spec), spec, { errs })
  }
  catch (e: any) {
    errs.push(e && e.message ? e.message : String(e))
  }
  return errs
}

function accepts(data: any, spec: any): boolean {
  return 0 === check(data, spec).length
}


// A model shaped like a project's: the shipped option records plus a feature
// map, through the fact pass that resolves them.
function modelWith(feature: Record<string, any>): any {
  const base = baseModel()
  return applyFacts({
    name: 'demo',
    main: {
      kit: {
        option: JSON.parse(JSON.stringify(base.main.kit.option)),
        feature: JSON.parse(JSON.stringify(feature)),
      },
    },
  })
}


describe('optionSpec: the standard options', () => {

  test('the shipped schema round-trips the options it documents', () => {
    const spec = optionSpec(modelWith({}))

    ok(accepts({ base: 'https://api.example.com' }, spec))
    ok(accepts({ headers: { 'X-Trace': 'abc' } }, spec))
    ok(accepts({ allow: { method: ['GET'], op: ['load', 'list'] } }, spec))
    ok(accepts({ auth: { active: false } }, spec))
    ok(accepts({ path: { prefix: '/v2' }, limit: { buffer: 1024 } }, spec))

    ok(accepts({ server: { name: 'eu', variable: { tenant_id: 'acme' } } }, spec))
    ok(accepts({ clean: { keys: ['token'], values: ['s3cr3t'], hint: 2, min: 6 } }, spec))
  })

  // The earlier forms are refused before validation, by name; the spec
  // refuses them too.
  test('an earlier type, or a credential no scheme reads, fails the spec', () => {
    const spec = optionSpec(modelWith({}))
    ok(!accepts({ allow: { method: 'GET' } }, spec))
    ok(!accepts({ clean: { keys: 'token' } }, spec))
    ok(!accepts({ clean: { hint: '2' } }, spec))
    ok(!accepts({ clean: { hint: 2.5 } }, spec))
    ok(!accepts({ server: { tenant_id: 'acme' } }, spec))
    ok(!accepts({ server: 'eu' }, spec))
    ok(!accepts({ apikey: 'k' }, spec))
    ok(!accepts({ prefix: '/v2' }, spec))
  })

  test('`test` survives the model read', () => {
    // getModelPath filters `active: false` children by default, and a SPEC is
    // full of them — `test: { active: false }` is a default, not a switch.
    // Filtered out, validate rejected `{ test: { active: true } }` outright.
    const spec = optionSpec(modelWith({}))
    ok(accepts({ test: { active: true } }, spec))
    ok(!accepts({ test: { active: true, entity: { widget: { x: 1 } } } }, spec),
      'test.entity is retired')
  })

  test('a wrong type is rejected', () => {
    const spec = optionSpec(modelWith({}))
    ok(!accepts({ base: 42 }, spec))
    ok(!accepts({ allow: { method: [1] } }, spec))
  })

  test('`extend` passes class instances through', () => {
    // The station adopt seam: feature INSTANCES, not data. Without an entry
    // validate dropped the key and the constructor silently adopted nothing.
    class AFeature { name = 'a' }
    const spec = optionSpec(modelWith({}))
    const out: any = struct.validate(filled({ extend: [new AFeature()] }, spec), spec, { errs: [] })
    ok(Array.isArray(out.extend) && out.extend[0] instanceof AFeature)
  })

  test('an unknown feature block gains no `active` default', () => {
    const spec = optionSpec(modelWith({}))
    const out: any = struct.validate(
      filled({ feature: { mine: { endpoint: '/events' } } }, spec), spec, { errs: [] })
    deepStrictEqual(out.feature.mine, { endpoint: '/events' })
    ok(accepts({ feature: { mine: { active: true } } }, spec))
    ok(!accepts({ feature: { mine: { active: 'yes' } } }, spec))
  })

  test('a caller-supplied fetch survives validation', () => {
    const fetch = async () => ({ status: 200 })
    const spec = optionSpec(modelWith({}))
    const out: any = struct.validate(filled({ system: { fetch } }, spec), spec, { errs: [] })
    strictEqual(out.system.fetch, fetch)
  })
})


const FEATURES = {
  cache: {
    name: 'cache',
    active: true,
    config: { options: { active: false, ttl: 5000, max: 256, methods: ['GET'] } },
  },
  cost: {
    name: 'cost',
    active: true,
    config: {
      options: { active: false, unit: 0, currency: 'USD', header: '', rates: {} },
      optspec: { sink: sentinel('FUNCTION') },
    },
  },
  gone: {
    name: 'gone',
    active: false,
    config: { options: { active: false } },
  },
}


describe('optionSpec: the feature half', () => {

  test('a declared feature option is type-checked', () => {
    const spec = optionSpec(modelWith(FEATURES))
    ok(accepts({ feature: { cache: { active: true, ttl: 100 } } }, spec))
    ok(!accepts({ feature: { cache: { active: true, ttl: 'soon' } } }, spec),
      'the whole point: a mistyped feature option used to be silently ignored')
  })

  test('a caller names only the options they want to change', () => {
    // Feature defaults are applied by the feature's own code, so every
    // option is optional here — naming two of nine must not require the
    // other seven.
    const spec = optionSpec(modelWith(FEATURES))
    ok(accepts({ feature: { cost: { active: true, unit: 0.002 } } }, spec))
    ok(accepts({ feature: { cache: {} } }, spec))
  })

  test('a numeric default does not forbid a fractional value', () => {
    // cost declares `unit: 0` and documents 0.002.
    const spec = optionSpec(modelWith(FEATURES))
    ok(accepts({ feature: { cost: { unit: 0.002 } } }, spec))
  })

  test('an option with no default is typed through config.optspec', () => {
    const spec = optionSpec(modelWith(FEATURES))
    ok(accepts({ feature: { cost: { sink: () => undefined } } }, spec))
    ok(!accepts({ feature: { cost: { sink: 'not a function' } } }, spec))
  })

  test('a feature is optional, and an absent one stays absent', () => {
    const spec = optionSpec(modelWith(FEATURES))
    const out: any = struct.validate(filled({}, spec), spec, { errs: [] })
    deepStrictEqual(out.feature, {}, 'no sentinel key leaks into the options')
  })

  test('an inactive feature contributes no entry', () => {
    const spec: any = optionSpec(modelWith(FEATURES))
    strictEqual(spec.feature.gone, undefined)
  })

  test('a feature the model never declared still passes', () => {
    // The `extend` path adopts feature instances the model does not know.
    const spec = optionSpec(modelWith(FEATURES))
    ok(accepts({ feature: { adopted: { active: true, whatever: 1 } } }, spec))
    ok(!accepts({ feature: { adopted: { active: 'yes' } } }, spec),
      'the generic entry still types `active`')
  })
})


describe('featureOptionSpec', () => {

  test('every feature gets `active`, declared or not', () => {
    const spec: any = featureOptionSpec({ name: 'bare' })
    ok(null != spec.active)
    ok(accepts({ active: true }, spec))
  })

  test('closed by default, open only by config.strict false', () => {
    const closed = featureOptionSpec(FEATURES.cache)
    ok(!accepts({ active: true, retires: 5 }, closed))
    ok(accepts({ active: true, ttl: 1 }, closed))
    ok(check({ active: true, retires: 5 }, closed).join(' ').includes('retires'),
      'the refusal names the misspelled key')

    const open = featureOptionSpec({
      name: 'cache',
      config: { strict: false, options: { active: false, ttl: 5000 } },
    })
    ok(accepts({ active: true, undeclared: 1 }, open))
  })

  test('the shipped schema defaults strict to true', () => {
    const feature = new Aontu().generate(readFileSync(MODEL, 'utf8') +
      '\nmain: kit: feature: x: { title: "x", config: options: { active: false } }\n',
    { path: MODEL, errs: [] }).main.kit.feature.x
    strictEqual(feature.config.strict, true)
  })

  test('a type-only declaration wins over a default of the same name', () => {
    const spec: any = featureOptionSpec({
      name: 'x',
      config: { options: { limit: 5 }, optspec: { limit: sentinel('STRING') } },
    })
    ok(accepts({ limit: 'many' }, spec))
    ok(!accepts({ limit: 5 }, spec))
  })
})


describe('entitySpecMap: gated on the feature', () => {

  const ENTITY = {
    widget: {
      name: 'widget',
      fields: { id: { n: 'id', t: sentinel('STRING'), r: true } },
      op: { load: { name: 'load' } },
    },
  }

  function modelWithEntity(validateActive: boolean | null): any {
    const feature: any = {}
    if (null != validateActive) {
      feature.validate = {
        name: 'validate',
        active: validateActive,
        config: { options: { active: false } },
      }
    }
    return {
      main: { kit: { option: baseModel().main.kit.option, feature, entity: ENTITY } },
    }
  }

  test('no validate feature, no specs — and null, not an empty map', () => {
    // The distinction matters: the component emits `{}` either way, but a
    // null says "this target asked for none" rather than "this model has no
    // entities", which is what keeps unrelated projects byte-identical.
    strictEqual(entitySpecMap(modelWithEntity(null)), null)
  })

  test('an inactive validate feature still yields no specs', () => {
    strictEqual(entitySpecMap(modelWithEntity(false)), null)
  })

  test('with the feature active, every entity gets a record and op spec', () => {
    const specs: any = entitySpecMap(modelWithEntity(true))
    ok(null != specs)
    deepStrictEqual(Object.keys(specs), ['widget'])
    deepStrictEqual(Object.keys(specs.widget).sort(), ['data', 'op'])
    deepStrictEqual(Object.keys(specs.widget.op), ['load'])

    ok(accepts({ id: 'w1' }, specs.widget.data))
    ok(!accepts({ id: 7 }, specs.widget.data))
  })
})


describe('optionSpec: what the spec may contain', () => {

  function scalars(node: any, path: string, out: Array<{ path: string, value: any }>) {
    if (Array.isArray(node)) {
      node.forEach((n, i) => scalars(n, path + '[' + i + ']', out))
      return
    }
    if (null != node && 'object' === typeof node) {
      for (const [k, v] of Object.entries(node)) {
        scalars(v, path + '.' + k, out)
      }
      return
    }
    out.push({ path, value: node })
  }

  test('strings and booleans only, so the JSON round-trip is lossless', () => {
    // A union's count is the one number allowed: `$NOF` takes nothing else.
    const NOF = sentinel('NOF')
    const uncounted = (node: any): any => Array.isArray(node) ?
      (NOF === node[0] ? [NOF, ...node.slice(2).map(uncounted)] : node.map(uncounted)) :
      (null != node && 'object' === typeof node ?
        Object.fromEntries(Object.entries(node).map(([k, v]) => [k, uncounted(v)])) : node)
    const spec = uncounted(optionSpec(modelWith(shippedFeatures())))

    const found: Array<{ path: string, value: any }> = []
    scalars(spec, '', found)

    const bad = found.filter((f) =>
      'string' !== typeof f.value && 'boolean' !== typeof f.value)

    deepStrictEqual(bad, [],
      'the option spec must hold only strings and booleans — a number here ' +
      'is a spec that means one thing in ts and another wherever it is ' +
      'parsed from JSON (see the note above this test)')

    ok(0 < found.length, 'the walk found nothing, so it proved nothing')
  })

  test('and it survives a JSON round-trip unchanged', () => {
    // The property the targets actually depend on, asserted directly rather
    // than inferred from the types above.
    const spec = optionSpec(modelWith(shippedFeatures()))
    deepStrictEqual(JSON.parse(JSON.stringify(spec)), spec)
  })


  function shippedFeatures(): Record<string, any> {
    const dir = Path.resolve(__dirname, '..', 'project', '.sdk', 'model', 'feature')
    const index = Path.join(dir, 'feature-index.aontu')
    const errs: any[] = []
    const fmodel: any = new Aontu().generate(readFileSync(index, 'utf8'),
      { path: index, errs })
    strictEqual(errs.length, 0)
    return fmodel.main.kit.feature
  }
})


describe('optionSpec: the shipped feature set', () => {

  // A feature's own declared default must pass its own spec. The kind of
  // failure this catches is embarrassing rather than subtle: cost declares
  // `unit: 0` and prices in fractions, so reading the default as its exact
  // type made the feature reject its own documented usage.
  function shippedFeatures(): Record<string, any> {
    const dir = Path.resolve(__dirname, '..', 'project', '.sdk', 'model', 'feature')
    const index = Path.join(dir, 'feature-index.aontu')
    const errs: any[] = []
    const fmodel: any = new Aontu().generate(readFileSync(index, 'utf8'),
      { path: index, errs })
    strictEqual(errs.length, 0)
    return fmodel.main.kit.feature
  }


  // A caller sets each at its option's path, which is not always the key the
  // feature's own source reads.
  test('every shipped feature accepts its own declared defaults', () => {
    const fmodel = shippedFeatures()
    const model = modelWith(fmodel)
    const spec = optionSpec(model)
    const records = Object.values<any>(fact(model.main.kit, 'option'))

    for (const name of Object.keys(fmodel)) {
      const opts = records
        .filter((rec: any) => name === rec.feature && rec.active && undefined !== rec.default)
        .reduce((at: any, rec: any) => fillAt(at, rec.path.split('.').slice(2), rec.default), {})
      const data = { feature: { [name]: { ...opts, active: true } } }
      ok(accepts(data, spec), name + ': ' + check(data, spec).join('; '))
    }
  })

  test("validate's mode is closed to the two values it implements", () => {
    // Read by example, `mode: 'throw'` is only "a string", and the runtime
    // treats anything that is not 'report' as throw — so `mode: 'repot'`
    // would keep enforcement on while its author believed otherwise.
    const spec = optionSpec(modelWith(shippedFeatures()))
    ok(accepts({ feature: { validate: { active: true, mode: 'throw' } } }, spec))
    ok(accepts({ feature: { validate: { active: true, mode: 'report' } } }, spec))
    ok(!accepts({ feature: { validate: { active: true, mode: 'repot' } } }, spec))
  })

  test('every shipped feature accepts a bare activation', () => {
    // The smallest thing a caller ever writes. A spec that rejects it is a
    // spec that breaks every project the moment it lands.
    const fmodel = shippedFeatures()
    const spec = optionSpec(modelWith(fmodel))

    for (const name of Object.keys(fmodel)) {
      ok(accepts({ feature: { [name]: { active: true } } }, spec),
        name + ': ' + check({ feature: { [name]: { active: true } } }, spec).join('; '))
    }
  })

  // makeOptions validates against the spec less the optional entries the
  // options leave out. Each validate the shipped ts and js templates make is
  // held here to the result, or the error, of the full spec.
  const CALLS: any[] = [
    undefined,
    {},
    { feature: {} },
    { feature: { test: { active: true } } },
    { feature: { retry: { active: true, retires: 5 } } },
    { feature: { log: { active: 'yes' } } },
    { feature: { cache: 'on' } },
    { feature: { cache: null, zzz: { active: true } } },
    { feature: { zzz: 7 } },
    { feature: 7 },
    { feature: null, headers: { a: 'b' } },
    { feature: [{ name: 'retry', active: true }, { name: 'test', active: true }] },
    { test: { active: true } },
    { limit: { buffer: 'big' } },
    { limit: { buffer: 10 }, bogus: 1 },
  ]

  for (const lang of ['ts', 'js']) {
    test(lang + ': makeOptions leaves out only what changes no outcome', () => {
      const spec = optionSpec(modelWith(shippedFeatures()))
      const seen = makeOptionsChecked(lang, spec, CALLS)
      strictEqual(seen.compared, CALLS.length)
      ok(0 < seen.dropped, 'no call left an entry out, so nothing was compared')
    })

    test(lang + ': makeOptions keeps a map spec closed', () => {
      const optional = ['`$NOF`', { min: 1 }, '`$NUMBER`', '`$NIL`']
      const calls = [{}, { bogus: 1 }, { bogus: 'x' }]

      strictEqual(makeOptionsChecked(lang, { a: optional }, calls).dropped, 0)
      ok(0 < makeOptionsChecked(lang, { a: optional, '`$CHILD`': '`$NUMBER`' }, calls).dropped)
      ok(0 < makeOptionsChecked(lang, { a: optional, '`$CHILD`': optional }, calls).dropped)
    })
  }

  function makeOptionsChecked(lang: string, full: any, calls: any[]):
  { compared: number, dropped: number, differ: string[] } {
    const tm = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm', lang, 'src', 'utility')
    const base: any = 'ts' === lang ? struct :
      new (require(Path.join(tm, 'StructUtility.js')).StructUtility)()
    const size = (s: any) => base.keysof(s).length + base.keysof(base.getprop(s, 'feature')).length
    const seen = { compared: 0, dropped: 0, differ: [] as string[] }

    const checked = {
      ...base,
      validate: (data: any, spec: any) => {
        const want = outcome(base, data, full)
        const got = outcome(base, data, spec)
        if (!isDeepStrictEqual(got, want) || JSON.stringify(got) !== JSON.stringify(want)) {
          seen.differ.push(JSON.stringify(data) + ': ' + JSON.stringify(got) +
            ' against ' + JSON.stringify(want))
        }
        seen.compared++
        seen.dropped += size(full) - size(spec)
        if (null != got.err) {
          throw new Error(got.err)
        }
        return got.out
      },
    }

    const { makeOptions } = sandboxLoad(Path.join(tm, 'MakeOptionsUtility.' + lang), {
      '../types': {},
      '../Schema': schema({ OPTSPEC: full }),
      './CleanUtility': {
        clean: (_c: any, v: any) => v,
        cleanAdd: () => null,
        cleanAddSensitive: () => null,
        cleanDefaults: () => ({}),
        cleanValues: () => [],
        makeCleanConfig: (c: any) => c,
      },
    })

    for (const options of calls) {
      const utility = { struct: checked }
      try {
        makeOptions({ utility, options: base.clone(options), config: {}, error: ctxerror })
      }
      catch (_e: any) {
        // Refused as the full spec refuses it, or recorded in `differ`.
      }
    }
    deepStrictEqual(seen.differ, [], lang)
    return seen
  }

  function outcome(struct: any, data: any, spec: any): { out?: any, err?: string } {
    try {
      return { out: struct.validate(struct.clone(data), spec) }
    }
    catch (e: any) {
      return { err: e.message }
    }
  }
})


describe('optionSpec: the union every target reads', () => {

  const SDK = Path.resolve(__dirname, '..', 'project', '.sdk')
  const NOF = sentinel('NOF')
  const ONE = sentinel('ONE')

  const feature = {
    log: { name: 'log', active: true, config: { options: { active: false, level: 'info' } } },
  }

  function has(node: any, name: string): boolean {
    return JSON.stringify(node).includes(JSON.stringify(name))
  }

  test('every target is handed `$NOF`', () => {
    for (const target of ['ts', 'swift']) {
      const spec = optionSpec(modelWith(feature), target)
      ok(has(spec, NOF) && !has(spec, ONE), target)
    }
  })

  test('entity specs are handed `$NOF` too', () => {
    const model = {
      main: {
        kit: {
          option: baseModel().main.kit.option,
          feature: { validate: { name: 'validate', active: true, config: { options: {} } } },
          entity: {
            widget: {
              name: 'widget',
              fields: { note: { n: 'note', t: sentinel('STRING'), r: false } },
            },
          },
        },
      },
    }
    ok(has(entitySpecMap(model, 'swift'), NOF) && !has(entitySpecMap(model, 'swift'), ONE))
    ok(has(entitySpecMap(model, 'py'), NOF))
  })

  test('a spec that still names `$ONE` is refused at generation', () => {
    throws(() => modelWith({
      old: {
        name: 'old', active: true,
        config: { options: {}, optspec: { mode: [ONE, sentinel('STRING'), sentinel('NUMBER')] } },
      },
    }), /option `feature\.old\.mode`: the struct spec names .* at feature\.old\.mode\.0/)
  })

  function treeHas(dir: string, needle: string): boolean {
    for (const ent of readdirSync(dir, { withFileTypes: true })) {
      const path = Path.join(dir, ent.name)
      if (ent.isDirectory() ? treeHas(path, needle) :
        readFileSync(path, 'utf8').includes(needle)) {
        return true
      }
    }
    return false
  }

  test('every target ships a struct that implements `$NOF`, and none `$ONE`', () => {
    const cmp = Path.join(SDK, 'src', 'cmp')
    const schema = readdirSync(cmp)
      .filter((t) => existsSync(Path.join(cmp, t, 'Schema_' + t + '.ts')))
      .sort()
    ok(10 < schema.length, 'found only ' + schema.length + ' targets with a Schema component')

    for (const t of schema) {
      const tm = Path.join(SDK, 'tm', t)
      ok(!treeHas(tm, 'The $ONE validator'),
        t + ': its struct still implements `$ONE`, so it cannot read the `$NOF` it is handed')
      ok(treeHas(tm, '$NOF'), t + ': its struct does not implement `$NOF`')
    }
  })
})


describe('optionSpec: closed for a known feature, open for an extend name', () => {

  const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm', 'ts', 'src', 'utility')
  const RETRY = {
    retry: {
      name: 'retry', active: true,
      config: { options: { active: false, retries: 2, statuses: [503, 504] } },
    },
  }

  function makeOptionsOver(spec: any): any {
    const media = sandboxLoad(Path.join(TM, 'MediaUtility.ts'), {})
    const clean = sandboxLoad(Path.join(TM, 'CleanUtility.ts'), {
      '../types': {}, '../Schema': schema({ OPTSPEC: { clean: CLEAN_DEFAULTS } }), './MediaUtility': media,
    })
    return sandboxLoad(Path.join(TM, 'MakeOptionsUtility.ts'), {
      '../types': {}, '../Schema': schema({ OPTSPEC: spec }), './CleanUtility': clean,
    }).makeOptions
  }

  test('the spec refuses a misspelled known option, naming it, and takes an extend block', () => {
    const spec = optionSpec(modelWith(RETRY))
    ok(check({ feature: { retry: { active: true, retires: 5 } } }, spec).join(' ').includes('retires'))
    ok(accepts({ feature: { station: { active: true, mode: 'adopt' } } }, spec))
    ok(!accepts({ feature: { station: 5 } }, spec), 'a non-object under an unknown name')
  })

  test('construction takes an extend instance switched on by an unknown name', () => {
    const makeOptions = makeOptionsOver(optionSpec(modelWith(RETRY)))
    const config = { feature: { retry: { options: RETRY.retry.config.options } } }
    const station = { name: 'station', active: true }
    const ctx: any = { utility: { struct }, config, error: ctxerror, options: {
      feature: { station: { active: true } }, extend: [station],
    } }
    const opts = makeOptions(ctx)
    strictEqual(opts.feature.station.active, true)
    const { DERIVED, option } = sandboxLoad(Path.join(TM, 'OptionUtility.ts'),
      { '../types': {}, '../Schema': schema() })
    ok(option(ctx, DERIVED.featureorder).includes('station'))

    const bad: any = { utility: { struct }, config, error: ctxerror, options: {
      feature: { retry: { active: true, retires: 5 } },
    } }
    throws(() => makeOptions(bad), (err: any) =>
      'options_invalid' === err.code && /retires/.test(err.message))
  })

  test('a model default fills the keys a caller leaves out, and a caller list replaces it', () => {
    const makeOptions = makeOptionsOver(optionSpec(modelWith(RETRY)))
    const config = { feature: { retry: { options: { active: true, retries: 2, statuses: [503, 504] } } } }
    const plain: any = makeOptions({ utility: { struct }, config, options: {} })
    deepStrictEqual(plain.feature.retry, { active: true, retries: 2, statuses: [503, 504] })
    const given: any = makeOptions({ utility: { struct }, config,
      options: { feature: { retry: { statuses: [] } } } })
    deepStrictEqual(given.feature.retry.statuses, [])
    const off: any = makeOptions({ utility: { struct }, config,
      options: { feature: [{ name: 'retry', active: false }] } })
    strictEqual(off.feature.retry.active, false)
  })
})


// A project moves a feature's option deeper inside the feature by naming it:
// the spec types it at its leaf, and each map above it is optional and closed.
describe('optionSpec: a feature option moved deeper inside its feature', () => {

  const MOVED = "main: kit: feature: audit: option: sink: name: 'hook.sink'\n"
  const model = makeModel(['ts'], undefined, MOVED, ['test', 'audit'], undefined, API_MODEL)
  model.const = { name: model.name, Name: 'Demo' }
  const config = configDefinition(model, 'ts').def
  const OPTSPEC = optionSpec(model, 'ts')
  const OPTION = Object.fromEntries(optionTable(model, 'ts').map(({ id, ...entry }: any) => [id, entry]))
  const sink = () => null

  test('the type is at the leaf, beneath an optional map', () => {
    deepStrictEqual(struct.getpath(OPTSPEC, 'feature.audit.2.hook'),
      ['`$NOF`', { min: 1 }, { sink: ['`$NOF`', { min: 1 }, '`$FUNCTION`', '`$NIL`'] }, '`$NIL`'])
    strictEqual(OPTION['feature.audit.hook.sink'].key, 'sink')
  })

  for (const lang of ['ts', 'js']) {
    test(lang + ': makeOptions takes the map with or without the option, and the source reads its key', () => {
      const dir = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm', lang, 'src', 'utility')
      const sch = schema({ OPTION, OPTSPEC })
      const media = sandboxLoad(Path.join(dir, 'MediaUtility.' + lang), {})
      const clean = sandboxLoad(Path.join(dir, 'CleanUtility.' + lang),
        { '../types': {}, '../Schema': sch, './MediaUtility': media })
      const option = sandboxLoad(Path.join(dir, 'OptionUtility.' + lang),
        { '../types': {}, '../Schema': sch, './StructUtility': struct })
      const { makeOptions } = sandboxLoad(Path.join(dir, 'MakeOptionsUtility.' + lang),
        { '../types': {}, '../Schema': sch, './CleanUtility': clean, './OptionUtility': option })
      const make = (audit: any) => {
        const ctx: any = { utility: { struct }, config: struct.clone(config), error: ctxerror,
          options: { feature: { audit: { active: true, ...audit } } } }
        ctx.options = makeOptions(ctx)
        return option.featureOptions(ctx, 'audit')
      }

      strictEqual(make({}).sink, undefined)
      strictEqual(make({ hook: {} }).sink, undefined)
      strictEqual(make({ hook: { sink } }).sink, sink)
      for (const hook of [{ sink: 5 }, { other: sink }]) {
        throws(() => make({ hook }), (err: any) => 'options_invalid' === err.code)
      }
      throws(() => make({ sink }), (err: any) => 'option_moved' === err.code &&
        err.message.includes('the feature.audit.sink option has moved: set feature.audit.hook.sink instead'))
    })
  }
})
