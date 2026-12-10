// ProjectName SDK binary feature plugin: fs - path sources, save() and
// saveInto(), atomic writes. The only code in the SDK that opens a file.

import Foundation

extension BinaryPlugin {
  public static let fs: BinaryPlugin = {
    var plugin = BinaryPlugin(name: "fs")
    plugin.source = { ctx, from, _, name, type in
      try PathSource(ctx, from, name, type)
    }
    plugin.target = { ctx, path, overwrite in
      try fsTarget(ctx, path, overwrite)
    }
    plugin.folder = { ctx, dir in
      try fsFolder(ctx, dir)
    }
    plugin.inside = { ctx, dir, name in
      try fsInside(ctx, dir, name)
    }
    plugin.fileSink = { ctx, file, overwrite in
      let out = try fsPartSink(ctx, file, overwrite, nil)
      return (write: out.write, commit: out.commit, abort: out.abort)
    }
    plugin.partSink = { ctx, file, overwrite, kept in
      try fsPartSink(ctx, file, overwrite, kept)
    }
    plugin.resumePart = { ctx, file, token in
      try fsResumePart(ctx, file, token)
    }
    return plugin
  }()

  // What is at a path, its final component not followed.
  private static func fsKind(_ path: String) -> FileAttributeType? {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
      return nil
    }
    return attrs[.type] as? FileAttributeType
  }

  static func fsExists(_ ctx: Context) -> ProjectNameError {
    return ctx.makeError("binary_exists", "The destination exists; pass overwrite: true to replace it.")
  }

  // An errno by its name alone: a platform message holds the path.
  static func errnoName(_ code: Int32) -> String {
    switch code {
    case ENOENT: return "ENOENT"
    case ENOTDIR: return "ENOTDIR"
    case ENAMETOOLONG: return "ENAMETOOLONG"
    case EACCES: return "EACCES"
    case EPERM: return "EPERM"
    case EEXIST: return "EEXIST"
    case EISDIR: return "EISDIR"
    case ELOOP: return "ELOOP"
    case ENOSPC: return "ENOSPC"
    case EDQUOT: return "EDQUOT"
    case EROFS: return "EROFS"
    case EXDEV: return "EXDEV"
    case EIO: return "EIO"
    case EMLINK: return "EMLINK"
    case EBUSY: return "EBUSY"
    case EINVAL: return "EINVAL"
    case EBADF: return "EBADF"
    case ENXIO: return "ENXIO"
    case EMFILE: return "EMFILE"
    case ENFILE: return "ENFILE"
    case EFBIG: return "EFBIG"
    default: return "Error"
    }
  }

  // A file system failure as the SDK's own error, named by its errno alone.
  // The errno is kept as the cause, which no record serialises.
  static func failed(_ ctx: Context, _ code: String, _ what: String, _ number: Int32) -> ProjectNameError {
    let err = ctx.makeError(code, what + " (" + errnoName(number) + ").")
    err.cause = Int(number)
    return err
  }

  // The kind of an lstat or fstat: the file type bits of its mode.
  static func modeKind<T: BinaryInteger>(_ mode: T) -> Int {
    return Int(mode) & 0o170000
  }

  static let regularKind = 0o100000
  static let directoryKind = 0o040000
  static let linkKind = 0o120000

  // The caller's destination, checked whole before any request: its parent a
  // directory, its name one the file system holds, and no link, directory or
  // special file there; an existing file is kept unless overwrite.
  static func fsTarget(_ ctx: Context, _ path: String, _ overwrite: Bool) throws -> String {
    if path.isEmpty {
      throw ctx.makeError("binary_path_refused", "save() takes the path of the file to write.")
    }
    let file = URL(fileURLWithPath: path).standardizedFileURL.path
    let parent = URL(fileURLWithPath: file).deletingLastPathComponent().path
    var info = stat()
    if 0 != stat(parent, &info) {
      throw failed(ctx, "binary_path_refused", "The destination's directory cannot be used", errno)
    }
    if modeKind(info.st_mode) != directoryKind {
      throw ctx.makeError("binary_path_refused", "The destination's directory is not a directory.")
    }
    if 255 < URL(fileURLWithPath: file).lastPathComponent.utf8.count {
      throw ctx.makeError("binary_path_refused", "The destination cannot be inspected (ENAMETOOLONG).")
    }
    if 0 != lstat(file, &info) {
      let number = errno
      if number == ENOENT {
        return file
      }
      throw ctx.makeError("binary_path_refused", "The destination cannot be inspected (" +
        errnoName(number) + ").")
    }
    let kind = modeKind(info.st_mode)
    if kind != regularKind {
      throw ctx.makeError("binary_path_refused", "The destination is a " +
        (kind == linkKind ? "link" : kind == directoryKind ? "directory" : "special file") +
        ", which a download never writes through.")
    }
    if !overwrite {
      throw fsExists(ctx)
    }
    return file
  }

  static func fsFolder(_ ctx: Context, _ dir: String) throws -> String {
    let real = URL(fileURLWithPath: dir).resolvingSymlinksInPath().standardizedFileURL.path
    var isDir: ObjCBool = false
    if !dir.isEmpty, FileManager.default.fileExists(atPath: real, isDirectory: &isDir), isDir.boolValue {
      return real
    }
    throw ctx.makeError("binary_path_refused", "saveInto() takes an existing directory.")
  }

  // A name joined to the directory, which the result must stay inside.
  static func fsInside(_ ctx: Context, _ dir: String, _ name: String) throws -> String {
    let file = URL(fileURLWithPath: dir).appendingPathComponent(name).standardizedFileURL.path
    let parent = URL(fileURLWithPath: file).deletingLastPathComponent().standardizedFileURL.path
    let base = URL(fileURLWithPath: file).lastPathComponent
    if name.contains("/") || name == "." || name == ".." || base != name ||
      parent != URL(fileURLWithPath: dir).standardizedFileURL.path
    {
      throw ctx.makeError("binary_path_refused", "The file name does not stay inside the directory.")
    }
    return file
  }

  // The start of every partial of a destination.
  static func partPrefix(_ file: String) -> String {
    return "." + cutUtf8(URL(fileURLWithPath: file).lastPathComponent, 232) + "."
  }

  // Sixteen lowercase hex digits and `.part`, after the prefix.
  static func partTail(_ tail: [UInt8]) -> Bool {
    let suffix = Array(".part".utf8)
    guard tail.count == 16 + suffix.count, Array(tail[16...]) == suffix else {
      return false
    }
    return tail[0..<16].allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
  }

  // No inode on either side (a platform with none) counts as the same file.
  static func sameFile(_ device: UInt64, _ inode: UInt64, _ otherDevice: UInt64, _ otherInode: UInt64) -> Bool {
    return 0 == inode || 0 == otherInode || (device == otherDevice && inode == otherInode)
  }

  // The partial a resume token names, opened before any request and checked
  // on the open descriptor: this destination's own, never through a link, a
  // regular file with one name, of the process's user, holding exactly the
  // bytes the token binds. Everything after uses the descriptor.
  static func fsResumePart(_ ctx: Context, _ file: String, _ token: VMap) throws -> Kept {
    func refused(_ why: String) -> ProjectNameError {
      return ctx.makeError("binary_resume_invalid", "The resume token does not fit this download: " + why + ".")
    }
    let prefix = Array(partPrefix(file).utf8)
    guard let name = token.entries["part"]?.asString, Array(name.utf8).starts(with: prefix),
      partTail(Array(Array(name.utf8)[prefix.count...]))
    else {
      throw refused("it names no partial file of this destination")
    }
    let part = URL(fileURLWithPath: file).deletingLastPathComponent().appendingPathComponent(name).path
    let offset = token.entries["offset"]?.asInt ?? -1
    let fd = open(part, O_RDWR | O_NOFOLLOW, 0)
    if fd < 0 {
      let number = errno
      throw refused("its partial file cannot be opened (" + errnoName(number) + ")")
    }
    let held = Descriptor(fd)
    do {
      var info = stat()
      if 0 != fstat(fd, &info) || modeKind(info.st_mode) != regularKind || 1 != Int(info.st_nlink) ||
        UInt64(truncatingIfNeeded: info.st_uid) != UInt64(truncatingIfNeeded: getuid())
      {
        throw refused("its partial file is not a file of this download alone")
      }
      let device = UInt64(truncatingIfNeeded: info.st_dev)
      let inode = UInt64(truncatingIfNeeded: info.st_ino)
      // Where the open cannot refuse a link, the name is held to the file
      // that was opened.
      var named = stat()
      if 0 != lstat(part, &named) || modeKind(named.st_mode) != regularKind ||
        !sameFile(UInt64(truncatingIfNeeded: named.st_dev), UInt64(truncatingIfNeeded: named.st_ino), device, inode)
      {
        throw refused("its partial file is not a file of this download alone")
      }
      let size = Int64(info.st_size)
      if size != offset {
        throw refused("its partial file holds \(size) bytes, not \(offset)")
      }
      let hash = BinarySource.Sha256()
      var at: Int64 = 0
      while at < size {
        var buf = [UInt8](repeating: 0, count: Int(min(Int64(65536), size - at)))
        let got = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(at)) }
        if got < 0 {
          let number = errno
          throw refused("its partial file cannot be read (" + errnoName(number) + ")")
        }
        if got == 0 {
          break
        }
        hash.update(Data(buf[0..<got]))
        at += Int64(got)
      }
      if hash.copy().finish() != token.entries["sha256"]?.asString {
        throw refused("its partial file does not hold the bytes it was kept with")
      }
      return Kept(part: part, descriptor: held, device: device, inode: inode, size: size, hash: hash)
    } catch {
      held.release()
      throw error
    }
  }

  // A temporary file beside the destination, owner-only and created afresh,
  // or a kept partial already opened; moved into place whole, removed, or
  // kept for a later resume. A running SHA-256 of what it holds binds a token.
  static func fsPartSink(_ ctx: Context, _ file: String, _ overwrite: Bool, _ kept: Kept?) throws -> PartSink {
    let part: String
    let held: Descriptor
    let device: UInt64
    let inode: UInt64
    if let kept = kept {
      part = kept.part
      held = kept.descriptor
      device = kept.device
      inode = kept.inode
    } else {
      var generator = SystemRandomNumberGenerator()
      let tag = (0..<8).map { _ -> String in
        let hex = String(UInt8.random(in: 0...255, using: &generator), radix: 16)
        return hex.count == 1 ? "0" + hex : hex
      }.joined()
      part = URL(fileURLWithPath: file).deletingLastPathComponent().appendingPathComponent(
        partPrefix(file) + tag + ".part").path
      let fd = open(part, O_RDWR | O_CREAT | O_EXCL, 0o600)
      if fd < 0 {
        throw failed(ctx, "binary_path_refused", "The partial file cannot be created", errno)
      }
      var info = stat()
      if 0 != fstat(fd, &info) {
        let number = errno
        _ = close(fd)
        _ = unlink(part)
        throw failed(ctx, "binary_path_refused", "The partial file cannot be created", number)
      }
      held = Descriptor(fd)
      device = UInt64(truncatingIfNeeded: info.st_dev)
      inode = UInt64(truncatingIfNeeded: info.st_ino)
    }
    var hash = kept?.hash ?? BinarySource.Sha256()
    var position: Int64 = kept?.size ?? 0

    // Only the file this sink wrote is ever moved into place or removed.
    func ours(_ path: String) -> Bool {
      var now = stat()
      return 0 == lstat(path, &now) && modeKind(now.st_mode) == regularKind &&
        sameFile(UInt64(truncatingIfNeeded: now.st_dev), UInt64(truncatingIfNeeded: now.st_ino), device, inode)
    }

    func replaced() -> ProjectNameError {
      return ctx.makeError(kept == nil ? "binary_path_refused" : "binary_resume_invalid",
        "The partial file was replaced while it was written.")
    }

    func move() throws {
      if overwrite {
        if let kind = fsKind(file), kind != .typeRegular {
          throw ctx.makeError("binary_path_refused", "The destination became a link or a directory.")
        }
        if rename(part, file) != 0 {
          throw failed(ctx, "binary_path_refused", "The download cannot be moved into place", errno)
        }
        return
      }
      if link(part, file) == 0 {
        _ = unlink(part)
        return
      }
      if errno == EEXIST {
        throw fsExists(ctx)
      }
      // Where a hard link cannot be made: checked, then renamed.
      if fsKind(file) != nil {
        throw fsExists(ctx)
      }
      if rename(part, file) != 0 {
        throw failed(ctx, "binary_path_refused", "The download cannot be moved into place", errno)
      }
    }

    func place() throws {
      if !ours(part) {
        throw replaced()
      }
      try move()
      if !ours(file) {
        _ = unlink(file)
        throw replaced()
      }
    }

    return PartSink(
      part: URL(fileURLWithPath: part).lastPathComponent,
      size: { position },
      write: { chunk in
        let start = position
        var at = 0
        while at < chunk.count {
          let wrote = chunk.withUnsafeBytes { buf -> Int in
            guard let open = held.current, let base = buf.baseAddress else { return -1 }
            return fileWrite(open, base + at, buf.count - at, off_t(position))
          }
          if wrote <= 0 {
            let number = errno
            // A chunk is kept whole or not at all; a partial that cannot be
            // cut back keeps the position of what it holds.
            if start < position, let open = held.current, 0 == fileTruncate(open, off_t(start)) {
              position = start
            }
            throw failed(ctx, "binary_path_refused", "The download cannot be written",
              wrote == 0 ? EIO : held.current == nil ? EBADF : number)
          }
          at += wrote
          position += Int64(wrote)
        }
        hash.update(chunk)
      },
      truncate: {
        guard let open = held.current else {
          throw failed(ctx, "binary_path_refused", "The download cannot be written", EBADF)
        }
        guard 0 == fileTruncate(open, 0) else {
          throw failed(ctx, "binary_path_refused", "The download cannot be written", errno)
        }
        position = 0
        hash = BinarySource.Sha256()
      },
      bytes: {
        var at: Int64 = 0
        return {
          guard at < position, let open = held.current else {
            return nil
          }
          var buf = [UInt8](repeating: 0, count: Int(min(Int64(65536), position - at)))
          let got = buf.withUnsafeMutableBytes { pread(open, $0.baseAddress, $0.count, off_t(at)) }
          if got < 0 {
            throw failed(ctx, "binary_path_refused", "The download cannot be read", errno)
          }
          if got == 0 {
            return nil
          }
          at += Int64(got)
          return Data(buf[0..<got])
        }
      },
      keep: {
        if let open = held.current {
          _ = fsync(open)
        }
        held.release()
      },
      sha256: { hash.copy().finish() },
      commit: {
        if let open = held.current, fileSync(open) != 0 {
          throw failed(ctx, "binary_path_refused", "The download cannot be written", errno)
        }
        let closed = held.release()
        if 0 != closed {
          throw failed(ctx, "binary_path_refused", "The download cannot be written", closed)
        }
        try place()
      },
      abort: {
        held.release()
        if ours(part) {
          _ = unlink(part)
        }
      })
  }

  // A local file the caller named in their own code. The only reader of a
  // path in the SDK: a string anywhere else is content. It is the file named
  // then that is sent: each reader checks the file it opened.
  final class PathSource: BinarySourceBase {
    private let path: String
    private let declared: Int64
    private let device: UInt64
    private let inode: UInt64
    private let lock = NSLock()
    private var held: [Int32] = []

    init(_ ctx: Context, _ from: Any, _ name: String?, _ type: String?) throws {
      guard let given = from as? String, !given.isEmpty else {
        throw ctx.makeError("binary_source_refused", "BinarySource.path() takes the path of a file.")
      }
      let real = URL(fileURLWithPath: given).resolvingSymlinksInPath().path
      var info = stat()
      if 0 != stat(real, &info) {
        throw ctx.makeError("binary_source_refused", "The file given to BinarySource.path() cannot be read.")
      }
      if BinaryPlugin.modeKind(info.st_mode) != BinaryPlugin.regularKind {
        throw ctx.makeError("binary_source_refused", "The path given to BinarySource.path() is not a file.")
      }
      path = real
      declared = Int64(info.st_size)
      device = UInt64(truncatingIfNeeded: info.st_dev)
      inode = UInt64(truncatingIfNeeded: info.st_ino)
      super.init(kind: "path", name: name ?? URL(fileURLWithPath: given).lastPathComponent, type: type)
    }

    override var size: Int64? { declared }

    override var replayable: Bool { true }

    override func chunks(_ ctx: Context) throws -> () throws -> Data? {
      return try openAt(ctx, 0)
    }

    // Opened without blocking, so a FIFO put in its place cannot hold the
    // process, and checked on the open descriptor, not by its name. Read at
    // a position, so a reader from an offset seeks.
    override func openAt(_ ctx: Context, _ offset: Int64) throws -> () throws -> Data? {
      let changed = {
        ctx.makeError("binary_source_refused", "The file given to BinarySource.path() changed size " +
          "since it was named.")
      }
      let fd = open(path, O_RDONLY | O_NONBLOCK, 0)
      if fd < 0 {
        throw BinaryPlugin.failed(ctx, "binary_source_refused",
          "The file given to BinarySource.path() cannot be opened", errno)
      }
      var info = stat()
      if 0 != fstat(fd, &info) || BinaryPlugin.modeKind(info.st_mode) != BinaryPlugin.regularKind ||
        UInt64(truncatingIfNeeded: info.st_dev) != device || UInt64(truncatingIfNeeded: info.st_ino) != inode
      {
        _ = close(fd)
        throw ctx.makeError("binary_source_refused", "The path given to BinarySource.path() is no " +
          "longer the file it named.")
      }
      if Int64(info.st_size) != declared {
        _ = close(fd)
        throw changed()
      }
      hold(fd)
      let reading = Reading(self, fd)
      var at = Swift.max(0, Swift.min(offset, declared))
      return {
        guard let one = reading.fd, reading.source.holds(one) else {
          return nil
        }
        let left = reading.source.declared - at
        if left <= 0 {
          reading.finish()
          return nil
        }
        var buf = [UInt8](repeating: 0, count: Int(Swift.min(Int64(65536), left)))
        let got = buf.withUnsafeMutableBytes { pread(one, $0.baseAddress, $0.count, off_t(at)) }
        if got < 0 {
          let number = errno
          reading.finish()
          throw BinaryPlugin.failed(ctx, "binary_source_refused",
            "The file given to BinarySource.path() cannot be read", number)
        }
        if got == 0 {
          reading.finish()
          throw changed()
        }
        at += Int64(got)
        return Data(buf[0..<got])
      }
    }

    // One reader's descriptor: closed at its end, or when the reader is
    // dropped before it, as a session's slice is.
    private final class Reading {
      let source: PathSource
      private(set) var fd: Int32?

      init(_ source: PathSource, _ fd: Int32) {
        self.source = source
        self.fd = fd
      }

      func finish() {
        if let one = fd {
          fd = nil
          source.drop(one)
        }
      }

      deinit {
        finish()
      }
    }

    // Every descriptor a reader still holds is closed.
    override func release() {
      lock.lock()
      let all = held
      held = []
      lock.unlock()
      for fd in all {
        _ = close(fd)
      }
    }

    private func hold(_ fd: Int32) {
      lock.lock()
      held.append(fd)
      lock.unlock()
    }

    private func holds(_ fd: Int32) -> Bool {
      lock.lock()
      defer { lock.unlock() }
      return held.contains(fd)
    }

    private func drop(_ fd: Int32) {
      lock.lock()
      let mine = held.firstIndex(of: fd)
      if let at = mine {
        held.remove(at: at)
      }
      lock.unlock()
      if mine != nil {
        _ = close(fd)
      }
    }
  }
}
