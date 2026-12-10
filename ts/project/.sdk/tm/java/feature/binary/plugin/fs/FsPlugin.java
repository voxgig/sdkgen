package JAVAPACKAGE.feature.binary.plugin.fs;

import java.io.IOException;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.file.FileAlreadyExistsException;
import java.nio.file.FileSystemException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.nio.file.attribute.BasicFileAttributes;
import java.nio.file.attribute.FileAttribute;
import java.nio.file.attribute.PosixFilePermissions;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.security.SecureRandom;
import java.util.Base64;
import java.util.HexFormat;
import java.util.Map;
import java.util.Set;

import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.feature.BinaryFeature;

/**
 * The binary feature's fs plugin: path sources, and the files save() and
 * saveInto() write. The only code in the SDK that opens a file.
 */
public final class FsPlugin implements BinaryFeature.Files {

  public static final FsPlugin PLUGIN = new FsPlugin();

  private static final int CHUNK = 65536;

  private static final SecureRandom RANDOM = new SecureRandom();

  // The platform's write and truncate a sink calls, replaced only by this
  // SDK's own tests.
  private static Pwrite pwrite = FileChannel::write;

  private static Ftruncate ftruncate = FileChannel::truncate;

  @FunctionalInterface
  private interface Pwrite {
    int write(FileChannel channel, ByteBuffer data, long position) throws IOException;
  }

  @FunctionalInterface
  private interface Ftruncate {
    void truncate(FileChannel channel, long size) throws IOException;
  }

  private FsPlugin() {}

  @Override
  public String name() {
    return "fs";
  }

  private static Path pathOf(Object given) {
    if (given instanceof Path) {
      return (Path) given;
    }
    if (given instanceof String && !((String) given).isEmpty()) {
      return Path.of((String) given);
    }
    return null;
  }

  @Override
  public BinarySourceBase source(Context ctx, Object path, Map<String, Object> opts) {
    return new BinaryPathSource(ctx, path, opts);
  }

  /** A local file the caller named in their own code; a string anywhere else is content. */
  public static final class BinaryPathSource extends BinarySourceBase {

    private final Path path;
    private final long size;
    private final Object id;
    private final BasicFileAttributes named;

    BinaryPathSource(Context ctx, Object given, Map<String, Object> opts) {
      super("path", opts != null && opts.get("name") instanceof String
          ? (String) opts.get("name") : baseOf(given),
          opts != null && opts.get("type") instanceof String ? (String) opts.get("type") : null);
      Path path = pathOf(given);
      if (path == null) {
        throw ctx.makeError("binary_source_refused", "binary.path() takes the path of a file.");
      }
      BasicFileAttributes stat;
      try {
        stat = Files.readAttributes(path, BasicFileAttributes.class);
      }
      catch (IOException | RuntimeException err) {
        throw ctx.makeError("binary_source_refused",
            "The file given to binary.path() cannot be read.");
      }
      if (!stat.isRegularFile() || !Files.isReadable(path)) {
        throw ctx.makeError("binary_source_refused",
            "The path given to binary.path() is not a readable file.");
      }
      this.path = path;
      this.size = stat.size();
      this.id = identity(stat);
      this.named = stat;
    }

    private static String baseOf(Object given) {
      Path path = pathOf(given);
      Path name = path == null ? null : path.getFileName();
      return name == null ? null : name.toString();
    }

    @Override
    public long size() {
      return this.size;
    }

    @Override
    public boolean replayable() {
      return true;
    }

    // The JVM opens a FIFO blocking: the path is checked to be a regular file
    // just before the open, and the open file after it, by its identity and
    // size. The window between is the platform's.
    @Override
    public InputStream open(Context ctx) {
      return openAt(ctx, 0);
    }

