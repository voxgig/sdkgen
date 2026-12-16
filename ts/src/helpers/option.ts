import Fs from 'node:fs'
import Path from 'node:path'

import { Aontu } from 'aontu'
import { each } from 'jostraca'
import { KIT } from '@voxgig/apidef'

import { SdkGenError } from '../utility'
import { anyOf, byExampleSpec, oneUnionPaths, optionalSpec, sentinel } from './canonSpec'
import { scaffoldFolder, schemaFile } from './shipped'


// An option, resolved: `path` is never empty, and a record derived from a
// feature names the feature and the key its source reads.
type OptionRecord = {
  name: string
  active: boolean
  path: string
  was: string[]
  type?: any
  default?: any
  required: boolean
  secret: boolean
  group: string
  desc: string
  reason: string
  target: string[]
  when?: { required: { desc: string } }
  feature?: string
  key?: string
  keys?: string[]
}

// A record as a target's generated table holds it. `home` is the generator's
// path where the model sets the option elsewhere. `was` lists only the
// earlier paths a caller is refused at, and `retired` is set where the
// record's own path is refused.
type OptionEntry = {
  id: string
  slot: number
  path: string
  home?: string
  was: string[]
  active: boolean
  required: boolean
  secret: boolean
  retired?: string
  default?: any
  feature?: string
  key?: string
}

// A declaration under `main.kit.optspec` or `main.kit.optdoc`, and the record
// to write in its place: '' where the declaration changes nothing.
type AdoptedOption = {
  from: string
  write: string
}

// A rule of option records that an option declared outside `main.kit.option`
// does not keep. The option is generated as before; the next major release
// refuses it.
type DeferredOption = {
  from: string
  path: string
  rule: string
}

// Where each record the model does not write under `main.kit.option` is
// declared, and the rules those records do not keep.
type Leniency = {
  from: Map<OptionRecord, string>
  deferred: DeferredOption[]
  broken: Set<OptionRecord>
}

type Adoption = AdoptedOption & { rec?: OptionRecord }


const S_CHILD = sentinel('CHILD')
const S_OPEN = sentinel('OPEN')
const S_NIL = sentinel('NIL')

// The concerns a record's `group` names, in the order an options table lists them.
const OPTION_GROUPS = ['credential', 'auth', 'endpoint', 'request', 'transport', 'policy',
  'redaction', 'extension', 'feature']

const WORD_RE = /^[A-Za-z][A-Za-z0-9]*$/


function isMap(v: any): boolean {
  return null != v && 'object' === typeof v && !Array.isArray(v)
}


function hasOwn(obj: any, key: string): boolean {
  return Object.prototype.hasOwnProperty.call(obj, key)
}


function clone(v: any): any {
  return undefined === v ? undefined : JSON.parse(JSON.stringify(v))
}


