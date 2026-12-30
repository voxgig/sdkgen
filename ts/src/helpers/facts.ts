import { readFileSync } from 'node:fs'

import { Aontu } from 'aontu'
import { KIT } from '@voxgig/apidef'

import { docTexts } from './doctext'
import { factRulesFile } from './shipped'
import { CANON_OP_ORDER } from './opShape'
import { diagramHref, hasPackageName, mainPackage, packageName, registryState, repoInfo } from './packageMeta'
import { legacyConsumer, legacyProjectPackages } from './targetLanguage'
import { SdkGenError, isAuthActive } from '../utility'
import { resolvesBundled } from '../action/resolve'
import { providedBy, targetFeatures } from './applicability'
import { titleFacts } from './title'
import { termFacts } from './term'
import { definitionKind, exampleDocument } from './graphqlPoint'
import {
  chooseOptionDescs, featureOptionTexts, optionDocFacts, optionDocRows, optionDocTexts,
} from './optiondoc'
import {
  assembleOptionSpec, legacyRoot, optionRecords, placeClientOptspec, shippedPath,
} from './option'
import type { OptionRecord } from './option'
import { placeExamples } from './optspec'
import {
  EXCHANGE_IDS, EXCHANGE_KINDS, KIND_SLOTS, applyBinding, bindCredentials, kindFeature,
  primaryBasic, primaryBinding, refuseRequiredCredentials, setDrop, slotPaths,
} from './credential'
import type { Binding } from './credential'
import { onlyActions, quickCalls, quickCounts, quickEntities } from './quickstart'
import type { QuickScope } from './quickstart'
import { deriveSecurity, requiredSets } from './security'
import { entityDiagram } from './diagram'
import { sentArgFacts } from './sentArg'
import { fillFileSteps } from './flowGuard'


// No fact rule reads these, and they are most of a large model. A model's
// facts are left out too: the rules compute every one afresh.
const UNREAD = ['entity', 'flow', 'fact']

// No rule reads these: `info.security` is derived from them.
const DERIVED_FROM = ['scheme', 'requirement']


function isMap(v: any): boolean {
  return null != v && 'object' === typeof v && !Array.isArray(v)
}


function copyFacts(from: any, to: any): void {
  for (const [key, val] of Object.entries(from)) {
    if ('fact' === key) {
      if (isMap(val) && 0 < Object.keys(val as object).length) {
        to.fact = val
      }
    }
    else if (isMap(val) && isMap(to[key])) {
      copyFacts(val, to[key])
    }
  }
}


