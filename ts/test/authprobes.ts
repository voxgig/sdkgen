// Cases and per-language probes that drive a generated SDK's prepareAuth
// through repeated calls on ONE spec, as a retried or re-prepared request
// would, and compare both bags after every call. The step does not know what
// the call before it placed: where it places nothing, it leaves that as the caller's.

// `reqmatch` and `reqdata` are the call's own values for the arguments the
// case's `point` declares. `secret` is a header name and value the clean
// registry must not hold before the call and must hold after it: the test a
// redirect to another origin applies to each header it would carry.
type AuthStep = {
  options: any
  headers: Record<string, string>
  query: Record<string, string>
  reqmatch?: Record<string, string>
  reqdata?: Record<string, string>
  secret?: [string, string]
}

type AuthCase = {
  name: string
  headers: Record<string, string>
  query: Record<string, string>
  point?: any
  steps: AuthStep[]
}

type AuthModel = {
  name: string
  extra: string
  cases: AuthCase[]
}


const auth = { prefix: 'Bearer' }
const renamed = (name: string) => ({ ...auth, name })
const off = { active: false }

// The options of a client that places no credential, for a scheme of any
// placement: what the caller set under its name goes out as written.
const UNPLACED = [
  { auth },
  { auth, apikey: '' },
  { auth, apikey: null },
  { auth: off, apikey: 'K' },
  { auth: renamed('Authorization') },
  { auth: renamed('Authorization'), apikey: '' },
]


// COOKIE: the credential is the `session` pair inside the shared cookie header.
const cookieKeep = { session: 'unrelated-header', authorization: 'unrelated-auth' }
const cookieQuery = { session: 'unrelated-query' }
const cookieHeaders = (cookie: string | null | Record<string, string>) => null == cookie ? { ...cookieKeep } :
  { ...cookieKeep, ...('string' === typeof cookie ? { cookie } : cookie) }
const cookieStep = (options: any, cookie: string | null | Record<string, string>): AuthStep =>
  ({ options, headers: cookieHeaders(cookie), query: { ...cookieQuery } })
const cookieCase = (name: string, cookie: string | null | Record<string, string>, steps: AuthStep[],
  point?: any): AuthCase =>
  ({ name, headers: cookieHeaders(cookie), query: { ...cookieQuery }, steps, ...(null == point ? {} : { point }) })

const COOKIE_CASES: AuthCase[] = [
  // Its name is not ASCII, so every probe must read the cases as UTF-8.
  cookieCase('replace and keep on the same spec — six calls', 'theme=dark', [
    cookieStep({ auth, apikey: 'FIRST' }, 'theme=dark; session=FIRST'),
    cookieStep({ auth, apikey: 'FIRST' }, 'theme=dark; session=FIRST'),
    cookieStep({ auth, apikey: 'SECOND' }, 'theme=dark; session=SECOND'),
    cookieStep({ auth: off, apikey: 'THIRD' }, 'theme=dark; session=SECOND'),
    cookieStep({ auth, apikey: 'THIRD' }, 'theme=dark; session=THIRD'),
    cookieStep({ auth, apikey: '' }, 'theme=dark; session=THIRD'),
  ]),
  ...['cookie', 'Cookie'].flatMap((own) => UNPLACED.map((options, i) => {
    const sent = { [own]: ' session=OLD;theme=dark; session=OTHER;' }
    return cookieCase('a caller ' + own + ' goes out as written, shape ' + i, sent,
      [cookieStep(options, sent), cookieStep(options, sent)])
  })),
  cookieCase('every cookie of the name gives way to the credential', 'session=OLD;session=OTHER', [
    cookieStep({ auth, apikey: 'K' }, 'session=K'),
    cookieStep({ auth: off }, 'session=K'),
  ]),
  cookieCase('the header in another case gives way to the one the credential is in',
    { Cookie: 'theme=dark; session=OLD' }, [
      cookieStep({ auth, apikey: 'K' }, 'theme=dark; session=K'),
      cookieStep({ auth, apikey: 'K' }, 'theme=dark; session=K'),
    ]),
  cookieCase('two headers of cookies go out as one beside the credential',
    { Cookie: 'theme=dark; session=OLD', cookie: 'lang=en; session=OTHER' }, [
      cookieStep({ auth, apikey: 'K' }, 'theme=dark; lang=en; session=K'),
    ]),
  cookieCase('exact case-sensitive names and semicolon whitespace',
    ' session=OLD;theme=dark;\tsession=OTHER ; session_extra=keep; Session=keep; other=a=b;; session ', [
      cookieStep({ auth, apikey: 'NEW=VALUE' },
        'theme=dark; session_extra=keep; Session=keep; other=a=b; session=NEW=VALUE'),
      cookieStep({ auth }, 'theme=dark; session_extra=keep; Session=keep; other=a=b; session=NEW=VALUE'),
    ]),
  ...[null, ''].map((cookie) => cookieCase('empty initial header ' + cookie, cookie, [
    cookieStep({ auth }, cookie),
    cookieStep({ auth, apikey: 'K' }, 'session=K'),
  ])),
  cookieCase('long unrelated cookie is preserved', 'other=' + 'x'.repeat(4096) + ';session=OLD', [
    cookieStep({ auth, apikey: 'K' }, 'other=' + 'x'.repeat(4096) + '; session=K'),
  ]),
  // A cookie is one ;-delimited piece: nothing inside its value is read.
  cookieCase('keep an opaque cookie whose value holds pairs', 'other=a=b&session=OLD; session=OLD2', [
    cookieStep({ auth, apikey: 'K' }, 'other=a=b&session=OLD; session=K'),
  ]),
  cookieCase('keep an opaque cookie value with ampersands', 'other=a&&b; session=OLD', [
    cookieStep({ auth, apikey: 'K' }, 'other=a&&b; session=K'),
  ]),
  cookieCase('a run-time name replaces the declared cookie', 'theme=dark; session=OLD', [
    cookieStep({ auth: renamed('token'), apikey: 'K' }, 'theme=dark; token=K'),
    cookieStep({ auth: renamed('token'), apikey: 'K' }, 'theme=dark; token=K'),
    cookieStep({ auth: renamed('token'), apikey: 'K2' }, 'theme=dark; token=K2'),
    cookieStep({ auth: renamed('token'), apikey: '' }, 'theme=dark; token=K2'),
  ]),
  // Any name but the scheme's, as the client has it, is the caller's.
  cookieCase('a run-time name in another case is another cookie', 'theme=dark; Session=OWN; session=OLD', [
    cookieStep({ auth: renamed(''), apikey: 'K' }, 'theme=dark; Session=OWN; session=K'),
    cookieStep({ auth: renamed('Session'), apikey: 'K2' }, 'theme=dark; Session=K2'),
    cookieStep({ auth: renamed('Session'), apikey: null }, 'theme=dark; Session=K2'),
    cookieStep({ auth, apikey: 'K3' }, 'theme=dark; Session=K2; session=K3'),
  ]),
  cookieCase('a declared cookie argument is sent as the call passes it', 'theme=dark; session=OWN', [
    { ...cookieStep({ auth, apikey: 'K' }, 'theme=dark; session=OWN'), reqmatch: { sid: 'OWN' } },
    { ...cookieStep({ auth: renamed('token'), apikey: 'K' }, 'theme=dark; session=OWN'), reqmatch: { sid: 'OWN' } },
    { ...cookieStep({ auth: off, apikey: 'K' }, 'theme=dark; session=OWN'), reqdata: { sid: 'OWN' } },
    cookieStep({ auth, apikey: 'K' }, 'theme=dark; session=K'),
  ], { args: { cookie: [{ name: 'sid', orig: 'session' }] } }),
  cookieCase('a header and a parameter of its name leave the cookie to this step', 'theme=dark; session=OLD', [
    { ...cookieStep({ auth, apikey: 'K' }, 'theme=dark; session=K'), reqmatch: { session: 'unrelated' } },
  ], { args: { header: [{ name: 'session' }], query: [{ name: 'session' }] } }),
  cookieCase('a credential in the caller\'s cookies is registered as a secret, as sent and as it reads',
    'theme=dark; session=COOKIE%2BCREDENTIAL', ['COOKIE%2BCREDENTIAL', 'COOKIE+CREDENTIAL'].map((value, i) =>
      ({ ...cookieStep(0 === i ? { auth } : { auth: off }, 'theme=dark; session=COOKIE%2BCREDENTIAL'),
        secret: ['x-trace', value] }))),
]


