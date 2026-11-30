import { promises as Fsp, statSync } from 'node:fs'
import Path from 'node:path'

import type { Context } from '../../../../types'

import { BinarySourceBase, cutUtf8 } from '../../../../utility/BinaryUtility'


const CHUNK = 65536

// Where a hard link cannot be made: the rename fallback.
const NO_LINK = ['EPERM', 'ENOTSUP', 'EOPNOTSUPP', 'EXDEV', 'ENOSYS', 'EACCES']


type PathOptions = {
  name?: string
  type?: string
}


// A local file the caller named in their own code. The only reader of a
// path in the SDK: a string anywhere else is content.
class BinaryPathSource extends BinarySourceBase {
  readonly kind = 'path'
  #path: string
  #size: number

  constructor(ctx: Context, path: any, opts: PathOptions = {}) {
    super({ name: opts.name ?? ('string' === typeof path ? Path.basename(path) : undefined),
      type: opts.type })
    if ('string' !== typeof path || '' === path) {
      throw ctx.error('binary_source_refused', 'binary.path() takes the path of a file.')
    }
    let stat: any
    try {
      stat = statSync(path)
    }
    catch (_e) {
      throw ctx.error('binary_source_refused', 'The file given to binary.path() cannot be read.')
    }
    if (!stat.isFile()) {
      throw ctx.error('binary_source_refused', 'The path given to binary.path() is not a file.')
    }
    this.#path = path
    this.#size = stat.size
  }

  get size(): number {
    return this.#size
  }

  get replayable(): boolean {
    return true
  }

  open(ctx: Context): AsyncIterable<Uint8Array> {
    return this.openAt(ctx, 0)
  }

