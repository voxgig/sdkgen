package KOTLINPACKAGE.feature.binary.plugin.fs

import java.io.IOException
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.FileAlreadyExistsException
import java.nio.file.FileSystemException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.nio.file.attribute.BasicFileAttributes
import java.nio.file.attribute.PosixFilePermissions
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.HexFormat

import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.BinaryFeature

private const val CHUNK = 65536

private val RANDOM = SecureRandom()

private fun pathOf(given: Any?): Path? = when {
  given is Path -> given
  given is String && given.isNotEmpty() -> Path.of(given)
  else -> null
}

private fun err(ctx: Context?, code: String, msg: String): SdkError =
  ctx?.makeError(code, msg) ?: SdkError(code, msg, null)

// A file's identity across a rename: its key where the platform gives one,
// else its creation time. Windows gives no key, and there a file that takes
// a name another just left inherits its creation time (tunneling), so
// without a key the last write is compared as well.
internal fun identity(stat: BasicFileAttributes): Any = stat.fileKey() ?: stat.creationTime()

internal fun unwritten(now: BasicFileAttributes, was: BasicFileAttributes): Boolean =
  now.fileKey() != null || now.lastModifiedTime() == was.lastModifiedTime()

// A file system failure as the SDK's own error, named by its class alone:
// a platform message holds the path, and a cause is printed with every
// stack trace, so none is kept.
internal fun failed(ctx: Context?, code: String, what: String, e: Throwable?): SdkError =
  err(ctx, code, what + " (" + (e?.javaClass?.simpleName ?: "Error") + ").")

/**
 * The binary feature's fs plugin: path sources, and the files save() and
 * saveInto() write. The only code in the SDK that opens a file.
 */
class FsPlugin : BinaryFeature.Files {

  override val name: String = "fs"

  // The platform's write and truncate a sink calls, replaced only by this
  // SDK's own tests.
  private var pwrite: (FileChannel, ByteBuffer, Long) -> Int =
    { channel, data, at -> channel.write(data, at) }

  private var ftruncate: (FileChannel, Long) -> Unit = { channel, size -> channel.truncate(size) }

  override fun source(ctx: Context, path: Any?, opts: Map<String, Any?>?): BinarySourceBase =
    BinaryPathSource(ctx, path, opts)

