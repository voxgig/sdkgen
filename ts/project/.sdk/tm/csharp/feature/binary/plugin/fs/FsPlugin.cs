// ProjectName SDK binary feature plugin: fs - path sources, Save() and
// SaveInto(), atomic writes. The only code in the SDK that opens a file.

using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

using Microsoft.Win32.SafeHandles;

using ProjectNameSdk.Util;

namespace ProjectNameSdk.Feature;

public sealed class BinaryFsPlugin : IBinaryFsPlugin
{
    public static readonly BinaryFsPlugin Instance = new();

    public bool FileIdentity => FileStat.Reads;

    public bool FileLinks => FileStat.Counts;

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
        if ("" == rel || "." == rel || ".." == rel || rel.StartsWith(".." + Path.DirectorySeparatorChar, StringComparison.Ordinal) ||
            Path.IsPathRooted(rel) || rel.Contains(Path.DirectorySeparatorChar) ||
            rel.Contains(Path.AltDirectorySeparatorChar))
        {
            throw ctx.MakeError("binary_path_refused", "The file name does not stay inside the directory.");
        }
        return file;
    }

    public IBinarySink Sink(Context ctx, string file, bool overwrite, IDisposable? kept = null)
    {
        return new FileSink(ctx, file, overwrite, kept as Kept);
    }

    internal static ProjectNameError Exists(Context ctx)
    {
        return ctx.MakeError("binary_exists", "The destination exists; pass overwrite: true to replace it.");
    }

    private static readonly Regex PartTail = new("^[0-9a-f]{16}\\.part\\z");

    private const int Chunk = 65536;

    // The platform's write and truncate a sink calls, replaced only by this
    // SDK's own tests.
    private static Action<FileStream, byte[], long> _pwrite =
        (file, chunk, at) => RandomAccess.Write(file.SafeFileHandle, chunk, at);

    private static Action<FileStream, long> _ftruncate = (file, size) => file.SetLength(size);

    // A kept partial opened for a resume: its handle, identity and the hash of
    // what it holds, shared with the sink that continues it.
    internal sealed class Kept : IDisposable
    {
        public required string Part;
        public required FileStream Handle;
        public FileStat.Status? Id;
        public required IncrementalHash Hash;
        public long Size;

        public void Dispose()
        {
            try
            {
                Handle.Dispose();
            }
            catch (Exception)
            {
            }
        }
    }

    // The partial a resume token names, opened before any request and checked
    // on the open handle: this destination's own, never through a link, a
    // regular file with one name, of the process's user, holding exactly the
    // bytes the token binds. Everything after uses the handle.
    public IDisposable ResumePart(Context ctx, string file, Dictionary<string, object?> token)
    {
        ProjectNameError Refused(string why) => ctx.MakeError("binary_resume_invalid",
            "The resume token does not fit this download: " + why + ".");
        var name = token.GetValueOrDefault("part") as string;
        var prefix = PartPrefix(file);
        if (name == null || !name.StartsWith(prefix, StringComparison.Ordinal) ||
            !PartTail.IsMatch(name.Substring(prefix.Length)))
        {
            throw Refused("it names no partial file of this destination");
        }
        var offset = Convert.ToInt64(token["offset"]);
        var part = Path.Combine(Path.GetDirectoryName(file) ?? ".", name);

        // FileStream has no no-follow flag: the name is checked as a regular
        // file just before the open, and held to the opened file after it.
        // The window between the two is the platform's.
        var named = FileStat.Of(part, false);
        if (named is { } n)
        {
            if (0 != n.Errno)
            {
                throw Refused("its partial file cannot be opened (" + SdkUtility.ErrnoName(n.Errno) + ")");
            }
            if (FileStat.Lnk == n.Type)
            {
                throw Refused("its partial file cannot be opened (ELOOP)");
            }
            if (FileStat.Reg != n.Type)
            {
                throw Refused("its partial file is not a file of this download alone");
            }
        }
        else if (new FileInfo(part).LinkTarget != null)
        {
            throw Refused("its partial file cannot be opened (ELOOP)");
        }

        FileStream handle;
        try
        {
            handle = new FileStream(part, new FileStreamOptions
            {
                Mode = FileMode.Open,
                Access = FileAccess.ReadWrite,
                Share = FileShare.None,
                BufferSize = 0,
            });
        }
        catch (Exception err)
        {
            throw Refused("its partial file cannot be opened (" + SdkUtility.ErrorName(err) + ")");
        }
        try
        {
            var held = FileStat.Of(handle.SafeFileHandle);
            if (held is { } h && (0 != h.Errno || FileStat.Reg != h.Type || named is not { } was ||
                !FileStat.Same(h, was)))
            {
                throw Refused("its partial file is not a file of this download alone");
            }
            // Where no link count is read, a second name is not seen: the
            // content hash is what binds the partial there.
            if (FileStat.OwnerOf(handle.SafeFileHandle) is { } owner &&
                (1 != owner.Links || FileStat.Euid() != owner.Uid))
            {
                throw Refused("its partial file is not a file of this download alone");
            }
            if (named == null && new FileInfo(part).LinkTarget != null)
            {
                throw Refused("its partial file is not a file of this download alone");
            }
            var size = handle.Length;
            if (size != offset)
            {
                throw Refused("its partial file holds " + size + " bytes, not " + offset);
            }
            var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            var buf = new byte[Chunk];
            for (long at = 0; at < size;)
            {
                var got = RandomAccess.Read(handle.SafeFileHandle, buf.AsSpan(0, (int)Math.Min(Chunk, size - at)), at);
                if (0 == got)
                {
                    break;
                }
                hash.AppendData(buf, 0, got);
                at += got;
            }
            if (Convert.ToBase64String(hash.GetCurrentHash()) != token.GetValueOrDefault("sha256") as string)
            {
                throw Refused("its partial file does not hold the bytes it was kept with");
            }
            return new Kept { Part = part, Handle = handle, Id = held, Hash = hash, Size = size };
        }
        catch (Exception)
        {
            handle.Dispose();
            throw;
        }
    }

    // A temporary file beside the destination, owner-only and created afresh,
    // or a kept partial already opened, moved into place whole or removed, or
    // kept for a later resume. Writes are positioned, and a running SHA-256 of
    // what the partial holds binds a token. Windows has no file mode: there
    // the creation is exclusive and nothing more.
    private sealed class FileSink : IBinaryPartSink
    {
        private readonly Context _ctx;
        private readonly string _file;
        private readonly string _part;
        private readonly bool _overwrite;
        private readonly bool _resumed;
        private readonly FileStream _out;
        private readonly FileStat.Status? _id;
        private IncrementalHash _hash;
        private long _position;
        private bool _open = true;

        public FileSink(Context ctx, string file, bool overwrite, Kept? kept)
        {
            _ctx = ctx;
            _file = file;
            _overwrite = overwrite;
            if (kept != null)
            {
                _resumed = true;
                _part = kept.Part;
                _out = kept.Handle;
                _id = kept.Id;
                _hash = kept.Hash;
                _position = kept.Size;
                return;
            }
            _part = Path.Combine(Path.GetDirectoryName(file) ?? ".", PartPrefix(file) +
                Convert.ToHexString(RandomNumberGenerator.GetBytes(8)).ToLowerInvariant() + ".part");
            var options = new FileStreamOptions
            {
                Mode = FileMode.CreateNew,
                Access = FileAccess.ReadWrite,
                Share = FileShare.None,
                BufferSize = 0,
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
            _id = FileStat.Of(_out.SafeFileHandle);
            _hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        }

        public string Part => Path.GetFileName(_part);

        public long Size => _position;

        public void Write(byte[] chunk)
        {
            try
            {
                _pwrite(_out, chunk, _position);
            }
            catch (Exception err)
            {
                // A chunk is kept whole or not at all. A partial that cannot be
                // cut back keeps the size of what it holds.
                var held = Held(chunk.Length);
                if (_position < held)
                {
                    try
                    {
                        _ftruncate(_out, _position);
                    }
                    catch (Exception)
                    {
                        _position = held;
                    }
                }
                throw FileStat.Failed(_ctx, "binary_path_refused", "The download cannot be written", err);
            }
            _position += chunk.Length;
            _hash.AppendData(chunk);
        }

        // What the partial holds after a failed write, which reports none of
        // what it wrote: read from the file, else the most it can have left.
        private long Held(int length)
        {
            try
            {
                return RandomAccess.GetLength(_out.SafeFileHandle);
            }
            catch (Exception)
            {
                return _position + length;
            }
        }

        public void Truncate()
        {
            _ftruncate(_out, 0);
            _position = 0;
            _hash.Dispose();
            _hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        }

        public string Sha256() => Convert.ToBase64String(_hash.GetCurrentHash());

        // The partial's bytes so far, for a digest carried over from a token.
        public IEnumerable<byte[]> Read()
        {
            for (long at = 0; at < _position;)
            {
                var buf = new byte[(int)Math.Min(Chunk, _position - at)];
                var got = RandomAccess.Read(_out.SafeFileHandle, buf, at);
                if (0 == got)
                {
                    yield break;
                }
                at += got;
                yield return got == buf.Length ? buf : buf.AsSpan(0, got).ToArray();
            }
        }

        public void Keep()
        {
            try
            {
                _out.Flush(true);
            }
            catch (Exception)
            {
            }
            Close();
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
            if (Ours(_part))
            {
                try
                {
                    File.Delete(_part);
                }
                catch (Exception)
                {
                }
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

        // Only the file this sink wrote is ever moved into place or removed.
        private bool Ours(string path)
        {
            if (FileStat.Of(path, false) is { } now)
            {
                return 0 == now.Errno && FileStat.Reg == now.Type && _id is { } id && FileStat.Same(now, id);
            }
            var info = new FileInfo(path);
            return info.Exists && info.LinkTarget == null;
        }

        private ProjectNameError Replaced() => _ctx.MakeError(_resumed ? "binary_resume_invalid" : "binary_path_refused",
            "The partial file was replaced while it was written.");

        // No hard-link API here: a move that never replaces, else a checked one.
        private void Place()
        {
            if (!Ours(_part))
            {
                throw Replaced();
            }
            Move();
            if (!Ours(_file))
            {
                try
                {
                    File.Delete(_file);
                }
                catch (Exception)
                {
                }
                throw Replaced();
            }
        }

        private void Move()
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

    [DllImport("libc", EntryPoint = "statx", SetLastError = true)]
    private static extern int NativeStatx(int dirfd, [MarshalAs(UnmanagedType.LPUTF8Str)] string path, int flags,
        uint mask, byte[] buf);

    [DllImport("libc", EntryPoint = "geteuid")]
    private static extern uint NativeEuid();

    private const int EmptyPath = 0x1000;
    private const uint OwnerMask = 0x4 | 0x8 | 0x100;

    internal readonly record struct Owner(long Links, long Uid, long Ino);

    private static readonly Lazy<bool> Trusted = new(Layout, LazyThreadSafetyMode.ExecutionAndPublication);

    private static bool _counts;

    internal static bool Reads => !OperatingSystem.IsWindows() && Trusted.Value;

    internal static bool Counts => Reads && _counts;

    private static Status? Call(Func<byte[], int> stat)
    {
        if (!Reads)
        {
            return null;
        }
        return Raw(stat);
    }

    // The status layout is the runtime's own, not a contract: a runtime that
    // moves a field would read a wrong type or an inode of 0, which Same takes
    // for any file. So the layout is tried on files whose answers are known,
    // and where one answer is wrong the managed checks stand, as on Windows.
    private static bool Layout()
    {
        if (OperatingSystem.IsWindows())
        {
            return false;
        }
        const int size = 4099;
        var tmp = Path.GetTempPath();
        var stem = Path.Combine(tmp, ".filestat." + Convert.ToHexString(RandomNumberGenerator.GetBytes(8)));
        var a = stem + ".a";
        var b = stem + ".b";
        try
        {
            if (Raw(buf => NativeStat(tmp, buf)) is not { Errno: 0, Type: Dir })
            {
                return false;
            }
            using (var fa = new FileStream(a, FileMode.CreateNew, FileAccess.ReadWrite))
            using (var fb = new FileStream(b, FileMode.CreateNew, FileAccess.ReadWrite))
            {
                fa.Write(new byte[size]);
                fa.Flush();
                fb.WriteByte(1);
                fb.Flush();
                var named = Raw(buf => NativeLStat(a, buf));
                var held = Raw(buf => NativeFStat(fa.SafeFileHandle, buf));
                var other = Raw(buf => NativeFStat(fb.SafeFileHandle, buf));
                var holds = named is { Errno: 0, Type: Reg, Size: size } n &&
                    held is { Errno: 0, Type: Reg, Size: size } h &&
                    other is { Errno: 0, Type: Reg } o &&
                    0 != n.Ino && n.Dev == h.Dev && n.Ino == h.Ino && o.Ino != n.Ino;
                try
                {
                    _counts = holds && RawOwner(fa.SafeFileHandle) is { Links: 1 } owner &&
                        owner.Ino == named!.Value.Ino && owner.Uid == Euid();
                }
                catch (Exception)
                {
                    _counts = false;
                }
                return holds;
            }
        }
        catch (Exception)
        {
            return false;
        }
        finally
        {
            foreach (var f in new[] { a, b })
            {
                try
                {
                    File.Delete(f);
                }
                catch (Exception)
                {
                }
            }
        }
    }

    private static Status? Raw(Func<byte[], int> stat)
    {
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

    // The link count and owner of an open file, through statx, whose layout is
    // the kernel's own; null where there is no statx or the status shim is
    // not trusted.
    internal static Owner? OwnerOf(SafeFileHandle handle)
    {
        return Counts ? RawOwner(handle) : null;
    }

    private static Owner? RawOwner(SafeFileHandle handle)
    {
        if (!OperatingSystem.IsLinux())
        {
            return null;
        }
        var buf = new byte[256];
        var added = false;
        try
        {
            handle.DangerousAddRef(ref added);
            if (0 != NativeStatx((int)handle.DangerousGetHandle(), "", EmptyPath, OwnerMask, buf))
            {
                return null;
            }
        }
        catch (Exception err) when (err is DllNotFoundException or EntryPointNotFoundException)
        {
            return null;
        }
        finally
        {
            if (added)
            {
                handle.DangerousRelease();
            }
        }
        if (OwnerMask != (BitConverter.ToUInt32(buf, 0) & OwnerMask))
        {
            return null;
        }
        return new Owner(BitConverter.ToUInt32(buf, 16), BitConverter.ToUInt32(buf, 20),
            (long)BitConverter.ToUInt64(buf, 32));
    }

    internal static long Euid() => NativeEuid();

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
    public override IEnumerable<byte[]> Open(Context ctx) => OpenAt(ctx, 0);

    public override IEnumerable<byte[]> OpenAt(Context ctx, long offset)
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
            file.Position = offset;
            var left = _size - offset;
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
