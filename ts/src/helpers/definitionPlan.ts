/* Copyright (c) 2026 Voxgig Ltd, MIT License */

import { KIT, nom } from '@voxgig/apidef'
import { each } from 'jostraca'

import { declaresNoBody } from './media'
import { CANON_OP_ORDER, answersBytes, bodyFieldNames, entityCollection, entitySlots } from './opShape'
import type { BinarySlot } from './opShape'
import { pointSegments } from './pointPath'
import { pointSelect } from './sentArg'
import { pointFacts } from './resolved'
import { isAuthSuppressed, resolveAuthIn, resolveAuthName, resolveAuthScheme } from '../utility'


// What a generated definition test checks an operation against: the API
// definition's own facts, never the model inferred from it. A test generated
// from the model agrees with the model, so it cannot see a wrong unwrap, a
// dropped credential or a path parameter echoed into the query.

type Credential = { in: string, name: string, scheme?: string }

type DefinitionPoint = {
  entity: string
  accessor: string
  op: string
  method: string
  path: string
  action?: string
  args: { name: string, wire: string, value: any }[]
  select: Record<string, any>
  headers: { name: string, wire: string, value: any }[]
  cookies: { name: string, wire: string, value: any }[]
  query: string[]
  queryArgs: { name: string, wire: string }[]
  bodyArgs?: string[]
  auth: Credential[][] | null
  status: number
  sample: any
  idField: string
  ownQuery?: string
  responseMedia?: string[]
  rawBody?: { media: string[], text: boolean }
  noBody?: true
  slot?: string
  reads?: true
  body?: BodyValue[]
}

// A value of a request body, or a file in one of its fields, which the runner supplies.
type BodyValue = { name: string, value?: any, file?: 'one' | 'list' }


// The operations every target generates a method for. The model may hold
// others, which no SDK can be called with.
const GENERATED_OPS = CANON_OP_ORDER

const BODY_OPS = ['create', 'update', 'patch']

const MAX_ITEMS = 3
const MAX_DEPTH = 8
const MAX_SAMPLE = 32 * 1024


