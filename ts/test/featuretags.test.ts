import { test, describe } from 'node:test'
import { ok, strictEqual, deepStrictEqual } from 'node:assert'
import Path from 'node:path'

import { memfs } from 'memfs'

import { SdkGen } from '../dist/sdkgen.js'
import { carries, featureApplies, shippedProvides } from '../dist/helpers/applicability.js'
import { compileModel } from '../dist/helpers/modelcheck.js'
import { heldOff, optionTable } from '../dist/helpers/optspec'
import { API_MODEL, STAGE, SCAFFOLD, makeModel, makeRoot, layeredFs, makeLog } from './generateharness'
import { PAYCONEX_MODEL } from './hmacvectors'


const SECRETS_ON = 'main: kit: feature: secrets: active: true'


async function generated(alter: (model: any) => void): Promise<{ warnings: any[], files: any }> {
  const warnings: any[] = []
  const { fs, vol } = memfs({})
  const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog([], warnings) })
  const model = makeModel(['ts'], undefined, SECRETS_ON, ['test', 'log', 'secrets'])
  alter(model)
  const cwd = process.cwd()
  process.chdir(SCAFFOLD)
  try {
    strictEqual((await sdkgen.generate({ model, root: makeRoot() })).ok, true)
  }
  finally {
    process.chdir(cwd)
  }
  return {
    warnings: warnings.filter((w: any) => 'feature-not-applicable' === w.point),
    files: Object.fromEntries(Object.entries(vol.toJSON())
      .map(([p, text]) => ['/' + Path.relative(STAGE, p).split(Path.sep).join('/'), text])),
  }
}


async function warningsFor(alter: (model: any) => void): Promise<any[]> {
  return (await generated(alter)).warnings
}


describe('feature tags', () => {

  test('the shipped ts target provides sekreto', () => {
    ok(shippedProvides('ts').includes('sekreto'), JSON.stringify(shippedProvides('ts')))
    deepStrictEqual(shippedProvides('no-such-target'), [])
  })


  // A project's ts copy that lacks a tag drops an active feature that needs it;
  // the shipped ts provides it, so the remedy is a refresh.
  test('an active feature an old copy cannot take warns, with the refresh', async () => {
    const found = await warningsFor((model: any) => { model.main.kit.target.ts.provides = { option: 5 } })
    strictEqual(found.length, 1, JSON.stringify(found))
    deepStrictEqual(found[0].unmet, ['sekreto'])
    ok(/secrets is active but not generated for ts, which does not provide sekreto/.test(found[0].note),
      found[0].note)
    ok(/`voxgig-sdkgen target add ts`/.test(found[0].note), found[0].note)
  })


  test('a target from another package is not told to refresh from this one', async () => {
    const found = await warningsFor((model: any) => {
      model.main.kit.target.ts.provides = { option: 5 }
      model.main.kit.target.ts.base = '/elsewhere/pack/.sdk'
    })
    strictEqual(found.length, 1, JSON.stringify(found))
    ok(!/refreshes the copy/.test(found[0].note), found[0].note)
  })


  test('a target that provides the tag warns about nothing', async () => {
    deepStrictEqual(await warningsFor(() => { }), [])
  })


  // An add keeps an alias's own model file, so one from before `provides`
  // takes its origin's.
  test('an alias that declares no provides takes its origin\'s', () => {
    const secrets = { needs: { sekreto: true } }
    ok(featureApplies(secrets, { name: 'ts2', origname: 'ts', provides: {} }))
    ok(!featureApplies(secrets, { name: 'ts', provides: {} }), 'an unaliased copy took the shipped tags')
    ok(!featureApplies(secrets, { name: 'ts2', origname: 'ts', base: '/elsewhere/pack/.sdk', provides: {} }),
      'an alias from another package took this package\'s tags')
    ok(!featureApplies(secrets, { name: 'ts2', origname: 'ts', provides: { schema: true } }),
      'an alias that declares its tags took its origin\'s')
  })
})


