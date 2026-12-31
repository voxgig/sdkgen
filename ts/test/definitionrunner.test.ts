import { test, describe } from 'node:test'
import { rejects, doesNotReject, strictEqual } from 'node:assert'

import { readFileSync } from 'node:fs'
import Path from 'node:path'

import { transform } from 'sucrase'


const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')

// The credential the runners configure the client with.
const KEY = 'definition-test-key'


// A runner as a generated SDK loads it, beside a test utility that gives the
// credential to the options an HTTP Basic primary binds.
const UTILITY = { credential: (value: any, second?: any) => ({ username: value, password: second }) }

function loadRunner(lang: 'ts' | 'js'): any {
  const file = Path.join(TM, lang, 'test', 'definition-runner.' + lang)
  const text = readFileSync(file, 'utf8')
  const js = 'ts' === lang ?
    transform(text, { transforms: ['typescript', 'imports'], filePath: file }).code : text
  const mod: any = { exports: {} }
  const load = (id: string) => './utility/index' === id ? UTILITY : require(id)
  new Function('exports', 'require', 'module', js)(mod.exports, load, mod)
  return mod.exports
}


// A client whose one operation sends the headers given, as the generated
// client sends what prepareHeaders built.
function fakeSdk(headers: Record<string, string>) {
  return class FakeSDK {
    fetch: any
    constructor(options: any) {
      this.fetch = options.system.fetch
    }
    thing() {
      const fetch = this.fetch
      return {
        list: async (_input: any) => {
          await fetch('http://definition.test/things', { method: 'GET', headers })
          return []
        },
      }
    }
  }
}


// A client whose one operation creates, sending the body `body` builds from
// the call's data, as the generated client sends what transformRequest built.
function bodySdk(body: (input: any) => any) {
  return class FakeSDK {
    fetch: any
    constructor(options: any) {
      this.fetch = options.system.fetch
    }
    thing() {
      const fetch = this.fetch
      return {
        create: async (input: any) => {
          await fetch('http://definition.test/things', {
            method: 'POST', headers: { 'x-locale': input.locale }, body: JSON.stringify(body(input)),
          })
          return { data: () => ({}) }
        },
      }
    }
  }
}


function point(headers: any[], cookies: any[], auth: any = null) {
  return {
    entity: 'thing', accessor: 'thing', op: 'list', method: 'GET', path: '/things',
    args: [], select: {}, headers, cookies, query: [], queryArgs: [], auth,
    status: 200, sample: null, idField: 'id',
  }
}


describe('definition runner', () => {

  const impls: Record<string, any> = {
    ts: loadRunner('ts').runDefinitionPoint,
    js: loadRunner('js').runDefinitionPoint,
  }

  for (const lang of ['ts', 'js'] as const) {
    test(lang + ': an error that has an id is not the record an answer holds', () => {
      const { recordOf } = loadRunner(lang)
      const report = { id: 'r1' }
      strictEqual(recordOf({ status: 'done', report }, 'id', 'report'), report)
      strictEqual(recordOf({ status: 'failed', error: { id: 'e1' } }, 'id', 'report'), null)
      strictEqual(recordOf({ status: 'done', report, error: { id: 'e1' } }, 'id', 'report'), report)
    })
  }

  for (const [lang, run] of Object.entries(impls)) {
    // A header parameter named Cookie shares its header with the cookie
    // parameters, so its value is checked as pieces of what was sent.
    test(lang + ': a Cookie header argument is checked as pieces beside the cookie arguments', async () => {
      const cookieHeader = [{ name: 'cookie', wire: 'Cookie', value: 'raw=one' }]
      const theme = [{ name: 'theme', wire: 'theme', value: 'dark' }]
      await doesNotReject(run(fakeSdk({ cookie: 'raw=one; theme=dark' }), point(cookieHeader, theme)))
      await rejects(run(fakeSdk({ cookie: 'theme=dark' }), point(cookieHeader, theme)))
    })

    // The SDK replaces a caller's cookie whose name a cookie argument or the
    // cookie credential owns, so the replaced piece is not required.
    test(lang + ': a Cookie header piece a cookie argument replaces is not required', async () => {
      const cookieHeader = [{ name: 'cookie', wire: 'Cookie', value: 'theme=old; raw=one' }]
      const theme = [{ name: 'theme', wire: 'theme', value: 'dark' }]
      await doesNotReject(run(fakeSdk({ cookie: 'raw=one; theme=dark' }), point(cookieHeader, theme)))
      await rejects(run(fakeSdk({ cookie: 'theme=old; theme=dark' }), point(cookieHeader, theme)))
    })

    test(lang + ': a Cookie header piece the cookie credential replaces is not required', async () => {
      const cookieHeader = [{ name: 'cookie', wire: 'Cookie', value: 'session=OLD; raw=one' }]
      const session = [[{ in: 'cookie', name: 'session' }]]
      await doesNotReject(run(fakeSdk({ cookie: 'raw=one; session=' + KEY }), point(cookieHeader, [], session)))
      await rejects(run(fakeSdk({ cookie: 'session=' + KEY }), point(cookieHeader, [], session)))
    })

    test(lang + ': any other header argument is checked exactly', async () => {
      const trace = [{ name: 'x_trace', wire: 'X-Trace', value: 't1' }]
      await doesNotReject(run(fakeSdk({ 'x-trace': 't1' }), point(trace, [])))
      await rejects(run(fakeSdk({ 'x-trace': 't1; t2' }), point(trace, [])))
    })

    // A header the request body declares too goes out in both, with one value.
    test(lang + ': an argument the request body declares is checked in the body too', async () => {
      const create = { ...point([{ name: 'locale', wire: 'X-Locale', value: 'en' }], []),
        op: 'create', method: 'POST', bodyArgs: ['locale'] }
      await doesNotReject(run(bodySdk((input) => input), create))
      await rejects(run(bodySdk(({ locale: _locale, ...rest }) => rest), create),
        /argument not sent in the body as well: locale/)
      await rejects(run(bodySdk((input) => ({ ...input, locale: 'fr' })), create),
        /argument not sent in the body as well: locale/)
      await doesNotReject(run(bodySdk(({ locale: _locale, ...rest }) => rest),
        { ...create, bodyArgs: undefined }))
    })
  }
})
