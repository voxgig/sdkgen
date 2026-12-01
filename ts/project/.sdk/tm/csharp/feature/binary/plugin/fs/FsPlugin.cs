// ProjectName SDK binary feature plugin: fs - path sources, Save() and
// SaveInto(), atomic writes. The only code in the SDK that opens a file.

using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;

using Microsoft.Win32.SafeHandles;

using ProjectNameSdk.Util;

namespace ProjectNameSdk.Feature;

public sealed class BinaryFsPlugin : IBinaryFsPlugin
{
    public static readonly BinaryFsPlugin Instance = new();

    public BinarySourceBase Source(Context ctx, object? path, string? name, string? type)
    {
        return new BinaryPathSource(ctx, path, name, type);
    }

    // The caller's destination, checked whole before any request: its
    // directory must be one, and a link, a directory or a special file there
    // is refused; an existing file is kept unless overwrite.
    public string Target(Context ctx, string? path, bool overwrite)
    {
        if (string.IsNullOrEmpty(path))
        {
            throw ctx.MakeError("binary_path_refused", "Save() takes the path of the file to write.");
        }
        var file = Path.GetFullPath(path);
        var parent = Path.GetDirectoryName(file) ?? file;
        if (FileStat.Of(parent, true) is { } dir)
        {
            if (0 != dir.Errno)
            {
                throw FileStat.Failed(ctx, "binary_path_refused", "The destination's directory cannot be used",
                    dir.Errno);
            }
            if (FileStat.Dir != dir.Type)
            {
                throw ctx.MakeError("binary_path_refused", "The destination's directory is not a directory.");
            }
        }
        else if (!Directory.Exists(parent))
        {
            throw File.Exists(parent)
                ? ctx.MakeError("binary_path_refused", "The destination's directory is not a directory.")
                : ctx.MakeError("binary_path_refused", "The destination's directory cannot be used (ENOENT).");
        }
        if (255 < Encoding.UTF8.GetByteCount(Path.GetFileName(file)))
        {
            throw ctx.MakeError("binary_path_refused", "The destination cannot be inspected (ENAMETOOLONG).");
        }

        var kind = FileStat.Kind(file);
        if (kind is null)
        {
            return file;
        }
        if ("" != kind)
        {
            throw ctx.MakeError("binary_path_refused", "The destination is a " + kind +
                ", which a download never writes through.");
        }
        if (!overwrite)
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
        if ("" == rel || "." == rel || ".." == rel || rel.StartsWith(".." + Path.DirectorySeparatorChar) ||
            Path.IsPathRooted(rel) || rel.Contains(Path.DirectorySeparatorChar) ||
            rel.Contains(Path.AltDirectorySeparatorChar))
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

        public FileSink(Context ctx, string file, bool overwrite)
        {
            _ctx = ctx;
            _file = file;
            _overwrite = overwrite;
            _part = Path.Combine(Path.GetDirectoryName(file) ?? ".", PartPrefix(file) +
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
            try
            {
                _out = new FileStream(_part, options);
            }
            catch (Exception err)
            {
                throw FileStat.Failed(ctx, "binary_path_refused", "The partial file cannot be created", err);
            }
        }

        public void Write(byte[] chunk)
        {
            try
            {
                _out.Write(chunk, 0, chunk.Length);
            }
            catch (Exception err)
            {
                throw FileStat.Failed(_ctx, "binary_path_refused", "The download cannot be written", err);
            }
        }

        public void Commit()
        {
            try
            {
                _out.Flush(true);
                Close();
            }
            catch (Exception err)
            {
                throw FileStat.Failed(_ctx, "binary_path_refused", "The download cannot be written", err);
            }
            Place();
        }

        public void Abort()
        {
            try
            {
                Close();
            }
            catch (Exception)
            {
            }
            try
            {
                File.Delete(_part);
            }
            catch (Exception)
            {
            }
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
            var kind = FileStat.Kind(_file);
            try
            {
                if (_overwrite)
                {
                    if (kind is { Length: > 0 })
                    {
                        throw _ctx.MakeError("binary_path_refused", "The destination became a link or a directory.");
                    }
                    File.Move(_part, _file, true);
                    return;
                }
                if (kind != null)
                {
                    throw Exists(_ctx);
                }
                File.Move(_part, _file, false);
            }
            catch (ProjectNameError)
            {
                throw;
            }
            catch (IOException) when (!_overwrite && FileStat.Kind(_file) != null)
            {
                throw Exists(_ctx);
            }
            catch (Exception err)
            {
                throw FileStat.Failed(_ctx, "binary_path_refused", "The download cannot be moved into place", err);
            }
        }
    }

    // The start of every partial of a destination.
    internal static string PartPrefix(string file)
    {
        return "." + SdkUtility.CutUtf8(Path.GetFileName(file), 232) + ".";
    }
}

// The type and identity of a file, without following a final link unless
// asked to. .NET reads them through its own native shim, whose status layout
// begins Flags, Mode, Uid, Gid, Size and holds Dev and Ino at fixed offsets;
// Windows has no such shim, and there the managed checks stand.
internal static class FileStat
{
    internal const int Fifo = 0x1000;
    internal const int Chr = 0x2000;
    internal const int Dir = 0x4000;
    internal const int Reg = 0x8000;
    internal const int Lnk = 0xA000;
    internal const int Blk = 0x6000;
    internal const int Sock = 0xC000;

