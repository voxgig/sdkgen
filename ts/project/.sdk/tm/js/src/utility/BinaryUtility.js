

const { RAW_BODY, isRawValue, isStream, readStreamWithin } = require('./MediaUtility')

/** @typedef {{ name: string, field: any, value: any, binary: boolean }} BodyItem */
/** @typedef {{ name?: string, type?: string }} SourceOptions */
/** @typedef {Record<string, any>} MoveOptions */
// A file at a URL the caller holds, moved as a slot handle moves an entity's.
/**
 * @typedef {{
 *   bytes: (opts?: MoveOptions, ctrl?: MoveOptions) => Promise<Uint8Array>,
 *   put: (source: any, opts?: MoveOptions, ctrl?: MoveOptions) => Promise<BinaryFar>,
 *   stream: (opts?: MoveOptions, ctrl?: MoveOptions) => Promise<any>,
 *   open: (opts?: MoveOptions, ctrl?: MoveOptions) => Promise<any>,
 *   pipe: (sink: any, opts?: MoveOptions, ctrl?: MoveOptions) => Promise<BinaryFar>,
 *   save: (path: string, opts?: MoveOptions, ctrl?: MoveOptions) => Promise<BinaryFar>,
 *   saveInto: (dir: string, opts?: MoveOptions, ctrl?: MoveOptions) => Promise<BinaryFar>,
 *   info: () => Record<string, any> | undefined,
 *   token: () => Record<string, any> | undefined,
 * }} BinaryFar
 */
/**
 * @typedef {{ method?: string, headers?: Record<string, string>, type?: string, digest?: string,
 *   expires?: string | number }} FarOptions
 */
/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../types').Point>} Point */


const MAXDEPTH = 32


// What every source answers: its size when known, whether it can be read
// again for another attempt, and a fresh reader of its content. A source
// serialised anywhere is described, never copied, and never names a path.
class BinarySourceBase {
  /** @type {string} */
  kind = 'source'
  /** @type {string | undefined} */
  name
  /** @type {string | undefined} */
  type

  /**
   * @param {SourceOptions} [opts]
   */
  constructor(opts = {}) {
    if ('string' === typeof opts.name) {
      this.name = opts.name
    }
    if ('string' === typeof opts.type && '' !== opts.type) {
      this.type = opts.type
    }
  }

  /** @returns {number | undefined} */
  get size() {
    return undefined
  }

  /** @returns {boolean} */
  get replayable() {
    return false
  }

  // A source that is not replayable and has been read.
  /** @returns {boolean} */
  get spent() {
    return false
  }

  /**
   * @param {Context} _ctx
   * @returns {AsyncIterable<Uint8Array>}
   */
  open(_ctx) {
    throw new Error('BinarySourceBase.open: not a readable source')
  }

  /** @returns {Promise<void> | void} */
  release() {
  }

