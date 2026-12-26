import { describe, test } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import {
  BASIC_TEMPLATED, CRUD_MODEL, docsRoot, entityOnly, generateFiles, makeModel, matchSlotModel,
} from './generateharness'
import { CODEC_MODEL, SESSION_MODEL } from './codeccases'


type Reader = {
  fence: string
  // The names that the import statements of a block bring in.
  brings: (code: string) => string[]
  // The names a block uses that an import must bring in, given all that its page shows.
  uses: (code: string, page: string) => string[]
}


const all = (code: string, re: RegExp): string[] => [...code.matchAll(re)].map((m) => m[1])

const TYPE_NAME = /(?<![\w$.@])([A-Z]\w*)/g

const JAVA_LANG = ['Boolean', 'Exception', 'Integer', 'Long', 'Object', 'RuntimeException', 'String', 'System']

const KOTLIN_DEFAULT = ['Any', 'ByteArray', 'Exception', 'Int', 'List', 'Long', 'Map', 'MutableMap',
  'RuntimeException', 'String', 'System']

const node = (fence: string): Reader => ({
  fence,
  brings: (code) => all(code, /^(?:import|const)\s*\{\s*(\w+)\s*\}\s*(?:from\s|=\s*require\()/gm),
  uses: (code) => all(code, /(?<![\w$.])(?:new\s+)?([A-Z]\w*)(?=\.|(?<=new\s+\w+)\()/g)
    .filter((name) => !(name in globalThis)),
})

const READERS: Record<string, Reader> = {
  ts: node('ts'),
  js: node('js'),
  java: {
    fence: 'java',
    brings: (code) => all(code, /^import\s+(?:\w+\.)+(\w+);$/gm),
    uses: (code) => all(code, TYPE_NAME).filter((name) => !JAVA_LANG.includes(name)),
  },
  kotlin: {
    fence: 'kotlin',
    brings: (code) => all(code, /^import\s+(?:\w+\.)+(\w+)$/gm),
    uses: (code) => all(code, TYPE_NAME).filter((name) => !KOTLIN_DEFAULT.includes(name)),
  },
  go: {
    fence: 'go',
    brings: (code) => [...code.matchAll(/^import (?:\(\n([\s\S]*?)^\)|(.*))$/gm)]
      .flatMap((m) => (m[1] ?? m[2]).trim().split(/\s*\n\s*/))
      .map((spec) => spec.replace(/^(\w+) .*$|^"(?:.*\/)?(\w+)"$/, '$1$2')),
    // A lower-case name before an exported one: a package, unless the page declares it.
    uses: (code, page) => all(code, /(?<![\w.)\]])([a-z]\w*)\.[A-Z]/g).filter((name) =>
      !new RegExp('\\b' + name + '\\b[\\w, ]* :=|\\bvar ' + name + '\\b|[(,]\\s*' + name + ' [\\w*.\\[\\]]+').test(page)),
  },
}

const PAGES: Record<string, (target: string) => string> = {
  'the root README': () => 'README.md',
  README: (target) => target + '/README.md',
  REFERENCE: (target) => target + '/REFERENCE.md',
}

const bare = (code: string) => code
  .replace(/"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'/g, '""').replace(/\/\/.*$/gm, '')

const MODELS: [string, string | undefined, string[]?][] = [
  ['three entities', undefined],
  ['an entity with every operation', CRUD_MODEL],
  ['one operation', entityOnly('', 'ambient')],
  ['a credential and a server variable', BASIC_TEMPLATED],
  ['files', matchSlotModel()],
  ['files, with the binary feature', CODEC_MODEL, ['test', 'log', 'binary']],
  ['an upload session', SESSION_MODEL, ['test', 'log', 'binary']],
]


describe('an example of each page names nothing its page does not import', () => {
  for (const [what, extra, features] of MODELS) {
    test('for ' + what, async () => {
      const files = await generateFiles(makeModel(Object.keys(READERS), undefined, extra, features),
        docsRoot({ nodes: [] }))
      const missing: string[] = []
      for (const [target, { fence, brings, uses }] of Object.entries(READERS)) {
        for (const [page, path] of Object.entries(PAGES)) {
          const blocks = [...String(files[path(target)]).matchAll(
            new RegExp('^```' + fence + '\\n([\\s\\S]*?)^```$', 'gm'))].map((m) => m[1])
          ok(0 < blocks.length, target + ': ' + page + ' shows no example')
          const first = blocks.map(brings).find((names) => 0 < names.length) ?? []
          for (const block of blocks) {
            const known = [...first, ...brings(block)]
            missing.push(...[...new Set(uses(bare(block), blocks.join('\n')))]
              .filter((name) => !known.includes(name))
              .map((name) => target + ': ' + page + ': ' + name + ' in:\n' + block))
          }
        }
      }
      deepStrictEqual(missing, [])
    })
  }
})
