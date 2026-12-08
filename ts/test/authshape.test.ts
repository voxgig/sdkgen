import { test, describe, before, after } from 'node:test'
import { deepStrictEqual, ok, strictEqual, throws } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { fact } from '../dist/sdkgen'

import { AUTH_REQUIRED, AUTH_SHAPES, apiSource, generateLoadable, makeModel } from './generateharness'


// Real definitions, one per way an API treats its credential, taken through
// apidef, the facts and generation as a project's build takes them.
const KIT = 'kit'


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
    for (const shape of AUTH_SHAPES) {
      const api = await apiSource(Path.join(tmp, shape.slug, 'project'), shape)
      for (const mode of ['default', 'required']) {
        const key = shape.slug + ':' + mode
        model[key] = makeModel(['ts', 'js'], undefined, 'required' === mode ? AUTH_REQUIRED : '',
          ['test'], undefined, api)
        roots[key] = await generateLoadable(model[key], Path.join(tmp, shape.slug, mode))
      }
    }
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const shape of AUTH_SHAPES) {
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
