
import Path from 'node:path'

import { JostracaResult, each } from 'jostraca'

import { KIT, getModelPath } from '@voxgig/apidef'

import { providedBy, targetFeatures } from './helpers/applicability'

import { serverVariables } from './helpers/serverVars'
import { pointParts } from './helpers/pointPath'
import {
  MODEL_META, bodyFieldNames, bodyIfGiven, entityRecordIdField, entitySession, isParts, linkedSlotOptions,
  matchBodyFields,
} from './helpers/opShape'
import { configBody, declaresNoBody } from './helpers/media'
import { ownPointFirst, pointGraphql } from './helpers/graphqlPoint'
import { pointCredential } from './helpers/quickstart'
import { isCredentialArg, pointSelect } from './helpers/sentArg'
import { packageVersion } from './helpers/packageMeta'
import { fact, variableDefault } from './helpers/facts'
import { EXCHANGE_KINDS, kindFeature } from './helpers/credential'
import { placeDefaults } from './helpers/option'


function resolvePath(ctx$: any, path: string): any {
  const base = null == ctx$.cmpfolder ? ctx$.folder : ctx$.cmpfolder
  const fullpath = Path.join(base, '.sdk', 'dist', path)
  return fullpath
}


function isAuthActive(model: any): boolean {
  const auth = getModelPath(model, `main.${KIT}.config.auth`,
    { only_active: false, required: false })
  if (null != auth && 'boolean' === typeof auth.active) return auth.active

  const info = getModelPath(model, `main.${KIT}.info`,
    { only_active: false, required: false })
  return !(info && false === info.auth)
}


function resolveAuthPrefix(model: any): string {
  const auth = getModelPath(model, `main.${KIT}.config.auth`,
    { only_active: false, required: false })
  if (null != auth && null != auth.prefix) return String(auth.prefix)

  const security = getModelPath(model, `main.${KIT}.info.security`,
    { only_active: false, required: false })
  if (null != security && null != security.prefix) return String(security.prefix)

  return 'Bearer'
}


// No credential code where the documents say auth is off.
function isAuthSuppressed(model: any): boolean {
  return !isAuthActive(model)
}


function resolveAuthIn(model: any): string {
  const auth = getModelPath(model, `main.${KIT}.config.auth`,
    { only_active: false, required: false })
  if (null != auth && null != auth.in && '' !== auth.in) {
    return String(auth.in).toLowerCase()
  }

  const security = getModelPath(model, `main.${KIT}.info.security`,
    { only_active: false, required: false })
  if (null != security && null != security.in && '' !== security.in) {
    return String(security.in).toLowerCase()
  }

  return 'header'
}


function resolveAuthName(model: any): string {
  const auth = getModelPath(model, `main.${KIT}.config.auth`,
    { only_active: false, required: false })
  if (null != auth && null != auth.name && '' !== auth.name) {
    return String(auth.name)
  }

  const security = getModelPath(model, `main.${KIT}.info.security`,
    { only_active: false, required: false })
  if (null != security && null != security.name && '' !== security.name) {
    return String(security.name)
  }

  return 'Authorization'
}


// The definition's scheme the client's credential placement meets: the primary,
// else the first lone alternative, preferring one whose prefix also matches.
function resolveAuthScheme(model: any): string | undefined {
  const security = getModelPath(model, `main.${KIT}.info.security`,
    { only_active: false, required: false })
  if (null == security) return undefined

  const where = resolveAuthIn(model)
  const name = resolveAuthName(model)
  const prefix = resolveAuthPrefix(model).toLowerCase()
  const same = (a: string, b: string) => 'header' === where ?
    a.toLowerCase() === b.toLowerCase() : a === b
  const candidates = [security, ...(Array.isArray(security.alternatives) ?
    security.alternatives.filter((set: any) => Array.isArray(set) && 1 === set.length)
      .map((set: any) => set[0]) : [])]
    .filter((c: any) => null != c && 'string' === typeof c.scheme)
  const met = candidates.filter((c: any) =>
    String(c.in || 'header').toLowerCase() === where && same(String(c.name || 'Authorization'), name))
  const chosen = met.find((c: any) => String(c.prefix || '').toLowerCase() === prefix) ?? met[0]
  return (chosen ?? security).scheme
}