    internal readonly record struct Status(int Errno, int Type, long Size, long Dev, long Ino);

    [DllImport("libSystem.Native", EntryPoint = "SystemNative_LStat", SetLastError = true)]
    private static extern int NativeLStat([MarshalAs(UnmanagedType.LPUTF8Str)] string path, byte[] buf);

    [DllImport("libSystem.Native", EntryPoint = "SystemNative_Stat", SetLastError = true)]
    private static extern int NativeStat([MarshalAs(UnmanagedType.LPUTF8Str)] string path, byte[] buf);

    [DllImport("libSystem.Native", EntryPoint = "SystemNative_FStat", SetLastError = true)]
    private static extern int NativeFStat(SafeFileHandle fd, byte[] buf);

    private static Status? Call(Func<byte[], int> stat)
    {
        if (OperatingSystem.IsWindows())
        {
            return null;
        }
        var buf = new byte[256];
        try
        {
            if (0 != stat(buf))
            {
                return new Status(Math.Max(1, Marshal.GetLastPInvokeError()), 0, 0, 0, 0);
            }
        }
        catch (Exception err) when (err is DllNotFoundException or EntryPointNotFoundException)
        {
            return null;
        }
        return new Status(0, BitConverter.ToInt32(buf, 4) & 0xF000, BitConverter.ToInt64(buf, 16),
            BitConverter.ToInt64(buf, 88), BitConverter.ToInt64(buf, 104));
    }

    internal static Status? Of(string path, bool follow)
    {
        return Call(buf => follow ? NativeStat(path, buf) : NativeLStat(path, buf));
    }

    internal static Status? Of(SafeFileHandle handle)
    {
        return Call(buf => NativeFStat(handle, buf));
    }

    // An inode of 0 is a platform with none.
    internal static bool Same(Status a, Status b)
    {
        return 0 == a.Ino || 0 == b.Ino || (a.Dev == b.Dev && a.Ino == b.Ino);
    }

    // Null where nothing is there, "" for a regular file, else what is there.
    internal static string? Kind(string path)
    {
        if (Of(path, false) is { } st)
        {
            if (0 != st.Errno)
            {
                return null;
            }
            return st.Type switch
            {
                Reg => "",
                Lnk => "link",
                Dir => "directory",
                _ => "special file",
            };
        }
        var info = new FileInfo(path);
        if (info.LinkTarget != null)
        {
            return "link";
        }
        if (Directory.Exists(path))
        {
            return "directory";
        }
        if (!info.Exists)
        {
            return null;
        }
        return 0 != (info.Attributes & (FileAttributes.Device | FileAttributes.ReparsePoint)) ? "special file" : "";
    }

