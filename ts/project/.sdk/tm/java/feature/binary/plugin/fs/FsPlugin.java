package JAVAPACKAGE.feature.binary.plugin.fs;

import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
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

    @Override
    public InputStream open(Context ctx) {
      InputStream file;
      try {
        if (Files.size(this.path) != this.size) {
          throw changed(ctx);
        }
        file = Files.newInputStream(this.path);
      }
      catch (IOException err) {
        throw ctx.makeError("binary_source_refused",
            "The file given to binary.path() cannot be read.");
      }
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
          int n = file.read(buf, off, (int) Math.min(Math.min(len, CHUNK), this.left));
          if (n <= 0) {
            throw changed(ctx);
          }
          this.left -= n;
          return n;
        }

        @Override
        public void close() throws IOException {
          file.close();
        }
      };
    }

    private static RuntimeException changed(Context ctx) {
      return ctx.makeError("binary_source_refused", "The file given to binary.path() "
          + "changed size since it was named.");
    }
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

  // The longest prefix of text within max bytes of UTF-8, whole characters
  // only: the partial's name is the base plus 23 bytes, within 255.
  private static String cutUtf8(String text, int max) {
    int bytes = 0;
    int end = 0;
    while (end < text.length()) {
      int cp = text.codePointAt(end);
      int size = new String(Character.toChars(cp))
          .getBytes(java.nio.charset.StandardCharsets.UTF_8).length;
      if (max < bytes + size) {
        break;
      }
      bytes += size;
      end += Character.charCount(cp);
    }
    return text.substring(0, end);
  }

  // A temporary file beside the destination, owner-only where the file
  // system has POSIX modes and created afresh, moved into place whole or
  // removed. Where hard links are unsupported, check and then rename.
  @Override
  public BinaryFeature.Sink sink(Context ctx, Object target, Map<String, Object> opts) {
    Path file = (Path) target;
    byte[] tag = new byte[8];
    RANDOM.nextBytes(tag);
    Path part = file.resolveSibling("." + cutUtf8(file.getFileName().toString(), 232) + "."
        + HexFormat.of().formatHex(tag) + ".part");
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
      throw ctx.makeError("binary_path_refused", "The file cannot be created beside its "
          + "destination (" + err.getClass().getSimpleName() + ").");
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
          throw new UncheckedIOException(err);
        }
      }

      public void commit() {
        try {
          channel.force(true);
          channel.close();
          place();
        }
        catch (IOException err) {
          throw new UncheckedIOException(err);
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
