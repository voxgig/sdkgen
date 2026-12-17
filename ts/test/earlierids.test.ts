import { test, describe, before, after } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

// The harness loads the package first: its helpers import each other in a cycle.
import { API_MODEL, BASIC_TEMPLATED, generateFiles, makeModel, makeRoot } from './generateharness'

import { watchEarlierIds } from '../dist/helpers/optionkey.js'


// The components that name a credential by its sdkgen 4 id, `apikey` or
// `password`, and so read it through the scaffolding in helpers/optionkey,
// pinned by target with the reason each remains. A target's port removes its
// entry; when none is left, the scaffolding goes, and this test with it.
const PINS_FILE = Path.join(__dirname, '..', 'test', 'earlierids-pins.json')
const PINS: Record<string, { components: string[], reason: string }> =
  JSON.parse(Fs.readFileSync(PINS_FILE, 'utf8'))

const TARGETS = Fs.readdirSync(Path.resolve(__dirname, '..', 'project', '.sdk', 'model', 'target'))
  .filter((f: string) => f.endsWith('.aontu') && 'target-index.aontu' !== f)
  .map((f: string) => f.replace(/\.aontu$/, '')).sort()

// A key pair bound to `key.id` and `key.secret`: neither earlier id names an
// active record, so every read of one goes through the scaffolding.
const SIGNED = `
main: kit: info: scheme: hmac: {
  type: 'hmac'
  hmac: {
    header: 'authorization'
    value: 'Hmac id="{id}", signature="{signature}"'
    sign: '{method} {path}'
    digest: 'sha256', key: 'utf8', output: 'hex'
  }
}
main: kit: info: requirement: [ [ 'hmac' ] ]
`

// A component's compiled file, as the staged scaffold holds it, or its source
// where the stack is source-mapped.
const COMPONENT = /[\\/]\.sdk[\\/](?:dist|src)[\\/]cmp[\\/]([^\\/]+)[\\/]([^\\/.]+)\.[jt]s:/


describe('the sdkgen 4 credential ids', () => {
  const found: Record<string, Set<string>> = {}

  before(async () => {
    watchEarlierIds(() => {
      const frame = (new Error().stack ?? '').split('\n').map((line) => COMPONENT.exec(line))
        .find((m) => null != m)
      const [target, component] = null == frame ? ['', '(no component)'] : [frame[1], frame[2]]
      ;(found[target] ??= new Set()).add(component)
    })
    for (const [extra, api] of [[BASIC_TEMPLATED, API_MODEL],
      [SIGNED, API_MODEL.replace('auth: false', 'auth: true')]]) {
      await generateFiles(makeModel(TARGETS, undefined, extra, ['test'], undefined, api), makeRoot())
    }
  })

  after(() => watchEarlierIds())

  test('only the pinned components read a credential by its sdkgen 4 id', () => {
    const reached = Object.fromEntries(Object.entries(found).sort()
      .map(([target, set]) => [target, [...set].sort()]))
    const want = Object.fromEntries(Object.entries(reached)
      .map(([target, components]) => [target, { components, reason: PINS[target]?.reason ?? 'TODO' }]))
    deepStrictEqual(reached, Object.fromEntries(Object.entries(PINS)
      .map(([target, pin]) => [target, pin.components])),
    'update ' + PINS_FILE + ' to:\n' + JSON.stringify(want, null, 2))
  })

  test('each pin carries its reason', () => {
    for (const [target, pin] of Object.entries(PINS)) {
      ok(TARGETS.includes(target), target + ': not a bundled target')
      ok(/^pending: \S/.test(pin.reason), target + ': ' + pin.reason)
    }
  })

  test('the scaffolding goes with the last pin', () => {
    ok(0 < Object.keys(PINS).length, 'no component reads a credential by its sdkgen 4 id: ' +
      'delete credentialId and watchEarlierIds from src/helpers/optionkey.ts, this test and its pins')
  })
})