// Where the client sends the API key, when that is not the Authorization header.
function credentialPlacement(model: any): string {
  if (!isAuthActive(model)) return ''
  const where = resolveAuthIn(model)
  const name = resolveAuthName(model)
  if ('query' === where) return `The client sends the API key as the \`${name}\` query parameter.`
  if ('cookie' === where) return `The client sends the API key as the \`${name}\` cookie.`
  return 'authorization' === name.toLowerCase() ? '' :
    `The client sends the API key in the \`${name}\` header.`
}


// What a quick start says about the credential: where the client sends it,
// where the example sets it, and the quick-start sentence the facts chose.
function quickCredential(model: any, scope: 'top' | 'readme' | 'surface'): string {
  const quick = fact(model.main[KIT], 'quick')[scope]
  return [quick.key ? credentialPlacement(model) : '', quick.text.option.text]
    .filter((said: string) => '' !== said).join(' ')
}


function isHttpBasicAuth(model: any): boolean {
  const auth = getModelPath(model, `main.${KIT}.config.auth`,
    { only_active: false, required: false })
  if (null != auth && null != auth.basic) return Boolean(auth.basic)

  const security = getModelPath(model, `main.${KIT}.info.security`,
    { only_active: false, required: false })
  return null != security && 'http' === security.type &&
    'basic' === String(security.prefix || '').toLowerCase()
}


function resolveAuthExchange(model: any): Record<string, any> | null {
  const security = getModelPath(model, `main.${KIT}.info.security`,
    { only_active: false, required: false })

  const exchange = security?.exchange
  if (null == exchange || 'object' !== typeof exchange) {
    return null
  }

  // Whether the exchange runs is the project's call, so a regeneration never starts one.
  return Object.fromEntries(Object.entries(exchange).filter(([key]) => 'active' !== key))
}


// Only a failure to RESOLVE counts as absent. A module that resolves and then
// throws, from a syntax error, a bug or a missing nested dependency, must
// propagate, or a broken optional component renders nothing unseen.
function loadOptional(ctx$: any, path: string): any {
  const fullpath = resolvePath(ctx$, path)

  try {
    require.resolve(fullpath)
  }
  catch (err: any) {
    return undefined
  }

  return require(fullpath)
}


function requirePath(ctx$: any, path: string, flags?: { ignore?: boolean }): any {
  if (!flags?.ignore) {
    return require(resolvePath(ctx$, path))
  }

  const found = loadOptional(ctx$, path)

  if (undefined === found) {
    ctx$.log.warn({
      point: 'require-missing', path,
      note: path + ': not found at ' + resolvePath(ctx$, path) +
        ', so generation continued without it',
    })
  }

  return found
}


class SdkGenError extends Error {
  constructor(...args: any[]) {
    super(...args)
    this.name = 'SdkGenError'
  }
}


export {
  resolvePath,
  loadOptional,
  requirePath,
  isAuthActive,
  resolveAuthPrefix,
  resolveAuthIn,
  resolveAuthName,
  resolveAuthScheme,
  credentialPlacement,
  quickCredential,
  isAuthSuppressed,
  resolveAuthExchange,
  isHttpBasicAuth,
  SdkGenError,
  CONFIG_DATA_THRESHOLD,
  CONFIG_REPR_VALUES,
  isConfigData,
  configRepr,
  configReprSetting,
  configDefinition,
  configFeatures,
  configOff,
  configOptions,
  configPlaced,
  clean,
  rawStringLiteral,
}


const CONFIG_DATA_THRESHOLD = 256 * 1024


const CONFIG_REPR_VALUES = ['auto', 'data', 'literal']

// A target whose compiler pays more for a literal passes a lower threshold.
function isConfigData(configJson: string, repr?: string, threshold = CONFIG_DATA_THRESHOLD): boolean {
  // An unknown value is REJECTED, not ignored. The aontu declaration
  // documents the closed set but does not enforce it here, and silently
  // treating `repr: 'date'` as `auto` would quietly restore the compile cost
  // this exists to remove - the failure mode being a slow build nobody
  // connects to a typo.
  if (null != repr && '' !== repr && !CONFIG_REPR_VALUES.includes(repr)) {
    throw new SdkGenError(
      'sdkgen: main.kit.config.repr must be one of ' +
      CONFIG_REPR_VALUES.join(', ') + ' (got: ' + repr + ')', {})
  }
  if ('data' === repr) {
    return true
  }
  if ('literal' === repr) {
    return false
  }
  return threshold < Buffer.byteLength(configJson, 'utf8')
}


