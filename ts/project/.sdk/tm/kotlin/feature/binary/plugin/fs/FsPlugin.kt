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
import java.security.SecureRandom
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
// else its creation time.
internal fun identity(stat: BasicFileAttributes): Any = stat.fileKey() ?: stat.creationTime()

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

  // A temporary file beside the destination, owner-only where the file
  // system has POSIX modes and created afresh, moved into place whole or
  // removed. Where hard links are unsupported, check and then rename.
  override fun sink(ctx: Context?, file: Any, opts: Map<String, Any?>?): BinaryFeature.Sink {
    val target = file as Path
    val tag = ByteArray(8).also { RANDOM.nextBytes(it) }
    val part = target.resolveSibling(partPrefix(target) + HexFormat.of().formatHex(tag) + ".part")
    val overwrite = true == opts?.get("overwrite")
    val options = setOf(StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE)
    val channel = try {
      if (part.fileSystem.supportedFileAttributeViews().contains("posix")) {
        FileChannel.open(part, options,
          PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
      } else {
        FileChannel.open(part, options)
      }
    } catch (e: IOException) {
      throw failed(ctx, "binary_path_refused", "The partial file cannot be created", e)
    }
    val exists = { err(ctx, "binary_exists", "The destination exists; pass overwrite: true to replace it.") }

    return object : BinaryFeature.Sink {
      override fun write(buf: ByteArray, off: Int, len: Int) {
        val data = ByteBuffer.wrap(buf, off, len)
        try {
          while (data.hasRemaining()) channel.write(data)
        } catch (e: IOException) {
          throw failed(ctx, "binary_path_refused", "The download cannot be written", e)
        }
      }

      override fun commit() {
        try {
          channel.force(true)
          channel.close()
        } catch (e: IOException) {
          throw failed(ctx, "binary_path_refused", "The download cannot be written", e)
        }
        try {
          place()
        } catch (e: IOException) {
          throw failed(ctx, "binary_path_refused", "The download cannot be moved into place", e)
        }
      }

      override fun abort() {
        try {
          channel.close()
        } catch (e: IOException) {
          // The partial is removed either way.
        }
        try {
          Files.deleteIfExists(part)
        } catch (e: IOException) {
          // Nothing more can be done for it.
        }
      }

      private fun place() {
        if (overwrite) {
          if (Files.isSymbolicLink(target) || (Files.exists(target, LinkOption.NOFOLLOW_LINKS) &&
              !Files.isRegularFile(target, LinkOption.NOFOLLOW_LINKS))) {
            throw err(ctx, "binary_path_refused", "The destination became a link or a directory.")
          }
          Files.move(part, target, StandardCopyOption.REPLACE_EXISTING)
          return
        }
        try {
          Files.createLink(target, part)
        } catch (e: FileAlreadyExistsException) {
          throw exists()
        } catch (e: FileSystemException) {
          fallback()
          return
        } catch (e: UnsupportedOperationException) {
          fallback()
          return
        }
        Files.deleteIfExists(part)
      }

      private fun fallback() {
        if (Files.exists(target, LinkOption.NOFOLLOW_LINKS)) throw exists()
        try {
          Files.move(part, target)
        } catch (e: FileAlreadyExistsException) {
          throw exists()
        }
      }
    }
  }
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
  }

  override val size: Long get() = this.known

  override val replayable: Boolean get() = true

  // The JVM opens a FIFO blocking: the path is checked to be a regular file
  // just before the open, and the open file after it, by its identity (the
  // file key, else its creation time) and size. The window between is the
  // platform's.
  override fun open(ctx: Context?): InputStream {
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
    } catch (e: Exception) {
      try {
        channel.close()
      } catch (c: IOException) {
        // Refused either way.
      }
      throw e as? SdkError
        ?: failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be read", e)
    }
    val file = java.nio.channels.Channels.newInputStream(channel)
    val expected = this.known

    return object : InputStream() {
      private var left = expected

      override fun read(): Int {
        val one = ByteArray(1)
        val n = read(one, 0, 1)
        return if (n < 0) -1 else one[0].toInt() and 0xff
      }

      override fun read(buf: ByteArray, off: Int, len: Int): Int {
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
