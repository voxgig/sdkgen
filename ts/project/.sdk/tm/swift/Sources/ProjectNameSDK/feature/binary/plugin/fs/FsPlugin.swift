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
      try fsSink(ctx, file, overwrite)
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

  // The caller's destination, checked before any request: a link or a
  // directory there is refused, and an existing file is kept unless overwrite.
  static func fsTarget(_ ctx: Context, _ path: String, _ overwrite: Bool) throws -> String {
    if path.isEmpty {
      throw ctx.makeError("binary_path_refused", "save() takes the path of the file to write.")
    }
    let file = URL(fileURLWithPath: path).standardizedFileURL.path
    guard let kind = fsKind(file) else {
      return file
    }
    if kind != .typeRegular {
      throw ctx.makeError("binary_path_refused", "The destination is a " +
        (kind == .typeSymbolicLink ? "link" : kind == .typeDirectory ? "directory" : "special file") +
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

  // The partial's name stays within the file system's name limit, cut at a character.
  static func fsCutUtf8(_ text: String, _ max: Int) -> String {
    var out = String.UnicodeScalarView()
    var size = 0
    for scalar in text.unicodeScalars {
      size += String(scalar).utf8.count
      if max < size {
        break
      }
      out.append(scalar)
    }
    return String(out)
  }

  // A temporary file beside the destination, owner-only and created afresh,
  // moved into place whole or removed.
  static func fsSink(_ ctx: Context, _ file: String, _ overwrite: Bool) throws -> Sink {
    var generator = SystemRandomNumberGenerator()
    let tag = (0..<8).map { _ -> String in
      let hex = String(UInt8.random(in: 0...255, using: &generator), radix: 16)
      return hex.count == 1 ? "0" + hex : hex
    }.joined()
    let url = URL(fileURLWithPath: file)
    let part = url.deletingLastPathComponent().appendingPathComponent(
      "." + fsCutUtf8(url.lastPathComponent, 232) + "." + tag + ".part").path

    let fd = open(part, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    if fd < 0 {
      throw ctx.makeError("binary_path_refused", "The partial file beside the destination cannot be created.")
    }
    var held: Int32? = fd

    func closeOnce() {
      if let open = held {
        held = nil
        _ = close(open)
      }
    }

    func place() throws {
      if overwrite {
        if let kind = fsKind(file), kind != .typeRegular {
          throw ctx.makeError("binary_path_refused", "The destination became a link or a directory.")
        }
        if rename(part, file) != 0 {
          throw ctx.makeError("binary_path_refused", "The file could not be moved into place.")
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
        throw ctx.makeError("binary_path_refused", "The file could not be moved into place.")
      }
    }

    return (
      write: { chunk in
        var at = 0
        while at < chunk.count {
          let wrote = chunk.withUnsafeBytes { buf -> Int in
            guard let open = held, let base = buf.baseAddress else { return -1 }
            return write(open, base + at, buf.count - at)
          }
          if wrote <= 0 {
            throw ctx.makeError("binary_path_refused", "The file could not be written.")
          }
          at += wrote
        }
      },
      commit: {
        if let open = held {
          _ = fsync(open)
        }
        closeOnce()
        try place()
      },
      abort: {
        closeOnce()
        _ = unlink(part)
      })
  }

  // A local file the caller named in their own code. The only reader of a
  // path in the SDK: a string anywhere else is content.
  final class PathSource: BinarySourceBase {
    private let path: String
    private let declared: Int64

    init(_ ctx: Context, _ from: Any, _ name: String?, _ type: String?) throws {
      guard let given = from as? String, !given.isEmpty else {
        throw ctx.makeError("binary_source_refused", "BinarySource.path() takes the path of a file.")
      }
      let real = URL(fileURLWithPath: given).resolvingSymlinksInPath().path
      guard let attrs = try? FileManager.default.attributesOfItem(atPath: real) else {
        throw ctx.makeError("binary_source_refused", "The file given to BinarySource.path() cannot be read.")
      }
      if (attrs[.type] as? FileAttributeType) != .typeRegular {
        throw ctx.makeError("binary_source_refused", "The path given to BinarySource.path() is not a file.")
      }
      path = real
      declared = (attrs[.size] as? NSNumber)?.int64Value ?? 0
      super.init(kind: "path", name: name ?? URL(fileURLWithPath: given).lastPathComponent, type: type)
    }

    override var size: Int64? { declared }

    override var replayable: Bool { true }

    override func chunks(_ ctx: Context) throws -> () throws -> Data? {
      let changed = {
        ctx.makeError("binary_source_refused", "The file given to BinarySource.path() changed size " +
          "since it was named.")
      }
      let attrs = try? FileManager.default.attributesOfItem(atPath: path)
      guard let handle = FileHandle(forReadingAtPath: path),
        (attrs?[.size] as? NSNumber)?.int64Value == declared
      else {
        throw changed()
      }
      var left = declared
      return {
        if left <= 0 {
          handle.closeFile()
          return nil
        }
        let chunk = handle.readData(ofLength: Int(min(Int64(65536), left)))
        if chunk.isEmpty {
          handle.closeFile()
          throw changed()
        }
        left -= Int64(chunk.count)
        return chunk
      }
    }
  }
}
