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
    plugin.session = Dialect(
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
    return plugin
  }()
}
