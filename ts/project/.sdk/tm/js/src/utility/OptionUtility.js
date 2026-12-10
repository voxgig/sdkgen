const { OPTION } = require('../Schema')

const { clone, getpath } = require('./StructUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {import('../types').OptionEntry} OptionEntry */

/**
 * @typedef {{ slot: number, path?: string, active?: boolean, default?: any,
 *   derive?: (options: any) => any }} Slot
 */


// Each option in slot order, then what make-options derives, in the slots after.
/** @type {OptionEntry[]} */
const ENTRIES = Object.values(OPTION).sort((a, b) => a.slot - b.slot)
const SIZE = ENTRIES.length

const DERIVED = {
  featureorder: { slot: SIZE },
  testmode: { slot: SIZE + 1 },
  scheme: { slot: SIZE + 2 },
  allowmethod: { slot: SIZE + 3,
    derive: (/** @type {any} */ options) => allowSet(getpath(options, OPTION['allow.method'].path)) },
  allowop: { slot: SIZE + 4,
    derive: (/** @type {any} */ options) => allowSet(getpath(options, OPTION['allow.op'].path)) },
}

// Each feature's options by the key its source reads.
/** @type {Record<string, Record<string, OptionEntry>>} */
const FEATURE = {}
for (const entry of ENTRIES) {
  if (null != entry.feature && null != entry.key) {
    (FEATURE[entry.feature] = FEATURE[entry.feature] || {})[entry.key] = entry
  }
}

// The active options by the path a caller sets them at.
/** @type {Record<string, OptionEntry>} */
const AT = {}
for (const entry of ENTRIES) {
  if (entry.active) {
    AT[entry.path] = entry
  }
}


/**
 * An option's value, from the table the client's context carries.
 * @param {Context} ctx
 * @param {Slot | undefined} entry
 * @returns {any}
 */
function option(ctx, entry) {
  const table = ctx.optable
  return null == entry ? undefined : undefined !== table ? table[entry.slot] : untabled(ctx, entry)
}


/**
 * A context built by hand has no table: its options map is read as
 * make-options would read it, else its client's table, else its client's options.
 * @param {any} ctx
 * @param {Slot} entry
 * @returns {any}
 */
function untabled(ctx, entry) {
  const client = ctx.client
  if (null == ctx.options && undefined !== client?._rootctx?.optable) {
    return client._rootctx.optable[entry.slot]
  }
  const options = ctx.options ?? client?.options?.()
  return null != entry.derive ? entry.derive(options) :
    false === entry.active ? entry.default :
      null == entry.path ? undefined : getpath(options, entry.path)
}


/**
 * @param {Context} ctx
 * @param {OptionEntry} entry
 * @returns {any}
 */
function configOption(ctx, entry) {
  return getpath(ctx.config?.options, entry.path)
}


/**
 * The option a caller sets at a path, as the config's `needs` names it.
 * @param {Context} ctx
 * @param {string} path
 * @returns {any}
 */
function optionAt(ctx, path) {
  return option(ctx, AT[path])
}


/**
 * A feature's option by the key its source reads. The feature need not be in
 * this SDK: one supplied by `extend` has only its place in the feature map.
 * @param {Context} ctx
 * @param {string} name
 * @param {string} key
 * @returns {any}
 */
function featureOption(ctx, name, key) {
  const entry = FEATURE[name]?.[key]
  return null != entry ? option(ctx, entry) : option(ctx, OPTION.feature)?.[name]?.[key]
}


/**
 * @param {string} name
 * @param {string} key
 * @returns {string}
 */
function featurePath(name, key) {
  return FEATURE[name]?.[key]?.path ?? OPTION.feature.path + '.' + name + '.' + key
}


/**
 * One predicate for the constructor's credential check and the mark a call carries.
 * @param {Context} ctx
 * @returns {boolean}
 */
function secretsActive(ctx) {
  return true === featureOption(ctx, 'secrets', 'active')
}


/**
 * A feature's options in the shape its own model declares, wherever a project sets them.
 * @param {Context} ctx
 * @param {string} name
 * @returns {Record<string, any>}
 */
function featureOptions(ctx, name) {
  const given = option(ctx, OPTION.feature)?.[name]
  /** @type {Record<string, any>} */
  const out = null != given && 'object' === typeof given ? { ...given } : {}
  const own = FEATURE[name]
  if (null != own) {
    const prefix = OPTION.feature.path + '.' + name + '.'
    // Every moved key goes before any is restored, since options may swap paths.
    for (const key of Object.keys(own)) {
      const path = own[key].path
      if (path.startsWith(prefix) && path !== prefix + key) {
        delete out[path.slice(prefix.length).split('.')[0]]
      }
    }
    for (const key of Object.keys(own)) {
      const val = option(ctx, own[key])
      if (undefined !== val) {
        out[key] = val
      }
    }
  }
  return out
}


/**
 * Each option read once at its path, or its default where it is off, then the derived values.
 * @param {Record<string, any>} opts
 * @param {{ featureorder: string[], testmode: boolean, scheme: any,
 *   allowmethod: Set<string>, allowop: Set<string> }} derived
 * @returns {any[]}
 */
function makeOptionTable(opts, derived) {
  /** @type {any[]} */
  const table = []
  for (const entry of ENTRIES) {
    table.push(entry.active ? getpath(opts, entry.path) : clone(entry.default))
  }
  table.push(derived.featureorder, derived.testmode, derived.scheme,
    derived.allowmethod, derived.allowop)
  return table
}


/**
 * Where a caller set a moved or retired option: the first, by id.
 * @param {Record<string, any>} opts
 * @returns {{ entry: OptionEntry, at: string, moved: boolean } | undefined}
 */
function refusedOption(opts) {
  for (const entry of ENTRIES) {
    for (const at of entry.was) {
      if (undefined !== getpath(opts, at)) {
        return { entry, at, moved: true }
      }
    }
    if (null != entry.retired && undefined !== getpath(opts, entry.path)) {
      return { entry, at: entry.path, moved: false }
    }
  }
  return undefined
}


/**
 * The names a comma-separated allow option lists, upper-cased.
 * @param {any} list
 * @returns {Set<string>}
 */
function allowSet(list) {
  return new Set('string' !== typeof list ? [] :
    list.split(',').map((/** @type {string} */ name) => name.trim().toUpperCase())
      .filter((/** @type {string} */ name) => '' !== name))
}


/**
 * @param {Set<string> | undefined} set
 * @param {any} item
 * @returns {boolean}
 */
function allows(set, item) {
  return 'string' === typeof item && null != set && set.has(item.toUpperCase())
}


module.exports = {
  DERIVED,
  OPTION,
  allowSet,
  allows,
  configOption,
  featureOption,
  featureOptions,
  featurePath,
  makeOptionTable,
  option,
  optionAt,
  refusedOption,
  secretsActive,
}
