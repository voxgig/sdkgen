

import { existsSync, readFileSync } from 'node:fs'
import Path from 'node:path'

import { transform } from 'sucrase'
import { Aontu } from 'aontu'

import { optionRecords, tableEntries } from '../dist/helpers/option'
import { schemaFile } from '../dist/helpers/shipped'


const FEATURE_DIR = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm', 'ts', 'src', 'feature')
const JS_FEATURE_DIR = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm', 'js', 'src', 'feature')
const UTILITY_DIR = Path.resolve(FEATURE_DIR, '..', 'utility')


// The defaults of the model's `clean.*` option records, restated for the sandbox
// (which has no generated Schema module); clean.test.ts pins the two equal.
const CLEAN_DEFAULTS = {
  active: true,
  keys: ['key', 'secret', 'token', 'refresh', 'password', 'passwd', 'authorization', 'cookie',
    'credential', 'signature'],
  values: [] as string[],
  mask: '[redacted]',
  hint: 0,
  min: 4,
}


let baseOption: any = null

// The OPTION table of a ts SDK generated from the base model alone: the
// generated Schema module a sandboxed template reads it from does not exist.
function schema(extra: Record<string, any> = {}): Record<string, any> {
  if (null == baseOption) {
    const path = schemaFile()
    const model = new Aontu().generate(readFileSync(path, 'utf8'), { path, errs: [] })
    baseOption = Object.fromEntries(tableEntries(optionRecords(model), [], 'ts')
      .map(({ id, ...entry }) => [id, entry]))
  }
  return { OPTION: baseOption, ...extra }
}


function optionUtility(lang: 'ts' | 'js' = 'ts'): any {
  return sandboxLoad(Path.join('ts' === lang ? UTILITY_DIR : Path.join(JS_SRC, 'utility'),
    'OptionUtility.' + lang), { '../types': {}, '../Schema': schema(), './StructUtility': struct })
}


const JS_SRC = Path.resolve(JS_FEATURE_DIR, '..')
const JS_SCHEMA = Path.join(JS_SRC, 'Schema.js')
let jsHooked = false

// A js template required directly resolves its Schema module to the base
// model's; a stand-in a test puts in the require cache stays until it deletes it.
function jsSchema(): void {
  if (jsHooked) {
    return
  }
  jsHooked = true
  const Module: any = require('node:module')
  const resolve = Module._resolveFilename
  Module._resolveFilename = function (req: string, parent: any, ...rest: any[]) {
    if (/^(\.\.\/)+Schema$/.test(req) && String(parent?.filename).startsWith(JS_SRC + Path.sep)) {
      if (null == require.cache[JS_SCHEMA]) {
        require.cache[JS_SCHEMA] = { id: JS_SCHEMA, filename: JS_SCHEMA, loaded: true,
          exports: schema({ OPTSPEC: {}, ENTITYSPEC: {} }) } as any
      }
      return JS_SCHEMA
    }
    return resolve.call(this, req, parent, ...rest)
  }
}


function cap(name: string): string {
  return name.charAt(0).toUpperCase() + name.slice(1)
}


// Transpile a template .ts to CommonJS and evaluate it in a sandbox whose
// `require` returns the shims map (plus real node_modules as a fallback). A
// shim that is an Error is thrown, as a module that cannot load would be.
function sandboxLoad(file: string, shims: Record<string, any>): any {
  const src = readFileSync(file, 'utf8')
  const js = transform(src, {
    transforms: ['typescript', 'imports'],
    filePath: file,
  }).code

  const mod: any = { exports: {} }
  const req = (p: string) => {
    for (const key of Object.keys(shims)) {
      if (p === key || p.endsWith(key)) {
        if (shims[key] instanceof Error) {
          throw shims[key]
        }
        return shims[key]
      }
    }
    // A sibling template no shim names is loaded from the tree as well.
    const sibling = Path.resolve(Path.dirname(file), p + Path.extname(file))
    if (p.startsWith('.') && existsSync(sibling)) {
      return sandboxLoad(sibling, shims)
    }
    // The generated Schema module is in no tree: unnamed, it is the base model's.
    if (p.endsWith('/Schema')) {
      return schema()
    }
    return require(p)
  }

  // eslint-disable-next-line no-new-func
  const fn = new Function('exports', 'require', 'module', '__dirname', '__filename', js)
  fn(mod.exports, req, mod, Path.dirname(file), file)
  return mod.exports
}