function definitionPlan(ctx$: any): DefinitionPoint[] {
  const model = ctx$?.model
  const plan: DefinitionPoint[] = []
  const unchecked = false === model?.main?.[KIT]?.config?.auth?.active ||
    false === model?.main?.[KIT]?.info?.auth
  // A generated SDK sends one credential, under the scheme its placement meets.
  const own = resolveAuthScheme(model)
  // Where prepareAuth puts any key, though LearnWorlds declares no scheme (and
  // its header as a parameter) and open-meteo applies its query key nowhere.
  const ownHeader = !isAuthSuppressed(model) && 'header' === resolveAuthIn(model) ?
    resolveAuthName(model).toLowerCase() : null
  const ownQuery = !isAuthSuppressed(model) && 'query' === resolveAuthIn(model) ?
    resolveAuthName(model) : null
  const ownCookie = !isAuthSuppressed(model) && 'cookie' === resolveAuthIn(model) ?
    resolveAuthName(model) : null

  const credentialArgs = (g: any): string[] => [
    ...(g?.header || []).filter((arg: any) => ownHeader === String(arg.or || arg.n).toLowerCase()),
    ...(g?.cookie || []).filter((arg: any) => ownCookie === String(arg.or || arg.n)),
    ...(g?.query || []).filter((arg: any) => ownQuery === String(arg.or || arg.n)),
  ].map((arg: any) => arg.n)

  const schemes = describedSchemes(model)

  // A model from before apidef recorded media types sends neither header.
  const recorded = recordsMedia(model)

  for (const entity of Object.values(entityCollection(model)) as any[]) {
    if (false === entity.active) continue

    const slots = entitySlots(entity)

    for (const [op, operation] of Object.entries(entity.op || {}) as any[]) {
      if (false === operation?.active || !GENERATED_OPS.includes(op)) continue

      const points = (operation?.points || []).filter((p: any) => false !== p.a)

      for (const point of points) {
        if ('graphql' === point.k) continue

        const facts = pointFacts(ctx$, point)
        if ('http' !== facts?.protocol) continue

        // Points the SDK cannot tell apart are selected by order, not input.
        const select = pointSelect(point) || {}
        const same = points.filter((p: any) =>
          JSON.stringify(pointSelect(p) || {}) === JSON.stringify(select))
        if (1 !== same.length) continue

        const params: any[] = Array.isArray(facts.parameters) ? facts.parameters : []
        const placed = pathPlaceholders(point)
        const args = (point.g?.params || []).map((arg: any, i: number) => {
          const wire = placed[arg.n] ?? (arg.or || arg.n)
          const def = params.find((p: any) => 'path' === p?.in && wire === p?.name)
          return { name: arg.n, wire, value: scalar(def?.example ?? def?.schema?.example) ?? 'p' + (i + 1) }
        })

        // A call's own value can go out in the credential's place, so an argument
        // under its name is passed only where the call needs it to reach the route.
        const needs = [...args.map((a: any) => a.name),
          ...(1 < points.length ? select.exist || [] : [])]
        const ownNames = credentialArgs(point.g)
        const given = ownNames.some((name) => needs.includes(name))
        const left = given ? [] : ownNames

        // A header argument is sent too, and must arrive as a header under
        // the definition's name, never in the query.
        const headers = (point.g?.header || [])
          .filter((arg: any) => false !== arg.a && !left.includes(arg.n) &&
            'content-type' !== String(arg.or || arg.n).toLowerCase())
          .map((arg: any, i: number) => {
            const wire = String(arg.or || arg.n)
            const def = params.find((p: any) => 'header' === p?.in &&
              wire.toLowerCase() === String(p?.name).toLowerCase())
            const shared = args.find((a: any) => a.name === arg.n)
            return { name: arg.n, wire, value: shared?.value ?? scalar(arg.ex ?? def?.example ?? def?.schema?.example) ?? 'h' + (i + 1) }
          })

        // A cookie argument is sent too, in the cookie header, never in the query.
        const cookies = (point.g?.cookie || [])
          .filter((arg: any) => false !== arg.a && !left.includes(arg.n))
          .map((arg: any, i: number) => {
            const wire = String(arg.or || arg.n)
            const def = params.find((p: any) => 'cookie' === p?.in && wire === p?.name)
            const shared = args.find((a: any) => a.name === arg.n) ?? headers.find((h: any) => h.name === arg.n)
            return { name: arg.n, wire, value: shared?.value ?? scalar(arg.ex ?? def?.example ?? def?.schema?.example) ?? 'c' + (i + 1) }
          })

        const selected: Record<string, any> = {}
        for (const key of select.exist || []) {
          if (left.includes(key) || args.some((a: any) => a.name === key) ||
            headers.some((h: any) => h.name === key) || cookies.some((c: any) => c.name === key)) continue
          const def = params.find((p: any) => key === p?.name)
          selected[key] = scalar(def?.example ?? def?.schema?.example) ?? 'v1'
        }

        // Every query argument is sent too, so a name that goes out in the
        // model's spelling fails even where no point selects on it. One that
        // another point selects on would move the SDK to that point.
        const elsewhere = new Set(points.filter((p: any) => p !== point)
          .flatMap((p: any) => pointSelect(p)?.exist || []))
        for (const arg of point.g?.query || []) {
          if (false === arg.a || left.includes(arg.n) || undefined !== selected[arg.n] ||
            elsewhere.has(arg.n)) continue
          const shared = cookies.find((c: any) => c.name === arg.n) ?? headers.find((h: any) => h.name === arg.n)
          const def = params.find((p: any) => 'query' === p?.in && (arg.or || arg.n) === p?.name)
          selected[arg.n] = shared?.value ?? scalar(arg.ex ?? def?.example ?? def?.schema?.example) ?? 'v1'
        }

        const success = successResponse(facts.responses)
        const media = null == success ? undefined : jsonMedia(success.response)
        const responseMedia = recorded ? successMedia(facts) : []
        const rawBody = recorded && BODY_OPS.includes(op) ?
          rawRequestBody(facts) : undefined
        const slot = byteSlot(op, point, slots, rawBody)
        const reads = 'load' !== op && slots.some((s) => slot === s.action && op === s.read)

        // Refused by its operation, and no slot's handle runs it.
        if (null == slot && answersBytes(point)) continue

        // Only a match has a query: a create, update or patch has one through a slot's handle alone.
        const queryArgs = BODY_OPS.includes(op) && null == slot ? [] :
          (point.g?.query || [])
            .filter((arg: any) => undefined !== selected[arg.n] &&
              !args.some((a: any) => a.name === arg.n))
            .map((arg: any) => ({ name: arg.n, wire: String(arg.or || arg.n) }))
            .filter((q: any) => params.some((p: any) => 'query' === p?.in && q.wire === p?.name))

        // An argument the request body declares writable goes out in both, from one value.
        const declared = ('create' === op || 'update' === op) && null == rawBody ?
          bodyProperties(facts) : []
        const bodyArgs = [...new Set([...headers, ...cookies].map((a: any) => a.name)
          .concat((point.g?.query || []).map((a: any) => a.n)
            .filter((name: string) => undefined !== selected[name])))]
          .filter((name) => declared.includes(name))
        const taken = [...Object.keys(selected), ...elsewhere,
          ...Object.values(point.g || {}).flat().map((arg: any) => arg?.n)]
        const body = !reads || null != rawBody ? [] :
          bodyValues(facts, point, each(entity.fields || []), taken)

        plan.push({
          entity: entity.name,
          accessor: nom(entity, 'Name'),
          op,
          method: String(point.m).toUpperCase(),
          path: point.o,
          ...(null == select.$action ? {} : { action: select.$action }),
          args,
          select: selected,
          headers,
          cookies,
          ...(0 === responseMedia.length ? {} : { responseMedia }),
          ...(null == rawBody ? {} : { rawBody }),
          ...(declaresNoBody(point) && !declaresBody(facts) ? { noBody: true as const } : {}),
          ...(null == slot ? {} : { slot }),
          ...(reads ? { reads: true as const } : {}),
          ...(0 === body.length ? {} : { body }),
          query: params.filter((p: any) => 'query' === p?.in).map((p: any) => p.name).concat(pathQueryNames(point.o)),
          queryArgs,
          ...(0 === bodyArgs.length ? {} : { bodyArgs }),
          auth: unchecked || given ? null : credentialSets(facts, schemes, own),
          status: success?.status ?? 200,
          sample: null != slot || null == media ? null :
            boundedSample(fitting(sampleOf(media), media.schema)),
          idField: entity.id?.field || 'id',
          ...(null == ownQuery ? {} : { ownQuery }),
        })
      }
    }
  }

  return plan
}