// HEADER: the credential is the declared `x-api-key` header.
const headerKeep = { accept: 'application/json', session: 'unrelated-header' }
const headerQuery = { session: 'unrelated-query' }
const headerStep = (options: any, cred: Record<string, string>): AuthStep =>
  ({ options, headers: { ...headerKeep, ...cred }, query: { ...headerQuery } })
const headerCase = (name: string, cred: Record<string, string>, steps: AuthStep[]): AuthCase =>
  ({ name, headers: { ...headerKeep, ...cred }, query: { ...headerQuery }, steps })

const HEADER_CASES: AuthCase[] = [
  headerCase('a run-time name replaces the declared header', { 'x-api-key': 'Bearer OLD' }, [
    headerStep({ auth: renamed('Authorization'), apikey: 'K' }, { authorization: 'Bearer K' }),
    headerStep({ auth: renamed('Authorization'), apikey: 'K' }, { authorization: 'Bearer K' }),
    headerStep({ auth: renamed('Authorization'), apikey: 'K2' }, { authorization: 'Bearer K2' }),
  ]),
  headerCase('the declared name in another case gives way to the credential', { 'X-Api-Key': 'Bearer OWN' }, [
    headerStep({ auth, apikey: 'K' }, { 'x-api-key': 'Bearer K' }),
    headerStep({ auth, apikey: 'K' }, { 'x-api-key': 'Bearer K' }),
  ]),
  headerCase('a run-time name in any case names the same header', { 'x-api-key': 'Bearer OLD' }, [
    headerStep({ auth: renamed('X-API-KEY'), apikey: 'K' }, { 'x-api-key': 'Bearer K' }),
    headerStep({ auth: renamed(''), apikey: 'K' }, { 'x-api-key': 'Bearer K' }),
    headerStep({ auth: { prefix: '', name: 'Authorization' }, apikey: 'K' }, { authorization: 'K' }),
  ]),
  headerCase('either name in any case gives way to a renamed credential',
    { 'X-API-KEY': 'Bearer OLD', Authorization: 'Bearer OWN' }, [
      headerStep({ auth: renamed('Authorization'), apikey: 'K' }, { authorization: 'Bearer K' }),
    ]),
  // Where no credential is placed, a header under the scheme's name is the
  // caller's, and goes out as set.
  ...['x-api-key', 'X-Api-Key'].flatMap((own) => UNPLACED.map((options, i) =>
    headerCase('a caller header ' + own + ' goes out, shape ' + i, { [own]: 'Bearer OWN' }, [
      headerStep(options, { [own]: 'Bearer OWN' }),
      headerStep(options, { [own]: 'Bearer OWN' }),
    ]))),
  {
    name: 'a declared credential argument is sent as the call passes it',
    headers: { ...headerKeep, 'x-api-key': 'Basic OWN' },
    query: { ...headerQuery },
    point: { args: { header: [{ name: 'x_api_key', orig: 'X-Api-Key' }] } },
    steps: [
      { ...headerStep({ auth, apikey: 'K' }, { 'x-api-key': 'Basic OWN' }),
        reqmatch: { x_api_key: 'Basic OWN' } },
      { ...headerStep({ auth, apikey: '' }, { 'x-api-key': 'Basic OWN' }),
        reqdata: { x_api_key: 'Basic OWN' } },
      { ...headerStep({ auth: off, apikey: 'K' }, { 'x-api-key': 'Basic OWN' }),
        reqmatch: { x_api_key: 'Basic OWN' } },
      { ...headerStep({ auth: renamed('Authorization'), apikey: 'K' }, { 'x-api-key': 'Basic OWN' }),
        reqmatch: { x_api_key: 'Basic OWN' } },
      headerStep({ auth, apikey: 'K' }, { 'x-api-key': 'Bearer K' }),
    ],
  },
  {
    name: 'a declared argument under the run-time name is sent as the call passes it',
    headers: { ...headerKeep, authorization: 'Basic OWN' },
    query: { ...headerQuery },
    point: { args: { header: [{ name: 'authorization' }] } },
    steps: [
      { ...headerStep({ auth: renamed('Authorization'), apikey: 'K' }, { authorization: 'Basic OWN' }),
        reqmatch: { authorization: 'Basic OWN' } },
      headerStep({ auth: renamed('Authorization'), apikey: 'K' }, { authorization: 'Bearer K' }),
    ],
  },
]