function isSentinel(v: any): boolean {
  return 'string' === typeof v && /^`\$/.test(v)
}


// Struct's own keys, and internal keys wrapped in double underscores, name no option.
function isOptionKey(key: string): boolean {
  return !isSentinel(key) && !/^__\w+__$/.test(key)
}


// A map whose keys a caller chooses.
function isCallerKeyed(spec: any): boolean {
  return isMap(spec) && (undefined !== spec[S_CHILD] || true === spec[S_OPEN])
}


function isFeaturePath(path: string): boolean {
  return path.startsWith('feature.')
}


// A key read from a declaration is one key of the path, dots and all, as it
// was before records.
function pathKeys(rec: OptionRecord): string[] {
  return rec.keys ?? rec.path.split('.')
}


function sameKeys(a: string[], b: string[]): boolean {
  return a.length === b.length && a.every((key, i) => key === b[i])
}


const DECLARED = Symbol('declared optspec')

// What the project wrote under `main.kit.optspec`, kept aside before the fact
// pass puts the assembled client spec there (`placeClientOptspec`).
function declaredOptspec(kit: any): Record<string, any> {
  if (!isMap(kit)) {
    return {}
  }
  if (!Object.prototype.hasOwnProperty.call(kit, DECLARED)) {
    // Configurable, or a proxy over the model may not wrap the value it returns.
    Object.defineProperty(kit, DECLARED, { value: isMap(kit.optspec) ? kit.optspec : {}, configurable: true })
  }
  return kit[DECLARED]
}


// Packaged targets read the client options' spec at `main.kit.optspec`.
function placeClientOptspec(kit: any, spec: Record<string, any>): void {
  // Only where the base model's records are, as its spec was before them.
  if (!isMap(kit?.option)) {
    return
  }
  declaredOptspec(kit)
  const client = clone(spec)
  delete client.feature
  kit.optspec = client
}


// The struct directives on `main.kit.optspec` as a whole.
function legacyRoot(kit: any): Record<string, any> {
  const spec = declaredOptspec(kit)
  return Object.fromEntries(Object.keys(spec).filter(isSentinel).map((key) => [key, clone(spec[key])]))
}


function refusal(msg: string): SdkGenError {
  return new SdkGenError('sdkgen options: ' + msg)
}


function broken(rec: OptionRecord, lenient: Leniency, msg: string): void {
  const from = lenient.from.get(rec)
  if (undefined === from) {
    throw refusal(msg)
  }
  lenient.deferred.push({ from, path: rec.path, rule: msg })
  lenient.broken.add(rec)
}


// A spec naming `$ONE` fails here rather than in every client at construction.
function checkedSpec<T>(label: string | undefined, spec: T, at: string = ''): T {
  const paths = oneUnionPaths(spec, at)
  if (0 < paths.length) {
    throw new SdkGenError((null == label ? '' : label + ': ') +
      'the struct spec names ' + sentinel('ONE') + ' at ' + paths.join(', ') +
      ', which validate refuses, so every client would fail at construction. ' +
      'Write [' + sentinel('ONE') + ', a, b] as [' + sentinel('NOF') +
      ', {min: 1}, a, b].')
  }

  return spec
}


// What a record places at its path. Without a type, a client option is typed
// by struct's own example, the default; a feature's option by `byExampleSpec`,
// since the feature fills its own defaults, at whatever path the model sets it.
function recordSpec(rec: OptionRecord): any {
  if (undefined !== rec.type) {
    return rec.type
  }
  return null != rec.feature || isFeaturePath(rec.path) ? byExampleSpec(rec.default) : rec.default
}


function declaredRecord(id: string, rec: any): OptionRecord {
  const out: OptionRecord = {
    name: id,
    active: false !== rec.active,
    path: 'string' === typeof rec.path && '' !== rec.path ? rec.path : id,
    was: Array.isArray(rec.was) ? [...rec.was] : [],
    required: true === rec.required,
    secret: true === rec.secret,
    group: 'string' === typeof rec.group ? rec.group : '',
    desc: 'string' === typeof rec.desc ? rec.desc : '',
    reason: 'string' === typeof rec.reason ? rec.reason : '',
    target: Array.isArray(rec.target) ? [...rec.target] : [],
  }
  if (undefined !== rec.type) {
    out.type = clone(rec.type)
  }
  if (undefined !== rec.default) {
    out.default = clone(rec.default)
  }
  const required = rec.when?.required?.desc
  if ('string' === typeof required && '' !== required) {
    out.when = { required: { desc: required } }
  }
  return out
}


// A project's record for a derived one changes only what it sets.
function overridden(base: OptionRecord, rec: any): OptionRecord {
  const own = declaredRecord(base.name, rec)
  const out: OptionRecord = { ...base }
  if (!own.active) {
    out.active = false
  }
  if ('string' === typeof rec.path && '' !== rec.path) {
    out.path = own.path
  }
  for (const field of ['was', 'target'] as const) {
    if (0 < own[field].length) {
      out[field] = own[field]
    }
  }
  for (const field of ['group', 'desc', 'reason'] as const) {
    if ('' !== own[field]) {
      out[field] = own[field]
    }
  }
  for (const field of ['required', 'secret'] as const) {
    if (own[field]) {
      out[field] = true
    }
  }
  if (undefined !== own.type) {
    out.type = own.type
  }
  if (undefined !== own.default) {
    out.default = own.default
  }
  if (undefined !== own.when) {
    out.when = own.when
  }
  return out
}


// One record per option the feature declares: `active` first, then
// `config.options`, then what only `config.optspec` declares. The path is the
// key the feature's source reads, and the id its canonical name.
function featureRecords(feat: any): OptionRecord[] {
  const fname = String(feat?.name)
  const config = isMap(feat?.config) ? feat.config : {}
  const options = isMap(config.options) ? config.options : {}
  const optspec = isMap(config.optspec) ? config.optspec : {}
  const block = isMap(feat?.option) ? feat.option : {}

  const keys = [
    'active',
    ...Object.keys(options).filter((k) => 'active' !== k),
    ...Object.keys(optspec).filter((k) => 'active' !== k && !hasOwn(options, k)),
  ]

  const taken = new Map<string, string>()
  return keys.map((key: string) => {
    const own = isMap(block[key]) ? block[key] : {}
    const canon = 'string' === typeof own.name && '' !== own.name ? own.name : key
    const id = 'feature.' + fname + '.' + canon
    if (taken.has(id)) {
      throw refusal('feature `' + fname + '` names both `' + taken.get(id) + '` and `' +
        key + '` `' + canon + '`; each option needs a name of its own.')
    }
    taken.set(id, key)

    const rec: OptionRecord = {
      name: id,
      active: true,
      path: 'feature.' + fname + '.' + key,
      was: [],
      required: false,
      secret: false,
      group: 'feature',
      desc: 'string' === typeof own.desc ? own.desc : '',
      reason: '',
      target: [],
      feature: fname,
      key,
    }
    if (key.includes('.')) {
      rec.keys = ['feature', fname, key]
    }
    if (hasOwn(optspec, key)) {
      rec.type = clone(optspec[key])
    }
    if (hasOwn(options, key)) {
      rec.default = clone(options[key])
    }
    else if ('active' === key) {
      rec.default = false
    }
    return rec
  })
}


