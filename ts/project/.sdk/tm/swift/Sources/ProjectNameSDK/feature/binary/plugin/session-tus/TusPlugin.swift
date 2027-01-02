// ProjectName SDK binary feature plugin: session-tus - tus 1.0.0, the core
// protocol: the client sends Tus-Resumable on every request, appends with
// Upload-Offset, and reads the offset back from the answer. No extension is
// asked for.

import Foundation

extension BinaryPlugin {
  private static let tusVersion = "1.0.0"
  private static let tusAppendType = "application/offset+octet-stream"

  public static let sessionTus: BinaryPlugin = {
    var plugin = BinaryPlugin(name: "session-tus")
    let wire = Dialect(
      dialect: "tus",
      revision: "tus 1.0.0",
      offsetHeaders: { ["tus-resumable": BinaryPlugin.tusVersion] },
      appendHeaders: { offset, _, _ in
        [
          "tus-resumable": BinaryPlugin.tusVersion,
          "upload-offset": String(offset),
          "content-type": BinaryPlugin.tusAppendType,
        ]
      },
      offsetOf: { headers in headerInteger(.map(headers), "upload-offset") },
      sizeOf: { headers in headerInteger(.map(headers), "upload-length") },
      limitOf: nil,
      completeOf: nil)
    plugin.session = wire
    plugin.linkDialect = TusLink(wire: wire)
    return plugin
  }()

  // The dialect at a URL that an answer hands out.
  private struct TusLink: BinaryLinkDialect {
    let wire: Dialect
    let signals = false

    var dialect: String { wire.dialect }
    var revision: String { wire.revision }

    func offset(_ size: Int64?) -> BinaryAsked {
      return BinaryAsked(method: "HEAD", headers: wire.offsetHeaders())
    }

    func append(_ offset: Int64, _ length: Int64, _ size: Int64?, _ last: Bool) -> BinaryAsked {
      return BinaryAsked(method: "PATCH", headers: wire.appendHeaders(offset, length, last))
    }

    func abandon() -> BinaryAsked {
      return BinaryAsked(method: "DELETE", headers: wire.offsetHeaders())
    }

    func told(_ answer: BinaryAnswer) -> BinaryTold {
      return BinaryTold(offset: wire.offsetOf(answer.headers), size: wire.sizeOf(answer.headers))
    }

    func asked(_ method: String, _ headers: [String: String]) -> FarAsked? {
      if "PATCH" == method {
        return FarAsked(phase: "append", offset: (wholeNumber(headers["upload-offset"] ?? "") ?? nil) ?? -1)
      }
      return FarAsked(phase: "HEAD" == method ? "offset" : "abandon")
    }

    func answer(_ held: FarHeld) -> FarAnswer {
      let headers = vm(("tus-resumable", .string(BinaryPlugin.tusVersion)))
      if "abandon" != held.phase {
        headers.entries["upload-offset"] = .string(String(held.offset))
      }
      let asked = "offset" == held.phase
      if asked, let size = held.size {
        headers.entries["upload-length"] = .string(String(size))
      }
      return FarAnswer(status: asked ? 200 : 204, headers: headers)
    }
  }
}
