import { test, describe } from 'node:test'
import assert from 'node:assert/strict'

import Fs from 'node:fs'
import Path from 'node:path'


// `retry` gives up on an error with which the SDK itself refuses a request, and
// each target knows one by a list of codes. A code that a transport or a signer
// gains and the list does not is repeated in that target alone.

const SDK = Path.resolve(__dirname, '..', 'project', '.sdk')
const TM = Path.join(SDK, 'tm')
const PAGE = Path.resolve(__dirname, '..', '..', 'docs', 'reference', 'features.md')

const CONSUMER_TARGETS = ['go-cli', 'go-mcp', 'py-data']

const TESTS = ['test', 'tests', 't', 'sdktest', 'Tests']

const EVERYWHERE = [
  'binary_redirect_refused', 'binary_source_refused', 'binary_source_spent',
  'fetch_getonly_block', 'fetch_mode_block', 'fetch_test_block',
  'hmac_body', 'hmac_credential', 'hmac_secret', 'request_aborted',
]

// What another attempt may not meet, and the one the constructor answers.
const NOT_LISTED = ['fetch_body', 'fetch_system', 'fetch_transport', 'hmac_inactive']

const LIST = /The SDK's own refusals: another attempt would be refused the same way\.([\s\S]*?request_aborted[^)\]}]*)/


function sdkTargets(): string[] {
  return Fs.readdirSync(Path.join(SDK, 'model', 'target'))
    .filter((f) => f.endsWith('.aontu') && 'target-index.aontu' !== f)
    .map((f) => f.replace(/\.aontu$/, ''))
    .filter((t) => !CONSUMER_TARGETS.includes(t))
}


function sources(target: string): string[] {
  const root = Path.join(TM, target)
  return (Fs.readdirSync(root, { recursive: true, withFileTypes: true }) as Fs.Dirent[])
    .filter((entry) => entry.isFile())
    .map((entry) => Path.join(entry.parentPath, entry.name))
    .filter((file) => !Path.relative(root, file).split(Path.sep).some((part) => TESTS.includes(part)))
    .map((file) => Fs.readFileSync(file, 'utf8'))
}


function refusals(target: string): { listed: string[], raised: string[] } {
  const texts = sources(target)
  const lists = texts.map((text) => text.match(LIST)).filter((m) => null != m)
  assert.equal(lists.length, 1, target + ' holds ' + lists.length + ' lists of refusals')

  const listed = [...lists[0][1].matchAll(/\b(?:binary|fetch|hmac|request)_[a-z_]+/g)].map((m) => m[0])
  const raised = new Set<string>()
  for (const text of texts) {
    for (const m of text.replace(LIST, '').matchAll(/["':]((?:binary|fetch|hmac|request)_[a-z_]+)\b/g)) {
      raised.add(m[1])
    }
  }
  return { listed, raised: [...raised] }
}


describe('retry repeats no refusal of the SDK\'s own', () => {

  for (const target of sdkTargets()) {
    test(target, () => {
      const { listed, raised } = refusals(target)

      assert.deepEqual(listed, [...new Set(listed)].sort(), 'the list is not in order')
      assert.deepEqual(EVERYWHERE.filter((code) => !listed.includes(code)), [], 'left out of the list')
      assert.deepEqual(listed.filter((code) => !raised.includes(code)), [], 'listed, and raised nowhere')

      const transport = raised.filter((code) => /^(fetch|hmac)_/.test(code)).sort()
      assert.ok(6 < transport.length, 'read only ' + transport)
      assert.deepEqual(
        transport.filter((code) => !listed.includes(code) && !NOT_LISTED.includes(code)), [],
        'raised by a transport or a signer, and in no list')
    })
  }


  test('the reference names each code', () => {
    const page = Fs.readFileSync(PAGE, 'utf8').replace(/\r\n/g, '\n')
    const section = page.split('\n## `retry`\n')[1].split('\n## ')[0]
    const rows = section.split('\n').filter((line) => /^\| `(binary|fetch|hmac|request)_/.test(line))
    const named = rows.flatMap((row) => [...row.split('|')[1].matchAll(/`(\w+)`/g)].map((m) => m[1]))
    const listed = sdkTargets().flatMap((target) => refusals(target).listed)
    assert.deepEqual(named.sort(), [...new Set(listed)].sort())
  })
})