// A point that answers bytes is refused by its operation; its slot's handle
// moves them instead: a read for the slot's reader, a write for its writer.
function byteSlot(op: string, point: any, slots: BinarySlot[], rawBody?: any): string | undefined {
  if (!answersBytes(point)) return undefined
  const action = String(point.q?.$action ?? '')
  const slot = slots.find((s) => action === s.action)
  const moves = op === slot?.read || (op === slot?.write && null != rawBody)
  return moves ? action : undefined
}


// What a slot's read sends as its body: each value the definition requires, else the first it
// names. A name the point takes elsewhere is left out, and so is one that chooses another point.
function bodyValues(facts: any, point: any, fields: any[], taken: string[]): BodyValue[] {
  const schemas = bodySchemas(facts)
  const props = new Map<string, any>(schemas.flatMap((schema) => Object.entries(schema.properties || {})))
  const files = new Map<string, any>((point.rb?.fields || [])
    .filter((f: any) => true === f.binary).map((f: any) => [f.name, f]))
  const names = bodyFieldNames(point, fields).filter((name) => !taken.includes(name) &&
    (files.has(name) || (props.has(name) && true !== props.get(name)?.readOnly)))
  const required = names.filter((name) => true === files.get(name)?.required ||
    schemas.some((schema) => (schema.required || []).includes?.(name)))
  return (0 < required.length ? required : names.slice(0, 1)).map((name) => files.has(name) ?
    { name, file: true === files.get(name).list ? 'list' as const : 'one' as const } :
    { name, value: boundedSample(synthesize(props.get(name), 0)) ?? 'x' })
}