  /** @returns {Record<string, any>} */
  toJSON() {
    /** @type {Record<string, any>} */
    const desc = { binary$: this.kind }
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
  kind = 'bytes'
  /** @type {Uint8Array | Blob} */
  data

  /**
   * @param {Uint8Array | Blob} data
   * @param {SourceOptions} [opts]
   */
  constructor(data, opts = {}) {
    super(opts)
    this.data = data
  }

  /** @returns {number} */
  get size() {
    return isBlob(this.data) ? /** @type {Blob} */ (this.data).size :
      /** @type {Uint8Array} */ (this.data).byteLength
  }

  /** @returns {boolean} */
  get replayable() {
    return true
  }

  /**
   * @param {Context} _ctx
   * @returns {AsyncGenerator<Uint8Array>}
   */
  async *open(_ctx) {
    yield isBlob(this.data) ? new Uint8Array(await /** @type {Blob} */ (this.data).arrayBuffer()) :
      /** @type {Uint8Array} */ (this.data)
  }

  /**
   * @param {Context} _ctx
   * @param {number} offset
   * @returns {AsyncGenerator<Uint8Array>}
   */
  async *openAt(_ctx, offset) {
    yield isBlob(this.data) ?
      new Uint8Array(await /** @type {Blob} */ (this.data).slice(offset).arrayBuffer()) :
      /** @type {Uint8Array} */ (this.data).subarray(offset)
  }
}


// A string cut to at most `max` bytes of UTF-8, never inside a character.
/**
 * @param {string} text
 * @param {number} max
 * @returns {string}
 */
function cutUtf8(text, max) {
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


/**
 * @param {any} value
 * @returns {boolean}
 */
function isBlob(value) {
  return 'undefined' !== typeof Blob && value instanceof Blob
}


/**
 * @param {any} value
 * @returns {boolean}
 */
function isBytes(value) {
  return value instanceof ArrayBuffer || ArrayBuffer.isView(value)
}


/**
 * @param {any} value
 * @returns {Uint8Array}
 */
function toBytes(value) {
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
  /**
   * @param {any} data
   * @param {SourceOptions} [opts]
   * @returns {BinarySource}
   */
  bytes(data, opts = {}) {
    if (isBlob(data)) {
      const named = 'string' === typeof data.name ? data.name : undefined
      return new BinarySource(data, {
        name: opts.name ?? named,
        type: opts.type ?? (data.type || undefined),
      })
    }
    return new BinarySource(toBytes(data), opts)
  },
}


/**
 * @param {any} value
 * @returns {boolean}
 */
function isSource(value) {
  return value instanceof BinarySourceBase || isBlob(value)
}


// What a write was handed, as a source. Undefined for what is none, such as
// a bare stream.
/**
 * @param {any} value
 * @returns {BinarySourceBase | undefined}
 */
function asSource(value) {
  return value instanceof BinarySourceBase ? value :
    isBlob(value) || isBytes(value) || 'string' === typeof value ? binary.bytes(value) : undefined
}


// A source read from memory: core sends its bytes or Blob as they are.
/**
 * @param {any} value
 * @returns {boolean}
 */
function inMemory(value) {
  return value instanceof BinarySource || isBlob(value)
}


// A client's source constructors, the file at a link, and the end of an upload
// session. Those beyond bytes belong to a plugin of the binary feature,
// reached through the client while it is active.
/**
 * @param {any} client
 * @returns {{ bytes: (data: any, opts?: SourceOptions) => BinarySource,
 *   stream: (stream: any, opts?: SourceOptions) => BinarySourceBase,
 *   path: (path: string, opts?: SourceOptions) => BinarySourceBase,
 *   link: (url: string, opts?: FarOptions) => BinaryFar,
 *   abort: (token: Record<string, any>, ctrl?: any) => Promise<void> }}
 */
function makeBinary(client) {
  /**
   * @param {string} plugin
   * @param {string} kind
   * @param {any[]} args
   * @returns {any}
   */
  const make = (plugin, kind, args) => {
    const source = client._binary?.source?.(kind)
    if ('function' !== typeof source) {
      throw client._rootctx.error('binary_feature_inactive', 'client.binary.' + kind +
        '() needs the binary feature\'s ' + plugin + ', which this SDK does not have active.')
    }
    return source(client._rootctx, ...args)
  }
  return {
    bytes: binary.bytes,
    stream: (stream, opts) => make('stream plugin', 'stream', [stream, opts]),
    path: (path, opts) => make('fs plugin', 'path', [path, opts]),
    link: (url, opts) => make('indirect plugin', 'link', [url, opts]),
    abort: async (token, ctrl) => make('indirect plugin', 'abort', [token, ctrl]),
  }
}


// A body that streams from its sources, read part by part per attempt. Only
// a source of the binary feature's plugins makes one.
class BodyPlan {
  /** @type {(BinarySourceBase | Uint8Array)[]} */
  parts
  /** @type {string | undefined} */
  type
  // What a source threw while the transport read it, which the transport
  // reports as its own failure.
  /** @type {any} */
  failure
  /** @type {Set<AsyncIterator<any>>} */
  #open = new Set()
  // The attempt whose reads count: one that lands after its request is over
  // changes nothing.
  #attempt = 0

  /**
   * @param {(BinarySourceBase | Uint8Array)[]} parts
   * @param {string} [type]
   */
  constructor(parts, type) {
    this.parts = parts
    this.type = type
  }

  /** @returns {number | undefined} */
  get size() {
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

  /** @returns {boolean} */
  get replayable() {
    return this.parts.every((part) => !(part instanceof BinarySourceBase) || part.replayable)
  }

  // Counts the bytes of its sources, not those of a form around them.
  /**
   * @param {Context} ctx
   * @returns {ReadableStream<Uint8Array>}
   */
  open(ctx) {
    const plan = this
    const parts = this.parts
    const attempt = ++this.#attempt
    const transfer = ctx.transfer
    let at = 0
    /** @type {AsyncIterator<any> | undefined} */
    let reader = undefined
    if (null != transfer) {
      transfer.attempt = (transfer.attempt || 0) + 1
      transfer.count = 0
    }
    const count = (/** @type {Uint8Array} */ chunk) => {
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
    /** @returns {Promise<Uint8Array | undefined>} */
    const next = async () => {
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
          const opened = part.open(ctx)[Symbol.asyncIterator]()
          reader = opened
          plan.#open.add(opened)
        }
        else if (0 < part.byteLength) {
          return part
        }
      }
    }
    return new ReadableStream({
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
        catch (err) {
          if (attempt === plan.#attempt) {
            plan.failure = err
          }
          throw err
        }
      },
      async cancel() {
        await reader?.return?.(undefined)
      },
    })
  }

  // A request that declares no bytes is whole with its headers, so what its
  // sources give is seen before they go.
  /**
   * @param {any} fetchdef
   * @returns {Promise<void>}
   */
  async checkEmpty(fetchdef) {
    if (0 === this.size) {
      fetchdef.body = await readStreamWithin(fetchdef.body, 0, fetchdef.signal)
    }
  }

  // A request that ended before its body was read whole lets its sources go:
  // a caller's stream is cancelled, a file closed.
  /** @returns {Promise<void>} */
  async release() {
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
      if (part instanceof BinarySourceBase) {
        await part.release()
      }
    }
  }

