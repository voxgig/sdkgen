const { OPTSPEC } = require('../Schema')

const {
  clean, cleanAdd, cleanAddSensitive, cleanDefaults, cleanValues, makeCleanConfig,
} = require('./CleanUtility')
const {
  OPTION, allowSet, featureOption, featurePath, isMap, kindOf, makeOptionTable, refusedOption,
  secretsActive: secretsPlace,
} = require('./OptionUtility')
const { nameMap, sentForm } = require('./PlainUtility')
const { dropHeaders } = require('./PrepareHeadersUtility')
const { ringAt } = require('./RingUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('./StructUtility').StructUtility>} StructUtility */


// The auth options a scheme sets, by the key after `auth.` in each option's id.
const SCHEME_AUTH = ['prefix', 'name']

// A credential is one by its record, wherever the model moves it.
const SECRETS = Object.values(OPTION).filter((entry) => entry.active && entry.secret)

// The options whose type the spec cannot default: lists and integers.
const TYPED = Object.values(OPTION).filter((entry) => entry.active && undefined !== entry.default)

// The options that hold the caller's own names.
const NAMED = ['headers', 'params', 'server.variable']

const CLEAN_DEFAULTS = cleanDefaults()

// The clean settings, wherever the model places them.
const CLEAN_PATHS = ['clean', ...Object.keys(CLEAN_DEFAULTS)
  .map((key) => OPTION['clean.' + key]?.path ?? 'clean.' + key)]


/**
 * @param {Context} ctx
 * @returns {Record<string, any>}
 */
function makeOptions(ctx) {
  const utility = ctx.utility
  const options = ctx.options
  const struct = utility.struct
  const items = struct.items
  const setprop = struct.setprop
  const validate = struct.validate

  let config = ctx.config || {}
  let cfgopts = config.options || {}
  const sdkname = config?.main?.name || 'SDK'

  const given = options || {}
  refuseCircular(ctx, sdkname, given)
  let opts = struct.clone(given)
  for (const id of NAMED) {
    const map = sentForm(nameMap(read(given, id)))
    if (null != map) {
      place(opts, OPTION[id]?.path ?? id, map)
    }
  }
  refuseCircular(ctx, sdkname, opts)

  // Registered BEFORE validation, so refusing a mistyped credential is clean too.
  /** @type {Record<string, any>} */
  const cleanopts = { ...CLEAN_DEFAULTS }
  for (const layer of [cfgopts, opts]) {
    for (const key of Object.keys(CLEAN_DEFAULTS)) {
      const val = read(layer, 'clean.' + key)
      if (undefined !== val && kindOf(val) === kindOf(CLEAN_DEFAULTS[key])) {
        cleanopts[key] = val
      }
    }
  }
  const cleancfg = makeCleanConfig(cleanopts)
  const cleanctx = { cleancfg }
  cleanAddSensitive(cleanctx, settings(opts))
  for (const raw of [...cleanValues(read(cfgopts, 'clean.values')),
    ...cleanValues(read(opts, 'clean.values'))]) {
    cleanAdd(cleanctx, raw)
  }

  /** @type {string[]} */
  let featureorder = []
  if (Array.isArray(opts.feature)) {
    /** @type {Record<string, any>} */
    const fmap = {}
    for (const entry of opts.feature) {
      if (null != entry && null != entry.name) {
        const { name, ...fopts } = entry
        fmap[name] = fopts
        featureorder.push(name)
      }
    }
    opts = { ...opts, feature: fmap }
  }
  addSecrets(cleanctx, opts)

  // Refused before validation: an option in a former form, at a former path,
  // retired, or a credential no scheme reads, saying why.
  const refused = refusedOption(opts)
  if (null != refused) {
    throw clean(cleanctx, ctx.error(refused.code,
      sdkname + ': the ' + refused.at + ' option ' + refused.text))
  }

  // Either switch puts the client in test mode; the mock transport is on
  // unless the caller switched the feature off itself.
  if (true === read(opts, 'test.active') && null != config.feature?.test &&
    undefined === walk(opts, featurePath('test', 'active'))) {
    place(opts, featurePath('test', 'active'), true)
  }

  // The chosen set's auth options and exchange sit beneath the caller's, as
  // the primary's do. A set of several schemes places each where the API
  // declares it.
  const chosen = authSet(ctx, cleanctx, config, given, opts, cfgopts, sdkname)
  const set = chosen?.set
  if (null != set) {
    const lone = 1 === set.scheme.length ? set.scheme[0] : undefined
    const placed = null != lone ? undefined :
      SCHEME_AUTH.find((key) => ![undefined, null, ''].includes(read(given, 'auth.' + key)))
    if (null != placed) {
      throw clean(cleanctx, ctx.error('set_placement', sdkname + ": the auth set '" + set.name +
        "' places each of its schemes where the API declares it, so it takes no " +
        OPTION['auth.' + placed].path + ' option'))
    }
    const secretname = walk(opts, featurePath('secrets', 'name'))
    if (null == lone && null != config.feature?.secrets && 'string' === typeof secretname &&
      '' !== secretname) {
      throw clean(cleanctx, ctx.error('secrets_name', sdkname + ": the auth set '" + set.name +
        "' asks the secrets feature for each of its credentials by its option's id, so it takes no " +
        featurePath('secrets', 'name') + ' option'))
    }
    if (null == lone || null != lone.auth) {
      cfgopts = schemeAuth(struct, cfgopts, lone?.auth ?? {})
    }
    ;[config, cfgopts] = setExchange(struct, config, cfgopts, set)
  }

  const fdefaults = featureDefaults(struct, config.feature, opts, cfgopts)
  if (fdefaults !== opts.feature) {
    opts = { ...opts, feature: fdefaults }
  }

  const customUtils = read(opts, 'utility') || {}
  for (let [key, val] of items(customUtils)) {
    setprop(utility, key, val)
  }

  // Cloned: the module-level `config` must not carry one client's options into the next.
  const beneath = struct.clone(cfgopts)
  // A header of the caller's replaces the default of its name in any case.
  dropHeaders(read(beneath, 'headers'), Object.keys(read(opts, 'headers') ?? {})
    .map((name) => name.toLowerCase()))
  opts = overlay(beneath, opts)
  for (const entry of TYPED) {
    if (undefined === walk(opts, entry.path)) {
      place(opts, entry.path, struct.clone(entry.default))
    }
  }
  addSecrets(cleanctx, opts)

  try {
    opts = validate(opts, givenOptspec(struct, OPTSPEC, opts))
  }
  catch (err) {
    throw clean(cleanctx, ctx.error('options_invalid',
      String(/** @type {any} */ (err)?.message ?? err)))
  }

  if (null == read(opts, 'system.fetch')) {
    place(opts, OPTION['system.fetch'].path, global.fetch)
  }

  const authoff = false === read(opts, 'auth.active')

  const testmode = true === read(opts, 'test.active') ||
    true === read(opts, 'feature.test.active')

  // A feature's option is required only where that feature is active.
  const unset = testmode ? undefined : Object.values(OPTION).find((entry) =>
    entry.required && [undefined, null, ''].includes(walk(opts, entry.path)) &&
    (null == entry.feature || featureActive(opts, entry.feature)))
  if (null != unset) {
    throw clean(cleanctx, ctx.error('option_required', sdkname + ': the ' + unset.path +
      ' option is required'))
  }

  // A server named by the caller gives the base URL, unless the caller gave
  // one, and its variables' defaults, beneath the caller's.
  const named = read(given, 'server.name')
  const givenbase = read(given, 'base')
  let variables = read(opts, 'server.variable')
  if ('string' === typeof named) {
    /** @type {any[]} */
    const servers = Array.isArray(config.servers) ? config.servers : []
    const found = servers.find((s) => named === s.name)
    if (null == found) {
      throw clean(cleanctx, ctx.error('server_unknown', sdkname + ": no server is named '" +
        named + "': the API declares " +
        (0 === servers.length ? 'none' : servers.map((s) => s.name).join(', '))))
    }
    if ('string' !== typeof givenbase || '' === givenbase) {
      place(opts, OPTION.base.path, found.url)
    }
    variables = overlay(struct.clone(found.variables || {}), sentForm(nameMap(read(given, 'server.variable'))))
    place(opts, OPTION['server.variable'].path, variables)
  }

  const base = read(opts, 'base')
  if ('string' === typeof base && base.includes('{')) {
    const vars = isMap(variables) ? variables : {}
    place(opts, OPTION.base.path, base.replace(/\{([A-Za-z0-9_]+)\}/g,
      (/** @type {string} */ _m, /** @type {string} */ name) => {
        let val = vars[name]
        val = 'string' === typeof val ? val : ''
        if ('' === val) {
          if (testmode) {
            return 'test-' + name
          }
          throw clean(cleanctx, ctx.error('server_var_required',
            `${sdkname}: the server variable '${name}' is required: ` +
            `the API base URL is '${base}' — pass ` +
            `${passed(OPTION['server.variable'].path, `{ ${name}: '...' }`)} ` +
            `in the SDK options`))
        }
        return val
      }))
  }

  // An active feature is one this SDK generates or an extend instance carries.
  const generated = Object.keys(config.feature || {}).sort()
  const extend = read(opts, 'extend')
  const extended = (Array.isArray(extend) ? extend : []).map((/** @type {any} */ f) => f?.name)
  const fmap = null != opts.feature && 'object' === typeof opts.feature ? opts.feature : {}
  const unknown = Object.keys(fmap).sort().find((fname) =>
    true === fmap[fname]?.active && !generated.includes(fname) && !extended.includes(fname))
  if (null != unknown) {
    throw clean(cleanctx, ctx.error('feature_unknown', sdkname + ": no feature is named '" +
      unknown + "': the SDK generates " + (0 === generated.length ? 'none' : generated.join(', '))))
  }

  // Where the project requires its credential, a client is refused without
  // the chosen set's, unless auth is off, the client is in test mode, or the
  // secrets or station feature supplies it later. With none chosen, every set
  // is named.
  /** @type {any[]} */
  const required = (Array.isArray(config.sets) ? config.sets : [])
    .filter((/** @type {any} */ s) => 0 < (s.credential ?? []).length)
  /** @type {string[]} */
  const credential = null != set ? (set.credential ?? []).map(optionPath) :
    Array.isArray(config.credential) ? config.credential : []
  const missing = credential.filter((path) =>
    'string' !== typeof walk(opts, path) || '' === walk(opts, path))
  if (0 < missing.length && !authoff && !testmode && !secretsActive(opts)) {
    throw clean(cleanctx, ctx.error('auth_required', sdkname + ': the API requires a credential: ' +
      ('first' === chosen?.by && 1 < required.length ? 'set ' + required.map((s) =>
        s.credential.map((/** @type {string} */ id) => '`' + optionPath(id) + '`').join(' and '))
        .join(', or ') :
        'set the ' + missing.join(' and ') + ' option' + (1 < missing.length ? 's' : '')) +
      ', or, for a client that calls only endpoints needing no credential, set ' +
      OPTION['auth.active'].path + ' to false'))
  }

  if (null != set && !authoff) {
    place(opts, OPTION['auth.scheme'].path, set.name)
    const signs = set.scheme.find((/** @type {any} */ s) => 'hmac' === s.kind)
    if (0 < (set.credential ?? []).length && null != signs && !testmode &&
      true !== read(opts, 'feature.hmac.active')) {
      throw clean(cleanctx, ctx.error('hmac_inactive', sdkname + ": the auth scheme '" +
        signs.name + "' signs every request, and the hmac feature that signs " +
        (generated.includes('hmac') ? 'is not active: set ' + featurePath('hmac', 'active') +
          ', or' : 'is not in this SDK:') + ' choose another scheme with ' +
        OPTION['auth.scheme'].path))
    }
  }

  // Names an explicit array order leaves out follow it test-first, then sorted,
  // so the outcome is deterministic and `test` is the base transport of a map.
  {
    // A feature this SDK generates is placed too where its switch sits outside the map.
    const listed = Object.keys(opts.feature || {})
    let names = listed.concat(generated.filter((n) =>
      !listed.includes(n) && true === read(opts, 'feature.' + n + '.active')))
      .filter((n) => !featureorder.includes(n)).sort()
    names = names.indexOf('test') < 0
      ? names
      : ['test'].concat(names.filter((n) => 'test' !== n))
    const si = names.indexOf('station')
    if (0 <= si) {
      names.splice(si, 1)
      names.splice(names.indexOf('test') + 1, 0, 'station')
    }
    featureorder = featureorder.concat(names)
  }

  // Beside the options, not in them: options() hands them to callers.
  ctx.cleancfg = cleancfg

  // Again over the merged result: the config's own defaults can carry one.
  cleanAddSensitive(cleanctx, settings(opts))

  // Last, once the options are final: each is read here, once, by its path.
  ctx.optable = makeOptionTable(opts, {
    featureorder, testmode,
    set: null == set || authoff ? undefined : struct.clone(set),
    allowmethod: allowSet(read(opts, 'allow.method')),
    allowop: allowSet(read(opts, 'allow.op')),
    server: { base: 'string' === typeof givenbase && '' !== givenbase,
      variable: struct.clone(ownVariables(given)) },
  })

  return opts
}


/**
 * @param {Context} ctx
 * @param {string} sdkname
 * @param {any} opts
 */
function refuseCircular(ctx, sdkname, opts) {
  const at = ringAt(opts)
  if (null != at) {
    throw ctx.error('options_invalid', sdkname + ': the ' + at + ' option is a circular reference')
  }
}


// The over values on base, which it changes: maps merge at every depth, and
// anything else, a list among them, replaces what is beneath it. A key is
// read and defined as base's own, so `__proto__` stays a key.
/**
 * @param {any} base
 * @param {any} over
 * @returns {any}
 */
function overlay(base, over) {
  if (!isMap(base) || !isMap(over)) {
    return undefined === over ? base : over
  }
  for (const key of Object.keys(over)) {
    const beneath = Object.prototype.hasOwnProperty.call(base, key) ? base[key] : undefined
    Object.defineProperty(base, key, {
      value: overlay(beneath, over[key]), writable: true, enumerable: true, configurable: true,
    })
  }
  return base
}


// A copy of the config's options with the primary's auth options replaced by
// the scheme's, each at its option's path.
/**
 * @param {StructUtility} struct
 * @param {any} cfgopts
 * @param {any} auth
 * @returns {any}
 */
function schemeAuth(struct, cfgopts, auth) {
  const out = struct.clone(cfgopts)
  for (const key of SCHEME_AUTH) {
    place(out, OPTION['auth.' + key].path, auth[key])
  }
  return out
}


// The caller's own variables, else the option's own default; never the base URL's.
/**
 * @param {any} given
 * @returns {any}
 */
function ownVariables(given) {
  const raw = read(given, 'server.variable')
  const own = sentForm(nameMap(raw)) ?? raw
  const entry = OPTION['server.variable']
  return undefined === own && true === entry?.active ? entry.default : own
}


// An option's value at its path in a map, by its id.
/**
 * @param {any} map
 * @param {string} id
 * @returns {any}
 */
function read(map, id) {
  return walk(map, OPTION[id]?.path ?? id)
}


/**
 * @param {any} map
 * @param {string} path
 * @returns {any}
 */
function walk(map, path) {
  let node = map
  for (const key of path.split('.')) {
    if (null == node || 'object' !== typeof node) {
      return undefined
    }
    node = node[key]
  }
  return node
}


/**
 * @param {Partial<Context>} cleanctx
 * @param {Record<string, any>} opts
 */
function addSecrets(cleanctx, opts) {
  for (const entry of SECRETS) {
    cleanAddSensitive(cleanctx, walk(opts, entry.path), true)
  }
}


// A value as a caller passes it at a path: `{ a: { b: value } }`.
/**
 * @param {string} path
 * @param {string} value
 * @returns {string}
 */
function passed(path, value) {
  return path.split('.').reduceRight((inner, key) => '{ ' + key + ': ' + inner + ' }', value)
}


// Sets a value at a path unless a non-map is on the way; undefined removes it.
/**
 * @param {any} map
 * @param {string} path
 * @param {any} value
 */
function place(map, path, value) {
  const keys = path.split('.')
  let node = map
  for (const key of keys.slice(0, -1)) {
    if (null == node[key]) {
      if (undefined === value) {
        return
      }
      node[key] = {}
    }
    else if (!isMap(node[key])) {
      return
    }
    node = node[key]
  }
  if (undefined === value) {
    delete node[keys[keys.length - 1]]
  }
  else {
    node[keys[keys.length - 1]] = value
  }
}


// The set the caller names, else the server in use's, else the first whose
// every credential has a value, else the first.
/**
 * @param {Context} ctx
 * @param {Partial<Context>} cleanctx
 * @param {Record<string, any>} config
 * @param {Record<string, any>} given
 * @param {Record<string, any>} opts
 * @param {Record<string, any>} cfgopts
 * @param {string} sdkname
 * @returns {{ set: any, by: string } | undefined}
 */
function authSet(ctx, cleanctx, config, given, opts, cfgopts, sdkname) {
  /** @type {any[]} */
  const sets = Array.isArray(config.sets) ? config.sets : []
  if (false === read(given, 'auth.active') || 0 === sets.length) {
    return undefined
  }

  /** @type {any[]} */
  const servers = Array.isArray(config.servers) ? config.servers : []
  const named = read(given, 'server.name')
  const givenbase = read(given, 'base')
  const server = 'string' === typeof named ?
    servers.find((s) => named === s.name) :
    'string' !== typeof givenbase || '' === givenbase ? servers[0] : undefined
  const asked = read(given, 'auth.scheme')
  const name = 'string' === typeof asked && '' !== asked ? asked : server?.set ?? server?.scheme
  if ('string' === typeof name && '' !== name) {
    return { set: namedSet(ctx, cleanctx, sets, name, sdkname), by: 'name' }
  }

  const value = (/** @type {string} */ id) => {
    const val = walk(opts, optionPath(id)) ?? walk(cfgopts, optionPath(id))
    return 'string' === typeof val && '' !== val
  }
  const met = sets.find((set) => set.scheme.every((/** @type {any} */ s) => schemeMet(s, value)))
  return null != met ? { set: met, by: 'met' } : { set: sets[0], by: 'first' }
}


// A scheme has what it sends with: every slot's credential, or for a kind
// that refreshes its token, the token or what refreshes it.
/**
 * @param {any} scheme
 * @param {(id: string) => boolean} value
 * @returns {boolean}
 */
function schemeMet(scheme, value) {
  const slot = scheme.slot ?? {}
  return 'client' === scheme.kind ? value(slot.token) || (value(slot.id) && value(slot.secret)) :
    'refresh' === scheme.kind ? value(slot.token) || value(slot.refresh) :
      Object.values(slot).every((id) => value(id))
}


// A set by its name, its schemes' names joined by + in any order, else the
// set a declared scheme, or a kind only one scheme has, is sent alone in.
/**
 * @param {Context} ctx
 * @param {Partial<Context>} cleanctx
 * @param {any[]} sets
 * @param {string} name
 * @param {string} sdkname
 * @returns {any}
 */
function namedSet(ctx, cleanctx, sets, name, sdkname) {
  const key = (/** @type {string} */ n) => n.split('+').sort().join('+')
  const found = sets.find((set) => key(name) === key(set.name))
  if (null != found) {
    return found
  }

  /** @type {any[]} */
  const schemes = sets.flatMap((set) => set.scheme)
  const kinded = [...new Set(schemes.filter((s) => name === s.kind).map((s) => s.name))]
  const scheme = schemes.some((s) => name === s.name) ? name :
    1 === kinded.length ? kinded[0] : undefined
  const holding = (/** @type {string[]} */ names) => sets.filter((set) =>
    set.scheme.some((/** @type {any} */ s) => names.includes(s.name))).map((set) => set.name)

  if (null != scheme) {
    const alone = sets.find((set) => 1 === set.scheme.length && scheme === set.scheme[0].name)
    if (null != alone) {
      return alone
    }
    const sending = holding([scheme])
    throw clean(cleanctx, ctx.error('scheme_unknown', sdkname + ": no set sends the auth scheme '" +
      scheme + "' alone: name " + (1 === sending.length ? 'the set ' : 'one of the sets ') +
      sending.map((n) => "'" + n + "'").join(', ')))
  }

  if (1 < kinded.length) {
    throw clean(cleanctx, ctx.error('scheme_ambiguous', sdkname + ': the API declares ' +
      kinded.length + " '" + name + "' schemes: name one of " + holding(kinded).join(', ')))
  }

  const names = sets.map((set) => set.name).filter((n) => '' !== n)
  throw clean(cleanctx, ctx.error('scheme_unknown', sdkname + ": no auth scheme is named '" +
    name + "': the API declares " + (0 === names.length ? 'none' : names.join(', '))))
}


// The chosen set's exchange in the feature's options, where the model's hold
// the primary's. A key bound to an option of its own goes to that option.
/**
 * @param {StructUtility} struct
 * @param {any} config
 * @param {any} cfgopts
 * @param {any} set
 * @returns {[any, any]}
 */
function setExchange(struct, config, cfgopts, set) {
  const scheme = set.scheme.find((/** @type {any} */ s) => isMap(s.exchange))
  const exchange = scheme?.exchange
  const fopts = config.feature?.secrets?.options
  if (null == exchange || !isMap(fopts)) {
    return [config, cfgopts]
  }
  const block = featurePath('secrets', 'exchange')
  /** @type {Record<string, any>} */
  const own = {}
  let placed = cfgopts
  for (const key of Object.keys(exchange)) {
    const bound = 'scope' === key ? scheme.slot?.scope : undefined
    const at = 'string' === typeof bound ? OPTION[bound]?.path ?? bound :
      featurePath('secrets', 'exchange.' + key)
    if (block + '.' + key === at) {
      own[key] = struct.clone(exchange[key])
    }
    else {
      placed = placed === cfgopts ? struct.clone(cfgopts) : placed
      place(placed, at, struct.clone(exchange[key]))
    }
  }
  const options = { ...fopts, exchange: overlay(struct.clone(fopts.exchange ?? {}), own) }
  const secrets = { ...config.feature.secrets, options }
  return [{ ...config, feature: { ...config.feature, secrets } }, placed]
}


// Where a caller sets an option, by its id.
/**
 * @param {string} id
 * @returns {string}
 */
function optionPath(id) {
  return OPTION[id]?.path ?? id
}


// Whether a feature starts: its switch may sit outside the feature map.
/**
 * @param {string} name
 * @param {any} dflt
 * @param {any[]} layers
 * @returns {boolean}
 */
function starts(name, dflt, layers) {
  const path = featurePath(name, 'active')
  return true === (layers.map((layer) => walk(layer, path)).find((val) => null != val) ?? dflt.active)
}


// The model's options for a feature sit beneath the caller's.
/**
 * @param {StructUtility} struct
 * @param {any} cfgfeature
 * @param {any} opts
 * @param {any} cfgopts
 * @returns {Record<string, any>}
 */
function featureDefaults(struct, cfgfeature, opts, cfgopts) {
  const feature = opts.feature
  if (null != feature && !isMap(feature)) {
    return feature
  }
  /** @type {Record<string, any>} */
  const out = { ...(feature || {}) }
  for (const name of Object.keys(cfgfeature || {})) {
    const dflt = cfgfeature[name]?.options
    const given = out[name]
    if (!isMap(dflt) || (null == given && !starts(name, dflt, [opts, cfgopts])) ||
      (null != given && !isMap(given))) {
      continue
    }
    out[name] = overlay(struct.clone(dflt), given)
  }
  return null == feature && 0 === Object.keys(out).length ? feature : out
}


// The spec less the optional entries the options leave out, one per set:
// validating their alternatives is the bulk of a client's construction.
const GIVEN_OPTSPEC = new Map()

/**
 * @param {StructUtility} struct
 * @param {Record<string, any>} optspec
 * @param {Record<string, any>} opts
 * @returns {Record<string, any>}
 */
function givenOptspec(struct, optspec, opts) {
  const top = unusedOptional(struct, optspec, opts)
  const named = unusedOptional(struct, struct.getprop(optspec, 'feature'),
    struct.getprop(opts, 'feature'))
  if (0 === top.length && 0 === named.length) {
    return optspec
  }
  const key = JSON.stringify([top, named])
  let spec = GIVEN_OPTSPEC.get(key)
  if (null == spec) {
    spec = struct.clone(optspec)
    top.forEach((name) => struct.delprop(spec, name))
    named.forEach((name) => struct.delprop(struct.getprop(spec, 'feature'), name))
    GIVEN_OPTSPEC.set(key, spec)
  }
  return spec
}


// An absent value gives no keys. A map spec left with no named key validates
// as open, unless its `$CHILD` names every given key anyway.
/**
 * @param {StructUtility} struct
 * @param {any} spec
 * @param {any} given
 * @returns {string[]}
 */
function unusedOptional(struct, spec, given) {
  given = null == given ? {} : given
  if (!struct.ismap(spec) || !struct.ismap(given)) {
    return []
  }
  const names = struct.keysof(given)
  const keys = struct.keysof(spec)
  const drop = keys.filter((/** @type {string} */ key) => !key.includes('$') &&
    !names.includes(key) && optionalEntry(struct, struct.getprop(spec, key)))
  const named = keys.some((/** @type {string} */ key) => !key.includes('$') && !drop.includes(key))
  return named || struct.haskey(spec, '`$CHILD`') ? drop : []
}


// [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
/**
 * @param {StructUtility} struct
 * @param {any} spec
 * @returns {boolean}
 */
function optionalEntry(struct, spec) {
  const count = struct.getelem(spec, 1)
  return struct.islist(spec) && '`$NOF`' === struct.getelem(spec, 0) &&
    '`$NIL`' === struct.getelem(spec, -1) && struct.ismap(count) &&
    1 === struct.keysof(count).length && 1 === struct.getprop(count, 'min')
}


// Registration skips rbac's rules, keyed by entity and op names, the test
// feature's entity data, and the clean settings wherever the model places them.
/**
 * @param {Record<string, any>} opts
 * @returns {Record<string, any>}
 */
function settings(opts) {
  /** @type {(b: any, name?: string) => any} */
  const plain = (b, name) => null != b && 'object' === typeof b && !Array.isArray(b)
    ? { ...b, entity: undefined, ...('rbac' === name ? { rules: undefined } : {}) } : b
  const feature = Array.isArray(opts.feature) ? opts.feature.map((b) => plain(b, b?.name))
    : null != opts.feature && 'object' === typeof opts.feature
      ? Object.fromEntries(Object.entries(opts.feature).map(([k, v]) => [k, plain(v, k)]))
      : opts.feature
  return CLEAN_PATHS.reduce(without, { ...opts, feature })
}


/**
 * @param {any} map
 * @param {string} path
 * @returns {any}
 */
function without(map, path) {
  const [key, ...rest] = path.split('.')
  if (null == map || 'object' !== typeof map || Array.isArray(map) || !(key in map)) {
    return map
  }
  return { ...map, [key]: 0 === rest.length ? undefined : without(map[key], rest.join('.')) }
}


// The secrets and station features supply the credential at the transport,
// after the construction check and the auth step.
/** @param {Record<string, any>} options */
function secretsActive(options) {
  return secretsPlace(/** @type {Context} */ (/** @type {unknown} */ ({ options })))
}


// Whether the constructor turns a feature on, asked before there is a table.
/**
 * @param {Record<string, any>} options
 * @param {string} name
 */
function featureActive(options, name) {
  const ctx = /** @type {Context} */ (/** @type {unknown} */ ({ options }))
  return true === featureOption(ctx, name, 'active')
}


module.exports = {
  makeOptions,
  secretsActive,
}
