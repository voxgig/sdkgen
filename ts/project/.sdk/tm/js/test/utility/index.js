
const { SDK, config } = require('../..')
const { OPTION } = require('../../src/Schema')

const TEST_JSON_FILE = '../SDKREL/.sdk/test/test.json'


// Each option the model sets elsewhere than the generator: from where, to where.
const MOVED = Object.values(OPTION).filter((entry) => null != entry.home)
const deepest = (a, b) => b[0].split('.').length - a[0].split('.').length
const TO_PATH = MOVED.map((entry) => [entry.home, entry.path]).sort(deepest)
const TO_HOME = MOVED.map((entry) => [entry.path, entry.home]).sort(deepest)

const plain = (val) => null != val && 'object' === typeof val &&
  [Object.prototype, null].includes(Object.getPrototypeOf(val))


// Options a test writes at the generator's paths, at this SDK's model paths.
function atPath(opts) {
  return moved(opts, TO_PATH)
}


// Options this SDK hands back, where the generator sets them.
function atHome(opts) {
  return moved(opts, TO_HOME)
}


// Where this SDK's model sets what the generator sets at a path, and back.
function pathOf(home) {
  return renamed(home, TO_PATH)
}

function homeOf(path) {
  return renamed(path, TO_HOME)
}

function renamed(path, moves) {
  const move = moves.filter(([from]) => path === from || path.startsWith(from + '.'))
    .sort((a, b) => b[0].length - a[0].length)[0]
  return null == move ? path : move[1] + path.slice(move[0].length)
}


// Deepest first, each value leaves the maps it emptied and merges into a map
// already at its new path. A feature list is moved as the map it names.
function moved(opts, moves) {
  if (0 === moves.length || !plain(opts)) {
    return opts
  }
  const out = copy(opts)
  const list = Array.isArray(out.feature) ? out.feature : undefined
  const named = (item) => plain(item) && 'string' === typeof item.name
  if (null != list) {
    out.feature = Object.fromEntries(list.filter(named)
      .map(({ name, ...rest }) => [name, copy(rest)]))
  }
  for (const [from, to] of moves) {
    const val = take(out, from.split('.'))
    if (undefined !== val) {
      put(out, to.split('.'), val)
    }
  }
  if (null != list) {
    const fmap = plain(out.feature) ? out.feature : {}
    out.feature = [
      ...list.map((item) => named(item) ? { name: item.name, ...(fmap[item.name] || {}) } : item),
      ...Object.keys(fmap).filter((name) => !list.some((item) => named(item) && name === item.name))
        .map((name) => ({ name, ...fmap[name] })),
    ]
  }
  return out
}


function copy(val) {
  return plain(val) ? Object.fromEntries(Object.entries(val).map(([k, v]) => [k, copy(v)])) : val
}


function take(node, keys) {
  const chain = [node]
  for (const key of keys.slice(0, -1)) {
    node = node[key]
    if (!plain(node)) {
      return undefined
    }
    chain.push(node)
  }
  const last = keys[keys.length - 1]
  if (!Object.prototype.hasOwnProperty.call(node, last)) {
    return undefined
  }
  const val = node[last]
  delete node[last]
  for (let i = chain.length - 1; 0 < i && 0 === Object.keys(chain[i]).length; i--) {
    delete chain[i - 1][keys[i - 1]]
  }
  return val
}


function put(node, keys, val) {
  for (const key of keys.slice(0, -1)) {
    if (!plain(node[key])) {
      node[key] = {}
    }
    node = node[key]
  }
  const last = keys[keys.length - 1]
  node[last] = plain(node[last]) && plain(val) ? { ...val, ...node[last] } : val
}


// A client with features of a test's own, given as `extend`. Where this SDK
// retires that option, each active one joins the client after construction,
// at the end of its features, as the constructor would have added it.
function extendedClient(opts) {
  const placed = atPath(opts)
  if (null == OPTION.extend?.retired || !Array.isArray(placed?.extend)) {
    return new SDK(placed)
  }
  const { extend, ...rest } = placed
  const client = new SDK(rest)
  for (const f of extend) {
    if (true === f?.active) {
      client._utility.featureAdd(client._rootctx, f)
    }
  }
  return client
}


// Whether a client of these options would sign: its scheme is one the hmac
// feature signs with.
function signs(opts = {}) {
  const scope = {}
  for (const key of ['auth', 'server', 'base']) {
    if (undefined !== opts[key]) scope[key] = opts[key]
  }
  const name = atHome(SDK.test({}, atPath(scope)).options()).auth?.scheme
  return 'hmac' === (config.schemes || []).find((s) => name === s.name)?.kind
}


// A test of where the credential goes needs a scheme that places one. Where a
// client of these options would sign, they are pinned to the first declared
// scheme placing a key where the primary does; undefined where there is none.
function keyed(opts = {}) {
  if (!signs(opts)) {
    return opts
  }
  const schemes = config.schemes || []
  const where = (auth) => auth?.in || 'header'
  const placing = schemes.find((s) =>
    'hmac' !== s.kind && where(s.auth) === where(atHome(config.options)?.auth))
  return null == placing ? undefined :
    { ...opts, auth: { ...(opts.auth || {}), scheme: placing.name } }
}

const UNKEYED = 'a client of these options signs, and this SDK declares no scheme ' +
  'placing a credential where its primary does'


// A client that would sign is refused while the signer is off, so where this
// SDK carries the signer these options switch it on, as a caller would.
function signed(opts = {}) {
  if (null == config.feature?.hmac || !signs(opts)) {
    return opts
  }
  return { ...opts, feature: { ...(opts.feature || {}), hmac: { ...(opts.feature?.hmac || {}), active: true } } }
}


module.exports = {
  SDK,
  TEST_JSON_FILE,
  atHome,
  atPath,
  extendedClient,
  homeOf,
  keyed,
  pathOf,
  signed,
  UNKEYED,
}