// SESSION: a credential header whose name is not sensitive, so only the
// registry tells a redirect to another origin that its value is a secret.
const SESSION_CASES: AuthCase[] = [
  {
    name: 'a credential the call passes is registered as a secret',
    headers: { ...headerKeep, 'x-session-id': 'CALL-CREDENTIAL' },
    query: { ...headerQuery },
    point: { args: { header: [{ name: 'x_session_id', orig: 'X-Session-ID' }] } },
    steps: [
      { ...headerStep({ auth: { prefix: '' }, apikey: 'CLIENT-CREDENTIAL' },
        { 'x-session-id': 'CALL-CREDENTIAL' }),
      reqmatch: { x_session_id: 'CALL-CREDENTIAL' }, secret: ['x-session-id', 'CALL-CREDENTIAL'] },
      { ...headerStep({ auth: off }, { 'x-session-id': 'CALL-CREDENTIAL' }),
        reqdata: { x_session_id: 'CALL-CREDENTIAL' }, secret: ['x-session-id', 'CALL-CREDENTIAL'] },
    ],
  },
  ...['x-session-id', 'X-Session-ID'].map((own): AuthCase => ({
    name: 'a credential of the client\'s headers is registered as a secret, set as ' + own,
    headers: { ...headerKeep, [own]: 'HEADER-CREDENTIAL' },
    query: { ...headerQuery },
    steps: [{ auth: { prefix: '' } }, { auth: off }].map((options) =>
      ({ ...headerStep(options, { [own]: 'HEADER-CREDENTIAL' }), secret: [own, 'HEADER-CREDENTIAL'] })),
  })),
]


// QUERY: the credential is the declared `api_key` query parameter.
const queryHeaders = { accept: 'application/json', session: 'unrelated-header', api_key: 'unrelated-header' }
const queryStep = (options: any, cred: Record<string, string>): AuthStep =>
  ({ options, headers: { ...queryHeaders }, query: { page: '2', ...cred } })
const queryCase = (name: string, cred: Record<string, string>, steps: AuthStep[], point?: any): AuthCase =>
  ({ name, headers: { ...queryHeaders }, query: { ...cred, page: '2' }, steps,
    ...(null == point ? {} : { point }) })

const QUERY_CASES: AuthCase[] = [
  queryCase('a run-time name replaces the declared parameter', { api_key: 'OLD' }, [
    queryStep({ auth: renamed('key'), apikey: 'K' }, { key: 'K' }),
    queryStep({ auth: renamed('key'), apikey: 'K' }, { key: 'K' }),
    queryStep({ auth: renamed('key'), apikey: '' }, { key: 'K' }),
  ]),
  // Any name but the scheme's, as the client has it, is the caller's.
  queryCase('a run-time name in another case is another parameter', { api_key: 'OLD', API_KEY: 'OWN' }, [
    queryStep({ auth: renamed(''), apikey: 'K' }, { api_key: 'K', API_KEY: 'OWN' }),
    queryStep({ auth: renamed('API_KEY'), apikey: 'K2' }, { API_KEY: 'K2' }),
    queryStep({ auth: renamed('API_KEY'), apikey: null }, { API_KEY: 'K2' }),
    queryStep({ auth, apikey: 'K3' }, { api_key: 'K3', API_KEY: 'K2' }),
  ]),
  ...UNPLACED.map((options, i) => queryCase('a caller parameter goes out, shape ' + i, { api_key: 'OWN' }, [
    queryStep(options, { api_key: 'OWN' }),
    queryStep(options, { api_key: 'OWN' }),
  ])),
  // Types name this argument, so a call may pass a placeholder there.
  queryCase('a declared query argument goes out until the client has a credential', { api_key: 'OWN' }, [
    { ...queryStep({ auth: off, apikey: 'K' }, { api_key: 'OWN' }), reqdata: { apiKey: 'OWN' } },
    { ...queryStep({ auth, apikey: '' }, { api_key: 'OWN' }), reqmatch: { apiKey: 'OWN' } },
    { ...queryStep({ auth, apikey: 'K' }, { api_key: 'K' }), reqmatch: { apiKey: 'OWN' } },
    { ...queryStep({ auth: renamed('key'), apikey: 'K' }, { key: 'K' }), reqmatch: { apiKey: 'OWN' } },
  ], { args: { query: [{ name: 'apiKey', orig: 'api_key' }] } }),
  // The arguments of a GraphQL operation are variables of its body.
  queryCase('a header and a GraphQL argument of its name leave the parameter to this step', { api_key: 'OLD' }, [
    { ...queryStep({ auth, apikey: 'K' }, { api_key: 'K' }), reqmatch: { api_key: 'unrelated' } },
  ], { kind: 'graphql', args: { header: [{ name: 'api_key' }], query: [{ name: 'api_key' }] } }),
  queryCase('a credential in the caller\'s query is registered as a secret', { api_key: 'QUERY-CREDENTIAL' },
    [{ auth }, { auth: off }].map((options) =>
      ({ ...queryStep(options, { api_key: 'QUERY-CREDENTIAL' }), secret: ['x-trace', 'QUERY-CREDENTIAL'] }))),
]


// PAIR: a set whose keys share one name, sent as a query parameter and as a
// header. What the caller writes in one place concerns the key of that place.
const pairStep = (options: any, header: string, query: string, key?: string): AuthStep =>
  ({ options, headers: { accept: 'application/json', key: header }, query: { page: '2', key: query },
    ...(null == key ? {} : { reqmatch: { key } }) })