// The chosen representation, as a word - for generation logs and for the
// per-SDK reporting the fleet regen needs, so a model crossing the threshold
// is visible rather than showing up as an unexplained whole-file diff.
function configRepr(configJson: string, repr?: string, threshold?: number): string {
  return isConfigData(configJson, repr, threshold) ? 'data' : 'literal'
}


// The per-SDK override, or 'auto'. `main.kit.config.repr` is optional, and
// getModelPath throws rather than returning undefined for an absent path.
function configReprSetting(model: any): string {
  try {
    return getModelPath(model, `main.${KIT}.config.repr`) || 'auto'
  }
  catch (_e) {
    return 'auto'
  }
}


const CONFIG_DEFAULT: Record<string, any> = {
  active: true,
  req: false,
  reqd: false,
}

const PAYLOAD_KEYS = ['default', 'example', 'examples']

function clean(o: any, dropDefaults?: boolean): any {
  // Rebuild rather than delete in place: the caller's model is shared with
  // every other component, and mutating it here would strip metadata a later
  // target still needs.
  const prune = (node: any, defaults: boolean): any => {
    if (Array.isArray(node)) return node.map((n: any) => prune(n, defaults))
    if (null != node && 'object' === typeof node) {
      const out: any = {}
      for (const k of Object.keys(node)) {
        if (MODEL_META.includes(k)) continue
        if (undefined === node[k]) continue
        if (defaults && k in CONFIG_DEFAULT && CONFIG_DEFAULT[k] === node[k]) continue
        out[k] = prune(node[k], defaults && !PAYLOAD_KEYS.includes(k))
      }
      return out
    }
    return node
  }
  return prune(o, true === dropDefaults)
}


function rawStringLiteral(s: string): string {
  return "'" + s.replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'"
}


// The closed vocabulary of spec-derived facts a feature may ask for by
// declaring `spec: { <fact>: <options-key> }`. Closed, and resolved through
// one function each, so a feature cannot reach arbitrarily into the model
// and a fact's shape is defined in exactly one place.
const SPEC_FACTS: Record<string, (model: any) => any> = {
  authexchange: resolveAuthExchange,
}


// The argument kinds a call routes outside the body.
const ROUTED_KINDS = ['header', 'cookie', 'query']


const MATCH_OPS = ['list', 'load', 'remove']


// The data fields that fill the path, less those the body declares or transforms.
function pathFields(opname: string, pt: any, kept: string[], alias?: Record<string, string>): { name: string }[] {
  if (MATCH_OPS.includes(opname) || 'graphql' === pt.k) {
    return []
  }
  const reqform = JSON.stringify(pt.t?.req) ?? ''
  const names = each(pt.g?.params).filter((arg: any) => false !== arg.a)
    .flatMap((arg: any) => [arg.n, alias?.[arg.n]])
  return [...new Set(names)]
    .filter((name) => null != name && !kept.includes(name) && !reqform.includes('`reqdata.' + name + '`'))
    .map((name) => ({ name }))
}


// A point's own servers (apidef's `sv`), shaped as the config gives the
// client's, with the URL as declared where its variables were filled.
function pointServers(pt: any):
  { url: string, template?: string, variables?: Record<string, string> }[] | undefined {
  const servers = (Array.isArray(pt.sv) ? pt.sv : [])
    .filter((server: any) => 'string' === typeof server?.url && '' !== server.url)
    .map((server: any) => {
      const declared = server.variables ?? {}
      const names = Object.keys(declared).filter((name) => !MODEL_META.includes(name))
      return {
        url: server.url,
        ...('string' === typeof server.template && '' !== server.template ?
          { template: server.template } : {}),
        ...(0 === names.length ? {} :
          { variables: Object.fromEntries(names.map((name) => [name, variableDefault(declared[name])])) }),
      }
    })
  return 0 === servers.length ? undefined : servers
}


