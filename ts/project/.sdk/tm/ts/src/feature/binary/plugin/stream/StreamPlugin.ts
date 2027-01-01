import type { Context } from '../../../../types'

import { BinarySourceBase, toBytes } from '../../../../utility/BinaryUtility'
import { isStream } from '../../../../utility/MediaUtility'


type StreamOptions = {
  name?: string
  type?: string
  size?: number
}


// Content read as it is sent, once: a ReadableStream or any async iterable
// of bytes or strings. It is never buffered to be sent again.
class BinaryStreamSource extends BinarySourceBase {
  readonly kind = 'stream'
  #stream: any
  #size?: number
  #spent = false

  constructor(ctx: Context, stream: any, opts: StreamOptions = {}) {
    super(opts)
    if (!isStream(stream)) {
      throw ctx.error('binary_source_refused', 'binary.stream() takes a ReadableStream or ' +
        'an async iterable.')
    }
    if (null != opts.size && !(Number.isSafeInteger(opts.size) && 0 <= opts.size)) {
      throw ctx.error('binary_source_refused', 'The size given to binary.stream() is not ' +
        'a whole number of bytes.')
    }
    this.#stream = stream
    this.#size = opts.size
  }

  get size(): number | undefined {
    return this.#size
  }

  get replayable(): boolean {
    return false
  }

  get spent(): boolean {
    return this.#spent
  }

  open(ctx: Context): AsyncIterable<Uint8Array> {
    return this.openAt(ctx, 0)
  }

  // From an offset, the bytes before it are read and dropped: a stream
  // cannot seek, and is read once either way.
  async *openAt(ctx: Context, offset: number): AsyncIterable<Uint8Array> {
    if (this.#spent) {
      throw ctx.error('binary_source_spent', 'A stream source is read once, and this one ' +
        'has been: build a new one to send it again.')
    }
    this.#spent = true
    let count = 0
    let last: Uint8Array | undefined
    for await (const chunk of chunksOf(ctx, this.#stream)) {
      count += chunk.byteLength
      if (null != this.#size && this.#size < count) {
        throw ctx.error('binary_source_refused', 'A stream source gave more than the ' +
          this.#size + ' bytes it declared.')
      }
      const skip = Math.max(0, offset - (count - chunk.byteLength))
      if (skip < chunk.byteLength) {
        const rest = 0 === skip ? chunk : chunk.subarray(skip)
        // A request is whole with the bytes declared, so the last go once the source has ended.
        if (count === this.#size) {
          last = rest
        }
        else {
          yield rest
        }
      }
    }
    if (null != this.#size && count !== this.#size) {
      throw ctx.error('binary_source_refused', 'A stream source gave ' + count + ' of the ' +
        this.#size + ' bytes it declared.')
    }
    if (null != last) {
      yield last
    }
  }

  // A request that never read this source still lets the caller's go.
  async release(): Promise<void> {
    if (this.#spent) {
      return
    }
    this.#spent = true
    try {
      if ('function' === typeof this.#stream.getReader) {
        if (!this.#stream.locked) {
          await this.#stream.cancel()
        }
      }
      else {
        await this.#stream[Symbol.asyncIterator]?.().return?.()
      }
    }
    catch (_e) { }
  }
}


// The caller's chunks; a stream left before its end is cancelled, and its
// own failure is the SDK's error, never its text, which may name a path.
async function* chunksOf(ctx: Context, stream: any): AsyncGenerator<Uint8Array> {
  const reader = 'undefined' !== typeof ReadableStream && stream instanceof ReadableStream ?
    stream.getReader() : undefined
  const iterator = null == reader ? stream[Symbol.asyncIterator]() : undefined
  let ended = false
  try {
    for (; ;) {
      let next: IteratorResult<any>
      try {
        next = null != reader ? await reader.read() : await iterator.next()
      }
      catch (err: any) {
        ended = true
        const e = ctx.error('binary_source_refused', 'The stream source failed while it was ' +
          'sent (' + (err?.code || err?.name || 'Error') + ').')
        Object.defineProperty(e, 'cause', { value: err, writable: true, configurable: true })
        throw e
      }
      if (next.done) {
        ended = true
        return
      }
      // A copy: a source may fill one buffer again for each piece, and fetch reads ahead.
      yield new Uint8Array(toBytes(next.value))
    }
  }
  finally {
    if (!ended) {
      await (null != reader ? reader.cancel() : iterator.return?.())?.catch?.(() => undefined)
    }
    reader?.releaseLock()
  }
}


// A download as it arrives, one chunk in memory. Its last read verifies the
// length and the digest; it does not resume.
class BinaryReadStream implements AsyncIterable<Uint8Array> {
  #chunks: AsyncGenerator<Uint8Array>
  #transfer: Record<string, any>
  #taken = false

  constructor(chunks: AsyncGenerator<Uint8Array>, transfer: Record<string, any>) {
    this.#chunks = chunks
    this.#transfer = transfer
  }

  get info(): Record<string, any> | undefined {
    return this.#transfer.info
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<Uint8Array> {
    if (this.#taken) {
      return
    }
    this.#taken = true
    for await (const chunk of this.#chunks) {
      yield chunk
    }
    this.#transfer.tick(true)
  }

  async cancel(): Promise<void> {
    this.#taken = true
    await this.#chunks.return(undefined)
    // A generator never started runs no cleanup: the response is let go here.
    await this.#transfer.release?.()
  }
}


// Where pipe() writes: a WritableStream, or a function called per chunk.
// A WritableStream is the caller's again once pipe() settles.
function sink(ctx: Context, target: any) {
  if ('undefined' !== typeof WritableStream && target instanceof WritableStream) {
    const writer = target.getWriter()
    return {
      write: (chunk: Uint8Array) => writer.write(chunk),
      commit: () => writer.close(),
      abort: () => writer.abort().catch(() => undefined),
      release: () => writer.releaseLock(),
    }
  }
  if ('function' === typeof target) {
    return {
      write: (chunk: Uint8Array) => target(chunk),
      commit: () => undefined,
      abort: () => undefined,
    }
  }
  throw ctx.error('binary_sink_required', 'pipe() takes a WritableStream or a function.')
}


const binaryStream = {
  name: 'stream',
  source: (ctx: Context, stream: any, opts?: StreamOptions) =>
    new BinaryStreamSource(ctx, stream, opts),
  readable: (chunks: AsyncGenerator<Uint8Array>, transfer: Record<string, any>) =>
    new BinaryReadStream(chunks, transfer),
  sink,
}


export {
  BinaryReadStream,
  BinaryStreamSource,
  binaryStream,
}
