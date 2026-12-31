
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

// The option ids the first set binds, a key or user slot before a secret.
const SLOTS = ['key', 'token', 'user', 'id', 'pass', 'secret']
const BOUND = null != config.sets?.[0] ? setIds(config.sets[0]) : slotIds((config.schemes || [])[0])

// Each option by its id, and each active one by each path it was set at. A
// former path several options list names the one the first scheme binds, else
// the first.
const ENTRIES = Object.keys(OPTION).map((id) => ({ id, ...OPTION[id] }))
const BYNAME = {}
for (const entry of ENTRIES) { BYNAME[entry.id] = entry }
const claims = (e) => BOUND.includes(e.id) ? 0 : 1
for (const entry of [...ENTRIES].sort((a, b) => claims(a) - claims(b) || a.slot - b.slot)) {
  for (const was of entry.active ? entry.was || [] : []) {
    if (!BYNAME[was]?.active) { BYNAME[was] = entry }
  }
}
const NAMES = Object.keys(BYNAME)

// The options the model requires, each with the value a test that leaves it out gives.
const ASKED = ENTRIES.filter((e) => undefined !== e.example)

const RETIRED = ENTRIES.filter((e) => null != e.retired)

// The earlier names a message can quote: camel-cased or dotted, never a word.
const QUOTED = NAMES.filter((name) => name !== BYNAME[name].id && /[A-Z.]/.test(name))
  .sort((a, b) => b.length - a.length)

// A feature's option by the key its source reads, where no id or former path names it.
const BYKEY = {}
for (const entry of ENTRIES.filter((e) => e.active && null != e.feature)) {
  const key = 'feature.' + entry.feature + '.' + entry.key
  if (null == BYNAME[key]) { BYKEY[key] = entry.id }
}


// Options a test writes at the generator's paths, at this SDK's model paths,
// with each one this SDK requires that the test leaves out.
function atPath(opts) {
  return filled(cleared(asGiven(opts)))
}


// The same with nothing added: for a test whose subject is an option left out.
function asGiven(opts) {
  return moved(opts, TO_PATH)
}


// Options this SDK hands back, where the generator sets them.
function atHome(opts) {
  return moved(opts, TO_HOME)
}


