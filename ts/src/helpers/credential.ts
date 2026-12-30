import { SdkGenError } from '../utility'
import type { OptionRecord } from './option'


// Each kind's slots, and the record a slot reads where the API declares one
// scheme of the kind. An exchange kind keeps the bearer token it read before it
// had a kind of its own, and uses it before it refreshes one.
const KIND_SLOTS: Record<string, [string, string][]> = {
  apikey: [['key', 'apikey']],
  bearer: [['token', 'token']],
  basic: [['user', 'username'], ['pass', 'password']],
  hmac: [['id', 'key.id'], ['secret', 'key.secret']],
  client: [['token', 'token'], ['id', 'client.id'], ['secret', 'client.secret'],
    ['scope', 'client.scope']],
  refresh: [['token', 'token'], ['refresh', 'refresh']],
}

const STATIC_KINDS = ['apikey', 'bearer', 'basic', 'hmac']
const EXCHANGE_KINDS = ['client', 'refresh']

// Where a caller set a static kind's first and second slot in sdkgen 4.
const SLOT_WAS = ['apikey', 'secret']

const ROLE_IDS = STATIC_KINDS.flatMap((kind) => KIND_SLOTS[kind].map(([, id]) => id))

// The credentials the secrets feature's exchange reads.
const EXCHANGE_IDS = ['client.id', 'client.secret', 'client.scope', 'refresh']
const EXCHANGE_FEATURE = 'secrets'
const SIGN_FEATURE = 'hmac'

// The grant of a declared exchange, and the kind it gives an oauth2 scheme.
const GRANT_KIND: Record<string, string> = {
  client_credentials: 'client',
  refresh_token: 'refresh',
}

const SLOT_DESC: Record<string, string> = {
  key: 'The API key the `{scheme}` security scheme sends.',
  token: 'The bearer token the `{scheme}` security scheme sends.',
  user: 'The user name the `{scheme}` security scheme sends as an HTTP Basic credential.',
  pass: 'The password the `{scheme}` security scheme sends with the user name.',
  id: 'The id of the key the `{scheme}` security scheme signs with.',
  secret: 'The secret the `{scheme}` security scheme signs with.',
  'client.id': 'The client id the `{scheme}` security scheme exchanges for a token.',
  'client.secret': 'The client secret the `{scheme}` security scheme exchanges for a token.',
  'client.scope': 'The scope the `{scheme}` security scheme asks for in its exchange.',
  'refresh.refresh': 'The refresh token the `{scheme}` security scheme exchanges for a token.',
}

const BEARER_TYPES = ['http', 'oauth2', 'openidconnect']


type Binding = {
  // Each listed scheme's kind and the record each of its slots reads.
  kind: string[]
  slot: Record<string, string>[]
  // Each listed scheme's kind as sdkgen 5.0 gave it, a static kind.
  legacy: string[]
  // Where no scheme is declared and the project switches auth on, the kind
  // that serves, with the kind's own records; else ''.
  implicit: string
  // A derived id taken by another, and the one this scheme takes instead.
  renamed: { scheme: string, from: string, to: string }[]
}


function isMap(v: any): boolean {
  return null != v && 'object' === typeof v && !Array.isArray(v)
}


function lower(v: any): string {
  return 'string' === typeof v ? v.toLowerCase() : ''
}


function text(v: any): string {
  return 'string' === typeof v ? v : ''
}


function declaresBasic(s: any): boolean {
  const type = lower(s?.type)
  return 'basic' === type || ('http' === type && 'basic' === lower(s?.prefix))
}


// The project's `main.kit.config.auth.basic` corrects the primary.
function primaryBasic(kit: any): boolean {
  const own = kit?.config?.auth?.basic
  return true === own ? true : false === own ? false : declaresBasic(kit?.info?.security)
}


// Where the primary is placed, the project's `main.kit.config.auth.in` first,
// as the rule `main.kit.fact.auth.in` reads it.
function primaryIn(kit: any): string {
  const own = lower(kit?.config?.auth?.in)
  const declared = lower(kit?.info?.security?.in)
  return '' !== own ? own : '' !== declared ? declared : 'header'
}


