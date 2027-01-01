import type {
  SessionRead, SessionSaid, SessionState, SessionWay, SourceCursor,
} from '../../BinarySession'

import { BinarySource, BinarySourceBase } from '../../../../utility/BinaryUtility'
import { RAW_BODY, retryAfterMs } from '../../../../utility/MediaUtility'
import { OPTION, isMap, option } from '../../../../utility/OptionUtility'
import { callArgs } from '../../../../utility/ParamUtility'
import { numericOption } from '../../../../utility/TransferUtility'
import {
  ATTEMPTS, HEARD, REFUSAL, conflict, copyOf, innerCtrl, keyHeader, valueAt, whole,
} from '../../BinarySession'
import { far } from './PartsFar'


const MAX_BUFFER = 16777216

// The answers after which the same request can succeed, beside a 5xx and none.
const PASSING = [408, 425, 429]

// The refusals of a completion that no list of parts explains.
const UNEXPLAINED = [401, 403, 404, 410]

const WRITES = ['create', 'update', 'patch']

const HASHES = ['md5', 'sha1', 'sha256', 'sha512']

// The values that the model names in braces. One alone is sent as the number it is.
const BRACES = /\{(\w+)(:hex)?\}/g
const LONE = /^\{(number|offset|size)\}$/

const ARGUMENTS = ['params', 'query', 'header', 'cookie']


// One operation of a session, as the generated config resolves it.
type SessionOp = {
  entity?: string
  accessor?: string
  op: string
  action?: string
  args?: string[]
  fields?: Record<string, string>
  text?: string[]
}

type PartsState = SessionState & {
  // The record that the upload is, the arguments that found it, and what of the
  // body that opened it another operation requires as well.
  of?: string
  given?: Record<string, any>
  sent?: Record<string, any>
  // The size of each part but the last, and what the completion lists of each.
  part?: number
  parts?: any[]
}

type Sum = { update: (chunk: Uint8Array) => void, digest: (hex?: boolean) => string }

// What the braces stand for: of one part, or of the whole file.
type Values = {
  number?: number
  offset?: number
  range?: string
  size: number
  sums: Record<string, Sum>
}

// What a call is to the upload, which the mock of test mode reads, whether its request
// went out, and what it was answered.
type Heard = {
  of?: { entity: string, key: any, role: string, index?: number, count: number }
  sent?: boolean
  status?: number
  record?: any
  headers?: Record<string, string>
}

type Sending = {
  feature: any
  entity: any
  state: PartsState
  source: BinarySourceBase
  transfer: Record<string, any>
  ctrl?: any
}


function scalar(value: any): boolean {
  return null != value && !['object', 'function'].includes(typeof value)
}


function present(entries: [string, any][], keeps = scalar): Record<string, any> {
  return Object.fromEntries(entries.filter(([, value]) => keeps(value)))
}


function counted(value: any): number | undefined {
  const number = 'string' === typeof value && /^\d+$/.test(value) ? Number(value) : value
  return whole(number) ? number : undefined
}


function sessionOf(entity: any): any {
  return entity._entctx.config.entity[entity.name].session
}


// The arguments of an operation's endpoints.
function argsOf(entity: any, op: SessionOp): any[] {
  const points = entity._entctx.config.entity[op.entity ?? entity.name]?.op?.[op.op]?.points || []
  return points.filter((point: any) => (op.action ?? '') === (point.select?.$action ?? ''))
    .flatMap((point: any) => ARGUMENTS.flatMap((kind) => point.args?.[kind] || []))
}


// The operations of an upload, and the plain load of its entity with what that requires.
function operations(entity: any): SessionOp[] {
  const { part, complete, abort, held } = sessionOf(entity)
  const load: SessionOp = { op: 'load' }
  load.args = argsOf(entity, load).filter((arg) => true === arg.reqd).map((arg) => arg.name)
  return [part, complete, abort, held, load].filter((op) => null != op)
}


// The paths of the values that operations take from the session's record.
function recordPaths(ops: SessionOp[]): string[] {
  return ops.flatMap((op) => Object.values(op.fields || {})).filter((path) => !braced(path))
}


// An entity's key: its name in a match, and its field in a record.
function keyOf(entity: any): { name: string, field: string } {
  const { name, field } = entity._entctx.config.entity[entity.name].id ?? {}
  return { name: name || 'id', field: field || name || 'id' }
}