// Computes every fact once and writes it into the model beside what it
// describes, as `fact`. Templates read facts with `fact`; none computes one.
function applyFacts(model: any): any {
  deriveSecurity(model)
  const kit = model?.main?.[KIT]
  if (!isMap(kit)) {
    return model
  }

  const input: any = {}
  for (const [key, val] of Object.entries(kit)) {
    if (!UNREAD.includes(key)) {
      input[key] = val
    }
  }
  if (isMap(kit.target)) {
    input.target = ruleTargets(kit.target)
  }
  if (isMap(kit.feature)) {
    input.feature = withoutFacts(kit.feature)
  }
  input.config = { ...(isMap(kit.config) ? kit.config : {}), auth: mapOr(kit.config?.auth) }
  input.info = { ...Object.fromEntries(Object.entries(mapOr(kit.info))
    .filter(([key]) => !DERIVED_FROM.includes(key))), security: mapOr(kit.info?.security) }

  const server = ruleServer(kit.info)
  const servers = declaredServers(kit.info)
  const declared = declaredSets(kit.info)
  const schemes = declaredSchemes(kit.info, declared)
  const entity = Object.fromEntries(Object.keys(mapOr(kit.entity)).map((name) => [name, {}]))
  const quick = quickCalls(model)
  const lead = quickEntities(model)

  // The credentials are bound before the rules run: the texts they escape
  // name the options the primary scheme reads.
  const options = optionRecords(model)
  const binding = bindCredentials(kit, schemes, options, everyDeclared(kit.info, declared))
  options.push(...applyBinding(options, schemes, binding, mapOr(kit.feature), !isAuthActive(model)))
  refuseRequiredCredentials(options, binding, schemes)
  schemes.forEach((s: any, i: number) => { s.kind = binding.kind[i] })
  input.derive = { ...mapOr(kit.derive), auth: { ...mapOr(kit.derive?.auth), basic: primaryBasic(kit) } }
  const primary = primaryBinding(binding)
  const named = slotPaths(options, primary.kind, primary.slot, 2)
  input.optname = { apikey: named[0] ?? 'apikey', password: named[1] ?? 'password' }

  const optdoc = optionDocRows(model, options)
  const texts = [...docTexts(model), ...optionDocTexts(kit, optdoc), ...featureOptionTexts(kit, options)]
  const escape = Object.fromEntries(texts.map((t, i) => ['t' + i, { raw: t.raw, vendor: t.vendor }]))

  const path = factRulesFile()
  const src = JSON.stringify({
    name: 'string' === typeof model.name ? model.name : '',
    main: { [KIT]: input }, server: server.rule, entity, escape,
    servers: Object.fromEntries(servers.map((s, i) => [String(i), s.rule])),
    schemes: Object.fromEntries(schemes.map((s, i) => [String(i), ruleScheme(s)])),
    quick: Object.fromEntries(QUICK_SCOPES.map((scope) => [scope, quickCounts(quick[scope])])),
  }).slice(1, -1) + '\n' + quickTexts(kit) + readFileSync(path, 'utf8')

  const errs: any[] = []
  const out = new Aontu().generate(src, { path, errs })
  if (0 < errs.length || null == out?.main?.[KIT]) {
    throw new Error('sdkgen facts: the fact rules did not evaluate: ' +
      errs.map((e: any) => `[${e.why}] ${e.msg}`).join(' | '))
  }

  copyFacts(out.main[KIT], kit)
  linkConsumers(kit.target, out.main[KIT].target)
  termFacts(kit.target)
  kit.fact = isMap(kit.fact) ? kit.fact : {}
  kit.fact.active = activeNames(kit.target)
  serverFacts(kit.fact, server, out.server.variables)
  kit.fact.schemes = schemeFacts(schemes, mapOr(out.schemes), binding, options,
    true === kit.fact.auth.required)
  kit.fact.sets = setFacts(declared.sets, kit.fact.schemes, mapOr(out.schemes), options,
    true === kit.fact.auth.required)
  authNeeds(kit.fact.auth, kit.fact.schemes, binding, options)
  kit.fact.auth.dropped = declared.sets.filter((set) => '' !== set.drop)
    .map((set) => ({ set: set.names.join(SET_JOIN), reason: set.drop }))
  sentArgFacts(kit)
  fillFileSteps(kit)
  kit.fact.auth.unchosen = []
  kit.fact.servers = serverNames(servers, mapOr(out.servers), kit.fact.schemes, kit.fact.sets,
    declared, text(kit.info?.security?.scheme), kit.fact.auth.unchosen)
  kit.fact.env.entid = Object.fromEntries(Object.keys(entity).map((name) =>
    [name, out.entity[name].fact.entid]))
  kit.fact.ops = entityOps(kit.entity)
  kit.fact.sharedOps = sharedOps(kit.entity, kit.fact.ops)
  kit.fact.deepObject = deepObjects(kit.entity)
  kit.fact.diagram = entityDiagram(kit.entity, false !== kit.diagram?.active, diagramHref(model))
  kit.fact.package = legacyProjectPackages(model)
  kit.fact.option = Object.fromEntries(options.map((rec) => [rec.name, rec]))
  kit.fact.optspec = assembleOptionSpec(options, targetFeatures(model, undefined), undefined,
    legacyRoot(kit))
  placeClientOptspec(kit, kit.fact.optspec)
  placeExamples(model)
  kit.fact.optdoc = optionDocFacts(optdoc,
    schemeListings(kit.fact.optdoc, kit.fact.auth, kit.fact.schemes, kit.fact.sets, options))
  releaseTags(model)
  texts.forEach((t, i) => place(t.at, t.path, out.escape['t' + i]))
  chooseOptionDescs(kit, optdoc)
  kit.fact.field = mapOr(kit.fact.field)
  kit.fact.quick = quickFacts(quick, out)
  kit.fact.quick.top.entity = lead.top
  kit.fact.quick.readme.entity = lead.readme
  kit.fact.quick.top.actions = kit.fact.quick.readme.actions = onlyActions(model)
  kit.fact.quick.data.entity = lead.data
  titleFacts(kit.target)
  kit.fact.external = externalTargets(model)
  place(kit, ['definitionKind'], definitionKind(model))
  place(kit, ['document'], exampleDocument(model))
  return model
}


const QUICK_SCOPES: QuickScope[] = ['top', 'readme', 'surface', 'data']
const QUICK_NOTES = ['optional', 'unspecified', 'required']
const QUICK_FORMS = ['option', 'env']

// Each quick-start sentence in each form, escaped by the rules: the credential
// it names is spelled by the rules too. None where the model has no wording.
function quickTexts(kit: any): string {
  const doc = mapOr(kit.quickdoc)
  const notes = QUICK_NOTES.filter((note) => 'string' === typeof doc[note])
  return [`escape: quick_blank: { raw: '', vendor: false }`,
    ...notes.flatMap((note) => QUICK_FORMS.map((form) =>
      `escape: quick_${note}_${form}: { raw: rep($.main.${KIT}.quickdoc.${note}, ` +
      `"[{]credential[}]", $.quickname.${form}), vendor: false }`)),
  ].join('\n') + '\n'
}


// What each quick start shows of the credential, the calls it was judged on,
// its sentence in each form, and the one above its steps, which names the
// variables, each blank where it says nothing.
function quickFacts(quick: ReturnType<typeof quickCalls>, out: any): Record<string, any> {
  return Object.fromEntries(QUICK_SCOPES.map((scope) => {
    const decided = out.quick[scope].fact
    const text = Object.fromEntries(QUICK_FORMS.map((form) =>
      [form, out.escape['quick_' + decided.note + '_' + form] ?? out.escape.quick_blank]))
    return [scope, {
      calls: quick[scope].map(({ entity, op, credential }) => ({ entity, op, credential })),
      credential: decided.credential, key: decided.key, note: decided.note, text,
      before: (decided.before && out.escape.quick_required_env) || out.escape.quick_blank,
    }]
  }))
}