// The static kind every scheme had before the exchange kinds. Basic joins user
// and password in the Authorization header, so a Basic scheme placed anywhere
// else sends one credential, as a key.
function legacyKind(s: any, basic: boolean): string {
  const type = lower(s?.type)
  if ('hmac' === type) {
    return 'hmac'
  }
  if (true === s?.primary ? basic : declaresBasic(s) && 'header' === (lower(s?.in) || 'header')) {
    return 'basic'
  }
  return BEARER_TYPES.includes(type) && !declaresBasic(s) ? 'bearer' : 'apikey'
}


// Only a declared grant gives an exchange kind; every other scheme keeps its
// static kind and its option, a mutual TLS or Digest scheme included.
function exchangeKind(s: any): string {
  return 'oauth2' === lower(s?.type) ? GRANT_KIND[lower(s?.exchange?.grant)] ?? 'static' : 'static'
}


function schemeKind(s: any, basic: boolean): string {
  const kind = exchangeKind(s)
  return 'static' === kind ? legacyKind(s, basic) : kind
}


// Why a set is not sent, or '': a name holding `+` whose set another shares
// its name with, a second exchange where the secrets feature holds one, or a
// second signing scheme where the hmac feature signs with one.
function setDrop(names: string[], scheme: (name: string) => any, sets: string[][] = [names]): string {
  const joined = names.find((name) => name.includes('+'))
  const key = joinedKey(names)
  if (null != joined && 1 < sets.filter((other) => key === joinedKey(other)).length) {
    return 'the name of its scheme `' + joined + '` holds `+`, which joins the names of a set, ' +
      'so another set has its name'
  }
  const exchanges = names.filter((name) => EXCHANGE_KINDS.includes(exchangeKind(scheme(name))))
  if (1 < exchanges.length) {
    return 'its schemes ' + exchanges.map((name) => '`' + name + '`').join(' and ') +
      ' each exchange a credential for a token, and the secrets feature holds one exchange'
  }
  const signers = names.filter((name) => 'hmac' === lower(scheme(name)?.type))
  if (1 < signers.length) {
    return 'its schemes ' + signers.map((name) => '`' + name + '`').join(' and ') +
      ' each sign a request, and the hmac feature signs with one'
  }
  return ''
}


function joinedKey(names: string[]): string {
  return names.flatMap((name) => name.split('+')).sort().join('+')
}


// The feature a scheme needs: hmac signs, and secrets refreshes an exchange kind's token.
function kindFeature(kind: string): string {
  return 'hmac' === kind ? SIGN_FEATURE : EXCHANGE_KINDS.includes(kind) ? EXCHANGE_FEATURE : ''
}


// The schemes counted for a slot: an exchange kind's token among the bearer ones.
function slotFamily(kind: string, legacy: string, slotname: string): string {
  return EXCHANGE_KINDS.includes(kind) ? ('token' === slotname ? legacy : kind) : kind
}


// A scheme's declared name as an option id: lower case, letters and digits.
function wordName(name: string): string {
  const word = name.toLowerCase().replace(/[^a-z0-9]/g, '')
  return /^[0-9]/.test(word) ? 'n' + word : word
}


function refuse(msg: string): never {
  throw new SdkGenError('sdkgen options: ' + msg)
}


function isStringRecord(rec: OptionRecord): boolean {
  return '`$STRING`' === rec.type || (undefined === rec.type && 'string' === typeof rec.default)
}


