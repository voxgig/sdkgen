
const { OPTSPEC } = require('../Schema')

const { clean, cleanAdd, cleanAddSensitive, makeCleanConfig, splitvalues } = require('./CleanUtility')
const {
  OPTION, allowSet, featurePath, makeOptionTable, refusedOption, secretsActive: secretsPlace,
} = require('./OptionUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('./StructUtility').StructUtility>} StructUtility */


const CLEAN = ['active', 'keys', 'values', 'mask', 'hint', 'min']

// The auth options a scheme sets, by the key after `auth.` in each option's id.
const SCHEME_AUTH = ['prefix', 'basic', 'in', 'name']

// A credential is one by its record, wherever the model moves it.
const SECRETS = Object.values(OPTION).filter((entry) => entry.active && entry.secret)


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
  const merge = struct.merge
  const validate = struct.validate

  // `auth: null` is the documented way to disable auth outright, and
  // prepareAuth honours it before it ever reads the apikey. But it cannot
  // survive validate: this target's struct rejects a stored null outright
  // ("Expected field auth to be map, but found no value"), so passing it
  // through turns the documented suppression into a CONSTRUCTION ERROR.
  //
  // Withhold the key for validate, then put the null back. Deleting rather
  // than leaving it is what avoids the throw; restoring it afterwards is
  // what stops the optspec's `auth` default from taking its place, which
  // would transmit the credential the caller asked to withhold.
  //
  // Suppliedness cannot be recovered after validate, hence here. `null ===`
  // rather than `null ==`, so an OMITTED auth is not read as a suppression.
  const authsuppressed = null === read(options || {}, 'auth')

  let opts = struct.clone(options || {})

  if (authsuppressed) {
    place(opts, OPTION.auth.path, undefined)
  }

  // The secret registry exists BEFORE validation, fed from the raw input, so
  // the constructor's own rejection of a mistyped credential is clean too.
  let config = ctx.config || {}
  let cfgopts = config.options || {}
  const sdkname = config?.main?.name || 'SDK'
  const given = options || {}

  // An absent setting is left out, or merge would erase the defaults.
  const layer = (/** @type {any} */ b) => Object.fromEntries(CLEAN.map((key) => [key, read(b, 'clean.' + key)])
    .filter(([, val]) => undefined !== val))
  const cleancfg = makeCleanConfig(merge([{}, layer(OPTSPEC),
    struct.clone(layer(cfgopts)), layer(opts)]))
  const cleanctx = { cleancfg }
  cleanAddSensitive(cleanctx, settings(opts))
  for (const raw of [...splitvalues(read(cfgopts, 'clean.values')),
    ...splitvalues(read(opts, 'clean.values'))]) {
    cleanAdd(cleanctx, raw)
  }

  // Feature add-order. `options.feature` may be given as an ordered ARRAY of
  // { name, active, ...opts } entries (the array position IS the order in
  // which features are added), or as a { name: {opts} } map. Normalize an
  // array to a map (so merge/validate/init are unchanged) and remember the
  // explicit order; a map defaults to test-first so the `test` mock transport
  // is installed as the base of the transport wrapper chain.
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

  // Refused before validation: a moved or retired option, naming where it is set now.
  const refused = refusedOption(opts)
  if (null != refused) {
    const { entry, at } = refused
    throw clean(cleanctx, refused.moved ?
      ctx.error('option_moved', sdkname + ': the ' + at + ' option has moved: set ' +
        entry.path + ' instead') :
      ctx.error('option_retired', sdkname + ': the ' + at + ' option is retired' +
        ('' === entry.retired ? '' : ': ' + entry.retired)))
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


  // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
  //
  // `Spec.OPTSPEC` is built from the model: `main.kit.optspec` for the
  // standard options, plus one entry per feature this target carries, taken
  // from that feature's own `config.options` / `config.optspec`. Editing this
  // file to add an option would put it back where it was — one of twenty
  // hand-maintained copies of a schema nothing cross-checked — so add it to
  // the model instead and every ported target validates it.
  //
  // NOT MUTATED. It is a module-level constant shared by every client this
  // process constructs; the platform default below is applied to the RESULT,
  // never to the spec.
  const optspec = OPTSPEC

  // Both sides are clones: merge uses their nested maps as merge TARGETS, so
  // the module-level `config` singleton would carry one instance's options
  // into the next, and the caller's own maps would be swapped for merge's.
  opts = merge([{}, struct.clone(cfgopts), opts])
  addSecrets(cleanctx, opts)

  try {
    opts = validate(opts, givenOptspec(struct, optspec, opts))
  }
  catch (err) {
    throw clean(cleanctx, err)
  }

  // The platform fetch, supplied AFTER validate rather than as a spec
  // default. `system.fetch` is declared `$ANY`, which passes a caller's own
  // fetch through untouched but inserts nothing when the key is absent — and
  // the spec is shared, so writing the default into it (as this did while the
  // spec was a per-call literal) would hand one client's fetch to the next.
  if (null == read(opts, 'system.fetch')) {
    place(opts, OPTION['system.fetch'].path, global.fetch)
  }

  // Restore the suppression the optspec default would otherwise erase.
  if (authsuppressed) {
    place(opts, OPTION.auth.path, null)
  }

  const testmode = true === read(opts, 'test.active') ||
    true === read(opts, 'feature.test.active')

  const unset = testmode ? undefined : Object.values(OPTION).find((entry) =>
    entry.required && [undefined, null, ''].includes(walk(opts, entry.path)))
  if (null != unset) {
    throw clean(cleanctx, ctx.error('option_required', sdkname + ': the ' + unset.path +
      ' option is required'))
  }

  // A server named by the caller gives the base URL, unless the caller gave
  // one, and its own variables' defaults.
  const named = read(given, 'server.name')
  const givenbase = read(given, 'base')
  let server = read(opts, 'server.name')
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
    server = found.variables
  }

  // Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
  // Every placeholder must resolve to a non-empty value: from
  // options.server (user), else the Config default. A placeholder that
  // resolves to '' is a construction ERROR in live mode — the URL cannot
  // work — but in test mode substitutes the deterministic value
  // `test-<name>` so offline tests need no configuration.
  const base = read(opts, 'base')
  if ('string' === typeof base && base.includes('{')) {
    const vars = null != server && 'object' === typeof server ? server : {}
    place(opts, OPTION.base.path, base.replace(/\{([A-Za-z0-9_]+)\}/g,
      (/** @type {string} */ _m, /** @type {string} */ name) => {
        let val = vars[name]
        val = 'string' === typeof val ? val : ''
        if ('' === val) {
          if (testmode) {
            return 'test-' + name
          }
          throw new Error(
            sdkname + ": the server variable '" + name +
            "' is required: the API base URL is '" + base +
            "' — pass " + passed(OPTION['server.name'].path, '{ ' + name + ": '...' }") +
            ' in the SDK options')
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
  // the client is in test mode, or the secrets feature supplies it later.
  /** @type {string[]} */
  const credential = Array.isArray(scheme?.credential) ? scheme.credential :
    Array.isArray(config.credential) ? config.credential : []
  const missing = credential.filter((path) =>
    'string' !== typeof walk(opts, path) || '' === walk(opts, path))
  if (0 < missing.length && !authsuppressed && !testmode && !secretsActive(opts)) {
    throw clean(cleanctx, ctx.error('auth_required', sdkname +
      ': the API requires a credential: set the ' + missing.join(' and ') + ' option' +
      (1 < missing.length ? 's' : '') + ', or, for a client that calls only endpoints ' +
      'needing no credential, pass ' + OPTION.auth.path + ': null'))
  }

  if (null != scheme && !authsuppressed) {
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
    // Station special case, mirroring test's: its transport wrap must
    // sit immediately outside the base transport (inside every other
    // transport wrap), so map-form activation hoists it to just after
    // test - or first, when no test entry exists. Without this the
    // sorted default would init station last and wrap OUTSIDE the
    // recording features, turning its wire-truth events into fiction.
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
    scheme: null == scheme || authsuppressed ? undefined : struct.clone(scheme),
    allowmethod: allowSet(read(opts, 'allow.method')),
    allowop: allowSet(read(opts, 'allow.op')),
  })

  return opts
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
  place(out, OPTION.auth.path, {})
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
 */
function passed(path, value) {
  return path.split('.').reduceRight((inner, key) => '{ ' + key + ': ' + inner + ' }', value)
}


// Sets a value at a path, making the maps on the way; undefined removes it.
/**
 * @param {any} map
 * @param {string} path
 * @param {any} value
 */
function place(map, path, value) {
  const keys = path.split('.')
  let node = map
  for (const key of keys.slice(0, -1)) {
    if (null == node[key] || 'object' !== typeof node[key]) {
      if (undefined === value) {
        return
      }
      node[key] = {}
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
  const schemes = Array.isArray(config.schemes) ? config.schemes : []
  if (null === read(given, 'auth') || 0 === schemes.length) {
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
  const primary = read(config.options, 'auth.in') || 'header'
  if ('hmac' !== found.kind && where(found) !== primary) {
    throw clean(cleanctx, ctx.error('scheme_placement', sdkname + ": the auth scheme '" + name +
      "' sends its credential in the " + where(found) + ', and this client places one in the ' +
      primary))
  }

  return found
}


// The model's options for a feature sit beneath the caller's, key by key: a
// key the caller sets replaces the default whole, so a list is never merged.
/**
 * @param {StructUtility} struct
 * @param {any} cfgfeature
 * @param {any} feature
 * @returns {Record<string, any>}
 */
function featureDefaults(struct, cfgfeature, feature) {
  const isMap = (/** @type {any} */ b) => null != b && 'object' === typeof b && !Array.isArray(b)
  if (null != feature && !isMap(feature)) {
    return feature
  }
  const out = { ...(feature || {}) }
  for (const name of Object.keys(cfgfeature || {})) {
    const dflt = cfgfeature[name]?.options
    const given = out[name]
    if (!isMap(dflt) || (null == given && true !== dflt.active) ||
      (null != given && !isMap(given))) {
      continue
    }
    out[name] = { ...struct.clone(dflt), ...(given || {}) }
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
  const drop = keys.filter((/** @type {string} */ key) => !key.includes('$') && !names.includes(key) &&
    optionalEntry(struct, struct.getprop(spec, key)))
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

// Registration skips entity blocks, rbac's rules, keyed by entity and op names,
// and the clean settings wherever the model places them.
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
  const skip = ['clean', ...CLEAN.map((key) => OPTION['clean.' + key]?.path ?? 'clean.' + key)]
  return skip.reduce(without, { ...opts, entity: undefined, test: plain(opts.test), feature })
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


// The secrets feature supplies the credential at the transport, after the
// construction check and the auth step.
/** @param {Record<string, any>} options */
function secretsActive(options) {
  return secretsPlace(/** @type {Context} */ (/** @type {unknown} */ ({ options })))
}


module.exports = {
  secretsActive,
  makeOptions
}
