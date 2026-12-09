import Path from 'node:path'

import { each } from 'jostraca'
import { KIT } from '@voxgig/apidef'

import { SdkGenError } from '../utility'
import { anyOf, byExampleSpec, oneUnionPaths, optionalSpec, sentinel } from './canonSpec'
import { scaffoldFolder } from './shipped'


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
  target: string[]
  when?: { required: { desc: string } }
  feature?: string
  key?: string
}

// A declaration read from `main.kit.optspec` or `main.kit.optdoc`, and the
// record that replaces it.
type AdoptedOption = {
  from: string
  write: string
}


const S_CHILD = sentinel('CHILD')
const S_OPEN = sentinel('OPEN')
const S_NIL = sentinel('NIL')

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


function refusal(msg: string): SdkGenError {
  return new SdkGenError('sdkgen options: ' + msg)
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
// since the feature fills its own defaults.
function recordSpec(rec: OptionRecord): any {
  if (undefined !== rec.type) {
    return rec.type
  }
  return isFeaturePath(rec.path) ? byExampleSpec(rec.default) : rec.default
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
  for (const field of ['group', 'desc'] as const) {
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
      target: [],
      feature: fname,
      key,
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


function legacyLeaves(spec: any, path: string[] = []): [string, any][] {
  const leaves: [string, any][] = []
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
      leaves.push([at.join('.'), val])
    }
  }
  return leaves
}


function recordText(id: string, fields: Record<string, any>): string {
  const key = WORD_RE.test(id) ? id : "'" + id + "'"
  return 'main: kit: option: ' + key + ': { ' + Object.entries(fields)
    .map(([field, val]: [string, any]) => field + ': ' + JSON.stringify(val)).join(', ') + ' }'
}


// The record a legacy declaration at `path` goes to: the active one set there,
// else a new one. A record of that id set elsewhere is not guessed at.
function legacyHolder(records: OptionRecord[], path: string, from: string): OptionRecord | undefined {
  const holder = records.find((rec) => rec.active && rec.path === path)
  const named = records.find((rec) => rec.name === path)
  if (undefined === holder && undefined !== named) {
    throw refusal('`' + from + '` names option `' + path + '`, which is set at `' +
      named.path + '`' + (named.active ? '' : ' and is not active') +
      '; declare it under `main: kit: option` instead.')
  }
  return holder
}


function newRecord(id: string): OptionRecord {
  return {
    name: id, active: true, path: id, was: [], required: false, secret: false,
    group: '', desc: '', target: [],
  }
}


// `main.kit.optspec` and `main.kit.optdoc`, read as records.
function adoptLegacy(records: OptionRecord[], kit: any): AdoptedOption[] {
  const adopted: AdoptedOption[] = []

  if (isMap(kit.optspec)) {
    for (const [path, val] of legacyLeaves(kit.optspec)) {
      const from = 'main.kit.optspec.' + path
      const fields = isSentinel(val) || isMap(val) || (Array.isArray(val) && isSentinel(val[0])) ?
        { type: clone(val) } : { default: clone(val) }
      let rec = legacyHolder(records, path, from)
      if (undefined === rec) {
        rec = newRecord(path)
        records.push(rec)
      }
      delete rec.type
      delete rec.default
      Object.assign(rec, fields)
      adopted.push({ from, write: recordText(rec.name, fields) })
    }
  }

  if (isMap(kit.optdoc)) {
    for (const path of Object.keys(kit.optdoc)) {
      const from = 'main.kit.optdoc.' + path
      const doc = isMap(kit.optdoc[path]) ? kit.optdoc[path] : {}
      const fields: Record<string, any> = {}
      let rec = legacyHolder(records, path, from)
      if (undefined === rec) {
        rec = newRecord(path)
        if (records.some((r) => r.active && r.path.startsWith(path + '.'))) {
          fields.type = {}
        }
        records.push(rec)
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
      Object.assign(rec, fields)
      adopted.push({ from, write: recordText(rec.name, fields) })
    }
  }

  return adopted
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


function checkRecord(rec: OptionRecord): void {
  if (undefined === rec.type && undefined === rec.default) {
    throw refusal('option `' + rec.name + '` has neither a type nor a default; give it one.')
  }
  checkedSpec('sdkgen options: option `' + rec.name + '`', recordSpec(rec), rec.path)
  if (undefined !== rec.type && undefined !== rec.default) {
    const errs = structValidate({ value: rec.default }, { value: rec.type })
    if (0 < errs.length) {
      throw refusal('option `' + rec.name + '`: the default ' + JSON.stringify(rec.default) +
        ' does not validate against the type: ' + errs.join(' '))
    }
  }
}


// Where a caller sets an active option must be a place of its own, reached
// through maps, outside any map whose keys a caller chooses, in words.
function refuseOptionPaths(records: OptionRecord[], features: Record<string, any>): void {
  const active = records.filter((rec) => rec.active)
  const byPath = new Map<string, OptionRecord>()

  for (const rec of active) {
    const bad = rec.path.split('.').find((seg: string) => !WORD_RE.test(seg))
    if (undefined !== bad) {
      throw refusal('option `' + rec.name + '` is set at `' + rec.path + '`, and `' + bad +
        '` is not a word: each segment of a path is letters and digits, starting with a letter.')
    }
    const other = byPath.get(rec.path)
    if (undefined !== other) {
      throw refusal('options `' + other.name + '` and `' + rec.name + '` are both set at `' +
        rec.path + '`; an active option needs a path of its own.')
    }
    byPath.set(rec.path, rec)
  }

  for (const rec of active) {
    const segs = rec.path.split('.')
    for (let i = 1; i < segs.length; i++) {
      const at = segs.slice(0, i).join('.')
      const holder = byPath.get(at)
      if (undefined !== holder) {
        const spec = recordSpec(holder)
        if (!isMap(spec)) {
          throw refusal('option `' + rec.name + '` is set at `' + rec.path + '`, through option `' +
            holder.name + '` at `' + at + '`, which is not a map.')
        }
        if (isCallerKeyed(spec)) {
          throw refusal('option `' + rec.name + '` is set at `' + rec.path + '`, under option `' +
            holder.name + '` at `' + at + '`, whose keys a caller chooses.')
        }
      }
      if (2 === i && 'feature' === segs[0] && rec.feature !== segs[1] &&
        false === features[segs[1]]?.config?.strict) {
        throw refusal('option `' + rec.name + '` is set at `' + rec.path + '`, under feature `' +
          segs[1] + '`, whose keys a caller chooses.')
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


// Every option of the model: its records, the legacy declarations read as
// records, and a record per option of each active feature, refused where a
// record could not validate or be placed.
function resolveOptions(model: any): { records: OptionRecord[], adopted: AdoptedOption[] } {
  const kit = isMap(model?.main?.[KIT]) ? model.main[KIT] : {}
  const declared = isMap(kit.option) ? kit.option : {}
  const features = activeFeatures(kit)

  const derived = new Map<string, OptionRecord>()
  for (const [name, feat] of Object.entries(features)) {
    for (const rec of featureRecords({ ...feat, name: feat.name ?? name })) {
      derived.set(rec.name, rec)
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

  const adopted = adoptLegacy(records, kit)
  records.sort((a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : 0)
  records.push(...derived.values())

  records.forEach(checkRecord)
  refuseOptionPaths(records, features)

  return { records, adopted }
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
      place(own, rec.path.slice(prefix.length).split('.'), clone(recordSpec(rec)))
    }
  }
  for (const [key, val] of Object.entries(own)) {
    spec[key] = optionalSpec(val)
  }

  return spec
}


// The validation spec: each client option at its path, in name order, then
// the feature map, open to a name the model does not declare.
function assembleOptionSpec(
  records: OptionRecord[], features: Record<string, any>, target?: string,
): Record<string, any> {
  const client: Record<string, any> = {}
  const order = records.filter((rec) => carried(rec, target) &&
    'feature' !== rec.path && !isFeaturePath(rec.path))
    .sort((a, b) => a.path < b.path ? -1 : a.path > b.path ? 1 : 0)
  for (const rec of order) {
    place(client, rec.path.split('.'), clone(recordSpec(rec)))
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


function warnAdoptedOptions(model: any, log: any): AdoptedOption[] {
  const { adopted } = resolveOptions(model)
  if (0 < adopted.length && log && log.warn) {
    log.warn({
      point: 'option-adopted', adopted,
      note: 'the model declares client options under main.kit.optspec or ' +
        'main.kit.optdoc, which are read as option records until a later release ' +
        'refuses them. Write each as a record in its place: ' +
        adopted.map((a) => a.write + ' (for ' + a.from + ')').join('; '),
    })
  }
  return adopted
}


export type {
  AdoptedOption,
  OptionRecord,
}

export {
  activeFeatures,
  assembleOptionSpec,
  checkedSpec,
  featureRecords,
  featureSpec,
  isOptionKey,
  optionRecords,
  recordSpec,
  resolveOptions,
  warnAdoptedOptions,
}