// `main.kit.config.auth.bind`: each slot of a declared scheme and its option's id.
function projectBind(kit: any, every: any[], kinds: Map<string, string>,
  records: OptionRecord[]): Record<string, Record<string, string>> {
  const bind = kit?.config?.auth?.bind
  if (undefined === bind || null === bind) {
    return {}
  }
  const at = 'main.kit.config.auth.bind'
  if (!isMap(bind)) {
    refuse(at + ' is not a map of scheme names.')
  }
  const declared = every.map((s: any) => text(s.scheme)).filter((n: string) => '' !== n)
  for (const scheme of Object.keys(bind)) {
    if (!kinds.has(scheme)) {
      refuse(at + ' names the security scheme `' + scheme + '`, which the API does not ' +
        'declare: it declares ' + (0 === declared.length ? 'none' : declared.join(', ')) + '.')
    }
    const slots = (KIND_SLOTS[kinds.get(scheme) as string] ?? []).map(([slot]) => slot)
    if (!isMap(bind[scheme])) {
      refuse(at + '.' + scheme + ' is not a map of slots: its slots are ' + slots.join(', ') + '.')
    }
    for (const slot of Object.keys(bind[scheme])) {
      if (!slots.includes(slot)) {
        refuse(at + '.' + scheme + ' names the slot `' + slot + '`, which a ' +
          kinds.get(scheme) + ' scheme does not have: its slots are ' + slots.join(', ') + '.')
      }
      const id = bind[scheme][slot]
      const rec = records.find((r) => id === r.name)
      if ('string' !== typeof id || null == rec || !rec.active || !isStringRecord(rec)) {
        refuse(at + '.' + scheme + '.' + slot + ' names ' + JSON.stringify(id) + ', which is ' +
          'not an active string option: bind it to the id of a credential record, or declare ' +
          'one under main.kit.option.')
      }
    }
  }
  return bind
}


// The records each listed scheme reads, by the default binding and the
// project's own; a derived id another holds takes the next free number. Every
// scheme a set names counts, sent or not, so a set sent later renames none.
function bindCredentials(kit: any, listed: any[], records: OptionRecord[],
  every: any[] = listed): Binding {
  const basic = primaryBasic(kit) && 'header' === primaryIn(kit)
  const kinds = new Map<string, string>(every.map((s: any) => [text(s.scheme), schemeKind(s, basic)]))
  const count = new Map<string, number>()
  const counted = (family: string) => count.set(family, (count.get(family) ?? 0) + 1)
  for (const s of every) {
    const legacy = legacyKind(s, basic)
    const kind = schemeKind(s, basic) || legacy
    new Set(KIND_SLOTS[kind].map(([slotname]) => slotFamily(kind, legacy, slotname)))
      .forEach(counted)
  }
  const bind = projectBind(kit, every, kinds, records)

  const kind = listed.map((s: any) => schemeKind(s, basic))
  const legacy = listed.map((s: any) => legacyKind(s, basic))
  const slot: Record<string, string>[] = listed.map(() => ({}))
  const assigned = new Set<string>()
  const derive: { at: number, base: string, family: string, slots: string[] }[] = []

  listed.forEach((s: any, i: number) => {
    const name = text(s.scheme)
    const own = isMap(bind[name]) ? bind[name] : {}
    const free = new Map<string, string[]>()
    KIND_SLOTS[kind[i]].forEach(([slotname, role]) => {
      const family = slotFamily(kind[i], legacy[i], slotname)
      if ('string' === typeof own[slotname]) {
        slot[i][slotname] = own[slotname]
      }
      else if (1 >= (count.get(family) ?? 0)) {
        slot[i][slotname] = role
      }
      else {
        free.set(family, [...(free.get(family) ?? []), slotname])
        return
      }
      assigned.add(slot[i][slotname])
    })
    for (const [family, slots] of free) {
      derive.push({ at: i, base: wordName(name), family, slots })
    }
  })

  // An id of any record but the kind's own is taken, and so is its first key.
  // The static kinds derive first, so no exchange kind moves one of theirs.
  const taken = new Set<string>(records.flatMap((rec) => [rec.name, rec.path.split('.')[0]]))
  const heads = new Set<string>()
  const renamed: Binding['renamed'] = []
  const order = [...derive.filter((d) => STATIC_KINDS.includes(d.family)),
    ...derive.filter((d) => !STATIC_KINDS.includes(d.family))]
  for (const { at, base, family, slots } of order) {
    const two = !STATIC_KINDS.includes(family) || 1 < KIND_SLOTS[family].length
    const roles = KIND_SLOTS[kind[at]].map(([, role]) => role)
    const late = !STATIC_KINDS.includes(family)
    const ids = (b: string) => slots.map((slotname) => two ? b + '.' + slotname : b)
    const clash = (b: string) => '' === b || ids(b).some((id) => assigned.has(id) ||
      (late && (heads.has(id) || assigned.has(id.split('.')[0]))) ||
      (!roles.includes(id) && (taken.has(id) || taken.has(id.split('.')[0]))))
    let chosen = base
    for (let n = 2; clash(chosen); n++) {
      chosen = ('' === base ? family : base) + n
    }
    if (chosen !== base) {
      renamed.push({ scheme: text(listed[at].scheme), from: '' === base ? '' : ids(base)[0],
        to: ids(chosen)[0] })
    }
    slots.forEach((slotname) => {
      const id = two ? chosen + '.' + slotname : chosen
      slot[at][slotname] = id
      assigned.add(id)
      heads.add(id.split('.')[0])
    })
  }

  const ordered = slot.map((slots, i) => Object.fromEntries(KIND_SLOTS[kind[i]]
    .map(([slotname]) => [slotname, slots[slotname]])))
  const implicit = 0 === listed.length && true === kit?.config?.auth?.active ?
    implicitKind(kit, basic) : ''
  return { kind, slot: ordered, legacy, implicit, renamed }
}


