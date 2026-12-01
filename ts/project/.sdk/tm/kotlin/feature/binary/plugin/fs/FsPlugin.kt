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

  // The longest prefix of text within max bytes of UTF-8, whole characters
  // only: the partial's name is the base plus 23 bytes, within 255.
  private fun cutUtf8(text: String, max: Int): String {
    var bytes = 0
    var end = 0
    while (end < text.length) {
      val cp = text.codePointAt(end)
      val size = String(Character.toChars(cp)).toByteArray(Charsets.UTF_8).size
      if (max < bytes + size) break
      bytes += size
      end += Character.charCount(cp)
    }
    return text.substring(0, end)
  }

  // A temporary file beside the destination, owner-only where the file
  // system has POSIX modes and created afresh, moved into place whole or
  // removed. Where hard links are unsupported, check and then rename.
  override fun sink(ctx: Context?, file: Any, opts: Map<String, Any?>?): BinaryFeature.Sink {
    val target = file as Path
    val tag = ByteArray(8).also { RANDOM.nextBytes(it) }
    val part = target.resolveSibling("." + cutUtf8(target.fileName.toString(), 232) + "." +
      HexFormat.of().formatHex(tag) + ".part")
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
      throw err(ctx, "binary_path_refused", "The file cannot be created beside its " +
        "destination (" + e.javaClass.simpleName + ").")
    }
    val exists = { err(ctx, "binary_exists", "The destination exists; pass overwrite: true to replace it.") }

    return object : BinaryFeature.Sink {
      override fun write(buf: ByteArray, off: Int, len: Int) {
        val data = ByteBuffer.wrap(buf, off, len)
        while (data.hasRemaining()) channel.write(data)
      }

      override fun commit() {
        channel.force(true)
        channel.close()
        place()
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
  }

  override val size: Long get() = this.known

  override val replayable: Boolean get() = true

  override fun open(ctx: Context?): InputStream {
    val changed = { err(ctx, "binary_source_refused",
      "The file given to binary.path() changed size since it was named.") }
    val file = try {
      if (Files.size(this.path) != this.known) throw changed()
      Files.newInputStream(this.path)
    } catch (e: IOException) {
      throw err(ctx, "binary_source_refused", "The file given to binary.path() cannot be read.")
    }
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
        val n = file.read(buf, off, minOf(minOf(len, CHUNK).toLong(), this.left).toInt())
        if (n <= 0) throw changed()
        this.left -= n
        return n
      }

      override fun close() = file.close()
    }
  }
}
