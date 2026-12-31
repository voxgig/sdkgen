
import { SDK, config } from '../..'
import { OPTION } from '../../dist/Schema'

const TEST_JSON_FILE = '../SDKREL/.sdk/test/test.json'


// Each option the model sets elsewhere than the generator: from where, to where.
const MOVED = Object.values(OPTION).filter((entry) => null != entry.home)
const deepest = (a: string[], b: string[]) => b[0].split('.').length - a[0].split('.').length
const TO_PATH = MOVED.map((entry) => [entry.home as string, entry.path]).sort(deepest)
const TO_HOME = MOVED.map((entry) => [entry.path, entry.home as string]).sort(deepest)

const plain = (val: any): boolean => null != val && 'object' === typeof val &&
  [Object.prototype, null].includes(Object.getPrototypeOf(val))

// The option ids the first set binds, a key or user slot before a secret.
const SLOTS = ['key', 'token', 'user', 'id', 'pass', 'secret']
const BOUND: string[] = null != (config as any).sets?.[0] ? setIds((config as any).sets[0]) :
  slotIds(((config as any).schemes || [])[0])

// Each option by its id, and each active one by each path it was set at. A
// former path several options list names the one the first scheme binds, else
// the first.
const ENTRIES: any[] = Object.keys(OPTION).map((id) => ({ id, ...(OPTION as any)[id] }))
const BYNAME: Record<string, any> = {}
for (const entry of ENTRIES) { BYNAME[entry.id] = entry }
const claims = (e: any) => BOUND.includes(e.id) ? 0 : 1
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
const BYKEY: Record<string, string> = {}
for (const entry of ENTRIES.filter((e) => e.active && null != e.feature)) {
  const key = 'feature.' + entry.feature + '.' + entry.key
  if (null == BYNAME[key]) { BYKEY[key] = entry.id }
}


// Options a test writes at the generator's paths, at this SDK's, with each required one.
function atPath(opts?: any): any {
  return filled(cleared(asGiven(opts)))
}


// The same with nothing added: for a test whose subject is an option left out.
function asGiven(opts: any): any {
  return moved(opts, TO_PATH)
}


// Options this SDK hands back, where the generator sets them.
function atHome(opts: any): any {
  return moved(opts, TO_HOME)
}


// Where this SDK sets an option a test names by its id or by a path it was
// set at, and back. A name no option has, beneath one that has, follows it.
function pathOf(name: string): string {
  const head = NAMES.filter((n) => name === n || name.startsWith(n + '.'))
    .sort((a, b) => b.length - a.length)[0]
  return null == head ? renamed(name, TO_PATH) : BYNAME[head].path + name.slice(head.length)
}

function homeOf(path: string): string {
  return renamed(path, TO_HOME)
}

function renamed(path: string, moves: string[][]): string {
  const move = moves.filter(([from]) => path === from || path.startsWith(from + '.'))
    .sort((a, b) => b[0].length - a[0].length)[0]
  return null == move ? path : move[1] + path.slice(move[0].length)
}


// Deepest first, each value leaves the maps it emptied and merges into a map
// already at its new path.
function moved(opts: any, moves: string[][]): any {
  return 0 === moves.length ? opts : changed(opts, (out: any) => {
    for (const [from, to] of moves) {
      const val = take(out, from.split('.'))
      if (undefined !== val) {
        put(out, to.split('.'), val)
      }
    }
  })
}


// Options less each retired one they only clear, which this SDK refuses in any form.
function cleared(opts: any): any {
  return 0 === RETIRED.length ? opts : changed(opts, (out: any) => {
    for (const { path } of RETIRED) {
      if ([false, ''].includes(walk(out, path))) { take(out, path.split('.')) }
    }
  })
}


// Options at their paths, with the example of each required one a live client lacks but
// those at `left`: a feature's where it is on, a scheme's of the set their credential chooses.
function filled(opts: any, ...left: any[]): any {
  return 0 === ASKED.length ? opts : changed(opts ?? {}, (out: any) => {
    const mocked = ['test.active', 'feature.test.active'].some((id) => true === walk(out, pathOf(id)))
    for (const { id, path, feature, example } of mocked ? [] : ASKED) {
      if (!left.includes(path) && vacant(out, path) && (null == feature || turnedOn(out, feature))) {
        put(out, path.split('.'), copy('auth.scheme' === id && setOf(out)?.name || example))
      }
    }
  })
}


function vacant(node: any, path: string): boolean {
  for (const key of path.split('.')) {
    if (!plain(node)) { break }
    node = node[key]
  }
  return undefined === node
}


