import Fs from 'node:fs'

import { Aontu } from 'aontu'
import { each } from 'jostraca'
import { KIT } from '@voxgig/apidef'

import { SdkGenError } from '../utility'
import {
  anyOf, byExampleSpec, oneUnionPaths, optionalSpec, plainValue, sentinel,
} from './canonSpec'
import { schemaFile } from './shipped'
import { validate } from '../vendor/StructUtility'


// An option, resolved: `path` is never empty, and a record derived from a
// feature names the feature and the key its source reads.
type OptionRecord = {
  name: string
  active: boolean
  path: string
  was: string[]
  type?: any
  default?: any
  // What a document's example and a generated test give the option where the
  // model requires it and no client starts it; null for a value no JSON can write.
  example?: any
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
  // A credential no scheme, binding or feature of the SDK reads, and what a
  // caller who sets a scheme's is told; '' for a feature's.
  unused?: string
  // A value of the option's former type: `at` is where a caller gave it, where
  // that is not the path, as a number where the path now holds a map.
  retyped?: Retyped
  // The key a feature reads this client option's value under.
  serves?: { feature: string, key: string }
}

type Retyped = {
  at?: string
  from: string
  was: string
  form: string
}

// A value a caller gave in a former form, refused before validation where
// the value at `at` is of the JSON kind `from`.
type Earlier = {
  at: string
  from: string
  code: 'option_moved' | 'option_retyped'
  text: string
}

// A record as a target's generated table holds it. `home` is the generator's
// path where the model sets the option elsewhere. `was` lists only the
// earlier paths a caller is refused at, and `retired` or `unused` is set
// where the record's own path is refused, with the reason.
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
  unused?: string
  earlier?: Earlier
  default?: any
  example?: any
  feature?: string
  key?: string
}