    @Override
    public InputStream openAt(Context ctx, long offset) {
      FileChannel file;
      try {
        if (!Files.readAttributes(this.path, BasicFileAttributes.class).isRegularFile()) {
          throw moved(ctx);
        }
        file = FileChannel.open(this.path, StandardOpenOption.READ);
      }
      catch (IOException err) {
        throw failed(ctx, "binary_source_refused",
            "The file given to binary.path() cannot be opened", err);
      }
      try {
        BasicFileAttributes now = Files.readAttributes(this.path, BasicFileAttributes.class);
        if (!now.isRegularFile() || !java.util.Objects.equals(identity(now), this.id)) {
          throw moved(ctx);
        }
        if (file.size() != this.size) {
          throw changed(ctx);
        }
        if (!unwritten(now, this.named)) {
          throw moved(ctx);
        }
        file.position(Math.min(Math.max(0, offset), this.size));
      }
      catch (IOException | RuntimeException err) {
        try {
          file.close();
        }
        catch (IOException e) {
          // Refused either way.
        }
        throw err instanceof RuntimeException && err instanceof JAVAPACKAGE.core.SdkError
            ? (RuntimeException) err
            : failed(ctx, "binary_source_refused", "The file given to binary.path() cannot be read",
                err);
      }
      InputStream stream = java.nio.channels.Channels.newInputStream(file);
      long expected = Math.max(0, this.size - Math.max(0, offset));

      return new InputStream() {
        private long left = expected;

        @Override
        public int read() throws IOException {
          byte[] one = new byte[1];
          int n = read(one, 0, 1);
          return n < 0 ? -1 : one[0] & 0xff;
        }

        @Override
        public int read(byte[] buf, int off, int len) throws IOException {
          if (this.left <= 0) {
            return -1;
          }
          if (0 == len) {
            return 0;
          }
          int n;
          try {
            n = stream.read(buf, off, (int) Math.min(Math.min(len, CHUNK), this.left));
          }
          catch (IOException err) {
            throw failed(ctx, "binary_source_refused",
                "The file given to binary.path() cannot be read", err);
          }
          if (n <= 0) {
            throw changed(ctx);
          }
          this.left -= n;
          return n;
        }

        @Override
        public void close() throws IOException {
          stream.close();
        }
      };
    }

    private static RuntimeException moved(Context ctx) {
      return ctx.makeError("binary_source_refused", "The path given to binary.path() is no "
          + "longer the file it named.");
    }

    private static RuntimeException changed(Context ctx) {
      return ctx.makeError("binary_source_refused", "The file given to binary.path() "
          + "changed size since it was named.");
    }
  }

  // A file's identity across a rename: its key where the platform gives one,
  // else its creation time. Windows gives no key, and there a file that takes
  // a name another just left inherits its creation time (tunneling), so
  // without a key the last write is compared as well.
  static Object identity(BasicFileAttributes stat) {
    return stat.fileKey() != null ? stat.fileKey() : stat.creationTime();
  }

  static boolean unwritten(BasicFileAttributes now, BasicFileAttributes was) {
    return now.fileKey() != null || now.lastModifiedTime().equals(was.lastModifiedTime());
  }

  // A file system failure as the SDK's own error, named by its class alone:
  // a platform message holds the path, and a cause is printed with every
  // stack trace, so none is kept.
  static JAVAPACKAGE.core.SdkError failed(Context ctx, String code, String what, Throwable err) {
    return ctx.makeError(code, what + " ("
        + (err == null ? "Error" : err.getClass().getSimpleName()) + ").");
  }