// The links to a file that this point's answer hands out (apidef's `bn.link`).
function pointLinks(pt: any): { url: string, [fact: string]: any }[] | undefined {
  const links = (Array.isArray(pt.bn?.link) ? pt.bn.link : [])
    .filter((link: any) => 'string' === typeof link?.url && '' !== link.url)
  return 0 === links.length ? undefined : links
}


// Where a record of an entity may hold a link, whichever operation answers with it.
function linkPaths(ops: any): string[] | undefined {
  const paths = Object.values(ops ?? {}).flatMap((op: any) => op?.points ?? [])
    .flatMap((point: any) => point?.links ?? []).map((link: any) => link.url)
  return 0 === paths.length ? undefined : [...new Set<string>(paths)].sort()
}


// A query argument's style and explode, where not OpenAPI's form and exploded.
function querySerialization(arg: any): { style?: string, explode?: boolean } {
  const style = 'string' === typeof arg.style && '' !== arg.style ? arg.style : 'form'
  return {
    ...('form' === style ? {} : { style }),
    ...('boolean' === typeof arg.explode && arg.explode !== ('form' === style) ? { explode: arg.explode } : {}),
  }
}


// `alias` names the record field an entity keeps its identity in, where that is
// not the parameter's own name, so an entity a list returned can address itself.
function withPointParts(
  op: any, fields: any[] = [], entityName: string = '', ident?: { name: string, field: string },
): any {
  if (null == op) {
    return op
  }
  const alias = null == ident || ident.name === ident.field ? undefined : { [ident.name]: ident.field }

  const out: any = {}
  each(op, (o: any, opname: string) => {
    out[opname] = null == o || null == o.points ? o : {
      ...o,
      points: ownPointFirst(each(o.points).filter((pt: any) => false !== pt?.a),
        entityName, opname).map((pt: any) => {
        if (null == pt) return pt
        const kept = bodyFieldNames(pt, fields)
        const args: any = Object.fromEntries(Object.entries(pt.g || {}).map(([kind, values]) =>
          [kind, each(values as any).filter((arg: any) => false !== arg.a).map((arg: any) => ({
            name: arg.n, orig: arg.or, type: arg.t, kind: arg.k,
            reqd: arg.r && !isCredentialArg(arg), example: arg.ex,
            ...(ROUTED_KINDS.includes(kind) && kept.includes(arg.n) ? { field: true } : {}),
            ...('query' === kind ? querySerialization(arg) : {}),
          }))]))
        const path = pathFields(opname, pt, kept, alias)
        if (0 < path.length) {
          args.path = path
        }
        // Runtime hooks expose descriptive names independently of the model schema.
        return {
          active: pt.a, kind: pt.k, method: pt.m, orig: pt.o,
          segments: pt.s, parts: pointParts(pt), rename: pt.r,
          transform: pt.t, args, select: pointSelect(pt), live: pt.li, credential: pointCredential(pt),
          graphql: pointGraphql(pt),
          body: declaresNoBody(pt) || bodyIfGiven(opname, pt) ? { kind: 'none' } : configBody(pt.rb),
          response: configBody(pt.rs), alias,
          fields: matchBodyFields(opname, pt),
          servers: pointServers(pt),
          links: pointLinks(pt),
        }
      }),
    }
  })

  return out
}


// The options a generated config holds, which every client starts from beneath
// the caller's own.
function configOptions(model: any): any {
  const headers = getModelPath(model, `main.${KIT}.config.headers`, { required: false }) || {}

  const authName = resolveAuthName(model)

  let baseUrl = ''
  try { baseUrl = getModelPath(model, `main.${KIT}.info.servers.0.url`) } catch (_e) { }

  const svars = serverVariables(model)

  const options: any = { base: baseUrl }
  if (0 < svars.length) {
    options.server = { variable: svars.reduce((a: any, v: any) => (a[v.name] = v.dflt, a), {}) }
  }
  // The name only where it is not the default, as every Config literal writes it.
  if (isAuthActive(model)) {
    options.auth = {
      prefix: resolveAuthPrefix(model),
      ...('Authorization' === authName ? {} : { name: authName }),
    }
  }
  options.headers = headers

  return options
}


