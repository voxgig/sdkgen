import { Context, Point } from '../types'

import { RAW_BODY, isRawValue, isStream, readStreamWithin } from './MediaUtility'


const MAXDEPTH = 32


type SourceOptions = {
  name?: string
  type?: string
}


// What every source answers: its size when known, whether it can be read
// again for another attempt, and a fresh reader of its content. A source
// serialised anywhere is described, never copied, and never names a path.
abstract class BinarySourceBase {
  abstract readonly kind: string
  readonly name?: string
  readonly type?: string

  constructor(opts: SourceOptions = {}) {
    if ('string' === typeof opts.name) {
      this.name = opts.name
    }
    if ('string' === typeof opts.type && '' !== opts.type) {
      this.type = opts.type
    }
  }

  abstract get size(): number | undefined

  abstract get replayable(): boolean

  // A source that is not replayable and has been read.
  get spent(): boolean {
    return false
  }

  abstract open(ctx: Context): AsyncIterable<Uint8Array>

  toJSON() {
    const desc: Record<string, any> = { binary$: this.kind }
    if (null != this.size) {
      desc.size = this.size
    }
    if (null != this.type) {
      desc.type = this.type
    }
    return desc
  }
}


// File content a caller hands the SDK, held as given. A string is content,
// sent encoded as UTF-8: nothing here reads a path.
class BinarySource extends BinarySourceBase {
  readonly kind = 'bytes'
  readonly data: Uint8Array | Blob

  constructor(data: Uint8Array | Blob, opts: SourceOptions = {}) {
    super(opts)
    this.data = data
  }

  get size(): number {
    return isBlob(this.data) ? (this.data as Blob).size : (this.data as Uint8Array).byteLength
  }

  get replayable(): boolean {
    return true
  }

  async *open(_ctx: Context): AsyncIterable<Uint8Array> {
    yield isBlob(this.data) ? new Uint8Array(await (this.data as Blob).arrayBuffer()) :
      this.data as Uint8Array
  }

  async *openAt(_ctx: Context, offset: number): AsyncIterable<Uint8Array> {
    yield isBlob(this.data) ?
      new Uint8Array(await (this.data as Blob).slice(offset).arrayBuffer()) :
      (this.data as Uint8Array).subarray(offset)
  }
}


// A string cut to at most `max` bytes of UTF-8, never inside a character.
function cutUtf8(text: string, max: number): string {
  const encoder = new TextEncoder()
  let out = ''
  let size = 0
  for (const char of text) {
    size += encoder.encode(char).byteLength
    if (max < size) {
      break
    }
    out += char
  }
  return out
}


function isBlob(value: any): boolean {
  return 'undefined' !== typeof Blob && value instanceof Blob
}


function isBytes(value: any): boolean {
  return value instanceof ArrayBuffer || ArrayBuffer.isView(value)
}


function toBytes(value: any): Uint8Array {
  if (value instanceof Uint8Array) {
    return value
  }
  if (value instanceof ArrayBuffer) {
    return new Uint8Array(value)
  }
  if (ArrayBuffer.isView(value)) {
    return new Uint8Array(value.buffer, value.byteOffset, value.byteLength)
  }
  return new TextEncoder().encode(String(value))
}


// The one source core builds: bytes, a Blob or File, or a string's UTF-8.
const binary = {
  bytes(data: Uint8Array | ArrayBuffer | ArrayBufferView | Blob | string,
    opts: SourceOptions = {}): BinarySource {
    if (isBlob(data)) {
      const named = 'string' === typeof (data as any).name ? (data as any).name : undefined
      return new BinarySource(data as Blob, {
        name: opts.name ?? named,
        type: opts.type ?? ((data as Blob).type || undefined),
      })
    }
    return new BinarySource(toBytes(data), opts)
  },
}


function isSource(value: any): boolean {
  return value instanceof BinarySourceBase || isBlob(value)
}


// What a write was handed, as a source. Undefined for what is none, such as
// a bare stream.
function asSource(value: any): BinarySourceBase | undefined {
  return value instanceof BinarySourceBase ? value :
    isBlob(value) || isBytes(value) || 'string' === typeof value ? binary.bytes(value) : undefined
}


// A source read from memory: core sends its bytes or Blob as they are.
function inMemory(value: any): boolean {
  return value instanceof BinarySource || isBlob(value)
}