// The active targets placed in another repository, read here because the model
// the project's Root receives, which its documents read, leaves them out.
function externalTargets(model: any): { name: string, title: string, surface: string,
  term: { word: string, noun: string }, dir: string, url: string }[] {
  const target = mapOr(model.main[KIT].target)
  return model.main[KIT].fact.active
    .filter((name: string) => 'external' === target[name].fact?.place)
    .map((name: string) => ({
      name,
      title: target[name].fact.title,
      surface: target[name].fact.surface,
      term: target[name].fact.term,
      dir: target[name].fact.dir,
      url: '' === String(target[name].output?.repo ?? '') ? '' : repoInfo(model, name).repoUrl,
    }))
}


function mapOr(value: any): any {
  return isMap(value) ? value : {}
}


function withoutFacts(items: any): any {
  return Object.fromEntries(Object.entries(items).map(([name, item]: [string, any]) =>
    [name, isMap(item) ? { ...item, fact: undefined } : item]))
}


// The URL's variables in the order serverVariables gives them: as the URL names
// them, then the declared ones it does not. A variable the URL names but the
// spec omits is declared here, empty, so the rules decide it with the rest.
const SERVER_VAR_RE = /\{([A-Za-z0-9_]+)\}/g

function ruleServer(info: any): { rule: any, order: string[], declared: any } {
  const { url, order, declared } = serverVariableOrder(info?.servers?.[0])

  const variables = Object.fromEntries(order.map((name) =>
    [name, { default: variableDefault(declared[name]) }]))
  return { rule: { url, variables }, order, declared }
}


function serverVariableOrder(server: any): { url: string, order: string[], declared: any } {
  const url: string = 'string' === typeof server?.url ? server.url : ''
  const declared = mapOr(server?.variables)

  const order = [...new Set([...url.matchAll(SERVER_VAR_RE)].map((m) => m[1]))]
  order.push(...Object.keys(declared).filter((name) => !order.includes(name)))
  return { url, order, declared }
}


function variableDefault(decl: any): string {
  return 'string' === typeof decl?.default ? decl.default : ''
}


type DeclaredServer = {
  rule: { url: string, description: string, name: string }
  variables: Record<string, string>
  scheme: string
}

const text = (v: any) => 'string' === typeof v ? v : ''

// Every server in the order the model lists them, with each variable's default.
function declaredServers(info: any): DeclaredServer[] {
  return (Array.isArray(info?.servers) ? info.servers : []).map((server: any) => {
    const { url, order, declared } = serverVariableOrder(server)
    return {
      rule: { url, description: text(server?.description), name: text(server?.name) },
      variables: Object.fromEntries(order.map((name) => [name, variableDefault(declared[name])])),
      scheme: text(server?.scheme),
    }
  })
}


// aontu cannot compare map members, so a shared server name is made unique:
// the first keeps it, each later one the lowest free suffix `_<n>`. `scheme`
// is what a client that reads no sets sends. A scheme accepted although it
// names no set (the primary, a lone set's scheme, a join of declared schemes)
// chooses none and is warned of.
function serverNames(servers: DeclaredServer[], decided: any, schemes: SchemeFact[],
  sets: SetFact[], declared: ReturnType<typeof declaredSets>, primary: string, unchosen: any[]):
  { name: string, url: string, description: string, variables: Record<string, string>,
    scheme: string, set: string }[] {
  const own = servers.map((_s, i) => String(decided[String(i)]?.fact?.name ?? i))
  const taken = new Set<string>()
  const every = [...declared.scheme.keys()]
  return servers.map((server, i) => {
    let name = own[i]
    for (let n = 2; taken.has(name) || (2 < n && own.includes(name)); n++) {
      name = own[i] + '_' + n
    }
    taken.add(name)
    const rule = { name, url: server.rule.url, description: server.rule.description,
      variables: server.variables }
    const named = every.includes(server.scheme)
    const set = '' === server.scheme ? '' : named ?
      sets.find((s) => 1 === s.scheme.length && server.scheme === s.scheme[0])?.name ?? null :
      namedSet(server.scheme, sets)
    if (null != set) {
      const alone = sets.find((s) => set === s.name)?.scheme
      return { ...rule, scheme: 1 === alone?.length ? alone[0] : '', set }
    }
    const parts = named ? [server.scheme] : server.scheme.split(SET_JOIN)
    const known = parts.every((part) => every.includes(part))
    const accepted = named ? primary === server.scheme || server.scheme === declared.sets[0]?.names[0] ||
      declared.sets.some((s) => 1 === s.names.length && server.scheme === s.names[0]) :
      known && 1 < parts.length
    if (!accepted) {
      throw new SdkGenError('Server "' + name + '" uses the security scheme "' + server.scheme +
        '", which ' + (!known ? 'the API does not declare: it declares ' +
          (0 === every.length ? 'none' : every.join(', ')) :
          'no set of the API holds alone: its sets are ' + setList(sets)) + '.')
    }
    unchosen.push({ server: name, scheme: server.scheme })
    const alone = named && schemes.some((s) => server.scheme === s.scheme)
    return { ...rule, scheme: alone ? server.scheme : '', set: '' }
  })
}