// The vendored struct a generated ts SDK carries; the npm peer can lag it.
const struct: any = sandboxLoad(Path.join(UTILITY_DIR, 'StructUtility.ts'), {})


// The media helpers and SDK transport a feature may import, as templated.
const media: any = sandboxLoad(Path.join(UTILITY_DIR, 'MediaUtility.ts'), {})
const fetcherUtility: any = sandboxLoad(Path.join(UTILITY_DIR, 'FetcherUtility.ts'),
  { '../types': {}, './MediaUtility': media })

const opkey: any = sandboxLoad(Path.join(UTILITY_DIR, 'OpKeyUtility.ts'), {})
const random: any = sandboxLoad(Path.join(UTILITY_DIR, 'RandomUtility.ts'), {})

const binary: any = sandboxLoad(Path.join(UTILITY_DIR, 'BinaryUtility.ts'),
  { '../types': {}, './MediaUtility': media })

const makeRequest: any = sandboxLoad(Path.join(UTILITY_DIR, 'MakeRequestUtility.ts'),
  { '../types': {}, './BinaryUtility': binary, './MediaUtility': media })

const paramUtility: any = sandboxLoad(Path.join(UTILITY_DIR, 'ParamUtility.ts'), { '../types': {} })

const transformRequest: any = sandboxLoad(Path.join(UTILITY_DIR, 'TransformRequestUtility.ts'), {
  '../types': {},
  './ParamUtility': paramUtility,
})


// The real BaseFeature template, loaded once and shared as the superclass.
let _BaseFeature: any = null
function loadBase(): any {
  if (null == _BaseFeature) {
    const file = Path.join(FEATURE_DIR, 'base', 'BaseFeature.ts')
    _BaseFeature = sandboxLoad(file, { '../../types': {} }).BaseFeature
  }
  return _BaseFeature
}


function loadFeatureModule(name: string, lang = 'ts'): any {
  const Base = loadBase()
  const file = 'js' === lang ? Path.join(JS_FEATURE_DIR, name, cap(name) + 'Feature.js')
    : Path.join(FEATURE_DIR, name, cap(name) + 'Feature.ts')
  return sandboxLoad(file, {
    '../base/BaseFeature': { BaseFeature: Base },
    '../../types': {},
    '../../ProjectNameSDK': {},

    '../../Config': { FEATURE_PLUGINS: {} },

    '../../utility/MediaUtility': media,
    '../../utility/OpKeyUtility': opkey,
    '../../utility/RandomUtility': random,
    '../../utility/BinaryUtility': binary,
    '../../utility/ParamUtility': paramUtility,
    '../../utility/FetcherUtility': fetcherUtility,
    '../../utility/MakeRequestUtility': makeRequest,
    '../../utility/TransformRequestUtility': transformRequest,

    // The GENERATED schema module, which exists only inside a real SDK: the
    // validate feature reads its per-entity specs from it. Stubbed EMPTY so
    // the structural checks construct the class, and overridden per case by
    // the behavioural tests, which supply the specs they are about.
    '../../Schema': schema({ OPTSPEC: {}, ENTITYSPEC: {} }),
    '../Schema': schema({ OPTSPEC: {}, ENTITYSPEC: {} }),
    './StructUtility': struct,

    './sekreto': {
      Sekreto: class {
        constructor(_options?: any) { }
        async try(_name: string): Promise<any> { return undefined }
      },
      envkey: (name: string) => String(name).toUpperCase(),
    },
  })
}


