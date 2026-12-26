// Every security shape the generator's tests and apidef's security fixtures
// hold, and the records each scheme reads under them. `credential-ids.json`
// records what 5.1.0 bound for each, so a change that moves an id fails.

import Fs from 'node:fs'
import Path from 'node:path'

import { fact } from '../dist/helpers/facts'

import { API_MODEL, KIT, makeModel } from './generateharness'
import { PAYCONEX_MODEL, PAYCONEX_MODEL_9 } from './hmacvectors'


type Shape = {
  name: string
  // The schemes in apidef's newer form, set on the compiled model.
  info?: { scheme: any, requirement: any }
  // Model source, unified with the fixture.
  extra?: string
  features?: string[]
}

type Bound = {
  schemes: Record<string, { kind: string, slot: Record<string, string> }>
  auth: { kind: string, slot: Record<string, string> }
  records: Record<string, string>
}


const API_AUTH = API_MODEL.replace('auth: false', 'auth: true')

const read = (file: string) =>
  JSON.parse(Fs.readFileSync(Path.join(__dirname, '..', 'test', file), 'utf8'))

const secured = (security: string) => `main: kit: info: security: ${security}\n`

const MTLS = { type: 'mutualTLS', in: 'header', name: 'Authorization', prefix: '' }

const GENERATOR: Shape[] = [
  { name: 'option: an apikey scheme', extra: secured(
    "{ scheme: 'key', type: 'apiKey', in: 'header', name: 'X-Key' }") },
  { name: 'option: a bearer scheme', extra: secured(
    "{ scheme: 'bearer', type: 'http', in: 'header', name: 'Authorization', prefix: 'Bearer' }") },
  { name: 'option: a basic scheme', extra: secured(
    "{ scheme: 'basic', type: 'http', in: 'header', name: 'Authorization', prefix: 'Basic' }") },
  { name: 'option: two schemes of one kind', extra: secured(
    "{ scheme: 'ClientId', type: 'apiKey', in: 'header', name: 'X-Client-Id', alternatives: " +
    "[[{ scheme: 'Client-Token', type: 'apiKey', in: 'header', name: 'X-Client-Token' }]] }") },
  { name: 'option: a derived name another option holds', extra: secured(
    "{ scheme: 'base', type: 'apiKey', in: 'header', name: 'X-A', alternatives: " +
    "[[{ scheme: 'other', type: 'apiKey', in: 'query', name: 'k' }]] }") },
  { name: 'option: configured bearer', extra: "main: kit: config: auth: { active: true, prefix: 'Bearer' }\n" },
  { name: 'option: configured key', extra:
    "main: kit: config: auth: { active: true, prefix: 'Bearer', name: 'X-Api-Key' }\n" },
  { name: 'option: configured basic', extra:
    "main: kit: config: auth: { active: true, prefix: 'Basic', basic: true }\n" },
  { name: 'option: PayConex bound', features: ['test', 'log', 'hmac'], extra: PAYCONEX_MODEL +
    "main: kit: config: auth: bind: basicAuth: { user: 'key.id', pass: 'key.secret' }\n" },
  { name: 'hmacvectors: PayConex at apidef 8', features: ['test', 'log', 'hmac'], extra: PAYCONEX_MODEL },
  { name: 'hmacvectors: PayConex at apidef 9', features: ['test', 'log', 'hmac'], extra: PAYCONEX_MODEL_9 },
  { name: 'construction: each scheme alone', extra: `
main: kit: info: scheme: {
  basicAuth: { type: 'http', http: 'basic', in: 'header', name: 'Authorization', prefix: 'Basic' }
  keyA: { type: 'apiKey', in: 'header', name: 'X-Key-A' }
  keyB: { type: 'apiKey', in: 'header', name: 'X-Key-B' }
  keyQ: { type: 'apiKey', in: 'query', name: 'key' }
}
main: kit: info: requirement: [ [ 'basicAuth' ], [ 'keyA' ], [ 'keyB' ], [ 'keyQ' ] ]
` },
  { name: 'option: a mutual TLS scheme, then a key', info: {
    scheme: { mtls: MTLS, key: { type: 'apiKey', in: 'header', name: 'X-Key' } },
    requirement: [['mtls'], ['key']] } },
  { name: 'option: a key, then a mutual TLS scheme', info: {
    scheme: { mtls: MTLS, key: { type: 'apiKey', in: 'header', name: 'X-Key' } },
    requirement: [['key'], ['mtls']] } },
  { name: 'option: a mutual TLS primary at apidef 8', extra: secured(
    "{ scheme: 'mtls', type: 'mutualTLS', in: 'header', name: 'Authorization', prefix: '', alternatives: " +
    "[[{ scheme: 'key', type: 'apiKey', in: 'header', name: 'X-Key' }]] }") },
  { name: 'option: an HTTP digest scheme, then a key', info: {
    scheme: {
      digest: { type: 'http', http: 'digest', in: 'header', name: 'Authorization', prefix: 'Bearer' },
      key: { type: 'apiKey', in: 'header', name: 'X-Key' },
    },
    requirement: [['digest'], ['key']] } },
  { name: 'option: a scheme whose name holds +, then a key', info: {
    scheme: { 'a+b': { type: 'apiKey', in: 'header', name: 'X-AB' },
      key: { type: 'apiKey', in: 'header', name: 'X-Key' } },
    requirement: [['a+b'], ['key']] } },
  { name: 'option: a primary whose name holds + at apidef 8', extra: secured(
    "{ scheme: 'a+b', type: 'http', in: 'header', name: 'Authorization', prefix: 'Bearer' }") },
  { name: 'construction: a signing scheme', features: ['test', 'log', 'hmac'], extra: `
main: kit: info: scheme: hmac: {
  type: 'hmac'
  hmac: {
    header: 'authorization'
    value: 'Hmac id="{id}", signature="{signature}"'
    sign: '{method} {path}'
    digest: 'sha256', key: 'utf8', output: 'hex'
  }
}
main: kit: info: requirement: [ [ 'hmac' ] ]
` },
]