  /** @returns {Record<string, any>} */
  toJSON() {
    /** @type {Record<string, any>} */
    const desc = { binary$: 'stream' }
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
/**
 * @param {any} value
 * @param {string} path
 * @param {number} depth
 * @param {Set<any>} seen
 * @returns {string | undefined}
 */
function sourceAt(value, path, depth, seen) {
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
/**
 * @param {any} value
 * @returns {string | undefined}
 */
function sourceIn(value) {
  return sourceAt(value, '', 0, new Set())
}


// The data keys whose values are file content: a multipart or form body's
// binary fields, and the whole of a raw body.
/**
 * @param {Point | undefined} point
 * @returns {string[]}
 */
function binaryNames(point) {
  const body = point?.body
  if ('raw' === body?.kind) {
    return [RAW_BODY]
  }
  if ('multipart' === body?.kind || 'form' === body?.kind) {
    return (Array.isArray(body.fields) ? body.fields : [])
      .filter((/** @type {any} */ field) => true === field?.binary && 'string' === typeof field.name)
      .map((/** @type {any} */ field) => field.name)
  }
  return []
}


// Moves the values of binary fields out of the request data, before a hook,
// a transform, validation or clean reads it. A source anywhere else is refused.
/**
 * @param {Context} ctx
 * @returns {Error | undefined}
 */
function liftSources(ctx) {
  if (null != ctx.sources) {
    return undefined
  }

  const names = binaryNames(ctx.point)
  /** @type {Record<string, any>} */
  const lifted = {}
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
/**
 * @param {Context} ctx
 * @returns {Error | undefined}
 */
function bytesRefused(ctx) {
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


// A plain value as the text of a form pair or a multipart part.
/**
 * @param {any} value
 * @returns {string}
 */
function itemText(value) {
  return 'string' === typeof value ? value :
    'number' === typeof value || 'boolean' === typeof value || 'bigint' === typeof value ?
      String(value) : JSON.stringify(value)
}


// Whether a value is a list or a map, and not bytes, a file or a stream.
/**
 * @param {any} value
 * @returns {boolean}
 */
function holdsItems(value) {
  return null != value && 'object' === typeof value && !isRawValue(value) && !isSource(value)
}


// A value as the pairs that brackets send: a map's under each name, a list's
// under [] where every item is plain, else under its position. A null sends
// nothing, nor does a function, which a body leaves out.
/**
 * @param {string} name
 * @param {any} value
 * @returns {[string, any][]}
 */
function deepPairs(name, value) {
  if (null == value || 'function' === typeof value || 'symbol' === typeof value) {
    return []
  }
  if (!holdsItems(value)) {
    return [[name, value]]
  }
  if (Array.isArray(value)) {
    const nested = value.some(holdsItems)
    return value.flatMap((item, at) => deepPairs(name + '[' + (nested ? at : '') + ']', item))
  }
  return Object.keys(value).flatMap((key) => deepPairs(name + '[' + key + ']', value[key]))
}


// The names of the body's fields that send a list or a map in brackets.
/**
 * @param {Point | undefined} point
 * @returns {string[]}
 */
function deepNames(point) {
  const fields = point?.body?.fields
  return (Array.isArray(fields) ? fields : [])
    .filter((/** @type {any} */ field) => 'deepObject' === field?.style)
    .map((/** @type {any} */ field) => field.name)
}


// The values a form or multipart body carries, in wire order: the fields the
// model declares, in its order, then any other key of the data, in code point
// order. An array repeats its field per item, or is one value joined by the
// field's `join`; an absent or null value sends nothing.
/**
 * @param {Record<string, any> | undefined} body
 * @param {any} data
 * @param {Record<string, any>} lifted
 * @returns {BodyItem[]}
 */
function bodyItems(body, data, lifted) {
  /** @type {any[]} */
  const fields = (Array.isArray(body?.fields) ? body.fields : [])
    .filter((field) => 'string' === typeof field?.name)
  const declared = fields.map((field) => field.name)
  const plain = null != data && 'object' === typeof data && !Array.isArray(data) ? data : {}
  const has = (/** @type {any} */ map, /** @type {string} */ key) => Object.prototype.hasOwnProperty.call(map, key)

  const names = [
    ...declared.filter((name) => has(plain, name) || has(lifted, name)),
    ...Object.keys(plain).filter((key) => !declared.includes(key)).sort(),
  ]

  const items = []
  for (const name of names) {
    const field = fields.find((f) => name === f.name) || { name }
    const value = has(lifted, name) ? lifted[name] : plain[name]
    const file = true === field.binary
    if ('deepObject' === field.style) {
      deepPairs(name, value).forEach(([key, item]) => items.push({ name: key, field, value: item, binary: file }))
    }
    else if (null == value) {
      continue
    }
    else if (Array.isArray(value)) {
      const present = value.filter((item) => null != item)
      if (!file && 'string' === typeof field.join) {
        items.push({ name, field, value: present.map(itemText).join(field.join), binary: file })
      }
      else {
        present.forEach((item) => items.push({ name, field, value: item, binary: file }))
      }
    }
    else {
      items.push({ name, field, value, binary: file })
    }
  }
  return items
}


module.exports = {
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