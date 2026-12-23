import { test, describe } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import Path from 'node:path'

import { memfs } from 'memfs'

import { SdkGen } from '../dist/sdkgen.js'
import { STAGE, SCAFFOLD, makeModel, makeRoot, layeredFs, makeLog } from './generateharness'


async function generate(targets: string[], features: string[], extra = ''): Promise<Record<string, string>> {
  const { fs, vol } = memfs({})
  const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog([]) })
  const cwd = process.cwd()
  process.chdir(SCAFFOLD)
  try {
    const res = await sdkgen.generate({
      model: makeModel(targets, undefined, extra, features), root: makeRoot(),
    })
    strictEqual(res.ok, true, 'generation did not report ok')
  }
  finally {
    process.chdir(cwd)
  }
  const out: Record<string, string> = {}
  for (const [p, c] of Object.entries(vol.toJSON() as Record<string, string>)) {
    if (null != c) out[Path.relative(STAGE, p).split(Path.sep).join('/')] = c
  }
  return out
}

// One line, with no blockquote markers.
const flat = (s: string): string => s.replace(/^> ?/gm, '').replace(/\s+/g, ' ')

function section(doc: string, heading: string): string {
  const start = doc.indexOf(heading)
  ok(0 <= start, 'no section ' + heading)
  const next = doc.indexOf('\n#', start + heading.length)
  return doc.slice(start, next < 0 ? undefined : next)
}

const station = (on: boolean) => `
main: kit: feature: station: {
  name: key()
  title: "Station control surface binding"
  active: true
  transport: 'wrap'
  config: options: { active: ${on}, url: '', instance: '', register: true }
  hook: PostConstruct: active: true
  deps: ts: { '@voxgig/station': { active: true, version: '>=0.0.1', kind: peer } }
}
main: kit: target: ts: phase: feature: active: false
`