let defaults: any


function turnedOn(opts: any, name: string): boolean {
  const path = pathOf('feature.' + name + '.active')
  return true === (walk(opts, path) ?? walk(defaults ??= (SDK as any).test().options(), path))
}


// A copy of options, changed while a feature list is the map it names.
function changed(opts: any, change: (out: any) => void): any {
  if (!plain(opts)) {
    return opts
  }
  const out = copy(opts)
  const list: any[] | undefined = Array.isArray(out.feature) ? out.feature : undefined
  const named = (item: any) => plain(item) && 'string' === typeof item.name
  if (null != list) {
    out.feature = Object.fromEntries(list.filter(named)
      .map(({ name, ...rest }: any) => [name, copy(rest)]))
  }
  change(out)
  if (null != list) {
    const fmap = plain(out.feature) ? out.feature : {}
    out.feature = [
      ...list.map((item: any) => named(item) ? { name: item.name, ...(fmap[item.name] || {}) } : item),
      ...Object.keys(fmap).filter((name) => !list.some((item) => named(item) && name === item.name))
        .map((name) => ({ name, ...fmap[name] })),
    ]
  }
  return out
}


function copy(val: any): any {
  return plain(val) ? Object.fromEntries(Object.entries(val).map(([k, v]) => [k, copy(v)])) : val
}