const pairCase = (name: string, header: string, query: string, steps: AuthStep[], point?: any): AuthCase =>
  ({ name, headers: { accept: 'application/json', key: header }, query: { key: query, page: '2' }, steps,
    ...(null == point ? {} : { point }) })

const PAIR_CASES: AuthCase[] = [
  pairCase('a call header leaves a parameter of its name to this step', 'OWN', 'OLD', [
    // Its one key is the call's own, so this step places none.
    pairStep({ hkey: 'H' }, 'OWN', 'OLD', 'OWN'),
    pairStep({ qkey: 'Q', hkey: 'H' }, 'OWN', 'Q', 'OWN'),
    pairStep({ hkey: 'H' }, 'OWN', 'Q', 'OWN'),
    pairStep({ qkey: 'Q', hkey: 'H' }, 'H', 'Q'),
  ], { args: { header: [{ name: 'key' }] } }),
  pairCase('a call parameter gives way to the key of its place', 'OLD', 'OWN', [
    pairStep({}, 'OLD', 'OWN', 'OWN'),
    pairStep({ hkey: 'H' }, 'H', 'OWN', 'OWN'),
    pairStep({ qkey: 'Q', hkey: 'H' }, 'H', 'Q', 'OWN'),
  ], { args: { query: [{ name: 'key' }] } }),
  // What the caller set stands in for the key the client lacks.
  pairCase('beside one key the caller\'s own of the other goes out', 'OWN-H', 'OWN-Q', [
    pairStep({}, 'OWN-H', 'OWN-Q'),
    pairStep({ hkey: 'H' }, 'H', 'OWN-Q'),
    pairStep({ qkey: 'Q' }, 'H', 'Q'),
  ]),
]

const PAIR_MODEL = `
main: kit: info: scheme: {
  qkey: { type: 'apiKey', in: 'query', name: 'key', prefix: '' }
  hkey: { type: 'apiKey', in: 'header', name: 'key', prefix: '' }
}
main: kit: info: requirement: [ [ 'qkey', 'hkey' ] ]
main: kit: config: auth: active: true
`


const AUTH_MODELS: AuthModel[] = [
  {
    name: 'cookie',
    extra: "main: kit: config: auth: { active: true, in: cookie, name: session, prefix: '' }",
    cases: COOKIE_CASES,
  },
  {
    name: 'header',
    extra: "main: kit: config: auth: { active: true, in: header, name: 'X-Api-Key', prefix: 'Bearer' }",
    cases: HEADER_CASES,
  },
  {
    name: 'query',
    extra: "main: kit: config: auth: { active: true, in: query, name: api_key, prefix: '' }",
    cases: QUERY_CASES,
  },
  {
    name: 'session',
    extra: "main: kit: config: auth: { active: true, in: header, name: 'X-Session-ID', prefix: '' }",
    cases: SESSION_CASES,
  },
  {
    name: 'pair',
    extra: PAIR_MODEL,
    cases: PAIR_CASES,
  },
]