const SET_JOIN = '+'


// The set a name chooses: the schemes' names joined in any order, or one
// scheme's name for the set that holds it alone.
function namedSet(name: string, sets: SetFact[]): string | null {
  const key = setKey(name)
  return sets.find((s) => key === [...s.scheme].sort().join(SET_JOIN))?.name ?? null
}


function setKey(name: string): string {
  return name.split(SET_JOIN).sort().join(SET_JOIN)
}


function setList(sets: SetFact[]): string {
  return 0 === sets.length ? 'none' : sets.map((s) => s.name).join(', ')
}


type SchemeFact = {
  scheme: string
  primary: boolean
  kind: 'apikey' | 'bearer' | 'basic' | 'hmac' | 'client' | 'refresh'
  in: string
  name: string
  prefix: string
  // Each slot of the kind and the id of the record it reads.
  slot: Record<string, string>
  needs: string[]
  credential: string[]
  hmac?: Record<string, any>
  exchange?: Record<string, any>
}

// A set of schemes a client can send, in declared order: the records it is
// sent with where no feature stands in for them (`option`), and the features
// that do where the caller holds no token (`feature`).
type SetFact = {
  name: string
  scheme: string[]
  option: string[]
  credential: string[]
  feature: string[]
}

type DeclaredSet = { names: string[], drop: string }

const HMAC_TOKENS = ['method', 'path', 'query', 'host', 'contenttype', 'nonce', 'timestamp',
  'bodyhash', 'id', 'signature']
const HMAC_CHOICES: Record<string, string[]> = {
  digest: ['sha256', 'sha512'],
  decode: ['utf8', 'hex', 'base64'],
  output: ['hex', 'base64', 'base64url'],
  time: ['unix', 'unixms', 'iso'],
  path: ['path', 'path+query'],
}

// The declared sets and the schemes they name, each set with why it is not
// sent, or ''. A model from apidef 8 has the primary alone, then each
// alternative of `info.security`.
function declaredSets(info: any): { sets: DeclaredSet[], scheme: Map<string, any> } {
  const scheme = new Map<string, any>()
  let names: string[][] = []
  if (Array.isArray(info?.requirement) && isMap(info?.scheme)) {
    names = requiredSets(info)
    names.flat().forEach((name) => scheme.set(name, info.scheme[name]))
  }
  else if (isMap(info?.security)) {
    const alternatives = (Array.isArray(info.security.alternatives) ? info.security.alternatives : [])
      .filter((set: any) => Array.isArray(set) && 0 < set.length && set.every(isMap))
    const seen = new Set<string>()
    for (const set of [[info.security], ...alternatives]) {
      const key = JSON.stringify(set.map((s: any) => text(s.scheme)).sort())
      if (!seen.has(key)) {
        seen.add(key)
        names.push(set.map((s: any) => text(s.scheme)))
        set.forEach((s: any) => scheme.has(text(s.scheme)) || scheme.set(text(s.scheme), s))
      }
    }
  }
  return {
    sets: names.map((set) => ({ names: set, drop: setDrop(set, (name) => scheme.get(name), names) })),
    scheme,
  }
}


// Every scheme a set names, sent or not: what the binding counts. The primary
// is the one `declaredSchemes` names, so each scheme counts in its own kind.
function everyDeclared(info: any, declared: ReturnType<typeof declaredSets>): any[] {
  const primary = text(info?.security?.scheme)
  const names = [...new Set(declared.sets.flatMap((set) => set.names))]
  return names.map((name) => ({ ...declared.scheme.get(name), scheme: name, primary: name === primary }))
}


// The primary, then each scheme a set sends alone, then each sent only with
// another, each once. `corrected` takes the project's 4.x keys of
// `main.kit.config.auth`, which correct the first set where it has one scheme.
function declaredSchemes(info: any, declared: ReturnType<typeof declaredSets>): any[] {
  const security = info?.security
  const kept = declared.sets.filter((set) => '' === set.drop)
  if (!isMap(security) || 0 === kept.length) {
    return []
  }
  const primary = text(security.scheme)
  const names = [...new Set([primary,
    ...kept.filter((set) => 1 === set.names.length).map((set) => set.names[0]),
    ...kept.flatMap((set) => set.names)])]
  return names.map((name) => {
    const s = name === primary ? { ...declared.scheme.get(name), ...security } :
      declared.scheme.get(name)
    const rule: any = { scheme: name, type: text(s?.type), primary: name === primary,
      corrected: name === primary && 1 === kept[0].names.length }
    for (const key of ['in', 'name', 'prefix', 'http']) {
      if ('string' === typeof s?.[key]) {
        rule[key] = s[key]
      }
    }
    if (isMap(s?.hmac)) {
      rule.hmac = s.hmac
    }
    if (isMap(s?.exchange)) {
      rule.exchange = Object.fromEntries(Object.entries(s.exchange).filter(([key]) => 'active' !== key))
    }
    return rule
  })
}