// Load a feature class from its shipped template by name.
function loadFeature(name: string, lang = 'ts'): any {
  return loadFeatureModule(name, lang)[cap(name) + 'Feature']
}


// A deterministic virtual clock: `now()` advances only when `sleep(ms)` is
// called, so timing-based features (retry backoff, ratelimit, timeout) can
// be tested without real delays or flakiness.
function makeClock(start = 0) {
  let t = start
  return {
    now: () => t,
    sleep: (ms: number) => { t += (ms || 0) },
    advance: (ms: number) => { t += ms },
    get time() { return t },
  }
}


// Build a transport-shaped response the pipeline understands (status,
// re-readable json body, header get/forEach iterator).
function makeResponse(status: number, data?: any, headers?: Record<string, any>): any {
  const h: Record<string, any> = {}
  for (const k of Object.keys(headers || {})) {
    h[k.toLowerCase()] = (headers as any)[k]
  }
  return {
    status,
    statusText: status < 400 ? 'OK' : 'ERR',
    body: 'not-used',
    json: async () => data,
    headers: {
      get(key: string) { return h[String(key).toLowerCase()] },
      forEach(cb: any) { Object.keys(h).forEach((k) => cb(h[k], k, this)) },
    },
  }
}


type ServerFn = (ctx: any, url: string, fetchdef: any) => any


function defaultServer(): ServerFn {
  return (_ctx: any, _url: string, fetchdef: any) => {
    const method = (fetchdef.method || 'GET').toUpperCase()
    if ('GET' === method) {
      return makeResponse(200, { ok: true, method })
    }
    return makeResponse(200, { ok: true, method, echo: fetchdef.body })
  }
}


function opInput(op: string): string {
  return ('create' === op || 'update' === op || 'patch' === op) ? 'data' : 'match'
}


function defaultMethod(op: string): string {
  if ('create' === op) return 'POST'
  if ('update' === op || 'patch' === op) return 'PATCH'
  if ('remove' === op) return 'DELETE'
  return 'GET'
}


