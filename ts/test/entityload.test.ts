import { after, before, describe, test } from 'node:test'
import { deepStrictEqual, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { generateLoadable, makeModel } from './generateharness'


// The entity modules of an SDK that this process has loaded.
function loaded(root: string): string[] {
  const folder = Fs.realpathSync(root) + Path.sep
  return Object.keys(require.cache)
    .filter((file) => file.startsWith(folder) && 'entity' === Path.basename(Path.dirname(file)))
    .map((file) => Path.basename(file, '.js'))
    .sort()
}


describe('the entity modules of a generated SDK', () => {

  let tmp = ''
  let roots: Record<string, string> = {}

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-entityload-'))
    roots = await generateLoadable(makeModel(['ts', 'js']), tmp)
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const target of ['ts', 'js']) {
    test(target + ': an entity\'s module is loaded by the first call of its accessor', () => {
      const root = roots[target]
      const { DemoSDK } = require(root)
      const client = new DemoSDK({})
      deepStrictEqual(loaded(root), [], 'making a client loads no entity')

      const planet = client.Planet()
      deepStrictEqual(loaded(root), ['PlanetEntity'])
      strictEqual(client.Planet().constructor, planet.constructor)

      client.Console()
      deepStrictEqual(loaded(root), ['ConsoleEntity', 'PlanetEntity'])
    })
  }
})
