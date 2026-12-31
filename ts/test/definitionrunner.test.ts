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


// A client whose one operation reads a record, asking this URL for it.
function loadSdk(url: string, record: any) {
  return class FakeSDK {
    fetch: any
    constructor(options: any) {
      this.fetch = options.system.fetch
    }
    thing() {
      const fetch = this.fetch
      return {
        load: async (_input: any) => {
          await fetch('http://definition.test' + url, { method: 'GET', headers: {} })
          return { data: () => record }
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

    // A path may write a query of its own, filled as its other placeholders are.
    test(lang + ': the query a path writes itself is compared beside its route', async () => {
      const load = { ...point([], []), op: 'load', path: '/things/{thing_id}/pic?key={API_KEY}&size=full',
        args: [{ name: 'id', wire: 'thing_id', value: 't1' }, { name: 'api_key', wire: 'API_KEY', value: 'k 1' }] }
      const sent = (url: string) => run(loadSdk(url, {}), load)
      await doesNotReject(sent('/things/t1/pic?key=k%201&size=full'))
      await doesNotReject(sent('/things/t1/pic?size=full&key=k+1'))
      await rejects(sent('/things/t1/pic?key=other&size=full'), /the query of the path: key/)
      await rejects(sent('/things/t1/pic?key=k%201'), /the query of the path: size/)
      await rejects(sent('/things/t2/pic?key=k%201&size=full'), /route/)
      await rejects(sent('/things/t1/pic?key=k%201&size=full&v=1'), /query parameter not in the definition: v/)

      const named = { ...load, path: '/things?{by}=1', args: [{ name: 'by', wire: 'by', value: 'size' }] }
      await doesNotReject(run(loadSdk('/things?size=1', {}), named))
      await rejects(run(loadSdk('/things?by=1', {}), named), /the query of the path: size/)
    })

    test(lang + ': an id that is a list is compared by its items', async () => {
      const load = { ...point([], []), op: 'load', path: '/things', sample: { id: ['a', 'b'], name: 'n1' } }
      await doesNotReject(run(loadSdk('/things', { id: ['a', 'b'] }), load))
      await rejects(run(loadSdk('/things', { id: ['a', 'c'] }), load), /the entity does not hold the record/)
      await rejects(run(loadSdk('/things', {}), load), /the entity does not hold the record/)
    })

    test(lang + ': what an action loads beside the record it names is not that record', async () => {
      const load = { ...point([], []), op: 'load', path: '/things' }
      const chart = { thing: { id: 't1' }, points: [[1, 2]] }
      const alone = { thing: { id: 't1' }, status: 'ok' }
      const wrong = /the entity does not hold the record/
      await doesNotReject(run(loadSdk('/things', chart), { ...load, action: 'chart', sample: chart }))
      await rejects(run(loadSdk('/things', chart), { ...load, sample: chart }), wrong)
      await rejects(run(loadSdk('/things', alone), { ...load, action: 'chart', sample: alone }), wrong)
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
