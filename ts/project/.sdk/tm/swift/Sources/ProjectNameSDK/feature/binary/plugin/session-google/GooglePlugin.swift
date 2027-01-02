// ProjectName SDK binary feature plugin: session-google - Google's resumable
// upload: ranges put to the URL that opening one answers. Its status says
// whether the file is there, and a header how much of it is until then.

import Foundation

extension BinaryPlugin {
  public static let sessionGoogle: BinaryPlugin = {
    var plugin = BinaryPlugin(name: "session-google")
    plugin.linkDialect = Google()
    return plugin
  }()

  private struct Google: BinaryLinkDialect {
    private static let half = 308
    private static let range = try! NSRegularExpression(
      pattern: "^\\s*bytes=0-([0-9]+)\\s*\\z", options: .caseInsensitive)
    private static let start = try! NSRegularExpression(pattern: "^bytes ([0-9]+)-")

    let dialect = "google"
    let revision = "google resumable upload"
    let signals = true

    // Each append but the last is a multiple of this.
    let grain: Int64 = 262144
    let sized = true

    func partial(_ status: Int) -> Bool {
      return Google.half == status
    }

    func offset(_ size: Int64?) -> BinaryAsked {
      return BinaryAsked(method: "PUT", headers: ["content-length": "0", "content-range": "bytes */\(size ?? 0)"])
    }

    func append(_ offset: Int64, _ length: Int64, _ size: Int64?, _ last: Bool) -> BinaryAsked {
      let range = 0 == length ? "*" : "\(offset)-\(offset + length - 1)"
      return BinaryAsked(method: "PUT", headers: ["content-range": "bytes " + range + "/\(size ?? 0)"])
    }

    func abandon() -> BinaryAsked {
      return BinaryAsked(method: "DELETE", headers: ["content-length": "0"])
    }

    private static func number(_ pattern: NSRegularExpression, _ text: String) -> Int64? {
      guard let found = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
        let at = Range(found.range(at: 1), in: text)
      else {
        return nil
      }
      return headerInteger(.map(vm(("at", .string(String(text[at]))))), "at").value
    }

    // How many bytes are held: none where the answer names no range.
    private func offsetOf(_ headers: VMap) -> HeaderInteger {
      let range = Response.headerValue(.map(headers), "range")
      return range.isEmpty ? .value(0) : Google.number(Google.range, range).map { .value($0 + 1) } ?? .unfit
    }

    func told(_ answer: BinaryAnswer) -> BinaryTold {
      switch answer.status {
      case Google.half:
        return BinaryTold(offset: offsetOf(answer.headers), complete: false)
      case 200, 201:
        let all = "offset" == answer.phase ? answer.size : nil
        return BinaryTold(offset: all.map { .value($0) } ?? .undeclared, complete: true)
      default:
        return BinaryTold()
      }
    }

    func asked(_ method: String, _ headers: [String: String]) -> FarAsked? {
      if "DELETE" == method {
        return FarAsked(phase: "abandon")
      }
      let range = headers["content-range"] ?? ""
      if let start = Google.number(Google.start, range) {
        return FarAsked(phase: "append", offset: start)
      }
      return FarAsked(phase: range.hasSuffix("/0") ? "append" : "offset")
    }

    func answer(_ held: FarHeld) -> FarAnswer {
      if "abandon" == held.phase {
        return FarAnswer(status: 499)
      }
      if held.complete {
        return FarAnswer(status: 200, json: held.record)
      }
      return FarAnswer(status: Google.half,
        headers: 0 == held.offset ? nil : vm(("range", .string("bytes=0-\(held.offset - 1)"))))
    }
  }
}
