/* Copyright (c) 2026 Voxgig Ltd, MIT License */

import { each } from 'jostraca'


const RAW_BODY = '$body'


// A point's `rb` and `rs` reach the generated config as `body` and `response`, less the
// flag of a field the body requires, which only the documents and the types read.
function configBody(body: any): any {
  const less = (one: any) => !Array.isArray(one?.fields) ? one :
    { ...one, fields: one.fields.map(({ required: _required, ...field }: any) => field) }
  return !Array.isArray(body?.alternatives) ? less(body) :
    { ...less(body), alternatives: body.alternatives.map(less) }
}


// The definition declares no request body for the point (`nb`). An absent `nb` says nothing.
function declaresNoBody(pt: any): boolean {
  return true === pt?.nb && 'graphql' !== pt.k
}


// A definition that names no field of a JSON body leaves the names to the caller.
function openBody(pt: any): boolean {
  return false === pt?.bf && 'graphql' !== pt.k
}


function activePoints(op: any): any[] {
  const points: any[] = op?.points ? each(op.points) : []
  return points.filter((pt: any) => false !== pt?.a)
}


// The bodies an operation's active points declare that are not JSON.
function opBodies(op: any): any[] {
  return activePoints(op)
    .map((pt: any) => pt?.rb)
    .filter((rb: any) => null != rb && 'json' !== rb.kind)
}


// A raw body first: it is the one that needs the caller's `$body`.
function opRequestBody(op: any): any {
  const bodies = opBodies(op)
  return bodies.find((rb: any) => 'raw' === rb.kind) || bodies[0]
}


function opRawBody(op: any): any {
  const rb = opRequestBody(op)
  return 'raw' === rb?.kind ? rb : undefined
}


// What a call without an action reaches. An action is documented by itself.
function plainPoints(op: any): any[] {
  const points = activePoints(op)
  const plain = points.filter((pt: any) => null == pt?.q?.['$action'])
  return 0 < plain.length ? plain : points
}


// How a note on a body begins: with the action, and with the endpoints it holds for if not for each.
function noteCalls(points: any[], rb: any, action: string, all: string, some: string): string {
  const same = (other: any) => rb.kind === other?.kind && rb.media === other?.media
  const routes = points.filter((pt: any) => same(pt.rb)).map((pt: any) => pt.o)
    .filter((route: any) => 'string' === typeof route)
  const to = 0 === routes.length || points.every((pt: any) => same(pt.rb)) ? '' :
    ' to ' + routes.map((route: string) => '`' + route + '`').join(' or ')
  const of = '' === action ? '' : ' of `' + action + '`'
  return '' === of + to ? all : 'A call' + of + to + ' ' + some
}


function codeList(types: string[]): string {
  return types.map((t) => '`' + t + '`').join(', ')
}


function noneDeclared(op: any): boolean {
  const points = activePoints(op)
  return 0 < points.length && points.every(declaresNoBody)
}


// The comment that ends an update's example, `open` before it: none where the
// definition declares no body to put a field in.
function fieldsComment(op: any, opname: string, open: string, close = ''): string {
  return noneDeclared(op) ? '' :
    open + ('patch' === opname ? 'Only the fields to change' : 'Fields to update') + close + '\n'
}


// The reference note for no body, or one that is not JSON. `values` names what
// the target accepts as `$body`, `once` the stream among them, `binary: false` a
// target without bytes, `tier` its codec tier, `source` how a caller builds a
// file part, and `feature: false` an SDK generated without the binary feature.
function bodyNote(entop: any, target: {
  values: string, once?: string, binary?: boolean, tier?: string, source?: string,
  feature?: boolean
}, action = ''): string {
  const op = { points: '' === action ? plainPoints(entop) :
    activePoints(entop).filter((pt: any) => action === pt?.q?.['$action']) }
  if (noneDeclared(op)) {
    return '' !== action ? '' :
      'Declares no request body: a call sends one, as JSON, only for a name that is none of ' +
      'the operation\'s arguments.\n\n'
  }
  if ('' === action && 0 < op.points.length && op.points.every(openBody)) {
    return 'Declares a request body without naming its fields: a call may give any name, and ' +
      'each that is none of the operation\'s arguments goes out in the body, as JSON.\n\n'
  }

  const rb = opRequestBody(op)
  if (null == rb || 'string' !== typeof rb.media) {
    return ''
  }

  const encodes = ENCODING_TIERS.includes(String(target.tier))
  const sends = noteCalls(op.points, rb, action, 'Sends', 'sends')
  const takes = noteCalls(op.points, rb, action, 'Declares', 'takes')

  if ('raw' !== rb.kind) {
    if (!encodes) {
      return takes + ' a `' + rb.media + '` body, which this SDK does not encode yet: ' +
        'it sends the data as JSON.\n\n'
    }
    return encodedNote(rb, target, sends)
  }

  if (true === rb.binary && false === target.binary) {
    return takes + ' a binary `' + rb.media + '` body, which this SDK cannot send yet.\n\n'
  }

  const others = (Array.isArray(rb.alternatives) ? rb.alternatives : [])
    .map((alt: any) => alt?.media).filter((m: any) => 'string' === typeof m)
  const encoded = encodes ? [] : opBodies(op).filter((b: any) => 'raw' !== b.kind)
    .map((b: any) => b.media).filter((m: any) => 'string' === typeof m)

  const streams = true !== rb.binary || false === target.feature ? '' :
    STREAMING_TIERS.includes(String(target.tier)) ?
    ' With the `binary` feature, a stream or a file source is sent as it is read, at ' +
    'constant memory.' : ' This SDK sends it from memory: it does not stream a body yet.'

  return sends + ' its body unencoded, as `' + rb.media + '`: pass it as `' + RAW_BODY +
    '`, ' + target.values + '.' +
    (null == target.once ? '' : ' ' + target.once.charAt(0).toUpperCase() + target.once.slice(1) +
      ' is read in full before the request is sent, so that a retry sends the same bytes.') +
    (0 < others.length ? ' The operation also accepts ' + codeList(others) +
      ': a `content-type` header option that is not JSON replaces the declared one.' : '') +
    (0 < encoded.length ? ' Its other endpoints declare ' + codeList(encoded) +
      ' bodies, which this SDK sends as JSON.' : '') +
    streams + '\n\n'
}


const ENCODING_TIERS = ['encoded', 'streamed', 'resumable']

const STREAMING_TIERS = ['streamed', 'resumable']


function encodedNote(rb: any, target: { source?: string }, sends: string): string {
  const fields: any[] = Array.isArray(rb.fields) ? rb.fields : []
  const files = fields.filter((f: any) => true === f?.binary).map((f: any) => String(f.name))
  const how = 'form' === rb.kind ? 'form-encoded' : 'as multipart parts'
  return sends + ' its data ' + how + ', as `' + rb.media + '`.' +
    (0 < files.length ? ' ' + (1 === files.length ? 'The field ' : 'The fields ') +
      codeList(files) + ' ' + (1 === files.length ? 'carries' : 'carry') +
      ' a file: pass ' + (target.source ?? 'a binary source') +
      ', or bytes; a string there is sent as its content, never read as a path.' : '') +
    '\n\n'
}


export {
  activePoints,
  opBodies,
  RAW_BODY,
  bodyNote,
  configBody,
  declaresNoBody,
  openBody,
  fieldsComment,
  opRawBody,
  opRequestBody,
}