const AUTH_PROBES: Record<string, string> = {
  node: String.raw`
const { deepStrictEqual, ok, strictEqual } = require('node:assert')
const Http = require('node:http')
const cases = require('./auth-cases.json')
const prepare = './PREPARE_AUTH'
const { prepareAuth } = require(prepare)
const { config } = require(prepare + '/../../Config')
const clean = require(prepare + '/../CleanUtility')
const { fetcher } = require(prepare + '/../FetcherUtility')
const struct = require('@voxgig/struct')

const listen = (handler) => new Promise((resolve) => {
  const server = Http.createServer(handler)
  server.listen(0, '127.0.0.1', () => resolve(server))
})

;(async () => {
  // A 302 from one origin to another, which records what reaches it.
  const seen = []
  const away = await listen((req, res) => { seen.push(req.headers); res.end('{}') })
  const home = await listen((req, res) => {
    res.writeHead(302, { location: 'http://127.0.0.1:' + away.address().port + '/away' })
    res.end()
  })
  let kept = 0
  for (const c of cases) {
    const spec = { headers: c.headers, query: c.query }
    for (const s of c.steps) {
      const ctx = { spec, point: c.point, reqmatch: s.reqmatch, reqdata: s.reqdata, config,
        cleancfg: clean.makeCleanConfig({}),
        utility: { struct, cleanAdd: clean.cleanAdd, cleanSecret: clean.cleanSecret },
        client: { options: () => s.options } }
      if (s.secret) strictEqual(clean.cleanSecret(ctx, ...s.secret), false, c.name)
      strictEqual(prepareAuth(ctx), spec, c.name)
      deepStrictEqual(spec.headers, s.headers, c.name)
      deepStrictEqual(spec.query, s.query, c.name)
      if (!s.secret) continue
      ctx.client = { _mode: 'live', options: () => ({ system: { fetch: globalThis.fetch } }) }
      seen.length = 0
      const res = await fetcher(ctx, 'http://127.0.0.1:' + home.address().port + '/home',
        { method: 'GET', headers: { ...spec.headers } })
      strictEqual(res.status, 200, c.name)
      strictEqual(seen.length, 1, c.name)
      strictEqual(seen[0].session, 'unrelated-header', c.name)
      ok(!JSON.stringify(seen[0]).includes(s.secret[1]), c.name + ': forwarded ' + JSON.stringify(seen[0]))
      strictEqual(clean.cleanSecret(ctx, ...s.secret), true, c.name)
      kept++
    }
  }
  away.close()
  home.close()
  console.log('auth-probe: ' + kept + ' call credential(s) kept from another origin')
  console.log('auth-probe: ran ' + cases.length + ' cases')
})().catch((e) => { console.error(e); process.exit(1) })
`,
  py: String.raw`
import json
import os
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from types import SimpleNamespace
from demo_sdk.config import shared_config
from demo_sdk.utility.clean import clean_add_util, clean_secret_util, make_clean_config
from demo_sdk.utility.fetcher import fetcher_util
from demo_sdk.utility.prepare_auth import prepare_auth_util

os.environ['no_proxy'] = os.environ['NO_PROXY'] = '127.0.0.1'
seen = []


class Away(BaseHTTPRequestHandler):
    def do_GET(self):
        seen.append({k.lower(): v for k, v in self.headers.items()})
        self.send_response(200)
        self.send_header('content-length', '2')
        self.end_headers()
        self.wfile.write(b'{}')

    def log_message(self, *args):
        pass


class Home(Away):
    def do_GET(self):
        self.send_response(302)
        self.send_header('location', 'http://127.0.0.1:%d/away' % away.server_port)
        self.send_header('content-length', '0')
        self.end_headers()


# A 302 from one origin to another, which records what reaches it.
away = ThreadingHTTPServer(('127.0.0.1', 0), Away)
home = ThreadingHTTPServer(('127.0.0.1', 0), Home)
for server in (away, home):
    threading.Thread(target=server.serve_forever, daemon=True).start()

with open('auth-cases.json', encoding='utf-8') as f:
    cases = json.load(f)
kept = 0
for c in cases:
    spec = SimpleNamespace(headers=c['headers'], query=c['query'])
    for s in c['steps']:
        opts = s['options']
        ctx = SimpleNamespace(op=None, spec=spec, point=c.get('point'), reqmatch=s.get('reqmatch'),
                              reqdata=s.get('reqdata'), cleancfg=make_clean_config({}),
                              config=shared_config(),
                              utility=SimpleNamespace(clean_add=clean_add_util,
                                                      clean_secret=clean_secret_util),
                              client=SimpleNamespace(options=opts))
        secret = s.get('secret')
        assert not secret or not clean_secret_util(ctx, *secret), c['name']
        result, err = prepare_auth_util(ctx)
        assert err is None and result is spec, c['name']
        assert spec.headers == s['headers'], (c['name'], spec.headers, s['headers'])
        assert spec.query == s['query'], (c['name'], spec.query, s['query'])
        if not secret:
            continue
        ctx.client = SimpleNamespace(mode='live', options={})
        del seen[:]
        res, err = fetcher_util(ctx, 'http://127.0.0.1:%d/home' % home.server_port,
                                {'method': 'GET', 'headers': dict(spec.headers)})
        assert err is None and res['status'] == 200, (c['name'], err)
        assert len(seen) == 1 and seen[0].get('session') == 'unrelated-header', (c['name'], seen)
        assert secret[1] not in json.dumps(seen[0]), (c['name'], 'forwarded', seen[0])
        assert clean_secret_util(ctx, *secret), c['name']
        kept += 1
away.shutdown()
home.shutdown()
print('auth-probe: %d call credential(s) kept from another origin' % kept)
print('auth-probe: ran %d cases' % len(cases))
`,
  rb: String.raw`
require 'json'
require_relative 'config'
require_relative 'utility/prepare_auth'
require_relative 'utility/clean'
ProbeSpec = Struct.new(:headers, :query, :path, :params)
ProbeClient = Struct.new(:options)
ProbeUtility = Struct.new(:clean_add, :clean_secret)
ProbeCtx = Struct.new(:spec, :client, :point, :reqmatch, :reqdata, :utility, :cleancfg, :config)
cases = JSON.parse(File.read('auth-cases.json', encoding: 'UTF-8'))
cases.each do |c|
  spec = ProbeSpec.new(c['headers'], c['query'])
  c['steps'].each do |s|
    ctx = ProbeCtx.new(spec, ProbeClient.new(s['options']), c['point'], s['reqmatch'], s['reqdata'],
      ProbeUtility.new(DemoUtilities::CleanAdd, DemoUtilities::CleanSecret),
      DemoUtilities::CleanSupport.make_config({}), DemoConfig.shared_config)
    secret = s['secret']
    raise "#{c['name']}: a secret before the call" if secret && DemoUtilities::CleanSecret.call(ctx, *secret)
    result, err = DemoUtilities::PrepareAuth.call(ctx)
    raise c['name'] unless err.nil? && result.equal?(spec)
    raise "#{c['name']}: #{spec.headers.inspect}" unless spec.headers == s['headers']
    raise "#{c['name']}: #{spec.query.inspect}" unless spec.query == s['query']
    raise "#{c['name']}: not a secret" if secret && !DemoUtilities::CleanSecret.call(ctx, *secret)
  end
end
puts "auth-probe: ran #{cases.length} cases"
`,
  php: String.raw`<?php
require_once __DIR__ . '/demo_sdk.php';
$cases = json_decode(file_get_contents('auth-cases.json'), true, 512, JSON_THROW_ON_ERROR);
foreach ($cases as $c) {
    $spec = new DemoSpec(['headers' => $c['headers'], 'query' => $c['query']]);
    foreach ($c['steps'] as $s) {
        $client = new class($s['options']) {
            public function __construct(public array $options) {}
        };
        $ctx = new DemoContext(['spec' => $spec, 'client' => $client, 'point' => $c['point'] ?? null,
            'reqmatch' => $s['reqmatch'] ?? null, 'reqdata' => $s['reqdata'] ?? null,
            'utility' => new DemoUtility(), 'cleancfg' => DemoClean::config([]),
            'config' => DemoConfig::shared_config()]);
        $secret = $s['secret'] ?? null;
        if (null !== $secret && DemoClean::secret($ctx, ...$secret)) {
            throw new Exception($c['name'] . ': a secret before the call');
        }
        [$result, $err] = DemoPrepareAuth::call($ctx);
        if ($err !== null || $result !== $spec || $spec->headers != $s['headers']
            || $spec->query != $s['query']) {
            throw new Exception($c['name'] . ': ' . json_encode([$spec->headers, $spec->query]));
        }
        if (null !== $secret && !DemoClean::secret($ctx, ...$secret)) {
            throw new Exception($c['name'] . ': not a secret');
        }
    }
}
echo 'auth-probe: ran ' . count($cases) . " cases\n";
`,
  perl: String.raw`
use strict;
use warnings;
use JSON::PP;
require './utility/prepare_auth.pm';
require './utility/clean.pm';
require './config.pm';
{ package AuthProbeClient; sub options { $_[0]->{opts} } }
# Read as the SDK's own runners read the corpus, booleans as a client holds them.
open my $fh, '<:encoding(UTF-8)', 'auth-cases.json' or die $!;
my $cases = Voxgig::Struct::parse_json(do { local $/; <$fh> });
my $json = JSON::PP->new->canonical;
my $config = DemoConfig::make_config();
for my $c (@$cases) {
  my $spec = { headers => $c->{headers}, query => $c->{query} };
  for my $s (@{$c->{steps}}) {
    my $client = bless { opts => $s->{options} }, 'AuthProbeClient';
    my $ctx = { spec => $spec, client => $client, point => $c->{point}, config => $config,
      reqmatch => $s->{reqmatch}, reqdata => $s->{reqdata},
      utility => \%DemoUtilities::REGISTRY, cleancfg => DemoCleanSupport::make_config({}) };
    my $secret = $s->{secret};
    die "$c->{name}: a secret before the call"
      if $secret && $DemoUtilities::REGISTRY{clean_secret}->($ctx, @$secret);
    my ($result, $err) = $DemoUtilities::REGISTRY{prepare_auth}->($ctx);
    die $c->{name} if defined $err || $result != $spec;
    die "$c->{name}: not a secret"
      if $secret && !$DemoUtilities::REGISTRY{clean_secret}->($ctx, @$secret);
    for my $bag (qw(headers query)) {
      die "$c->{name}: $bag " . $json->encode($spec->{$bag})
        unless $json->encode($spec->{$bag}) eq $json->encode($s->{$bag});
    }
  }
}
print 'auth-probe: ran ' . scalar(@$cases) . " cases\n";
`,
  go: String.raw`package sdktest

import (
  "encoding/json"
  "os"
  "reflect"
  "testing"
  sdk "GOMODULE"
)

func TestAuthProbe(t *testing.T) {
  data, err := os.ReadFile("../auth-cases.json")
  if err != nil { t.Fatal(err) }
  var cases []struct {
    Name string
    Headers map[string]any
    Query map[string]any
    Point map[string]any
    Steps []struct {
      Options map[string]any; Headers map[string]any; Query map[string]any
      Reqmatch map[string]any; Reqdata map[string]any; Secret []string
    }
  }
  if err := json.Unmarshal(data, &cases); err != nil { t.Fatal(err) }
  for _, c := range cases {
    spec := sdk.NewSpec(map[string]any{"headers": c.Headers, "query": c.Query})
    for _, s := range c.Steps {
      client := sdk.TestSDK(nil, s.Options)
      utility := client.GetUtility()
      ctx := sdk.NewContext(map[string]any{"client": client, "spec": spec,
        "point": c.Point, "reqmatch": s.Reqmatch, "reqdata": s.Reqdata}, client.GetRootCtx())
      if 2 == len(s.Secret) && utility.CleanSecret(ctx, s.Secret[0], s.Secret[1]) {
        t.Fatalf("%s: a secret before the call", c.Name)
      }
      result, err := utility.PrepareAuth(ctx)
      if err != nil || result != spec || !reflect.DeepEqual(spec.Headers, s.Headers) ||
        !reflect.DeepEqual(spec.Query, s.Query) {
        t.Fatalf("%s: %v, %v, %v", c.Name, spec.Headers, spec.Query, err)
      }
      if 2 == len(s.Secret) && !utility.CleanSecret(ctx, s.Secret[0], s.Secret[1]) {
        t.Fatalf("%s: not a secret", c.Name)
      }
    }
  }
  t.Logf("auth-probe: ran %d cases", len(cases))
}
`,
  java: String.raw`
import java.nio.file.*;
import java.util.*;
import voxgig.demosdk.core.*;
import voxgig.demosdk.utility.Json;

public class AuthProbe {
  @SuppressWarnings("unchecked")
  public static void main(String[] args) throws Exception {
    var cases = (List<Map<String, Object>>) Json.parse(Files.readString(Path.of("auth-cases.json")));
    for (var c : cases) {
      var spec = new Spec(Map.of("headers", c.get("headers"), "query", c.get("query")));
      for (var s : (List<Map<String, Object>>) c.get("steps")) {
        var client = DemoSDK.testSDK(null, (Map<String, Object>) s.get("options"));
        var ctxmap = new HashMap<String, Object>(Map.of("client", client, "spec", spec));
        ctxmap.put("point", c.get("point"));
        ctxmap.put("reqmatch", s.get("reqmatch"));
        ctxmap.put("reqdata", s.get("reqdata"));
        var ctx = new Context(ctxmap, client.getRootCtx());
        var secret = (List<Object>) s.get("secret");
        var utility = client.getUtility();
        if (secret != null && utility.cleanSecret.apply(ctx, secret.get(0), secret.get(1))) {
          throw new AssertionError(c.get("name") + ": a secret before the call");
        }
        var result = utility.prepareAuth.apply(ctx);
        if (result != spec || !spec.headers.equals(s.get("headers")) ||
            !spec.query.equals(s.get("query"))) {
          throw new AssertionError(c.get("name") + ": " + spec.headers + " " + spec.query);
        }
        if (secret != null && !utility.cleanSecret.apply(ctx, secret.get(0), secret.get(1))) {
          throw new AssertionError(c.get("name") + ": not a secret");
        }
      }
    }
    System.out.println("auth-probe: ran " + cases.size() + " cases");
  }
}
`,
  rust: String.raw`
use std::{cell::RefCell, rc::Rc};
use demo_sdk::{Context, CtxSpec, Spec, json_parse, make_config};
use demo_sdk::core::helpers::{getp, jo};
use demo_sdk::utility::clean::{clean_secret, make_clean_config};
use demo_sdk::utility::{prepare_auth::prepare_auth_util, voxgigstruct::Value};

#[test]
fn auth_probe() {
    let data = json_parse(&std::fs::read_to_string("auth-cases.json").unwrap()).unwrap();
    let Value::List(cases) = data else { panic!("expected cases") };
    for c in cases.borrow().iter() {
        let spec = Rc::new(RefCell::new(Spec::new(&jo(vec![
            ("headers", getp(c, "headers")), ("query", getp(c, "query")),
        ]))));
        let Value::List(steps) = getp(c, "steps") else { panic!("expected steps") };
        for s in steps.borrow().iter() {
            let given = |v: Value| if v.is_noval() { None } else { Some(v) };
            let ctx = Context::new(CtxSpec {
                spec: Some(spec.clone()), options: Some(getp(s, "options")), config: Some(make_config()),
                point: given(getp(c, "point")), reqmatch: given(getp(s, "reqmatch")),
                reqdata: given(getp(s, "reqdata")),
                cleancfg: Some(make_clean_config(&Value::Noval)),
                ..Default::default()
            }, None);
            let secret = match getp(s, "secret") {
                Value::List(l) => l.borrow().iter().map(|v| match v {
                    Value::Str(t) => t.clone(),
                    _ => String::new(),
                }).collect::<Vec<String>>(),
                _ => vec![],
            };
            assert!(secret.is_empty() || !clean_secret(&ctx, &secret[0], &secret[1]),
                "{:?}: a secret before the call", getp(c, "name"));
            let result = prepare_auth_util(&ctx).unwrap();
            assert!(Rc::ptr_eq(&result, &spec));
            assert_eq!(spec.borrow().headers, getp(s, "headers"), "{:?}", getp(c, "name"));
            assert_eq!(spec.borrow().query, getp(s, "query"), "{:?}", getp(c, "name"));
            assert!(secret.is_empty() || clean_secret(&ctx, &secret[0], &secret[1]),
                "{:?}: not a secret", getp(c, "name"));
        }
    }
    println!("auth-probe: ran {} cases", cases.borrow().len());
}
`,
  c: String.raw`
#include "sdk.h"
#include <stdio.h>
#include <string.h>

int main(void) {
  voxgig_value* data = voxgig_parse_json_file("auth-cases.json");
  if (!data || !voxgig_is_list(data)) return 1;
  voxgig_list* cases = voxgig_as_list(data);
  for (size_t i = 0; i < voxgig_list_len(cases); i++) {
    voxgig_value* c = voxgig_list_get(cases, i);
    Spec* spec = spec_new(cmap(2, "headers", getp(c, "headers"), "query", getp(c, "query")));
    voxgig_list* steps = voxgig_as_list(getp(c, "steps"));
    for (size_t j = 0; j < voxgig_list_len(steps); j++) {
      voxgig_value* s = voxgig_list_get(steps, j);
      CtxSpec cs = {0};
      cs.options = getp(s, "options");
      cs.config = shared_config();
      if (!v_is_noval(getp(c, "point"))) cs.point = getp(c, "point");
      if (!v_is_noval(getp(s, "reqmatch"))) cs.reqmatch = getp(s, "reqmatch");
      if (!v_is_noval(getp(s, "reqdata"))) cs.reqdata = getp(s, "reqdata");
      cs.cleancfg = clean_make_config(voxgig_new_undef());
      Context* ctx = context_new(cs, NULL);
      ctx->spec = spec;
      voxgig_value* secret = getp(s, "secret");
      const char* sname = voxgig_is_list(secret) ? voxgig_as_string(voxgig_list_get(voxgig_as_list(secret), 0)) : NULL;
      const char* svalue = voxgig_is_list(secret) ? voxgig_as_string(voxgig_list_get(voxgig_as_list(secret), 1)) : NULL;
      if (sname && clean_secret_util(ctx, sname, svalue)) {
        fprintf(stderr, "auth-probe failed: %s: a secret before the call\n", get_str(c, "name"));
        return 1;
      }
      PNError* err = NULL;
      Spec* result = prepare_auth_util(ctx, &err);
      if (err || result != spec || !voxgig_equals(spec->headers, getp(s, "headers")) ||
          !voxgig_equals(spec->query, getp(s, "query"))) {
        fprintf(stderr, "auth-probe failed: %s (step %zu)\n", get_str(c, "name"), j);
        return 1;
      }
      if (sname && !clean_secret_util(ctx, sname, svalue)) {
        fprintf(stderr, "auth-probe failed: %s: not a secret\n", get_str(c, "name"));
        return 1;
      }
    }
  }
  printf("auth-probe: ran %zu cases\n", voxgig_list_len(cases));
  fflush(stdout);
  return 0;
}
`,
  cpp: String.raw`
#include <fstream>
#include <iostream>
#include <sstream>

#include "harness.hpp"

using namespace sdk;

// Map equality in this port is order-sensitive; a bag is compared by key.
static bool same(const Value& actual, const Value& expected) {
  if (!actual.is_map() || !expected.is_map()) return actual == expected;
  if (actual.as_map()->size() != expected.as_map()->size()) return false;
  for (const auto& kv : *expected.as_map()) {
    if (!(getp(actual, kv.first) == kv.second)) return false;
  }
  return true;
}

int main() {
  std::ifstream in("auth-cases.json");
  std::stringstream text;
  text << in.rdbuf();
  Value cases = vs::parse_json(text.str());
  if (!cases.is_list()) return 1;
  size_t ran = 0;
  for (const auto& c : *cases.as_list()) {
    SpecPtr spec = std::make_shared<Spec>(vmap({
      {"headers", getp(c, "headers")}, {"query", getp(c, "query")}, {"step", Value("s")}}));
    size_t at = 0;
    for (const auto& s : *getp(c, "steps").as_list()) {
      auto client = DemoSDK::testSDK(Value::undef(), getp(s, "options"));
      UtilityPtr utility = client->getUtility();
      CtxSpec cs;
      cs.setOpname("load");
      cs.client = client.get();
      cs.utility = utility;
      cs.point = getp(c, "point");
      cs.reqmatch = getp(s, "reqmatch");
      cs.reqdata = getp(s, "reqdata");
      CtxPtr ctx = utility->makeContext(cs, client->getRootCtx());
      ctx->spec = spec;
      Value secret = getp(s, "secret");
      std::string svalue = secret.is_list() ? as_str(getp(secret, 1)) : "";
      if (secret.is_list() && util::cleanKnown(util::cleanValues(util::cleanConfig(ctx)), svalue)) {
        std::cerr << "auth-probe failed: " << as_str(getp(c, "name")) << ": a secret before the call\n";
        return 1;
      }
      SpecPtr result = utility->prepareAuth(ctx);
      if (result != spec || !same(spec->headers, getp(s, "headers")) ||
          !same(spec->query, getp(s, "query"))) {
        std::cerr << "auth-probe failed: " << as_str(getp(c, "name")) << " (step " << at << ")\n";
        return 1;
      }
      if (secret.is_list() && !util::cleanKnown(util::cleanValues(util::cleanConfig(ctx)), svalue)) {
        std::cerr << "auth-probe failed: " << as_str(getp(c, "name")) << ": not a secret\n";
        return 1;
      }
      at++;
    }
    ran++;
  }
  std::cout << "auth-probe: ran " << ran << " cases\n";
  return 0;
}
`,
  kotlin: String.raw`package voxgig.demosdk.sdktest

import java.io.File

import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.core.Spec
import voxgig.demosdk.utility.Json

class AuthProbe {

  @Suppress("UNCHECKED_CAST")
  @Test
  fun authProbe() {
    val cases = Json.parse(File("auth-cases.json").readText()) as List<Map<String, Any?>>
    for (c in cases) {
      val spec = Spec(linkedMapOf<String, Any?>("headers" to c["headers"], "query" to c["query"]))
      for (s in c["steps"] as List<Map<String, Any?>>) {
        val client = DemoSDK.testSDK(null, s["options"] as MutableMap<String, Any?>)
        val utility = client.getUtility()
        val ctxmap = linkedMapOf<String, Any?>("opname" to "load", "client" to client, "utility" to utility,
          "point" to c["point"], "reqmatch" to s["reqmatch"], "reqdata" to s["reqdata"])
        val ctx = utility.makeContext(ctxmap, client.getRootCtx())
        ctx.spec = spec
        val secret = s["secret"] as List<Any?>?
        assertTrue(secret == null || !utility.cleanSecret(ctx, secret[0], secret[1]),
          c["name"].toString() + ": a secret before the call")
        val result = utility.prepareAuth(ctx)
        assertTrue(result === spec && spec.headers == s["headers"] && spec.query == s["query"],
          c["name"].toString() + ": " + spec.headers + " " + spec.query)
        assertTrue(secret == null || utility.cleanSecret(ctx, secret[0], secret[1]),
          c["name"].toString() + ": not a secret")
      }
    }
    println("auth-probe: ran " + cases.size + " cases")
  }
}
`,
  csharp: String.raw`
using DemoSdk;
using DemoSdk.Util;
using System.Text.Json;

public static class AuthProbe
{
    static object? Value(JsonElement e) => e.ValueKind switch
    {
        JsonValueKind.Object => e.EnumerateObject().ToDictionary(p => p.Name, p => Value(p.Value)),
        JsonValueKind.Array => e.EnumerateArray().Select(Value).ToList(),
        JsonValueKind.String => e.GetString(),
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        JsonValueKind.Null => null,
        _ => throw new Exception("unexpected fixture value"),
    };

    static bool Same(Dictionary<string, object?> actual, Dictionary<string, object?> expected) =>
        actual.Count == expected.Count &&
        expected.All(p => actual.TryGetValue(p.Key, out var v) && Equals(v, p.Value));

    public static void Main()
    {
        using var fixture = JsonDocument.Parse(File.ReadAllText("auth-cases.json"));
        var cases = (List<object?>)Value(fixture.RootElement)!;
        foreach (var c in cases.Cast<Dictionary<string, object?>>())
        {
            var spec = new Spec(new() { ["headers"] = c["headers"], ["query"] = c["query"] });
            foreach (var s in ((List<object?>)c["steps"]!).Cast<Dictionary<string, object?>>())
            {
                var options = (Dictionary<string, object?>)s["options"]!;
                options.TryGetValue("apikey", out var apikey);
                var keyed = SdkOption.OPTION["apikey"] is { Active: true };
                // Construct with a valid key where the SDK takes one. A client's options are fixed at
                // construction, so the raw missing/null values reach prepareAuth through a context with
                // no option table.
                var client = new DemoSDK(keyed
                    ? new(options) { ["apikey"] = apikey is string key && "" != key ? key : "PROBE-KEY" }
                    : new(options));
                var ctx = new Context(new()
                {
                    ["client"] = client, ["spec"] = spec, ["point"] = c.GetValueOrDefault("point"),
                    ["reqmatch"] = s.GetValueOrDefault("reqmatch"), ["reqdata"] = s.GetValueOrDefault("reqdata"),
                    ["options"] = options,
                }, client.GetRootCtx()) { Optable = null };
                if (keyed && !Equals(SdkOption.Option(ctx, SdkOption.OPTION["apikey"]), apikey))
                    throw new Exception("API key fixture was not applied: " + c["name"]);
                var utility = client.GetUtility();
                var secret = s.GetValueOrDefault("secret") as List<object?>;
                if (secret != null && utility.CleanSecret(ctx, secret[0], secret[1]))
                    throw new Exception((string)c["name"]! + ": a secret before the call");
                var result = utility.PrepareAuth(ctx);
                if (!ReferenceEquals(result, spec) ||
                    !Same(spec.Headers, (Dictionary<string, object?>)s["headers"]!) ||
                    !Same(spec.Query, (Dictionary<string, object?>)s["query"]!))
                    throw new Exception((string)c["name"]!);
                if (secret != null && !utility.CleanSecret(ctx, secret[0], secret[1]))
                    throw new Exception((string)c["name"]! + ": not a secret");
            }
        }
        Console.WriteLine($"auth-probe: ran {cases.Count} cases");
    }
}
`,
}


export { AUTH_MODELS, AUTH_PROBES }
export type { AuthCase, AuthModel }
