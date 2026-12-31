
import { test, describe } from 'node:test'
import { ok, deepStrictEqual } from 'node:assert'

import { readFileSync } from 'node:fs'
import Path from 'node:path'

import { transform } from 'sucrase'

import { jsSchema, schema } from './featureharness'


const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')

jsSchema()


// A ts template, with its sibling imports loaded from the templates beside it.
function loadTemplate(rel: string): any {
  const file = Path.join(TM, rel)
  const js = transform(readFileSync(file, 'utf8'), {
    transforms: ['typescript', 'imports'],
    filePath: file,
  }).code

  const req = (p: string) => '../types' === p ? {} : p.endsWith('/Schema') ? schema() : p.startsWith('.') ?
    loadTemplate(Path.relative(TM, Path.resolve(Path.dirname(file), p)) + '.ts') : require(p)

  const mod: any = { exports: {} }
  const fn = new Function('exports', 'require', 'module', '__dirname', '__filename', js)
  fn(mod.exports, req, mod, Path.dirname(file), file)
  return mod.exports
}


const struct = {
  items: (o: any) => Object.entries(o ?? {}),
  getprop: (o: any, k: string) => null == o ? undefined : o[k],
}


// A call of the shared argument helper for one location, in any target's
// spelling: callArgs(ctx, 'query'), call_args($ctx, 'query'), (call-args ctx
// "query"), call_args ctx "query". prepareHeaders calls it by carriedArgs.
function callsArgs(kind: string): RegExp {
  return new RegExp('(?:call|carried)[_-]?args\\W{1,4}(?:\\$?\\w+\\W{1,4})?' + kind + '\\b', 'i')
}

function ctx(point: any, reqmatch: any) {
  return { utility: { struct }, point, reqmatch }
}


