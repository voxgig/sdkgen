import { before, describe, test } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import {
  bundledTargets, docsRoot, generateFiles, makeModel, soleOp,
} from './generateharness'


const KIT = 'kit'


describe('the event streams section of each REFERENCE', () => {

  let targets: string[] = []

  before(() => {
    const all: Record<string, any> = makeModel(bundledTargets(), undefined, '', []).main[KIT].target
    targets = Object.keys(all).filter((t: string) => '' === all[t].consumes).sort()
  })

  // Each target's page, and its section as one line, null where there is none.
  const written = async (source: string): Promise<Record<string, { page: string, text: string | null }>> => {
    const files = await generateFiles(makeModel(targets, undefined, source), docsRoot({ nodes: [] }))
    return Object.fromEntries(targets.map((target: string) => {
      const page = files[target + '/REFERENCE.md']
      const parts = page.split('### Event streams\n')
      ok(parts.length <= 2, target + ' has the section twice')
      return [target, {
        page, text: 2 === parts.length ? parts[1].split('\n---\n')[0].replace(/\s+/g, ' ').trim() : null,
      }]
    }))
  }

  const absent = async (source: string, words: RegExp): Promise<string[]> =>
    Object.entries(await written(source))
      .filter(([_target, { text }]) => null == text || words.test(text)).map(([target]) => target)


  test('says what an operation, a list and a direct call give', async () => {
    for (const [target, { page, text }] of Object.entries(await written(''))) {
      for (const words of ['`text/event-stream`', 'returns when the server has ended the stream',
        '`$body`', '`limit.buffer`', '`response_too_large`',
        'A `list` fails with the code `response_content_type`', ' gives the text as its `data`.',
        'a transport of your own through the `system.fetch` option']) {
        ok(text?.includes(words), target + ' does not say: ' + words + '\n' + text)
      }
      ok(page.indexOf('### Event streams') < page.lastIndexOf('\n## '), target)
    }
  })


  test('names a call as the headings of the same page do', async () => {
    for (const [target, { page, text }] of Object.entries(await written(''))) {
      const headings = page.split('\n').filter((line) => line.startsWith('#### ')).join('\n')
      const data = text?.match(/read it from `([^`]+)`/)?.[1] ?? ''
      const direct = text?.match(/`([^`]+)` gives the text/)?.[1] ?? ''
      for (const said of [data, direct]) {
        const name = said.startsWith('(') ? said : said.replace(/\(\w*\)$|\/\d+$/, '')
        ok('' !== name && headings.includes(name), target + ' has no heading for ' + said)
      }
    }
  })


  test('says nothing of an operation the SDK lacks', async () => {
    deepStrictEqual(await absent(soleOp('load'), /`list`|response_content_type/), [])
    deepStrictEqual(await absent(soleOp('list'), /operation's entity|\$body|response_too_large/), [])
  })


  test('names an option as the project does, and leaves out one it retired', async () => {
    const moved = await written("main: kit: option: { 'limit.buffer': path: 'memory.max' }\n" +
      "main: kit: option: { 'system.fetch': path: 'transport.send' }\n")
    for (const [target, { text }] of Object.entries(moved)) {
      ok(text?.includes('A text longer than the `memory.max` option fails'), target + ': ' + text)
      ok(text?.includes('through the `transport.send` option.'), target + ': ' + text)
    }
    deepStrictEqual(await absent("main: kit: option: { 'limit.buffer': active: false }\n" +
      "main: kit: option: { 'system.fetch': active: false }\n",
      /A text longer|response_too_large|one by one/), [])
  })
})
