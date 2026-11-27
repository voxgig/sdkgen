

const { BinarySourceBase, toBytes } = require('../../../../utility/BinaryUtility')
const { isStream } = require('../../../../utility/MediaUtility')


// Content read as it is sent, once: a ReadableStream or any async iterable
// of bytes or strings. It is never buffered to be sent again.
class BinaryStreamSource extends BinarySourceBase {
  kind = 'stream'
  #stream
  #size
  #spent = false

  constructor(ctx, stream, opts = {}) {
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

  get size() {
    return this.#size
  }

  get replayable() {
    return false
  }

  get spent() {
    return this.#spent
  }

  open(ctx) {
    return this.openAt(ctx, 0)
  }

  // From an offset, the bytes before it are read and dropped: a stream
  // cannot seek, and is read once either way.
  async *openAt(ctx, offset) {
    if (this.#spent) {
      throw ctx.error('binary_source_spent', 'A stream source is read once, and this one ' +
        'has been: build a new one to send it again.')
    }
    this.#spent = true
    let count = 0
    for await (const chunk of chunksOf(this.#stream)) {
      count += chunk.byteLength
      if (null != this.#size && this.#size < count) {
        throw ctx.error('binary_source_refused', 'A stream source gave more than the ' +
          this.#size + ' bytes it declared.')
      }
      const skip = Math.max(0, offset - (count - chunk.byteLength))
      if (skip < chunk.byteLength) {
        yield 0 === skip ? chunk : chunk.subarray(skip)
      }
    }
    if (null != this.#size && count !== this.#size) {
      throw ctx.error('binary_source_refused', 'A stream source gave ' + count + ' of the ' +
        this.#size + ' bytes it declared.')
    }
  }
}


async function* chunksOf(stream) {
  if ('undefined' !== typeof ReadableStream && stream instanceof ReadableStream) {
    const reader = stream.getReader()
    try {
      for (; ;) {
        const { done, value } = await reader.read()
        if (done) {
          return
        }
        yield toBytes(value)
      }
    }
    finally {
      reader.releaseLock()
    }
  }
  for await (const chunk of stream) {
    yield toBytes(chunk)
  }
}


// A download as it arrives, one chunk in memory. Its last read verifies the
// length and the digest; it does not resume.
class BinaryReadStream  {
  #chunks
  #transfer
  #taken = false

  constructor(chunks, transfer) {
    this.#chunks = chunks
    this.#transfer = transfer
  }

  get info() {
    return this.#transfer.info
  }

  async *[Symbol.asyncIterator]() {
    if (this.#taken) {
      return
    }
    this.#taken = true
    for await (const chunk of this.#chunks) {
      yield chunk
    }
    this.#transfer.tick(true)
  }

  async cancel() {
    this.#taken = true
    await this.#chunks.return(undefined)
  }
}


// Where pipe() writes: a WritableStream, or a function called per chunk.
function sink(ctx, target) {
  if ('undefined' !== typeof WritableStream && target instanceof WritableStream) {
    const writer = target.getWriter()
    return {
      write: (chunk) => writer.write(chunk),
      commit: () => writer.close(),
      abort: () => writer.abort().catch(() => undefined),
    }
  }
  if ('function' === typeof target) {
    return {
      write: (chunk) => target(chunk),
      commit: () => undefined,
      abort: () => undefined,
    }
  }
  throw ctx.error('binary_sink_required', 'pipe() takes a WritableStream or a function.')
}


const binaryStream = {
  name: 'stream',
  source: (ctx, stream, opts) =>
    new BinaryStreamSource(ctx, stream, opts),
  readable: (chunks, transfer) =>
    new BinaryReadStream(chunks, transfer),
  sink,
}


module.exports = {
  BinaryReadStream,
  BinaryStreamSource,
  binaryStream,
}