// The generated config lists path parameters as `args.params`, objects with a
// `name`, and never a flat `point.params`. Reading only the flat list, every
// target sent `GET /addresses/adr_1?id=adr_1`, which a strict server rejects,
// and the shared corpus, which pins the flat list alone, stayed green.
describe('prepareQuery', () => {

  const impls: Record<string, any> = {
    ts: loadTemplate('ts/src/utility/PrepareQueryUtility.ts').prepareQuery,
    js: require(Path.join(TM, 'js', 'src', 'utility', 'PrepareQueryUtility.js')).prepareQuery,
  }

  for (const [lang, prepareQuery] of Object.entries(impls)) {
    test(lang + ': a path parameter from args.params stays out of the query', () => {
      const point = { args: { params: [{ name: 'id', orig: 'adr_id', kind: 'param' }] } }
      deepStrictEqual(prepareQuery(ctx(point, { id: 'adr_1', limit: 2 })), { limit: 2 })
    })

    test(lang + ': the flat list of names still counts', () => {
      deepStrictEqual(prepareQuery(ctx({ params: ['a'] }, { a: 'A', b: 'B' })), { b: 'B' })
    })

    test(lang + ': an action and a null never reach the query', () => {
      const point = { args: { params: [] } }
      deepStrictEqual(prepareQuery(ctx(point, { $action: 'x', q: 1, n: null })), { q: 1 })
    })

    // The model offers Lob's caller `resource_id` for `resource_ids` and
    // `campaign_id` for `campaignId`, names the API does not declare.
    test(lang + ': a query argument goes out under its orig', () => {
      const point = { args: { query: [
        { name: 'resource_id', orig: 'resource_ids', kind: 'query' },
        { name: 'campaign_id', orig: 'campaignId', kind: 'query' },
        { name: 'limit', orig: 'limit', kind: 'query' },
      ] } }
      deepStrictEqual(
        prepareQuery(ctx(point, { resource_id: ['r1'], campaign_id: 'c1', limit: 2 })),
        { resource_ids: ['r1'], campaignId: 'c1', limit: 2 })
    })

    test(lang + ': a name the config does not declare passes through', () => {
      const point = { args: { query: [{ name: 'q', kind: 'query' }] } }
      deepStrictEqual(prepareQuery(ctx(point, { q: 1, constructor: 'c', other: 'o' })),
        { q: 1, constructor: 'c', other: 'o' })
    })

    // Novu's `idempotency-key` and Maxio's `Authorization` went out as
    // `?idempotency_key=` and `?authorization=`.
    test(lang + ': a header argument stays out of the query', () => {
      const point = { args: {
        header: [{ name: 'idempotency_key', orig: 'idempotency-key', kind: 'header' }],
        query: [{ name: 'limit', orig: 'limit', kind: 'query' }],
      } }
      deepStrictEqual(prepareQuery(ctx(point, { idempotency_key: 'k1', limit: 2 })), { limit: 2 })
    })

    test(lang + ': a cookie argument stays out of the query', () => {
      const point = { args: {
        cookie: [{ name: 'session_id', orig: 'SESSIONID', kind: 'cookie' }],
        query: [{ name: 'limit', orig: 'limit', kind: 'query' }],
      } }
      deepStrictEqual(prepareQuery(ctx(point, { session_id: 's1', limit: 2 })), { limit: 2 })
    })

    // A parameter is unique by name AND location, so a query parameter may
    // share its name with a header or cookie: then the value goes to both.
    test(lang + ': a query argument that shares a header or cookie name still goes out', () => {
      const point = { args: {
        header: [{ name: 'trace', orig: 'X-Trace', kind: 'header' }],
        cookie: [{ name: 'lang', orig: 'lang', kind: 'cookie' }],
        query: [{ name: 'lang', orig: 'lang', kind: 'query' }, { name: 'trace', orig: 'trace', kind: 'query' }],
      } }
      deepStrictEqual(prepareQuery(ctx(point, { lang: 'en', trace: 't1' })), { lang: 'en', trace: 't1' })
    })
  }


  // A template that reads only `params` is the defect, whatever the language.
  // This reads source, so it proves the shape is looked up, not that it runs.
  // Each entry is the file and the start of the function's definition.
  const TEMPLATES: Record<string, [string, string]> = {
    c: ['c/utility/prepare_query.c', 'voxgig_value* prepare_query_util('],
    clojure: ['clojure/src/sdk/core.clj', '(defn u-prepare-query'],
    cpp: ['cpp/utility/prepare_query.cpp', 'Value prepareQuery('],
    csharp: ['csharp/utility/PrepareQuery.cs', 'PrepareQueryUtil(Context ctx)'],
    elixir: ['elixir/lib/projectname/prepare_query.ex', 'def prepare_query_impl('],
    go: ['go/utility/prepare_query.go', 'func prepareQueryUtil('],
    java: ['java/utility/PrepareQuery.java', 'static Map<String, Object> prepareQuery('],
    js: ['js/src/utility/PrepareQueryUtility.js', 'function prepareQuery('],
    kotlin: ['kotlin/utility/PrepareQuery.kt', 'fun prepareQuery('],
    lua: ['lua/utility/prepare_query.lua', 'local function prepare_query_util('],
    ocaml: ['ocaml/sdk_prepare_query.ml', 'let prepare_query_util'],
    perl: ['perl/utility/prepare_query.pm', '$REGISTRY{prepare_query}'],
    php: ['php/utility/PrepareQuery.php', 'public static function call('],
    py: ['py/pkg/utility/prepare_query.py', 'def prepare_query_util('],
    rb: ['rb/utility/prepare_query.rb', 'PrepareQuery = ->'],
    rust: ['rust/utility/prepare_query.rs', 'pub fn prepare_query_util('],
    scala: ['scala/utility/Prepare.scala', 'def prepareQuery('],
    swift: ['swift/Sources/ProjectNameSDK/utility/Prepare.swift', 'func prepareQueryUtil('],
    ts: ['ts/src/utility/PrepareQueryUtility.ts', 'function prepareQuery('],
    zig: ['zig/core/utility.zig', 'pub fn prepare_query_util('],
  }

  test('every target reads args.params in its prepareQuery', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const at = src.indexOf(def)
      ok(-1 !== at, lang + ': no prepareQuery definition in ' + rel)
      if (!/\bargs\b[\s\S]{0,120}\bparams\b/.test(src.slice(at, at + 2500))) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose prepareQuery never reads args.params')
  })

  // The query name, checked the same way. Only punctuation may sit between
  // `args` and `query`, so a nearby comment cannot pass.
  test('every target keeps a header argument out of the query', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const at = src.indexOf(def)
      ok(-1 !== at, lang + ': no prepareQuery definition in ' + rel)
      if (!/\bargs\b\W{1,12}header\b/.test(src.slice(at, at + 4000))) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose prepareQuery never reads args.header')
  })

  test('every target keeps a cookie argument out of the query', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const at = src.indexOf(def)
      ok(-1 !== at, lang + ': no prepareQuery definition in ' + rel)
      if (!/\bargs\b\W{1,12}cookie\b/.test(src.slice(at, at + 4500))) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose prepareQuery never reads args.cookie')
  })

  test('every target sends a query argument under its orig', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      // C looks the name up in a helper defined just before the function.
      const at = src.indexOf('c' === lang ? 'query_wire_name(' : def)
      ok(-1 !== at, lang + ': no prepareQuery definition in ' + rel)
      const body = src.slice(at, at + 4000)
      if (!/\bargs\b\W{1,12}(?:point\W{1,4}args\W{1,4})?query\b/.test(body) ||
        !/\borig\b/.test(body)) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose prepareQuery never maps a query argument to its orig')
  })

  // A create or update has no match, so its query arguments were left in the
  // body.
  test('every target takes the declared query arguments from the call', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const at = src.indexOf(def)
      ok(-1 !== at, lang + ': no prepareQuery definition in ' + rel)
      if (!callsArgs('query').test(src.slice(at, at + 4000))) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose prepareQuery reads only the match')
  })
})