// What the rules read of a scheme: not its HTTP word or its exchange, which
// decide its kind before they run.
function ruleScheme(s: any): any {
  const { http: _http, exchange: _exchange, ...rule } = s
  return rule
}


// The rules decide how many slots a scheme takes; the binding, which records.
function schemeFacts(schemes: any[], decided: any, binding: Binding, records: OptionRecord[],
  required: boolean): SchemeFact[] {
  return schemes.map((s: any, i: number) => {
    const f = decided[String(i)]?.fact ?? {}
    const needs = slotPaths(records, binding.kind[i], binding.slot[i], f.takes, true)
    const out: SchemeFact = {
      scheme: s.scheme, primary: s.primary, kind: f.kind, in: f.in, name: f.name,
      prefix: f.prefix, slot: binding.slot[i], needs, credential: required ? [...needs] : [],
    }
    if ('hmac' === f.kind) {
      out.hmac = signingFormat(s.scheme, f.hmac)
    }
    if (null != s.exchange) {
      out.exchange = s.exchange
    }
    return out
  })
}


// Each set's records: those its schemes send, or for an exchange kind the
// token a caller may hold; a record the project switches off is not sent.
function setFacts(sets: DeclaredSet[], schemes: SchemeFact[], decided: any,
  records: OptionRecord[], required: boolean): SetFact[] {
  const sent = (s: SchemeFact) => {
    const at = schemes.indexOf(s)
    const takes = EXCHANGE_KINDS.includes(s.kind) ? 1 : decided[String(at)]?.fact?.takes ?? 0
    return KIND_SLOTS[s.kind].slice(0, takes).map(([slotname]) => s.slot[slotname])
      .filter((id) => false !== records.find((rec) => id === rec.name)?.active)
  }
  return sets.filter((set) => '' === set.drop).map((set) => {
    const members = set.names.map((name) => schemes.find((s) => name === s.scheme) as SchemeFact)
    const option = [...new Set(members.flatMap(sent))]
    return {
      name: set.names.join(SET_JOIN), scheme: [...set.names], option,
      credential: required ? [...option] : [],
      feature: [...new Set(members.map((s) => kindFeature(s.kind)).filter((f) => '' !== f))],
    }
  })
}


// The rules split the templates; what no target could sign with fails here.
function signingFormat(scheme: string, format: any): Record<string, any> {
  const refuse = (why: string) => {
    throw new SdkGenError('The hmac security scheme "' + scheme + '" ' + why + '.')
  }
  if (!isMap(format) || 'string' !== typeof format.header || '' === format.header) {
    refuse('declares no `header` to send its signature in')
  }
  for (const part of ['value', 'sign']) {
    const parts = format[part]
    if (!Array.isArray(parts) || 0 === parts.length % 2) {
      refuse('declares no `' + part + '` template, or one whose braces do not pair')
    }
    const unknown = parts.filter((p: string, j: number) => 1 === j % 2 && !HMAC_TOKENS.includes(p))
    if (0 < unknown.length) {
      refuse('names ' + unknown.map((t: string) => '{' + t + '}').join(', ') + ' in its `' + part +
        '` template; the tokens are ' + HMAC_TOKENS.map((t) => '{' + t + '}').join(', '))
    }
  }
  if (!format.value.includes('signature') || format.sign.includes('signature')) {
    refuse('must send {signature} in its `value` template and cannot sign it')
  }
  const choices: [string, any][] = [['digest', format.digest], ['decode', format.decode],
    ['output', format.output], ['time', format.time], ['path', format.path],
    ['digest', format.body?.digest], ['output', format.body?.output],
    ['output', format.nonce?.output]]
  for (const [kind, value] of choices) {
    if (!HMAC_CHOICES[kind].includes(value)) {
      refuse('declares ' + JSON.stringify(value) + ' where it takes one of ' +
        HMAC_CHOICES[kind].join(', '))
    }
  }
  if (!Number.isInteger(format.nonce?.bytes) || format.nonce.bytes < 1) {
    refuse('declares a nonce of ' + JSON.stringify(format.nonce?.bytes) + ' bytes')
  }
  return format
}


// The primary's: the options it reads (`needs`), and those construction is
// refused without, none unless the project requires them (`credential`).
function authNeeds(auth: any, schemes: SchemeFact[], binding: Binding,
  records: OptionRecord[]): void {
  const primary = schemes.find((s) => s.primary)
  const bound = primaryBinding(binding)
  const needs = null != primary ? primary.needs : slotPaths(records, bound.kind, bound.slot,
    true !== auth.takes ? 0 : true === auth.secret ? 2 : 1, true)
  auth.kind = bound.kind
  auth.slot = bound.slot
  auth.needs = needs
  auth.credential = true === auth.required ? [...needs] : []
  auth.renamed = binding.renamed
}


// A scheme that shares its kind takes an id from its name; where another holds
// that id, it takes the next free number, which `bind` can replace.
function warnCredentialNames(model: any, log: any): void {
  const renamed = model?.main?.[KIT]?.fact?.auth?.renamed
  if (!Array.isArray(renamed) || 0 === renamed.length) {
    return
  }
  log.warn({
    point: 'credential-name',
    renamed,
    note: renamed.map((r: any) => 'security scheme `' + r.scheme + '` reads option `' + r.to +
      '`' + ('' === r.from ? '' : ', as `' + r.from + '` is taken')).join('; ') +
      '. To choose the options, bind them under main.kit.config.auth.bind.',
  })
}