    // A file system failure as the SDK's own error, named by its errno alone:
    // a platform message holds the path. The cause is kept, unserialised.
    internal static ProjectNameError Failed(Context ctx, string code, string what, Exception err)
    {
        var failed = ctx.MakeError(code, what + " (" + SdkUtility.ErrorName(err) + ").");
        failed.Cause = err;
        return failed;
    }

    internal static ProjectNameError Failed(Context ctx, string code, string what, int errno)
    {
        return ctx.MakeError(code, what + " (" + SdkUtility.ErrnoName(errno) + ").");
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
    private readonly FileStat.Status? _id;

    public BinaryPathSource(Context ctx, object? path, string? name, string? type)
        : base("path", name ?? (path is string p ? Path.GetFileName(p) : null), type)
    {
        if (path is not string file || "" == file)
        {
            throw ctx.MakeError("binary_source_refused", "BinarySource.Path() takes the path of a file.");
        }
        _path = file;
        _id = FileStat.Of(file, true);
        if (_id is { } st)
        {
            if (0 != st.Errno)
            {
                throw ctx.MakeError("binary_source_refused", "The file given to BinarySource.Path() cannot be read.");
            }
            if (FileStat.Reg != st.Type)
            {
                throw ctx.MakeError("binary_source_refused", "The path given to BinarySource.Path() is not a file.");
            }
            _size = st.Size;
            return;
        }
        if (Directory.Exists(file) || "special file" == FileStat.Kind(file))
        {
            throw ctx.MakeError("binary_source_refused", "The path given to BinarySource.Path() is not a file.");
        }
        var info = new FileInfo(file);
        if (!info.Exists)
        {
            throw ctx.MakeError("binary_source_refused", "The file given to BinarySource.Path() cannot be read.");
        }
        _size = info.Length;
    }

    public override long? Size => _size;

    public override bool Replayable => true;

    // .NET has no non-blocking open: the file is checked as a regular file
    // just before it is opened, and the window between the two is the
    // platform's. The open handle is checked again.
    public override IEnumerable<byte[]> Open(Context ctx)
    {
        if (FileStat.Of(_path, true) is { } now)
        {
            if (0 != now.Errno)
            {
                throw FileStat.Failed(ctx, "binary_source_refused", "The file given to BinarySource.Path() " +
                    "cannot be opened", now.Errno);
            }
            if (FileStat.Reg != now.Type)
            {
                throw Moved(ctx);
            }
        }
        FileStream file;
        try
        {
            file = new FileStream(_path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        }
        catch (Exception err)
        {
            throw FileStat.Failed(ctx, "binary_source_refused", "The file given to BinarySource.Path() " +
                "cannot be opened", err);
        }
        using (file)
        {
            if (FileStat.Of(file.SafeFileHandle) is { Errno: 0 } held &&
                (FileStat.Reg != held.Type || _id is not { } named || !FileStat.Same(held, named)))
            {
                throw Moved(ctx);
            }
            if (file.Length != _size)
            {
                throw Changed(ctx);
            }
            var left = _size;
            while (0 < left)
            {
                var buf = new byte[Math.Min(Chunk, left)];
                var n = ReadSome(ctx, file, buf);
                if (0 == n)
                {
                    throw Changed(ctx);
                }
                left -= n;
                yield return n == buf.Length ? buf : buf.AsSpan(0, n).ToArray();
            }
        }
    }

    private static int ReadSome(Context ctx, FileStream file, byte[] buf)
    {
        try
        {
            return file.Read(buf, 0, buf.Length);
        }
        catch (Exception err)
        {
            throw FileStat.Failed(ctx, "binary_source_refused", "The file given to BinarySource.Path() " +
                "cannot be read", err);
        }
    }

    private static ProjectNameError Changed(Context ctx)
    {
        return ctx.MakeError("binary_source_refused", "The file given to BinarySource.Path() " +
            "changed size since it was named.");
    }

    private static ProjectNameError Moved(Context ctx)
    {
        return ctx.MakeError("binary_source_refused", "The path given to BinarySource.Path() is no longer " +
            "the file it named.");
    }
}