describe('the features a target carries', () => {

  test('a target that names none carries every feature', () => {
    ok(carries({ name: 't' }, { name: 'retry' }))
    ok(carries({ name: 't', feature: { carries: {} } }, { name: 'retry' }))
  })


  test('a feature named true makes the map the whole list', () => {
    const target = { name: 't', feature: { carries: { log: true } } }
    ok(carries(target, { name: 'log' }))
    ok(!carries(target, { name: 'retry' }))
    ok(!featureApplies({ name: 'retry' }, target))
  })


  test('a feature named false is never carried', () => {
    const target = { name: 't', feature: { carries: { retry: false } } }
    ok(!carries(target, { name: 'retry' }))
    ok(carries(target, { name: 'log' }), 'a false entry alone made the map a list')
  })


  test('an aliased feature answers to its origin\'s name', () => {
    const alias = { name: 'retry2', origname: 'retry' }
    ok(carries({ name: 't', feature: { carries: { retry: true } } }, alias))
    ok(!carries({ name: 't', feature: { carries: { retry: false } } }, alias))
  })


  test('a project switches off an entry the target wrote as a default', () => {
    const dir = Path.join(SCAFFOLD, 'model', 'target')
    const compiled = (entry: string) => compileModel(
      `@'${Path.join(dir, 'go.aontu').split(Path.sep).join('/')}'\n` +
      `main: kit: target: go: feature: carries: { test: ${entry}, retry: ${entry} }\n` +
      'main: kit: target: go: feature: carries: retry: false',
      Path.join(dir, 'ts.aontu'), { schema: true })

    const fromDefault = compiled('*true | boolean')
    deepStrictEqual(fromDefault.errors, [])
    const go = fromDefault.model?.main?.kit?.target?.go
    ok(!carries(go, { name: 'retry' }), 'the project\'s false did not replace the default')
    ok(carries(go, { name: 'test' }))
    ok(!carries(go, { name: 'log' }), 'the map stopped being the whole list')

    ok(compiled('true').errors.some((e: string) => /feature\.carries\.retry/.test(e)),
      'a plain true unified with the project\'s false')
  })


  test('an active feature the target does not carry is left out, with the warning', async () => {
    const { warnings, files } = await generated((model: any) => {
      model.main.kit.target.ts.feature.carries = { test: true, log: true }
    })

    strictEqual(warnings.length, 1, JSON.stringify(warnings))
    strictEqual(warnings[0].feature, 'secrets')
    deepStrictEqual(warnings[0].carries, { test: true, log: true })
    ok(/secrets is active but not generated for ts, which does not carry it$/.test(warnings[0].note),
      warnings[0].note)

    const without = (await generated((model: any) => {
      model.main.kit.feature.secrets.active = false
    })).files
    const tree = (all: any) => Object.fromEntries(Object.keys(all)
      .filter((p: string) => p.startsWith('/ts/')).map((p: string) => [p, all[p]]))
    ok(Object.keys(tree(files)).some((p: string) => p.includes('/src/feature/log/')))
    deepStrictEqual(Object.keys(tree(files)), Object.keys(tree(without)))
    for (const p of Object.keys(tree(files))) {
      strictEqual(files[p], without[p], p + ' differs from the SDK generated without the feature')
    }
  })


  // A binding keeps an exchange option on without the feature, as the
  // credential pass does in a model with the feature off.
  test('a target holds off only the options a feature it leaves out alone reads', () => {
    const model = makeModel(['ts'], undefined, PAYCONEX_MODEL + '\n' + SECRETS_ON + '\n' +
      "main: kit: config: auth: bind: basicAuth: { user: 'client.id', pass: 'client.secret' }\n",
    ['test', 'log', 'hmac', 'secrets'], undefined, API_MODEL.replace('auth: false', 'auth: true'))
    const exchange = () => ['client.id', 'client.secret', 'client.scope', 'refresh'].map((id) => {
      const entry: any = optionTable(model, 'ts').find((e: any) => id === e.id)
      return [id, entry.active, entry.feature ?? '']
    })
    deepStrictEqual([...heldOff(model, 'ts')], [])
    deepStrictEqual(exchange(), [['client.id', true, 'secrets'], ['client.secret', true, 'secrets'],
      ['client.scope', true, 'secrets'], ['refresh', true, 'secrets']])

    model.main.kit.target.ts.feature.carries = { test: true, log: true, hmac: true }
    deepStrictEqual([...heldOff(model, 'ts')].sort(), ['client.scope', 'refresh'])
    deepStrictEqual(exchange(), [['client.id', true, ''], ['client.secret', true, ''],
      ['client.scope', false, ''], ['refresh', false, '']])
  })


  test('a feature the target names is generated as before', async () => {
    const { warnings, files } = await generated((model: any) => {
      model.main.kit.target.ts.feature.carries = { test: true, log: true, secrets: true }
    })

    deepStrictEqual(warnings, [])
    ok(Object.keys(files).some((p: string) => p.includes('/ts/src/feature/secrets/')))
  })
})