function credentialShapes(): Shape[] {
  const apidef = read('credential-shapes.json').shapes.map((s: any) => ({
    name: 'apidef ' + s.name, info: { scheme: s.scheme, requirement: s.requirement },
  }))
  const pairs = read('security-pairs.json').pairs.map((p: any) => ({
    name: 'security-pairs: ' + p.name,
    info: { scheme: p.v9.scheme ?? null, requirement: p.v9.requirement ?? null },
  }))
  return [...GENERATOR, ...apidef, ...pairs]
}


function shapeModel(shape: Shape): any {
  const info = shape.info
  return makeModel(['ts'], undefined, shape.extra ?? '', shape.features, 'target', API_AUTH,
    null == info ? undefined : (model: any) => {
      const at = model.main[KIT].info
      delete at.security
      if (null != info.scheme) {
        at.scheme = JSON.parse(JSON.stringify(info.scheme))
        at.requirement = JSON.parse(JSON.stringify(info.requirement))
      }
    })
}


function boundIds(model: any): Bound {
  const kit = model.main[KIT]
  const auth = fact(kit, 'auth')
  return {
    schemes: Object.fromEntries(fact(kit, 'schemes').map((s: any) =>
      [s.scheme, { kind: s.kind, slot: s.slot }])),
    auth: { kind: auth.kind, slot: auth.slot },
    records: Object.fromEntries(Object.values(fact(kit, 'option'))
      .filter((rec: any) => 'credential' === rec.group && true === rec.active)
      .map((rec: any) => [rec.name, rec.path])),
  }
}


export type {
  Bound,
  Shape,
}

export {
  boundIds,
  credentialShapes,
  shapeModel,
}