// The key of the record that an entity stands for, which its match names first.
function recordKey(entity: any): any {
  const { name, field } = keyOf(entity)
  return [entity._match?.[name], entity._data?.[field]].find(scalar)
}


// The record that an entity holds, unless its match names another.
function recordOf(entity: any): any {
  const key = entity._data?.[keyOf(entity).field]
  return !scalar(key) || String(key) === String(recordKey(entity)) ? entity._data : undefined
}


// The value at a path of the session's record, from the entity or else from what a load
// told. A token holds each under the whole of its path.
function recordValue(entity: any, path: string, told?: any): any {
  const key = path === keyOf(entity).field ? recordKey(entity) : undefined
  return key ?? [recordOf(entity), told]
    .map((from) => from?.[path] ?? valueAt(path, from, undefined)).find((value) => null != value)
}


// The size of each part that the API fixes, by a number or in the session's record.
function fixedPart(entity: any, told?: any): number | undefined {
  const part = sessionOf(entity).size?.part
  const size = counted('string' === typeof part ? recordValue(entity, part, told) : part)
  return whole(size, 1) ? size : undefined
}


// The size of the parts that an upload has begun with, which the rest of it keeps.
function begun({ part, offset, resumed }: PartsState): number | undefined {
  return true === resumed || 0 < (offset ?? 0) ? part : undefined
}


// Whether a call must give an argument, for each endpoint that takes one of that name.
function argsNamed(entity: any, op: SessionOp, name: string): boolean[] {
  return argsOf(entity, op).filter((arg) => name === arg.name).map((arg) => true === arg.reqd)
}


// What the caller gave for an argument that the session leaves open. One that the
// operation requires can also stand in the record, or in what opened the upload.
function argOf(entity: any, state: PartsState, op: SessionOp, name: string): any {
  if (name === keyOf(entity).name) {
    return recordKey(entity)
  }
  const given = entity._match?.[name] ?? state.given?.[name]
  const required = argsNamed(entity, op, name)
  return given ?? (0 === required.length || required.includes(true) ?
    recordOf(entity)?.[name] ?? state.sent?.[name] : undefined)
}


function braced(text: any): boolean {
  return 0 < String(text).split(BRACES).length - 1
}


function hashesIn(texts: any[]): string[] {
  const names = texts.flatMap((text) => [...String(text).matchAll(BRACES)].map(([, name]) => name))
  return HASHES.filter((name) => names.includes(name))
}


function textsOf(item: any): string[] {
  return 'string' === typeof item ? [item] : Object.values(item || {})
}


function filled(text: string, values: Values): any {
  const lone = LONE.exec(text)
  return null != lone ? (values as any)[lone[1]] :
    text.replace(BRACES, (_all, name, hex) => HASHES.includes(name) ?
      values.sums[name].digest(null != hex) : String((values as any)[name]))
}


// Whether another request can be answered otherwise: none answered this one, or
// its answer says so.
function passing(err: any): boolean {
  const status = Number(err?.status)
  return PASSING.includes(status) || 500 <= status ||
    (!(300 <= status) && !REFUSAL.test(String(err?.code)))
}