function legacyLeaves(spec: any, path: string[] = []): [string[], any][] {
  const leaves: [string[], any][] = []
  for (const key of Object.keys(spec).filter(isOptionKey)) {
    if (0 === path.length && 'feature' === key) {
      continue
    }
    const at = [...path, key]
    const val = spec[key]
    if (isMap(val) && !isCallerKeyed(val) && 0 < Object.keys(val).filter(isOptionKey).length) {
      leaves.push(...legacyLeaves(val, at))
    }
    else {
      leaves.push([at, val])
    }
  }
  return leaves
}


// `<id>` stands for an id the project chooses.
function recordText(id: string | null, fields: Record<string, any>): string {
  const key = null == id ? '<id>' : WORD_RE.test(id) ? id : "'" + id + "'"
  return 'main: kit: option: ' + key + ': { ' + Object.entries(fields)
    .map(([field, val]: [string, any]) => field + ': ' + JSON.stringify(val)).join(', ') + ' }'
}


function newRecord(id: string, path: string): OptionRecord {
  return {
    name: id, active: true, path, was: [], required: false, secret: false,
    group: '', desc: '', reason: '', target: [],
  }
}


// `main.kit.optspec` and `main.kit.optdoc`, read as records. A declaration
// changes the active record set at its path, else adds one whose id is the
// path. Where a record set elsewhere already has that id, the key still names
// an option of its own, as it did before records, so its record takes the
// declaration as its id and the record to write takes an id the project chooses.
function adoptLegacy(records: OptionRecord[], kit: any, lenient: Leniency): Adoption[] {
  const found: { from: string, rec?: OptionRecord }[] = []
  const added = new Set<OptionRecord>()
  const ownId = new Set<OptionRecord>()
  const written = new Map<OptionRecord, Record<string, any>>()
  const before = new Map<OptionRecord, string>()

  const holder = (path: string) => records.find((rec) => rec.active && rec.path === path)

  const add = (keys: string[], from: string): OptionRecord => {
    const path = keys.join('.')
    const taken = records.some((rec) => rec.name === path)
    const rec = newRecord(taken ? from : path, path)
    if (keys.some((key) => key.includes('.'))) {
      rec.keys = keys
    }
    if (taken) {
      ownId.add(rec)
    }
    added.add(rec)
    records.push(rec)
    lenient.from.set(rec, from)
    return rec
  }

  const state = (rec: OptionRecord) =>
    JSON.stringify([rec.type, rec.default, rec.desc, rec.secret, rec.when])

  const adopt = (from: string, rec: OptionRecord, fields: Record<string, any>) => {
    if (!written.has(rec)) {
      written.set(rec, {})
      if (!added.has(rec)) {
        before.set(rec, state(rec))
      }
    }
    if (hasOwn(fields, 'type') || hasOwn(fields, 'default')) {
      delete rec.type
      delete rec.default
    }
    Object.assign(rec, fields)
    Object.assign(written.get(rec) as Record<string, any>, fields)
    found.push({ from, rec })
  }

  const optspec = declaredOptspec(kit)
  if (hasOwn(optspec, 'feature')) {
    found.push({ from: 'main.kit.optspec.feature' })
  }
  for (const [keys, val] of legacyLeaves(optspec)) {
    const from = 'main.kit.optspec.' + keys.join('.')
    const rec = records.find((r) => r.active && sameKeys(pathKeys(r), keys))
    adopt(from, rec ?? add(keys, from), isSentinel(val) || isMap(val) || (Array.isArray(val) && isSentinel(val[0])) ?
      { type: clone(val) } : { default: clone(val) })
  }

  if (isMap(kit.optdoc)) {
    for (const path of Object.keys(kit.optdoc)) {
      const from = 'main.kit.optdoc.' + path
      const doc = isMap(kit.optdoc[path]) ? kit.optdoc[path] : {}
      const fields: Record<string, any> = {}
      let rec = holder(path)
      if (undefined === rec) {
        // A description of nothing the spec holds, or of a block of options.
        if (!records.some((r) => r.active && r.path.startsWith(path + '.'))) {
          found.push({ from })
          continue
        }
        rec = add(path.split('.'), from)
        fields.type = {}
      }
      if ('string' === typeof doc.desc && '' !== doc.desc) {
        fields.desc = doc.desc
      }
      if (true === doc.credential) {
        fields.secret = true
      }
      if ('string' === typeof doc.required && '' !== doc.required) {
        fields.when = { required: { desc: doc.required } }
      }
      adopt(from, rec, fields)
    }
  }

  // One write per record, and none where the record is as the generator defines it.
  const write = (rec: OptionRecord): string => {
    const fields = written.get(rec) as Record<string, any>
    return before.get(rec) === state(rec) ? '' :
      ownId.has(rec) ? recordText(null, { path: rec.path, ...fields }) : recordText(rec.name, fields)
  }
  return found.map(({ from, rec }) =>
    undefined === rec ? { from, write: '' } : { from, write: write(rec), rec })
}


