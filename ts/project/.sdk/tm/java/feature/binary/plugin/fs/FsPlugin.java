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
import java.security.SecureRandom;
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
    // just before the open, and the open file after it, by its identity (the
    // file key, else its creation time) and size. The window between is the
    // platform's.
    @Override
    public InputStream open(Context ctx) {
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
      long expected = this.size;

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
  // else its creation time.
  static Object identity(BasicFileAttributes stat) {
    return stat.fileKey() != null ? stat.fileKey() : stat.creationTime();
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
    return "." + JAVAPACKAGE.utility.Sources.cutUtf8(file.getFileName().toString(), 232) + ".";
  }

  // A temporary file beside the destination, owner-only where the file
  // system has POSIX modes and created afresh, moved into place whole or
  // removed. Where hard links are unsupported, check and then rename.
  @Override
  public BinaryFeature.Sink sink(Context ctx, Object target, Map<String, Object> opts) {
    Path file = (Path) target;
    byte[] tag = new byte[8];
    RANDOM.nextBytes(tag);
    Path part = file.resolveSibling(partPrefix(file) + HexFormat.of().formatHex(tag) + ".part");
    boolean overwrite = opts != null && Boolean.TRUE.equals(opts.get("overwrite"));
    FileChannel channel;
    try {
      Set<StandardOpenOption> open = Set.of(StandardOpenOption.CREATE_NEW,
          StandardOpenOption.WRITE);
      channel = part.getFileSystem().supportedFileAttributeViews().contains("posix")
          ? FileChannel.open(part, open, (FileAttribute<?>) PosixFilePermissions.asFileAttribute(
              PosixFilePermissions.fromString("rw-------")))
          : FileChannel.open(part, open);
    }
    catch (IOException err) {
      throw failed(ctx, "binary_path_refused", "The partial file cannot be created", err);
    }

    return new BinaryFeature.Sink() {
      public void write(byte[] buf, int off, int len) {
        try {
          ByteBuffer data = ByteBuffer.wrap(buf, off, len);
          while (data.hasRemaining()) {
            channel.write(data);
          }
        }
        catch (IOException err) {
          throw failed(ctx, "binary_path_refused", "The download cannot be written", err);
        }
      }

      public void commit() {
        try {
          channel.force(true);
          channel.close();
        }
        catch (IOException err) {
          throw failed(ctx, "binary_path_refused", "The download cannot be written", err);
        }
        try {
          place();
        }
        catch (IOException err) {
          throw failed(ctx, "binary_path_refused", "The download cannot be moved into place", err);
        }
      }

      public void abort() {
        try {
          channel.close();
        }
        catch (IOException err) {
          // The partial is removed either way.
        }
        try {
          Files.deleteIfExists(part);
        }
        catch (IOException err) {
          // Nothing more can be done for it.
        }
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