// With no scheme declared, the project's configuration is sent as the kind
// whose shape it has: Basic, `Authorization: Bearer`, else a key.
function implicitKind(kit: any, basic: boolean): string {
  const name = lower(kit?.config?.auth?.name)
  return basic ? 'basic' : 'bearer' === lower(kit?.config?.auth?.prefix) &&
    'header' === primaryIn(kit) && ('' === name || 'authorization' === name) ? 'bearer' : 'apikey'
}


// The primary's kind and the records its slots read, as a static kind.
function primaryBinding(binding: Binding): { kind: string, slot: Record<string, string> } {
  return 0 < binding.kind.length ? {
    kind: binding.legacy[0],
    slot: Object.fromEntries(KIND_SLOTS[binding.legacy[0]]
      .map(([slotname]) => [slotname, binding.slot[0][slotname]])),
  } :
    '' === binding.implicit ? { kind: '', slot: {} } : {
      kind: binding.implicit,
      slot: Object.fromEntries(KIND_SLOTS[binding.implicit]),
    }
}


// The records the binding adds, and every credential nothing reads switched
// off, so an SDK carries only those its schemes and features use. A scheme's
// record nothing reads carries what a caller who sets it is told.
function applyBinding(records: OptionRecord[], listed: any[], binding: Binding,
  features: Record<string, any>, suppressed: boolean = false): OptionRecord[] {
  const byId = new Map(records.map((rec) => [rec.name, rec]))
  const added: OptionRecord[] = []
  binding.slot.forEach((slots: Record<string, string>, i: number) => {
    const kind = binding.kind[i]
    KIND_SLOTS[kind].forEach(([slotname], at: number) => {
      const id = slots[slotname]
      if (byId.has(id)) {
        return
      }
      const late = !STATIC_KINDS.includes(kind) && 'token' !== slotname
      const was = late ? undefined : SLOT_WAS[STATIC_KINDS.includes(kind) ? at : 0]
      const rec: OptionRecord = {
        name: id, active: true, path: id,
        was: null == was || was === id ? [] : [was],
        default: '', required: false, secret: 'scope' !== slotname, group: 'credential',
        desc: SLOT_DESC[late ? kind + '.' + slotname : slotname]
          .replace('{scheme}', text(listed[i].scheme)),
        reason: '', target: [],
      }
      byId.set(id, rec)
      added.push(rec)
    })
  })

  const bound = new Set<string>([...binding.slot.flatMap((slots) => Object.values(slots)),
    ...Object.values(primaryBinding(binding).slot)])
  const secrets = true === features?.[EXCHANGE_FEATURE]?.active
  const unused: OptionRecord[] = []
  for (const rec of records) {
    if (!optionRead(rec.name, secrets, bound) && rec.active) {
      rec.active = false
      rec.unused = ''
      unused.push(rec)
    }
  }
  const reason = unusedReason([...records, ...added], bound, 0 < listed.length, suppressed)
  for (const rec of unused.filter((r) => ROLE_IDS.includes(r.name))) {
    rec.unused = reason
  }
  return added
}