let vendoredStruct: any = null


// The struct port the js target vendors: what a client validates with.
function structValidate(data: any, spec: any): string[] {
  if (null == vendoredStruct) {
    vendoredStruct =
      require(Path.join(scaffoldFolder(), 'tm', 'js', 'src', 'utility', 'StructUtility.js'))
  }
  const errs: any[] = []
  try {
    vendoredStruct.validate(clone(data), clone(spec), { errs })
  }
  catch (err: any) {
    errs.push(err?.message ?? String(err))
  }
  return errs.map(String)
}


function checkRecord(rec: OptionRecord, lenient: Leniency): void {
  if (undefined === rec.type && undefined === rec.default) {
    throw refusal('option `' + rec.name + '` has neither a type nor a default; give it one.')
  }
  checkedSpec('sdkgen options: option `' + rec.name + '`', recordSpec(rec), rec.path)
  if (undefined === rec.type || undefined === rec.default) {
    return
  }
  // The spec carries the type, and the default would reach no client.
  if (!isFeaturePath(rec.path)) {
    broken(rec, lenient, 'option `' + rec.name + '` has both a type and a default. A client option ' +
      'has one: a default is its type as well, by example, and no target starts a client from the ' +
      'default of an option with a type.')
    return
  }
  const errs = structValidate({ value: rec.default }, { value: rec.type })
  if (0 < errs.length) {
    broken(rec, lenient, 'option `' + rec.name + '`: the default ' + JSON.stringify(rec.default) +
      ' does not validate against the type: ' + errs.join(' '))
  }
}