// A scheme a client that reads no sets can choose: its kind, the record each of
// its slots reads, the credentials it is refused without, the options that set
// one, and its placement. The primary's prefix and name are the config's own
// options. An exchange kind is the bearer scheme such a client sends.
function configScheme(scheme: any, primary: any): any {
  const legacy = EXCHANGE_KINDS.includes(scheme.kind)
  const out: any = {
    name: scheme.scheme, kind: legacy ? 'bearer' : scheme.kind,
    slot: legacy ? { token: scheme.slot.token } : { ...scheme.slot },
    credential: [...scheme.credential], needs: [...scheme.needs],
  }
  if ('hmac' === scheme.kind) {
    out.hmac = scheme.hmac
  }
  else {
    out.auth = scheme.primary && null != primary ?
      { ...primary, ...('header' === scheme.in ? {} : { in: scheme.in }) } :
      { prefix: scheme.prefix, in: scheme.in, name: scheme.name }
  }
  return out
}


// A set a client can choose, with each of its schemes: its kind, the record
// each slot reads, its placement or signing format, its exchange, and the
// feature it needs where the caller holds no token.
function configSet(set: any, schemes: any[]): any {
  return {
    name: set.name,
    scheme: set.scheme.map((name: string) => {
      const s = schemes.find((each: any) => name === each.scheme)
      return {
        name, kind: s.kind, slot: { ...s.slot },
        ...('hmac' === s.kind ? { hmac: s.hmac } :
          { auth: { prefix: s.prefix, in: s.in, name: s.name } }),
        ...(null == s.exchange ? {} : { exchange: s.exchange }),
        ...('' === kindFeature(s.kind) ? {} : { feature: kindFeature(s.kind) }),
      }
    }),
    option: [...set.option],
    credential: [...set.credential],
  }
}


// The schemes a client that reads no sets chooses among: the primary, and each
// scheme a set holds alone.
function aloneSchemes(schemes: any[], sets: any[]): any[] {
  const alone = new Set(sets.filter((set: any) => 1 === set.scheme.length)
    .map((set: any) => set.scheme[0]))
  return schemes.filter((s: any) => s.primary || alone.has(s.scheme))
}


// The upload in parts that an entity is, which a client drives by these facts alone.
function configSession(entity: any, opts: any): any {
  const session = entitySession(entity, opts)
  return null != session && isParts(session) ? session : undefined
}


