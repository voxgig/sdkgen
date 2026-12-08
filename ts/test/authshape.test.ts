import { test, describe, before, after } from 'node:test'
import { deepStrictEqual, ok, strictEqual, throws } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { ApiDef } from '@voxgig/apidef'

import { fact } from '../dist/sdkgen'

import { generateLoadable, makeModel } from './generateharness'


// Real definitions, one per way an API treats its credential, taken through
// apidef, the facts and generation as a project's build takes them.
const KIT = 'kit'
const PKG = Path.resolve(__dirname, '..')
const FIXTURE = Path.join(PKG, 'test', 'fixture', 'authshape')

// The one line a project writes to refuse a client without its credential.
const REQUIRED = 'main: kit: config: auth: required: true\n'

type Shape = {
  file: string
  slug: string
  // One call the API answers, sent through the client's direct().
  call: { path: string, method: string, params?: Record<string, string> }
  // Where the definition says its credential goes, which the call must not carry.
  absent: { query?: string, header?: string }
  // What construction is refused without, where the project requires the credential.
  needs: string[]
}

const SHAPES: Shape[] = [
  {
    file: 'no-scheme.random-fox.json', slug: 'random-fox',
    call: { path: '/floof', method: 'GET' },
    absent: { header: 'authorization' }, needs: [],
  },
  {
    file: 'optional-key.agifyio.json', slug: 'agifyio',
    call: { path: '/', method: 'GET' },
    absent: { query: 'apikey' }, needs: ['apikey'],
  },
  {
    file: 'mixed.ip-intelligence.json', slug: 'ip-intelligence',
    call: { path: '/api/{ip}', method: 'GET', params: { ip: '8.8.8.8' } },
    absent: { header: 'x-api-key' }, needs: ['apikey'],
  },
  {
    file: 'all-required.hq-live-sports.json', slug: 'hq-live-sports',
    call: { path: '/api/v1/{sport}/{feature}', method: 'GET', params: { sport: 'nba', feature: 'odds' } },
    absent: { header: 'authorization' }, needs: ['apikey'],
  },
]

const QUIET: any = { info() {}, debug() {}, warn() {}, error() {}, trace() {}, fatal() {} }
QUIET.child = () => QUIET


// apidef over the definition as a fresh project runs it: the guide entry file
// create-sdkgen scaffolds, and the API model built in memory, not written. It
// runs in the project folder, where a failed build leaves its warnings file.
async function apiSource(dir: string, shape: Shape): Promise<string> {
  const base = Path.join(dir, 'model')
  Fs.mkdirSync(Path.join(base, 'guide'), { recursive: true })
  Fs.mkdirSync(Path.join(dir, 'def'), { recursive: true })
  Fs.copyFileSync(Path.join(FIXTURE, shape.file), Path.join(dir, 'def', shape.file))
  Fs.writeFileSync(Path.join(base, 'guide', 'guide.aontu'),
    '@"@voxgig/apidef/model/guide.aontu"\n@"./base-guide.aontu"\n')
  Fs.symlinkSync(Path.join(PKG, 'node_modules'), Path.join(dir, 'node_modules'), 'dir')

  const cwd = process.cwd()
  let res: any
  try {
    process.chdir(dir)
    res = await ApiDef({ folder: base, def: shape.file, pino: QUIET } as any).generate({
      model: { name: shape.slug, def: shape.file, main: { [KIT]: {} } },
      build: { spec: { base } },
      ctrl: { step: { generate: false } },
    })
  }
  finally {
    process.chdir(cwd)
  }
  ok(res.ok && null != res.apimodel, shape.file + ': apidef did not build the model: ' + res.err?.message)
  return `name: '${shape.slug}'\n` +
    `main: ${KIT}: ${JSON.stringify(res.apimodel.main[KIT])}\n` +
    `main: ${KIT}: config: headers: { 'content-type': 'application/json' }\n`
}


function sdkClass(dir: string): any {
  const mod = require(dir)
  const name = Object.keys(mod).find((key: string) => /SDK$/.test(key) && 'function' === typeof mod[key])
  ok(null != name, 'no SDK class exported from ' + dir + ': ' + Object.keys(mod).join(', '))
  return mod[name!]
}


describe('a real definition, generated: a client without its credential', () => {
  let tmp = ''
  const model: Record<string, any> = {}
  const roots: Record<string, Record<string, string>> = {}

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-authshape-'))
    for (const shape of SHAPES) {
      const api = await apiSource(Path.join(tmp, shape.slug, 'project'), shape)
      for (const mode of ['default', 'required']) {
        const key = shape.slug + ':' + mode
        model[key] = makeModel(['ts', 'js'], undefined, 'required' === mode ? REQUIRED : '',
          ['test'], undefined, api)
        roots[key] = await generateLoadable(model[key], Path.join(tmp, shape.slug, mode))
      }
    }
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const shape of SHAPES) {
    test(shape.slug + ': the facts list no credential, and as many as the scheme needs where required', () => {
      const auth = fact(model[shape.slug + ':default'].main[KIT], 'auth')
      deepStrictEqual(auth.credential, [])
      strictEqual(auth.required, false)
      deepStrictEqual(auth.needs, shape.needs)
      for (const s of fact(model[shape.slug + ':default'].main[KIT], 'schemes')) {
        deepStrictEqual(s.credential, [], s.scheme)
      }
      deepStrictEqual(fact(model[shape.slug + ':required'].main[KIT], 'auth').credential, shape.needs)
    })

    for (const target of ['ts', 'js']) {
      test(shape.slug + ', ' + target + ': outside test mode it constructs with no options, ' +
        'and its call carries no credential', async () => {
        const SDK = sdkClass(roots[shape.slug + ':default'][target])
        new SDK()

        const seen: { url: string, headers: Record<string, string> }[] = []
        const fetch = async (url: any, init: any) => {
          const headers: Record<string, string> = {}
          for (const [name, value] of Object.entries(init?.headers ?? {})) {
            headers[name.toLowerCase()] = String(value)
          }
          seen.push({ url: String(url), headers })
          return new Response('{}', { status: 200, headers: { 'content-type': 'application/json' } })
        }
        const res = await new SDK({ system: { fetch } }).direct(shape.call)
        ok(res.ok, shape.slug + ': the call failed: ' + res.err?.message)

        strictEqual(seen.length, 1, 'one request')
        const url = new URL(seen[0].url)
        const sent = JSON.stringify(seen[0])
        if (null != shape.absent.query) {
          strictEqual(url.searchParams.has(shape.absent.query), false, 'the credential parameter was sent: ' + sent)
        }
        for (const name of ['authorization', shape.absent.header ?? 'authorization', 'cookie']) {
          strictEqual(seen[0].headers[name], undefined, name + ' was sent: ' + sent)
        }
        ok(!Object.values(seen[0].headers).some((v) => /^(Basic|Bearer)\b/.test(v)),
          'a credential header was sent: ' + sent)
      })

      test(shape.slug + ', ' + target + ': where the project requires the credential, ' +
        (0 === shape.needs.length ? 'there is none to require' : 'construction is refused'), () => {
        const SDK = sdkClass(roots[shape.slug + ':required'][target])
        if (0 === shape.needs.length) {
          new SDK()
          return
        }
        throws(() => new SDK(), (err: any) => {
          strictEqual(err.code, 'auth_required', err.message)
          for (const name of shape.needs) {
            ok(err.message.includes('the ' + name + ' option'), err.message)
          }
          ok(err.message.includes('auth: null'), err.message)
          return true
        })
      })
    }
  }
})