// A value as it is compared: an entity tag without its quotes or its mark as weak.
function plain(value: any): string {
  return isMap(value) || Array.isArray(value) ? JSON.stringify(value) :
    String(value).replace(/^W\//, '').replace(/^"(.*)"$/, '$1')
}


function valuesIn(record: any): string[] {
  return Object.values(record ?? {})
    .flatMap((value) => isMap(value) ? [plain(value), ...valuesIn(value)] : [plain(value)])
}


// Whether a record of the API's own list is of the part that an entry names.
function lists(record: any, entry: any): boolean {
  const values = valuesIn(record)
  return !isMap(entry) ? values.includes(plain(entry)) :
    Object.entries(entry).filter(([, value]) => null != value).every(([name, value]) =>
      null == record?.[name] ? values.includes(plain(value)) : plain(record[name]) === plain(value))
}


// A record without its link, which is a secret that no receipt holds.
function unlinked(entity: any, op: SessionOp, record: any): any {
  const { clone } = entity._utility.struct
  const out = clone(record)
  const points = entity._entctx.config.entity[op.entity ?? entity.name]?.op?.[op.op]?.points || []
  const facts = points.flatMap((point: any) => point.links || [])
  for (const path of facts.flatMap(({ url, expires, method, headers, fields, digest }: any) =>
    [url, expires, method, ...textsOf(headers), fields, digest])) {
    const names = String(path ?? '').split('.')
    const at = names.slice(0, -1).reduce((from: any, name) => from?.[name], out)
    if (isMap(at)) {
      delete at[names[names.length - 1]]
    }
  }
  return out
}


// An entity whose upload goes in parts: each append is one part, run as an
// operation of its own, and the last is followed by the operation that
// completes the file.
class PartsWay implements SessionWay {
  readonly call = 'send()'
  readonly signals = true
  readonly ctx: any
  #to: Sending
  #session: any
  #most: number
  #size = 0
  // The session's record as a load told it, for what the entity does not hold.
  #record?: any
  #ready = false
  // The hashes of the whole file, once the first append has begun them.
  #sums?: Record<string, Sum>
  #heard: Heard = {}
  #failures = 0
  #emptied = false
  #last?: any
  // The parts that the API does not hold, and those of them that are still to go again.
  #lacked: number[] = []
  #owed: number[] = []

  constructor(to: Sending) {
    this.#to = to
    this.ctx = to.entity._entctx
    this.#session = sessionOf(to.entity)
    this.#most = numericOption(option(this.ctx, OPTION['limit.buffer']), MAX_BUFFER)
  }


  // How far the SDK itself has counted: no request asks the API for it.
  async offset(): Promise<SessionRead> {
    const { entity, state, source } = this.#to
    const { part, complete, size } = this.#session
    if (!this.#ready) {
      this.#plugins()
      await this.#reach([
        ...recordPaths([part, complete].filter((op) => null != op)),
        ...(null == begun(state) ? [size?.part] : []),
        ...(null == source.size && null == state.size ? [size?.total] : []),
      ].filter((path) => 'string' === typeof path))
      this.#ready = true
    }
    const total = null == size?.total ? undefined : recordValue(entity, size.total, this.#record)
    return { offset: state.offset ?? 0, size: counted(total), own: true }
  }


  // The size of each part but the last: the token's, the one that the API fixes, or
  // one that its limits allow.
  cut(size: number, chunk: number): number {
    const { entity, state, source } = this.#to
    const part = begun(state) ?? fixedPart(entity, this.#record) ?? this.#chosen(size, chunk)
    const next = Math.min(part, size - (state.offset ?? 0))
    if (this.#most < next && !source.replayable) {
      throw this.ctx.error('binary_source_refused', 'A stream is sent in parts that ' +
        OPTION['limit.buffer'].path + ' (' + this.#most + ' bytes) can hold, and each of this ' +
        'upload has ' + part + ': raise it, or give a source that can be read again (bytes or a file).')
    }
    if (0 === size && this.#stated().some((text) => text.includes('{range}'))) {
      throw this.ctx.error('binary_source_refused', 'This upload states the range of each part, ' +
        'and an empty file has none.')
    }
    this.#size = size
    state.part = part
    return part
  }


  async append(cursor: SourceCursor, offset: number, length: number, final: boolean):
    Promise<SessionSaid> {
    this.#heard = {}
    try {
      await this.#sum(cursor, offset)
      if (0 < length || (0 === this.#size && !this.#emptied && !this.#to.state.parts?.length)) {
        await this.#send(cursor, offset / this.#to.state.part!)
      }
      else if (!cursor.again(offset)) {
        await cursor.hold(this.ctx, offset, 0)
      }
      if (final) {
        await this.#finish(cursor)
      }
    }
    catch (err: any) {
      return this.#failed(err)
    }
    return { offset: offset + length, complete: final }
  }


  // A failure that another request can mend goes to the loop, as does a session that
  // is gone. Any other ends the call, and the token stays as good as it was.
  #failed(err: any): SessionSaid {
    const status = Number(err?.status)
    const link = String(err?.code).startsWith('binary_link_')
    if (true !== this.#heard.sent || !(passing(err) || (!link && [404, 410].includes(status)))) {
      throw err
    }
    this.#failures++
    return { err, after: this.#heard.headers?.['retry-after'] }
  }


  // What the model says of one part, to its own operation and to the completion.
  #stated(): string[] {
    const { part, complete } = this.#session
    return [...textsOf(part.fields), ...textsOf(complete?.item)]
  }


  #plugins(): void {
    const { feature, entity } = this.#to
    const { part, complete } = this.#session
    if (0 < hashesIn([...this.#stated(), ...textsOf(complete?.fields)]).length) {
      feature._plugin({ entity }, 'digest', 'An upload in parts that states a hash')
    }
    if ('link' === part.bytes.kind) {
      feature._plugin({ entity }, 'indirect', 'An upload whose parts go to a link')
    }
  }


  // Loads the session once where the entity lacks one of these values.
  async #reach(paths: string[]): Promise<void> {
    const { entity } = this.#to
    if (true === this.#session.loads && paths.some((path) => null == recordValue(entity, path))) {
      const args = argsOf(entity, { op: 'load' }).map((arg) => arg.name)
      this.#record = (await this.#ask('load', this.#args({ op: 'load', args })))._data
    }
  }


  #chosen(size: number, chunk: number): number {
    const { min = 1, max = Infinity, multiple = 1, count = Infinity } = this.#session.size ?? {}
    const least = multiple * Math.ceil(Math.max(min, size / count, 1) / multiple)
    const most = multiple * Math.floor(max / multiple)
    if (least <= most) {
      return Math.min(most, Math.max(least, chunk - chunk % multiple))
    }
    if (size <= max) {
      return Math.max(size, 1)
    }
    const stated = this.#session.size
    const limits = [['min', 'at least ', ' bytes'], ['max', 'at most ', ' bytes'],
      ['multiple', 'a multiple of ', ' bytes'], ['count', 'at most ', ' of them']]
      .filter(([name]) => null != stated[name])
      .map(([name, before, after]) => before + stated[name] + after)
    throw this.ctx.error('binary_source_refused', 'No size of a part suits a file of ' + size +
      ' bytes here: this upload takes parts of ' + limits.join(', ') + '.')
  }


  #checksums(names: string[]): Record<string, Sum> {
    const { digest } = this.#to.feature._plugins
    return Object.fromEntries(names.map((name) => [name, digest.checksum(name)]))
  }


  // Begins the hashes of the whole file, of which another call can have sent the first parts.
  async #sum(cursor: SourceCursor, offset: number): Promise<void> {
    if (null != this.#sums) {
      return
    }
    const names = hashesIn(textsOf(this.#session.complete?.fields))
    this.#sums = this.#checksums(names)
    cursor.taps = Object.values(this.#sums)
    if (0 < names.length && 0 < offset) {
      for await (const _chunk of cursor.read(this.ctx, 0, offset)) { }
    }
  }


  // Sends one part, from memory where it fits there. What it counts as it lands is
  // set at once, so that a token taken at any time is whole.
  async #send(cursor: SourceCursor, index: number): Promise<void> {
    const { state, source, transfer } = this.#to
    const { part, complete } = this.#session
    const { name, type } = source
    const offset = index * state.part!
    const size = Math.min(state.part!, this.#size - offset)
    const end = offset + size
    this.#heard = {}
    const bytes = size <= this.#most ?
      new BinarySource(await cursor.hold(this.ctx, offset, size), { name, type }) :
      cursor.slice(this.ctx, offset, size)
    const sums = this.#checksums(hashesIn(this.#stated()))
    if (0 < Object.keys(sums).length) {
      for await (const chunk of bytes.open(this.ctx)) {
        Object.values(sums).forEach((sum) => sum.update(chunk))
      }
    }
    const number = (part.first ?? 1) + index
    const values = { number, offset, size, sums,
      range: 'bytes ' + offset + '-' + (end - 1) + '/' + this.#size }
    Object.assign(transfer, { part: number, count: state.offset ?? 0, total: this.#size,
      attempt: 1 + this.#failures })
    transfer.tick(true)

    const told = await this.#ask('part', this.#args(part, values), { bytes, index })
    const entry = null == complete?.list ? undefined : this.#entry(values)
    if ((state.offset ?? 0) < end) {
      const sha256 = await cursor.settled(this.ctx, end)
      Object.assign(state, { offset: end, sha256 })
    }
    if (undefined !== entry) {
      state.parts = state.parts ?? []
      state.parts[index] = entry
    }
    transfer.part = undefined
    this.#last = told
    this.#emptied = 0 === this.#size
  }


  // What the completion will list of the part that has just been answered.
  #entry(values: Values): any {
    const { entity } = this.#to
    const { part, complete: { item } } = this.#session
    const { record, headers } = this.#heard
    const at = (path: string) => {
      const value = braced(path) ? filled(path, values) : valueAt(path, record, headers)
      if (null == value) {
        throw conflict(this.ctx, 'answered part ' + values.number + ' without its ' + path +
          ', which the completion lists')
      }
      return value
    }
    if (null != item) {
      return 'string' === typeof item ? at(item) :
        Object.fromEntries(Object.entries<string>(item).map(([name, path]) => [name, at(path)]))
    }
    if (null == record) {
      throw conflict(this.ctx, 'answered part ' + values.number + ' without a record, which the ' +
        'completion lists')
    }
    return unlinked(entity, part, record)
  }


  // What an operation is given: what found the upload, then what the model names.
  #args(op: SessionOp, values?: Values): Record<string, any> {
    const { entity, state } = this.#to
    return present([
      ...(op.args || []).map((name): [string, any] => [name, argOf(entity, state, op, name)]),
      ...Object.entries(op.fields || {}).map(([name, text]): [string, any] => {
        const value = null != values && braced(text) ? filled(text, values) :
          recordValue(entity, text, this.#record)
        return [name, null != value && op.text?.includes(name) ? String(value) : value]
      }),
    ], (value) => null != value)
  }


  // Runs an operation of the upload on an instance of its own, which the caller's
  // entity learns nothing from, and hears what it was answered.
  async #ask(role: string, args: Record<string, any>, sent?: { bytes: BinarySourceBase, index: number },
    control = this.#control()): Promise<any> {
    const { feature, entity } = this.#to
    const op: SessionOp = this.#session[role] ?? { op: role }
    const told = null == op.entity ? copyOf(entity) : entity._client[op.accessor!]()
    const select = null == op.action ? {} : { $action: op.action }
    this.#heard = control[HEARD]
    this.#heard.of = {
      entity: entity.name, key: recordKey(entity), role, index: sent?.index, count: this.#count(),
    }
    if (null == sent) {
      const answer = await told[op.op]({ ...args, ...select }, control)
      return Array.isArray(answer) ? answer : told
    }
    const { bytes } = sent
    const to = this.#session.part.bytes
    const transfer = feature._transfer({ slot: '', direction: 'write' }, {}, undefined)
    transfer.total = bytes.size
    if ('link' === to.kind) {
      const filed = { op: WRITES.includes(op.op) ? op.op : 'update', action: op.action ?? '' }
      await feature._plugins.indirect.write(feature, {
        entity: told, slot: to.slot, op: op.op, select, direction: 'write', filed, parts: true,
      }, bytes, { args }, control, transfer)
    }
    else {
      await told[op.op]({ ...args, ...select, ['raw' === to.kind ? RAW_BODY : to.field]: bytes },
        { ...control, transfer })
    }
    return told
  }


  // How many parts the file has. An empty one is a part.
  #count(): number {
    return Math.max(1, Math.ceil(this.#size / this.#to.state.part!))
  }


  #control(): Record<string | symbol, any> {
    const { ctrl } = this.#to
    const heard: Heard = {}
    return { ...innerCtrl(this.ctx, ctrl), throw: true, paging: undefined,
      ...(null == ctrl?.explain ? {} : { explain: ctrl.explain }), [HEARD]: heard }
  }


  // The end of the upload: its completion where it has one, else its last part.
  async #finish(cursor: SourceCursor): Promise<void> {
    const { entity, state } = this.#to
    const { part, complete } = this.#session
    let told = null == complete ? this.#last : undefined
    while (null != complete && null == told) {
      while (0 < this.#owed.length) {
        await this.#send(cursor, this.#owed[0])
        this.#owed.shift()
      }
      try {
        told = await this.#complete()
      }
      catch (err: any) {
        await this.#lack(cursor, err)
      }
    }
    if (null != (complete ?? part).entity) {
      state.answer = null == complete ? entity : told
      return
    }
    if (null != told) {
      const { name } = keyOf(entity)
      entity._match = { ...entity._match, ...present([[name, recordKey(entity)]]) }
      entity._data = told._data
    }
    state.answer = entity
  }


  // An API that still puts the parts together says when to ask again.
  async #complete(): Promise<any> {
    const { feature, state, ctrl } = this.#to
    const { complete } = this.#session
    const attempts = numericOption(feature._options.session?.attempts, ATTEMPTS, 1)
    const args = {
      ...this.#args(complete, { size: this.#size, sums: this.#sums! }),
      ...(null == complete.list ? {} : { [complete.list]: state.parts ?? [] }),
    }
    for (let asked = 1; ; asked++) {
      const told = await this.#ask('complete', args)
      const { status, headers } = this.#heard
      const wait = 202 !== status ? null : retryAfterMs(headers?.['retry-after'] ?? '', Date.now())
      if (null == wait) {
        return told
      }
      if (attempts <= asked) {
        throw Object.assign(conflict(this.ctx, 'holds every part, and the API still works on them: ' +
          'send again later, with the token, to ask it once more'), { status })
      }
      await feature._pause(this.ctx, wait, ctrl?.signal).catch(() => undefined)
    }
  }


  // A completion that was refused goes again after the parts that the API's own list
  // lacks. Without one, or where it lacks none, the refusal stands.
  async #lack(cursor: SourceCursor, refusal: any): Promise<void> {
    const { state } = this.#to
    const { part, held, complete } = this.#session
    const heard = this.#heard
    const status = Number(refusal?.status)
    if (!(400 <= status && status < 500) || passing(refusal) || UNEXPLAINED.includes(status)) {
      throw refusal
    }
    if (0 < this.#lacked.length) {
      throw this.#incomplete(refusal, 'also after they were sent again')
    }
    if (null == held) {
      throw refusal
    }
    let records: any[] = []
    try {
      records = await this.#listed(held)
    }
    catch (err: any) {
      if (true === this.#heard.sent && passing(err)) {
        throw err
      }
      this.#heard = heard
      throw refusal
    }
    const first = part.first ?? 1
    const lacked = [...Array(this.#count()).keys()].filter((index) => !records.some((record) =>
      lists(record, null == complete.list ? first + index : state.parts![index])))
    this.#heard = heard
    if (0 === lacked.length) {
      throw refusal
    }
    this.#lacked = lacked.map((index) => first + index)
    if (lacked.some((index) => !cursor.again(index * state.part!))) {
      throw this.#incomplete(refusal, 'and the source, a stream, cannot give them again')
    }
    this.#owed = lacked
  }


  // The API's own list of the parts. Each page holds one at least, which bounds how
  // many are asked for.
  async #listed(held: SessionOp): Promise<any[]> {
    const control = this.#control()
    const args = this.#args(held)
    const records: any[] = []
    for (let asked = 0; asked < this.#count(); asked++) {
      const page = [await this.#ask('held', args, undefined, control)].flat()
      records.push(...page.map((one) => one.data()))
      if (true !== control.paging?.hasMore) {
        break
      }
    }
    return records
  }


  #incomplete(refusal: any, why: string): Error {
    const { status } = refusal
    const err = this.ctx.error('binary_parts_incomplete', 'The API does not hold these parts of ' +
      'the upload: ' + this.#lacked.join(', ') + '. It refused to complete it (HTTP ' + status + '), ' + why + '.')
    Object.defineProperty(err, 'cause', { value: refusal, writable: true, configurable: true })
    return Object.assign(err, { status })
  }
}