type MoveOptions = Record<string, any>


// A file at a URL the caller holds, moved as a slot handle moves an entity's.
type BinaryFar = {
  bytes(opts?: MoveOptions, ctrl?: MoveOptions): Promise<Uint8Array>
  put(source: any, opts?: MoveOptions, ctrl?: MoveOptions): Promise<BinaryFar>
  stream(opts?: MoveOptions, ctrl?: MoveOptions): Promise<any>
  open(opts?: MoveOptions, ctrl?: MoveOptions): Promise<any>
  pipe(sink: any, opts?: MoveOptions, ctrl?: MoveOptions): Promise<BinaryFar>
  save(path: string, opts?: MoveOptions, ctrl?: MoveOptions): Promise<BinaryFar>
  saveInto(dir: string, opts?: MoveOptions, ctrl?: MoveOptions): Promise<BinaryFar>
  info(): Record<string, any> | undefined
  token(): Record<string, any> | undefined
}


type FarOptions = {
  method?: string
  headers?: Record<string, string>
  type?: string
  digest?: string
  expires?: string | number
  // The kind of upload session that the URL opens: graph, google, tus or ietf.
  session?: string
}


type BinarySources = {
  bytes: typeof binary.bytes
  stream: (stream: any, opts?: SourceOptions & { size?: number }) => BinarySourceBase
  path: (path: string, opts?: SourceOptions) => BinarySourceBase
  link: (url: string, opts?: FarOptions) => BinaryFar
  // Ends the upload session that a slot's token names, with what it holds.
  abort: (token: any, ctrl?: MoveOptions) => Promise<void>
}


// A client's source constructors, the file at a link, and the end of an upload
// session. Those beyond bytes belong to a plugin of the binary feature,
// reached through the client while it is active.
function makeBinary(client: any): BinarySources {
  const make = (plugin: string, kind: string, args: any[]) => {
    const source = client._binary?.source?.(kind)
    if ('function' !== typeof source) {
      throw client._rootctx.error('binary_feature_inactive', 'client.binary.' + kind +
        '() needs the binary feature\'s ' + plugin + ', which this SDK does not have active.')
    }
    return source(client._rootctx, ...args)
  }
  return {
    bytes: binary.bytes,
    stream: (stream: any, opts?: any) => make('stream plugin', 'stream', [stream, opts]),
    path: (path: string, opts?: any) => make('fs plugin', 'path', [path, opts]),
    link: (url: string, opts?: any) => make('indirect plugin', 'link', [url, opts]),
    abort: async (token: any, ctrl?: any) => make('indirect plugin', 'abort', [token, ctrl]),
  }
}


// A body that streams from its sources, read part by part per attempt. Only
// a source of the binary feature's plugins makes one.
class BodyPlan {
  readonly parts: (Uint8Array | BinarySourceBase)[]
  readonly type?: string
  // What a source threw while the transport read it, which the transport
  // reports as its own failure.
  failure?: Error
  #open: Set<AsyncIterator<Uint8Array>> = new Set()
  // The attempt whose reads count: one that lands after its request is over
  // changes nothing.
  #attempt = 0

  constructor(parts: (Uint8Array | BinarySourceBase)[], type?: string) {
    this.parts = parts
    this.type = type
  }

  get size(): number | undefined {
    let size = 0
    for (const part of this.parts) {
      const n = part instanceof BinarySourceBase ? part.size : part.byteLength
      if (null == n) {
        return undefined
      }
      size += n
    }
    return size
  }

  get replayable(): boolean {
    return this.parts.every((part) => !(part instanceof BinarySourceBase) || part.replayable)
  }