// That the API declares no credential, the SDK sends none, or its options.
function unusedReason(records: OptionRecord[], bound: Set<string>, declared: boolean,
  suppressed: boolean): string {
  const paths = records.filter((rec) => rec.active && bound.has(rec.name))
    .map((rec) => rec.path).sort()
  if (!declared && 0 === paths.length) {
    return 'this API declares no credential'
  }
  if (suppressed || 0 === paths.length) {
    return 'this SDK sends no credential'
  }
  return 'this API\'s credential is set with the ' + wordList(paths) + ' option' +
    (1 < paths.length ? 's' : '')
}


function wordList(words: string[]): string {
  return 1 === words.length ? words[0] :
    words.slice(0, -1).join(', ') + ' and ' + words[words.length - 1]
}


// A record a scheme reads is required through main.kit.config.auth.required, not by its own flag.
function refuseRequiredCredentials(records: OptionRecord[], binding: Binding,
  listed: any[]): void {
  const reads = new Map<string, string>()
  binding.slot.forEach((slots: Record<string, string>, i: number) => {
    for (const id of Object.values(slots)) {
      reads.set(id, reads.get(id) ?? text(listed[i].scheme))
    }
  })
  if ('' !== binding.implicit) {
    for (const id of Object.values(primaryBinding(binding).slot)) {
      reads.set(id, '')
    }
  }
  const marked = records.filter((rec) => rec.active && rec.required && reads.has(rec.name))
  if (0 < marked.length) {
    refuse(marked.map((rec) => 'option `' + rec.name + '` is marked required, and ' +
      ('' === reads.get(rec.name) ? 'the client authenticates with it' :
        'the security scheme `' + reads.get(rec.name) + '` reads it') + '.').join(' ') +
      ' A credential is required by one switch, main.kit.config.auth.required: true, which ' +
      'refuses a client made without the credential its scheme needs, outside test mode, ' +
      'an active secrets or station feature and auth.active false. Remove the mark and set ' +
      'the switch.')
  }
}


// The paths of the records a scheme sends, its first `takes` slots; `sent`
// leaves out a record the project switches off, which sends its default.
function slotPaths(records: OptionRecord[], kind: string, slots: Record<string, string>,
  takes: number, sent: boolean = false): string[] {
  return (KIND_SLOTS[kind] ?? []).slice(0, takes).flatMap(([slotname]) => {
    const id = slots[slotname]
    const rec = records.find((r) => id === r.name)
    return sent && false === rec?.active ? [] : [rec?.path ?? id]
  })
}


// Whether anything reads an option: a scheme's where a binding names it, an
// exchange's where the exchange runs or a binding names it, any other always.
function optionRead(id: string, exchange: boolean, bound: Set<string>): boolean {
  return ROLE_IDS.includes(id) ? bound.has(id) :
    EXCHANGE_IDS.includes(id) ? exchange || bound.has(id) : true
}

export type {
  Binding,
}

export {
  EXCHANGE_FEATURE,
  EXCHANGE_IDS,
  EXCHANGE_KINDS,
  KIND_SLOTS,
  ROLE_IDS,
  SIGN_FEATURE,
  STATIC_KINDS,
  applyBinding,
  bindCredentials,
  kindFeature,
  legacyKind,
  optionRead,
  primaryBasic,
  primaryBinding,
  refuseRequiredCredentials,
  schemeKind,
  setDrop,
  slotPaths,
}