// A declaration under `main.kit.optspec` or `main.kit.optdoc`, and the record
// to write in its place: '' where the declaration changes nothing.
type AdoptedOption = {
  from: string
  write: string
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
// pass puts the assembled client spec there (`placeClientOptspec`). A copy of
// a model the pass ran over holds that spec, which no project wrote.
function declaredOptspec(kit: any): Record<string, any> {
  if (!isMap(kit)) {
    return {}
  }
  if (!Object.prototype.hasOwnProperty.call(kit, DECLARED)) {
    const own = isMap(kit.optspec) ? kit.optspec : {}
    const placed = isMap(kit.fact?.optspec) ? clone(kit.fact.optspec) : undefined
    if (undefined !== placed) {
      delete placed.feature
    }
    const value = undefined !== placed && JSON.stringify(own) === JSON.stringify(placed) ? {} : own
    // Configurable, or a proxy over the model may not wrap the value it returns.
    Object.defineProperty(kit, DECLARED, { value, configurable: true })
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


function broken(msg: string): never {
  throw refusal(msg)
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
  if (undefined !== rec.example) {
    out.example = clone(rec.example)
  }
  const required = rec.when?.required?.desc
  if ('string' === typeof required && '' !== required) {
    out.when = { required: { desc: required } }
  }
  const retyped = retypedOf(rec.retyped)
  if (undefined !== retyped) {
    out.retyped = retyped
  }
  return out
}


function retypedOf(val: any): Retyped | undefined {
  if (!isMap(val) || 'string' !== typeof val.from || '' === val.from) {
    return undefined
  }
  const text = (v: any) => 'string' === typeof v ? v : ''
  return { ...('' === text(val.at) ? {} : { at: val.at }), from: val.from, was: text(val.was),
    form: text(val.form) }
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
  if (undefined !== own.example) {
    out.example = own.example
  }
  if (undefined !== own.when) {
    out.when = own.when
  }
  if (undefined !== own.retyped) {
    out.retyped = own.retyped
  }
  return out
}


// One record per option the feature declares: `active`, `config.options`,
// then what only `config.optspec` declares. The id and path are its canonical
// name, `key` where its source reads it, and `was` the key's path. A map whose
// members the option block names is a record per member; a key the block gives
// a client option's value has none (`featureLinks`).
function featureRecords(feat: any): OptionRecord[] {
  const fname = String(feat?.name)
  const config = isMap(feat?.config) ? feat.config : {}
  const options = isMap(config.options) ? config.options : {}
  const optspec = isMap(config.optspec) ? config.optspec : {}
  const block = isMap(feat?.option) ? feat.option : {}
  const linked = new Set(featureLinks(feat).map((link) => link.key))

  const tops = [
    'active',
    ...Object.keys(options).filter((k) => 'active' !== k),
    ...Object.keys(optspec).filter((k) => 'active' !== k && !hasOwn(options, k)),
  ]
  const members = (top: string) => Object.keys(block)
    .filter((k) => k.startsWith(top + '.') && !hasOwn(options, k) && !hasOwn(optspec, k) &&
      !linked.has(k))
  const keys = tops.flatMap((top) => {
    const own = members(top)
    return 0 < own.length && (isMap(options[top]) || isMap(optspec[top])) ? own : [top]
  }).filter((key) => !linked.has(key))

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

    const member = !hasOwn(options, key) && !hasOwn(optspec, key) && key.includes('.')
    const rec: OptionRecord = {
      name: id,
      active: true,
      path: id,
      was: canon === key ? [] : ['feature.' + fname + '.' + key],
      required: false,
      secret: false,
      group: 'feature',
      desc: 'string' === typeof own.desc ? own.desc : '',
      reason: '',
      target: [],
      feature: fname,
      key,
    }
    if (canon.includes('.') && canon === key && !member) {
      rec.keys = ['feature', fname, key]
    }
    const type = member ? memberAt(optspec, key) : optspec[key]
    const dflt = member ? memberAt(options, key) : options[key]
    if (undefined !== type && (member || hasOwn(optspec, key))) {
      rec.type = clone(type)
    }
    if (undefined !== dflt && (member || hasOwn(options, key))) {
      rec.default = clone(dflt)
    }
    else if ('active' === key) {
      rec.default = false
    }
    if (undefined !== own.example) {
      rec.example = clone(own.example)
    }
    const retyped = retypedOf(own.retyped)
    if (undefined !== retyped) {
      rec.retyped = undefined === retyped.at ? retyped :
        { ...retyped, at: 'feature.' + fname + '.' + retyped.at }
    }
    return rec
  })
}


// The keys of a feature's options a client option holds the value of.
function featureLinks(feat: any): { key: string, option: string }[] {
  const block = isMap(feat?.option) ? feat.option : {}
  return Object.keys(block).filter((key) => isMap(block[key]) &&
    'string' === typeof block[key].option && '' !== block[key].option)
    .map((key) => ({ key, option: block[key].option }))
}


// A member of a map option by its dotted key.
function memberAt(map: any, key: string): any {
  return key.split('.').reduce((at: any, part: string) => isMap(at) && hasOwn(at, part) ?
    at[part] : undefined, map)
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


// The keys down to a value of the model, as a project writes them.
function modelText(keys: string[]): string {
  return keys.map((key) => (WORD_RE.test(key) ? key : "'" + key + "'") + ': ').join('')
}


// `<id>` stands for an id the project chooses.
function recordText(id: string | null, fields: Record<string, any>): string {
  return modelText(['main', KIT, 'option']) + (null == id ? '<id>: ' : modelText([id])) +
    '{ ' + Object.entries(fields)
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
function adoptLegacy(records: OptionRecord[], kit: any): Adoption[] {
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


// The struct port vendored at the targets' tag: a client's verdict, whatever
// struct package the project installed, and the options it leaves the client.
function structValidate(data: any, spec: any): { out: any, errs: string[] } {
  const errs: any[] = []
  let out: any
  try {
    out = validate(clone(data), clone(spec), { errs })
  }
  catch (err: any) {
    errs.push(err?.message ?? String(err))
  }
  return { out, errs: errs.map(String) }
}


// The spec carries a record's type, and the table its default.
function checkRecord(rec: OptionRecord): void {
  if (undefined === rec.type && undefined === rec.default) {
    throw refusal('option `' + rec.name + '` has neither a type nor a default; give it one.')
  }
  checkedSpec('sdkgen options: option `' + rec.name + '`', recordSpec(rec), rec.path)
  const checked = {
    default: undefined === rec.type ? undefined : rec.default,
    example: rec.example ?? undefined,
  }
  for (const [field, value] of Object.entries(checked)) {
    if (undefined === value) {
      continue
    }
    const { errs } = structValidate({ value }, { value: recordSpec(rec) })
    if (0 < errs.length) {
      throw refusal('option `' + rec.name + '`: the ' + field + ' ' + JSON.stringify(value) +
        ' does not validate against the type: ' + errs.join(' '))
    }
  }
}


// What an example gives an option a client starts without: what the record or
// the API names for it, its default, or the plainest value its type takes.
function exampleOf(rec: OptionRecord, named?: any): any {
  if (null === rec.example) {
    return undefined
  }
  const own = [rec.example, named, rec.default].find((val) => !unset(val))
  if (undefined !== own) {
    return clone(own)
  }
  const value = plainValue(recordSpec(rec), rec.path)
  return unset(value) || 0 < structValidate({ value }, { value: recordSpec(rec) }).errs.length ?
    undefined : value
}


// The values the required check takes for an option nobody set.
function unset(val: any): boolean {
  return [undefined, null, ''].includes(val)
}


// Where a caller sets an active option must be a place of its own, reached
// through maps, outside any map whose keys a caller chooses, in words.
function checkOptionPaths(
  records: OptionRecord[], features: Record<string, any>,
): void {
  const active = records.filter((rec) => rec.active)
  const byKeys = new Map<string, OptionRecord>()
  const at = (keys: string[]) => byKeys.get(JSON.stringify(keys))

  for (const rec of active) {
    const keys = pathKeys(rec)
    const bad = keys.find((seg: string) => !WORD_RE.test(seg))
    if (undefined !== bad) {
      broken('option `' + rec.name + '` is set at `' + rec.path + '`, and `' + bad +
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
          broken('option `' + rec.name + '` is set at `' + rec.path + '`, under ' + what +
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


// Every option of the model: its records, and a record per option of each
// active feature. A record that cannot validate or be placed is refused, and
// so is a declaration under `main.kit.optspec` or `main.kit.optdoc`, naming the
// record to write in its place.
function resolveOptions(model: any): { records: OptionRecord[] } {
  const kit = isMap(model?.main?.[KIT]) ? model.main[KIT] : {}
  const declared = isMap(kit.option) ? kit.option : {}
  const features = activeFeatures(kit)

  const derived = new Map<string, OptionRecord>()
  const configured = new Map<string, any>()
  for (const [name, feat] of Object.entries(features)) {
    for (const rec of featureRecords({ ...feat, name: feat.name ?? name })) {
      derived.set(rec.name, rec)
      configured.set(rec.name, rec.default)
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

  for (const rec of records.filter((r) => undefined === r.type && undefined === r.default)) {
    throw refusal('option `' + rec.name + '` has neither a type nor a default; give it one.')
  }
  const adopted = adoptLegacy(records, kit)
  const root = Object.keys(legacyRoot(kit))
  if (0 < adopted.length || 0 < root.length) {
    throw refusal(legacyText(adopted, root))
  }
  records.sort((a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : 0)
  linkFeatureKeys(records, features)
  records.push(...derived.values())

  records.forEach((rec) => checkRecord(rec))
  checkOptionPaths(records, features)
  configured.forEach((dflt, id) => startFromConfig(derived.get(id) as OptionRecord, dflt))

  return { records }
}


// A client starts a feature's option from the feature's own config, so there a
// record's default only types the option. An option that is off, and that the
// config gives no default, holds the record's.
function startFromConfig(rec: OptionRecord, configured: any): void {
  if (undefined === configured && !rec.active) {
    return
  }
  const spec = recordSpec(rec)
  if (undefined === configured) {
    delete rec.default
  }
  else {
    rec.default = configured
  }
  if (JSON.stringify(spec) !== JSON.stringify(recordSpec(rec))) {
    rec.type = spec
  }
}


// What a client given no option holds: the defaults its config places, then
// each typed option's own, then what validation fills.
function startingOptions(
  records: OptionRecord[], options: any, feature: Record<string, any>, spec: any,
): any {
  const start = clone(options)
  placeDefaults(records, start, clone(feature))
  for (const rec of records) {
    if (rec.active && null == rec.feature && undefined !== rec.type && undefined !== rec.default &&
      undefined === memberAt(start, rec.path)) {
      place(start, pathKeys(rec), clone(rec.default))
    }
  }
  return structValidate(start, spec).out ?? start
}


function linkFeatureKeys(records: OptionRecord[], features: Record<string, any>): void {
  for (const [name, feat] of Object.entries(features)) {
    const fname = String(feat?.name ?? name)
    for (const { key, option } of featureLinks(feat)) {
      const rec = records.find((r) => option === r.name)
      if (undefined === rec) {
        throw refusal('feature `' + fname + '` reads its `' + key + '` from option `' + option +
          '`, which the model does not declare.')
      }
      if (undefined !== rec.serves) {
        throw refusal('option `' + option + '` is read by both `' + rec.serves.feature + '.' +
          rec.serves.key + '` and `' + fname + '.' + key + '`; a feature key needs an option of its own.')
      }
      rec.serves = { feature: fname, key }
    }
  }
}


// What a project wrote under `main.kit.optspec` or `main.kit.optdoc`, and the
// record to write in its place.
function legacyText(adopted: Adoption[], root: string[]): string {
  const writes = new Map<string, string[]>()
  for (const { from, write } of adopted.filter((a) => '' !== a.write)) {
    writes.set(write, [...(writes.get(write) ?? []), from])
  }
  const idle = adopted.filter((a) => '' === a.write).map((a) => a.from)
  const own = [...writes.keys()].filter((write) => write.startsWith('main: kit: option: <id>:')).length
  return 'the model declares client options under main.kit.optspec or main.kit.optdoc, ' +
    'which 5.0.0 no longer reads.' +
    (0 < writes.size ? ' Write each as a record in its place: ' +
      [...writes].map(([write, from]) => write + ' (for ' + from.join(', ') + ')').join('; ') + '.' : '') +
    (1 === own ? ' <id> is an id of your own' : 1 < own ? ' Each <id> is a different id of your own' : '') +
    (0 < own ? ', for a key that is the id of an option the generator defines.' : '') +
    (0 < idle.length ? ' Remove ' + idle.join(', ') +
      (1 === idle.length ? ', which changes nothing.' : ', which change nothing.') : '') +
    (0 < root.length ? ' ' + root.map((key) => 'main.kit.optspec.' + key).join(', ') +
      (1 === root.length ? ' applies' : ' apply') +
      ' to the client options as a whole, which no record can declare: remove ' +
      (1 === root.length ? 'it.' : 'them.') : '')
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


// The options of its own a feature takes from a caller, each by the name it is
// set under: its path in the feature's entry, else the whole path, where the
// model sets it outside.
function featureOptions(feat: any, records: OptionRecord[], target?: string): [string, OptionRecord][] {
  const entry = 'feature.' + feat.name + '.'
  const declared = isMap(feat.config?.options) && hasOwn(feat.config.options, 'active')
  return records
    .filter((rec) => feat.name === rec.feature && carried(rec, target) &&
      ('active' !== rec.key || declared))
    .map((rec) => [rec.path.startsWith(entry) ? rec.path.slice(entry.length) : rec.path, rec])
}


// A feature's own options: each record placed at its path in the feature,
// every one optional, since a caller names only those to change, and so is
// each map above one, so `{ delay: {} }` is a caller naming none.
function featureSpec(feat: any, records: OptionRecord[], target?: string): Record<string, any> {
  const spec: Record<string, any> = {}
  if (false === feat?.config?.strict) {
    spec[S_OPEN] = true
  }

  const prefix = 'feature.' + feat.name + '.'
  const own: Record<string, any> = {}
  const above = new Set<any>()
  for (const rec of records) {
    if (carried(rec, target) && rec.path.startsWith(prefix)) {
      placeMember(own, pathKeys(rec).slice(2), optionalSpec(clone(recordSpec(rec))), above)
    }
  }
  Object.assign(spec, optionalMaps(own, above))

  return spec
}


// Places a spec at its keys, each map made on the way kept in `above`.
function placeMember(at: any, keys: string[], value: any, above: Set<any>): void {
  let node = at
  for (const key of keys.slice(0, -1)) {
    if (!above.has(node[key])) {
      node[key] = {}
      above.add(node[key])
    }
    node = node[key]
  }
  node[keys[keys.length - 1]] = value
}


function optionalMaps(node: any, above: Set<any>): Record<string, any> {
  return Object.fromEntries(Object.entries(node).map(([key, val]) =>
    [key, above.has(val) ? optionalSpec(optionalMaps(val, above)) : val]))
}


// A required option left out is the required check's to refuse, which test mode
// is exempt from, so validation takes its absence whatever its type.
function refusesAbsence(rec: OptionRecord): boolean {
  return rec.required && undefined === rec.default &&
    0 < structValidate({}, { value: recordSpec(rec) }).errs.length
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
  const optional: string[][] = []
  for (const rec of order) {
    place(client, pathKeys(rec), clone(recordSpec(rec)))
    if (null != rec.feature || refusesAbsence(rec)) {
      optional.push(pathKeys(rec))
    }
  }
  // A feature's option the model moves stays optional, as in `featureSpec`.
  // Wrapped once all are placed, deepest first, so an option placed beneath
  // one merges into its map rather than replacing the union.
  for (const keys of optional.sort((a, b) => b.length - a.length)) {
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


// One entry per record the target carries, in id order. An option that is off
// reads its default, the config's where it held one; an active one typed apart
// from its default carries it. A `was` path is refused only where no active
// option sits at, under or over it, and a retired option only where the
// generator has it on or retires it itself.
function tableEntries(
  records: OptionRecord[], features: string[], target: string, off: Map<string, any> = new Map(),
  bound: Set<string> = new Set(),
): OptionEntry[] {
  const shipped = generatorRecords()
  const held = records
    .filter((rec) => (null == rec.feature || features.includes(rec.feature)) &&
      (null == rec.serves || features.includes(rec.serves.feature)) &&
      (0 === rec.target.length || rec.target.includes(target)))
    .sort((a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : 0)

  // A map holding records of its own is no option set over a path beneath it.
  const live = held.filter((rec) => rec.active)
  const free = (path: string) => !live.some((rec) => rec.path === path ||
    rec.path.startsWith(path + '.') || (path.startsWith(rec.path + '.') && !holds(rec)))
  const under = (path: string) => live.some((rec) => rec.path.startsWith(path + '.'))

  return held.map((rec, slot) => {
    const home = !rec.active ? undefined : null != rec.feature ? rec.name :
      shipped.get(rec.name)?.active ? shipped.get(rec.name)?.path : undefined
    const unused = !rec.active && '' !== (rec.unused ?? '') && free(rec.path) ?
      rec.unused : undefined
    const entry: OptionEntry = {
      id: rec.name, slot, path: rec.path,
      ...(null == home || home === rec.path ? {} : { home }),
      was: rec.active || undefined !== unused ?
        rec.was.filter((path) => path !== rec.path && free(path)) : [],
      // A credential a scheme takes is the auth switch's to demand, not its record's.
      active: rec.active, required: rec.active && rec.required && !bound.has(rec.path),
      secret: rec.secret,
    }
    if (!rec.active) {
      const own = shipped.get(rec.name)
      if (undefined !== unused) {
        entry.unused = unused
      }
      else if (undefined === rec.unused && (false !== own?.active || '' !== own?.reason) &&
        free(rec.path)) {
        entry.retired = rec.reason
      }
      const dflt = off.has(rec.name) ? off.get(rec.name) : rec.default
      if (undefined !== dflt) {
        entry.default = clone(dflt)
      }
    }
    // The spec holds a type, so the default a caller's absent value takes is here.
    else if (null == rec.feature && undefined !== rec.type && undefined !== rec.default) {
      entry.default = clone(rec.default)
    }
    if (entry.required && undefined !== rec.example) {
      entry.example = clone(rec.example)
    }
    const earlier = rec.active ? earlierForm(rec, free, under) : undefined
    if (undefined !== earlier) {
      entry.earlier = earlier
    }
    const of = readBy(rec) ?? (shipped.has(rec.name) ? undefined : placedIn(rec, held))
    if (undefined !== of) {
      entry.feature = of.feature
      entry.key = of.key
    }
    return entry
  })
}


// The feature that reads an option, and the key it reads it under.
function readBy(rec: OptionRecord): { feature: string, key: string } | undefined {
  return null != rec.feature ? { feature: rec.feature, key: rec.key as string } : rec.serves
}


// An option a project adds to a feature's entry is that feature's, whether the
// SDK generates the feature or a caller supplies it.
function placedIn(rec: OptionRecord, records: OptionRecord[]):
  { feature: string, key: string } | undefined {
  const [top, feature, ...rest] = pathKeys(rec)
  if ('feature' !== top || 0 === rest.length) {
    return undefined
  }
  const key = rest.join('.')
  const taken = records.map(readBy).some((of) => feature === of?.feature && key === of.key)
  return taken ? undefined : { feature, key }
}


// A plain map type: the records under its path are its keys.
function holds(rec: OptionRecord): boolean {
  return isMap(rec.type) && !isCallerKeyed(rec.type)
}


// A former path the record now sits under is told apart by the value's kind,
// as `server` is; else a value of the type the record had.
function earlierForm(rec: OptionRecord, free: (path: string) => boolean,
  under: (path: string) => boolean): Earlier | undefined {
  const at = rec.was.find((path) => path !== rec.path && !free(path) && under(path))
  if (undefined !== at) {
    return { at, from: specKind(recordSpec(rec)), code: 'option_moved',
      text: 'has moved: set ' + rec.path + ' instead' }
  }
  if (undefined === rec.retyped) {
    return undefined
  }
  const { from, was, form } = rec.retyped
  const kind = undefined !== rec.retyped.at ? 'map' : specKind(recordSpec(rec))
  return { at: rec.retyped.at ?? rec.path, from, code: 'option_retyped',
    text: 'is ' + KIND_WORDS[kind] + ' now: pass ' + form + ' in place of ' + was }
}


const KIND_WORDS: Record<string, string> = {
  list: 'a list', map: 'a map', integer: 'an integer', number: 'a number', string: 'a string',
  boolean: 'a boolean', any: 'any value',
}


// The JSON kind a spec takes, as a refusal names it.
function specKind(spec: any): string {
  const alts = Array.isArray(spec) && sentinel('NOF') === spec[0] ? spec.slice(2) : [spec]
  const kinds = new Set(alts.map(altKind).filter((kind: string) => 'nil' !== kind))
  return 1 === kinds.size ? [...kinds][0] as string : 'any'
}


function altKind(alt: any): string {
  if (S_NIL === alt || null === alt) {
    return 'nil'
  }
  if (Array.isArray(alt)) {
    return sentinel('EXACT') === alt[0] ? (1 < alt.length ? altKind(alt[1]) : 'any') :
      sentinel('NOF') === alt[0] ? specKind(alt) : 'list'
  }
  if (isMap(alt)) {
    return 'map'
  }
  if (isSentinel(alt)) {
    const named: Record<string, string> = {
      STRING: 'string', INTEGER: 'integer', NUMBER: 'number', DECIMAL: 'number',
      BOOLEAN: 'boolean', LIST: 'list', MAP: 'map',
    }
    return named[alt.slice(2, -1)] ?? 'any'
  }
  return 'string' === typeof alt ? 'string' : 'number' === typeof alt ? 'number' :
    'boolean' === typeof alt ? 'boolean' : 'any'
}


// The paths a declared scheme authenticates with, the primary's and each
// alternative's, as the fact pass decided them.
function schemeBound(kit: any): Set<string> {
  const schemes = Array.isArray(kit?.fact?.schemes) ? kit.fact.schemes : []
  return new Set([kit?.fact?.auth?.needs, ...schemes.map((s: any) => s?.needs)]
    .flatMap((needs: any) => Array.isArray(needs) ? needs : [])
    .filter((path: any) => 'string' === typeof path))
}


// The ids every scheme's binding names, the primary's among them.
function schemeSlots(kit: any): Set<string> {
  const schemes = Array.isArray(kit?.fact?.schemes) ? kit.fact.schemes : []
  return new Set([kit?.fact?.auth?.slot, ...schemes.map((s: any) => s?.slot)]
    .flatMap((slot: any) => isMap(slot) ? Object.values(slot) : [])
    .filter((id: any) => 'string' === typeof id))
}


let shipped: Map<string, { path: string, active: boolean, reason: string }> | null = null

// Each option the base model defines: where it puts it, whether it is on, and
// why the generator retires it.
function generatorRecords(): Map<string, { path: string, active: boolean, reason: string }> {
  if (null == shipped) {
    const path = schemaFile()
    const errs: any[] = []
    const model = new Aontu().generate(Fs.readFileSync(path, 'utf8'), { path, errs })
    const option = isMap(model?.main?.[KIT]?.option) ? model.main[KIT].option : {}
    shipped = new Map(Object.keys(option).filter((id) => isMap(option[id])).map((id) => [id, {
      path: 'string' === typeof option[id].path && '' !== option[id].path ? option[id].path : id,
      active: false !== option[id].active,
      reason: 'string' === typeof option[id].reason ? option[id].reason : '',
    }]))
  }
  return shipped
}


// Where the base model puts an option; its id for one the base does not define.
function shippedPath(id: string): string {
  return generatorRecords().get(id)?.path ?? id
}


// The defaults a generated config holds, each at its option's path. A default
// whose option is off leaves the config and is returned by id, as the value
// the target reads in its place. A feature's defaults sit at the keys its
// source reads, a map's member by its dotted key, and a key a client option
// serves leaves the feature for it.
function placeDefaults(
  records: OptionRecord[], options: any, feature: Record<string, any>, target?: string,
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

  const take = (rec: OptionRecord, from: string, node: any, keys: string[], into: any) => {
    if (carried(rec, target) && rec.path === from) {
      return
    }
    if (!carried(rec, target) && held(from)) {
      return
    }
    const val = removeAt(node, keys)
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
        take(rec, from, node, [key], options)
      }
    }
  }
  visit(options, [])

  for (const fname of Object.keys(feature)) {
    const fopts = feature[fname]?.options
    if (!isMap(fopts)) {
      continue
    }
    for (const rec of records) {
      const key = fname === rec.feature ? rec.key : fname === rec.serves?.feature ?
        rec.serves.key : undefined
      if (null != key && undefined !== memberAt(fopts, key)) {
        take(rec, null == rec.serves ? 'feature.' + fname + '.' + key : '', fopts,
          key.split('.'), fopts)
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


// Takes the value at a member's keys out of its map, and each map it leaves empty.
function removeAt(map: any, keys: string[]): any {
  const [key, ...rest] = keys
  if (0 === rest.length) {
    const val = map[key]
    delete map[key]
    return val
  }
  const val = removeAt(map[key], rest)
  if (isMap(map[key]) && 0 === Object.keys(map[key]).length) {
    delete map[key]
  }
  return val
}


export type {
  AdoptedOption,
  OptionEntry,
  OptionRecord,
}

export {
  OPTION_GROUPS,
  activeFeatures,
  assembleOptionSpec,
  checkedSpec,
  clone,
  exampleOf,
  featureOptions,
  featureRecords,
  featureSpec,
  isOptionKey,
  legacyRoot,
  memberAt,
  modelText,
  optionRecords,
  pathKeys,
  placeClientOptspec,
  placeDefaults,
  recordSpec,
  resolveOptions,
  schemeBound,
  schemeSlots,
  shippedPath,
  specKind,
  startingOptions,
  unset,
  tableEntries,
}
