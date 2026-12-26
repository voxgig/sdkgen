import { after, before, describe, test } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { entityOnly, generateLoadable, makeModel, soleOp } from './generateharness'


// A load that passes a query parameter the API names another way, a null and a header.
const RENAMED = entityOnly(`
main: kit: entity: leaf: {
  alias: field: {}
  name: "leaf"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: load: { name: "load", points: [ {
    g: {
      params: [
        { k: "param", n: "tree_id", or: "treeId", r: true, t: "\`$STRING\`" }
        { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" }
      ]
      query: [
        { k: "query", n: "view_kind", or: "viewKind", r: true, t: "\`$STRING\`" }
        { k: "query", n: "before", or: "before", r: true, t: "\`$NULL\`" }
      ]
      header: [ { k: "header", n: "x_tenant", or: "X-Tenant", r: true, t: "\`$STRING\`" } ]
    }
    m: "GET", o: "/tree/{treeId}/leaf/{id}"
    s: [{ lit: "tree" }, { var: "tree_id" }, { lit: "leaf" }, { var: "id" }]
    t: { req: "\`reqdata\`", res: "\`body\`" }
  } ] }
}

main: kit: flow: BasicLeafFlow: {
  entity: "leaf", kind: "basic", name: "BasicLeafFlow"
  step: [ { o: "load", i: { ref: "leaf_ref01", srcdatavar: "leaf_ref01_data", suffix: "_dt0" } } ]
}
`)

const HELD: Record<string, { source: string, match: Record<string, any> }> = {
  'the parent\'s id and its own, after a load': { source: soleOp('load'), match: { planet_id: 'example', id: 1 } },
  'the parent\'s id and its own, after a remove': { source: soleOp('remove'), match: { planet_id: 'example', id: 1 } },
  'the names a request sends, less a null and a header': {
    source: RENAMED, match: { tree_id: 'example', id: 'example_id', viewKind: 'example' },
  },
}


const clientClass = (root: string): any => {
  const mod = require(root)
  return mod[Object.keys(mod).find((key: string) => /SDK$/.test(key) && 'function' === typeof mod[key])!]
}


describe('the match a README says its entity holds', () => {

  let tmp = ''
  const roots: Record<string, Record<string, string>> = {}

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-entitystate-'))
    for (const [what, { source }] of Object.entries(HELD)) {
      roots[what] = await generateLoadable(makeModel(['ts', 'js'], undefined, source),
        Path.join(tmp, String(Object.keys(roots).length)))
    }
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const [what, { match }] of Object.entries(HELD)) {
    for (const target of ['ts', 'js']) {
      test(target + ': is what it holds: ' + what, async () => {
        const root = roots[what][target]
        const readme = Fs.readFileSync(Path.join(root, 'README.md'), 'utf8')
        const code = /```(?:ts|js)\n([^]*?)\n```/.exec(readme.slice(readme.indexOf('Entity instances are stateful')))![1]
        const said = /^\/\/ (\w+)\.match\(\) returns (\{.*\})$/m.exec(code)
        ok(null != said, 'the example does not say what match() returns:\n' + code)

        const SDK = clientClass(root)
        const fetch = async () => new Response('{"id":"r01"}', { headers: { 'content-type': 'application/json' } })
        const held = await new Function('client',
          `return (async () => {\n${code}\nreturn ${said[1]}.match()\n})()`)(new SDK({ system: { fetch } }))

        deepStrictEqual({ ...held }, match)
        deepStrictEqual(new Function('return (' + said[2] + ')')(), match, code)
      })
    }
  }
})


describe('the call a README keeps an entity\'s state by', () => {
  for (const op of ['load', 'update', 'patch', 'remove']) {
    test('reaches the operation\'s route, where the API has ' + op + ' alone', async () => {
      const tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-entitystate-'))
      try {
        const roots = await generateLoadable(makeModel(['ts', 'js'], undefined, soleOp(op)), tmp)
        for (const target of ['ts', 'js']) {
          const readme = Fs.readFileSync(Path.join(roots[target], 'README.md'), 'utf8')
          const code = /```(?:ts|js)\n([^]*?)\n```/.exec(readme.slice(readme.indexOf('### Retain entity state')))![1]
          const asked: string[] = []
          const fetch = async (url: string) => {
            asked.push(url.split('/').slice(-4).join('/'))
            return new Response('{"id":1}', { headers: { 'content-type': 'application/json' } })
          }
          await new Function('client', 'console', `return (async () => {\n${code}\n})()`)(
            new (clientClass(roots[target]))({ system: { fetch } }), { log: () => null })
          deepStrictEqual(asked, ['planet/example_planet_id/leaf/1'], target + ':\n' + code)
        }
      } finally {
        Fs.rmSync(tmp, { recursive: true, force: true })
      }
    })
  }
})