// The definition's name for each path parameter, keyed by the model's. The
// model may rename a placeholder, but it keeps the placeholder's place in the
// path, so position pairs each with its model name whatever `or` holds.
function pathPlaceholders(point: any): Record<string, string> {
  const orig = String(point.o || '').split('/').filter((part) => '' !== part)
  const segments = pointSegments(point)
  const out: Record<string, string> = {}
  if (orig.length !== segments.length) return out
  segments.forEach((seg: any, i: number) => {
    const m = /^\{([^}]+)\}$/.exec(orig[i])
    if (null != seg.var && null != m) out[seg.var] = m[1]
  })
  return out
}


// An argument's example, on one line, since no header holds a break.
function scalar(value: any): any {
  return 'string' === typeof value ? value.trim().replace(/\s*[\r\n]\s*/g, ' ') :
    'number' === typeof value ? value : undefined
}


function pathQueryNames(path: any): string[] {
  const [, own] = String(path).split('?')
  return [...new URLSearchParams(own ?? '').keys()]
}


function successResponse(responses: any): { status: number, response: any } | undefined {
  if (null == responses || 'object' !== typeof responses) return undefined
  const code = Object.keys(responses).filter((c) => /^2\d\d$/.test(c)).sort()[0] ??
    (null != responses['2XX'] ? '2XX' : undefined)
  return null == code ? undefined :
    { status: '2XX' === code ? 200 : Number(code), response: responses[code] }
}


function jsonMedia(response: any): any {
  const content = response?.content
  if (null != content && 'object' === typeof content) {
    const type = Object.keys(content).find((t) => /json/i.test(t) || '*/*' === t)
    return null == type ? undefined : content[type]
  }
  // Swagger puts the schema and examples on the response itself.
  if (null != response?.schema || null != response?.examples) {
    return { schema: response.schema, example: response.examples?.['application/json'] }
  }
  return undefined
}


function recordsMedia(model: any): boolean {
  return Object.values(entityCollection(model)).some((entity: any) =>
    Object.values(entity?.op || {}).some((operation: any) =>
      (operation?.points || []).some((p: any) => null != p.rs || null != p.rb)))
}


// Every type a success response declares: OpenAPI 3 content, or Swagger's
// `produces` (else JSON) for a response with a schema.
function successMedia(facts: any): string[] {
  const out: string[] = []
  const add = (types: string[]) => types.forEach((t) => out.includes(t) || out.push(t))
  for (const [code, res] of Object.entries(facts.responses || {}) as [string, any][]) {
    if (!/^2(\d\d|XX)$/i.test(code)) continue
    if (null != res?.content && 'object' === typeof res.content) {
      add(Object.keys(res.content))
    }
    else if (null != res?.schema) {
      add(Array.isArray(facts.produces) && 0 < facts.produces.length ?
        facts.produces : ['application/json'])
    }
  }
  return out
}


function declaresBody(facts: any): boolean {
  return null != facts.requestBody ||
    (facts.parameters || []).some((p: any) => ['body', 'formData'].includes(p?.in))
}


// A request body declared in concrete raw types alone, which no SDK may
// encode: no JSON, form, multipart or range.
function rawRequestBody(facts: any): { media: string[], text: boolean } | undefined {
  const content = facts.requestBody?.content
  const types: string[] = null != content && 'object' === typeof content ? Object.keys(content) :
    (facts.parameters || []).some((p: any) => 'body' === p?.in) && Array.isArray(facts.consumes) ?
      facts.consumes : []
  const raw = (t: string) => !/json|^application\/x-www-form-urlencoded|^multipart\/|\*/i
    .test(t.split(';')[0].trim())
  if (0 === types.length || !types.every(raw)) return undefined
  return {
    media: types,
    text: types.every((t) => /^text\/|^application\/xml|\+xml/i.test(t.split(';')[0].trim())),
  }
}