  // The caller's destination, checked before any request: a link or a
  // directory there is refused, and an existing file is kept unless overwrite.
  override fun target(ctx: Context?, path: Any?, opts: Map<String, Any?>?): Any {
    val file = pathOf(path)?.toAbsolutePath()?.normalize()
      ?: throw err(ctx, "binary_path_refused", "save() takes the path of the file to write.")
    val parent = try {
      Files.readAttributes(file.parent, BasicFileAttributes::class.java)
    } catch (e: Exception) {
      throw failed(ctx, "binary_path_refused", "The destination's directory cannot be used", e)
    }
    if (!parent.isDirectory) {
      throw err(ctx, "binary_path_refused", "The destination's directory is not a directory.")
    }
    val stat = try {
      Files.readAttributes(file, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
    } catch (e: NoSuchFileException) {
      return file
    } catch (e: IOException) {
      throw err(ctx, "binary_path_refused", "The destination cannot be inspected (" +
        e.javaClass.simpleName + ").")
    }
    if (stat.isSymbolicLink || !stat.isRegularFile) {
      throw err(ctx, "binary_path_refused", "The destination is a " +
        (if (stat.isSymbolicLink) "link" else if (stat.isDirectory) "directory" else "special file") +
        ", which a download never writes through.")
    }
    if (true != opts?.get("overwrite")) {
      throw err(ctx, "binary_exists", "The destination exists; pass overwrite: true to replace it.")
    }
    return file
  }

  override fun directory(ctx: Context?, dir: Any?): Any {
    try {
      val real = pathOf(dir)?.toRealPath()
      if (real != null && Files.isDirectory(real)) return real
    } catch (e: IOException) {
      // Refused below.
    }
    throw err(ctx, "binary_path_refused", "saveInto() takes an existing directory.")
  }

  // A name joined to the directory, which the result must stay inside.
  override fun inside(ctx: Context?, dir: Any, name: String): Any {
    val base = dir as Path
    val file = try {
      base.resolve(name).normalize()
    } catch (e: RuntimeException) {
      null
    }
    if (file == null || base != file.parent) {
      throw err(ctx, "binary_path_refused", "The file name does not stay inside the directory.")
    }
    return file
  }

  // The start of every partial of a destination: its base cut so that the
  // partial's name, 23 bytes longer, stays within 255.
  internal fun partPrefix(file: Path): String =
    "." + KOTLINPACKAGE.utility.Sources.cutUtf8(file.fileName.toString(), 232) + "."

  // A partial opened for a resume, shared with the sink that continues it.
  internal class Kept(val part: Path, val channel: FileChannel, val id: Any?, val size: Long,
    val hash: MessageDigest) : AutoCloseable {
    private var closed = false

    @Synchronized
    override fun close() {
      if (!this.closed) {
        this.closed = true
        this.channel.close()
      }
    }
  }

  // The partial a resume token names, opened before any request without
  // following a link, then checked: this destination's own, a regular file
  // with one name, holding exactly the bytes the token binds. The JVM gives
  // no attributes of an open channel, so the name is read without following
  // a link before and after the content is hashed through the channel, and
  // must be the same file both times with the channel's size. It exposes no
  // process uid either, so the owner is not compared.
  override fun resumePart(ctx: Context?, file: Any, token: Map<String, Any?>): AutoCloseable {
    val target = file as Path
    val name = token["part"]
    val prefix = partPrefix(target)
    if (name !is String || !name.startsWith(prefix) ||
      !PART_TAIL.matches(name.substring(prefix.length))) {
      throw refused(ctx, "it names no partial file of this destination")
    }
    val part = target.resolveSibling(name)
    val channel = try {
      FileChannel.open(part, setOf<java.nio.file.OpenOption>(StandardOpenOption.READ, StandardOpenOption.WRITE,
        LinkOption.NOFOLLOW_LINKS))
    } catch (e: Exception) {
      throw refused(ctx, "its partial file cannot be opened (" + e.javaClass.simpleName + ")")
    }
    try {
      val named = lstat(part)
      if (named == null || named.isSymbolicLink || !named.isRegularFile || 1 != links(part) ||
        channel.size() != named.size()) {
        throw refused(ctx, "its partial file is not a file of this download alone")
      }
      val offset = (token["offset"] as Number).toLong()
      if (channel.size() != offset) {
        throw refused(ctx, "its partial file holds " + channel.size() + " bytes, not " + offset)
      }
      val hash = MessageDigest.getInstance("SHA-256")
      val buf = ByteBuffer.allocate(CHUNK)
      var at = 0L
      while (at < offset) {
        buf.clear()
        buf.limit(minOf(CHUNK.toLong(), offset - at).toInt())
        val n = channel.read(buf, at)
        if (n <= 0) break
        hash.update(buf.array(), 0, n)
        at += n
      }
      if (base64(hash) != token["sha256"]) {
        throw refused(ctx, "its partial file does not hold the bytes it was kept with")
      }
      val again = lstat(part)
      if (again == null || !again.isRegularFile || identity(again) != identity(named) ||
        !unwritten(again, named)) {
        throw refused(ctx, "its partial file is not a file of this download alone")
      }
      return Kept(part, channel, named.fileKey(), offset, hash)
    } catch (e: Exception) {
      try {
        channel.close()
      } catch (c: IOException) {
        // Refused either way.
      }
      throw e as? SdkError
        ?: refused(ctx, "its partial file cannot be opened (" + e.javaClass.simpleName + ")")
    }
  }

  // A temporary file beside the destination, owner-only where the file
  // system has POSIX modes and created afresh, or a kept partial already
  // opened; moved into place whole, removed, or kept for a later resume. A
  // running SHA-256 of what it holds binds a token. Only the file this sink
  // wrote is ever moved into place or removed. Where hard links are
  // unsupported, check and then rename.
  override fun sink(ctx: Context?, file: Any, opts: Map<String, Any?>?, kept: AutoCloseable?):
    BinaryFeature.Sink {
    val target = file as Path
    val given = kept as? Kept
    val overwrite = true == opts?.get("overwrite")
    val partFile: Path
    val channel: FileChannel
    val id: Any?
    if (given != null) {
      partFile = given.part
      channel = given.channel
      id = given.id
    } else {
      val tag = ByteArray(8).also { RANDOM.nextBytes(it) }
      partFile = target.resolveSibling(partPrefix(target) + HexFormat.of().formatHex(tag) + ".part")
      val options = setOf(StandardOpenOption.CREATE_NEW, StandardOpenOption.READ,
        StandardOpenOption.WRITE)
      channel = try {
        if (partFile.fileSystem.supportedFileAttributeViews().contains("posix")) {
          FileChannel.open(partFile, options,
            PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
        } else {
          FileChannel.open(partFile, options)
        }
      } catch (e: IOException) {
        throw failed(ctx, "binary_path_refused", "The partial file cannot be created", e)
      }
      val made = lstat(partFile)
      if (made == null) {
        try {
          channel.close()
          Files.deleteIfExists(partFile)
        } catch (e: IOException) {
          // Refused either way.
        }
        throw err(ctx, "binary_path_refused", "The partial file cannot be created (Error).")
      }
      id = made.fileKey()
    }
    val created = if (given == null) "binary_path_refused" else "binary_resume_invalid"
    val close: AutoCloseable = given ?: channel
    val exists = { err(ctx, "binary_exists", "The destination exists; pass overwrite: true to replace it.") }

    return object : BinaryFeature.PartSink {
      private var hash: MessageDigest = given?.hash ?: MessageDigest.getInstance("SHA-256")
      private var position = given?.size ?: 0L

      override val part: String = partFile.fileName.toString()

      override fun size(): Long = this.position

      override fun write(buf: ByteArray, off: Int, len: Int) {
        val data = ByteBuffer.wrap(buf, off, len)
        val start = this.position
        try {
          while (data.hasRemaining()) this.position += pwrite(channel, data, this.position)
        } catch (e: IOException) {
          // A chunk is kept whole or not at all. A partial that cannot be cut back
          // keeps the position and hash of what it holds: where the platform gives
          // no file key, those are what abort() knows it by.
          if (start < this.position) {
            try {
              ftruncate(channel, start)
              this.position = start
            } catch (_: IOException) {
              this.hash.update(buf, off, (this.position - start).toInt())
            }
          }
          throw failed(ctx, "binary_path_refused", "The download cannot be written", e)
        }
        this.hash.update(buf, off, len)
      }

      override fun truncate() {
        try {
          ftruncate(channel, 0)
        } catch (e: IOException) {
          throw failed(ctx, "binary_path_refused", "The download cannot be written", e)
        }
        this.position = 0
        this.hash = MessageDigest.getInstance("SHA-256")
      }

      override fun sha256(): String = base64(this.hash)

      // The partial's bytes so far, for a digest carried over from a token.
      override fun read(): InputStream {
        val end = this.position
        return object : InputStream() {
          private var at = 0L

          override fun read(): Int {
            val one = ByteArray(1)
            val n = read(one, 0, 1)
            return if (n < 0) -1 else one[0].toInt() and 0xff
          }

          override fun read(buf: ByteArray, off: Int, len: Int): Int {
            if (end <= this.at) return -1
            val n = channel.read(ByteBuffer.wrap(buf, off, minOf(len.toLong(), end - this.at).toInt()),
              this.at)
            if (n <= 0) return -1
            this.at += n
            return n
          }
        }
      }

      override fun keep() {
        try {
          channel.force(true)
        } catch (e: IOException) {
          // Kept as far as it was written.
        }
        shut()
      }

      override fun commit() {
        try {
          channel.force(true)
          close.close()
        } catch (e: Exception) {
          throw failed(ctx, "binary_path_refused", "The download cannot be written", e)
        }
        val was = if (id != null) null else holding(partFile)
        if (if (id != null) !ours(partFile) else was == null) throw replaced()
        try {
          place()
        } catch (e: IOException) {
          throw failed(ctx, "binary_path_refused", "The download cannot be moved into place", e)
        }
        if (if (id != null) !ours(target) else !unchanged(lstat(target), was!!)) {
          try {
            Files.deleteIfExists(target)
          } catch (e: IOException) {
            // Refused either way.
          }
          throw replaced()
        }
      }

      override fun abort() {
        shut()
        if (if (id != null) ours(partFile) else holding(partFile) != null) {
          try {
            Files.deleteIfExists(partFile)
          } catch (e: IOException) {
            // Nothing more can be done for it.
          }
        }
      }

      private fun shut() {
        try {
          close.close()
        } catch (e: Exception) {
          // Closed as far as it can be.
        }
      }

      private fun ours(path: Path): Boolean {
        val now = lstat(path)
        return now != null && now.isRegularFile && id == now.fileKey()
      }

      // Where the platform gives no file key (Windows), the partial is held by
      // its content: before the move its bytes hash to what was written, and
      // after it the destination has the size and last write it had then.
      private fun holding(path: Path): BasicFileAttributes? {
        val now = lstat(path)
        return if (now != null && now.isRegularFile && now.size() == this.position &&
          sha256() == hashOf(path, this.position) && unchanged(lstat(path), now)) now else null
      }

      private fun unchanged(now: BasicFileAttributes?, was: BasicFileAttributes): Boolean =
        now != null && now.isRegularFile && now.size() == was.size() &&
          now.lastModifiedTime() == was.lastModifiedTime()

      private fun replaced(): SdkError =
        err(ctx, created, "The partial file was replaced while it was written.")

      private fun place() {
        if (overwrite) {
          if (Files.isSymbolicLink(target) || (Files.exists(target, LinkOption.NOFOLLOW_LINKS) &&
              !Files.isRegularFile(target, LinkOption.NOFOLLOW_LINKS))) {
            throw err(ctx, "binary_path_refused", "The destination became a link or a directory.")
          }
          Files.move(partFile, target, StandardCopyOption.REPLACE_EXISTING)
          return
        }
        try {
          Files.createLink(target, partFile)
        } catch (e: FileAlreadyExistsException) {
          throw exists()
        } catch (e: FileSystemException) {
          fallback()
          return
        } catch (e: UnsupportedOperationException) {
          fallback()
          return
        }
        Files.deleteIfExists(partFile)
      }

      private fun fallback() {
        if (Files.exists(target, LinkOption.NOFOLLOW_LINKS)) throw exists()
        try {
          Files.move(partFile, target)
        } catch (e: FileAlreadyExistsException) {
          throw exists()
        }
      }
    }
  }
}

// The SHA-256 of a file of the given size, read without following a link;
// null when it cannot be read or holds another count of bytes.
private fun hashOf(path: Path, size: Long): String? = try {
  FileChannel.open(path, setOf<java.nio.file.OpenOption>(StandardOpenOption.READ,
    LinkOption.NOFOLLOW_LINKS)).use { channel ->
    val hash = MessageDigest.getInstance("SHA-256")
    val buf = ByteBuffer.allocate(CHUNK)
    var at = 0L
    while (true) {
      buf.clear()
      val n = channel.read(buf, at)
      if (n <= 0) break
      hash.update(buf.array(), 0, n)
      at += n
    }
    if (at == size) base64(hash) else null
  }
} catch (e: Exception) {
  null
}

private val PART_TAIL = Regex("^[0-9a-f]{16}\\.part$")

private fun refused(ctx: Context?, why: String): SdkError =
  err(ctx, "binary_resume_invalid", "The resume token does not fit this download: $why.")

private fun base64(hash: MessageDigest): String =
  Base64.getEncoder().encodeToString((hash.clone() as MessageDigest).digest())

private fun lstat(path: Path): BasicFileAttributes? = try {
  Files.readAttributes(path, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
} catch (e: Exception) {
  null
}

// The name's link count, where the file system reports one (`unix:nlink`
// is absent on Windows, and there the count is not checked).
private fun links(path: Path): Int = try {
  (Files.getAttribute(path, "unix:nlink", LinkOption.NOFOLLOW_LINKS) as? Number)?.toInt() ?: 1
} catch (e: Exception) {
  1
}

val binaryFs: BinaryFeature.Files = FsPlugin()

/** A local file the caller named in their own code; a string anywhere else is content. */
class BinaryPathSource(ctx: Context, given: Any?, opts: Map<String, Any?>?) : BinarySourceBase(
  "path", opts?.get("name") as? String ?: pathOf(given)?.fileName?.toString(),
  opts?.get("type") as? String,
) {

  private val path: Path
  private val known: Long
  private val id: Any
  private val named: BasicFileAttributes

  init {
    val path = pathOf(given)
      ?: throw err(ctx, "binary_source_refused", "binary.path() takes the path of a file.")
    val stat = try {
      Files.readAttributes(path, BasicFileAttributes::class.java)
    } catch (e: Exception) {
      throw err(ctx, "binary_source_refused", "The file given to binary.path() cannot be read.")
    }
    if (!stat.isRegularFile || !Files.isReadable(path)) {
      throw err(ctx, "binary_source_refused",
        "The path given to binary.path() is not a readable file.")
    }
    this.path = path
    this.known = stat.size()
    this.id = identity(stat)
    this.named = stat
  }

  override val size: Long get() = this.known

  override val replayable: Boolean get() = true

  // The JVM opens a FIFO blocking: the path is checked to be a regular file
  // just before the open, and the open file after it, by its identity and
  // size. The window between is the platform's.
  override fun openAt(ctx: Context?, offset: Long): InputStream {
    val changed = { err(ctx, "binary_source_refused",
      "The file given to binary.path() changed size since it was named.") }
    val moved = { err(ctx, "binary_source_refused",
      "The path given to binary.path() is no longer the file it named.") }
    val channel = try {
      if (!Files.readAttributes(this.path, BasicFileAttributes::class.java).isRegularFile) throw moved()
      FileChannel.open(this.path, StandardOpenOption.READ)
    } catch (e: IOException) {
      throw failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be opened", e)
    }
    try {
      val now = Files.readAttributes(this.path, BasicFileAttributes::class.java)
      if (!now.isRegularFile || identity(now) != this.id) throw moved()
      if (channel.size() != this.known) throw changed()
      if (!unwritten(now, this.named)) throw moved()
    } catch (e: Exception) {
      try {
        channel.close()
      } catch (c: IOException) {
        // Refused either way.
      }
      throw e as? SdkError
        ?: failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be read", e)
    }
    val at = offset.coerceIn(0L, this.known)
    try {
      channel.position(at)
    } catch (e: IOException) {
      try {
        channel.close()
      } catch (c: IOException) {
        // Refused either way.
      }
      throw failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be read", e)
    }
    val file = java.nio.channels.Channels.newInputStream(channel)
    val expected = this.known - at

    return object : InputStream() {
      private var left = expected

      override fun read(): Int {
        val one = ByteArray(1)
        val n = read(one, 0, 1)
        return if (n < 0) -1 else one[0].toInt() and 0xff
      }

      override fun read(buf: ByteArray, off: Int, len: Int): Int {
        if (0 == len) return 0
        if (this.left <= 0) return -1
        val n = try {
          file.read(buf, off, minOf(minOf(len, CHUNK).toLong(), this.left).toInt())
        } catch (e: IOException) {
          throw failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be read", e)
        }
        if (n <= 0) throw changed()
        this.left -= n
        return n
      }

      override fun close() = file.close()
    }
  }
}
