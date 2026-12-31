import { before, describe, test } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import {
  bundledTargets, docsRoot, generateFiles, makeModel,
} from './generateharness'


const KIT = 'kit'

// An entity whose list takes a query argument, and whose create a form field, of these styles.
const crateModel = (query: string, field: string) => `
main: kit: entity: crate: {
  alias: field: {}
  name: "crate"
  id: { field: "id", name: "id" }
  field: { id: { name: "id", kind: "field", type: "\`$STRING\`", required: true } }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: {
    list: { name: "list", points: [ {
      g: { query: [ { k: "query", n: "range", or: "range", r: false, t: "\`$MAP\`", style: "${query}" } ] }
      m: "GET", o: "/crate", s: [{ lit: "crate" }], t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
    create: { name: "create", points: [ {
      g: {}, m: "POST", o: "/crate", s: [{ lit: "crate" }]
      rb: { kind: "form", media: "application/x-www-form-urlencoded", fields: [ { name: "size", style: "${field}" } ] }
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ] }
  }
}
main: kit: flow: BasicCrateFlow: { entity: "crate", kind: "basic", name: "BasicCrateFlow", step: [] }
`

// The targets whose options and records hold a closed set of value types.
const CLOSED = ['c', 'cpp', 'ocaml', 'rust', 'swift', 'zig']


describe('the section of each REFERENCE on the values a call takes', () => {

  let targets: string[] = []

  before(() => {
    const all: Record<string, any> = makeModel(bundledTargets(), undefined, '', []).main[KIT].target
    targets = Object.keys(all).filter((t: string) => '' === all[t].consumes).sort()
  })

  // Each target's page, and its section, null where there is none.
  const written = async (source: string): Promise<Record<string, { page: string, text: string | null }>> => {
    const files = await generateFiles(makeModel(targets, undefined, source), docsRoot({ nodes: [] }))
    return Object.fromEntries(targets.map((target: string) => {
      const page = files[target + '/REFERENCE.md']
      const parts = page.split('### Values a call takes\n')
      ok(parts.length <= 2, target + ' has the section twice')
      return [target, { page, text: 2 === parts.length ? parts[1].split(/\n(?:---|#+ )/)[0] : null }]
    }))
  }


  test('is there for every target whose calls take a value of any type', async () => {
    const lacking = Object.entries(await written('')).filter(([_t, { text }]) => null == text).map(([t]) => t)
    deepStrictEqual(lacking, CLOSED.filter((t) => targets.includes(t)))
  })


  test('gives a date, a set of values and what a raw request reads its names from', async () => {
    for (const [target, { page, text }] of Object.entries(await written(''))) {
      if (null == text) continue
      const said = text.replace(/\s+/g, ' ')
      for (const words of ['ISO 8601', '| a list |', '`request_body_encode`', '`request_args_invalid`',
        'takes its headers, its query and its path parameters from ', 'It takes the query as text too.',
        'In a path or a header, a list goes out as its items with commas between them, and ',
        ' inside another goes out as its JSON text, such as `{"a":1}`, in a query and a cookie too.',
        'fails a call with the code `request_param_encode`']) {
        ok(said.includes(words), target + ' does not say: ' + words + '\n' + text)
      }
      const rows = text.split('\n').filter((line) => line.startsWith('|'))
      ok(rows.every((row) => 4 === row.split(/(?<!\\)\|/).length), target + '\n' + rows.join('\n'))
      const direct = said.match(/`([^`]+)` takes its headers/)?.[1] ?? ''
      const name = direct.replace(/\(\w*\)$|\/\d+$/, '')
      const headings = page.split('\n').filter((line) => line.startsWith('#### ')).join('\n')
      ok('' !== name && headings.includes(name), target + ' has no heading for ' + direct)
    }
  })


  test('names the brackets of a deepObject only where the API declares one', async () => {
    const [argument, field, commas] = ['a query parameter', 'a field of a form or a multipart body', '`name[key]=a,b`']
    for (const [query, sent, declared] of [
      ['form', 'form', null], ['deepObject', 'form', argument], ['form', 'deepObject', field],
      ['deepObject', 'deepObject', argument + ' or ' + field],
    ]) {
      for (const [target, { text }] of Object.entries(await written(crateModel(query as string, sent as string)))) {
        if (null == text) continue
        const said = text.replace(/\s+/g, ' ')
        strictEqual(said.match(/Where the API declares (.+?) as a `deepObject`/)?.[1] ?? null, declared, target)
        strictEqual(said.includes('`name[]=value`'), null != declared, target)
        strictEqual(said.includes(commas), 'deepObject' === query, target)
        ok(!/\S\n\n\n|undefined/.test(text), target + '\n' + text)
      }
    }
  })

})