  // Counts the bytes of its sources, not those of a form around them.
  open(ctx: Context): ReadableStream<Uint8Array> {
    const plan = this
    const parts = this.parts
    const attempt = ++this.#attempt
    const transfer = (ctx as any).transfer
    let at = 0
    let reader: AsyncIterator<Uint8Array> | undefined = undefined
    if (null != transfer) {
      transfer.attempt = (transfer.attempt || 0) + 1
      transfer.count = 0
    }
    const count = (chunk: Uint8Array) => {
      if (null != transfer && attempt === plan.#attempt) {
        transfer.count += chunk.byteLength
        // A report that fails is the caller's, never the body's.
        try {
          transfer.tick?.()
        }
        catch (_e) { }
      }
      return chunk
    }
    const next = async (): Promise<Uint8Array | undefined> => {
      for (; ;) {
        if (null != reader) {
          const got = await reader.next()
          if (!got.done) {
            return count(toBytes(got.value))
          }
          plan.#open.delete(reader)
          reader = undefined
        }
        if (parts.length <= at) {
          return undefined
        }
        const part = parts[at++]
        if (part instanceof BinarySourceBase) {
          reader = part.open(ctx)[Symbol.asyncIterator]()
          plan.#open.add(reader)
        }
        else if (0 < part.byteLength) {
          return part
        }
      }
    }
    return new ReadableStream<Uint8Array>({
      async pull(controller) {
        try {
          const chunk = await next()
          if (null == chunk) {
            controller.close()
          }
          else {
            controller.enqueue(chunk)
          }
        }
        catch (err: any) {
          if (attempt === plan.#attempt) {
            plan.failure = err
          }
          throw err
        }
      },
      async cancel() {
        await reader?.return?.()
      },
    })
  }

  // A request that declares no bytes is whole with its headers, so what its
  // sources give is seen before they go.
  async checkEmpty(fetchdef: any): Promise<void> {
    if (0 === this.size) {
      fetchdef.body = await readStreamWithin(fetchdef.body, 0, fetchdef.signal)
    }
  }

