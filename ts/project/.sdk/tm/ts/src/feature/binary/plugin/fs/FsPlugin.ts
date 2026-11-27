import { promises as Fsp, statSync } from 'node:fs'
import Path from 'node:path'

import type { Context } from '../../../../types'

import { BinarySourceBase } from '../../../../utility/BinaryUtility'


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

  async *open(ctx: Context): AsyncIterable<Uint8Array> {
    const changed = () => ctx.error('binary_source_refused', 'The file given to binary.path() ' +
      'changed size since it was named.')
    const file = await Fsp.open(this.#path, 'r')
    try {
      if ((await file.stat()).size !== this.#size) {
        throw changed()
      }
      let left = this.#size
      while (0 < left) {
        const buf = new Uint8Array(Math.min(CHUNK, left))
        const { bytesRead } = await file.read(buf, 0, buf.length, null)
        if (0 === bytesRead) {
          throw changed()
        }
        left -= bytesRead
        yield buf.subarray(0, bytesRead)
      }
    }
    finally {
      await file.close()
    }
  }
}


function code(err: any): string {
  return String(err?.code || '')
}


// The caller's destination, checked before any request: a link or a
// directory there is refused, and an existing file is kept unless overwrite.
async function target(ctx: Context, path: any, opts?: any): Promise<string> {
  if ('string' !== typeof path || '' === path) {
    throw ctx.error('binary_path_refused', 'save() takes the path of the file to write.')
  }
  const file = Path.resolve(path)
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
  return Path.join(Path.dirname(file), '.' + Path.basename(file) + '.' +
    Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('') + '.part')
}


// A temporary file beside the destination, owner-only and created afresh,
// moved into place whole or removed.
async function sink(ctx: Context, file: string, opts?: any) {
  const part = partName(file)
  const handle = await Fsp.open(part, 'wx', 0o600)
  let open = true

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
      return Fsp.rename(part, file)
    }
    try {
      await Fsp.link(part, file)
    }
    catch (err) {
      if ('EEXIST' === code(err)) {
        throw ctx.error('binary_exists', 'The destination exists; pass overwrite: true to replace it.')
      }
      if (!NO_LINK.includes(code(err))) {
        throw err
      }
      if (null != await Fsp.lstat(file).catch(() => undefined)) {
        throw ctx.error('binary_exists', 'The destination exists; pass overwrite: true to replace it.')
      }
      return Fsp.rename(part, file)
    }
    await Fsp.unlink(part)
  }

  return {
    write: async (chunk: Uint8Array) => {
      let at = 0
      while (at < chunk.byteLength) {
        const { bytesWritten } = await handle.write(chunk, at, chunk.byteLength - at)
        at += bytesWritten
      }
    },
    commit: async () => {
      await handle.sync()
      await close()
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
  directory,
  inside,
  sink,
}


export {
  BinaryPathSource,
  binaryFs,
}
