// ProjectName SDK binary feature plugin: session-graph - Microsoft Graph's
// upload session: ranges put to the URL that createUploadSession answers, which
// says in JSON what it still expects.

import Foundation

extension BinaryPlugin {
  public static let sessionGraph: BinaryPlugin = {
    var plugin = BinaryPlugin(name: "session-graph")
    plugin.linkDialect = Graph()
    return plugin
  }()

  private struct Graph: BinaryLinkDialect {
    private static let range = try! NSRegularExpression(pattern: "^\\s*([0-9]+)\\s*-\\s*[0-9]*\\s*\\z")

    let dialect = "graph"
    let revision = "microsoft graph 1.0"
    let signals = true

    // Each append but the last is a multiple of this, and each is under 60 MiB.
    let grain: Int64 = 327680
    let most: Int64 = 191 * 327680
    let empty = false
    let sized = true
    let bodied = true

    func offset(_ size: Int64?) -> BinaryAsked {
      return BinaryAsked(method: "GET")
    }

    func append(_ offset: Int64, _ length: Int64, _ size: Int64?, _ last: Bool) -> BinaryAsked {
      return BinaryAsked(method: "PUT",
        headers: ["content-range": "bytes \(offset)-\(offset + length - 1)/\(size ?? 0)"])
    }

    func abandon() -> BinaryAsked {
      return BinaryAsked(method: "DELETE")
    }

    // The lowest start of the ranges a session expects: its list need not name
    // each of them. Unfit where the answer holds no list that can be read.
    private func offsetOf(_ record: Value, _ size: Int64?) -> HeaderInteger {
      guard let ranges = gp(record, "nextExpectedRanges").asList?.items else {
        return .unfit
      }
      var least: Int64? = nil
      for range in ranges {
        let text = wireText(range)
        guard let found = Graph.range.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
          let at = Range(found.range(at: 1), in: text),
          let start = headerInteger(.map(vm(("at", .string(String(text[at]))))), "at").value
        else {
          return .unfit
        }
        least = min(least ?? start, start)
      }
      return (least ?? size).map { .value($0) } ?? .undeclared
    }

    // An offset read never completes an upload: the URL is gone once one is.
    func told(_ answer: BinaryAnswer) -> BinaryTold {
      if "append" == answer.phase && (200 == answer.status || 201 == answer.status) {
        return BinaryTold(complete: true)
      }
      return !(200..<300 ~= answer.status) ? BinaryTold()
        : BinaryTold(offset: offsetOf(answer.record, answer.size), complete: false,
          expires: gp(answer.record, "expirationDateTime"))
    }

    func asked(_ method: String, _ headers: [String: String]) -> FarAsked? {
      switch method {
      case "GET": return FarAsked(phase: "offset")
      case "DELETE": return FarAsked(phase: "abandon")
      default: return FarAsked(phase: "append", offset: contentRange(headers["content-range"] ?? "")?.first ?? -1)
      }
    }

    func answer(_ held: FarHeld) -> FarAnswer {
      if "abandon" == held.phase {
        return FarAnswer(status: 204)
      }
      let append = "append" == held.phase
      if held.complete {
        return append ? FarAnswer(status: 201, json: held.record) : FarAnswer(status: 404)
      }
      return FarAnswer(status: append ? 202 : 200, json: mapv(
        ("expirationDateTime", held.expires.map { .string($0) } ?? .noval),
        ("nextExpectedRanges", .list([.string("\(held.offset)-")]))))
    }
  }
}