// The schemas that declare a request body's fields, an allOf's parts among them: of its JSON,
// else, where `encoded` asks for it, of its form or multipart, which Swagger writes as parameters.
function bodySchemas(facts: any, encoded = true): any[] {
  const content = facts.requestBody?.content
  const types = null != content && 'object' === typeof content ? Object.keys(content) : []
  const type = types.find((t) => /json/i.test(t)) ??
    (encoded ? types.find((t) => /form/i.test(t)) : undefined)
  const params = facts.parameters || []
  const form = params.filter((p: any) => 'formData' === p?.in)
  const schema = 0 < types.length ? content[type ?? '']?.schema :
    params.find((p: any) => 'body' === p?.in)?.schema ?? (!encoded || 0 === form.length ? undefined : {
      properties: Object.fromEntries(form.map((p: any) => [p.name, p])),
      required: form.filter((p: any) => true === p.required).map((p: any) => p.name),
    })
  return [schema, ...(Array.isArray(schema?.allOf) ? schema.allOf : [])]
    .filter((part: any) => null != part && 'object' === typeof part)
}


// The top-level properties a JSON request body declares, less any that a declaration marks read-only.
function bodyProperties(facts: any): string[] {
  const props = bodySchemas(facts, false).flatMap((part: any) => Object.entries(part.properties || {}))
  const readOnly = new Set(props.filter(([, prop]: [string, any]) => true === prop?.readOnly)
    .map(([name]) => name))
  return props.map(([name]) => name).filter((name) => !readOnly.has(name))
}


function sampleOf(media: any): any {
  if (undefined !== media.example) return media.example
  const named = Object.values(media.examples || {}).find((e: any) => undefined !== e?.value) as any
  if (null != named) return named.value
  if (undefined !== media.schema?.example) return media.schema.example
  return synthesize(media.schema, 0)
}


// An example whose top level contradicts its own schema proves nothing, such
// as GitHub's page of deployment rule apps written as a list of its halves.
function fitting(sample: any, schema: any): any {
  const type = Array.isArray(schema?.type) ?
    schema.type.find((t: string) => 'null' !== t) : schema?.type
  const object = 'object' === type || (null == type && null != schema?.properties)
  const array = 'array' === type || (null == type && null != schema?.items)
  if (object && (Array.isArray(sample) || null == sample || 'object' !== typeof sample)) {
    return undefined
  }
  return array && !Array.isArray(sample) ? undefined : sample
}


// Schema-shaped data where the definition gives no example: every property, one item
// per array, a union's first branch, an allOf's objects merged, else a value its parts give.
function synthesize(schema: any, depth: number): any {
  if (null == schema || 'object' !== typeof schema || depth > 6) return undefined
  if (undefined !== schema.example) return schema.example
  if (Array.isArray(schema.enum) && 0 < schema.enum.length) return schema.enum[0]

  if (Array.isArray(schema.allOf)) {
    const values = schema.allOf.map((s: any) => synthesize(s, depth + 1))
    const parts = values.filter((v: any) => null != v && 'object' === typeof v && !Array.isArray(v))
    if (0 < parts.length) return Object.assign({}, ...parts)
    const declared = declaredValue(schema.allOf)
    return undefined !== declared ? declared : values.find((v: any) => undefined !== v)
  }

  const union = schema.oneOf ?? schema.anyOf
  if (Array.isArray(union) && 0 < union.length) return synthesize(union[0], depth + 1)

  const type = Array.isArray(schema.type) ?
    schema.type.find((t: string) => 'null' !== t) : schema.type

  if ('array' === type || null != schema.items) {
    const item = synthesize(schema.items, depth + 1)
    return undefined === item ? [] : [item]
  }
  if ('object' === type || null != schema.properties) {
    const out: any = {}
    for (const [key, prop] of Object.entries(schema.properties || {})) {
      const value = synthesize(prop, depth + 1)
      if (undefined !== value) out[key] = value
    }
    return out
  }
  if ('integer' === type || 'number' === type) return 1
  if ('boolean' === type) return true
  if ('string' === type) {
    return 'date-time' === schema.format ? '2026-01-01T00:00:00Z' :
      'date' === schema.format ? '2026-01-01' : 'x'
  }
  return undefined
}


