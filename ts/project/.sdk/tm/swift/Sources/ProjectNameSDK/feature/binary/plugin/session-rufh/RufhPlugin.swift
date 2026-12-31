// ProjectName SDK binary feature plugin: session-rufh - "Resumable Uploads
// for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16 (interop
// version 11): appends carry Upload-Offset and Upload-Complete, the last one
// true, and a server's Upload-Limit max-append-size bounds each.

import Foundation

extension BinaryPlugin {
  private static let rufhRevision = "draft-ietf-httpbis-resumable-upload-16"
  private static let rufhInterop = "11"
  private static let rufhAppendType = "application/partial-upload"

  public static let sessionRufh: BinaryPlugin = {
    var plugin = BinaryPlugin(name: "session-rufh")
    plugin.session = Dialect(
      dialect: "ietf",
      revision: BinaryPlugin.rufhRevision,
      offsetHeaders: { ["upload-draft-interop-version": BinaryPlugin.rufhInterop] },
      appendHeaders: { offset, _, last in
        [
          "upload-draft-interop-version": BinaryPlugin.rufhInterop,
          "upload-offset": String(offset),
          "upload-complete": last ? "?1" : "?0",
          "content-type": BinaryPlugin.rufhAppendType,
        ]
      },
      offsetOf: { headers in BinaryPlugin.rufhInteger(headers, "upload-offset") },
      sizeOf: { headers in BinaryPlugin.rufhInteger(headers, "upload-length") },
      limitOf: { headers in BinaryPlugin.rufhLimit(headers) },
      completeOf: { headers in BinaryPlugin.rufhComplete(headers) })
    return plugin
  }()

  // A value without the parameters a structured field may carry.
  private static func bareItem(_ text: String) -> String {
    let item = text.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
    return item.trimmingCharacters(in: .whitespaces)
  }

  static func rufhInteger(_ headers: VMap, _ name: String) -> HeaderInteger {
    let text = bareItem(Response.headerValue(.map(headers), name))
    return headerInteger(.map(vm((name, .string(text)))), name)
  }

  // Upload-Complete is a structured boolean; anything else says nothing.
  static func rufhComplete(_ headers: VMap) -> Bool? {
    switch bareItem(Response.headerValue(.map(headers), "upload-complete")) {
    case "?1":
      return true
    case "?0":
      return false
    default:
      return nil
    }
  }

  // Upload-Limit is a structured dictionary; only a max-append-size above
  // zero bounds an append.
  static func rufhLimit(_ headers: VMap) -> Int64? {
    let text = Response.headerValue(.map(headers), "upload-limit")
    for item in text.split(separator: ",", omittingEmptySubsequences: false) {
      let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard 2 == pair.count, pair[0].trimmingCharacters(in: .whitespaces) == "max-append-size",
        let read = wholeNumber(bareItem(String(pair[1]))), let n = read, 0 < n
      else {
        continue
      }
      return n
    }
    return nil
  }
}