// Where this SDK sets an option a test names by its id or by a path it was
// set at, and back. A name no option has, beneath one that has, follows it.
function pathOf(name) {
  const head = NAMES.filter((n) => name === n || name.startsWith(n + '.'))
    .sort((a, b) => b.length - a.length)[0]
  return null == head ? renamed(name, TO_PATH) : BYNAME[head].path + name.slice(head.length)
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
// already at its new path.
function moved(opts, moves) {
  return 0 === moves.length ? opts : changed(opts, (out) => {
    for (const [from, to] of moves) {
      const val = take(out, from.split('.'))
      if (undefined !== val) {
        put(out, to.split('.'), val)
      }
    }
  })
}


// Options less each retired one they only clear, which this SDK refuses in any form.
function cleared(opts) {
  return 0 === RETIRED.length ? opts : changed(opts, (out) => {
    for (const { path } of RETIRED) {
      if ([false, ''].includes(walk(out, path))) { take(out, path.split('.')) }
    }
  })
}


// Options at their paths, with the example of each required one a live client
// lacks but those at `left`: a feature's only where they, or the model, turn
// the feature on, and for the scheme the set their own credential chooses.
function filled(opts, ...left) {
  return 0 === ASKED.length ? opts : changed(opts ?? {}, (out) => {
    const mocked = ['test.active', 'feature.test.active'].some((id) => true === walk(out, pathOf(id)))
    for (const { id, path, feature, example } of mocked ? [] : ASKED) {
      if (!left.includes(path) && vacant(out, path) && (null == feature || turnedOn(out, feature))) {
        put(out, path.split('.'), copy('auth.scheme' === id && setOf(out)?.name || example))
      }
    }
  })
}


// Whether a value put at a path would replace none.
function vacant(node, path) {
  for (const key of path.split('.')) {
    if (!plain(node)) { break }
    node = node[key]
  }
  return undefined === node
}


let defaults


function turnedOn(opts, name) {
  const path = pathOf('feature.' + name + '.active')
  return true === (walk(opts, path) ?? walk(defaults ??= SDK.test().options(), path))
}


// A copy of options, changed while a feature list is the map it names.
function changed(opts, change) {
  if (!plain(opts)) {
    return opts
  }
  const out = copy(opts)
  const list = Array.isArray(out.feature) ? out.feature : undefined
  const named = (item) => plain(item) && 'string' === typeof item.name
  if (null != list) {
    out.feature = Object.fromEntries(list.filter(named)
      .map(({ name, ...rest }) => [name, copy(rest)]))
  }
  change(out)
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


// The options giving a scheme (the first by default) `value` and `second` by slot.
function credential(value, second, scheme) {
  const opts = {}
  const ids = null == scheme ? BOUND : slotIds(scheme)
  ids.forEach((id, i) => {
    const val = 0 === i ? value : 1 === i ? second : undefined
    if (undefined !== val) { place(opts, settingPath(id), val) }
  })
  return opts
}

function settingPath(id) {
  const entry = OPTION[id]
  return entry?.home ?? entry?.path ?? id
}


function define(node, key, value) {
  Object.defineProperty(node, key, { value, enumerable: true, writable: true, configurable: true })
}

// A value at a dotted path, merged with a map already there unless it replaces it.
function place(node, path, value, replace = false) {
  const keys = path.split('.')
  for (const key of keys.slice(0, -1)) {
    if (!plain(node[key]) || !Object.prototype.hasOwnProperty.call(node, key)) { define(node, key, {}) }
    node = node[key]
  }
  const last = keys[keys.length - 1]
  const here = Object.prototype.hasOwnProperty.call(node, last) ? node[last] : undefined
  define(node, last, !replace && plain(here) && plain(value) ? { ...here, ...value } : value)
}

const kindOf = (val) => null === val ? 'null' : Array.isArray(val) ? 'list' :
  plain(val) ? 'map' : typeof val

// A corpus value in a former form, given to `into` in today's; true where it was one.
// A map holding keys no option has replaced a scalar: a number sets each leaf; a string
// sets a list of its comma-separated parts, or a number; null switches it off.
function former(name, value, into) {
  const kind = kindOf(value)
  const map = 'map' !== kind || Object.keys(value)
    .some((key) => !NAMES.some((n) => n === name + '.' + key || n.startsWith(name + '.' + key + '.')))
  const entry = ENTRIES.find((e) => [name, pathOf(name)].includes(e.earlier?.at) &&
    kind === e.earlier.from && map)
  if (null == entry) {
    return false
  }
  if ('option_moved' === entry.earlier.code) {
    into(entry.id, value)
  }
  else if ('null' === kind) {
    into(name + '.active', false)
  }
  else if (entry.id !== name) {
    ENTRIES.filter((e) => e.active && e.id.startsWith(name + '.')).forEach((e) => into(e.id, value))
  }
  else {
    into(entry.id, Array.isArray(entry.default) ?
      String(value).split(',').map((part) => part.trim()).filter((part) => '' !== part) : Number(value))
  }
  return true
}

// The options a corpus case writes, where this SDK sets them: by id or former path,
// in today's form, less any it does not take, a retired one among them. A feature's
// options in the array form of `feature` stay in its entry.
function translated(opts) {
  const out = {}
  const visit = (node, prefix, into) => {
    for (const key of Object.keys(node)) {
      const name = '' === prefix ? key : prefix + '.' + key
      const value = node[key]
      if (undefined === value || former(name, value, into)) {
        continue
      }
      if (plain(value) && 0 < Object.keys(value).length && NAMES.some((n) => n.startsWith(name + '.'))) {
        visit(value, name, into)
      }
      else if (false !== BYNAME[name]?.active) {
        into(name, value)
      }
    }
  }
  const at = (name) => pathOf(BYKEY[name] ?? name)
  const feature = Array.isArray(opts?.feature) ? opts.feature : undefined
  visit(null == feature ? opts || {} : { ...opts, feature: undefined }, '',
    (name, value) => place(out, at(name), value))
  if (null != feature) {
    const block = pathOf('feature') + '.'
    place(out, pathOf('feature'), feature.map((item) => {
      if (!plain(item) || 'string' !== typeof item.name) { return item }
      const entry = {}
      define(entry, 'name', item.name)
      const own = block + item.name + '.'
      const { name, ...rest } = item
      visit(rest, 'feature.' + name, (key, value) => {
        const path = at(key)
        if (path.startsWith(own)) { place(entry, path.slice(own.length), value) }
        else { place(out, path, value) }
      })
      return entry
    }), true)
  }
  return out
}


// A client with features of a test's own, given as `extend`; where this SDK retires
// that option, each active one joins after construction, at the end of its features.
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


// A message naming an option by a former name, renamed as this SDK sets it.
function renamedText(text) {
  return QUOTED.reduce((out, name) => out.replace(new RegExp('(?<![\\w.$])' +
    name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '(?![\\w$])', 'g'), BYNAME[name].path), text)
}


function walk(node, path) {
  return path.split('.').reduce((at, key) => plain(at) ? at[key] : undefined, node)
}

// The set a client of these options (at their paths) uses, and the scheme of
// a set of one. A set is chosen by the values its schemes' slots hold too.
function setOf(opts = {}) {
  const scope = {}
  const slots = (config.sets || []).flatMap((set) =>
    set.scheme.flatMap((s) => Object.values(s.slot || {})))
  for (const id of new Set(['auth.active', 'auth.scheme', 'server.name', 'base', ...slots])) {
    const val = walk(opts, pathOf(id))
    if (undefined !== val) place(scope, pathOf(id), val)
  }
  const name = walk(SDK.test({}, scope).options(), pathOf('auth.scheme'))
  return (config.sets || []).find((s) => name === s.name)
}

function schemeOf(opts = {}) {
  const set = setOf(opts)
  return 1 === set?.scheme?.length ?
    (config.schemes || []).find((s) => set.scheme[0].name === s.name) : undefined
}

// Whether a client of these options would sign.
function signs(opts = {}) {
  return (setOf(opts)?.scheme || []).some((s) => 'hmac' === s.kind)
}


// The kinds of scheme that place a credential, and those that send it as given.
const PLACING = ['apikey', 'bearer', 'basic']
const RAW = ['apikey', 'bearer']

// A scheme's options by slot, the credential's slot first.
function slotIds(scheme) {
  return Object.entries(scheme?.slot || {})
    .sort((a, b) => SLOTS.indexOf(a[0]) - SLOTS.indexOf(b[0])).map(([, id]) => id)
}

// A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
function setIds(set) {
  const ids = []
  for (const scheme of set?.scheme || []) {
    const each = ['client', 'refresh'].includes(scheme.kind) ? [scheme.slot?.token] : slotIds(scheme)
    for (const id of each) {
      if ('string' === typeof id && !ids.includes(id)) ids.push(id)
    }
  }
  return ids
}

// A test of where the credential goes needs a scheme of one of `kinds`, sent alone:
// options whose client would use another set, or that give the credential at another
// such scheme's options, are pinned to the first such scheme placing it where the
// primary does, each credential at the option of its slot; undefined where none.
function keyed(opts = {}, kinds = PLACING) {
  const schemes = config.schemes || []
  const set = setOf(opts)
  const chosen = schemeOf(opts)
  if (null == set) {
    return opts
  }
  const held = (ids) => ids.some((id) => undefined !== walk(opts, OPTION[id].path))
  const own = null == chosen ? setIds(set) : slotIds(chosen)
  const given = held(own) ? undefined : (config.sets || [])
    .flatMap((s) => s.scheme).find((s) => kinds.includes(s.kind) && held(slotIds(s)))
  if (kinds.includes(chosen?.kind) && null == given) {
    return opts
  }
  const alone = (config.sets || []).filter((s) => 1 === s.scheme.length)
    .map((s) => s.scheme[0].name)
  const where = (s) => s?.auth?.in || 'header'
  const scheme = schemes.find((s) => alone.includes(s.name) && kinds.includes(s.kind) &&
    where(s) === where(schemes[0]))
  if (null == scheme) {
    return undefined
  }
  const out = copy(opts)
  const from = null == given ? own : slotIds(given)
  const to = slotIds(scheme)
  const values = from.map((id) => take(out, OPTION[id].path.split('.')))
  place(out, pathOf('auth.scheme'), scheme.name)
  values.forEach((value, i) => {
    if (undefined !== value && null != to[i]) place(out, OPTION[to[i]].path, value)
  })
  return out
}

// Why a test of where the credential goes skips: no scheme places one alone where
// the client signs or sends several, or each encodes the key a raw case sends as given.
const UNKEYED = 'a client of these options signs or sends several credentials, and this SDK declares no scheme ' +
  'placing one alone where its primary does'
const UNRAW = 'this SDK declares no scheme sending a key as given where its primary ' +
  'places one'


// Where this SDK carries the signer, a client that would sign has it switched on.
function signed(opts = {}) {
  if (null == config.feature?.hmac || !signs(opts)) {
    return opts
  }
  return { ...opts, feature: { ...(opts.feature || {}), hmac: { ...(opts.feature?.hmac || {}), active: true } } }
}


function endpoints(opnames) {
  const entities = config.entity ?? {}
  return Object.keys(entities).sort().flatMap((entity) => opnames.flatMap((op) =>
    (entities[entity].op?.[op]?.points ?? []).map((point) => ({ entity, op, point }))))
}

// What this SDK can be asked: its lists and loads, or its writes where it declares neither.
const READS = endpoints(['list', 'load'])
const ASKABLE = 0 < READS.length ? READS : endpoints(['remove', 'update', 'patch', 'create'])

const UNCALLED = 0 === ASKABLE.length ? 'this SDK declares no operation to call' : false

const SAMPLE = { INTEGER: 1, NUMBER: 1, BOOLEAN: true }

// What a call has to give an endpoint: each argument it requires, by its type, any
// other name that chooses the endpoint but one the client sends, and its action.
function neededArgs(point) {
  const routed = ['query', 'header', 'cookie'].flatMap((kind) => point.args?.[kind] ?? [])
  const args = {}
  for (const name of point.select?.exist ?? []) {
    if (!routed.some((arg) => name === arg.name)) { args[name] = 'x01' }
  }
  for (const arg of [...(point.args?.params ?? []), ...routed]) {
    if (true === arg.reqd) { args[arg.name] = SAMPLE[String(arg.type).replace(/[^A-Z]/g, '')] ?? 'x01' }
  }
  const action = point.select?.$action
  return null == action ? args : { ...args, $action: action }
}

// The calls of a client that can reach the API, each `run` with what its endpoint
// needs. An operation the config declares and no accessor answers is an error.
function calls(client) {
  const accessor = {}
  for (const name of Object.getOwnPropertyNames(Object.getPrototypeOf(client))) {
    if (!/^[A-Z]/.test(name)) { continue }
    try { accessor[client[name]().name] = name }
    catch (_err) { }
  }
  return ASKABLE.map(({ entity, op, point }) => {
    const ent = null == accessor[entity] ? undefined : client[accessor[entity]]()
    if ('function' !== typeof ent?.[op]) {
      throw new Error('no accessor of this client answers ' + entity + '.' + op)
    }
    return { entity, op, run: () => client[accessor[entity]]()[op](neededArgs(point)) }
  })
}


// As the call, but an error where it does not end: a suite that hangs names no case.
async function finishes(call) {
  let timer
  const late = new Promise((_resolve, reject) => {
    timer = setTimeout(() => reject(new Error('the call did not end')), 10000)
  })
  try { return await Promise.race([call, late]) }
  finally { clearTimeout(timer) }
}


module.exports = {
  SDK,
  TEST_JSON_FILE,
  asGiven,
  atHome,
  atPath,
  calls,
  credential,
  define,
  extendedClient,
  filled,
  finishes,
  homeOf,
  keyed,
  pathOf,
  place,
  RAW,
  renamedText,
  schemeOf,
  setIds,
  setOf,
  settingPath,
  signed,
  slotIds,
  translated,
  turnedOn,
  UNCALLED,
  UNKEYED,
  UNRAW,
  walk,
}
