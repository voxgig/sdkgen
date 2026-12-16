// ProjectName SDK: the shared config after test-mode operations.
//
// Every client reads one config, so an operation that writes into it changes
// what each client after it reads. This file calls each operation at each
// endpoint, with every path and query parameter given, then compares.

import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'


import { ProjectNameSDK } from '..'


describe('shared config', () => {

  test('test-mode operations leave it as built', async (t) => {
    const client: any = ProjectNameSDK.test()
    const config = client._rootctx.config
    const entities: Record<string, any> = new config.constructor().entity || {}
    if (0 === Object.keys(entities).length) {
      return t.skip('this SDK has no entity')
    }

    const accessor: Record<string, string> = {}
    for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(client))) {
      if (!/^[A-Z]/.test(m) || 'function' !== typeof client[m]) { continue }
      let inst: any
      try { inst = client[m]() }
      catch (e) { continue }
      if (null != inst && 'string' === typeof inst.name) { accessor[inst.name] = m }
    }

    let calls = 0
    for (const name of Object.keys(entities).sort()) {
      if (null == accessor[name]) { continue }
      for (const [opname, op] of Object.entries<any>(entities[name].op || {})) {
        for (const point of op.points || []) {
          const ent = client[accessor[name]]()
          if ('function' !== typeof ent[opname]) { continue }
          const args: Record<string, string> = {}
          for (const kind of ['params', 'query']) {
            for (const arg of point.args?.[kind] || []) { args[arg.name] = 'p1' }
          }
          try { await ent[opname](args) }
          catch (e) { }
          calls++
        }
      }
    }

    ok(0 < calls, 'no operation was called')
    deepStrictEqual(config, new config.constructor(),
      'a test-mode operation changed the config every client shares')
  })

})