// An upload begins with a create, or goes on with the record that a load finds, and
// its other operations take what either was given, but for the key of that call.
function found(ctx: any, state: PartsState): PartsState {
  const { entity, op, point, reqdata, result, spec } = ctx
  if (!['create', 'load'].includes(op?.name) || null != point?.select?.$action) {
    return state
  }
  const { name, field } = keyOf(entity)
  const key = result.resdata?.[field]
  const of = scalar(key) ? String(key) : undefined
  const args = ['query', 'header', 'cookie'].flatMap((kind) => callArgs(ctx, kind))
  const own = keyHeader(ctx).toLowerCase()
  const keys = args.filter(({ wire }) => own === wire.toLowerCase()).map((arg) => arg.name)
  const given = present([...Object.entries(spec?.params || {}),
    ...args.map(({ name: arg, val }): [string, any] => [arg, val])]
    .filter(([arg]) => !keys.includes(arg)))
  if ('create' === op.name) {
    // A match from before this create would name another record.
    if (null != of && null != entity._match?.[name]) {
      entity._match = { ...entity._match, [name]: key }
    }
    const names = operations(entity).flatMap((one) => one.args || []).filter((one) => !keys.includes(one))
    return { of, given, sent: present(names.map((one) => [one, reqdata?.[one]]), (it) => null != it) }
  }
  if (null != of && null != state.of && of !== state.of) {
    return { of, given }
  }
  return Object.assign(state, { of: state.of ?? of, given: { ...state.given, ...given } })
}


