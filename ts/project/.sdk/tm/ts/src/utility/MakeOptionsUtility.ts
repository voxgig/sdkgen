
import { Context } from '../types'
import { OPTSPEC } from '../Schema'

import { clean, cleanAdd, cleanAddSensitive, makeCleanConfig, splitvalues } from './CleanUtility'


function makeOptions(ctx: Context) {
  const utility = ctx.utility
  const options = ctx.options
  const struct = utility.struct
  const items = struct.items
  const setprop = struct.setprop
  const merge = struct.merge
  const validate = struct.validate

  let opts = struct.clone(options || {})

  const authSuppressed = null === (options || {}).auth

  let config = ctx.config || {}
  let cfgopts = config.options || {}

  // The registry exists BEFORE validation, so rejecting a mistyped credential
  // is clean too. An absent block is left out, or merge would erase the defaults.
  const layer = (b: any) => null != b && 'object' === typeof b && !Array.isArray(b) ? b : {}
  const cleancfg = makeCleanConfig(merge([{}, (OPTSPEC as any).clean,
    struct.clone(layer(cfgopts.clean)), layer(opts.clean)]))
  const cleanctx: any = { cleancfg }
  cleanAddSensitive(cleanctx, settings(opts))
  for (const raw of [...splitvalues(cfgopts.clean?.values), ...splitvalues(opts.clean?.values)]) {
    cleanAdd(cleanctx, raw)
  }

  let featureorder: string[] = []
  if (Array.isArray(opts.feature)) {
    const fmap: any = {}
    for (const entry of opts.feature) {
      if (null != entry && null != entry.name) {
        const { name, ...fopts } = entry
        fmap[name] = fopts
        featureorder.push(name)
      }
    }
    opts = { ...opts, feature: fmap }
  }

  const fdefaults = featureDefaults(struct, config.feature, opts.feature)
  if (fdefaults !== opts.feature) {
    opts = { ...opts, feature: fdefaults }
  }

  const customUtils = opts.utility || {}
  for (let [key, val] of items(customUtils)) {
    setprop(utility, key, val)
  }

  const optspec = OPTSPEC

  // Both sides are clones: merge uses their nested maps as merge TARGETS, so
  // the module-level `config` singleton would carry one instance's options
  // into the next, and the caller's own maps would be swapped for merge's.
  opts = merge([{}, struct.clone(cfgopts), opts])

  try {
    refuseStrayKeys(opts, optspec)
    opts = validate(opts, optspec)
  }
  catch (err: any) {
    throw clean(cleanctx, err)
  }

  opts.system = opts.system || {}
  if (null == opts.system.fetch) {
    opts.system.fetch = global.fetch
  }

  // Restore the suppression the optspec default would otherwise erase.
  if (authSuppressed) {
    opts.auth = null
  }

  if ('string' === typeof opts.base && opts.base.includes('{')) {
    const testmode = true === opts.test.active ||
      true === (opts.feature && opts.feature.test && opts.feature.test.active)
    const server = opts.server || {}
    opts.base = opts.base.replace(/\{([A-Za-z0-9_]+)\}/g,
      (_m: string, name: string) => {
        let val = server[name]
        val = 'string' === typeof val ? val : ''
        if ('' === val) {
          if (testmode) {
            return 'test-' + name
          }
          throw new Error(
            `${config?.main?.name || 'SDK'}: the server variable '${name}' is required: ` +
            `the API base URL is '${opts.base}' — pass { server: { ${name}: '...' } } ` +
            `in the SDK options`)
        }
        return val
      })
  }

  // Resolve the feature add-order: an explicit array order (above) wins, and
  // the names it leaves out follow it test-first, then sorted, so the outcome
  // is deterministic and `test` is the base transport of a map.
  {
    let names = Object.keys(opts.feature || {})
      .filter((n: string) => !featureorder.includes(n)).sort()
    names = names.indexOf('test') < 0
      ? names
      : ['test'].concat(names.filter((n: string) => 'test' !== n))
    const si = names.indexOf('station')
    if (0 <= si) {
      names.splice(si, 1)
      names.splice(names.indexOf('test') + 1, 0, 'station')
    }
    featureorder = featureorder.concat(names)
  }

  opts.__derived__ = { featureorder }

  // Beside the options, not in them: options() hands them to callers.
  ctx.cleancfg = cleancfg

  // Again over the merged result: the config's own defaults can carry one.
  cleanAddSensitive(cleanctx, settings(opts))

  return opts
}

// Before validate: the struct's own refusal prints the value without its
// functions, so a misspelled callback key would go unnamed.
function refuseStrayKeys(opts: any, optspec: any) {
  const fspecs = optspec.feature || {}
  for (const [name, fopts] of Object.entries<any>(opts.feature || {})) {
    const spec = specMap(fspecs[name])
    if (null == spec || spec['`$OPEN`'] || null == fopts || 'object' !== typeof fopts) {
      continue
    }
    const stray = Object.keys(fopts)
      .filter((k) => undefined !== fopts[k] && !Object.prototype.hasOwnProperty.call(spec, k))
    if (0 < stray.length) {
      throw new Error('Unexpected keys at field feature.' + name + ': ' + stray.join(', '))
    }
  }
}


function specMap(spec: any): any {
  const alts = Array.isArray(spec) ? spec.slice('`$NOF`' === spec[0] ? 2 : 0) : [spec]
  return alts.find((a: any) => null != a && 'object' === typeof a && !Array.isArray(a))
}


// The model's options for a feature sit beneath the caller's, key by key: a
// key the caller sets replaces the default whole, so a list is never merged.
function featureDefaults(struct: any, cfgfeature: any, feature: any): any {
  const isMap = (b: any) => null != b && 'object' === typeof b && !Array.isArray(b)
  if (null != feature && !isMap(feature)) {
    return feature
  }
  const out: any = { ...(feature || {}) }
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


// Registration skips entity blocks, and rbac's rules, keyed by entity and op names.
function settings(opts: any): any {
  const plain = (b: any, name?: string) => null != b && 'object' === typeof b && !Array.isArray(b)
    ? { ...b, entity: undefined, ...('rbac' === name ? { rules: undefined } : {}) } : b
  const feature = Array.isArray(opts.feature) ? opts.feature.map((b: any) => plain(b, b?.name))
    : null != opts.feature && 'object' === typeof opts.feature
      ? Object.fromEntries(Object.entries(opts.feature).map(([k, v]) => [k, plain(v, k)]))
      : opts.feature
  return { ...opts, clean: undefined, __derived__: undefined, entity: undefined,
    test: plain(opts.test), feature }
}


export {
  makeOptions
}
