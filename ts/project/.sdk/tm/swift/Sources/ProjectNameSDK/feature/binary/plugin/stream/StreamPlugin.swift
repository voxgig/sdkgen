// ProjectName SDK binary feature plugin: stream - stream sources, and the
// OutputStream and callback sinks of pipe().

import Foundation

extension BinaryPlugin {
  public static let stream: BinaryPlugin = {
    var plugin = BinaryPlugin(name: "stream")
    plugin.source = { ctx, from, size, name, type in
      try StreamSource(ctx, from, size, name, type)
    }
    plugin.sink = { ctx, target in
      try pipeSink(ctx, target)
    }
    return plugin
  }()

  // Where pipe() writes: an open OutputStream, or a (Data) -> Void per chunk.
  static func pipeSink(_ ctx: Context, _ target: Any) throws -> Sink {
    if let each = target as? ((Data) -> Void) {
      return (write: { chunk in each(chunk) }, commit: {}, abort: {})
    }
    if let out = target as? OutputStream {
      return (write: { chunk in try writeAll(out, chunk) }, commit: {}, abort: {})
    }
    throw ctx.makeError("binary_sink_required", "pipe() takes an OutputStream or a (Data) -> Void.")
  }

  static func writeAll(_ out: OutputStream, _ chunk: Data) throws {
    let bytes = [UInt8](chunk)
    var at = 0
    while at < bytes.count {
      let wrote = bytes[at...].withUnsafeBufferPointer { buf in
        out.write(buf.baseAddress!, maxLength: buf.count)
      }
      if wrote <= 0 {
        throw out.streamError ?? NSError(domain: "binary", code: 1)
      }
      at += wrote
    }
  }

  // Content read as it is sent, once: an InputStream, an array of Data or of
  // String, or a () -> Data?, throwing or not, that answers nil at the end. It is never buffered
  // to be sent again.
  final class StreamSource: BinarySourceBase {
    private let next: () throws -> Data?
    private let declared: Int64?
    private let input: InputStream?
    private var used = false

    init(_ ctx: Context, _ from: Any, _ size: Int64?, _ name: String?, _ type: String?) throws {
      input = from as? InputStream
      if let input = from as? InputStream {
        next = StreamSource.reading(input)
      } else if let chunks = from as? [Data] {
        var at = 0
        next = {
          guard at < chunks.count else { return nil }
          at += 1
          return chunks[at - 1]
        }
      } else if let texts = from as? [String] {
        var at = 0
        next = {
          guard at < texts.count else { return nil }
          at += 1
          return Data(texts[at - 1].utf8)
        }
      } else if let each = from as? (() -> Data?) {
        next = each
      } else if let each = from as? (() throws -> Data?) {
        next = each
      } else {
        throw ctx.makeError("binary_source_refused", "BinarySource.stream() takes an InputStream, " +
          "an array of Data or of String, or a () -> Data?.")
      }
      if let size = size, size < 0 {
        throw ctx.makeError("binary_source_refused", "The size given to BinarySource.stream() is not " +
          "a whole number of bytes.")
      }
      declared = size
      super.init(kind: "stream", name: name, type: type)
    }

    override var size: Int64? { declared }

    override var replayable: Bool { false }

    override var spent: Bool { used }

    // The caller's stream is closed, read or not, and is spent. Foundation
    // outside Apple platforms leaves a stream never opened as it was on close.
    override func release() {
      used = true
      if let input = input, input.streamStatus == .notOpen {
        input.open()
      }
      input?.close()
    }

    override func chunks(_ ctx: Context) throws -> () throws -> Data? {
      if used {
        throw ctx.makeError("binary_source_spent", "A stream source is read once, and this one " +
          "has been: build a new one to send it again.")
      }
      used = true
      let next = self.next
      let declared = self.declared
      var count: Int64 = 0
      var ended = false
      return {
        if ended {
          return nil
        }
        if let chunk = try next() {
          count += Int64(chunk.count)
          // A request is whole with the bytes declared, so the last go once the source has ended.
          while count == declared, !ended {
            if let more = try next() {
              count += Int64(more.count)
            }
            else {
              ended = true
            }
          }
          if let declared = declared, declared < count {
            throw ctx.makeError("binary_source_refused",
              "A stream source gave more than the \(declared) bytes it declared.")
          }
          return chunk
        }
        ended = true
        if let declared = declared, count != declared {
          throw ctx.makeError("binary_source_refused",
            "A stream source gave \(count) of the \(declared) bytes it declared.")
        }
        return nil
      }
    }

    private static func reading(_ input: InputStream) -> () throws -> Data? {
      var opened = false
      return {
        if !opened {
          input.open()
          opened = true
        }
        var buf = [UInt8](repeating: 0, count: 65536)
        let got = input.read(&buf, maxLength: buf.count)
        if got < 0 {
          throw input.streamError ?? NSError(domain: "binary", code: 2)
        }
        if got == 0 {
          input.close()
          return nil
        }
        return Data(buf[0..<got])
      }
    }
  }
}