  // A request that ended before its body was read whole lets its sources go:
  // a caller's stream is cancelled, a file closed.
  async release(): Promise<void> {
    this.#attempt++
    const open = [...this.#open]
    this.#open.clear()
    for (const reader of open) {
      try {
        await reader.return?.(undefined)
      }
      catch (_e) { }
    }
    for (const part of this.parts) {
      await (part as any).release?.()
    }
  }

  toJSON() {
    const desc: Record<string, any> = { binary$: 'stream' }
    if (null != this.size) {
      desc.size = this.size
    }
    if (null != this.type) {
      desc.type = this.type
    }
    return desc
  }
}


// The path of the first source in a value, or undefined.
function sourceAt(value: any, path: string, depth: number, seen: Set<any>): string | undefined {
  if (null == value || 'object' !== typeof value || MAXDEPTH <= depth || seen.has(value)) {
    return undefined
  }
  if (isSource(value)) {
    return path
  }
  if (isBytes(value) || isStream(value)) {
    return undefined
  }
  seen.add(value)
  for (const key of Object.keys(value)) {
    const found = sourceAt(value[key], '' === path ? key : path + '.' + key, depth + 1, seen)
    if (null != found) {
      return found
    }
  }
  return undefined
}


// The path of the first source anywhere in a value, or undefined.
function sourceIn(value: any): string | undefined {
  return sourceAt(value, '', 0, new Set())
}


// The data keys whose values are file content: a multipart or form body's
// binary fields, and the whole of a raw body.
function binaryNames(point: Point | undefined): string[] {
  const body = point?.body
  if ('raw' === body?.kind) {
    return [RAW_BODY]
  }
  if ('multipart' === body?.kind || 'form' === body?.kind) {
    return (Array.isArray(body.fields) ? body.fields : [])
      .filter((field: any) => true === field?.binary && 'string' === typeof field.name)
      .map((field: any) => field.name)
  }
  return []
}


// Moves the values of binary fields out of the request data, before a hook,
// a transform, validation or clean reads it. A source anywhere else is refused.
function liftSources(ctx: Context): Error | undefined {
  if (null != ctx.sources) {
    return undefined
  }

  const names = binaryNames(ctx.point)
  const lifted: Record<string, any> = {}
  let reqdata = ctx.reqdata

  if (null != reqdata && 'object' === typeof reqdata &&
    names.some((name) => Object.prototype.hasOwnProperty.call(reqdata, name))) {
    reqdata = { ...reqdata }
    for (const name of names) {
      if (Object.prototype.hasOwnProperty.call(reqdata, name)) {
        lifted[name] = reqdata[name]
        delete reqdata[name]
      }
    }
  }

  const stray = sourceIn(reqdata) ?? sourceIn(ctx.reqmatch)
  if (null != stray) {
    return ctx.error('binary_source_refused', 'A binary source was passed in "' + stray +
      '", which is not a field the operation declares binary.')
  }

  ctx.reqdata = reqdata
  ctx.sources = lifted
  return undefined
}


// A response the model declares to be bytes is read only through the entity's
// binary handle, never into its data.
function bytesRefused(ctx: Context): Error | undefined {
  const response = ctx.point?.response
  if ('raw' !== response?.kind || true !== response.binary || null != ctx.ctrl?.transfer) {
    return undefined
  }
  const action = ctx.point?.select?.$action
  const call = null == action ? 'binary()' : 'binary(\'' + action + '\')'
  return ctx.error('binary_sink_required', 'Operation "' + ctx.op?.name + '" on entity "' +
    ctx.op?.entity + '" answers bytes, which never enter the entity\'s data: read them with ' +
    'entity.' + call + '.bytes().')
}


type BodyItem = {
  name: string
  field: any
  value: any
  binary: boolean
}


// A plain value as the text of a form pair or a multipart part.
function itemText(value: any): string {
  return 'string' === typeof value ? value :
    'number' === typeof value || 'boolean' === typeof value || 'bigint' === typeof value ?
      String(value) : JSON.stringify(value)
}


// Whether a value is a list or a map, and not bytes, a file or a stream.
function holdsItems(value: any): boolean {
  return null != value && 'object' === typeof value && !isRawValue(value) && !isSource(value)
}


// A value as the pairs that brackets send: a map's under each name, a list's
// under [] where every item is plain, else under its position. A null sends
// nothing, nor does a function, which a body leaves out.
function deepPairs(name: string, value: any): [string, any][] {
  if (null == value || 'function' === typeof value || 'symbol' === typeof value) {
    return []
  }
  if (!holdsItems(value)) {
    return [[name, value]]
  }
  if (Array.isArray(value)) {
    const nested = value.some(holdsItems)
    return value.flatMap((item: any, at: number) => deepPairs(name + '[' + (nested ? at : '') + ']', item))
  }
  return Object.keys(value).flatMap((key) => deepPairs(name + '[' + key + ']', value[key]))
}


// The names of the body's fields that send a list or a map in brackets.
function deepNames(point: Point | undefined): string[] {
  const fields = point?.body?.fields
  return (Array.isArray(fields) ? fields : [])
    .filter((field: any) => 'deepObject' === field?.style).map((field: any) => field.name)
}


// The values a form or multipart body carries, in wire order: the fields the
// model declares, in its order, then any other key of the data, in code point
// order. An array repeats its field per item, or is one value joined by the
// field's `join`; an absent or null value sends nothing.
function bodyItems(body: Record<string, any> | undefined, data: any, lifted: Record<string, any>): BodyItem[] {
  const fields: any[] = (Array.isArray(body?.fields) ? body.fields : [])
    .filter((field: any) => 'string' === typeof field?.name)
  const declared = fields.map((field: any) => field.name)
  const plain = null != data && 'object' === typeof data && !Array.isArray(data) ? data : {}
  const has = (map: any, key: string) => Object.prototype.hasOwnProperty.call(map, key)

  const names = [
    ...declared.filter((name) => has(plain, name) || has(lifted, name)),
    ...Object.keys(plain).filter((key) => !declared.includes(key)).sort(),
  ]

  const items: BodyItem[] = []
  for (const name of names) {
    const field = fields.find((f: any) => name === f.name) || { name }
    const value = has(lifted, name) ? lifted[name] : plain[name]
    const file = true === field.binary
    if ('deepObject' === field.style) {
      deepPairs(name, value).forEach(([key, item]) => items.push({ name: key, field, value: item, binary: file }))
    }
    else if (null == value) {
      continue
    }
    else if (Array.isArray(value)) {
      const present = value.filter((item: any) => null != item)
      if (!file && 'string' === typeof field.join) {
        items.push({ name, field, value: present.map(itemText).join(field.join), binary: file })
      }
      else {
        present.forEach((item: any) => items.push({ name, field, value: item, binary: file }))
      }
    }
    else {
      items.push({ name, field, value, binary: file })
    }
  }
  return items
}


export {
  asSource,
  cutUtf8,
  BinarySource,
  BinarySourceBase,
  BodyPlan,
  inMemory,
  makeBinary,
  bodyItems,
  deepNames,
  deepPairs,
  itemText,
  binary,
  bytesRefused,
  isBlob,
  isBytes,
  isSource,
  liftSources,
  sourceIn,
  toBytes,
}

export type {
  BinaryFar,
  BinarySources,
  BodyItem,
  SourceOptions,
}
