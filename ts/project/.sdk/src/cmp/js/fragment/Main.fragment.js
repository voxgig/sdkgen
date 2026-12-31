
const { inspect } = require('node:util')

const { config } = require('./Config')
const { Utility } = require('./utility/Utility')
const { bodyError, hasBody, noBody } = require('./utility/ResultBodyUtility')
const { graphqlErrorCode } = require('./utility/GraphqlUtility')
const { headerValue, isBinaryResponse, isEventStream, parseText } = require('./utility/MediaUtility')
const { abortError } = require('./utility/MakeRequestUtility')
const { cancelBody } = require('./utility/TransferUtility')
const { DERIVED, OPTION, allows, featureOption, featurePath, option } = require('./utility/OptionUtility')
const { directParams } = require('./utility/ParamUtility')
const { directArgs } = require('./utility/PlainUtility')
const { directCtrl } = require('./utility/PrepareHeadersUtility')
const { BinarySource, binary, makeBinary } = require('./utility/BinaryUtility')
const { bareGuard } = require('./utility/OriginUtility')
const { ownCopy } = require('./utility/RingUtility')
const { ProjectNameEntityBase } = require('./ProjectNameEntityBase')


const { BaseFeature } = require('./feature/base/BaseFeature')
// #SecretsImport


const stdutil = new Utility()


class ProjectNameSDK {
  _mode = 'live'
  _options
  _utility = new Utility()
  _features
  _rootctx
  // #SecretsField

  // Builds the file sources a binary field or a raw body takes.
  binary = makeBinary(this)

  constructor(options) {

    this._rootctx = this._utility.makeContext({
      client: this,
      utility: this._utility,
      config,
      options,
      shared: new WeakMap()
    })

    this._options = this._utility.makeOptions(this._rootctx)

    // Each can hold a credential; feature state a resolved or refreshed one.
    // toJSON and inspect already leave them out; a spread or a structured
    // logger walking own properties must too.
    for (const key of ['_options', '_rootctx', '_features']) {
      Object.defineProperty(this, key, {
        value: this[key], enumerable: false, writable: true, configurable: true
      })
    }

    const rootctx = this._rootctx

    if (true === featureOption(rootctx, 'test', 'active')) {
      this._mode = 'test'
    }

    this._rootctx.options = this._options

    this._features = []

    const featureAdd = this._utility.featureAdd
    const featureInit = this._utility.featureInit

    // Add features in the resolved order (makeOptions puts an explicit
    // array order first, else defaults to test-first). Ordering matters:
    // the `test` feature installs the base mock transport and the features
    // whose model declares `transport: 'wrap'` wrap whatever is current,
    // so `test` must be added before them to sit at the base of the chain.
    const extend = option(rootctx, OPTION.extend) || []

    const featureorder = option(rootctx, DERIVED.featureorder) || []
    const placed = new Set()
    for (const fname of featureorder) {
      if (featureOption(rootctx, fname, 'active')) {
        // An active name with no generated class is legal when an
        // extend-supplied instance carries that name (station's adopt
        // path): the instance takes the slot the order gives its name.
        const carried = this._rootctx.config.hasFeature(fname) ? undefined :
          extend.find((f) => fname === f.name)
        if (null != carried) {
          placed.add(carried)
          featureAdd(this._rootctx, carried)
          continue
        }
        featureAdd(this._rootctx, this._rootctx.config.makeFeature(fname))
      }
    }

    // An extend feature is active by its option, else by its own flag.
    for (let f of extend) {
      const fa = featureOption(rootctx, f.name, 'active')
      if (!placed.has(f) && (true === fa || (null == fa && true === f.active))) {
        featureAdd(this._rootctx, f)
      }
    }

    // Base features init first, then the check of a bare request wraps their
    // transport, then signers, wherever they sit in the order, then the rest.
    const role = (f) => this._rootctx.config.feature[f.name]?.transport
    const rest = this._features.filter((f) => 'sign' !== role(f))
    const at = rest.map(role).lastIndexOf('base') + 1
    const signers = this._features.filter((f) => 'sign' === role(f))
    for (let f of rest.slice(0, at)) {
      featureInit(this._rootctx, f)
    }
    this._utility.fetcher = bareGuard(this._utility.fetcher)
    for (let f of [...signers, ...rest.slice(at)]) {
      featureInit(this._rootctx, f)
    }

    const featureHook = this._utility.featureHook
    featureHook(this._rootctx, 'PostConstruct')
  }


  options() {
    return this._utility.struct.clone(this._options)
  }


  utility() {
    return this._utility.struct.clone(this._utility)
  }

  // #SecretsAccessor