const headerStruct = {
  clone: (v: any) => JSON.parse(JSON.stringify(v)),
  getprop: (o: any, k: string) => null == o ? undefined : o[k],
  stringify: (v: any) => 'string' === typeof v ? v : JSON.stringify(v).replace(/"/g, ''),
  escurl: (s: string) => encodeURIComponent(s),
  islist: (v: any) => Array.isArray(v),
  ismap: (v: any) => null != v && 'object' === typeof v && !Array.isArray(v),
  keysof: (v: any) => Object.keys(v).sort(),
}

function hctx(point: any, reqmatch: any, reqdata: any, headers: any = {}) {
  return {
    utility: { struct: headerStruct },
    client: { options: () => ({ headers }) },
    point, reqmatch, reqdata,
  }
}


// A header parameter goes out as a header, under the definition's name,
// lowercased so the credential the auth step sets under the same name wins.
describe('prepareHeaders', () => {

  const impls: Record<string, any> = {
    ts: loadTemplate('ts/src/utility/PrepareHeadersUtility.ts').prepareHeaders,
    js: require(Path.join(TM, 'js', 'src', 'utility', 'PrepareHeadersUtility.js')).prepareHeaders,
  }

  const point = { args: { header: [
    { name: 'idempotency_key', orig: 'Idempotency-Key', kind: 'header' },
    { name: 'x_trace', orig: 'X-Trace', kind: 'header' },
    { name: 'page_size', orig: 'Page-Size', kind: 'header' },
  ] } }

  for (const [lang, prepareHeaders] of Object.entries(impls)) {
    test(lang + ': a header argument from the match goes out under its orig', () => {
      deepStrictEqual(prepareHeaders(hctx(point, { idempotency_key: 'k1', page_size: 3 }, {},
        { 'user-agent': 'sdk' })),
      { 'user-agent': 'sdk', 'idempotency-key': 'k1', 'page-size': '3' })
    })

    test(lang + ': a header argument from the data goes out too', () => {
      deepStrictEqual(prepareHeaders(hctx(point, {}, { x_trace: 't1', name: 'n' })),
        { 'x-trace': 't1' })
    })

    test(lang + ': an absent or null header argument is not sent', () => {
      deepStrictEqual(prepareHeaders(hctx(point, { idempotency_key: null }, {})), {})
    })

    test(lang + ': a header argument replaces a default of the same name in any case', () => {
      deepStrictEqual(prepareHeaders(hctx(point, { idempotency_key: 'call' }, {},
        { 'Idempotency-Key': 'default', 'user-agent': 'sdk' })),
      { 'user-agent': 'sdk', 'idempotency-key': 'call' })
    })

    // A cookie argument travels in the cookie header as name=value, after the
    // cookies the caller's headers already send.
    const cookiePoint = { args: {
      header: [{ name: 'x_trace', orig: 'X-Trace', kind: 'header' }],
      cookie: [
        { name: 'session_id', orig: 'SESSIONID', kind: 'cookie' },
        { name: 'theme', orig: 'theme', kind: 'cookie' },
        { name: 'prefs', orig: 'prefs', kind: 'cookie' },
      ],
    } }

    test(lang + ': a cookie argument goes out in the cookie header as name=value', () => {
      deepStrictEqual(prepareHeaders(hctx(cookiePoint, { session_id: 's1' }, { theme: 'dark', name: 'n' })),
        { cookie: 'SESSIONID=s1; theme=dark' })
    })

    test(lang + ': a cookie argument follows the cookies the caller sends, whatever the header case', () => {
      deepStrictEqual(prepareHeaders(hctx(cookiePoint, { session_id: 's1' }, {},
        { Cookie: 'lang=en', 'user-agent': 'sdk' })),
      { 'user-agent': 'sdk', cookie: 'lang=en; SESSIONID=s1' })
    })

    test(lang + ': an absent or null cookie argument leaves the headers alone', () => {
      deepStrictEqual(prepareHeaders(hctx(cookiePoint, { session_id: null }, {}, { Cookie: 'lang=en' })),
        { Cookie: 'lang=en' })
    })

    // The form style: a value is percent-encoded, so a space, a comma or a
    // semicolon in it cannot split or end the cookie; a list repeats the name
    // and a map sends its own keys, each pair a cookie of its own, since
    // cookie-pairs are delimited by `; ` and never by `&` (RFC 6265).
    test(lang + ': a cookie argument is form serialized and percent-encoded', () => {
      deepStrictEqual(prepareHeaders(hctx(cookiePoint, { session_id: 'a b;c,d' },
        { theme: ['dark', 'x y'], prefs: { size: 2, lang: 'en gb' } })),
      { cookie: 'SESSIONID=a%20b%3Bc%2Cd; theme=dark; theme=x%20y; lang=en%20gb; size=2' })
    })

    test(lang + ': a cookie argument replaces a cookie of the same name the caller sends', () => {
      deepStrictEqual(prepareHeaders(hctx(cookiePoint, { session_id: 's1' }, {},
        { Cookie: 'SESSIONID=old; theme=dark ;lang=en' })),
      { cookie: 'theme=dark; lang=en; SESSIONID=s1' })
    })

    // A map argument sends its own keys, so those are the names it replaces.
    test(lang + ': a map cookie argument replaces the cookies its keys name', () => {
      deepStrictEqual(prepareHeaders(hctx(cookiePoint, { session_id: 's1' },
        { prefs: { lang: 'en', size: 2 } }, { Cookie: 'lang=old; theme=dark' })),
      { cookie: 'theme=dark; SESSIONID=s1; lang=en; size=2' })
    })

    // ...and sends them percent-encoded, so that is the form it replaces.
    test(lang + ': a map cookie argument replaces a default under its encoded key', () => {
      deepStrictEqual(prepareHeaders(hctx(cookiePoint, { session_id: 's1' },
        { prefs: { 'x y': 'new' } }, { Cookie: 'x%20y=old; theme=dark' })),
      { cookie: 'theme=dark; SESSIONID=s1; x%20y=new' })
    })

    // A default is one cookie whatever its value holds: nothing inside it is
    // read, so pairs in the value are kept with it, and & is just a character.
    test(lang + ': a default cookie whose value holds pairs is kept whole', () => {
      deepStrictEqual(prepareHeaders(hctx(cookiePoint, { session_id: 's1' },
        { theme: 'dark' }, { Cookie: 'session=a=b&theme=old' })),
      { cookie: 'session=a=b&theme=old; SESSIONID=s1; theme=dark' })
    })

    test(lang + ': an opaque default cookie value keeps its ampersands', () => {
      deepStrictEqual(prepareHeaders(hctx(cookiePoint, { session_id: 's1' }, {},
        { Cookie: 'other=a&&b; theme=dark' })),
      { cookie: 'other=a&&b; theme=dark; SESSIONID=s1' })
    })

    test(lang + ': a default cookie whose value has ampersands is replaced whole', () => {
      deepStrictEqual(prepareHeaders(hctx(cookiePoint, { session_id: 's1' }, {},
        { Cookie: 'SESSIONID=a&&b; theme=dark' })),
      { cookie: 'theme=dark; SESSIONID=s1' })
    })
  }


  const droppers: Record<string, any> = {
    ts: loadTemplate('ts/src/utility/PrepareHeadersUtility.ts').dropCaller,
    js: require(Path.join(TM, 'js', 'src', 'utility', 'PrepareHeadersUtility.js')).dropCaller,
  }
  const sets = [{ scheme: [{ kind: 'apikey', auth: { in: 'cookie', name: 'session' } }] }]

  for (const [lang, dropCaller] of Object.entries(droppers)) {
    test(lang + ': a cookie header with no cookie left in it does not go out', () => {
      for (const [sent, left] of [
        [{ Cookie: 'session=OLD', accept: 'text/plain' }, { accept: 'text/plain' }],
        [{ Cookie: 'session=OLD;', cookie: 'session=OTHER' }, {}],
        [{ Cookie: 'session=OLD; theme=dark' }, { cookie: 'theme=dark' }],
        [{ Cookie: ' theme=dark;' }, { Cookie: ' theme=dark;' }],
      ]) {
        const headers = { ...sent }
        dropCaller({ ...hctx({}, {}, {}), config: { sets } }, headers, [], [])
        deepStrictEqual(headers, left, JSON.stringify(sent))
      }
    })
  }


  const TEMPLATES: Record<string, [string, string]> = {
    c: ['c/utility/prepare_headers.c', 'voxgig_value* prepare_headers_util('],
    clojure: ['clojure/src/sdk/core.clj', '(defn u-prepare-headers'],
    cpp: ['cpp/utility/prepare_headers.cpp', 'Value prepareHeaders('],
    csharp: ['csharp/utility/PrepareHeaders.cs', 'PrepareHeadersUtil(Context ctx)'],
    elixir: ['elixir/lib/projectname/prepare_headers.ex', 'def prepare_headers_impl('],
    go: ['go/utility/prepare_headers.go', 'func prepareHeadersUtil('],
    java: ['java/utility/PrepareHeaders.java', 'static Map<String, Object> prepareHeaders('],
    js: ['js/src/utility/PrepareHeadersUtility.js', 'function prepareHeaders('],
    kotlin: ['kotlin/utility/PrepareHeaders.kt', 'fun prepareHeaders('],
    lua: ['lua/utility/prepare_headers.lua', 'local function prepare_headers_util('],
    ocaml: ['ocaml/sdk_prepare_headers.ml', 'let prepare_headers_util'],
    perl: ['perl/utility/prepare_headers.pm', '$REGISTRY{prepare_headers}'],
    php: ['php/utility/PrepareHeaders.php', 'public static function call('],
    py: ['py/pkg/utility/prepare_headers.py', 'def prepare_headers_util('],
    rb: ['rb/utility/prepare_headers.rb', 'PrepareHeaders = ->'],
    rust: ['rust/utility/prepare_headers.rs', 'pub fn prepare_headers_util('],
    scala: ['scala/utility/Prepare.scala', 'def prepareHeaders('],
    swift: ['swift/Sources/ProjectNameSDK/utility/Prepare.swift', 'func prepareHeadersUtil('],
    ts: ['ts/src/utility/PrepareHeadersUtility.ts', 'function prepareHeaders('],
    zig: ['zig/core/utility.zig', 'pub fn prepare_headers_util('],
  }

  // Source, so it proves the shape is read, not that it runs: the header
  // list and its orig, read here or through the shared argument helper, and a
  // lowercased name.
  test('every target sends a header argument as a header', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const at = src.indexOf(def)
      ok(-1 !== at, lang + ': no prepareHeaders definition in ' + rel)
      const body = src.slice(at, at + 2500)
      const reads = callsArgs('header').test(body) ||
        (/\bargs\b\W{1,12}header\b/.test(body) && /\borig\b/.test(body))
      if (!reads || !/lower|downcase|\blc\b|\bfold\b/i.test(body)) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose prepareHeaders never sends a header argument')
  })

  // Source again: the cookie list is read, each argument goes through the
  // pairing helper, which percent-encodes, and the pairs go to the one that
  // joins them into the cookie header, with the separator that syntax uses.
  test('every target sends a cookie argument in the cookie header', () => {
    const read = (rel: string) => readFileSync(Path.join(TM, rel), 'utf8')
    const helpers: Record<string, string> = { lua: read('lua/core/helpers.lua') }
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = read(rel)
      const body = src.slice(src.indexOf(def)).slice(0, 6000)
      const defines = (name: RegExp, holds: RegExp, span: number) => (src + (helpers[lang] ?? ''))
        .split(name).slice(1).some((after) => holds.test(after.slice(0, span)))
      const reads = callsArgs('cookie').test(body) || /\bargs\b\W{1,12}cookie\b/.test(body)
      if (!reads || !/cookie[_-]?pair|arg_cookies/i.test(body) || !/set[_-]?cookies/i.test(body) ||
        !defines(/cookie[_-]?pair/i, /esc_?url/i, 1500) ||
        !defines(/(?:function|func?|fn|defn?|sub|void|let) (?:self\.|helpers\.)?set[_-]?cookies/i,
          /["']cookie["'][^]*?(?:["']; ["']|\(joined\()|["']; ["'][^]*?["']cookie["']/, 400)) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose prepareHeaders never sends a cookie argument')
  })

  // Source again: a default of the same name, in another case, is removed
  // before the argument is set, or both values go out for one header.
  test('every target replaces a default header whatever its case', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const body = src.slice(src.indexOf(def), src.indexOf(def) + 2500)
      if (!/[Dd]rop_?[Hh]eaders?|\bdelete\b|\bdel\b|delete_if|[Rr]emove|erase|unset|delprop|=\s*nil\b/.test(body)) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose prepareHeaders keeps a differently cased default')
  })
})


const realStruct = loadTemplate('ts/src/utility/StructUtility.ts')

const urlStruct = {
  escre: (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'),
  escurl: (v: any) => encodeURIComponent(String(v)),
  items: (o: any) => Object.entries(o ?? {}),
  join: (arr: any[], sep: string) => arr.filter((s) => 'string' === typeof s && '' !== s)
    .map((s, i, a) => (0 < i ? s.replace(/^\/+/, '') : s).replace(i < a.length - 1 ? /\/+$/ : /$^/, ''))
    .join(sep),
  islist: realStruct.islist,
  ismap: realStruct.ismap,
  getpath: realStruct.getpath,
}

const realJoin = realStruct.join

function uctx(orig: string, spec: any) {
  return {
    utility: { struct: urlStruct },
    point: { orig },
    spec: { base: 'https://api.test', prefix: '', suffix: '', params: {}, query: {}, ...spec },
    result: {},
    error: (code: string) => new Error(code),
  }
}


// PokeAPI declares every route with a trailing slash, as a Django REST server
// does, and redirects or refuses one without it.
describe('makeUrl', () => {

  const impls: Record<string, any> = {
    ts: loadTemplate('ts/src/utility/MakeUrlUtility.ts').makeUrl,
    js: require(Path.join(TM, 'js', 'src', 'utility', 'MakeUrlUtility.js')).makeUrl,
  }

  for (const [lang, makeUrl] of Object.entries(impls)) {
    test(lang + ': a trailing slash the definition declares is kept', () => {
      const url = makeUrl(uctx('/api/v2/ability/{id}/',
        { path: 'api/v2/ability/{id}', params: { id: 1 } }))
      deepStrictEqual(url, 'https://api.test/api/v2/ability/1/')
    })

    test(lang + ': a route without one gains none', () => {
      deepStrictEqual(makeUrl(uctx('/pets/{id}', { path: 'pets/{id}', params: { id: 'p1' } })),
        'https://api.test/pets/p1')
    })

    test(lang + ': a parameter the route names twice goes in both places', () => {
      const c = uctx('/teams/{id}/leads/{id}', { path: 'teams/{id}/leads/{id}', params: { id: 't 1' } })
      deepStrictEqual(makeUrl(c), 'https://api.test/teams/t%201/leads/t%201')
    })

    test(lang + ': a suffix wins over the slash', () => {
      deepStrictEqual(makeUrl(uctx('/pets/', { path: 'pets', suffix: '.json' })),
        'https://api.test/pets/.json')
    })

    test(lang + ': the query follows the path, each name and value escaped', () => {
      const c = uctx('/pets/{id}', { path: 'pets/{id}', params: { id: 'p 1' },
        query: { limit: 2, 'a b': 'x&y', skip: null } })
      deepStrictEqual(makeUrl(c), 'https://api.test/pets/p%201?limit=2&a%20b=x%26y')
      deepStrictEqual(c.result, { resmatch: { id: 'p 1', limit: 2, 'a b': 'x&y' } })
    })

    test(lang + ': a list or map query value goes out as its style and explode say', () => {
      const c = {
        ...uctx('/pets', { path: 'pets', query: {
          filter: { a: 'x', b: 'y' }, ids: ['1', '2'], include: ['a', 'b'], meta: { team: 'r&d' },
          none: [], pipes: ['p', 'q'], 'tag-list': ['t'],
        } }),
        point: { orig: '/pets', args: { query: [
          { name: 'filter', orig: 'filter', style: 'deepObject' },
          { name: 'ids', orig: 'ids', explode: false },
          { name: 'pipes', orig: 'pipes', style: 'pipeDelimited' },
          { name: 'tag_list', orig: 'tag-list', explode: false },
        ] } },
      }
      deepStrictEqual(makeUrl(c), 'https://api.test/pets?filter%5Ba%5D=x&filter%5Bb%5D=y' +
        '&ids=1,2&include=a&include=b&team=r%26d&pipes=p%7Cq&tag-list=t')
      deepStrictEqual((c.result as any).resmatch.ids, ['1', '2'])
    })

    test(lang + ': a declared trailing slash comes before the query', () => {
      deepStrictEqual(makeUrl(uctx('/ability/', { path: 'ability', query: { limit: 5 } })),
        'https://api.test/ability/?limit=5')
    })

    // luasocket takes everything up to the first / as the host, so a query
    // straight after the host was sent as part of it.
    test(lang + ': a route at the server root takes the path /', () => {
      deepStrictEqual(makeUrl(uctx('', { path: '', query: { name: 'michael' } })),
        'https://api.test/?name=michael')
      deepStrictEqual(makeUrl(uctx('', { path: '' })), 'https://api.test/')
      deepStrictEqual(makeUrl(uctx('/', { path: '' })), 'https://api.test/')
      deepStrictEqual(makeUrl(uctx('', { base: 'https://api.test/v1', path: '', query: { a: 1 } })),
        'https://api.test/v1?a=1')
      deepStrictEqual(makeUrl(uctx('', { base: 'base-', path: '' })), 'base-')
    })

    // direct() has no point, so only its own path can say so, and struct's
    // join drops the slash: that join, not a stand-in, builds this URL.
    test(lang + ': a trailing slash a direct() path ends with is kept', () => {
      const direct = (path: string, spec: any = {}) => makeUrl({
        ...uctx('', { path, params: { id: 391 }, ...spec }), point: undefined,
        utility: { struct: { ...urlStruct, join: realJoin } },
      })
      deepStrictEqual(direct('api/law_draft_api/{id}/'), 'https://api.test/api/law_draft_api/391/')
      deepStrictEqual(direct('api/law_draft_api/{id}'), 'https://api.test/api/law_draft_api/391')
      deepStrictEqual(direct('/lobby_group/', { query: { page: 2 } }),
        'https://api.test/lobby_group/?page=2')
      deepStrictEqual(direct('lobby_group/', { suffix: '.json' }), 'https://api.test/lobby_group/.json')
    })

    // With no origin in the base, a path that starts with // names a host.
    test(lang + ': a followed link is sent as written, and names no host', () => {
      const followed = (base: string, path: string) => makeUrl({
        ...uctx('/items/', { base, path, followed: true, query: { page: 2 } }),
        utility: { struct: { ...urlStruct, join: realJoin } },
      })
      deepStrictEqual(followed('https://api.test', '/v1//items'), 'https://api.test/v1//items?page=2')
      deepStrictEqual(followed('https://api.test', '//other.test/items'),
        'https://api.test//other.test/items?page=2')
      deepStrictEqual(followed('', '//other.test/items'), '/other.test/items?page=2')
      deepStrictEqual(followed('', '///other.test/items'), '/other.test/items?page=2')
      deepStrictEqual(followed('', '/v1//items'), '/v1//items?page=2')
    })

    // struct's join merges the // a query may hold, so that join builds these URLs.
    test(lang + ': the parameters follow the query a path holds, and its fragment ends the URL', () => {
      const direct = (path: string, spec: any = {}) => makeUrl({
        ...uctx('', { path, params: { id: 'u 1' }, ...spec }), point: undefined,
        utility: { struct: { ...urlStruct, join: realJoin } },
      })
      deepStrictEqual(direct('/x?page=2'), 'https://api.test/x?page=2')
      deepStrictEqual(direct('/x?page=2', { query: { size: 5 } }), 'https://api.test/x?page=2&size=5')
      deepStrictEqual(direct('/x?page=2#top', { query: { size: 5 } }), 'https://api.test/x?page=2&size=5#top')
      deepStrictEqual(direct('/x#top', { query: { size: 5 } }), 'https://api.test/x?size=5#top')
      deepStrictEqual(direct('/x?', { query: { size: 5 } }), 'https://api.test/x?size=5')
      deepStrictEqual(direct('/x?page=2&', { query: { size: 5 } }), 'https://api.test/x?page=2&size=5')
      deepStrictEqual(direct('/x?next=https://a/b'), 'https://api.test/x?next=https://a/b')
      deepStrictEqual(direct('/x/?page=2', { prefix: '/v1/' }), 'https://api.test/v1/x/?page=2')
      deepStrictEqual(direct('?page=2', { base: 'https://api.test/v1' }), 'https://api.test/v1?page=2')
      deepStrictEqual(direct('/x/{id}?user={id}'), 'https://api.test/x/u%201?user=u%201')
      for (const path of ['/x?user={name}', '/x#{name}']) {
        const url = direct(path)
        ok(url instanceof Error, lang + ': ' + path + ' made ' + url)
        deepStrictEqual(url.message, 'url_param_missing')
      }
    })

    test(lang + ': a credential the query holds is not recorded as the match', () => {
      const c = uctx('/x', { path: 'x?page=2', query: { api_key: 'KEY01', size: 5 }, authquery: ['api_key'] })
      deepStrictEqual(makeUrl(c), 'https://api.test/x?page=2&api_key=KEY01&size=5')
      deepStrictEqual(c.result, { resmatch: { size: 5 } })
    })

    // A URL resolver removes a dot segment, and `..` the segment before it too.
    test(lang + ': a path parameter that is a dot segment is refused', () => {
      for (const id of ['.', '..']) {
        const url = makeUrl(uctx('/notes/{id}', { path: 'notes/{id}', params: { id } }))
        ok(url instanceof Error, lang + ': ' + JSON.stringify(id) + ' made ' + url)
        deepStrictEqual(url.message, 'url_param_invalid')
      }
      for (const id of ['...', '.a', 'a..b']) {
        deepStrictEqual(makeUrl(uctx('/notes/{id}', { path: 'notes/{id}', params: { id } })),
          'https://api.test/notes/' + id)
      }
    })

    // A GraphQL call sends its arguments as variables, and a client's params option may
    // hold one that this route does not take.
    test(lang + ': a parameter that the route does not hold may be a dot', () => {
      for (const id of ['.', '..']) {
        deepStrictEqual(makeUrl(uctx('/graphql', { path: 'graphql', params: { id } })), 'https://api.test/graphql')
        deepStrictEqual(makeUrl(uctx('/x', { path: 'x?q={id}', params: { id } })), 'https://api.test/x?q=' + id)
      }
    })
  }


  const TEMPLATES: Record<string, [string, string]> = {
    c: ['c/utility/make_url.c', 'char* make_url_util('],
    clojure: ['clojure/src/sdk/core.clj', '(defn u-make-url'],
    cpp: ['cpp/utility/make_url.cpp', 'std::string makeUrl('],
    csharp: ['csharp/utility/MakeUrl.cs', 'MakeUrlUtil(Context ctx)'],
    elixir: ['elixir/lib/projectname/make_url.ex', 'def make_url_impl('],
    go: ['go/utility/make_url.go', 'func makeUrlUtil('],
    java: ['java/utility/MakeUrl.java', 'static String makeUrl('],
    js: ['js/src/utility/MakeUrlUtility.js', 'function makeUrl('],
    kotlin: ['kotlin/utility/MakeUrl.kt', 'fun makeUrl('],
    lua: ['lua/utility/make_url.lua', 'local function make_url_util('],
    ocaml: ['ocaml/sdk_make_url.ml', 'let make_url_util'],
    perl: ['perl/utility/make_url.pm', '$REGISTRY{make_url}'],
    php: ['php/utility/MakeUrl.php', 'public static function call('],
    py: ['py/pkg/utility/make_url.py', 'def make_url_util('],
    rb: ['rb/utility/make_url.rb', 'MakeUrl = ->'],
    rust: ['rust/utility/make_url.rs', 'pub fn make_url_util('],
    scala: ['scala/utility/Make.scala', 'def makeUrl('],
    swift: ['swift/Sources/ProjectNameSDK/utility/Make.swift', 'func makeUrlUtil('],
    ts: ['ts/src/utility/MakeUrlUtility.ts', 'function makeUrl('],
    zig: ['zig/core/utility.zig', 'pub fn make_url_util('],
  }

  // Source, so it proves the check is there, not that it runs: the point's
  // orig and a test of its last character.
  test('every target keeps a trailing slash the definition declares', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const at = src.indexOf(def)
      ok(-1 !== at, lang + ': no makeUrl definition in ' + rel)
      const body = src.slice(at, at + 2000)
      if (!/\borig\b/.test(body) ||
        !/[Ee]nds?[-_]?[Ww]ith|[Hh]asSuffix|sub\(-1\)|ends_slash|back\(\)|\/\\z|olen - 1/.test(body)) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose makeUrl drops a trailing slash')
  })

  // direct() has no point: the spec's own path is read beside the orig.
  test('every target keeps a trailing slash a direct() path ends with', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const body = src.slice(src.indexOf(def), src.indexOf(def) + 2500)
      const from = body.indexOf('query as the host.')
      const rule = -1 === from ? '' : body.slice(from, body.indexOf('://', from))
      if (!/\borig\b/.test(rule) || !/route/i.test(rule)) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose makeUrl drops the slash a direct() path ends with')
  })

  // The join merges the // a query may hold, and the slash rule reads the
  // route: both come after the path is parted. The pipeline suites run it.
  test('every target parts a path at its query before it joins the route', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const body = src.slice(src.indexOf(def), src.indexOf(def) + 2500)
      const part = body.search(/part[-_]?url/i)
      if (-1 === part || body.search(/["']:\/\/["']/) < part) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose makeUrl takes a query for part of the route')
  })

  // One fleet SDK sent DELETE /permission/{id} for a call that never named an
  // id, and raised nothing.
  test('every target refuses a URL with a placeholder left in it', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const at = src.indexOf(def)
      ok(-1 !== at, lang + ': no makeUrl definition in ' + rel)
      if (!src.slice(at, at + 6000).includes('url_param_missing')) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose makeUrl sends an unfilled placeholder')
  })

  // The generated probe lane runs it; this names the target that drops it.
  test('every target refuses a path parameter that is a dot segment', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const at = src.indexOf(def)
      ok(-1 !== at, lang + ': no makeUrl definition in ' + rel)
      if (!src.slice(at, at + 6000).includes('url_param_invalid')) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose makeUrl sends a dot segment')
  })

  // A server variable the options leave in the base is not a path parameter,
  // so the scan reads the route after the base, trimmed of trailing slashes.
  test('every target scans only the route after the base', () => {
    const TRIM = /\/\+\$|\/\+\\z|rstrip|rtrim|TrimRight|TrimEnd|trimEnd|trim_end_matches|trim_trailing|pop_back|removeLast|blen--|blen -= 1|ends_slash/
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const body = src.slice(src.indexOf(def), src.indexOf(def) + 5000)
      const from = body.indexOf('left in the route')
      const guard = -1 === from ? '' : body.slice(from, body.indexOf('url_param_missing', from))
      if (!/base/i.test(guard) || !TRIM.test(guard)) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose guard reads the base as part of the route')
  })

  // Source again: the spec's query, and the separator that starts it, which one
  // target takes from a helper.
  test('every target appends the query', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const at = src.indexOf(def)
      ok(-1 !== at, lang + ': no makeUrl definition in ' + rel)
      const body = src.slice(at, at + 5000)
      if (!/query/i.test(body) || !/["']\?["']|\(query-join /.test(body)) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose makeUrl drops the query')
  })

  // Source again: the scheme separator is found, and the rest of the URL is
  // searched for a path, query or fragment.
  test('every target gives a URL at the server root the path /', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(TEMPLATES)) {
      const src = readFileSync(Path.join(TM, rel), 'utf8')
      const body = src.slice(src.indexOf(def), src.indexOf(def) + 2500)
      const at = body.search(/["']:\/\/["']/)
      const scan = -1 === at ? '' : body.slice(at + 4, at + 300)
      if (!scan.includes('?') || !scan.includes('#')) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose makeUrl sends a host with no path')
  })
})


