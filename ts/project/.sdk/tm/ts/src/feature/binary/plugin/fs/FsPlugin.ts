import { createHash } from 'node:crypto'
import { constants as FS, promises as Fsp, statSync } from 'node:fs'
import Path from 'node:path'

import type { Context } from '../../../../types'

import { BinarySourceBase, cutUtf8 } from '../../../../utility/BinaryUtility'


const CHUNK = 65536

// Where a hard link cannot be made: the rename fallback.
const NO_LINK = ['EPERM', 'ENOTSUP', 'EOPNOTSUPP', 'EXDEV', 'ENOSYS', 'EACCES']

// Windows has neither flag: there a partial's content hash, and a source's
// size, are what bind the file.
const NOFOLLOW = FS.O_NOFOLLOW ?? 0
const NONBLOCK = FS.O_NONBLOCK ?? 0


// From a bigint stat: a 64-bit file ID (NTFS) loses its low bits as a number,
// so different files can share one.
type FileId = { dev: bigint, ino: bigint }


// Where the platform reports no inode, any file is the same one.
function sameFile(a: FileId, b: FileId): boolean {
  return 0n === a.ino || 0n === b.ino || (a.dev === b.dev && a.ino === b.ino)
}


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
  #id: FileId

  constructor(ctx: Context, path: any, opts: PathOptions = {}) {
    super({ name: opts.name ?? ('string' === typeof path ? Path.basename(path) : undefined),
      type: opts.type })
    if ('string' !== typeof path || '' === path) {
      throw ctx.error('binary_source_refused', 'binary.path() takes the path of a file.')
    }
    let stat: any
    try {
      stat = statSync(path, { bigint: true })
    }
    catch (_e) {
      throw ctx.error('binary_source_refused', 'The file given to binary.path() cannot be read.')
    }
    if (!stat.isFile()) {
      throw ctx.error('binary_source_refused', 'The path given to binary.path() is not a file.')
    }
    this.#path = path
    this.#size = Number(stat.size)
    this.#id = { dev: stat.dev, ino: stat.ino }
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
      file = await Fsp.open(this.#path, FS.O_RDONLY | NONBLOCK)
    }
    catch (err) {
      throw failed(ctx, 'binary_source_refused', 'The file given to binary.path() cannot be opened', err)
    }
    try {
      const stat = await file.stat({ bigint: true })
      if (!stat.isFile() || !sameFile(stat, this.#id)) {
        throw ctx.error('binary_source_refused', 'The path given to binary.path() is no longer ' +
          'the file it named.')
      }
      if (Number(stat.size) !== this.#size) {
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
  // Refused here and not by the platform: Windows reports a name it cannot
  // hold as a file that is not there.
  const base = Path.basename(file)
  if (255 < ('win32' === process.platform ? base.length : Buffer.byteLength(base))) {
    throw ctx.error('binary_path_refused', 'The destination cannot be inspected (ENAMETOOLONG).')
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


// The start of every partial of a destination, so a token's partial belongs
// to one destination.
function partPrefix(file: string): string {
  return '.' + cutUtf8(Path.basename(file), 232) + '.'
}


function partName(file: string): string {
  const bytes = new Uint8Array(8)
  globalThis.crypto.getRandomValues(bytes)
  return Path.join(Path.dirname(file), partPrefix(file) +
    Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('') + '.part')
}


function closer(handle: any): () => Promise<void> {
  let open = true
  return async () => {
    if (open) {
      open = false
      await handle.close()
    }
  }
}


// What follows a destination's prefix in the name of its partial.
const PART_TAIL = /^[0-9a-f]{16}\.part$/

type Kept = {
  part: string
  handle: any
  id: FileId
  size: number
  hash: any
  close: () => Promise<void>
}


// The partial a resume token names, opened before any request and checked
// on the open handle: this destination's own, never through a link, a
// regular file with one name, of the process's user, holding exactly the
// bytes the token binds. Everything after uses the handle.
async function resumePart(ctx: Context, file: string,
  token: { part: any, offset: number, sha256: string }): Promise<Kept> {
  const refused = (why: string) => ctx.error('binary_resume_invalid', 'The resume token does ' +
    'not fit this download: ' + why + '.')
  const name = token.part
  const prefix = partPrefix(file)
  if ('string' !== typeof name || !name.startsWith(prefix) ||
    !PART_TAIL.test(name.slice(prefix.length))) {
    throw refused('it names no partial file of this destination')
  }
  const part = Path.join(Path.dirname(file), name)
  const handle = await Fsp.open(part, FS.O_RDWR | NOFOLLOW).catch((err: any) => {
    throw refused('its partial file cannot be opened (' + (code(err) || 'Error') + ')')
  })
  const close = closer(handle)
  try {
    const stat = await handle.stat({ bigint: true })
    const uid = process.getuid?.()
    if (!stat.isFile() || 1n !== stat.nlink || (null != uid && BigInt(uid) !== stat.uid)) {
      throw refused('its partial file is not a file of this download alone')
    }
    // Where the open cannot refuse a link, the name is held to the file
    // that was opened.
    const named = await Fsp.lstat(part, { bigint: true }).catch(() => undefined)
    if (null == named || named.isSymbolicLink() || !sameFile(named, stat)) {
      throw refused('its partial file is not a file of this download alone')
    }
    const size = Number(stat.size)
    if (size !== token.offset) {
      throw refused('its partial file holds ' + size + ' bytes, not ' + token.offset)
    }
    const hash = createHash('sha256')
    for (let at = 0; at < size;) {
      const buf = new Uint8Array(Math.min(CHUNK, size - at))
      const { bytesRead } = await handle.read(buf, 0, buf.length, at)
      if (0 === bytesRead) {
        break
      }
      hash.update(buf.subarray(0, bytesRead))
      at += bytesRead
    }
    if (hash.copy().digest('base64') !== token.sha256) {
      throw refused('its partial file does not hold the bytes it was kept with')
    }
    return { part, handle, id: { dev: stat.dev, ino: stat.ino }, size, hash, close }
  }
  catch (err) {
    await close().catch(() => undefined)
    throw err
  }
}


// A temporary file beside the destination, owner-only and created afresh,
// or a kept partial already opened, moved into place whole or removed, or
// kept for a later resume. A running SHA-256 of what it holds binds a token.
async function sink(ctx: Context, file: string, opts?: any, kept?: Kept) {
  const part = kept?.part ?? partName(file)
  const handle = kept?.handle ?? await Fsp.open(part, 'wx', 0o600).catch((err: any) => {
    throw failed(ctx, 'binary_path_refused', 'The partial file cannot be created', err)
  })
  const close = kept?.close ?? closer(handle)
  let id: FileId
  try {
    id = kept?.id ?? await handle.stat({ bigint: true })
  }
  catch (err) {
    await close().catch(() => undefined)
    await Fsp.unlink(part).catch(() => undefined)
    throw failed(ctx, 'binary_path_refused', 'The partial file cannot be created', err)
  }
  let hash = kept?.hash ?? createHash('sha256')
  let position = kept?.size ?? 0

  // Only the file this sink wrote is ever moved into place or removed.
  const ours = async (path: string) => {
    const now = await Fsp.lstat(path, { bigint: true }).catch(() => undefined)
    return null != now && now.isFile() && sameFile(now, id)
  }
  const replaced = () => ctx.error(null == kept ? 'binary_path_refused' : 'binary_resume_invalid',
    'The partial file was replaced while it was written.')

  const place = async () => {
    if (!await ours(part)) {
      throw replaced()
    }
    await move()
    if (!await ours(file)) {
      await Fsp.unlink(file).catch(() => undefined)
      throw replaced()
    }
  }

  const move = async () => {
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
      const start = position
      let at = 0
      try {
        while (at < chunk.byteLength) {
          const { bytesWritten } = await handle.write(chunk, at, chunk.byteLength - at, position)
          at += bytesWritten
          position += bytesWritten
        }
      }
      catch (err) {
        // A chunk is kept whole or not at all; a partial that cannot be cut
        // back keeps the position of what it holds.
        if (start < position) {
          await handle.truncate(start).then(() => { position = start }, () => undefined)
        }
        throw writing(err)
      }
      hash.update(chunk)
    },
    truncate: async () => {
      await handle.truncate(0)
      position = 0
      hash = createHash('sha256')
    },
    sha256: (): string => hash.copy().digest('base64'),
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
      if (await ours(part)) {
        await Fsp.unlink(part).catch(() => undefined)
      }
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