function configDefinition(model: any, targetname?: string): { def: any, json: string } {
  const entity = getModelPath(model, `main.${KIT}.entity`)
  const target = null == targetname ? undefined : model.main?.[KIT]?.target?.[targetname]
  const sends = null == target ? {} : linkedSlotOptions(model, target)

  const entityDefs: any = {}
  each(entity, (e: any) => {
    const fields = each(e.fields || {}).filter((f: any) => false !== f.a)
    const op = withPointParts(e.op, each(e.fields || {}), e.name, null == e.id ? undefined :
      { name: e.id.name || 'id', field: entityRecordIdField(e) })
    entityDefs[e.name] = clean({
      fields: fields.map((f: any) => ({
        name: f.n, title: f.h, type: f.t, req: f.r, op: f.op,
        short: f.sh, readOnly: f.ro, writeOnly: f.wo, deprecated: f.de, format: f.fo,
      })),
      id: e.id,
      name: e.name,
      op,
      relations: e.relations,
      links: linkPaths(op),
      session: configSession(e, sends),
    }, true)
  })

  const featureDefs = configFeatures(model, targetname)

  const options = configOptions(model)

  const main: any = { name: model.const.Name }
  if (null != targetname) {
    main.slug = model.name
    main.version = packageVersion(model, targetname)
    main.target = targetname
  }

  const def: any = {
    main,
    feature: featureDefs,
    options,
    entity: entityDefs,
  }

  // A model built by hand for a test carries no facts.
  const kit = model.main?.[KIT]
  if (null != kit?.fact) {
    const servers = fact(kit, 'servers')
    if (0 < servers.length) {
      def.servers = servers.map((s: any) => ({
        name: s.name, url: s.url,
        ...(0 < Object.keys(s.variables).length ? { variables: s.variables } : {}),
        ...('' === s.scheme ? {} : { scheme: s.scheme }),
        ...('' === s.set ? {} : { set: s.set }),
      }))
    }
    const auth = fact(kit, 'auth')
    if (0 < auth.credential.length) {
      def.credential = [...auth.credential]
    }
    if (0 < auth.needs.length) {
      def.needs = [...auth.needs]
    }
    const schemes = fact(kit, 'schemes')
    const sets = fact(kit, 'sets')
    if (!auth.suppressed) {
      def.schemes = (0 < schemes.length ? aloneSchemes(schemes, sets) : [{
        scheme: '', primary: true, kind: auth.kind, slot: auth.slot, in: auth.in,
        credential: auth.credential, needs: auth.needs,
      }]).map((s: any) => configScheme(s, options.auth))
      def.sets = 0 < sets.length ? sets.map((set: any) => configSet(set, schemes)) : [{
        name: '',
        scheme: [{ name: '', kind: auth.kind, slot: { ...auth.slot },
          auth: { prefix: auth.prefix, in: auth.in, name: auth.name } }],
        option: Object.values(auth.slot).filter((id: any) =>
          auth.needs.includes(kit.fact.option?.[id]?.path ?? id)),
        credential: Object.values(auth.slot).filter((id: any) =>
          auth.credential.includes(kit.fact.option?.[id]?.path ?? id)),
      }]
    }
    placedDefaults(model, targetname, options, featureDefs)
  }

  return { def, json: JSON.stringify(def) }
}


// What each feature's config holds: its model's `config`, its transport role,
// and the facts its `spec` names, among its options.
function configFeatures(model: any, targetname?: string): any {
  const feature = targetFeatures(model, targetname)

  const featureDefs: any = {}
  each(feature, (f: any) => {
    const fdef: any = { ...(f.config || {}) }
    if (null != f.transport && '' !== f.transport) {
      fdef.transport = String(f.transport)
    }

    for (const factname of Object.keys(f.spec || {}).sort()) {
      const optkey = f.spec[factname]
      const fact = SPEC_FACTS[factname]?.(model)
      if (null == fact || null == optkey || '' === optkey) {
        continue
      }
      fdef.options = { ...(fdef.options || {}) }
      fdef.options[optkey] = { ...(fdef.options[optkey] || {}), ...fact }
    }

    featureDefs[f.name] = fdef
  })

  return featureDefs
}


// In a target that reads its options through the table, each default sits
// where the project sets its option, and the default of an option the project
// switched off is returned by id, for the table to hold in its place.
function placedDefaults(
  model: any, targetname: string | undefined, options: any, feature: any,
): Map<string, any> {
  const kit = model.main?.[KIT]
  const target = null == targetname ? undefined : kit?.target?.[targetname]
  if (null == target || null == kit?.fact || !providedBy(target).includes('option')) {
    return new Map()
  }
  // Moved in copies: the maps hold the model's own nodes.
  for (const key of Object.keys(options)) {
    options[key] = copyJson(options[key])
  }
  for (const name of Object.keys(feature)) {
    if (null != feature[name]?.options) {
      feature[name] = { ...feature[name], options: copyJson(feature[name].options) }
    }
  }
  return placeDefaults(Object.values(fact(kit, 'option')), options, feature, targetname as string)
}


function copyJson(val: any): any {
  return undefined === val ? val : JSON.parse(JSON.stringify(val))
}


// The defaults a target's config leaves out, by option id.
function configOff(model: any, targetname: string): Map<string, any> {
  return placedDefaults(model, targetname, configOptions(model), configFeatures(model, targetname))
}


// Whether the records move a default the config holds, or switch one off: the
// literal config writes each at its id, so only the data config can hold it.
function configPlaced(model: any, targetname: string): boolean {
  const options = configOptions(model)
  const feature = configFeatures(model, targetname)
  const before = JSON.stringify([options, feature])
  return 0 < placedDefaults(model, targetname, options, feature).size ||
    before !== JSON.stringify([options, feature])
}