// Whichever part declares it: an example, then an enum's first value, then a default.
function declaredValue(parts: any[]): any {
  const schemas = parts.filter((part: any) => null != part && 'object' === typeof part)
  const shown = schemas.find((part: any) => undefined !== part.example ||
    (Array.isArray(part.examples) && 0 < part.examples.length))
  if (null != shown) return undefined !== shown.example ? shown.example : shown.examples[0]
  const listed = schemas.find((part: any) => Array.isArray(part.enum) && 0 < part.enum.length)
  if (null != listed) return listed.enum[0]
  return schemas.find((part: any) => undefined !== part.default)?.default
}


function boundedSample(sample: any): any {
  const bound = (node: any, depth: number): any => {
    if (null == node || 'object' !== typeof node) return node
    if (depth > MAX_DEPTH) return null
    if (Array.isArray(node)) return node.slice(0, MAX_ITEMS).map((v) => bound(v, depth + 1))
    return Object.fromEntries(Object.entries(node).map(([k, v]) => [k, bound(v, depth + 1)]))
  }
  const out = bound(sample, 0)
  return undefined === out || MAX_SAMPLE < JSON.stringify(out).length ? null : out
}


// Alternatives of credentials, every one of a set needed together. Empty is a
// public operation; null is one whose schemes no SDK option can express. Only
// those the SDK's one scheme meets count, so Petstore's OAuth pets are null.
function credentialSets(facts: any, described: Record<string, any>, own?: string): Credential[][] | null {
  const security = facts.security
  if (!Array.isArray(security) || 0 === security.length) return []
  if (security.some((req: any) => null == req || 0 === Object.keys(req).length)) return []

  const reqs = 'string' === typeof own && '' !== own ?
    security.filter((req: any) => Object.keys(req).every((name) => name === own)) : security
  const schemes = { ...described, ...facts.securitySchemes }
  const sets: Credential[][] = []
  for (const req of reqs) {
    const set = Object.keys(req).map((name) => credentialOf(schemes[name]))
    if (set.every((c) => null != c)) sets.push(set as Credential[])
  }
  return 0 === sets.length ? null : sets
}


// Where a call of the point may carry the client's credential: the sets its own
// security names, and the place the client puts its key in whatever that says.
function pointCredentials(ctx$: any, point: any): Credential[][] {
  const model = ctx$?.model
  const sets = credentialSets(
    pointFacts(ctx$, point) ?? {}, describedSchemes(model), resolveAuthScheme(model)) ?? []
  return [...sets, [{ in: resolveAuthIn(model), name: resolveAuthName(model) }]]
}


// A scheme only the guide declares is in the model, not the definition.
function describedSchemes(model: any): Record<string, any> {
  const security = model?.main?.[KIT]?.info?.security
  const alternatives = Array.isArray(security?.alternatives) ? security.alternatives.flat() : []
  return Object.fromEntries([...alternatives, security]
    .filter((scheme: any) => 'string' === typeof scheme?.scheme)
    .map((scheme: any) => [scheme.scheme, { ...scheme, scheme: scheme.prefix }]))
}


function credentialOf(scheme: any): Credential | undefined {
  const type = String(scheme?.type || '').toLowerCase()
  const http = String(scheme?.scheme || '').toLowerCase()

  if (('http' === type && 'basic' === http) || 'basic' === type) {
    return { in: 'header', name: 'authorization', scheme: 'basic' }
  }
  if (('http' === type && 'bearer' === http) || 'oauth2' === type || 'openidconnect' === type) {
    return { in: 'header', name: 'authorization', scheme: 'bearer' }
  }
  if ('apikey' === type && 'string' === typeof scheme.name &&
    ['header', 'query', 'cookie'].includes(scheme.in)) {
    return { in: scheme.in, name: 'header' === scheme.in ? scheme.name.toLowerCase() : scheme.name }
  }
  return undefined
}


export type {
  Credential,
  DefinitionPoint,
}

export {
  definitionPlan,
  pointCredentials,
}