describe('feature defaults', () => {
  test('a feature the model switches on is named on by default, and only the others as off', async () => {
    const out = await generate(['ts', 'go'], ['test', 'log', 'retry'],
      'main: kit: feature: log: config: options: active: true\n')

    for (const t of ['ts', 'go']) {
      const readme = flat(section(out[t + '/README.md'], '## Features'))
      ok(readme.includes('This SDK ships 3 optional features.'), t + ': count')
      ok(readme.includes('`log` is **on by default** and runs until you switch it off.'), t + ': log on')
      ok(readme.includes('The others are **inactive until you switch them on**.'), t + ': the others off')
      ok(!readme.includes('Each is **inactive'), t + ': no blanket claim')

      const ref = out[t + '/REFERENCE.md']
      ok(flat(ref).includes('`log` is active by default; every other feature is inactive until switched on.'),
        t + ': reference lead')
      const log = flat(section(ref, '#### `log`'))
      ok(log.includes('Active by default: set `feature.log.active` to false to switch it off.'), t + ': log on')
      ok(!log.includes('Inactive by default'), t + ': log is not inactive by default')
      ok(flat(section(ref, '#### `retry`')).includes('Inactive by default'), t + ': retry off')

      // Only a feature that is off is one to switch on.
      ok(readme.includes('Activate a feature by name in the `feature` client option:'), t + ': some are off')
      const own = (name: string) => flat(section(out[t + '/README.md'], '### ' + name + '\n'))
      ok(own('log').includes('`log` is on by default. Set `feature.log.active` to `false` to switch it off, ' +
        'or override any of the options above.'), t + ': README, log on')
      ok(own('retry').includes('Set `feature.retry.active` to enable it, then override any of the options above.'),
        t + ': README, retry off')
      ok(!own('log').includes('to enable it') && !own('retry').includes('is on by default'), t + ': README, one each')
      const usage = (name: string) => flat(section(ref, '#### `' + name + '`'))
      ok(usage('log').includes('**Usage** `log` is on by default. Set `feature.log.active` to false in the client ' +
        'options to switch it off, or override any option above in the same entry. Every option keeps its default ' +
        'unless you name it.'), t + ': REFERENCE, log on')
      ok(usage('retry').includes('**Usage** Set `feature.retry.active` to true in the client options, and override ' +
        'any option above in the same entry. Every option keeps its default unless you name it.'),
      t + ': REFERENCE, retry off')
      ok(!usage('log').includes('to true in the client options'), t + ': REFERENCE, log is not one to switch on')
    }

    const root = flat(out['README.md'])
    ok(root.includes('— configured per client. `log` runs by default; the rest are opt-in, ' +
      'inactive until switched on.'), 'root line')
    ok(!root.includes('— opt-in,'), 'no blanket opt-in')
  })

  test('the bundled features are all off by default', async () => {
    const out = await generate(['ts'], ['test', 'log', 'retry'])
    const readme = flat(section(out['ts/README.md'], '## Features'))
    ok(!readme.includes('on by default'), 'no feature named on')
    ok(flat(section(out['ts/REFERENCE.md'], '#### `log`')).includes('Inactive by default'), 'log off')
  })

  test('a list a project sets replaces the bundled default whole', async () => {
    const features = ['test', 'cache', 'debug', 'idempotency', 'paging', 'retry', 'streaming']
    const held = async (extra: string) => {
      const config = (await generate(['js'], features, extra))['js/src/Config.js']
      const list = (feature: string, option: string) => {
        const block = config.slice(config.search(new RegExp('^ +' + feature + ': +\\{$', 'm')))
        const at = block.indexOf('"' + option + '": [')
        ok(0 <= at, feature + '.' + option + ': no list in the config')
        return JSON.parse(block.slice(block.indexOf('[', at), block.indexOf(']', at) + 1))
      }
      return {
        cache: list('cache', 'methods'), redact: list('debug', 'redact'),
        methods: list('idempotency', 'methods'), ops: list('idempotency', 'ops'),
        paging: list('paging', 'ops'), statuses: list('retry', 'statuses'),
        streaming: list('streaming', 'ops'),
      }
    }
    deepStrictEqual(await held(''), {
      cache: ['GET'],
      redact: ['authorization', 'cookie', 'set-cookie', 'api-key', 'apikey', 'x-api-key', 'idempotency-key'],
      methods: ['POST', 'PUT', 'PATCH', 'DELETE'], ops: ['create', 'update', 'remove'],
      paging: ['list'], statuses: [408, 425, 429, 500, 502, 503, 504], streaming: ['list'],
    })
    const set = (feature: string, options: string) =>
      `main: kit: feature: ${feature}: config: options: { ${options} }\n`
    deepStrictEqual(await held(
      set('cache', "methods: ['HEAD']") + set('debug', "redact: ['cookie']") +
      set('idempotency', "methods: ['POST'], ops: []") + set('paging', "ops: ['load']") +
      set('retry', 'statuses: [503]') + set('streaming', 'ops: []')
    ), {
      cache: ['HEAD'], redact: ['cookie'], methods: ['POST'], ops: [],
      paging: ['load'], statuses: [503], streaming: [],
    })
  })

  test('with every feature off, the lead-in names none on, and no retries or cache', async () => {
    const out = await generate(['ts'], ['test'])
    const readme = flat(section(out['ts/README.md'], '## Features'))
    ok(readme.includes('This SDK ships 1 optional feature. It is **inactive until you switch it on**'),
      'a lone feature')
    ok(!/retries|cache|logging/.test(readme), 'names no feature the model lacks')
    ok(flat(out['ts/REFERENCE.md']).includes('Each feature is inactive until switched on'), 'reference lead')
    ok(flat(out['README.md']).includes('`test` — opt-in, inactive until switched on'), 'root line')
  })

  test('with every feature on, the lead-in switches none on', async () => {
    const out = await generate(['ts'], ['test'], 'main: kit: feature: test: config: options: active: true\n')
    const readme = flat(section(out['ts/README.md'], '## Features'))
    ok(readme.includes('`test` is **on by default** and runs until you switch it off. ' +
      'Configure a feature by name in the `feature` client option:'), 'readme lead')
    ok(!/[Aa]ctivate a feature|to enable it/.test(flat(out['ts/README.md'])), 'nothing to switch on')
  })

  test('the ordering of cost and cache is written with their names as code', async () => {
    const out = await generate(['ts'], ['test', 'cost', 'cache'])
    const ordering = flat(section(out['ts/REFERENCE.md'], '#### Ordering'))
    ok(ordering.includes('`cost` activated before `cache` sits inside it, so a response served from the cache ' +
      'never reaches `cost` and is correctly charged nothing'), 'ordering')
    ok(!out['ts/REFERENCE.md'].includes('\\`'), 'no escaped backtick')
  })

  test('station says what its default is', async () => {
    for (const on of [false, true]) {
      const out = await generate(['ts'], ['test', 'log'], station(on))
      const readme = flat(out['ts/README.md'])
      const agents = flat(out['AGENTS.md'])
      ok(readme.includes(on ? 'The feature is present and **on by default**.' :
        'The feature is present but **off by default** — nothing changes until you bind.'), 'readme ' + on)
      ok(agents.includes('`station` feature, ' + (on ? 'on' : 'off') + ' by default'), 'agent guide ' + on)
    }
  })
})