  async prepare(fetchargs) {
    const utility = this._utility
    const struct = utility.struct
    const clone = struct.clone

    const {
      makeContext,
      makeFetchDef,
      prepareHeaders,
      prepareAuth,
    } = utility

    fetchargs = directArgs(fetchargs)

    let ctx = makeContext({
      opname: 'prepare',
      ctrl: directCtrl(fetchargs),
    }, this._rootctx)
    if (fetchargs instanceof Error) {
      return ctx.error('request_args_invalid', fetchargs.message)
    }
    ctx.out.direct = { query: fetchargs.query, path: fetchargs.path }

    const method = String(fetchargs.method || 'GET').toUpperCase()

    if (!allows(option(ctx, DERIVED.allowmethod), method)) {
      return ctx.error('spec_method_allow', 'Method "' + method +
        '" not allowed by SDK option ' + OPTION['allow.method'].path + ' value: "' +
        option(ctx, OPTION['allow.method']) + '"')
    }

    // Build spec directly from SDK options + user-provided fetch args.
    const spec = {
      base: option(ctx, OPTION.base),
      prefix: option(ctx, OPTION['path.prefix']),
      suffix: option(ctx, OPTION['path.suffix']),
      path: fetchargs.path,
      method,
      params: directParams(ctx, fetchargs.path, fetchargs.params),
      query: { ...fetchargs.query },
      headers: prepareHeaders(ctx),
      body: fetchargs.body,
      step: 'start',
    }

    ctx.spec = spec

    // A raw request has no point to declare its response type, so it asks
    // for the JSON it reads: an API that negotiates on Accept otherwise
    // answers in its own default format. A caller's own accept wins.
    if (!Object.keys(spec.headers).some((key) => 'accept' === key.toLowerCase())) {
      spec.headers.accept = 'application/json'
    }

    // #SecretsResolve

    // Apply SDK auth (apikey, auth prefix, etc.)
    const authResult = prepareAuth(ctx)
    if (authResult instanceof Error) {
      return authResult
    }

    return makeFetchDef(ctx)
  }


  // Raw endpoint access is operator-controllable, like every entity op.
  // Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
  // either one reaches the same endpoint.
  async direct(fetchargs) {
    if (!allows(option(this._rootctx, DERIVED.allowop), 'direct')) {
      return {
        ok: false,
        err: new Error('ProjectNameSDK: direct: operation not allowed by' +
          ' SDK option ' + OPTION['allow.op'].path + ' value: "' +
          option(this._rootctx, OPTION['allow.op']) + '"'),
      }
    }

    return this._rawRequest(fetchargs)
  }


  // Ungated request path shared by direct() and graphql(), each of which
  // checks its own allow.op token first. Private, rather than a flag on
  // fetchargs: a caller-supplied marker would let anyone opt straight back
  // out of the gate by passing it.
  async _rawRequest(fetchargs) {
    const utility = this._utility

    const fetcher = utility.fetcher
    const makeContext = utility.makeContext

    fetchargs = directArgs(fetchargs)
    const fetchdef = await this.prepare(fetchargs)
    if (fetchdef instanceof Error) {
      return { ok: false, err: utility.clean(this._rootctx, fetchdef) }
    }

    let ctx = makeContext({
      opname: 'direct',
      ctrl: directCtrl(fetchargs),
    }, this._rootctx)
    ctx.out.direct = { query: fetchargs.query, path: fetchargs.path }

    try {
      if (true === fetchdef.signal?.aborted) {
        throw fetchdef.signal.reason
      }

      const fetched = await fetcher(ctx, fetchdef.url, fetchdef)

      if (null == fetched) {
        return { ok: false, err: ctx.error('direct_no_response', 'response: undefined') }
      }
      else if (fetched instanceof Error) {
        return { ok: false, err: utility.clean(ctx, abortError(ctx, fetched)) }
      }

      const status = fetched.status

      // No body responses (204 No Content, 304 Not Modified) and explicit
      // zero content-length must skip JSON parsing — fetched.json() would
      // throw `Unexpected end of JSON input` on an empty body.
      const headers = fetched.headers
      const empty = noBody(status, headers)
      const events = isEventStream(status, headers)

      const raw = fetched
      let json = undefined
      let text = empty ? '' : undefined
      let err = undefined
      if (!empty) {
        try {
          if ('function' === typeof raw.text) {
            text = await raw.text()
            json = '' === text.trim() ? undefined : parseText(raw, text)
          }
          else if (hasBody(raw)) {
            json = 'function' === typeof fetched.json ? await fetched.json() : fetched.json
          }
        }
        catch (parseErr) {
          if (true === fetchdef.signal?.aborted && 'SyntaxError' !== parseErr?.name) {
            throw parseErr
          }
          text = text ?? parseErr?.text
          err = events && null != text ? undefined : bodyError(ctx, {
            status, headers, text, sent: fetchdef.headers,
            failed: 200 <= status && status < 300 ? undefined :
              ctx.error('request_status', 'request: ' + status + ': ' + fetched.statusText),
          }, parseErr)
        }
      }

      const unreadBody = empty || ('function' !== typeof raw.text &&
        ('function' !== typeof raw.json || !hasBody(raw)))
      if (unreadBody) {
        await cancelBody(raw)
      }

      // Bytes are not text: decoding them would invent characters.
      const verbatim = 'string' === typeof text &&
        !isBinaryResponse(undefined, headerValue(headers, 'content-type'))

      if (null != err) {
        err.status = status
      }

      return {
        ok: null == err && status >= 200 && status < 300,
        status,
        headers: fetched.headers,
        data: events && null == json ? text : json,
        ...(verbatim ? { text } : {}),
        ...(null == err ? {} : { err: utility.clean(ctx, err) }),
      }
    }
    catch (err) {
      return { ok: false, err: utility.clean(ctx, abortError(ctx, err)) }
    }
  }