function take(node: any, keys: string[]): any {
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


function put(node: any, keys: string[], val: any): void {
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
function credential(value: any, second?: any, scheme?: any): any {
  const opts: any = {}
  const ids = null == scheme ? BOUND : slotIds(scheme)
  ids.forEach((id, i) => {
    const val = 0 === i ? value : 1 === i ? second : undefined
    if (undefined !== val) { place(opts, settingPath(id), val) }
  })
  return opts
}

function settingPath(id: string): string {
  const entry: any = (OPTION as any)[id]
  return entry?.home ?? entry?.path ?? id
}


function define(node: any, key: string, value: any) {
  Object.defineProperty(node, key, { value, enumerable: true, writable: true, configurable: true })
}

// A value at a dotted path, merged with a map already there unless it replaces it.
function place(node: any, path: string, value: any, replace = false) {
  const keys = path.split('.')
  for (const key of keys.slice(0, -1)) {
    if (!plain(node[key]) || !Object.prototype.hasOwnProperty.call(node, key)) { define(node, key, {}) }
    node = node[key]
  }
  const last = keys[keys.length - 1]
  const here = Object.prototype.hasOwnProperty.call(node, last) ? node[last] : undefined
  define(node, last, !replace && plain(here) && plain(value) ? { ...here, ...value } : value)
}

const kindOf = (val: any): string => null === val ? 'null' : Array.isArray(val) ? 'list' :
  plain(val) ? 'map' : typeof val

// A corpus value in a former form, given to `into` in today's; true where it was one.
// A map holding keys no option has replaced a scalar: a number sets each leaf; a string
// sets a list of its comma-separated parts, or a number; null switches it off.
function former(name: string, value: any, into: (name: string, value: any) => void): boolean {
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
function translated(opts: any): any {
  const out: any = {}
  const visit = (node: any, prefix: string, into: (name: string, value: any) => void) => {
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
  const at = (name: string) => pathOf(BYKEY[name] ?? name)
  const feature = Array.isArray(opts?.feature) ? opts.feature : undefined
  visit(null == feature ? opts || {} : { ...opts, feature: undefined }, '',
    (name, value) => place(out, at(name), value))
  if (null != feature) {
    const block = pathOf('feature') + '.'
    place(out, pathOf('feature'), feature.map((item: any) => {
      if (!plain(item) || 'string' !== typeof item.name) { return item }
      const entry: any = {}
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
function extendedClient(opts: any): any {
  const placed = atPath(opts)
  if (null == OPTION.extend?.retired || !Array.isArray(placed?.extend)) {
    return new (SDK as any)(placed)
  }
  const { extend, ...rest } = placed
  const client: any = new (SDK as any)(rest)
  for (const f of extend) {
    if (true === f?.active) {
      client._utility.featureAdd(client._rootctx, f)
    }
  }
  return client
}


// A message naming an option by a former name, renamed as this SDK sets it.
function renamedText(text: string): string {
  return QUOTED.reduce((out, name) => out.replace(new RegExp('(?<![\\w.$])' +
    name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '(?![\\w$])', 'g'), BYNAME[name].path), text)
}


function walk(node: any, path: string): any {
  return path.split('.').reduce((at: any, key: string) => plain(at) ? at[key] : undefined, node)
}

// The set a client of these options (at their paths) uses, and the scheme of
// a set of one. A set is chosen by the values its schemes' slots hold too.
function setOf(opts: any = {}): any {
  const scope: any = {}
  const slots: string[] = ((config as any).sets || []).flatMap((set: any) =>
    set.scheme.flatMap((s: any) => Object.values(s.slot || {})))
  for (const id of new Set(['auth.active', 'auth.scheme', 'server.name', 'base', ...slots])) {
    const val = walk(opts, pathOf(id))
    if (undefined !== val) place(scope, pathOf(id), val)
  }
  const name = walk((SDK as any).test({}, scope).options(), pathOf('auth.scheme'))
  return ((config as any).sets || []).find((s: any) => name === s.name)
}

function schemeOf(opts: any = {}): any {
  const set = setOf(opts)
  return 1 === set?.scheme?.length ?
    ((config as any).schemes || []).find((s: any) => set.scheme[0].name === s.name) : undefined
}

// Whether a client of these options would sign.
function signs(opts: any = {}): boolean {
  return (setOf(opts)?.scheme || []).some((s: any) => 'hmac' === s.kind)
}


// The kinds of scheme that place a credential, and those that send it as given.
const PLACING = ['apikey', 'bearer', 'basic']
const RAW = ['apikey', 'bearer']

// A scheme's options by slot, the credential's slot first.
function slotIds(scheme: any): string[] {
  return Object.entries(scheme?.slot || {})
    .sort((a, b) => SLOTS.indexOf(a[0]) - SLOTS.indexOf(b[0])).map(([, id]) => id as string)
}

// A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
function setIds(set: any): string[] {
  const ids: string[] = []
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
function keyed(opts: any = {}, kinds: string[] = PLACING): any {
  const schemes: any[] = (config as any).schemes || []
  const set = setOf(opts)
  const chosen = schemeOf(opts)
  if (null == set) {
    return opts
  }
  const held = (ids: string[]) => ids.some((id) => undefined !== walk(opts, OPTION[id].path))
  const own = null == chosen ? setIds(set) : slotIds(chosen)
  const given = held(own) ? undefined : ((config as any).sets || [])
    .flatMap((s: any) => s.scheme).find((s: any) => kinds.includes(s.kind) && held(slotIds(s)))
  if (kinds.includes(chosen?.kind) && null == given) {
    return opts
  }
  const alone = ((config as any).sets || []).filter((s: any) => 1 === s.scheme.length)
    .map((s: any) => s.scheme[0].name)
  const where = (s: any) => s?.auth?.in || 'header'
  const scheme = schemes.find((s: any) => alone.includes(s.name) && kinds.includes(s.kind) &&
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
function signed(opts: any = {}): any {
  if (null == (config as any).feature?.hmac || !signs(opts)) {
    return opts
  }
  return { ...opts, feature: { ...(opts.feature || {}), hmac: { ...(opts.feature?.hmac || {}), active: true } } }
}


function endpoints(opnames: string[]): { entity: string, op: string, point: any }[] {
  const entities: any = (config as any).entity ?? {}
  return Object.keys(entities).sort().flatMap((entity) => opnames.flatMap((op) =>
    (entities[entity].op?.[op]?.points ?? []).map((point: any) => ({ entity, op, point }))))
}

// What this SDK can be asked: its lists and loads, or its writes where it declares neither.
const READS = endpoints(['list', 'load'])
const ASKABLE = 0 < READS.length ? READS : endpoints(['remove', 'update', 'patch', 'create'])

const UNCALLED = 0 === ASKABLE.length ? 'this SDK declares no operation to call' : false

const SAMPLE: Record<string, any> = { INTEGER: 1, NUMBER: 1, BOOLEAN: true }

// What a call has to give an endpoint: each argument it requires, by its type, any
// other name that chooses the endpoint but one the client sends, and its action.
function neededArgs(point: any): any {
  const routed: any[] = ['query', 'header', 'cookie'].flatMap((kind) => point.args?.[kind] ?? [])
  const args: any = {}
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
function calls(client: any): { entity: string, op: string, run: () => Promise<any> }[] {
  const accessor: Record<string, string> = {}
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
async function finishes(call: Promise<any>): Promise<any> {
  let timer: any
  const late = new Promise((_resolve, reject) => {
    timer = setTimeout(() => reject(new Error('the call did not end')), 10000)
  })
  try { return await Promise.race([call, late]) }
  finally { clearTimeout(timer) }
}


export {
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