// The rule every target's prepareQuery, prepareHeaders and transformRequest
// share: a query or header argument comes from the call itself.
describe('callArgs', () => {

  const HELPERS: Record<string, [string, string]> = {
    c: ['c/utility/param.c', 'voxgig_value* call_args('],
    clojure: ['clojure/src/sdk/core.clj', '(defn- call-args '],
    cpp: ['cpp/utility/param.cpp', 'std::vector<CallArg> callArgs('],
    csharp: ['csharp/utility/Param.cs', 'CallArgs(Context ctx, string kind)'],
    elixir: ['elixir/lib/projectname/param.ex', 'def call_args('],
    go: ['go/utility/param.go', 'func callArgs('],
    java: ['java/utility/Param.java', 'static List<CallArg> callArgs('],
    js: ['js/src/utility/ParamUtility.js', 'function callArgs('],
    kotlin: ['kotlin/utility/Param.kt', 'internal fun callArgs('],
    lua: ['lua/core/helpers.lua', 'function helpers.call_args('],
    ocaml: ['ocaml/sdk_param.ml', 'let call_args '],
    perl: ['perl/utility/param.pm', 'sub call_args'],
    php: ['php/utility/Param.php', 'public static function callArgs('],
    py: ['py/pkg/utility/param.py', 'def call_args('],
    rb: ['rb/utility/param.rb', 'def self.call_args('],
    rust: ['rust/utility/param.rs', 'pub fn call_args('],
    scala: ['scala/utility/Misc.scala', 'def callArgs('],
    swift: ['swift/Sources/ProjectNameSDK/utility/Prepare.swift', 'func callArgs('],
    ts: ['ts/src/utility/ParamUtility.ts', 'function callArgs('],
    zig: ['zig/core/utility.zig', 'fn call_args('],
  }

  // A read of the entity's stored match or data, in each target's spelling.
  const stored = (match: string, data: string) => new RegExp(
    `ctx(?:\\?\\.|\\.|->)\\{?(?:c_)?(?:${match})\\b|getprop\\(ctx, "${data}"\\)|oget ctx :${data}\\b`)
  const MATCH = stored('match|Match|mtch|matchData', 'match')
  const DATA = stored('data|Data', 'data')
  const THROUGH = /transfer|through[_-]?handle/i

  function helperBody(rel: string, def: string): string {
    const src = readFileSync(Path.join(TM, rel), 'utf8')
    const at = src.indexOf(def)
    ok(-1 !== at, 'no argument helper definition in ' + rel)
    return src.slice(at, at + 1200)
  }

  test('every target reads a declared argument, its orig, and the call', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(HELPERS)) {
      const body = helperBody(rel, def)
      if (!/\b(?:declared[_-]?)?args\b/i.test(body) || !/\borig\b/.test(body) ||
        !/reqmatch/i.test(body) || !/reqdata/i.test(body)) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose argument helper misses part of the rule')
  })

  // An idempotency key or a query flag stored on the entity would be replayed
  // on its next call. Only a binary handle, whose calls take no argument, reads
  // the match.
  test('every target takes one from the entity\'s match for a handle\'s call alone', () => {
    const missing: string[] = []
    for (const [lang, [rel, def]] of Object.entries(HELPERS)) {
      const body = helperBody(rel, def)
      const held = readFileSync(Path.join(TM, rel), 'utf8').split(/held[_-]?arg\b/i).slice(1)
        .map((after) => after.slice(0, 900).split(THROUGH))
      if (MATCH.test(body.split(THROUGH)[0]) || DATA.test(body) ||
        !held.some(([before, ...after]) => !MATCH.test(before) && MATCH.test(after.join(' ')))) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [], 'targets whose argument helper reads the entity for another call, or for none')
  })
})
