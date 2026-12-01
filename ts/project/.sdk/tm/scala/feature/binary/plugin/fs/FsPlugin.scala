package SCALAPACKAGE.feature.binary

import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.{FileAlreadyExistsException, FileSystemException, Files, LinkOption, NoSuchFileException,
  Path, Paths, StandardCopyOption, StandardOpenOption}
import java.nio.file.attribute.{BasicFileAttributes, PosixFilePermissions}
import java.security.SecureRandom
import java.util.{Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.feature.{BinaryFsPlugin, BinarySink}
import SCALAPACKAGE.utility.Transfer

// A local file the caller named in their own code. The only reader of a
// path in the SDK: a string anywhere else is content.
final class BinaryPathSource(ctx: Context, path0: Object, name0: String, mediaType0: String)
    extends BinarySourceBase(
      if (name0 != null) name0 else path0 match {
        case s: String if s.nonEmpty => FsPlugin.baseName(s)
        case _ => null
      }, mediaType0) {

  private val path: Path = path0 match {
    case s: String if s.nonEmpty =>
      try Paths.get(s)
      catch { case _: RuntimeException => throw FsPlugin.unreadable(ctx) }
    case _ => throw ctx.makeError("binary_source_refused", "binary.path() takes the path of a file.")
  }

  // Where the platform has one, the file's identity, to check the open file
  // is the one named.
  private val (length, key): (Long, Object) = {
    val attrs =
      try Files.readAttributes(path, classOf[BasicFileAttributes])
      catch { case _: Exception => throw FsPlugin.unreadable(ctx) }
    if (!attrs.isRegularFile) {
      throw ctx.makeError("binary_source_refused", "The path given to binary.path() is not a file.")
    }
    if (!Files.isReadable(path)) throw FsPlugin.unreadable(ctx)
    (attrs.size(), attrs.fileKey())
  }

  def kind: String = "path"

  def size: Long = length

  def replayable: Boolean = true

  // The JVM's open blocks on a FIFO, so the file is checked to be a regular
  // one, the one named, just before the open and again after it: the window
  // between the two checks is the platform's.
  def open(octx: Context): InputStream = {
    def changed() = octx.makeError("binary_source_refused", "The file given to binary.path() " +
      "changed size since it was named.")
    def replaced() = octx.makeError("binary_source_refused", "The path given to binary.path() " +
      "is no longer the file it named.")
    def same(): Boolean = {
      val now =
        try Files.readAttributes(path, classOf[BasicFileAttributes])
        catch { case e: Exception => throw FsPlugin.failed(octx, "binary_source_refused",
          "The file given to binary.path() cannot be opened", e) }
      now.isRegularFile && (key == null || now.fileKey() == null || key == now.fileKey())
    }
    if (!same()) throw replaced()
    val channel =
      try FileChannel.open(path, StandardOpenOption.READ)
      catch { case e: Exception => throw FsPlugin.failed(octx, "binary_source_refused",
        "The file given to binary.path() cannot be opened", e) }
    val size =
      try { if (!same()) throw replaced(); channel.size() }
      catch { case e: Throwable => channel.close(); throw e }
    if (size != length) {
      channel.close()
      throw changed()
    }
    new InputStream {
      private var left = length

      override def read(): Int = {
        val one = new Array[Byte](1)
        if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
      }

      override def read(buf: Array[Byte], off: Int, len: Int): Int = {
        if (left <= 0) return -1
        val want = Math.min(Math.min(len.toLong, left), FsPlugin.Chunk.toLong).toInt
        val n =
          try channel.read(ByteBuffer.wrap(buf, off, want))
          catch { case e: java.io.IOException => throw FsPlugin.failed(octx, "binary_source_refused",
            "The file given to binary.path() cannot be read", e) }
        if (n <= 0) throw changed()
        left -= n
        n
      }

      override def close(): Unit = channel.close()
    }
  }
}

object FsPlugin extends BinaryFsPlugin {

  val name: String = "fs"

  val Chunk: Int = 65536

  private lazy val random = new SecureRandom()

  def baseName(path: String): String = {
    val base = path.split("[\\\\/]", -1).last
    if (base.isEmpty) null else base
  }

  def unreadable(ctx: Context): SdkError =
    ctx.makeError("binary_source_refused", "The file given to binary.path() cannot be read.")

  // The platform's name for a failure, never its text: that names the path.
  def failed(ctx: Context, code: String, what: String, err: Throwable): SdkError = {
    val name = err match {
      case _: NoSuchFileException => "ENOENT"
      case _: FileAlreadyExistsException => "EEXIST"
      case _: java.nio.file.AccessDeniedException => "EACCES"
      case _: java.nio.file.NotDirectoryException => "ENOTDIR"
      case _: java.nio.file.DirectoryNotEmptyException => "ENOTEMPTY"
      case e: FileSystemException if e.getReason != null && e.getReason.contains("File name too long") => "ENAMETOOLONG"
      case e: FileSystemException if e.getReason != null && e.getReason.contains("Not a directory") => "ENOTDIR"
      case e: FileSystemException if e.getReason != null && e.getReason.contains("No space left") => "ENOSPC"
      case e => e.getClass.getSimpleName
    }
    val out = ctx.makeError(code, what + " (" + name + ").")
    out
  }

  def source(ctx: Context, path: Object, name: String, mediaType: String): BinarySourceBase =
    new BinaryPathSource(ctx, path, name, mediaType)

  private def lstat(path: Path): BasicFileAttributes =
    try Files.readAttributes(path, classOf[BasicFileAttributes], LinkOption.NOFOLLOW_LINKS)
    catch { case _: NoSuchFileException => null }

  private def exists(ctx: Context): SdkError =
    ctx.makeError("binary_exists", "The destination exists; pass overwrite: true to replace it.")

  // The caller's destination, checked before any request: a link or a
  // directory there is refused, and an existing file is kept unless overwrite.
  def target(ctx: Context, path0: Object, opts: JMap[String, Object]): String = {
    val path = path0 match {
      case s: String if s.nonEmpty => Paths.get(s).toAbsolutePath.normalize()
      case _ => throw ctx.makeError("binary_path_refused", "save() takes the path of the file to write.")
    }
    val parent =
      try Files.readAttributes(path.getParent, classOf[BasicFileAttributes])
      catch { case e: Exception => throw failed(ctx, "binary_path_refused", "The destination's directory cannot be used", e) }
    if (!parent.isDirectory) {
      throw ctx.makeError("binary_path_refused", "The destination's directory is not a directory.")
    }
    val attrs =
      try lstat(path)
      catch { case e: Exception => throw failed(ctx, "binary_path_refused", "The destination cannot be inspected", e) }
    if (attrs == null) return path.toString
    if (attrs.isSymbolicLink || !attrs.isRegularFile) {
      throw ctx.makeError("binary_path_refused", "The destination is a " +
        (if (attrs.isSymbolicLink) "link" else if (attrs.isDirectory) "directory" else "special file") +
        ", which a download never writes through.")
    }
    if (opts == null || java.lang.Boolean.TRUE != opts.get("overwrite")) throw exists(ctx)
    path.toString
  }

  def directory(ctx: Context, dir: Object): String = {
    try {
      val real = Paths.get(String.valueOf(dir)).toRealPath()
      if (Files.isDirectory(real)) return real.toString
    }
    catch { case _: Exception => }
    throw ctx.makeError("binary_path_refused", "saveInto() takes an existing directory.")
  }

  // A name joined to the directory, which the result must stay inside.
  def inside(ctx: Context, dir: String, name: String): String = {
    val base = Paths.get(dir)
    val file =
      try base.resolve(name).normalize()
      catch { case _: RuntimeException => null }
    if (file == null || file.getParent != base || file.getFileName.toString != name) {
      throw ctx.makeError("binary_path_refused", "The file name does not stay inside the directory.")
    }
    file.toString
  }

  // The start of every partial of a destination: its base cut to fit the
  // file system's name limit beside the suffix, at a character.
  def partPrefix(file: Path): String = "." + Transfer.cutUtf8(file.getFileName.toString, 232) + "."

  private def partName(file: Path): Path = {
    val bytes = new Array[Byte](8)
    random.nextBytes(bytes)
    file.resolveSibling(partPrefix(file) + bytes.map(b => "%02x".format(b & 0xff)).mkString + ".part")
  }

  // A temporary file beside the destination, owner-only where the file system
  // has modes and created afresh, moved into place whole or removed.
  def sink(ctx: Context, file0: String, opts: JMap[String, Object]): BinarySink = {
    val file = Paths.get(file0)
    val part = partName(file)
    try {
      val posix = Files.getFileStore(file.getParent).supportsFileAttributeView("posix")
      if (posix) Files.createFile(part, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
      else Files.createFile(part)
    }
    catch { case e: Exception => throw failed(ctx, "binary_path_refused", "The partial file cannot be created", e) }
    val (channel, id) =
      try {
        val c = FileChannel.open(part, StandardOpenOption.WRITE)
        (c, Files.readAttributes(part, classOf[BasicFileAttributes], LinkOption.NOFOLLOW_LINKS).fileKey())
      }
      catch {
        case e: Exception =>
          try Files.deleteIfExists(part) catch { case _: Exception => }
          throw failed(ctx, "binary_path_refused", "The partial file cannot be created", e)
      }
    val overwrite = opts != null && java.lang.Boolean.TRUE == opts.get("overwrite")

    // Only the file this sink wrote is ever moved into place or removed.
    def ours(path: Path): Boolean = {
      val now = try lstat(path) catch { case _: Exception => null }
      now != null && now.isRegularFile && (id == null || now.fileKey() == null || id == now.fileKey())
    }
    def placing(e: Throwable) = failed(ctx, "binary_path_refused", "The download cannot be moved into place", e)
    def replaced() = ctx.makeError("binary_path_refused", "The partial file was replaced while it was written.")

    // Where a hard link cannot be made, the check-then-move fallback.
    def move(): Unit = {
      if (overwrite) {
        val attrs = lstat(file)
        if (attrs != null && (attrs.isSymbolicLink || !attrs.isRegularFile)) {
          throw ctx.makeError("binary_path_refused", "The destination became a link or a directory.")
        }
        try Files.move(part, file, StandardCopyOption.REPLACE_EXISTING)
        catch { case e: Exception => throw placing(e) }
        return
      }
      try Files.createLink(file, part)
      catch {
        case _: FileAlreadyExistsException => throw exists(ctx)
        case _: UnsupportedOperationException | _: FileSystemException =>
          if (lstat(file) != null) throw exists(ctx)
          try Files.move(part, file)
          catch { case e: Exception => throw placing(e) }
          return
      }
      try Files.delete(part) catch { case _: Exception => }
    }

    def place(): Unit = {
      if (!ours(part)) throw replaced()
      move()
      if (!ours(file)) {
        try Files.deleteIfExists(file) catch { case _: Exception => }
        throw replaced()
      }
    }

    new BinarySink {
      def write(chunk: Array[Byte]): Unit = {
        val buf = ByteBuffer.wrap(chunk)
        try while (buf.hasRemaining) channel.write(buf)
        catch { case e: java.io.IOException => throw failed(ctx, "binary_path_refused", "The download cannot be written", e) }
      }
      def commit(): Unit = {
        try {
          try {
            channel.force(true)
            channel.close()
          }
          catch { case e: java.io.IOException => throw failed(ctx, "binary_path_refused", "The download cannot be written", e) }
          place()
        }
        catch { case err: Throwable => abort(); throw err }
      }
      def abort(): Unit = {
        try channel.close() catch { case _: Exception => }
        if (ours(part)) try Files.deleteIfExists(part) catch { case _: Exception => }
      }
    }
  }
}
