const { OPTSPEC } = require('../Schema')

const {
  clean, cleanAdd, cleanAddSensitive, cleanDefaults, cleanValues, makeCleanConfig,
} = require('./CleanUtility')
const {
  OPTION, allowSet, featurePath, isMap, kindOf, makeOptionTable, refusedOption,
  secretsActive: secretsPlace,
} = require('./OptionUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('./StructUtility').StructUtility>} StructUtility */


// The auth options a scheme sets, by the key after `auth.` in each option's id.
const SCHEME_AUTH = ['prefix', 'name']

// A credential is one by its record, wherever the model moves it.
const SECRETS = Object.values(OPTION).filter((entry) => entry.active && entry.secret)

// The options whose type the spec cannot default: lists and integers.
const TYPED = Object.values(OPTION).filter((entry) => entry.active && undefined !== entry.default)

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

  let opts = struct.clone(options || {})

  let config = ctx.config || {}
  let cfgopts = config.options || {}
  const sdkname = config?.main?.name || 'SDK'
  const given = options || {}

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

  const fdefaults = featureDefaults(struct, config.feature, opts.feature)
  if (fdefaults !== opts.feature) {
    opts = { ...opts, feature: fdefaults }
  }

  // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
  const scheme = authScheme(ctx, cleanctx, config, given, sdkname)
  if (null != scheme?.auth) {
    cfgopts = schemeAuth(struct, cfgopts, scheme.auth)
  }

  const customUtils = read(opts, 'utility') || {}
  for (let [key, val] of items(customUtils)) {
    setprop(utility, key, val)
  }

  // Cloned: the module-level `config` must not carry one client's options into the next.
  opts = overlay(struct.clone(cfgopts), opts)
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

  const unset = testmode ? undefined : Object.values(OPTION).find((entry) =>
    entry.required && [undefined, null, ''].includes(walk(opts, entry.path)))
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
    variables = overlay(struct.clone(found.variables || {}), read(given, 'server.variable'))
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

  // Refused without the credential the scheme needs, unless auth is off,
  // the client is in test mode, or the secrets or station feature supplies it later.
  /** @type {string[]} */
  const credential = Array.isArray(scheme?.credential) ? scheme.credential :
    Array.isArray(config.credential) ? config.credential : []
  const missing = credential.filter((path) =>
    'string' !== typeof walk(opts, path) || '' === walk(opts, path))
  if (0 < missing.length && !authoff && !testmode && !secretsActive(opts)) {
    throw clean(cleanctx, ctx.error('auth_required', sdkname +
      ': the API requires a credential: set the ' + missing.join(' and ') + ' option' +
      (1 < missing.length ? 's' : '') + ', or, for a client that calls only endpoints ' +
      'needing no credential, set ' + OPTION['auth.active'].path + ' to false'))
  }

  if (null != scheme && !authoff) {
    place(opts, OPTION['auth.scheme'].path, scheme.name)
    if ('hmac' === scheme.kind && !testmode && true !== read(opts, 'feature.hmac.active')) {
      throw clean(cleanctx, ctx.error('hmac_inactive', sdkname + ": the auth scheme '" +
        scheme.name + "' signs every request, and the hmac feature that signs " +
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
    scheme: null == scheme || authoff ? undefined : struct.clone(scheme),
    allowmethod: allowSet(read(opts, 'allow.method')),
    allowop: allowSet(read(opts, 'allow.op')),
  })

  return opts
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


// The caller's scheme, else the named server's, else the default server's
// where the caller gave no base, else the primary.
/**
 * @param {Context} ctx
 * @param {Partial<Context>} cleanctx
 * @param {Record<string, any>} config
 * @param {Record<string, any>} given
 * @param {string} sdkname
 * @returns {Record<string, any> | undefined}
 */
function authScheme(ctx, cleanctx, config, given, sdkname) {
  /** @type {any[]} */
  const schemes = Array.isArray(config.schemes) ? config.schemes : []
  if (false === read(given, 'auth.active') || 0 === schemes.length) {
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
  const name = 'string' === typeof asked && '' !== asked ? asked : server?.scheme
  if (null == name || '' === name) {
    return schemes[0]
  }

  // A declared name, else a kind exactly one scheme has.
  const kinded = schemes.filter((s) => name === s.kind)
  const found = schemes.find((s) => name === s.name) ??
    (1 === kinded.length ? kinded[0] : undefined)
  const names = schemes.map((s) => s.name).filter((n) => '' !== n)
  if (null == found && 1 < kinded.length) {
    throw clean(cleanctx, ctx.error('scheme_ambiguous', sdkname + ": the API declares " +
      kinded.length + " '" + name + "' schemes: name one of " +
      kinded.map((s) => s.name).join(', ')))
  }
  if (null == found) {
    throw clean(cleanctx, ctx.error('scheme_unknown', sdkname + ": no auth scheme is named '" +
      name + "': the API declares " + (0 === names.length ? 'none' : names.join(', '))))
  }

  // PrepareAuth places a credential where the primary scheme does, and nowhere else.
  const where = (/** @type {any} */ s) => s?.auth?.in || 'header'
  const primary = where(schemes[0])
  if ('hmac' !== found.kind && where(found) !== primary) {
    throw clean(cleanctx, ctx.error('scheme_placement', sdkname + ": the auth scheme '" + name +
      "' sends its credential in the " + where(found) + ', and this client places one in the ' +
      primary))
  }

  return found
}


// The model's options for a feature sit beneath the caller's.
/**
 * @param {StructUtility} struct
 * @param {any} cfgfeature
 * @param {any} feature
 * @returns {Record<string, any>}
 */
function featureDefaults(struct, cfgfeature, feature) {
  if (null != feature && !isMap(feature)) {
    return feature
  }
  /** @type {Record<string, any>} */
  const out = { ...(feature || {}) }
  for (const name of Object.keys(cfgfeature || {})) {
    const dflt = cfgfeature[name]?.options
    const given = out[name]
    if (!isMap(dflt) || (null == given && true !== dflt.active) ||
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


module.exports = {
  makeOptions,
  secretsActive,
}
