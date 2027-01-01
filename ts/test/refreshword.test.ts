
import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { isJunk } from '../dist/helpers/junk.js'


// A request for an access token is a refresh, the first one included. Nothing
// here says that a token is bought; EVERYDAY holds the lines where a word for
// buying means something else, or names what it was called.

const ROOT = Path.resolve(__dirname, '..', '..')

const TREES = ['README.md', 'docs', 'ts/README.md', 'ts/bin', 'ts/build', 'ts/model', 'ts/project', 'ts/src', 'ts/test']

const SKIPPED = ['docs/design', 'ts/test/refreshword.test.ts']

const WORDS = new Set(['buy', 'buys', 'buying', 'bought', 'purchase', 'purchases', 'purchased', 'purchasing'])

const EVERYDAY: [string, string][] = [
  ['docs/explanation/regeneration-overwrite.md', 'merge bought nothing'],
  ['docs/how-to/upgrade-the-generator.md', 'where it was `buys`'],
  ['ts/project/.sdk/src/cmp/js/fragment/Config.data.fragment.js', 'registry imports bought'],
  ['ts/project/.sdk/src/cmp/js/fragment/Config.fragment.js', 'registry imports bought'],
]

// Upstream's text, which only a resync changes.
const VENDORED = new Set(Object.values<any>(JSON.parse(
  Fs.readFileSync(Path.join(ROOT, 'ts', 'test', 'vendored.json'), 'utf8')).library)
  .flatMap((entry) => Object.keys(entry.file)
    .map((file) => ('generator' === entry.root ? 'ts/' : 'ts/project/.sdk/') + file)))


// A name is read word by word, so one in camel case counts as well.
function says(text: string): boolean {
  return (text.match(/[A-Z]?[a-z]+|[A-Z]+(?![a-z])/g) ?? []).some((word) => WORDS.has(word.toLowerCase()))
}


function files(rel: string): string[] {
  if (isJunk(Path.basename(rel)) || SKIPPED.includes(rel) || VENDORED.has(rel)) return []
  const path = Path.join(ROOT, rel)
  return !Fs.statSync(path).isDirectory() ? [rel] :
    Fs.readdirSync(path).sort().flatMap((name) => files(rel + '/' + name))
}


describe('a request for an access token is called a refresh', () => {

  const found = TREES.flatMap(files).flatMap((file) =>
    Fs.readFileSync(Path.join(ROOT, file), 'utf8').split('\n')
      .map((text, n) => ({ file, at: file + ':' + (n + 1) + ': ' + text.trim().slice(0, 160), text }))
      .filter(({ text }) => says(text)))

  const everyday = (line: { file: string, text: string }, [file, text]: [string, string]) =>
    file === line.file && line.text.includes(text)


  test('no line says that a token is bought', () => {
    const wrong = found.filter((line) => !EVERYDAY.some((entry) => everyday(line, entry))).map(({ at }) => at)
    ok(0 === wrong.length, 'a request for an access token is a refresh: say so in the ' + wrong.length +
      ' line(s) below, or add one that is not about a token to EVERYDAY\n' + wrong.join('\n'))
  })


  test('each line of EVERYDAY is still there', () => {
    deepStrictEqual(EVERYDAY.filter((entry) => !found.some((line) => everyday(line, entry))), [])
  })


  test('the scan reads a sentence, a value and a name', () => {
    deepStrictEqual(['its refusal buys no token', 'cred-bought-m3Nj7', 'ConcurrentFirstRequestsShareOnePurchase',
      'func (f *F) Buy()', 'adexchangebuyer2', 'h1:r5quNTdLOYEz95Ru18zA0ydNbBuYoo9tgaYc'].map(says),
      [true, true, true, true, false, false])
  })
})