// The count of an upload is that of one record: an entity that stands for another
// begins afresh.
function stateOf(entity: any, state: PartsState): PartsState {
  const key = recordKey(entity)
  const of = null == key ? undefined : String(key)
  return null != of && null != state.of && of !== state.of ? { of } :
    Object.assign(state, { of: state.of ?? of })
}


// What another client needs to go on: all that the operations take from this entity.
function token(entity: any, state: PartsState): { token: any, key: any } {
  const { size: sizes } = sessionOf(entity)
  const ops = operations(entity)
  const key = recordKey(entity)
  const match = present(Object.entries({
    ...Object.fromEntries(ops.flatMap((op) => (op.args || [])
      .map((name) => [name, argOf(entity, state, op, name)]))),
    ...Object.fromEntries(recordPaths(ops).map((path) => [path, recordValue(entity, path)])),
    [keyOf(entity).name]: key,
    ...(entity.match() || {}),
  }))
  const size = state.size ??
    counted(null == sizes?.total ? undefined : recordValue(entity, sizes.total))
  const { sha256, part = fixedPart(entity), parts } = state
  return {
    key,
    token: {
      match, offset: state.offset ?? 0,
      ...(null == size ? {} : { size }),
      ...(null == sha256 ? {} : { sha256 }),
      ...(null == part ? {} : { part }),
      ...(null == parts ? {} : { parts: entity._utility.struct.clone(parts) }),
    },
  }
}