  // Raw GraphQL access: the pressure valve that makes the generated
  // surface's deliberate omissions (per-call selection sets, typed filter
  // builders, batching, subscriptions) livable — the whole schema stays
  // reachable.
  //
  // Thin wrapper over the same prepare/fetch path `direct` uses, with the
  // one thing raw `direct` cannot do for GraphQL: a GraphQL failure rides
  // HTTP 200 as a top-level `errors` array, so status alone would report a
  // failed query as ok.
  //
  // NOTE: like `direct`, this bypasses the feature pipeline: no feature
  // hook runs on this path.
  async graphql(query, variables, ctrl) {
    if (!allows(option(this._rootctx, DERIVED.allowop), 'graphql')) {
      return {
        ok: false,
        err: new Error('ProjectNameSDK: graphql: operation not allowed by' +
          ' SDK option ' + OPTION['allow.op'].path + ' value: "' +
          option(this._rootctx, OPTION['allow.op']) + '"'),
      }
    }

    const res = await this._rawRequest({
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: { query, variables: variables || {} },
      ctrl,
    })

    // Errors are read BEFORE any status check: a GraphQL parse or validation
    // failure comes back as HTTP 400 carrying the standard { errors: [...] }
    // body, and the raw path represents a non-2xx as { ok: false } with no
    // err — so returning early on status would discard the server's own
    // diagnostics, which are the only useful part of that response.
    const errors = null == res.data ? undefined : res.data.errors

    if (null != errors && Array.isArray(errors) && 0 < errors.length) {
      const err = this._rootctx.error(graphqlErrorCode(errors[0]),
        'ProjectNameSDK: graphql: ' + (errors[0]?.message || 'graphql error'))
      err.status = res.status
      this._utility.clean(this._rootctx, err)
      err.graphql = errors
      return {
        ok: false, status: res.status, headers: res.headers, err, data: res.data, graphql: errors,
        ...(null == res.text ? {} : { text: res.text }),
      }
    }

    return res
  }


  // <[SLOT]>


  static test(testoptsarg, sdkoptsarg) {
    const struct = stdutil.struct
    const setpath = struct.setpath
    const getdef = struct.getdef
    const setprop = struct.setprop
    const isnode = struct.isnode

    const sdkopts = getdef(ownCopy(sdkoptsarg), {})
    const testopts = getdef(ownCopy(testoptsarg), {})
    setprop(testopts, 'active', true)
    setpath(sdkopts, OPTION.feature.path + '.test', isnode(testopts) ? {} : testopts)
    for (const key of isnode(testopts) ? Object.keys(testopts) : []) {
      setpath(sdkopts, featurePath('test', key), testopts[key])
    }

    const testsdk = new ProjectNameSDK(sdkopts)
    testsdk._mode = 'test'

    return testsdk
  }


  tester(testopts, sdkopts) {
    return ProjectNameSDK.test(testopts, sdkopts)
  }


  toJSON() {
    return { name: 'ProjectName' }
  }

  toString() {
    return 'ProjectName ' + this._utility.struct.jsonify(this.toJSON())
  }

  [inspect.custom]() {
    return this.toString()
  }

}




const SDK = ProjectNameSDK


module.exports = {
  stdutil,
  config,
  // #SecretsExport

  BaseFeature,
  BinarySource,
  ProjectNameEntityBase,

  ProjectNameSDK,
  SDK,
  binary,
}

