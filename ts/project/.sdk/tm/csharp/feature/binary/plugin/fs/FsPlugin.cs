// ProjectName SDK binary feature plugin: fs - path sources, Save() and
// SaveInto(), atomic writes. The only code in the SDK that opens a file.

using System.Security.Cryptography;
using System.Text.Json.Serialization;

namespace ProjectNameSdk.Feature;

public sealed class BinaryFsPlugin : IBinaryFsPlugin
{
    public static readonly BinaryFsPlugin Instance = new();

    public BinarySourceBase Source(Context ctx, object? path, string? name, string? type)
    {
        return new BinaryPathSource(ctx, path, name, type);
    }

    // The caller's destination, checked before any request: a link or a
    // directory there is refused, and an existing file is kept unless overwrite.
    public string Target(Context ctx, string? path, bool overwrite)
    {
        if (string.IsNullOrEmpty(path))
        {
            throw ctx.MakeError("binary_path_refused", "Save() takes the path of the file to write.");
        }
        var file = Path.GetFullPath(path);
        var info = new FileInfo(file);
        if (info.LinkTarget != null || Directory.Exists(file) ||
            (info.Exists && 0 != (info.Attributes & FileAttributes.Device)))
        {
            throw ctx.MakeError("binary_path_refused", "The destination is a " +
                (info.LinkTarget != null ? "link" : Directory.Exists(file) ? "directory" : "special file") +
                ", which a download never writes through.");
        }
        if (info.Exists && !overwrite)
        {
            throw Exists(ctx);
        }
        return file;
    }

    public string Folder(Context ctx, string? dir)
    {
        if (!string.IsNullOrEmpty(dir) && Directory.Exists(dir))
        {
            var full = Path.GetFullPath(dir);
            return new DirectoryInfo(full).ResolveLinkTarget(true)?.FullName ?? full;
        }
        throw ctx.MakeError("binary_path_refused", "SaveInto() takes an existing directory.");
    }

    // A name joined to the directory, which the result must stay inside.
    public string Inside(Context ctx, string dir, string name)
    {
        var file = Path.GetFullPath(Path.Combine(dir, name));
        var rel = Path.GetRelativePath(dir, file);
        if ("" == rel || "." == rel || rel.StartsWith("..") || Path.IsPathRooted(rel) ||
            rel.Contains(Path.DirectorySeparatorChar) || rel.Contains(Path.AltDirectorySeparatorChar))
        {
            throw ctx.MakeError("binary_path_refused", "The file name does not stay inside the directory.");
        }
        return file;
    }

    public IBinarySink Sink(Context ctx, string file, bool overwrite)
    {
        return new FileSink(ctx, file, overwrite);
    }

    internal static ProjectNameError Exists(Context ctx)
    {
        return ctx.MakeError("binary_exists", "The destination exists; pass overwrite: true to replace it.");
    }

    // A temporary file beside the destination, owner-only and created afresh,
    // moved into place whole or removed. Windows has no file mode: there the
    // creation is exclusive and nothing more.
    private sealed class FileSink : IBinarySink
    {
        private readonly Context _ctx;
        private readonly string _file;
        private readonly string _part;
        private readonly bool _overwrite;
        private readonly FileStream _out;
        private bool _open = true;

        // The partial's name stays within the file system's name limit, cut at a character.
        private static string CutUtf8(string text, int max)
        {
            var out_ = new System.Text.StringBuilder();
            var size = 0;
            foreach (var rune in text.EnumerateRunes())
            {
                size += rune.Utf8SequenceLength;
                if (max < size)
                {
                    break;
                }
                out_.Append(rune.ToString());
            }
            return out_.ToString();
        }

        public FileSink(Context ctx, string file, bool overwrite)
        {
            _ctx = ctx;
            _file = file;
            _overwrite = overwrite;
            _part = Path.Combine(Path.GetDirectoryName(file) ?? ".", "." + CutUtf8(Path.GetFileName(file), 232) + "." +
                Convert.ToHexString(RandomNumberGenerator.GetBytes(8)).ToLowerInvariant() + ".part");
            var options = new FileStreamOptions
            {
                Mode = FileMode.CreateNew,
                Access = FileAccess.Write,
                Share = FileShare.None,
            };
            if (!OperatingSystem.IsWindows())
            {
                options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
            }
            _out = new FileStream(_part, options);
        }

        public void Write(byte[] chunk) => _out.Write(chunk, 0, chunk.Length);

        public void Commit()
        {
            _out.Flush(true);
            Close();
            Place();
        }

        public void Abort()
        {
            Close();
            File.Delete(_part);
        }

        private void Close()
        {
            if (_open)
            {
                _open = false;
                _out.Dispose();
            }
        }

        // No hard-link API here: a move that never replaces, else a checked one.
        private void Place()
        {
            var info = new FileInfo(_file);
            if (_overwrite)
            {
                if (info.LinkTarget != null || Directory.Exists(_file))
                {
                    throw _ctx.MakeError("binary_path_refused", "The destination became a link or a directory.");
                }
                File.Move(_part, _file, true);
                return;
            }
            if (info.Exists || info.LinkTarget != null)
            {
                throw Exists(_ctx);
            }
            try
            {
                File.Move(_part, _file, false);
            }
            catch (IOException) when (File.Exists(_file))
            {
                throw Exists(_ctx);
            }
        }
    }
}

// A local file the caller named in their own code. The only reader of a path
// in the SDK: a string anywhere else is content.
[JsonConverter(typeof(BinarySourceJson))]
public sealed class BinaryPathSource : BinarySourceBase
{
    private const int Chunk = 65536;

    private readonly string _path;
    private readonly long _size;

    public BinaryPathSource(Context ctx, object? path, string? name, string? type)
        : base("path", name ?? (path is string p ? Path.GetFileName(p) : null), type)
    {
        if (path is not string file || "" == file)
        {
            throw ctx.MakeError("binary_source_refused", "BinarySource.Path() takes the path of a file.");
        }
        if (Directory.Exists(file))
        {
            throw ctx.MakeError("binary_source_refused", "The path given to BinarySource.Path() is not a file.");
        }
        var info = new FileInfo(file);
        if (!info.Exists)
        {
            throw ctx.MakeError("binary_source_refused", "The file given to BinarySource.Path() cannot be read.");
        }
        _path = file;
        _size = info.Length;
    }

    public override long? Size => _size;

    public override bool Replayable => true;

    public override IEnumerable<byte[]> Open(Context ctx)
    {
        using var file = new FileStream(_path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        if (file.Length != _size)
        {
            throw Changed(ctx);
        }
        var left = _size;
        while (0 < left)
        {
            var buf = new byte[Math.Min(Chunk, left)];
            var n = file.Read(buf, 0, buf.Length);
            if (0 == n)
            {
                throw Changed(ctx);
            }
            left -= n;
            yield return n == buf.Length ? buf : buf.AsSpan(0, n).ToArray();
        }
    }

    private static ProjectNameError Changed(Context ctx)
    {
        return ctx.MakeError("binary_source_refused", "The file given to BinarySource.Path() " +
            "changed size since it was named.");
    }
}