// A credential no scheme reads, at a path the project gave it: a client given
// it there is refused, so the path only misleads.
function warnUnusedCredentials(model: any, log: any): void {
  const moved = Object.values(mapOr(model?.main?.[KIT]?.fact?.option)).filter((rec: any) =>
    'string' === typeof rec?.unused && '' !== rec.unused && rec.path !== shippedPath(rec.name))
  if (0 === moved.length) {
    return
  }
  log.warn({
    point: 'credential-unused',
    unused: moved.map((rec: any) => ({ option: rec.name, path: rec.path, reason: rec.unused })),
    note: moved.map((rec: any) => 'option `' + rec.name + '` is set at `' + rec.path +
      '`, which no security scheme reads: ' + rec.unused).join('; ') +
      '. A client given it there is refused: remove its path from main.kit.option, or bind ' +
      'a scheme to it under main.kit.config.auth.bind.',
  })
}


// Rows that depend on every scheme, which aontu cannot iterate, keyed by option
// id. A scheme is worth naming only where there is another to choose. A
// credential is listed where a scheme sends it, and the primary's first always.
function schemeListings(decided: any, auth: any, schemes: SchemeFact[], sets: SetFact[],
  records: OptionRecord[]): any {
  const listed = (yes: boolean) => ({ listed: true === auth.apikey && yes })
  const signed = schemes.some((s) => 'hmac' === s.kind)
  const first = slotPaths(records, auth.kind, auth.slot, 1)
  const sent = new Set<string>([...first, ...auth.needs, ...schemes.flatMap((s) => s.needs)])
  const credentials = Object.fromEntries(records
    .filter((rec) => rec.active && 'credential' === rec.group && null == rec.feature &&
      !EXCHANGE_IDS.includes(rec.name))
    .map((rec) => [rec.name, listed(sent.has(rec.path))]))
  return {
    ...mapOr(decided),
    ...credentials,
    'auth.scheme': listed(1 < sets.length),
    'system.now': listed(signed),
    'system.nonce': listed(signed),
  }
}


// aontu lists no map's keys, so the variables the rules decided are listed here.
function serverFacts(facts: any, server: any, decided: any): void {
  facts.server = server.order.map((name: string) => {
    const decl = mapOr(server.declared[name])
    return {
      name,
      dflt: server.rule.variables[name].default,
      required: decided[name].fact.required,
      description: 'string' === typeof decl.description ? decl.description : '',
    }
  })
  facts.env.server = Object.fromEntries(server.order.map((name: string) =>
    [name, decided[name].fact.env]))
}


// Each entity's canonical operations, in canonical order: the list aontu
// cannot build from a map. An action-only operation counts. They sit outside
// the entities, which some tests print whole into generated source.
function entityOps(entity: any): Record<string, string[]> {
  return Object.fromEntries(Object.entries(mapOr(entity))
    .filter(([, ent]) => isMap(ent))
    .map(([name, ent]: [string, any]) => [name, CANON_OP_ORDER.filter((op: string) =>
      isMap(ent.op?.[op]) && false !== ent.op[op].active)]))
}


// Every active entity has the same operations: one interface describes all.
function sharedOps(entity: any, ops: Record<string, string[]>): boolean {
  const active = Object.keys(ops).filter((name: string) => false !== entity[name].active)
  return 0 < active.length && active.every((name: string) => ops[name].join() === ops[active[0]].join())
}


// Where an active call declares the deepObject style: an argument of its query,
// or a field of its form or multipart body.
function deepObjects(entity: any): { query: boolean, field: boolean } {
  const active = (map: any): any[] =>
    Object.values(mapOr(map)).filter((one: any) => isMap(one) && false !== one.active)
  const points: any[] = active(entity).flatMap((ent: any) => active(ent.op))
    .flatMap((op: any) => Object.values(op.points ?? {}))
    .filter((pt: any) => isMap(pt) && false !== pt.a && 'graphql' !== pt.k)
  const deep = (one: any) => 'deepObject' === one?.style && false !== one.a
  return {
    query: points.some((pt: any) => Object.values(pt.g?.query ?? {}).some(deep)),
    field: points.some((pt: any) => ['form', 'multipart'].includes(pt.rb?.kind) &&
      Object.values(pt.rb.fields ?? {}).some(deep)),
  }
}