// Where a caller sets an active option must be a place of its own, reached
// through maps, outside any map whose keys a caller chooses, in words.
function checkOptionPaths(
  records: OptionRecord[], features: Record<string, any>, lenient: Leniency,
): void {
  const active = records.filter((rec) => rec.active)
  const byKeys = new Map<string, OptionRecord>()
  const at = (keys: string[]) => byKeys.get(JSON.stringify(keys))

  for (const rec of active) {
    const keys = pathKeys(rec)
    const bad = keys.find((seg: string) => !WORD_RE.test(seg))
    if (undefined !== bad) {
      broken(rec, lenient, 'option `' + rec.name + '` is set at `' + rec.path + '`, and `' + bad +
        '` is not a word: each segment of a path is letters and digits, starting with a letter.')
    }
    const other = at(keys)
    if (undefined !== other) {
      throw refusal('options `' + other.name + '` and `' + rec.name + '` are both set at `' +
        rec.path + '`; an active option needs a path of its own.')
    }
    byKeys.set(JSON.stringify(keys), rec)
  }

  for (const rec of active) {
    const keys = pathKeys(rec)
    for (let i = 1; i < keys.length; i++) {
      const holder = at(keys.slice(0, i))
      // Down the holder's own type, until a record of its own takes over.
      let node = undefined === holder ? undefined : recordSpec(holder)
      for (let j = i; undefined !== holder; j++) {
        const where = keys.slice(0, j).join('.')
        const what = j === i ? 'option `' + holder.name + '` at `' + where + '`' :
          '`' + where + '` in the type of option `' + holder.name + '`'
        if (!isMap(node)) {
          throw refusal('option `' + rec.name + '` is set at `' + rec.path + '`, through ' + what +
            ', which is not a map.')
        }
        if (isCallerKeyed(node)) {
          broken(rec, lenient, 'option `' + rec.name + '` is set at `' + rec.path + '`, under ' + what +
            ', whose keys a caller chooses.')
          break
        }
        if (keys.length - 1 === j || undefined === node[keys[j]] || undefined !== at(keys.slice(0, j + 1))) {
          break
        }
        node = node[keys[j]]
      }
      if (2 === i && 'feature' === keys[0] && rec.feature !== keys[1] &&
        false === features[keys[1]]?.config?.strict) {
        throw refusal('option `' + rec.name + '` is set at `' + rec.path + '`, under feature `' +
          keys[1] + '`, whose keys a caller chooses.')
      }
    }
  }
}


function activeFeatures(kit: any): Record<string, any> {
  const feature = isMap(kit?.feature) ? kit.feature : {}
  return Object.fromEntries(Object.keys(feature).sort()
    .filter((name: string) => isMap(feature[name]) && false !== feature[name].active)
    .map((name: string) => [name, feature[name]]))
}


function featureFrom(name: string, feat: any, key: string): string {
  const options = isMap(feat?.config?.options) ? feat.config.options : {}
  const optspec = isMap(feat?.config?.optspec) ? feat.config.optspec : {}
  const at = !hasOwn(options, key) && hasOwn(optspec, key) ? 'optspec' : 'options'
  return 'main.kit.feature.' + name + '.config.' + at + '.' + key
}


