import { test, describe } from 'node:test'
import { deepStrictEqual, strictEqual } from 'node:assert'
import Fs from 'node:fs'
import Path from 'node:path'

import { applyFacts, fact } from '../dist/sdkgen.js'
import { LANG_LABEL } from '../dist/legacy/title'
import { API_MODEL, graphqlOnly, makeModel } from './generateharness'


const KIT = 'kit'

const TARGET_DIR = Path.join(__dirname, '..', 'project', '.sdk', 'model', 'target')


function declaredTitle(target: string): string {
  const src = Fs.readFileSync(Path.join(TARGET_DIR, target + '.aontu'), 'utf8')
  const title = /^\s*title:\s*(['"]?)(.+?)\1\s*$/m.exec(src)
  return null == title ? '' : title[2]
}


function apiName(model: any): string {
  return fact(model.main[KIT], 'apiName').raw
}


describe('title facts', () => {

  test('a declared title is the title fact', () => {
    const target = makeModel(['ts', 'csharp', 'go-cli']).main[KIT].target
    deepStrictEqual(
      Object.fromEntries(['ts', 'csharp', 'go-cli'].map((t) => [t, fact(target[t], 'title')])),
      { ts: 'TypeScript', csharp: 'C#', 'go-cli': 'Go CLI' })
  })

  test('without a title: the origin\'s label, else the installed key', () => {
    const target = applyFacts({
      main: { [KIT]: {
        target: {
          ts2: { name: 'ts2', origname: 'ts' },
          bash: { name: 'bash' },
          go: { name: 'go', title: '' },
        },
      } },
    }).main[KIT].target
    deepStrictEqual(
      Object.fromEntries(['ts2', 'bash', 'go'].map((t) => [t, fact(target[t], 'title')])),
      { ts2: 'TypeScript', bash: 'bash', go: LANG_LABEL.go })
  })

  test('every bundled target has a label, equal to the title it declares', () => {
    const bundled = Fs.readdirSync(TARGET_DIR)
      .filter((f: string) => f.endsWith('.aontu') && 'target-index.aontu' !== f)
      .map((f: string) => f.replace(/\.aontu$/, ''))
      .sort()
    deepStrictEqual(Object.keys(LANG_LABEL).sort(), bundled)
    for (const name of bundled) {
      strictEqual(LANG_LABEL[name], declaredTitle(name), name)
    }
  })

})


describe('the API name and the definition kind', () => {

  test('the API name: the project\'s title, else the spec\'s, else the SDK name and API', () => {
    strictEqual(apiName(makeModel(['ts'])), 'Demo')
    strictEqual(apiName(makeModel(['ts'], undefined,
      "main: kit: text: title: 'Solar System API'")), 'Solar System API')
    strictEqual(apiName(makeModel(['ts'], 'solar-demo', undefined, undefined, 'target',
      API_MODEL.replace("title: 'Demo', ", ''))), 'SolarDemo API')
  })

  test('the API name is escaped beside it, and spec text is vendor text', () => {
    const name = fact(makeModel(['ts'], undefined,
      "main: kit: text: title: 'Pipes | API'").main[KIT], 'apiName')
    strictEqual(name.cell, 'Pipes \\| API')
    strictEqual(name.vendor, false)
    strictEqual(fact(makeModel(['ts']).main[KIT], 'apiName').vendor, true)
  })

  test('the definition kind: openapi, graphql, or none when the points disagree', () => {
    const kind = (extra?: string) => fact(makeModel(['ts'], undefined, extra).main[KIT], 'definitionKind')
    strictEqual(kind(), 'openapi')
    strictEqual(kind(graphqlOnly()), 'graphql')
    strictEqual(kind(graphqlOnly().replace(/^main: kit: entity: planet: active: false$/m, '')), '')
    strictEqual(fact(applyFacts({ main: { [KIT]: { target: {} } } }).main[KIT], 'definitionKind'), '')
  })


  test('the document a page shows: a record by its id, with plain fields, or what any server answers', () => {
    const shown = (extra?: string) => fact(makeModel(['ts'], undefined, extra).main[KIT], 'document')
    const asks = (fields: string) =>
      ({ text: 'query($id: String!) { issue(id: $id) { ' + fields + ' } }', vars: { id: 'example_id' } })
    const written = (selection: string) => shown(graphqlOnly().replaceAll('{ id title } }', selection))
    const bare = { text: 'query { __typename }', vars: {} }

    deepStrictEqual(shown(graphqlOnly()), asks('id title'))
    deepStrictEqual(written('{ ...F } } fragment F on Issue { team { id } labels(first: 5) { id } ...G body id url }'),
      asks('id body'))
    deepStrictEqual(written('{ ...F } } fragment F on Issue { team { id } }'), asks('__typename'))
    deepStrictEqual(written('}'), bare)
    deepStrictEqual(shown(graphqlOnly().replaceAll('gqltype: "String!"', 'gqltype: "IssueKey!"')), bare)
    deepStrictEqual(shown(), bare)
  })

})