  async *openAt(ctx: Context, offset: number): AsyncIterable<Uint8Array> {
    const changed = () => ctx.error('binary_source_refused', 'The file given to binary.path() ' +
      'changed size since it was named.')
    let file: any
    try {
      file = await Fsp.open(this.#path, 'r')
    }
    catch (err) {
      throw failed(ctx, 'binary_source_refused', 'The file given to binary.path() cannot be opened', err)
    }
    try {
      if ((await file.stat()).size !== this.#size) {
        throw changed()
      }
      let at = offset
      let left = this.#size - offset
      while (0 < left) {
        const buf = new Uint8Array(Math.min(CHUNK, left))
        const { bytesRead } = await file.read(buf, 0, buf.length, at).catch((err: any) => {
          throw failed(ctx, 'binary_source_refused', 'The file given to binary.path() cannot be read', err)
        })
        at += bytesRead
        if (0 === bytesRead) {
          throw changed()
        }
        left -= bytesRead
        yield buf.subarray(0, bytesRead)
      }
    }
    finally {
      await file.close().catch(() => undefined)
    }
  }
}


function code(err: any): string {
  return String(err?.code || '')
}


// A file system failure as the SDK's own error, named by its errno alone:
// a platform message holds the path. The cause is kept, unserialised.
function failed(ctx: Context, sdkcode: string, what: string, err: any): Error {
  const e = ctx.error(sdkcode, what + ' (' + (code(err) || err?.name || 'Error') + ').')
  Object.defineProperty(e, 'cause', { value: err, writable: true, configurable: true })
  return e
}


// The caller's destination, checked before any request: a link or a
// directory there is refused, and an existing file is kept unless overwrite.
async function target(ctx: Context, path: any, opts?: any): Promise<string> {
  if ('string' !== typeof path || '' === path) {
    throw ctx.error('binary_path_refused', 'save() takes the path of the file to write.')
  }
  const file = Path.resolve(path)
  const parent = await Fsp.stat(Path.dirname(file)).catch((err: any) => {
    throw failed(ctx, 'binary_path_refused', 'The destination\'s directory cannot be used', err)
  })
  if (!parent.isDirectory()) {
    throw ctx.error('binary_path_refused', 'The destination\'s directory is not a directory.')
  }
  let stat: any
  try {
    stat = await Fsp.lstat(file)
  }
  catch (err) {
    if ('ENOENT' === code(err)) {
      return file
    }
    throw ctx.error('binary_path_refused', 'The destination cannot be inspected (' + code(err) + ').')
  }
  if (stat.isSymbolicLink() || !stat.isFile()) {
    throw ctx.error('binary_path_refused', 'The destination is a ' +
      (stat.isSymbolicLink() ? 'link' : stat.isDirectory() ? 'directory' : 'special file') +
      ', which a download never writes through.')
  }
  if (true !== opts?.overwrite) {
    throw ctx.error('binary_exists', 'The destination exists; pass overwrite: true to replace it.')
  }
  return file
}


async function directory(ctx: Context, dir: any): Promise<string> {
  try {
    const real = await Fsp.realpath(String(dir))
    if ((await Fsp.stat(real)).isDirectory()) {
      return real
    }
  }
  catch (_e) { }
  throw ctx.error('binary_path_refused', 'saveInto() takes an existing directory.')
}


// A name joined to the directory, which the result must stay inside.
function inside(ctx: Context, dir: string, name: string): string {
  const file = Path.resolve(dir, name)
  const rel = Path.relative(dir, file)
  if ('' === rel || rel.startsWith('..') || Path.isAbsolute(rel) || rel.includes(Path.sep)) {
    throw ctx.error('binary_path_refused', 'The file name does not stay inside the directory.')
  }
  return file
}


function partName(file: string): string {
  const bytes = new Uint8Array(8)
  globalThis.crypto.getRandomValues(bytes)
  return Path.join(Path.dirname(file), '.' + cutUtf8(Path.basename(file), 232) + '.' +
    Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('') + '.part')
}


// The partial a resume token names, beside the destination: a regular file
// of this SDK's own partial name, never a link.
const PART_NAME = /^\.[^/\\]+\.[0-9a-f]{16}\.part$/

async function resumePart(ctx: Context, file: string, name: any): Promise<{ part: string, size: number }> {
  const refused = () => ctx.error('binary_resume_invalid', 'The resume token names no partial ' +
    'file of this download beside its destination.')
  if ('string' !== typeof name || !PART_NAME.test(name)) {
    throw refused()
  }
  const part = Path.join(Path.dirname(file), name)
  const stat = await Fsp.lstat(part).catch(() => undefined)
  if (null == stat || stat.isSymbolicLink() || !stat.isFile()) {
    throw refused()
  }
  return { part, size: stat.size }
}


// A temporary file beside the destination, owner-only and created afresh,
// or a partial a resume names, moved into place whole or removed, or kept
// for a later resume.
async function sink(ctx: Context, file: string, opts?: any, resume?: { part?: string }) {
  const found = null == resume?.part ? undefined : await resumePart(ctx, file, resume.part)
  const part = found?.part ?? partName(file)
  const handle = await Fsp.open(part, null == found ? 'wx' : 'r+', 0o600).catch((err: any) => {
    throw failed(ctx, 'binary_path_refused', 'The partial file cannot be created', err)
  })
  let open = true
  let position = found?.size ?? 0

  const close = async () => {
    if (open) {
      open = false
      await handle.close()
    }
  }

  const place = async () => {
    if (true === opts?.overwrite) {
      const stat = await Fsp.lstat(file).catch(() => undefined)
      if (null != stat && (stat.isSymbolicLink() || !stat.isFile())) {
        throw ctx.error('binary_path_refused', 'The destination became a link or a directory.')
      }
      return Fsp.rename(part, file).catch((err: any) => { throw placing(err) })
    }
    try {
      await Fsp.link(part, file)
    }
    catch (err) {
      if ('EEXIST' === code(err)) {
        throw ctx.error('binary_exists', 'The destination exists; pass overwrite: true to replace it.')
      }
      if (!NO_LINK.includes(code(err))) {
        throw placing(err)
      }
      if (null != await Fsp.lstat(file).catch(() => undefined)) {
        throw ctx.error('binary_exists', 'The destination exists; pass overwrite: true to replace it.')
      }
      return Fsp.rename(part, file).catch((e: any) => { throw placing(e) })
    }
    await Fsp.unlink(part).catch(() => undefined)
  }

  const placing = (err: any) => failed(ctx, 'binary_path_refused',
    'The download cannot be moved into place', err)
  const writing = (err: any) => failed(ctx, 'binary_path_refused',
    'The download cannot be written', err)

  return {
    part: Path.basename(part),
    size: () => position,
    write: async (chunk: Uint8Array) => {
      let at = 0
      while (at < chunk.byteLength) {
        const { bytesWritten } = await handle.write(chunk, at, chunk.byteLength - at, position)
          .catch((err: any) => { throw writing(err) })
        at += bytesWritten
        position += bytesWritten
      }
    },
    truncate: async () => {
      await handle.truncate(0)
      position = 0
    },
    // The partial's bytes so far, for a digest carried over from a token.
    read: async function* (): AsyncGenerator<Uint8Array> {
      let at = 0
      while (at < position) {
        const buf = new Uint8Array(Math.min(CHUNK, position - at))
        const { bytesRead } = await handle.read(buf, 0, buf.length, at)
        if (0 === bytesRead) {
          return
        }
        at += bytesRead
        yield buf.subarray(0, bytesRead)
      }
    },
    keep: async () => {
      await handle.sync().catch(() => undefined)
      await close().catch(() => undefined)
    },
    commit: async () => {
      await handle.sync().catch((err: any) => { throw writing(err) })
      await close().catch((err: any) => { throw writing(err) })
      await place()
    },
    abort: async () => {
      await close().catch(() => undefined)
      await Fsp.unlink(part).catch(() => undefined)
    },
  }
}


const binaryFs = {
  name: 'fs',
  source: (ctx: Context, path: any, opts?: PathOptions) => new BinaryPathSource(ctx, path, opts),
  target,
  resumePart,
  directory,
  inside,
  sink,
}


export {
  BinaryPathSource,
  binaryFs,
}