// The tag before a version: `<prefix>/v`, else `v` for the tree's one npm
// package or its main one, else `<target>/v`, and empty when switched off.
// Only code compares package names, so this is the pass's, not a rule's.
function releaseTags(model: any): void {
  const kit = model.main[KIT]
  const target = mapOr(kit.target)
  const npm = kit.fact.active.filter((name: string) => isMap(target[name]?.fact) &&
    'external' !== target[name].fact.place &&
    'npm' === (target[name].publish?.registry?.name || '') && hasPackageName(model, name) &&
    'inactive' !== registryState(model, name))
  // A model with no name, built by hand, has no package names to compare.
  const primary = (name: string) => npm.includes(name) && (1 === npm.length ||
    (null != model.name && packageName(model, name) === mainPackage(model)))

  for (const name of Object.keys(target)) {
    if (isMap(target[name]?.fact)) {
      const tag = mapOr(target[name].publish?.tag)
      const prefix = 'string' === typeof tag.prefix ? tag.prefix : ''
      target[name].fact.tag = false === tag.active ? '' :
        '' !== prefix ? prefix + '/v' : primary(name) ? 'v' : name + '/v'
    }
  }
}


// aontu lists no map's keys, so the active targets are named here.
function activeNames(target: any): string[] {
  return !isMap(target) ? [] : Object.keys(target).sort()
    .filter((name: string) => isMap(target[name]) && false !== target[name].active)
}


// A hand-built model may lack the slots the rules read. `legacy` is what a
// bundled target's origin was before its definition declared `surface` and
// `consumes`; only code can say whether its provenance leads to the scaffold.
function ruleTargets(target: any): any {
  const out: any = {}
  for (const [name, decl] of Object.entries(withoutFacts(target)) as [string, any][]) {
    const origin = null == decl?.origname || '' === decl.origname ? name : String(decl.origname)
    out[name] = !isMap(decl) ? decl : {
      ...decl,
      name: null == decl.name ? name : decl.name,
      origname: null == decl.origname ? '' : decl.origname,
      surface: null == decl.surface ? '' : decl.surface,
      consumes: null == decl.consumes ? '' : decl.consumes,
      legacy: legacyConsumer(resolvesBundled(decl, name) ? origin : ''),
    }
  }
  return out
}


// The rules name the origin a target builds on; only the installed keys can
// say which target that is, and which targets build on each one.
function linkConsumers(target: any, derived: any): void {
  if (!isMap(target) || !isMap(derived)) {
    return
  }

  const names = Object.keys(target).sort().filter((name: string) => isMap(target[name]?.fact))
  for (const name of names) {
    const wraps = derived[name]?.derive?.wraps
    target[name].fact.wraps = 'string' === typeof wraps ? wraps : ''
    target[name].fact.consumes = consumed(target, name, wraps)
  }
  for (const name of names) {
    target[name].fact.consumers = names.filter((other: string) =>
      false !== target[other].active && name === target[other].fact.consumes)
  }
}


function consumed(target: any, name: string, wraps: any): string {
  if ('string' !== typeof wraps || '' === wraps) {
    return ''
  }
  if (isMap(target[wraps])) {
    return wraps
  }

  const found = Object.keys(target).sort().filter((other: string) =>
    other !== name && wraps === target[other]?.fact?.origin)
  if (1 < found.length) {
    throw new SdkGenError('Target "' + name + '" builds on ' + wraps + ', and ' +
      found.length + ' installed targets come from it: ' + found.join(', ') +
      '. Name one in its own model, as `consumes: \'<target>\'`.')
  }
  return found[0] ?? ''
}


// Written only when made: writing back a node read through a wrapping proxy nests it.
function place(at: any, path: string[], forms: any): void {
  if (!isMap(at.fact)) {
    at.fact = {}
  }
  let node = at.fact
  for (const key of path.slice(0, -1)) {
    if (!isMap(node[key])) {
      node[key] = {}
    }
    node = node[key]
  }
  node[path[path.length - 1]] = forms
}


function fact(node: any, name: string): any {
  const facts = node?.fact
  if (!isMap(facts) || !(name in facts)) {
    throw new Error(`sdkgen facts: '${node?.name ?? '?'}' has no fact '${name}': ` +
      'the model did not pass through applyFacts, or lacks what the fact reads')
  }
  return facts[name]
}


// A plan no Root can write: several targets claiming the project root, or a
// target there beside the root documents, which would overwrite its own.
// `external` names the targets this run writes elsewhere; a target with no
// `output` claims no place at all.
function refuseRootPlan(model: any, external: string[] = []): void {
  const kit = model.main[KIT]
  const target = kit.target || {}
  const atRoot = Object.keys(target).sort().filter((name: string) =>
    !external.includes(name) && false !== target[name].active &&
    null != target[name].output && 'root' === fact(target[name], 'place'))

  if (1 < atRoot.length) {
    throw new SdkGenError(
      'Only one target can be generated at the project root, and ' +
      atRoot.length + ' declare `output: root: true`: ' + atRoot.join(', ') + '.')
  }

  if (1 === atRoot.length && fact(kit, 'top')) {
    throw new SdkGenError(
      'Target "' + atRoot[0] + '" is generated at the project root, where the ' +
      'SDK repository files (README, LICENSE, Makefile, workflows) would ' +
      'overwrite its own. Declare `main: kit: phase: top: active: false` in ' +
      'model/project.aontu.')
  }
}


type UnsignedDigest = { target: string, scheme: string, digest: string }