// Every option of the model: its records, the legacy declarations read as
// records, and a record per option of each active feature. A record that
// could not validate or be placed is refused where the model writes it under
// `main.kit.option`, and deferred where it is declared anywhere else.
function resolveOptions(model: any): {
  records: OptionRecord[], adopted: AdoptedOption[], deferred: DeferredOption[]
} {
  const kit = isMap(model?.main?.[KIT]) ? model.main[KIT] : {}
  const declared = isMap(kit.option) ? kit.option : {}
  const features = activeFeatures(kit)
  const lenient: Leniency = { from: new Map(), deferred: [], broken: new Set() }

  const derived = new Map<string, OptionRecord>()
  const declaredIn = new Map<string, string>()
  for (const [name, feat] of Object.entries(features)) {
    for (const rec of featureRecords({ ...feat, name: feat.name ?? name })) {
      derived.set(rec.name, rec)
      declaredIn.set(rec.name, featureFrom(name, feat, rec.key as string))
    }
  }

  const records: OptionRecord[] = []
  for (const id of Object.keys(declared).sort()) {
    if (!isMap(declared[id])) {
      continue
    }
    const base = derived.get(id)
    if (undefined === base) {
      records.push(declaredRecord(id, declared[id]))
    }
    else {
      derived.set(id, overridden(base, declared[id]))
    }
  }
  for (const [id, rec] of derived) {
    if (!isMap(declared[id])) {
      lenient.from.set(rec, declaredIn.get(id) as string)
    }
  }

  // Such a record names no option, as before records, and a declaration at its
  // path adds one of its own.
  for (const rec of records.filter((r) => undefined === r.type && undefined === r.default)) {
    lenient.deferred.push({ from: 'main.kit.option.' + rec.name, path: rec.path,
      rule: 'option `' + rec.name + '` has neither a type nor a default, so it is not an option.' })
    records.splice(records.indexOf(rec), 1)
  }
  const adopted = adoptLegacy(records, kit, lenient)
  for (const key of Object.keys(legacyRoot(kit))) {
    lenient.deferred.push({ from: 'main.kit.optspec.' + key, path: '', rule: key +
      ' applies to the client options as a whole, and no record can declare it.' })
  }
  records.sort((a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : 0)
  records.push(...derived.values())

  records.forEach((rec) => checkRecord(rec, lenient))
  checkOptionPaths(records, features, lenient)

  return {
    records,
    adopted: adopted.filter((a) => undefined === a.rec || !lenient.broken.has(a.rec))
      .map(({ from, write }) => ({ from, write })),
    deferred: lenient.deferred,
  }
}


function optionRecords(model: any): OptionRecord[] {
  return resolveOptions(model).records
}


function place(at: any, keys: string[], value: any): void {
  let node = at
  for (const key of keys.slice(0, -1)) {
    if (!isMap(node[key])) {
      node[key] = {}
    }
    node = node[key]
  }
  const last = keys[keys.length - 1]
  node[last] = isMap(node[last]) && isMap(value) ? { ...value, ...node[last] } : value
}


function optionalAt(at: any, keys: string[]): void {
  let node = at
  for (const key of keys.slice(0, -1)) {
    if (!isMap(node[key])) {
      return
    }
    node = node[key]
  }
  const last = keys[keys.length - 1]
  node[last] = optionalSpec(node[last])
}


function sorted(spec: any): any {
  if (Array.isArray(spec)) {
    return spec.map(sorted)
  }
  if (!isMap(spec)) {
    return spec
  }
  return Object.fromEntries(Object.keys(spec).sort().map((key) => [key, sorted(spec[key])]))
}


function carried(rec: OptionRecord, target?: string): boolean {
  return rec.active && (null == target || 0 === rec.target.length || rec.target.includes(target))
}


// A feature's own options: each record placed at its key, every one optional,
// since a caller names only those to change.
function featureSpec(feat: any, records: OptionRecord[], target?: string): Record<string, any> {
  const spec: Record<string, any> = {}
  if (false === feat?.config?.strict) {
    spec[S_OPEN] = true
  }

  const prefix = 'feature.' + feat.name + '.'
  const own: Record<string, any> = {}
  for (const rec of records) {
    if (carried(rec, target) && rec.path.startsWith(prefix)) {
      place(own, pathKeys(rec).slice(2), clone(recordSpec(rec)))
    }
  }
  for (const [key, val] of Object.entries(own)) {
    spec[key] = optionalSpec(val)
  }

  return spec
}


// The validation spec: each client option at its path, in name order, then
// the feature map, open to a name the model does not declare. `root` holds
// the directives of `main.kit.optspec` as a whole.
function assembleOptionSpec(
  records: OptionRecord[], features: Record<string, any>, target?: string,
  root: Record<string, any> = {},
): Record<string, any> {
  const client: Record<string, any> = clone(root)
  const order = records.filter((rec) => carried(rec, target) &&
    'feature' !== rec.path && !isFeaturePath(rec.path))
    .sort((a, b) => a.path < b.path ? -1 : a.path > b.path ? 1 : 0)
  const moved: string[][] = []
  for (const rec of order) {
    place(client, pathKeys(rec), clone(recordSpec(rec)))
    if (null != rec.feature) {
      moved.push(pathKeys(rec))
    }
  }
  // A feature's option the model moves stays optional, as in `featureSpec`.
  // Wrapped once all are placed, deepest first, so an option placed beneath
  // one merges into its map rather than replacing the union.
  for (const keys of moved.sort((a, b) => b.length - a.length)) {
    optionalAt(client, keys)
  }

  const spec: Record<string, any> = sorted(client)

  const feature: Record<string, any> = {
    [S_CHILD]: {
      [S_OPEN]: true,
      active: anyOf([sentinel('BOOLEAN'), S_NIL]),
    },
  }
  each(features).forEach((f: any) => {
    if (null == f || null == f.name || false === f.active) {
      return
    }
    feature[f.name] = anyOf([featureSpec(f, records, target), S_NIL])
  })
  spec.feature = feature

  return spec
}


// One entry per record the target carries, active or not, in id order. An
// option that is off reads its default, the config's where it held one. A
// `was` path is refused only where no active option is set at, under or over
// it, so the refusal replaces one validation makes; and a retired option only
// where the generator has it on.
function tableEntries(
  records: OptionRecord[], features: string[], target: string, off: Map<string, any> = new Map(),
  bound: Set<string> = new Set(),
): OptionEntry[] {
  const shipped = generatorRecords()
  const held = records
    .filter((rec) => (null == rec.feature || features.includes(rec.feature)) &&
      (0 === rec.target.length || rec.target.includes(target)))
    .sort((a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : 0)

  const live = held.filter((rec) => rec.active).map((rec) => rec.path)
  const free = (path: string) => !live.some((at) =>
    at === path || at.startsWith(path + '.') || path.startsWith(at + '.'))

  return held.map((rec, slot) => {
    const home = !rec.active ? undefined : null != rec.feature ?
      'feature.' + rec.feature + '.' + rec.key :
      shipped.get(rec.name)?.active ? shipped.get(rec.name)?.path : undefined
    const entry: OptionEntry = {
      id: rec.name, slot, path: rec.path,
      ...(null == home || home === rec.path ? {} : { home }),
      was: rec.active ? rec.was.filter((path) => path !== rec.path && free(path)) : [],
      // A credential a scheme takes is the auth switch's to demand, not its record's.
      active: rec.active, required: rec.active && rec.required && !bound.has(rec.path),
      secret: rec.secret,
    }
    if (!rec.active) {
      if (false !== shipped.get(rec.name)?.active && free(rec.path)) {
        entry.retired = rec.reason
      }
      const dflt = off.has(rec.name) ? off.get(rec.name) : rec.default
      if (undefined !== dflt) {
        entry.default = clone(dflt)
      }
    }
    if (null != rec.feature) {
      entry.feature = rec.feature
      entry.key = rec.key
    }
    return entry
  })
}


// The paths a declared scheme authenticates with, the primary's and each
// alternative's, as the fact pass decided them.
function schemeBound(kit: any): Set<string> {
  const schemes = Array.isArray(kit?.fact?.schemes) ? kit.fact.schemes : []
  return new Set([kit?.fact?.auth?.needs, ...schemes.map((s: any) => s?.needs)]
    .flatMap((needs: any) => Array.isArray(needs) ? needs : [])
    .filter((path: any) => 'string' === typeof path))
}


let shipped: Map<string, { path: string, active: boolean }> | null = null

// Each option the base model defines: where it puts it, and whether it is on.
function generatorRecords(): Map<string, { path: string, active: boolean }> {
  if (null == shipped) {
    const path = schemaFile()
    const errs: any[] = []
    const model = new Aontu().generate(Fs.readFileSync(path, 'utf8'), { path, errs })
    const option = isMap(model?.main?.[KIT]?.option) ? model.main[KIT].option : {}
    shipped = new Map(Object.keys(option).filter((id) => isMap(option[id])).map((id) => [id, {
      path: 'string' === typeof option[id].path && '' !== option[id].path ? option[id].path : id,
      active: false !== option[id].active,
    }]))
  }
  return shipped
}


// The active records a project sets somewhere other than where the generator
// does, each with the generator's path.
function renamedRecords(records: OptionRecord[]): { rec: OptionRecord, from: string }[] {
  const base = generatorRecords()
  return records.filter((rec) => rec.active).map((rec) => ({
    rec, from: null != rec.feature ? 'feature.' + rec.feature + '.' + rec.key : base.get(rec.name)?.path,
  })).filter((moved): moved is { rec: OptionRecord, from: string } =>
    null != moved.from && moved.rec.path !== moved.from)
}


// The defaults a generated config holds, each moved to where the project sets
// its option, for a target that reads options through the table. A default
// whose option is off leaves the config, as the spec does not hold it;
// what left is returned by id, as the value the target reads in its place.
function placeDefaults(
  records: OptionRecord[], options: any, feature: Record<string, any>, target: string,
): Map<string, any> {
  const byId = new Map(records.map((rec) => [rec.name, rec]))
  const at = new Map<string, string>()
  for (const [id, gen] of generatorRecords()) {
    if (gen.active) {
      at.set(gen.path, id)
    }
  }
  const held = (path: string) => records.some((rec) => carried(rec, target) && rec.path === path)
  const off = new Map<string, any>()
  const moves: [any, string[], any][] = []

  const take = (rec: OptionRecord, from: string, node: any, key: string, into: any) => {
    if (carried(rec, target) && rec.path === from) {
      return
    }
    if (!carried(rec, target) && held(from)) {
      return
    }
    const val = node[key]
    delete node[key]
    if (carried(rec, target)) {
      moves.push([into, rec.path.split('.'), val])
    }
    else {
      off.set(rec.name, val)
    }
  }

  const visit = (node: any, path: string[]) => {
    for (const key of Object.keys(node)) {
      const from = [...path, key].join('.')
      const rec = byId.get(at.get(from) ?? '')
      const holder = [...at.keys()].some((p) => p.startsWith(from + '.'))
      if (holder && isMap(node[key])) {
        visit(node[key], [...path, key])
        if (null != rec && !(carried(rec, target) && rec.path === from) &&
          0 === Object.keys(node[key]).length) {
          delete node[key]
        }
      }
      else if (null != rec) {
        take(rec, from, node, key, options)
      }
    }
  }
  visit(options, [])

  for (const fname of Object.keys(feature)) {
    const fopts = feature[fname]?.options
    if (!isMap(fopts)) {
      continue
    }
    for (const key of Object.keys(fopts)) {
      const rec = records.find((r) => fname === r.feature && key === r.key)
      if (null != rec) {
        take(rec, 'feature.' + fname + '.' + key, fopts, key, fopts)
      }
    }
  }

  // A feature's option moved within the feature stays among its defaults.
  for (const [into, keys, val] of moves) {
    const prefix = into !== options ? 2 : 0
    if (0 < prefix && !(feature[keys[1]]?.options === into && 'feature' === keys[0])) {
      place(options, keys, val)
    }
    else {
      place(into, keys.slice(prefix), val)
    }
  }
  return off
}


function warnAdoptedOptions(model: any, log: any): AdoptedOption[] {
  const { adopted, deferred } = resolveOptions(model)
  if (null == log?.warn) {
    return adopted
  }

  if (0 < adopted.length) {
    const writes = new Map<string, string[]>()
    for (const { from, write } of adopted.filter((a) => '' !== a.write)) {
      writes.set(write, [...(writes.get(write) ?? []), from])
    }
    const idle = adopted.filter((a) => '' === a.write).map((a) => a.from)
    const own = [...writes.keys()].filter((write) => write.startsWith('main: kit: option: <id>:')).length
    log.warn({
      point: 'option-adopted', adopted,
      note: 'the model declares client options under main.kit.optspec or ' +
        'main.kit.optdoc, which are read as option records until the next major ' +
        'release refuses them.' +
        (0 < writes.size ? ' Write each as a record in its place: ' +
          [...writes].map(([write, from]) => write + ' (for ' + from.join(', ') + ')')
            .join('; ') + '.' : '') +
        (1 === own ? ' <id> is an id of your own' : 1 < own ? ' Each <id> is a different id of your own' : '') +
        (0 < own ? ', for a key that is the id of an option the generator defines.' : '') +
        (0 < idle.length ? ' Remove ' + idle.join(', ') +
          (1 === idle.length ? ', which changes nothing.' : ', which change nothing.') : ''),
    })
  }

  if (0 < deferred.length) {
    const rules = new Map<string, string[]>()
    for (const { from, rule } of deferred) {
      rules.set(from, [...(rules.get(from) ?? []), rule])
    }
    log.warn({
      point: 'option-deferred', deferred,
      note: 'these options break a rule of option records and are generated as ' +
        'before; the next major release refuses them. ' +
        [...rules].map(([from, rule]) => from + ': ' + rule.join(' ')).join(' '),
    })
  }

  return adopted
}


export type {
  AdoptedOption,
  DeferredOption,
  OptionEntry,
  OptionRecord,
}

export {
  OPTION_GROUPS,
  activeFeatures,
  assembleOptionSpec,
  checkedSpec,
  featureRecords,
  featureSpec,
  isOptionKey,
  legacyRoot,
  optionRecords,
  pathKeys,
  placeClientOptspec,
  placeDefaults,
  recordSpec,
  renamedRecords,
  resolveOptions,
  schemeBound,
  tableEntries,
  warnAdoptedOptions,
}