// The entity that a token stands for. Its match takes what found the upload alone, so
// that a value of the record fills no argument that happens to have its name.
function resume(entity: any, given: any, invalid: (why: string) => Error):
  { next: any, state: PartsState, key: any } {
  const { offset, size, sha256, part, parts } = given
  const listed = sessionOf(entity).complete?.list
  const sent = null == part ? 0 : Math.ceil(offset / part)
  if (null != part && !whole(part, 1)) {
    throw invalid('holds a size of its parts that is no whole number above 0')
  }
  if (null == part ? 0 < offset : 0 !== offset % part && offset !== size) {
    throw invalid('holds an offset that no part ends at')
  }
  if (null != parts && (!Array.isArray(parts) || parts.some((entry) => null == entry))) {
    throw invalid('holds parts that are no list of what each was answered')
  }
  if (null == parts ? 0 < sent && null != listed :
    sent !== parts.length && !(0 === size && null != part && 1 === parts.length)) {
    throw invalid('holds another number of parts than its offset says')
  }

  const { name } = keyOf(entity)
  const ops = operations(entity)
  const recorded = [...recordPaths(ops), ...ops.flatMap((op) => (op.args || [])
    .filter((arg) => 0 === argsNamed(entity, op, arg).length))]
  const next = entity.make()
  next.data({ ...given.match })
  next.match(Object.fromEntries(Object.entries(given.match)
    .filter(([arg]) => name === arg || !recorded.includes(arg))))
  const held = null == parts ? {} : { parts: entity._utility.struct.clone(parts) }
  return {
    next,
    key: recordKey(next),
    state: stateOf(next, { offset, size, sha256, part, ...held, resumed: true }),
  }
}


const binarySessionParts = {
  name: 'session-parts',
  dialect: 'parts',
  way: (to: Sending) => new PartsWay(to),
  found,
  counted: stateOf,
  token,
  resume,
  far,
}


export {
  binarySessionParts,
}
