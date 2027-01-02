import { test, describe, before, after } from 'node:test'
import assert from 'node:assert/strict'

import Fs from 'node:fs'
import Http from 'node:http'
import Path from 'node:path'

import { transform } from 'sucrase'

import { CLEAN_DEFAULTS, jsSchema, loadFeature, sandboxLoad, schema } from './featureharness'


// Every SDK target's own transport follows 301, 302, 303, 307 and 308 for a
// GET or HEAD, resolving a relative Location, up to its hop limit, unless the
// fetch definition says "manual". Each target's test runs it against a local
// server on its own toolchain; this says no target was left out, and runs the
// ts and js transports here.

const SDK = Path.resolve(__dirname, '..', 'project', '.sdk')
const TM = Path.join(SDK, 'tm')

jsSchema()

const CONSUMER_TARGETS = ['go-cli', 'go-mcp', 'py-data']

// `follows` names what follows a redirect: the HTTP client, or the SDK's own
// loop, for a client that follows none, or not as every target does. The
// platform fetch follows with every header but three, so ts and js loop too.
type Transport = {
  fetcher: string, test: string, follows: 'client' | 'sdk', marks: RegExp[], platform?: boolean,
}

const TRANSPORTS: Record<string, Transport | { none: string, fetcher: string }> = {
  ts: { fetcher: 'ts/src/utility/FetcherUtility.ts', test: 'ts/test/utility/PrimaryUtility.test.ts',
    follows: 'sdk', marks: [/followRedirects\(ctx, fetch, fullurl, def\)/, /cleanSecret/] },
  js: { fetcher: 'js/src/utility/FetcherUtility.js', test: 'js/test/utility/PrimaryUtility.test.js',
    follows: 'sdk', marks: [/followRedirects\(ctx, fetch, fullurl, def\)/, /cleanSecret/] },
  go: { fetcher: 'go/utility/fetcher.go', test: 'go/test/primary_utility_test.go',
    follows: 'client', marks: [/CheckRedirect = followRedirect\(ctx, fetchdef\)/, /maxRedirects = 5/,
      /ErrUseLastResponse/, /req\.Header\.Del\("Referer"\)/] },
  py: { fetcher: 'py/pkg/utility/fetcher.py', test: 'py/test/test_primary_utility.py',
    follows: 'sdk', marks: [/_REDIRECT_MAX = 5/, /_redirected\(method, resp\.status/,
      /_is_credential\(ctx, k, v\)/] },
  php: { fetcher: 'php/utility/Fetcher.php', test: 'php/test/PipelineTest.php',
    follows: 'sdk', marks: [/CURLOPT_FOLLOWLOCATION, false/, /'follow_location' => 0/] },
  rb: { fetcher: 'rb/utility/fetcher.rb', test: 'rb/test/primary_utility_test.rb',
    follows: 'sdk', marks: [/follow_redirects\(ctx, fetch, fullurl, fetchdef\)/, /REDIRECT_MAX = 5/] },
  lua: { fetcher: 'lua/utility/fetcher.lua', test: 'lua/test/primary_utility_test.lua',
    follows: 'sdk', marks: [/redirect = false/, /url"\)\.absolute/] },
  perl: { fetcher: 'perl/utility/fetcher.pm', test: 'perl/t/primary_utility.t',
    follows: 'sdk', marks: [/max_redirect => 0/] },
  java: { fetcher: 'java/utility/Fetcher.java', test: 'java/test/PrimaryUtilityTest.java',
    follows: 'sdk', marks: [/Redirect\.NEVER/, /followRedirects\(ctx, fullurl, fetchdef, clock\)/] },
  kotlin: { fetcher: 'kotlin/utility/Fetcher.kt', test: 'kotlin/test/PrimaryUtilityTest.kt',
    follows: 'sdk', marks: [/Redirect\.NEVER/, /followRedirects\(ctx, fullurl, fetchdef, clock\)/] },
  scala: { fetcher: 'scala/utility/Fetcher.scala', test: 'scala/sdktest/SdkTestMain.scala',
    follows: 'sdk', marks: [/Redirect\.NEVER/, /followRedirects\(own, fullurl, d, clock = clock\)/] },
  csharp: { fetcher: 'csharp/utility/Fetcher.cs', test: 'csharp/test/PrimaryUtilityTest.cs',
    follows: 'sdk', marks: [/AllowAutoRedirect = false/, /DefaultHttpFetch\(url, def, ctx\)/,
      /FollowRedirects\(ctx, fetch, fullurl, def\)/, /RedirectMax <= hops/] },
  rust: { fetcher: 'rust/utility/fetcher.rs', test: 'rust/tests/primary_utility_test.rs',
    follows: 'sdk', marks: [/redirects\(0\)/, /REDIRECT_MAX: usize = 5/] },
  c: { fetcher: 'c/utility/fetcher.c', test: 'c/tests/transport_test.c',
    follows: 'sdk', marks: [/return http_fetch_hop\(ctx, \(const char\*\)user, url, fetchdef, err\)/] },
  swift: { fetcher: 'swift/Sources/ProjectNameSDK/utility/Fetcher.swift',
    test: 'swift/Tests/ProjectNameSDKTests/PrimaryUtilityTest.swift',
    follows: 'sdk', marks: [/completionHandler\(nil\)/] },
  clojure: { fetcher: 'clojure/src/sdk/core.clj', test: 'clojure/test/sdk/test/pipeline.clj',
    follows: 'sdk', marks: [/Redirect\/NEVER/, /\(follow-redirects ctx fullurl fetchdef\s+\(fn \[u d\]\s+\(checked d #\(default-http-fetch\s/] },
  elixir: { fetcher: 'elixir/lib/projectname/fetcher.ex', test: 'elixir/test/pipeline_test.exs',
    follows: 'sdk', marks: [/\[autoredirect: false\]/, /follow_redirects\(ctx, fullurl, fetchdef, 0, send, governed, follows, false\)/] },
  cpp: { none: 'fetch_no_transport', fetcher: 'cpp/utility/fetcher.cpp' },
  zig: { none: 'live transport unavailable', fetcher: 'zig/core/utility.zig' },
  ocaml: { none: 'fetch_no_transport', fetcher: 'ocaml/sdk_fetcher.ml' },
}


function sdkTargets(): string[] {
  return Fs.readdirSync(Path.join(SDK, 'model', 'target'))
    .filter((f) => f.endsWith('.aontu') && 'target-index.aontu' !== f)
    .map((f) => f.replace(/\.aontu$/, ''))
    .filter((t) => !CONSUMER_TARGETS.includes(t))
    .sort()
}


function read(rel: string): string {
  return Fs.readFileSync(Path.join(TM, rel), 'utf8')
}


// A ts template, with its type-only import stubbed and its siblings loaded alike.
function loadTemplate(rel: string): any {
  const file = Path.join(TM, rel)
  const js = transform(read(rel), { transforms: ['typescript', 'imports'], filePath: file }).code
  const mod: any = { exports: {} }
  new Function('exports', 'require', 'module', js)(mod.exports,
    (p: string) => '../types' === p ? {} : /(^|\/)Schema$/.test(p) ? schema() :
      p.startsWith('./') ? loadTemplate(Path.posix.join(Path.posix.dirname(rel), p + '.ts')) :
        require(p), mod)
  return mod.exports
}


const MOVED: Record<string, [number, string]> = {
  '/redirect/r1': [301, '/redirect/r1/'],
  '/redirect/r1/': [308, 'done'],
  '/loop': [302, '/loop'],
}


function liveCtx() {
  return {
    client: { _mode: 'live', options: () => ({ system: { fetch: globalThis.fetch } }) },
    options: { system: { fetch: globalThis.fetch } },
    utility: { struct: { getpath: (o: any, p: string) => p.split('.').reduce((a, k) => a?.[k], o) } },
    error: (code: string, msg: string) => Object.assign(new Error(msg), { code }),
  }
}


describe('redirects', () => {

  test('every SDK target is listed', () => {
    assert.deepEqual(Object.keys(TRANSPORTS).sort(), sdkTargets())
  })


  for (const [target, spec] of Object.entries(TRANSPORTS)) {
    if ('none' in spec) {
      test(target + ': ships no transport to follow a redirect', () => {
        assert.ok(read(spec.fetcher).includes(spec.none), target + ': ' + spec.fetcher)
      })
      continue
    }

    test(target + ': the default transport follows a redirect, and a test sends one', () => {
      const src = read(spec.fetcher)
      assert.ok(spec.platform || src.includes('manual'), target + ': ' + spec.fetcher + ' never reads "manual"')
      for (const mark of spec.marks) {
        assert.ok(mark.test(src), target + ': ' + spec.fetcher + ' lacks ' + mark)
      }
      if ('sdk' === spec.follows) {
        for (const code of ['301', '302', '303', '307', '308']) {
          assert.ok(src.includes(code), target + ': ' + spec.fetcher + ' never follows ' + code)
        }
        assert.ok(/redirect[_-]?max/i.test(src), target + ': no hop limit')
        assert.ok(/getonly[_-]?refusal/i.test(src.slice(src.search(/redirect[_-]?(status|max)/i))),
          target + ': a hop does not pass the GET-only guard')
      }
      assert.ok(/authorization/i.test(src) && /cookie/i.test(src),
        target + ': another origin is sent the credentials')
      assert.ok(/clean[_-]?secret/i.test(src),
        target + ': another origin is sent a credential under another name')

      const tsrc = read(spec.test)
      for (const mark of ['/redirect/r1', 'done', '308', 'manual']) {
        assert.ok(tsrc.includes(mark), target + ': ' + spec.test + ' lacks ' + mark)
      }
      // The ts and js transports are driven across origins below.
      if (!['ts', 'js'].includes(target)) {
        for (const mark of ['x-api-key', 'x-acme-auth', 'x-tenant']) {
          assert.ok(tsrc.includes(mark), target + ': ' + spec.test + ' sends no ' + mark +
            ' to another origin')
        }
      }
    })
  }


  describe('the ts and js transports, live', () => {
    let server: Http.Server
    let base = ''
    const seen: string[] = []

    before(async () => {
      server = Http.createServer((req, res) => {
        seen.push(String(req.url))
        const hop = MOVED[String(req.url)]
        const done = '/redirect/r1/done' === req.url
        res.writeHead(hop ? hop[0] : done ? 200 : 404,
          { ...(hop ? { location: hop[1] } : {}), 'content-type': 'application/json', connection: 'close' })
        res.end(done ? '{"id":"r1"}' : '')
      })
      await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', () => resolve()))
      base = 'http://127.0.0.1:' + (server.address() as any).port
    })

    after(() => {
      server.close()
    })

    const FETCHERS: Record<string, () => any> = {
      ts: () => loadTemplate('ts/src/utility/FetcherUtility.ts').fetcher,
      js: () => require(Path.join(TM, 'js', 'src', 'utility', 'FetcherUtility.js')).fetcher,
    }

    for (const [target, load] of Object.entries(FETCHERS)) {
      test(target + ': a relative Location is followed, hop by hop', async () => {
        seen.length = 0
        const res = await load()(liveCtx(), base + '/redirect/r1', { method: 'GET', headers: {} })
        assert.equal(res.status, 200)
        assert.deepEqual(await res.json(), { id: 'r1' })
        assert.deepEqual(seen, ['/redirect/r1', '/redirect/r1/', '/redirect/r1/done'])
      })

      test(target + ': a "manual" fetch definition is answered by the 3xx', async () => {
        seen.length = 0
        const res = await load()(liveCtx(), base + '/redirect/r1',
          { method: 'GET', headers: {}, redirect: 'manual' })
        assert.equal(res.status, 301)
        assert.equal(res.headers.get('location'), '/redirect/r1/')
        assert.deepEqual(seen, ['/redirect/r1'])
      })
    }
  })


  // The API's origin redirects; the other origin records what reaches it.
  // 127.0.0.1 and localhost differ as hosts, so as origins, on one machine.
  describe('the ts and js transports: a credential stays on its origin', () => {
    const SECRET = 'REDIRECT-SECRET-q7w3e9r1'
    let api: Http.Server
    let other: Http.Server
    let apibase = ''
    let otherbase = ''
    const arrived: { where: string, method: string, url: string, headers: any, body: string }[] = []

    function record(where: string) {
      return (req: Http.IncomingMessage, res: Http.ServerResponse) => {
        let body = ''
        req.on('data', (chunk) => { body += chunk })
        req.on('end', () => {
          const url = String(req.url)
          arrived.push({ where, method: String(req.method), url, headers: req.headers, body })
          const out = '/out' === url ? [302, otherbase + '/landed'] :
            '/out307' === url ? [307, otherbase + '/landed'] :
              '/in307' === url ? [307, '/landed'] :
                '/in303' === url ? [303, '/landed'] :
                  '/round' === url ? [302, '/round'] :
                    '/in' === url ? [302, '/landed'] : null
          res.writeHead(out ? out[0] as number : 200, {
            ...(out ? { location: out[1] as string } : {}),
            'content-type': 'application/json', connection: 'close',
          })
          res.end(out ? '' : '{"id":"r1"}')
        })
      }
    }

    before(async () => {
      api = Http.createServer(record('api'))
      other = Http.createServer(record('other'))
      await new Promise<void>((resolve) => api.listen(0, '127.0.0.1', () => resolve()))
      await new Promise<void>((resolve) => other.listen(0, '127.0.0.1', () => resolve()))
      apibase = 'http://127.0.0.1:' + (api.address() as any).port
      otherbase = 'http://localhost:' + (other.address() as any).port
    })

    after(() => {
      api.close()
      other.close()
    })

    // The real clean utility, with the secret registered as makeOptions would.
    function credentialCtx(lang: string, over?: any) {
      const cleanmod = sandboxLoad(Path.join(TM, lang, 'src', 'utility', 'CleanUtility.' + lang), {
        '../types': {},
        '../Schema': schema({ OPTSPEC: { clean: CLEAN_DEFAULTS } }),
        './MediaUtility': sandboxLoad(Path.join(TM, lang, 'src', 'utility', 'MediaUtility.' + lang), {}),
      })
      const ctx: any = liveCtx()
      ctx.cleancfg = cleanmod.makeCleanConfig({ ...CLEAN_DEFAULTS, ...(over || {}) })
      Object.assign(ctx.utility, cleanmod)
      cleanmod.cleanAdd(ctx, SECRET)
      return ctx
    }

    function headers() {
      return {
        authorization: 'Bearer ' + SECRET,
        cookie: 'sid=' + SECRET,
        'x-api-key': SECRET,
        'private-token': 'pt-12345',
        // Not a sensitive name: a credential by the value it holds.
        'x-acme-auth': 'v1 ' + SECRET,
        'x-tenant': 'acme',
      }
    }

    const CREDENTIALS = ['authorization', 'cookie', 'x-api-key', 'private-token', 'x-acme-auth']

    const FETCHERS: Record<string, () => any> = {
      ts: () => loadTemplate('ts/src/utility/FetcherUtility.ts').fetcher,
      js: () => require(Path.join(TM, 'js', 'src', 'utility', 'FetcherUtility.js')).fetcher,
    }

    for (const [target, load] of Object.entries(FETCHERS)) {
      for (const cleanactive of [true, false]) {
        test(target + ': a hop to another origin carries no credential, under any name' +
          (cleanactive ? '' : ', with clean switched off'), async () => {
          arrived.length = 0
          const res = await load()(credentialCtx(target, { active: cleanactive }), apibase + '/out',
            { method: 'GET', headers: headers() })
          assert.equal(res.status, 200)
          assert.deepEqual(arrived.map((a) => a.where + ' ' + a.url), ['api /out', 'other /landed'])
          for (const name of CREDENTIALS) {
            assert.ok(null != arrived[0].headers[name], 'the API itself was not sent ' + name)
            assert.equal(arrived[1].headers[name], undefined, 'another origin was sent ' + name)
          }
          assert.equal(arrived[1].headers['x-tenant'], 'acme')
          assert.ok(!JSON.stringify(arrived[1].headers).includes(SECRET))
        })
      }

      test(target + ': a hop on the same origin keeps them', async () => {
        arrived.length = 0
        const res = await load()(credentialCtx(target), apibase + '/in', { method: 'GET', headers: headers() })
        assert.equal(res.status, 200)
        assert.deepEqual(arrived.map((a) => a.where + ' ' + a.url), ['api /in', 'api /landed'])
        for (const name of [...CREDENTIALS, 'x-tenant']) {
          assert.ok(null != arrived[1].headers[name], 'the same origin lost ' + name)
        }
      })

      test(target + ': a body is not sent on to another origin', async () => {
        arrived.length = 0
        const res = await load()(credentialCtx(target), apibase + '/out307',
          { method: 'PUT', headers: { ...headers(), 'content-type': 'audio/wav' }, body: 'BODY-' + SECRET })
        assert.equal(res.status, 307)
        assert.deepEqual(arrived.map((a) => a.where + ' ' + a.url), ['api /out307'])
      })

      test(target + ': on its own origin a 307 keeps the method and the body', async () => {
        arrived.length = 0
        const res = await load()(credentialCtx(target), apibase + '/in307',
          { method: 'PUT', headers: { ...headers(), 'content-type': 'audio/wav' }, body: 'BODY-1' })
        assert.equal(res.status, 200)
        assert.deepEqual(arrived.map((a) => a.method + ' ' + a.url + ' ' + a.body),
          ['PUT /in307 BODY-1', 'PUT /landed BODY-1'])
        assert.equal(arrived[1].headers['content-type'], 'audio/wav')
      })

      test(target + ': a 303, and a 302 answering a POST, become a GET without the body', async () => {
        for (const [method, path] of [['PUT', '/in303'], ['POST', '/in']]) {
          arrived.length = 0
          const res = await load()(credentialCtx(target), apibase + path,
            { method, headers: { ...headers(), 'content-type': 'application/json' }, body: '{"a":1}' })
          assert.equal(res.status, 200)
          assert.deepEqual(arrived.map((a) => a.method + ' ' + a.url + ' ' + a.body),
            [method + ' ' + path + ' {"a":1}', 'GET /landed '])
          assert.equal(arrived[1].headers['content-type'], undefined)
          assert.ok(null != arrived[1].headers['x-api-key'])
        }
      })

      test(target + ': past the hop limit the last 3xx is the answer', async () => {
        arrived.length = 0
        const res = await load()(credentialCtx(target), apibase + '/round', { method: 'GET', headers: {} })
        assert.equal(res.status, 302)
        assert.equal(arrived.length, 6)
      })

      test(target + ': a transport the caller supplied is called once, as it was', async () => {
        const calls: string[] = []
        const ctx = credentialCtx(target)
        const supplied = async (url: string) => {
          calls.push(url)
          return { status: 302, headers: { get: () => '/elsewhere' } }
        }
        ctx.client.options = () => ({ system: { fetch: supplied } })
        ctx.options = { ...ctx.options, system: { fetch: supplied } }
        const res = await load()(ctx, apibase + '/in', { method: 'GET', headers: {} })
        assert.equal(res.status, 302)
        assert.deepEqual(calls, [apibase + '/in'])
      })

      // A browser: the platform's fetch, and no way to read where a redirect points.
      test(target + ': where a redirect cannot be read, a request with a body refuses it', async () => {
        const fetcher = load()
        const ctx = credentialCtx(target)
        const seen: { method: string, redirect: any }[] = []
        const platform: any = async (_url: string, def: any) => {
          seen.push({ method: def.method, redirect: def.redirect })
          return { status: 200, statusText: 'OK', headers: new Headers(), json: async () => ({}) }
        }
        const upload = { method: 'PUT', headers: headers(), body: 'BODY-1' }
        const kept = { fetch: globalThis.fetch, process: (globalThis as any).process }
        try {
          ;(globalThis as any).fetch = platform
          ;(globalThis as any).process = { env: kept.process.env, versions: {} }
          ctx.options = { ...ctx.options, system: { fetch: platform } }
          await fetcher(ctx, apibase + '/upload', upload)
          await fetcher(ctx, apibase + '/upload', { ...upload, method: 'POST', redirect: 'follow' })
          await fetcher(ctx, apibase + '/record', { method: 'GET', headers: headers() })
          await fetcher(ctx, apibase + '/upload', { ...upload, redirect: 'manual' })
        }
        finally {
          ;(globalThis as any).fetch = kept.fetch
          ;(globalThis as any).process = kept.process
        }
        assert.deepEqual(seen, [
          { method: 'PUT', redirect: 'error' },
          { method: 'POST', redirect: 'error' },
          { method: 'GET', redirect: undefined },
          { method: 'PUT', redirect: 'manual' },
        ])
        assert.equal((upload as any).redirect, undefined, 'the caller\'s definition was changed')

        // A transport the caller supplied decides for itself.
        seen.length = 0
        ctx.client.options = () => ({ system: { fetch: platform } })
        ctx.options = { ...ctx.options, system: { fetch: platform } }
        await fetcher(ctx, apibase + '/upload', upload)
        assert.deepEqual(seen, [{ method: 'PUT', redirect: undefined }])
      })
    }
  })
})


// A file transfer (a fetch definition carrying `transfer`) is held to its
// own rule: an upload never leaves its origin, a download leaves it bare of
// credentials and never for http, and a Location on another origin is a
// secret from the moment it is read. The second origin records what arrives.
describe('the ts and js transports: a file transfer and other origins', () => {
  const SECRET = 'TRANSFER-SECRET-k4j8h2'
  const CAPABILITY = 'CAPSIG-p9o8i7u6y5'
  const KEYID = 'CAPKEY-q1w2e3/20261230/eu-west-1/s3/request'
  const TOKEN = 'captok-7'
  // As a store signs a download, plain values beside the secret ones.
  const SIGNED = '/file?X-Amz-Algorithm=HMAC-SHA256&X-Amz-Credential=' + encodeURIComponent(KEYID) +
    '&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Security-Token=' + TOKEN +
    '&X-Amz-Signature=' + CAPABILITY + '&response-content-type=application%2Foctet-stream' +
    '&response-content-disposition=attachment%3B%20filename%3Dtalk.wav'
  let api: Http.Server
  let other: Http.Server
  let apibase = ''
  let otherbase = ''
  const arrived: { where: string, method: string, url: string, headers: any, body: string }[] = []
  const tally = { refused: 0, followed: 0, leaked: 0 }

  function record(where: string) {
    return (req: Http.IncomingMessage, res: Http.ServerResponse) => {
      let body = ''
      req.on('data', (chunk) => { body += chunk })
      req.on('end', () => {
        const url = String(req.url)
        arrived.push({ where, method: String(req.method), url, headers: req.headers, body })
        const out: Record<string, [number, string]> = {
          '/dl-out': [302, otherbase + '/file?sig=' + CAPABILITY + '&x=1'],
          '/dl-signed': [302, otherbase + SIGNED],
          '/dl-in': [302, '/file'],
          '/up-out': [307, otherbase + '/up'],
          '/up-in': [307, '/up-landed'],
          '/see-other': [303, otherbase + '/file'],
        }
        const hop = 'api' === where ? out[url.split('?')[0]] : undefined
        res.writeHead(hop ? hop[0] : 200, {
          ...(hop ? { location: hop[1] } : {}), connection: 'close',
          'content-type': url.startsWith('/file') ? 'audio/wav' : 'application/json',
        })
        res.end(hop ? '' : url.startsWith('/file') ? 'BYTES' : '{"id":"e1"}')
      })
    }
  }

  before(async () => {
    api = Http.createServer(record('api'))
    other = Http.createServer(record('other'))
    await new Promise<void>((resolve) => api.listen(0, '127.0.0.1', () => resolve()))
    await new Promise<void>((resolve) => other.listen(0, '127.0.0.1', () => resolve()))
    apibase = 'http://127.0.0.1:' + (api.address() as any).port
    otherbase = 'http://localhost:' + (other.address() as any).port
  })

  after(() => {
    console.log('binary: origins refused ' + tally.refused + ' redirect(s), followed ' +
      tally.followed + ', leaked ' + tally.leaked + ' credential(s)')
    api.close()
    other.close()
  })

  function transferCtx(lang: string, binary: any = {}) {
    const cleanmod = sandboxLoad(Path.join(TM, lang, 'src', 'utility', 'CleanUtility.' + lang), {
      '../types': {},
      '../Schema': schema({ OPTSPEC: { clean: CLEAN_DEFAULTS } }),
      './MediaUtility': sandboxLoad(Path.join(TM, lang, 'src', 'utility', 'MediaUtility.' + lang), {}),
    })
    const ctx: any = liveCtx()
    ctx.options = { ...ctx.options, feature: { binary } }
    ctx.cleancfg = cleanmod.makeCleanConfig(CLEAN_DEFAULTS)
    Object.assign(ctx.utility, cleanmod)
    cleanmod.cleanAdd(ctx, SECRET)
    return ctx
  }

  function creds() {
    return { authorization: 'Bearer ' + SECRET, 'x-api-key': SECRET, 'x-tenant': 'acme' }
  }

  // What reached the other origin carries no credential.
  function bare() {
    for (const a of arrived.filter((a) => 'other' === a.where)) {
      const text = JSON.stringify(a.headers) + a.body
      if (text.includes(SECRET)) tally.leaked++
      assert.ok(!text.includes(SECRET), 'a credential reached another origin')
    }
  }

  function loadUtility(target: string, name: string): any {
    return 'ts' === target ? loadTemplate('ts/src/utility/' + name + '.ts') :
      require(Path.join(TM, 'js', 'src', 'utility', name + '.js'))
  }

  const FETCHERS: Record<string, () => any> = {
    ts: () => loadUtility('ts', 'FetcherUtility').fetcher,
    js: () => loadUtility('js', 'FetcherUtility').fetcher,
  }

  const DOWNLOAD = { slot: 'audio', direction: 'read' }
  const UPLOAD = { slot: 'audio', direction: 'write' }

  function stream(text: string) {
    return new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode(text)); c.close() } })
  }

  for (const [target, load] of Object.entries(FETCHERS)) {
    test(target + ': a download follows to another origin bare, and its Location is a secret', async () => {
      arrived.length = 0
      const ctx = transferCtx(target)
      const res = await load()(ctx, apibase + '/dl-out',
        { method: 'GET', headers: creds(), transfer: DOWNLOAD })
      assert.equal(res.status, 200)
      assert.equal(await res.text(), 'BYTES')
      assert.deepEqual(arrived.map((a) => a.where + ' ' + a.url.split('?')[0]), ['api /dl-out', 'other /file'])
      assert.equal(arrived[1].headers['x-tenant'], 'acme')
      bare()
      tally.followed++
      const cleaned = JSON.stringify(ctx.utility.clean(ctx, {
        message: 'went to ' + otherbase + '/file?sig=' + CAPABILITY + '&x=1', query: 'sig=' + CAPABILITY,
      }))
      assert.ok(!cleaned.includes(CAPABILITY), cleaned)
    })

    test(target + ': what a redirect names is masked for its call, and the client keeps none of it', async () => {
      const ctx = { ...transferCtx(target), out: {} as any }
      const kept = [...ctx.cleancfg.values]
      const transfer = loadUtility(target, 'TransferUtility')
      const later = { ...ctx, out: {} as any }
      const seen = 'CAPSIG ' + [CAPABILITY, KEYID, TOKEN, otherbase + SIGNED].join(' ')

      const res = await load()(ctx, apibase + '/dl-signed',
        { method: 'GET', headers: creds(), transfer: DOWNLOAD })
      assert.equal(await res.text(), 'BYTES')
      assert.equal(ctx.utility.clean(ctx, seen), 'CAPSIG' + ' [redacted]'.repeat(4))
      const plain = 'host 3600 application/octet-stream attachment; filename=talk.wav'
      assert.equal(ctx.utility.clean(ctx, plain), plain)

      // An answer that names a resource there, as the create of an upload session does.
      const create = { ...ctx, out: {} as any }
      transfer.registerLocation(create, apibase + '/up', { headers: { location: otherbase + SIGNED } })
      assert.equal(ctx.utility.clean(create, seen), 'CAPSIG' + ' [redacted]'.repeat(4))
      assert.equal(ctx.utility.clean(create, plain), plain)

      assert.deepEqual(ctx.cleancfg.values, kept)
      assert.equal(ctx.utility.clean(later, seen), seen)
    })

    test(target + ': a record request keeps today\'s rule, and registers nothing', async () => {
      arrived.length = 0
      const ctx = transferCtx(target)
      const res = await load()(ctx, apibase + '/dl-out', { method: 'GET', headers: creds() })
      assert.equal(res.status, 200)
      bare()
      assert.ok(JSON.stringify(ctx.utility.clean(ctx, { m: CAPABILITY })).includes(CAPABILITY))
      const put = await load()(ctx, apibase + '/up-out',
        { method: 'PUT', headers: creds(), body: 'BODY' })
      assert.equal(put.status, 307)
    })

    test(target + ': an upload never follows a redirect to another origin', async () => {
      for (const def of [{ body: 'BODY', transfer: UPLOAD }, { body: stream('BODY'), duplex: 'half',
        transfer: UPLOAD }, { body: 'BODY', transfer: DOWNLOAD }]) {
        arrived.length = 0
        const res = await load()(transferCtx(target), apibase + '/up-out',
          { method: 'PUT', headers: creds(), ...def })
        assert.equal(res.code, 'binary_redirect_refused', String(res.message))
        assert.match(res.message, /an upload never follows a redirect to another origin/)
        assert.deepEqual(arrived.map((a) => a.where), ['api'])
        tally.refused++
      }
    })

    test(target + ': an upload may reach a host the hosts option names, bare', async () => {
      arrived.length = 0
      const res = await load()(transferCtx(target, { hosts: ['localhost'] }), apibase + '/up-out',
        { method: 'PUT', headers: creds(), body: 'BODY', transfer: UPLOAD })
      assert.equal(res.status, 200)
      assert.deepEqual(arrived.map((a) => a.where + ' ' + a.method + ' ' + a.body),
        ['api PUT BODY', 'other PUT BODY'])
      bare()
      tally.followed++
    })

    test(target + ': on its own origin a stream is sent again only from its reopen', async () => {
      arrived.length = 0
      const spent = await load()(transferCtx(target), apibase + '/up-in',
        { method: 'PUT', headers: creds(), body: stream('ONCE'), duplex: 'half', transfer: UPLOAD })
      assert.equal(spent.code, 'binary_redirect_refused')
      assert.match(spent.message, /cannot be sent again/)
      assert.equal(arrived.length, 1)
      tally.refused++

      arrived.length = 0
      let opened = 0
      const res = await load()(transferCtx(target), apibase + '/up-in', {
        method: 'PUT', headers: creds(), body: stream('AGAIN'), duplex: 'half', transfer: UPLOAD,
        reopen: () => { opened++; return stream('AGAIN') },
      })
      assert.equal(res.status, 200)
      assert.equal(opened, 1)
      assert.deepEqual(arrived.map((a) => a.method + ' ' + a.url + ' ' + a.body),
        ['PUT /up-in AGAIN', 'PUT /up-landed AGAIN'])
      assert.ok(null != arrived[1].headers['x-api-key'], 'the same origin lost its credential')
      tally.followed++
    })

    test(target + ': a hosts list narrows where a download may go', async () => {
      arrived.length = 0
      const res = await load()(transferCtx(target, { hosts: ['cdn.example.com'] }), apibase + '/dl-out',
        { method: 'GET', headers: creds(), transfer: DOWNLOAD })
      assert.equal(res.code, 'binary_redirect_refused')
      assert.ok(!res.message.includes(CAPABILITY))
      assert.deepEqual(arrived.map((a) => a.where), ['api'])
      tally.refused++
    })

    test(target + ': a hop never leaves https for http, nor for another origin over http', () => {
      const mod = 'ts' === target ? loadTemplate('ts/src/utility/TransferUtility.ts') :
        require(Path.join(TM, 'js', 'src', 'utility', 'TransferUtility.js'))
      const ctx = transferCtx(target)
      const hop = (from: string, to: string, def: any = {}, binary?: any) =>
        mod.hopRefusal(binary ? transferCtx(target, binary) : ctx, DOWNLOAD, def, new URL(from), new URL(to))
      assert.equal(hop('https://api.example/a', 'https://cdn.example/f?sig=1'), undefined)
      assert.equal(hop('https://api.example/a', 'https://api.example/b'), undefined)
      assert.match(hop('https://api.example/a', 'http://cdn.example/f'), /leaves https/)
      assert.match(hop('https://api.example/a', 'http://api.example/f'), /leaves https/)
      assert.match(hop('https://127.0.0.1/a', 'http://localhost/f'), /leaves https/)
      assert.match(hop('http://api.example/a', 'http://cdn.example/f'), /only over https/)
      assert.match(hop('http://127.0.0.1:1/a', 'ftp://127.0.0.1/f'), /leaves http and https/)
      assert.equal(hop('http://127.0.0.1:1/a', 'http://localhost:2/f'), undefined)
      assert.equal(hop('http://api.example/a', 'http://cdn.example/f', {}, { hosts: ['cdn.example'] }),
        undefined)
      assert.match(hop('https://api.example/a', 'http://cdn.example/f', {}, { hosts: ['cdn.example'] }),
        /leaves https/)
      assert.match(hop('https://api.example/a', 'https://cdn.example/f', { body: 'x' }), /upload/)
      tally.refused += 7
    })
  }
})


// Connect and idle limits replace a deadline on the whole exchange, on a file
// transfer only: one listener never answers, one stalls after its headers, one
// mid-body, one never reads an upload, and one trickles but keeps moving.
describe('the ts and js transports: a file transfer is bounded by connect and idle time', () => {
  let server: Http.Server
  let base = ''

  // The whole trickle outlasts the idle limit, and the limit is far above
  // the gap between bytes, so a slow runner cannot stretch a gap past it.
  const TRICKLE_GAP = 250
  const TRICKLE_IDLE = 1500

  before(async () => {
    server = Http.createServer((req, res) => {
      const url = String(req.url)
      if ('/silent' === url) {
        return
      }
      if ('/stall-upload' === url) {
        req.pause()
        return
      }
      res.writeHead(200, { 'content-type': 'audio/wav' })
      if ('/stall-headers' === url) {
        res.flushHeaders()
        return
      }
      if ('/stall-body' === url) {
        res.write('abc')
        return
      }
      if ('/trickle' === url) {
        let n = 0
        const timer = setInterval(() => {
          res.write('x')
          if (8 <= ++n) {
            clearInterval(timer)
            res.end()
          }
        }, TRICKLE_GAP)
        return
      }
      res.end('done')
    })
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', () => resolve()))
    base = 'http://127.0.0.1:' + (server.address() as any).port
  })

  after(() => {
    server.closeAllConnections()
    server.close()
  })

  function limitCtx(binary: any) {
    const ctx: any = liveCtx()
    ctx.options = { ...ctx.options, feature: { binary } }
    return ctx
  }

  const FETCHERS: Record<string, () => any> = {
    ts: () => loadTemplate('ts/src/utility/FetcherUtility.ts').fetcher,
    js: () => require(Path.join(TM, 'js', 'src', 'utility', 'FetcherUtility.js')).fetcher,
  }

  const READ = { slot: 'audio', direction: 'read' }

  async function drain(res: any): Promise<string> {
    let out = ''
    for await (const chunk of res.body) out += Buffer.from(chunk).toString()
    return out
  }

  for (const [target, load] of Object.entries(FETCHERS)) {
    test(target + ': nothing moving before the connect limit fails as connect', async () => {
      const res = await load()(limitCtx({ connect: 60, idle: 5000 }), base + '/silent',
        { method: 'GET', headers: {}, transfer: READ })
      assert.equal(res.code, 'timeout')
      assert.deepEqual(res.timeout, { kind: 'connect', ms: 60 })
    })

    for (const path of ['/stall-headers', '/stall-body']) {
      test(target + ': a response body that stalls (' + path + ') fails as idle', async () => {
        const res = await load()(limitCtx({ connect: 5000, idle: 60 }), base + path,
          { method: 'GET', headers: {}, transfer: READ })
        assert.equal(res.status, 200)
        await assert.rejects(drain(res), (err: any) =>
          'timeout' === err.code && 'idle' === err.timeout.kind && 60 === err.timeout.ms)
      })
    }

    test(target + ': a request body the server stops reading fails as idle', async () => {
      const chunk = new Uint8Array(65536)
      const endless = new ReadableStream({ pull(c) { c.enqueue(chunk) } })
      const res = await load()(limitCtx({ connect: 5000, idle: 100 }), base + '/stall-upload',
        { method: 'PUT', headers: {}, body: endless, duplex: 'half', transfer: READ })
      assert.equal(res.code, 'timeout')
      assert.equal(res.timeout.kind, 'idle')
    })

    test(target + ': a transfer that keeps moving outlasts its idle limit', async () => {
      const res = await load()(limitCtx({ connect: 5000, idle: TRICKLE_IDLE }), base + '/trickle',
        { method: 'GET', headers: {}, transfer: READ })
      assert.equal(await drain(res), 'xxxxxxxx')
    })

    test(target + ': a record request is held to no file limit', async () => {
      const res = await load()(limitCtx({ connect: 1, idle: 1 }), base + '/trickle',
        { method: 'GET', headers: {} })
      assert.equal(await drain(res), 'xxxxxxxx')
    })
  }

  test('ts: the timeout feature applies no whole-exchange deadline to a transfer', async () => {
    const Timeout = loadFeature('timeout')
    const fetcher = loadTemplate('ts/src/utility/FetcherUtility.ts').fetcher
    const ctx = limitCtx({ connect: 5000, idle: TRICKLE_IDLE })
    ctx.utility.fetcher = fetcher
    new Timeout().init(ctx, { active: true, ms: 50 })
    const res = await ctx.utility.fetcher(ctx, base + '/trickle',
      { method: 'GET', headers: {}, transfer: READ })
    assert.equal(await drain(res), 'xxxxxxxx')
    const stalled = await ctx.utility.fetcher(ctx, base + '/stall-body',
      { method: 'GET', headers: {}, transfer: READ })
    await assert.rejects(drain(stalled), (err: any) => 'idle' === err.timeout?.kind)
    const record = await ctx.utility.fetcher(ctx, base + '/silent', { method: 'GET', headers: {} })
    assert.equal(record.code, 'timeout')
    assert.equal(record.timeout, undefined)
  })
})


// The secrets feature's token exchange makes its own request, outside every
// transport above, and follows no redirect: its fetch definition says
// "manual", and each target's own secrets suite answers it with redirects.
const EXCHANGES: Record<string, { feature: string, test: string }> = {
  ts: { feature: 'ts/src/feature/secrets/SecretsFeature.ts',
    test: 'ts/test/feature/secrets/Secrets.test.ts' },
  js: { feature: 'js/src/feature/secrets/SecretsFeature.js',
    test: 'js/test/feature/secrets/Secrets.test.js' },
  go: { feature: 'go/feature/secrets_feature.go',
    test: 'go/test/feature/secrets/secrets_feature_test.go' },
  py: { feature: 'py/pkg/feature/secrets_feature.py',
    test: 'py/test/feature/secrets/test_secrets.py' },
  php: { feature: 'php/feature/SecretsFeature.php',
    test: 'php/test/feature/secrets/SecretsTest.php' },
  rb: { feature: 'rb/feature/secrets_feature.rb',
    test: 'rb/test/feature/secrets/secrets_feature_test.rb' },
  lua: { feature: 'lua/feature/secrets_feature.lua',
    test: 'lua/test/feature/secrets/secrets_feature_test.lua' },
  perl: { feature: 'perl/feature/secrets_feature.pm',
    test: 'perl/t/feature/secrets/secrets.t' },
  java: { feature: 'java/feature/SecretsFeature.java',
    test: 'java/test/feature/secrets/SecretsFeatureTest.java' },
  kotlin: { feature: 'kotlin/feature/SecretsFeature.kt',
    test: 'kotlin/test/feature/secrets/SecretsTest.kt' },
  scala: { feature: 'scala/feature/SecretsFeature.scala',
    test: 'scala/sdktest/feature/secrets/SecretsTestMain.scala' },
  csharp: { feature: 'csharp/feature/SecretsFeature.cs',
    test: 'csharp/test/feature/secrets/SecretsFeatureTest.cs' },
  rust: { feature: 'rust/feature/secrets.rs',
    test: 'rust/tests/feature/secrets/main.rs' },
  c: { feature: 'c/feature/secrets.c',
    test: 'c/tests/feature/secrets/secrets_test.c' },
  swift: { feature: 'swift/Sources/ProjectNameSDK/feature/SecretsFeature.swift',
    test: 'swift/Tests/ProjectNameSDKTests/feature/secrets/SecretsFeatureTest.swift' },
  clojure: { feature: 'clojure/feature/secrets/sdk/feature/secrets.clj',
    test: 'clojure/test/sdk/test/feature/secrets.clj' },
  elixir: { feature: 'elixir/lib/projectname/feature/secrets.ex',
    test: 'elixir/test/feature/secrets/secrets_test.exs' },
  cpp: { feature: 'cpp/feature/secrets.hpp',
    test: 'cpp/test/feature/secrets/secrets_test.cpp' },
  zig: { feature: 'zig/feature/secrets.zig',
    test: 'zig/test/feature/secrets/secrets_test.zig' },
  ocaml: { feature: 'ocaml/feature/secrets_feature.ml',
    test: 'ocaml/test/feature/secrets/t_secrets.ml' },
}

// The key, then the quoted value on the same line, however the language
// writes a map entry or wraps a string.
const ASKS_MANUAL = /redirect[^\n]{1,40}?["']manual["']/


describe('the token exchange follows no redirect', () => {

  test('every SDK target is listed', () => {
    assert.deepEqual(Object.keys(EXCHANGES).sort(), sdkTargets())
  })


  for (const [target, spec] of Object.entries(EXCHANGES)) {
    test(target + ': the exchange asks for a manual redirect, and a test answers it with one', () => {
      assert.ok(ASKS_MANUAL.test(read(spec.feature)),
        target + ': ' + spec.feature + ' never asks for a manual redirect')
      assert.ok(read(spec.test).includes('exchange refused '),
        target + ': ' + spec.test + ' never answers the exchange with a redirect')
    })
  }
})


// The client-credentials grant is a refresh the same exchange makes, so it
// leaves by the same request, under the same redirect rule. Each target's
// feature reads the grant, sends the client's credentials as Basic and the
// grant form-encoded, renews a token once its stated life is spent, and its
// suite makes one.
const GRANT_MARKS = ['client_credentials', 'client.id', 'client.secret',
  'x-www-form-urlencoded', 'Basic ', 'expires_in']


describe('the token exchange makes a client-credentials grant', () => {

  for (const [target, spec] of Object.entries(EXCHANGES)) {
    test(target + ': the feature makes the grant, and a test makes one', () => {
      const src = read(spec.feature)
      for (const mark of GRANT_MARKS) {
        assert.ok(src.includes(mark), target + ': ' + spec.feature + ' lacks ' + mark)
      }
      assert.ok(read(spec.test).includes('client credentials grant refreshed '),
        target + ': ' + spec.test + ' never makes the grant')
    })
  }
})