// Construct a fake SDK client wired with the given features (in init order)
// and a mini operation pipeline. `features` is a list of
// { name, options } — the class is loaded from its template by name.
function makeClient(spec: {
  features: Array<{ name: string, options?: any }>
  server?: ServerFn
  mode?: string
  base?: string
  headers?: Record<string, any>
  options?: Record<string, any>
  derived?: { testmode?: boolean, scheme?: any, set?: any }
  lang?: 'ts' | 'js'
}) {
  const base = spec.base || 'http://api.test'
  const server: ServerFn = spec.server || defaultServer()

  // The real clean utility: every feature emits through it.
  const cleanmod = sandboxLoad(Path.join(UTILITY_DIR, 'CleanUtility.ts'), {
    '../types': {},
    '../Schema': schema({ OPTSPEC: { clean: CLEAN_DEFAULTS } }),
    './MediaUtility': sandboxLoad(Path.join(UTILITY_DIR, 'MediaUtility.ts'), {}),
  })

  // Shared utility singleton (features wrap `utility.fetcher` in init).
  const utility: any = {
    struct,
    fetcher: server,
    clean: cleanmod.clean,
    cleanAdd: cleanmod.cleanAdd,
    cleanAddCall: cleanmod.cleanAddCall,
    cleanSecret: cleanmod.cleanSecret,
  }

  const cleancfg = cleanmod.makeCleanConfig({ ...CLEAN_DEFAULTS, ...((spec.options || {}).clean || {}) })

  const client: any = {
    _mode: spec.mode || 'test',
    _features: [],
    _options: {
      base, headers: spec.headers || {}, feature: {},
      ...(spec.options || {}),
    },
    options() { return this._options },
    utility() { return utility },
  }
  // Each credential by its record, as make-options registers it.
  const credentials = Object.values(schema().OPTION)
    .filter((entry: any) => entry.active && entry.secret)
    .map((entry: any) => struct.getpath(client._options, entry.path))
  for (const raw of credentials.concat(cleanmod.cleanValues(client._options.clean?.values))) {
    cleanmod.cleanAdd({ cleancfg }, raw)
  }

  // The table make-options builds, from these options and what the test says
  // make-options derived: a context reads its options through it.
  const optmod = optionUtility()
  const derived = spec.derived || {}
  const set = null == derived.scheme ? derived.set :
    { name: derived.scheme.name, scheme: [derived.scheme], option: [], credential: [] }
  const optable = optmod.makeOptionTable(client._options, {
    featureorder: [], testmode: true === derived.testmode, set,
    allowmethod: optmod.allowSet(client._options.allow?.method),
    allowop: optmod.allowSet(client._options.allow?.op),
  })

  function makeErr(code: string, msg: string): any {
    const e: any = new Error(msg)
    e.code = code
    e.isSdkError = true
    return e
  }

  let idseq = 0
  function makeCtx(over: any): any {
    idseq++
    return {
      id: 'C' + idseq,
      client,
      utility,
      options: client._options,
      optable,
      cleancfg,
      out: {},
      ctrl: over.ctrl || {},
      meta: {},
      op: over.op,
      entity: over.entity,
      point: over.point,

      data: over.data || {},
      reqdata: over.reqdata || {},
      match: over.match || {},
      reqmatch: over.reqmatch || {},
      spec: undefined,
      response: undefined,
      result: undefined,
      shared: rootShared,
      error(code: string, m: string) { return makeErr(code, m) },
    }
  }

  const rootShared = new WeakMap()

  // Faithful hook dispatch: call each feature's method (inherited no-ops
  // included, matching the generated featureHook) and await any promises.
  async function featureHook(ctx: any, name: string) {
    const resp: any[] = []
    for (const f of client._features) {
      const fn = f[name]
      if ('function' === typeof fn) {
        const r = fn.call(f, ctx)
        if (r instanceof Promise) { resp.push(r) }
      }
    }
    if (0 < resp.length) { await Promise.all(resp) }
  }

  const rootctx = makeCtx({ op: { name: 'root', entity: '_' }, entity: undefined })

  // Instantiate + init features in the given order, then PostConstruct.
  for (const fspec of spec.features) {
    const F = loadFeature(fspec.name, spec.lang)
    const f = new F()
    const fopts = { active: true, ...(fspec.options || {}) }
    client._options.feature[f.name] = fopts
    f.init(rootctx, fopts)
    client._features.push(f)
  }

  function buildUrl(sp: any): string {
    const q = sp.query || {}
    const keys = Object.keys(q).filter((k) => null != q[k]).sort()
    const qs = keys.map((k) => encodeURIComponent(k) + '=' + encodeURIComponent(String(q[k]))).join('&')
    return sp.base + (sp.path || '') + (qs ? '?' + qs : '')
  }

  async function populateResult(ctx: any, response: any, o: any = {}) {
    const result: any = {
      ok: false, status: -1, statusText: '', headers: {},
      body: undefined, resdata: undefined, err: undefined,
    }
    ctx.result = result

    if (response instanceof Error) {
      result.err = response
      return
    }
    result.status = response.status
    result.statusText = response.statusText
    if (response.headers && response.headers.forEach) {
      response.headers.forEach((v: any, k: any) => result.headers[k] = v)
    }
    if ('function' === typeof response.json) {
      result.body = await response.json()
    }
    // What `makeResult` leaves behind, which is NOT always the body: for a
    // list it is one entity INSTANCE per record (entity.make() + .data()),
    // and a test that needs that shape supplies it directly.
    result.resdata = (undefined === o.resdata) ? result.body : o.resdata
    if (result.status >= 400) {
      result.err = makeErr('request_status', 'request: ' + result.status + ': ' + result.statusText)
    }
    else if (response.err) {
      result.err = response.err
    }
    if (null == result.err) {
      result.ok = true
    }
  }

  // Run one operation through the mini pipeline. Mirrors the generated
  // Entity*Op fragment: hook, short-circuit, make*, hook, ...
  async function op(o: {
    entity?: string
    op?: string
    method?: string
    path?: string
    query?: any
    headers?: any
    body?: any
    ctrl?: any
    resdata?: any
    data?: any
    match?: any
    reqdata?: any
    reqmatch?: any
    point?: any
  }): Promise<any> {
    const entity = o.entity || 'widget'
    const opname = o.op || 'load'
    const method = o.method || defaultMethod(opname)

    const ctx = makeCtx({
      op: { name: opname, entity, input: opInput(opname) },
      entity: { name: entity },
      ctrl: o.ctrl || {},
      data: o.data,
      match: o.match,
      reqdata: o.reqdata,
      reqmatch: o.reqmatch,
      point: o.point,
    })

    await featureHook(ctx, 'PostConstructEntity')

    try {
      // PrePoint (rbac may deny by setting ctx.out.point to an Error).
      await featureHook(ctx, 'PrePoint')
      if (ctx.out.point instanceof Error) {
        throw ctx.out.point
      }

      // PreSpec. A feature may REJECT here by assigning an Error to
      // ctx.out.spec: the real makeSpec returns it, and the Entity*Op
      // fragment then tests it with `instanceof Error`. Mirrored here, or a
      // feature that rejects at this stage would appear to do nothing.
      await featureHook(ctx, 'PreSpec')
      if (ctx.out.spec instanceof Error) {
        throw ctx.out.spec
      }
      ctx.spec = ctx.out.spec || {
        method, base, path: o.path || ('/' + entity),
        url: undefined, params: {},
        headers: { ...(spec.headers || {}), ...(o.headers || {}) },
        query: { ...(o.query || {}) },
        body: o.body, step: 'start',
      }

      // PreRequest (idempotency / clienttrack / telemetry / paging inject here).
      await featureHook(ctx, 'PreRequest')
      ctx.spec.url = buildUrl(ctx.spec)

      // makeRequest -> transport (features wrapped utility.fetcher in init).
      let response: any
      if (ctx.out.request) {
        response = ctx.out.request
      }
      else {
        const body = ctx.spec.body
        const fetchdef: any = {
          url: ctx.spec.url,
          method: ctx.spec.method,
          headers: ctx.spec.headers,
          // Serialised as makeFetchDef serialises a structured body.
          body: null == body || 'object' !== typeof body || media.isRawValue(body) ?
            body : struct.jsonify(body, { indent: 0 }),
        }
        if (null != ctx.ctrl.signal) {
          fetchdef.signal = ctx.ctrl.signal
        }
        ctx.out.fetchdef = fetchdef
        response = await utility.fetcher(ctx, fetchdef.url, fetchdef)
      }
      ctx.response = response

      await featureHook(ctx, 'PreResponse')

      await populateResult(ctx, response, o)

      // PreResult (paging / streaming read/modify result here).
      await featureHook(ctx, 'PreResult')

      await featureHook(ctx, 'PreDone')

      // done(): success returns resdata; failure throws (like makeError).
      if (ctx.result && ctx.result.ok) {
        return { ok: true, data: ctx.result.resdata, result: ctx.result, ctx }
      }
      throw (ctx.result && ctx.result.err) || ctx.error('op_failed', 'operation failed')
    }
    catch (err: any) {
      await featureHook(ctx, 'PreUnexpected')
      return { ok: false, error: err, result: ctx.result, ctx }
    }
  }

  // Fire PostConstruct once, like the generated constructor.
  const boot = featureHook(rootctx, 'PostConstruct')

  return {
    client,
    utility,
    rootctx,
    op,
    ready: async () => { await boot },
    feature: (name: string) => client._features.find((f: any) => f.name === name),
  }
}


export {
  CLEAN_DEFAULTS,
  UTILITY_DIR,
  jsSchema,
  optionUtility,
  schema,
  struct,
  sandboxLoad,
  transformRequest,
  loadFeature,
  loadFeatureModule,
  loadBase,
  makeClient,
  makeClock,
  makeResponse,
  defaultServer,
}
