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
  set: { slot: SIZE + 2 },
  allowmethod: { slot: SIZE + 3,
    derive: (/** @type {any} */ options) => allowSet(given(options, OPTION['allow.method'])) },
  allowop: { slot: SIZE + 4,
    derive: (/** @type {any} */ options) => allowSet(given(options, OPTION['allow.op'])) },
  // A base the caller gave wins over a point's servers; its variables fill theirs.
  server: { slot: SIZE + 5,
    derive: (/** @type {any} */ options) =>
      ({ base: true, variable: given(options, OPTION['server.variable']) }) },
}

// The slot carrying a kind's credential: Basic's `user`, a signing key's `id`.
/** @type {Record<string, string>} */
const CREDENTIAL_SLOT = {
  apikey: 'key', bearer: 'token', basic: 'user', hmac: 'id', client: 'token', refresh: 'token',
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
      null == entry.path ? undefined : given(options, entry)
}


/**
 * The value at an option's path, else the default make-options fills there.
 * @param {any} options
 * @param {Slot | undefined} entry
 * @returns {any}
 */
function given(options, entry) {
  if (null == entry?.path) {
    return undefined
  }
  const val = getpath(options, entry.path)
  return undefined === val && true === entry.active ? clone(entry.default) : val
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
  return true === featureOption(ctx, 'secrets', 'active') ||
    true === featureOption(ctx, 'station', 'active')
}


/**
 * A feature's options by the keys its source reads, a dotted key as a map
 * member, wherever the records place them.
 * @param {Context} ctx
 * @param {string} name
 * @returns {Record<string, any>}
 */
function featureOptions(ctx, name) {
  const set = option(ctx, OPTION.feature)?.[name]
  /** @type {Record<string, any>} */
  let out = isMap(set) ? set : {}
  const own = FEATURE[name]
  if (null != own) {
    const prefix = OPTION.feature.path + '.' + name + '.'
    // Every path a key replaces goes before any key is placed: a key may be another's path.
    for (const key of Object.keys(own)) {
      const path = own[key].path
      if (path.startsWith(prefix) && path !== prefix + key) {
        out = without(out, path.slice(prefix.length).split('.'))
      }
    }
    for (const key of Object.keys(own)) {
      const val = option(ctx, own[key])
      if (undefined !== val) {
        out = within(out, key.split('.'), val)
      }
    }
  }
  return out === set ? { ...out } : out
}


/**
 * A copy of a map without the value at a path, and without a map that held only it.
 * @param {any} map
 * @param {string[]} keys
 * @returns {any}
 */
function without(map, keys) {
  const [key, ...rest] = keys
  if (!isMap(map) || !(key in map)) {
    return map
  }
  const out = { ...map }
  const inner = 0 === rest.length ? undefined : without(map[key], rest)
  if (undefined === inner || (isMap(inner) && 0 === Object.keys(inner).length)) {
    delete out[key]
  }
  else {
    out[key] = inner
  }
  return out
}


/**
 * A copy of a map with a value at a path, making the maps on the way.
 * @param {any} map
 * @param {string[]} keys
 * @param {any} val
 * @returns {Record<string, any>}
 */
function within(map, keys, val) {
  const [key, ...rest] = keys
  /** @type {Record<string, any>} */
  const out = isMap(map) ? { ...map } : {}
  out[key] = 0 === rest.length ? val : within(out[key], rest, val)
  return out
}


/**
 * Each option read once at its path, or its default where it is off, then the derived values.
 * @param {Record<string, any>} opts
 * @param {{ featureorder: string[], testmode: boolean, set: any,
 *   allowmethod: Set<string>, allowop: Set<string>,
 *   server?: { base: boolean, variable: any } }} derived
 * @returns {any[]}
 */
function makeOptionTable(opts, derived) {
  /** @type {any[]} */
  const table = []
  for (const entry of ENTRIES) {
    table.push(entry.active ? getpath(opts, entry.path) : clone(entry.default))
  }
  table.push(derived.featureorder, derived.testmode, derived.set,
    derived.allowmethod, derived.allowop, derived.server)
  return table
}


/**
 * The refusal for the deepest path a caller set in a former form, at a former
 * path, at all where it is retired, or as a credential no scheme reads, the
 * first by id of paths as deep: its code, the path, and the words that follow
 * it. A path an active option took over is refused as moved.
 * @param {Record<string, any>} opts
 * @returns {{ code: string, at: string, text: string } | undefined}
 */
function refusedOption(opts) {
  /** @type {{ code: string, at: string, text: string } | undefined} */
  let refused
  const deeper = (/** @type {string} */ at) => null == refused || depth(refused.at) < depth(at)
  for (const entry of ENTRIES) {
    const earlier = entry.earlier
    if (null != earlier && deeper(earlier.at) &&
      former(walk(opts, earlier.at), earlier.at, earlier.from)) {
      refused = { code: earlier.code, at: earlier.at, text: earlier.text }
    }
    for (const at of entry.active ? entry.was : []) {
      if (deeper(at) && undefined !== walk(opts, at)) {
        refused = { code: 'option_moved', at, text: 'has moved: set ' + movedTo(at) + ' instead' }
      }
    }
    if (null != entry.retired && deeper(entry.path) && undefined !== walk(opts, entry.path)) {
      refused = { code: 'option_retired', at: entry.path, text: 'is retired: ' + entry.retired }
    }
    for (const at of null == entry.unused ? [] : [entry.path, ...entry.was]) {
      if (deeper(at) && undefined !== walk(opts, at) && '' === movedTo(at)) {
        refused = { code: 'option_unused', at, text: 'is not used: ' + entry.unused }
      }
    }
  }
  return refused
}


