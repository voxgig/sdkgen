package SCALAPACKAGE.feature.binary

import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.{FileAlreadyExistsException, FileSystemException, Files, LinkOption, NoSuchFileException,
  Path, Paths, StandardCopyOption, StandardOpenOption}
import java.nio.file.attribute.{BasicFileAttributes, PosixFilePermissions}
import java.security.{MessageDigest, SecureRandom}
import java.util.{Base64, Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.feature.{BinaryFsPlugin, BinaryPartSink, BinarySink}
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

  // The file as named, to check the open file is the same one.
  private val named: BasicFileAttributes = {
    val attrs =
      try Files.readAttributes(path, classOf[BasicFileAttributes])
      catch { case _: Exception => throw FsPlugin.unreadable(ctx) }
    if (!attrs.isRegularFile) {
      throw ctx.makeError("binary_source_refused", "The path given to binary.path() is not a file.")
    }
    if (!Files.isReadable(path)) throw FsPlugin.unreadable(ctx)
    attrs
  }

  private val length: Long = named.size()

  def kind: String = "path"

  def size: Long = length

  def replayable: Boolean = true

  // The JVM's open blocks on a FIFO, so the file is checked to be a regular
  // one, the one named, just before the open and again after it: the window
  // between the two checks is the platform's.
  def open(octx: Context): InputStream = openAt(octx, 0L)

  override def openAt(octx: Context, offset: Long): InputStream = {
    def changed() = octx.makeError("binary_source_refused", "The file given to binary.path() " +
      "changed size since it was named.")
    def replaced() = octx.makeError("binary_source_refused", "The path given to binary.path() " +
      "is no longer the file it named.")
    def stat(): BasicFileAttributes = {
      val now =
        try Files.readAttributes(path, classOf[BasicFileAttributes])
        catch { case e: Exception => throw FsPlugin.failed(octx, "binary_source_refused",
          "The file given to binary.path() cannot be opened", e) }
      if (!now.isRegularFile || FsPlugin.identity(now) != FsPlugin.identity(named)) throw replaced()
      now
    }
    stat()
    val channel =
      try FileChannel.open(path, StandardOpenOption.READ)
      catch { case e: Exception => throw FsPlugin.failed(octx, "binary_source_refused",
        "The file given to binary.path() cannot be opened", e) }
    try {
      val now = stat()
      if (channel.size() != length) throw changed()
      if (!FsPlugin.unwritten(now, named)) throw replaced()
    }
    catch { case e: Throwable => channel.close(); throw e }
    val from = Math.min(Math.max(0L, offset), length)
    try channel.position(from)
    catch { case e: java.io.IOException => channel.close(); throw FsPlugin.failed(octx, "binary_source_refused",
      "The file given to binary.path() cannot be read", e) }
    new InputStream {
      private var left = length - from

      override def read(): Int = {
        val one = new Array[Byte](1)
        if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
      }

      override def read(buf: Array[Byte], off: Int, len: Int): Int = {
        if (left <= 0) return -1
        if (0 == len) return 0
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

  // The platform's write and truncate a sink calls, replaced only by this
  // SDK's own tests.
  private var pwrite: (FileChannel, ByteBuffer, Long) => Int = (channel, data, at) => channel.write(data, at)

  private var ftruncate: (FileChannel, Long) => Unit = (channel, size) => { channel.truncate(size); () }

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

  // A file's identity across a rename: its key where the platform gives one,
  // else its creation time. Windows gives no key, and there a file that takes
  // a name another just left inherits its creation time (tunneling), so
  // without a key the last write is compared as well.
  def identity(attrs: BasicFileAttributes): Object =
    if (attrs.fileKey() != null) attrs.fileKey() else attrs.creationTime()

  def unwritten(now: BasicFileAttributes, was: BasicFileAttributes): Boolean =
    now.fileKey() != null || now.lastModifiedTime() == was.lastModifiedTime()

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

  private val PartTail = "^[0-9a-f]{16}\\.part$".r

  // A partial opened for a resume, shared with the sink that continues it.
  final class Kept(val part: Path, val channel: FileChannel, val id: Object, val size: Long,
      val hash: MessageDigest) extends AutoCloseable {
    private var closed = false
    def close(): Unit = synchronized {
      if (!closed) {
        closed = true
        channel.close()
      }
    }
  }

  private def newSha256(): MessageDigest = MessageDigest.getInstance("SHA-256")

  private def base64(hash: MessageDigest): String =
    Base64.getEncoder.encodeToString(hash.clone().asInstanceOf[MessageDigest].digest())

  // The name's link count, where the file system reports one (`unix:nlink`
  // is absent on Windows, and there the count is not checked).
  private def links(path: Path): Int =
    try Files.getAttribute(path, "unix:nlink", LinkOption.NOFOLLOW_LINKS) match {
      case n: java.lang.Number => n.intValue
      case _ => 1
    }
    catch { case _: Exception => 1 }

  // The SHA-256 of a file of the given size, read without following a link;
  // null when it cannot be read or holds another count of bytes.
  private def hashOf(path: Path, size: Long): String =
    try {
      val channel = FileChannel.open(path, StandardOpenOption.READ, LinkOption.NOFOLLOW_LINKS)
      try {
        val hash = newSha256()
        val buf = ByteBuffer.allocate(Chunk)
        var at = 0L
        var n = channel.read(buf, at)
        while (n > 0) {
          hash.update(buf.array(), 0, n)
          at += n
          buf.clear()
          n = channel.read(buf, at)
        }
        if (at == size) base64(hash) else null
      }
      finally channel.close()
    }
    catch { case _: Exception => null }

  private def refused(ctx: Context, why: String): SdkError =
    ctx.makeError("binary_resume_invalid", "The resume token does not fit this download: " + why + ".")

  // The partial a resume token names, opened before any request without
  // following a link, then checked: this destination's own, a regular file
  // with one name, holding exactly the bytes the token binds. The JVM gives
  // no attributes of an open channel, so the name is read without following
  // a link before and after the content is hashed through the channel, and
  // must be the same file both times with the channel's size. It exposes no
  // process uid either, so the owner is not compared.
  def resumePart(ctx: Context, file0: String, token: JMap[String, Object]): AutoCloseable = {
    val file = Paths.get(file0)
    val prefix = partPrefix(file)
    val name = token.get("part") match {
      case n: String if n.startsWith(prefix) && PartTail.matches(n.substring(prefix.length)) => n
      case _ => throw refused(ctx, "it names no partial file of this destination")
    }
    val part = file.resolveSibling(name)
    val channel =
      try FileChannel.open(part, java.util.Set.of[java.nio.file.OpenOption](StandardOpenOption.READ,
        StandardOpenOption.WRITE, LinkOption.NOFOLLOW_LINKS))
      catch { case e: Exception => throw refused(ctx, "its partial file cannot be opened (" + e.getClass.getSimpleName + ")") }
    try {
      val named = try lstat(part) catch { case _: Exception => null }
      if (named == null || named.isSymbolicLink || !named.isRegularFile || 1 != links(part) ||
          channel.size() != named.size()) {
        throw refused(ctx, "its partial file is not a file of this download alone")
      }
      val offset = token.get("offset") match { case n: java.lang.Number => n.longValue; case _ => -1L }
      if (channel.size() != offset) {
        throw refused(ctx, "its partial file holds " + channel.size() + " bytes, not " + offset)
      }
      val hash = newSha256()
      val buf = ByteBuffer.allocate(Chunk)
      var at = 0L
      var reading = true
      while (reading && at < offset) {
        buf.clear()
        buf.limit(Math.min(Chunk.toLong, offset - at).toInt)
        val n = channel.read(buf, at)
        if (n <= 0) reading = false
        else {
          hash.update(buf.array(), 0, n)
          at += n
        }
      }
      if (base64(hash) != token.get("sha256")) {
        throw refused(ctx, "its partial file does not hold the bytes it was kept with")
      }
      val again = try lstat(part) catch { case _: Exception => null }
      if (again == null || !again.isRegularFile || identity(again) != identity(named) ||
          !unwritten(again, named)) {
        throw refused(ctx, "its partial file is not a file of this download alone")
      }
      new Kept(part, channel, named.fileKey(), offset, hash)
    }
    catch {
      case err: Throwable =>
        try channel.close() catch { case _: Exception => }
        err match {
          case e: SdkError => throw e
          case e => throw refused(ctx, "its partial file cannot be opened (" + e.getClass.getSimpleName + ")")
        }
    }
  }

  private def partName(file: Path): Path = {
    val bytes = new Array[Byte](8)
    random.nextBytes(bytes)
    file.resolveSibling(partPrefix(file) + bytes.map(b => "%02x".format(b & 0xff)).mkString + ".part")
  }

  // A temporary file beside the destination, owner-only where the file system
  // has modes and created afresh, or a kept partial already opened; moved into
  // place whole, removed, or kept for a later resume. A running SHA-256 of
  // what it holds binds a token. Only the file this sink wrote is ever moved
  // into place or removed.
  def sink(ctx: Context, file0: String, opts: JMap[String, Object], handed: AutoCloseable): BinarySink = {
    val file = Paths.get(file0)
    val kept: Kept = handed match { case k: Kept => k; case _ => null }
    val (partPath, channel, id) = if (kept != null) (kept.part, kept.channel, kept.id) else {
      val made = partName(file)
      try {
        val posix = Files.getFileStore(file.getParent).supportsFileAttributeView("posix")
        if (posix) Files.createFile(made, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
        else Files.createFile(made)
      }
      catch { case e: Exception => throw failed(ctx, "binary_path_refused", "The partial file cannot be created", e) }
      try {
        val c = FileChannel.open(made, StandardOpenOption.READ, StandardOpenOption.WRITE)
        (made, c, Files.readAttributes(made, classOf[BasicFileAttributes], LinkOption.NOFOLLOW_LINKS).fileKey())
      }
      catch {
        case e: Exception =>
          try Files.deleteIfExists(made) catch { case _: Exception => }
          throw failed(ctx, "binary_path_refused", "The partial file cannot be created", e)
      }
    }
    val closer: AutoCloseable = if (kept != null) kept else channel
    val overwrite = opts != null && java.lang.Boolean.TRUE == opts.get("overwrite")

    def stat(path: Path): BasicFileAttributes = try lstat(path) catch { case _: Exception => null }
    def ours(path: Path): Boolean = {
      val now = stat(path)
      now != null && now.isRegularFile && id == now.fileKey()
    }
    def unchanged(now: BasicFileAttributes, was: BasicFileAttributes): Boolean =
      now != null && now.isRegularFile && now.size() == was.size() &&
        now.lastModifiedTime() == was.lastModifiedTime()
    // Where the platform gives no file key (Windows), the partial is held by
    // its content: before the move its bytes hash to what was written, and
    // after it the destination has the size and last write it had then.
    def holding(path: Path, size: Long, sha: String): BasicFileAttributes = {
      val now = stat(path)
      if (now != null && now.isRegularFile && now.size() == size && sha == hashOf(path, size) &&
          unchanged(stat(path), now)) now
      else null
    }
    def placing(e: Throwable) = failed(ctx, "binary_path_refused", "The download cannot be moved into place", e)
    def replaced() = ctx.makeError(if (kept == null) "binary_path_refused" else "binary_resume_invalid",
      "The partial file was replaced while it was written.")
    def writing(e: Throwable) = failed(ctx, "binary_path_refused", "The download cannot be written", e)
    def shut(): Unit = try closer.close() catch { case _: Exception => }

    // Where a hard link cannot be made, the check-then-move fallback.
    def move(): Unit = {
      if (overwrite) {
        val attrs = lstat(file)
        if (attrs != null && (attrs.isSymbolicLink || !attrs.isRegularFile)) {
          throw ctx.makeError("binary_path_refused", "The destination became a link or a directory.")
        }
        try Files.move(partPath, file, StandardCopyOption.REPLACE_EXISTING)
        catch { case e: Exception => throw placing(e) }
        return
      }
      try Files.createLink(file, partPath)
      catch {
        case _: FileAlreadyExistsException => throw exists(ctx)
        case _: UnsupportedOperationException | _: FileSystemException =>
          if (lstat(file) != null) throw exists(ctx)
          try Files.move(partPath, file)
          catch { case e: Exception => throw placing(e) }
          return
      }
      try Files.delete(partPath) catch { case _: Exception => }
    }

    def place(size: Long, sha: String): Unit = {
      val was = if (id != null) null else holding(partPath, size, sha)
      if (if (id != null) !ours(partPath) else was == null) throw replaced()
      move()
      if (if (id != null) !ours(file) else !unchanged(stat(file), was)) {
        try Files.deleteIfExists(file) catch { case _: Exception => }
        throw replaced()
      }
    }

    new BinaryPartSink {
      private var hash: MessageDigest = if (kept != null) kept.hash else newSha256()
      private var position: Long = if (kept != null) kept.size else 0L

      def part: String = partPath.getFileName.toString
      def size: Long = position

      def write(chunk: Array[Byte]): Unit = {
        val buf = ByteBuffer.wrap(chunk)
        val start = position
        try while (buf.hasRemaining) position += pwrite(channel, buf, position)
        catch {
          case e: java.io.IOException =>
            // A chunk is kept whole or not at all. A partial that cannot be cut back
            // keeps the position and hash of what it holds: where the platform gives
            // no file key, those are what abort() knows it by.
            if (start < position) {
              try {
                ftruncate(channel, start)
                position = start
              }
              catch { case _: java.io.IOException => hash.update(chunk, 0, (position - start).toInt) }
            }
            throw writing(e)
        }
        hash.update(chunk)
      }

      def truncate(): Unit = {
        try ftruncate(channel, 0L)
        catch { case e: java.io.IOException => throw writing(e) }
        position = 0L
        hash = newSha256()
      }

      def sha256(): String = base64(hash)

      // The partial's bytes so far, for a digest carried over from a token.
      def read(): InputStream = {
        val end = position
        new InputStream {
          private var at = 0L
          override def read(): Int = {
            val one = new Array[Byte](1)
            if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
          }
          override def read(buf: Array[Byte], off: Int, len: Int): Int = {
            if (end <= at) return -1
            if (0 == len) return 0
            val n = channel.read(ByteBuffer.wrap(buf, off, Math.min(len.toLong, end - at).toInt), at)
            if (n <= 0) -1 else { at += n; n }
          }
        }
      }

      def keep(): Unit = {
        try channel.force(true) catch { case _: Exception => }
        shut()
      }

      def commit(): Unit = {
        try {
          try {
            channel.force(true)
            closer.close()
          }
          catch { case e: Exception => throw writing(e) }
          place(position, sha256())
        }
        catch { case err: Throwable => abort(); throw err }
      }

      def abort(): Unit = {
        shut()
        val held = if (id != null) ours(partPath) else holding(partPath, position, sha256()) != null
        if (held) try Files.deleteIfExists(partPath) catch { case _: Exception => }
      }
    }
  }
}