// Each digest a declared hmac scheme needs that an active signing target's
// signer lacks; that target's client refuses the scheme at construction.
function unsignedDigests(model: any): UnsignedDigest[] {
  const kit = model?.main?.[KIT]
  const schemes: SchemeFact[] = Array.isArray(kit?.fact?.schemes) ? kit.fact.schemes : []
  const targets = isMap(kit?.target) ? kit.target : {}
  const out: UnsignedDigest[] = []
  for (const name of activeNames(targets)) {
    const target = targets[name]
    const carried = target.sign?.digest
    if (!Array.isArray(carried) || !providedBy(target).includes('sign')) {
      continue
    }
    for (const s of schemes.filter((s) => 'hmac' === s.kind)) {
      const needed = [...new Set([s.hmac?.digest, s.hmac?.body?.digest])]
      for (const digest of needed.filter((d) => 'string' === typeof d && !carried.includes(d))) {
        out.push({ target: name, scheme: s.scheme, digest })
      }
    }
  }
  return out
}


function warnUnsignedDigests(model: any, log: any): UnsignedDigest[] {
  const unsigned = unsignedDigests(model)
  if (0 < unsigned.length) {
    log?.warn?.({
      point: 'hmac-digest-unsigned', unsigned,
      note: 'a target\'s request signer does not carry the digest a security scheme needs: ' +
        unsigned.map((u) => `${u.target} lacks ${u.digest}, which "${u.scheme}" signs with`)
          .join('; ') +
        '. Its client refuses that scheme at construction: choose another scheme with ' +
        (model.main[KIT].fact.option['auth.scheme']?.path ?? 'auth.scheme') +
        ', or generate a target whose signer carries the digest',
    })
  }
  return unsigned
}


// A client that sends one scheme per server cannot send a server's set of
// several, and sends the scheme it is given, else the API's own.
function warnServerSets(model: any, log: any): string[] {
  const kit = model?.main?.[KIT]
  const decided = Array.isArray(kit?.fact?.servers) ? kit.fact.servers : []
  const sets = decided.filter((server: any) => '' !== text(server?.set) && '' === server.scheme)
    .map((server: any) => `server "${server.name}" defaults to the set "${server.set}"`)
  if (0 < sets.length) {
    log?.warn?.({
      point: 'server-scheme-set', sets,
      note: sets.join('; ') + '. A target whose client sends one scheme per server uses the' +
        ' scheme the client is given there, else the API\'s own',
    })
  }
  const unchosen = Array.isArray(kit?.fact?.auth?.unchosen) ? kit.fact.auth.unchosen : []
  if (0 < unchosen.length) {
    log?.warn?.({
      point: 'server-scheme-unchosen', unchosen,
      note: unchosen.map((u: any) => `server "${u.server}" defaults to "${u.scheme}"`).join('; ') +
        ', which names no set of the API a client can choose. A client that reads sets chooses' +
        ' its set there as it would with no default; its sets are ' +
        setList(Array.isArray(kit.fact.sets) ? kit.fact.sets : []),
    })
  }
  return sets
}


// A set no client can send is left out; with none left, the SDK declares no
// security.
function warnDroppedSets(model: any, log: any): any[] {
  const kit = model?.main?.[KIT]
  const dropped = Array.isArray(kit?.fact?.auth?.dropped) ? kit.fact.auth.dropped : []
  if (0 < dropped.length) {
    const none = !Array.isArray(kit.fact.sets) || 0 === kit.fact.sets.length
    log?.warn?.({
      point: 'security-set-dropped', dropped,
      note: dropped.map((d: any) => 'the security set `' + d.set + '` is left out: ' + d.reason)
        .join('; ') + (none ? '. No set is left, so the SDK declares no security' : ''),
    })
  }
  return dropped
}


// The first set's features the model leaves off: without them a client that
// chooses it, and holds no token, sends it without what they add.
function warnSetFeatures(model: any, log: any): string[] {
  const kit = model?.main?.[KIT]
  const first = Array.isArray(kit?.fact?.sets) ? kit.fact.sets[0] : undefined
  const off: string[] = (first?.feature ?? [])
    .filter((name: string) => true !== kit.feature?.[name]?.fact?.on)
  if (0 < off.length) {
    log?.warn?.({
      point: 'security-set-feature', set: first.name, feature: off,
      note: 'the first security set, `' + first.name + '`, needs the ' + off.join(' and ') +
        ' feature' + (1 < off.length ? 's' : '') + ', which ' +
        off.map((name) => null == kit.feature?.[name] ? name + ' is not in the model' :
          name + ' is off unless a client switches it on').join(' and ') +
        '. A client without ' + (1 < off.length ? 'them' : 'it') + ' sends the set without' +
        (off.includes('hmac') ? ' a signature' : '') +
        (2 === off.length ? ' or' : '') +
        (off.includes('secrets') ? ' a token, unless it gives one' : '') +
        ', and one that requires its credential refuses it',
    })
  }
  return off
}


export type {
  SchemeFact,
  SetFact,
}

export {
  SET_JOIN,
  applyFacts,
  fact,
  namedSet,
  refuseRootPlan,
  unsignedDigests,
  variableDefault,
  warnCredentialNames,
  warnDroppedSets,
  warnSetFeatures,
  warnUnusedCredentials,
  warnServerSets,
  warnUnsignedDigests,
}