/**
 * @param {string} path
 * @returns {number}
 */
function depth(path) {
  return path.split('.').length
}


/**
 * The value at a path, null included.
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
 * A value of the kind an option's former form took. A map where the options
 * now sit beneath the same path is the former form only with a key of its own.
 * @param {any} val
 * @param {string} at
 * @param {string} from
 * @returns {boolean}
 */
function former(val, at, from) {
  if (kindOf(val) !== from) {
    return false
  }
  if ('map' !== from) {
    return true
  }
  const keys = ENTRIES.filter((entry) => entry.active && entry.path.startsWith(at + '.'))
    .map((entry) => entry.path.slice(at.length + 1).split('.')[0])
  return 0 === keys.length || Object.keys(val).some((key) => !keys.includes(key))
}


/**
 * Where an option set at a former path is set now: each option that names it.
 * @param {string} at
 * @returns {string}
 */
function movedTo(at) {
  return ENTRIES.filter((entry) => entry.active && entry.was.includes(at))
    .map((entry) => entry.path).sort().join(' or ')
}


/**
 * A value's kind as the table's former forms name it.
 * @param {any} val
 * @returns {string}
 */
function kindOf(val) {
  return null === val ? 'null' : Array.isArray(val) ? 'list' : isMap(val) ? 'map' :
    'string' === typeof val ? 'string' : 'number' === typeof val ? 'number' :
      'boolean' === typeof val ? 'boolean' : 'other'
}


/**
 * @param {any} val
 * @returns {boolean}
 */
function isMap(val) {
  if (null == val || 'object' !== typeof val || Array.isArray(val)) {
    return false
  }
  const proto = Object.getPrototypeOf(val)
  return null === proto || Object.prototype === proto
}


/**
 * The set of schemes the client authenticates with: none where auth is off,
 * the API's first for a context built by hand.
 * @param {Context} ctx
 * @returns {any}
 */
function authSet(ctx) {
  return false === option(ctx, OPTION['auth.active']) ? undefined : declaredSet(ctx)
}


/**
 * The client's set whether or not auth is off: the API's first where it is.
 * @param {Context} ctx
 * @returns {any}
 */
function declaredSet(ctx) {
  return option(ctx, DERIVED.set) ?? ctx.config?.sets?.[0]
}


/**
 * A credential's value: what the secrets feature resolved, else the option's.
 * @param {Context} ctx
 * @param {string | undefined} id
 * @returns {any}
 */
function heldOption(ctx, id) {
  if (null == id) {
    return undefined
  }
  const held = /** @type {any} */ (ctx.client)?._secrets?.credential?.(id)
  return 'string' === typeof held && '' !== held ? held : option(ctx, OPTION[id])
}


/**
 * The id of the option a slot of a scheme reads; the credential's slot by default.
 * @param {any} scheme
 * @param {string} [slot]
 * @returns {string | undefined}
 */
function slotId(scheme, slot) {
  const id = scheme?.slot?.[slot ?? CREDENTIAL_SLOT[scheme?.kind]]
  return 'string' === typeof id ? id : undefined
}


/**
 * Unused here, kept for a project's own code: the set's first scheme, a slot's option.
 * @param {Context} ctx
 * @returns {any}
 */
function authScheme(ctx) {
  return false === option(ctx, OPTION['auth.active']) ? undefined : declaredScheme(ctx)
}


/**
 * The declared set's first scheme whether or not auth is off.
 * @param {Context} ctx
 * @returns {any}
 */
function declaredScheme(ctx) {
  const first = declaredSet(ctx)?.scheme?.[0]
  return ctx.config?.schemes?.find((/** @type {any} */ s) => first?.name === s?.name) ?? first
}


/**
 * @param {Context} ctx
 * @param {any} scheme
 * @param {string} [slot]
 * @returns {any}
 */
function slotOption(ctx, scheme, slot) {
  const id = slotId(scheme, slot)
  return null == id ? undefined : option(ctx, OPTION[id])
}


/**
 * The names an allow option lists, upper-cased.
 * @param {any} list
 * @returns {Set<string>}
 */
function allowSet(list) {
  return new Set(!Array.isArray(list) ? [] : list
    .filter((/** @type {any} */ name) => 'string' === typeof name)
    .map((/** @type {string} */ name) => name.trim().toUpperCase())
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
  authScheme,
  authSet,
  configOption,
  declaredScheme,
  declaredSet,
  featureOption,
  featureOptions,
  featurePath,
  heldOption,
  isMap,
  kindOf,
  makeOptionTable,
  option,
  optionAt,
  refusedOption,
  secretsActive,
  slotId,
  slotOption,
}