  // The caller's destination, checked before any request: a link or a
  // directory there is refused, and an existing file is kept unless overwrite.
  @Override
  public Object target(Context ctx, Object given, Map<String, Object> opts) {
    Path path = pathOf(given);
    if (path == null) {
      throw ctx.makeError("binary_path_refused", "save() takes the path of the file to write.");
    }
    Path file = path.toAbsolutePath().normalize();
    BasicFileAttributes parent;
    try {
      parent = Files.readAttributes(file.getParent(), BasicFileAttributes.class);
    }
    catch (IOException | RuntimeException err) {
      throw failed(ctx, "binary_path_refused", "The destination's directory cannot be used", err);
    }
    if (!parent.isDirectory()) {
      throw ctx.makeError("binary_path_refused", "The destination's directory is not a directory.");
    }
    BasicFileAttributes stat;
    try {
      stat = Files.readAttributes(file, BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
    }
    catch (NoSuchFileException err) {
      return file;
    }
    catch (IOException err) {
      throw ctx.makeError("binary_path_refused", "The destination cannot be inspected ("
          + err.getClass().getSimpleName() + ").");
    }
    if (stat.isSymbolicLink() || !stat.isRegularFile()) {
      throw ctx.makeError("binary_path_refused", "The destination is a "
          + (stat.isSymbolicLink() ? "link" : stat.isDirectory() ? "directory" : "special file")
          + ", which a download never writes through.");
    }
    if (opts == null || !Boolean.TRUE.equals(opts.get("overwrite"))) {
      throw ctx.makeError("binary_exists",
          "The destination exists; pass overwrite: true to replace it.");
    }
    return file;
  }

  @Override
  public Object directory(Context ctx, Object dir) {
    Path path = pathOf(dir);
    try {
      if (path != null) {
        Path real = path.toRealPath();
        if (Files.isDirectory(real)) {
          return real;
        }
      }
    }
    catch (IOException err) {
      // Refused below.
    }
    throw ctx.makeError("binary_path_refused", "saveInto() takes an existing directory.");
  }

  // A name joined to the directory, which the result must stay inside.
  @Override
  public Object inside(Context ctx, Object dir, String name) {
    Path base = (Path) dir;
    Path file;
    try {
      file = base.resolve(name).normalize();
    }
    catch (RuntimeException err) {
      file = null;
    }
    if (file == null || !base.equals(file.getParent())) {
      throw ctx.makeError("binary_path_refused",
          "The file name does not stay inside the directory.");
    }
    return file;
  }

  // The start of every partial of a destination: its base cut so that the
  // partial's name, 23 bytes longer, stays within 255.
  static String partPrefix(Path file) {
    return "." + JAVAPACKAGE.utility.Binary.cutUtf8(file.getFileName().toString(), 232) + ".";
  }

  private static final java.util.regex.Pattern PART_TAIL =
      java.util.regex.Pattern.compile("^[0-9a-f]{16}\\.part$");

  // A partial opened for a resume, shared with the sink that continues it.
  static final class Kept implements AutoCloseable {
    final Path part;
    final FileChannel channel;
    final Object id;
    final long size;
    final MessageDigest hash;
    private boolean closed = false;

    Kept(Path part, FileChannel channel, Object id, long size, MessageDigest hash) {
      this.part = part;
      this.channel = channel;
      this.id = id;
      this.size = size;
      this.hash = hash;
    }

    @Override
    public synchronized void close() throws IOException {
      if (!this.closed) {
        this.closed = true;
        this.channel.close();
      }
    }
  }

  private static MessageDigest newSha256() {
    try {
      return MessageDigest.getInstance("SHA-256");
    }
    catch (NoSuchAlgorithmException err) {
      throw new IllegalStateException(err);
    }
  }

  private static String base64(MessageDigest hash) {
    try {
      return Base64.getEncoder().encodeToString(((MessageDigest) hash.clone()).digest());
    }
    catch (CloneNotSupportedException err) {
      throw new IllegalStateException(err);
    }
  }

  private static BasicFileAttributes lstat(Path path) {
    try {
      return Files.readAttributes(path, BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
    }
    catch (IOException | RuntimeException err) {
      return null;
    }
  }

  // The name's link count, where the file system reports one (`unix:nlink`
  // is absent on Windows, and there the count is not checked).
  private static int links(Path path) {
    try {
      Object n = Files.getAttribute(path, "unix:nlink", LinkOption.NOFOLLOW_LINKS);
      return n instanceof Number ? ((Number) n).intValue() : 1;
    }
    catch (IOException | RuntimeException err) {
      return 1;
    }
  }

  // The SHA-256 of a file of the given size, read without following a link;
  // null when it cannot be read or holds another count of bytes.
  private static String hashOf(Path path, long size) {
    try (FileChannel channel = FileChannel.open(path, Set.of(StandardOpenOption.READ,
        LinkOption.NOFOLLOW_LINKS))) {
      MessageDigest hash = newSha256();
      ByteBuffer buf = ByteBuffer.allocate(CHUNK);
      long at = 0;
      for (int n; (n = channel.read(buf.clear(), at)) > 0; at += n) {
        hash.update(buf.array(), 0, n);
      }
      return at == size ? base64(hash) : null;
    }
    catch (IOException | RuntimeException err) {
      return null;
    }
  }

  // The partial a resume token names, opened before any request without
  // following a link, then checked: this destination's own, a regular file
  // with one name, holding exactly the bytes the token binds. The JVM gives
  // no attributes of an open channel, so the name is read without following
  // a link before and after the content is hashed through the channel, and
  // must be the same file both times with the channel's size. It exposes no
  // process uid either, so the owner is not compared.
  @Override
  public AutoCloseable resumePart(Context ctx, Object target, Map<String, Object> token) {
    Path file = (Path) target;
    Object name = token.get("part");
    String prefix = partPrefix(file);
    if (!(name instanceof String) || !((String) name).startsWith(prefix)
        || !PART_TAIL.matcher(((String) name).substring(prefix.length())).matches()) {
      throw refused(ctx, "it names no partial file of this destination");
    }
    Path part = file.resolveSibling((String) name);
    FileChannel channel;
    try {
      channel = FileChannel.open(part, Set.of(StandardOpenOption.READ, StandardOpenOption.WRITE,
          LinkOption.NOFOLLOW_LINKS));
    }
    catch (IOException | RuntimeException err) {
      throw refused(ctx, "its partial file cannot be opened ("
          + err.getClass().getSimpleName() + ")");
    }
    try {
      BasicFileAttributes named = lstat(part);
      if (named == null || named.isSymbolicLink() || !named.isRegularFile() || 1 != links(part)
          || channel.size() != named.size()) {
        throw refused(ctx, "its partial file is not a file of this download alone");
      }
      long offset = ((Number) token.get("offset")).longValue();
      if (channel.size() != offset) {
        throw refused(ctx, "its partial file holds " + channel.size() + " bytes, not " + offset);
      }
      MessageDigest hash = newSha256();
      ByteBuffer buf = ByteBuffer.allocate(CHUNK);
      for (long at = 0; at < offset;) {
        buf.clear();
        buf.limit((int) Math.min(CHUNK, offset - at));
        int n = channel.read(buf, at);
        if (n <= 0) {
          break;
        }
        hash.update(buf.array(), 0, n);
        at += n;
      }
      if (!base64(hash).equals(token.get("sha256"))) {
        throw refused(ctx, "its partial file does not hold the bytes it was kept with");
      }
      BasicFileAttributes again = lstat(part);
      if (again == null || !again.isRegularFile()
          || !java.util.Objects.equals(identity(again), identity(named))
          || !unwritten(again, named)) {
        throw refused(ctx, "its partial file is not a file of this download alone");
      }
      return new Kept(part, channel, named.fileKey(), offset, hash);
    }
    catch (IOException | RuntimeException err) {
      try {
        channel.close();
      }
      catch (IOException e) {
        // Refused either way.
      }
      throw err instanceof JAVAPACKAGE.core.SdkError ? (RuntimeException) err
          : refused(ctx, "its partial file cannot be opened (" + err.getClass().getSimpleName()
              + ")");
    }
  }

  private static JAVAPACKAGE.core.SdkError refused(Context ctx, String why) {
    return ctx.makeError("binary_resume_invalid", "The resume token does not fit this download: "
        + why + ".");
  }

  // A temporary file beside the destination, owner-only where the file
  // system has POSIX modes and created afresh, or a kept partial already
  // opened; moved into place whole, removed, or kept for a later resume. A
  // running SHA-256 of what it holds binds a token. Only the file this sink
  // wrote is ever moved into place or removed. Where hard links are
  // unsupported, check and then rename.
  @Override
  public BinaryFeature.Sink sink(Context ctx, Object target, Map<String, Object> opts,
      AutoCloseable given) {
    Path file = (Path) target;
    Kept kept = given instanceof Kept ? (Kept) given : null;
    boolean overwrite = opts != null && Boolean.TRUE.equals(opts.get("overwrite"));
    Path part;
    FileChannel channel;
    Object id;
    if (kept != null) {
      part = kept.part;
      channel = kept.channel;
      id = kept.id;
    }
    else {
      byte[] tag = new byte[8];
      RANDOM.nextBytes(tag);
      part = file.resolveSibling(partPrefix(file) + HexFormat.of().formatHex(tag) + ".part");
      try {
        Set<StandardOpenOption> open = Set.of(StandardOpenOption.CREATE_NEW,
            StandardOpenOption.READ, StandardOpenOption.WRITE);
        channel = part.getFileSystem().supportedFileAttributeViews().contains("posix")
            ? FileChannel.open(part, open, (FileAttribute<?>) PosixFilePermissions.asFileAttribute(
                PosixFilePermissions.fromString("rw-------")))
            : FileChannel.open(part, open);
      }
      catch (IOException err) {
        throw failed(ctx, "binary_path_refused", "The partial file cannot be created", err);
      }
      BasicFileAttributes made = lstat(part);
      if (made == null) {
        try {
          channel.close();
          Files.deleteIfExists(part);
        }
        catch (IOException err) {
          // Refused either way.
        }
        throw ctx.makeError("binary_path_refused", "The partial file cannot be created (Error).");
      }
      id = made.fileKey();
    }
    String created = kept == null ? "binary_path_refused" : "binary_resume_invalid";
    AutoCloseable close = kept != null ? kept : channel;

    return new BinaryFeature.PartSink() {
      private MessageDigest hash = kept != null ? kept.hash : newSha256();
      private long position = kept != null ? kept.size : 0;

      public String part() {
        return part.getFileName().toString();
      }

      public long size() {
        return this.position;
      }

      public void write(byte[] buf, int off, int len) {
        long start = this.position;
        try {
          ByteBuffer data = ByteBuffer.wrap(buf, off, len);
          while (data.hasRemaining()) {
            this.position += pwrite.write(channel, data, this.position);
          }
        }
        catch (IOException err) {
          // A chunk is kept whole or not at all. A partial that cannot be cut back
          // keeps the position and hash of what it holds: where the platform gives
          // no file key, those are what abort() knows it by.
          if (start < this.position) {
            try {
              ftruncate.truncate(channel, start);
              this.position = start;
            }
            catch (IOException again) {
              this.hash.update(buf, off, (int) (this.position - start));
            }
          }
          throw failed(ctx, "binary_path_refused", "The download cannot be written", err);
        }
        this.hash.update(buf, off, len);
      }

      public void truncate() {
        try {
          ftruncate.truncate(channel, 0);
        }
        catch (IOException err) {
          throw failed(ctx, "binary_path_refused", "The download cannot be written", err);
        }
        this.position = 0;
        this.hash = newSha256();
      }

      public String sha256() {
        return base64(this.hash);
      }

      // The partial's bytes so far, for a digest carried over from a token.
      public InputStream read() {
        long end = this.position;
        return new InputStream() {
          private long at = 0;

          @Override
          public int read() throws IOException {
            byte[] one = new byte[1];
            int n = read(one, 0, 1);
            return n < 0 ? -1 : one[0] & 0xff;
          }

          @Override
          public int read(byte[] buf, int off, int len) throws IOException {
            if (end <= this.at) {
              return -1;
            }
            int n = channel.read(ByteBuffer.wrap(buf, off, (int) Math.min(len, end - this.at)),
                this.at);
            if (n <= 0) {
              return -1;
            }
            this.at += n;
            return n;
          }
        };
      }

      public void keep() {
        try {
          channel.force(true);
        }
        catch (IOException err) {
          // Kept as far as it was written.
        }
        shut();
      }

      public void commit() {
        try {
          channel.force(true);
          close.close();
        }
        catch (Exception err) {
          throw failed(ctx, "binary_path_refused", "The download cannot be written", err);
        }
        BasicFileAttributes was = id != null ? null : holding(part);
        if (id != null ? !ours(part) : was == null) {
          throw replaced();
        }
        try {
          place();
        }
        catch (IOException err) {
          throw failed(ctx, "binary_path_refused", "The download cannot be moved into place", err);
        }
        if (id != null ? !ours(file) : !unchanged(lstat(file), was)) {
          try {
            Files.deleteIfExists(file);
          }
          catch (IOException err) {
            // Refused either way.
          }
          throw replaced();
        }
      }

      public void abort() {
        shut();
        if (id != null ? ours(part) : holding(part) != null) {
          try {
            Files.deleteIfExists(part);
          }
          catch (IOException err) {
            // Nothing more can be done for it.
          }
        }
      }

      private void shut() {
        try {
          close.close();
        }
        catch (Exception err) {
          // Closed as far as it can be.
        }
      }

      private boolean ours(Path path) {
        BasicFileAttributes now = lstat(path);
        return now != null && now.isRegularFile() && id.equals(now.fileKey());
      }

      // Where the platform gives no file key (Windows), the partial is held by
      // its content: before the move its bytes hash to what was written, and
      // after it the destination has the size and last write it had then.
      private BasicFileAttributes holding(Path path) {
        BasicFileAttributes now = lstat(path);
        return now != null && now.isRegularFile() && now.size() == this.position
            && sha256().equals(hashOf(path, this.position))
            && unchanged(lstat(path), now) ? now : null;
      }

      private boolean unchanged(BasicFileAttributes now, BasicFileAttributes was) {
        return now != null && now.isRegularFile() && now.size() == was.size()
            && now.lastModifiedTime().equals(was.lastModifiedTime());
      }

      private RuntimeException replaced() {
        return ctx.makeError(created, "The partial file was replaced while it was written.");
      }

      private void place() throws IOException {
        if (overwrite) {
          if (Files.isSymbolicLink(file)
              || (Files.exists(file, LinkOption.NOFOLLOW_LINKS)
                  && !Files.isRegularFile(file, LinkOption.NOFOLLOW_LINKS))) {
            throw ctx.makeError("binary_path_refused",
                "The destination became a link or a directory.");
          }
          Files.move(part, file, StandardCopyOption.REPLACE_EXISTING);
          return;
        }
        try {
          Files.createLink(file, part);
        }
        catch (FileAlreadyExistsException err) {
          throw exists();
        }
        catch (UnsupportedOperationException | FileSystemException err) {
          if (Files.exists(file, LinkOption.NOFOLLOW_LINKS)) {
            throw exists();
          }
          try {
            Files.move(part, file);
          }
          catch (FileAlreadyExistsException again) {
            throw exists();
          }
          return;
        }
        Files.deleteIfExists(part);
      }

      private RuntimeException exists() {
        return ctx.makeError("binary_exists",
            "The destination exists; pass overwrite: true to replace it.");
      }
    };
  }
}
