// ProjectName SDK binary feature: a request at a link's URL - what it needs,
// how it goes out, and how it fails.

import Foundation

enum LinkRequest {
  // A number this large is a time, in milliseconds or seconds: a smaller one is
  // how long the link lasts.
  private static let epochMs = 1e12
  private static let epochS = 1e9

  // The furthest time from 1970 that every SDK of an API can hold, in milliseconds.
  private static let furthest = 8.64e15

  private static let prefix = "ProjectNameSDK: direct: "

  private static let iso = try! NSRegularExpression(pattern:
    "^([0-9]{4})-([0-9]{2})-([0-9]{2})(?:[Tt ]([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:\\.([0-9]+))?)?" +
    "\\s*(?:[Zz]|UTC|GMT|([+-])([0-9]{2})(?::?([0-9]{2}))?)?)?\\z")
  private static let dated = try! NSRegularExpression(pattern:
    "^(?:[A-Za-z]+,\\s*)?([0-9]{1,2}) ([A-Za-z]{3}) ([0-9]{4}) ([0-9]{2}):([0-9]{2})(?::([0-9]{2}))?" +
    "\\s*(?:GMT|UTC|Z|([+-])([0-9]{2})([0-9]{2}))\\z")

  // When a link ends. `lasting` where it stated how long it lasts, not a time.
  struct End {
    let at: Int64
    let lasting: Bool

    var text: String { timeText(at) }

    func before(_ ms: Int64) -> Bool { at - now < ms }
  }

  // The form that a link takes its file in: the fields it states, then the file.
  struct Form {
    let fields: VMap
    let file: String
  }

  // A place that a file moves to or from. Its fact is what the model says of
  // it: where in an answer each of its parts stands.
  final class Link {
    let url: WireUrl
    // The request that answered it, where there was one.
    let from: WireUrl?
    let fact: Value
    var relative = false
    // That of a file's one request. An upload session's have their own.
    var method = ""
    var headers = VMap()
    var form: Form? = nil
    // What the operation that ends a write takes from the link's answer.
    var completes = VMap()
    var digest: BinaryPlugin.Offered? = nil
    var ends: End? = nil
    var used = false

    init(_ url: WireUrl, _ from: WireUrl?, _ fact: Value) {
      self.url = url
      self.from = from
      self.fact = fact
    }
  }

  static var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

  static func headerTexts(_ given: Value) -> VMap {
    let texts = VMap()
    for (name, value) in given.asMap?.entries ?? [:] where !isNil(value) {
      texts.entries[name.lowercased()] = .string(headerText(name, value))
    }
    return texts
  }

  // The client's base, which a link that no answer stated may be relative to.
  static func baseOf(_ ctx: Context) -> WireUrl? {
    readUrl(nil, option(ctx, OPTION["base"]).asString)
  }

  // When a link ends: at a time, one without an offset taken as UTC, or after
  // a number of seconds from now. nil where what is stated is neither, or is a
  // time that no date holds.
  static func endOf(_ stated: Value) -> End? {
    let text = isNil(stated) ? "" : wireText(stated).trimmingCharacters(in: .whitespacesAndNewlines)
    var at: Double?
    if let date = stated.asNative as? Date {
      at = date.timeIntervalSince1970 * 1000
    } else if plainNumber(Substring(text)) {
      let count = Double(text) ?? .infinity
      if count < epochS {
        return End(at: now + Int64(1000 * count), lasting: true)
      }
      at = epochMs <= count ? count : 1000 * count
    } else {
      at = timeIn(text).map { Double($0) }
    }
    return at.flatMap { abs($0) <= furthest ? End(at: Int64($0), lasting: false) : nil }
  }

  private static func timeIn(_ text: String) -> Int64? {
    if let said = groups(iso, text) {
      return time(said[1], Int64(said[2]), said[3], said[4], said[5], said[6], said[7], said[8], said[9], said[10])
    }
    return groups(dated, text).flatMap { said in
      time(said[3], monthOf(said[2]), said[1], said[4], said[5], said[6], "", said[7], said[8], said[9])
    }
  }

  // Each group of a pattern in a text, as empty text where it has none.
  private static func groups(_ pattern: NSRegularExpression, _ text: String) -> [String]? {
    guard let found = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
      return nil
    }
    return (0..<found.numberOfRanges).map { at in
      Range(found.range(at: at), in: text).map { String(text[$0]) } ?? ""
    }
  }

  private static func time(_ year: String, _ month: Int64?, _ day: String, _ hour: String, _ minute: String,
    _ second: String, _ fraction: String, _ sign: String, _ hours: String, _ minutes: String) -> Int64?
  {
    let count = { (text: String) in Int64(text) ?? 0 }
    guard let month = month, count(second) < 60, count(hours) < 24, count(minutes) < 60,
      let at = timeOf(count(year), month, count(day), count(hour), count(minute), count(second))
    else {
      return nil
    }
    let ahead = (count(hours) * 60 + count(minutes)) * 60_000
    return at + count(String((fraction + "000").prefix(3))) - (sign == "-" ? -ahead : ahead)
  }

  // What must hold before a request goes to a link's URL. `unfit` is what the
  // call itself has against the link.
  static func admit(_ ctx: Context, _ link: Link, _ method: String, _ unfit: String? = nil) throws {
    registerCapability(ctx, link.url.text)
    registerStated(ctx, link.headers)
    registerStated(ctx, link.form?.fields)

    if let why = linkRefusal(ctx, link.from, link.url) ?? unfit {
      throw ctx.makeError("binary_link_refused", "The file transfer does not use its link: " + why + ".")
    }
    let allowed = option(ctx, DERIVED.allowmethod)
    // A HEAD asks for less than the GET does.
    if !allows(allowed, method) && !(method == "HEAD" && allows(allowed, "GET")) {
      throw ctx.makeError("spec_method_allow", "Method \"" + method + "\" not allowed by SDK option " +
        optionPath("allow.method") + " value: \"" + listText(option(ctx, OPTION["allow.method"])) + "\"")
    }
    if ctx.ctrl.cancelled {
      throw abortError(ctx)
    }
  }

  // Sends the request as direct() would to one of the API's origins, and bare to
  // any other.
  static func ask(_ ctx: Context, _ link: Link, _ given: VMap) throws -> Value {
    return apiOrigin(ctx, link.url.text, link.fact) ? try own(ctx, link.url, given)
      : try bareRequest(ctx, link.url.text, given)
  }

  private static func own(_ ctx: Context, _ url: WireUrl, _ given: VMap) throws -> Value {
    let utility = ctx.utility!
    let transfer = gp(given, "transfer").asMap ?? VMap()
    let stated = gp(given, "headers").asMap ?? VMap()
    let path = url.path + url.query.replacingOccurrences(of: "{", with: "%7B")
      .replacingOccurrences(of: "}", with: "%7D")
    let ctrl = Control()
    ctrl.headers = ctx.ctrl.headers
    ctrl.signal = ctx.ctrl.signal
    let made = utility.makeContext(["opname": "direct", "ctrl": ctrl], ctx.client!.getRootCtx())
    made.out["direct"] = vm(("path", .string(path)), ("headers", .map(stated)))

    let sent = utility.prepareHeaders(made)
    dropHeaders(sent, [BinaryFeature.SessionRun.keyHeader(ctx)])
    if gp(transfer, "direction").asString == "read", Response.headerValue(.map(sent), "accept").isEmpty {
      sent.entries["accept"] = gp(ctx.transfer, "media")
    }
    let spec = Spec(vm(("base", .string(url.origin)), ("path", .string(path)), ("method", gp(given, "method")),
      ("headers", .map(sent)), ("step", .string("start"))))
    spec.followed = true
    made.spec = spec
    _ = try utility.prepareAuth(made)

    let fetchdef = VMap(try utility.makeFetchDef(made).entries)
    let headers = VMap(gp(fetchdef, "headers").asMap?.entries ?? [:])
    dropHeaders(headers, Array(stated.entries.keys))
    transfer.entries["names"] = .nat(ownNames(made))
    for (name, value) in stated.entries {
      headers.entries[name] = value
    }
    for (name, value) in given.entries {
      fetchdef.entries[name] = value
    }
    fetchdef.entries["headers"] = .map(headers)
    return try utility.fetcher(ctx, gp(fetchdef, "url").asString ?? "", fetchdef)
  }

  // A transport that does not know of the signal may answer all the same.
  static func answered(_ ctx: Context, _ fetched: Value) throws -> Response {
    if ctx.ctrl.cancelled {
      releaseBody(fetched)
      throw abortError(ctx)
    }
    if isNil(fetched) {
      throw ctx.makeError("request_no_response", "response: undefined")
    }
    guard let answer = fetched.asMap else {
      throw ctx.makeError("request_invalid_response", "response: invalid type")
    }
    return Response(answer)
  }

  // The call's result takes an answer without its body, which is the far end's.
  static func noted(_ ctx: Context, _ link: Link, _ response: Response) {
    registerLocation(ctx, link.url.text, mapv(("headers", response.headers)))
    ctx.result?.status = response.status
    ctx.result?.statusText = response.statusText
    ctx.response = Response(vm(("status", .int(Int64(response.status))),
      ("statusText", .string(response.statusText)), ("headers", response.headers), ("body", .null)))
  }

  // The error for a far end's refusal, with its status and the start of its text.
  static func failed(_ ctx: Context, _ response: Response, _ what: String,
    _ code: String = "binary_link_failed") -> ProjectNameError
  {
    let err = ctx.makeError(code, what + " (" + answerDetail(ctx, response) + ").")
    err.status = response.status
    return err
  }

  static func directAllowed(_ root: Context) throws {
    if !allows(option(root, DERIVED.allowop), "direct") {
      throw ProjectNameError("direct_allow", prefix + "operation not allowed by SDK option " +
        optionPath("allow.op") + " value: \"" + listText(option(root, OPTION["allow.op"])) + "\"", nil)
    }
  }

  // Runs a call that is no operation, so that has no hooks, and gives its
  // failure as direct() does.
  static func hookless(_ root: Context, _ ctrl: VMap?, _ transfer: VMap, _ run: (Context) throws -> Void) throws {
    let passed = VMap(ctrl?.entries ?? [:])
    passed.entries["transfer"] = .map(transfer)
    let ctx = root.utility!.makeContext(["opname": "direct", "ctrl": passed], root)
    let result = Result(nil)
    ctx.result = result
    transfer.entries["via"] = .string("link")
    do {
      try run(ctx)
      result.ok = true
    } catch {
      let err = refusal(ctx, abortError(ctx, error))
      ctx.ctrl.err = err
      if ctx.ctrl.throwErr != false {
        throw err
      }
    }
  }

  // One of this call's own: what was thrown may be the caller's.
  private static func refusal(_ ctx: Context, _ thrown: Error) -> ProjectNameError {
    let met = thrown as? ProjectNameError
    let said = errMessage(thrown)
    let err = ProjectNameError(met?.code ?? "", said.hasPrefix(prefix) ? said : prefix + said, ctx)
    _ = ctx.utility!.clean(ctx, .nat(err))
    err.status = ctx.result?.status ?? -1
    err.timeout = met?.timeout
    err.cause = met?.cause
    err.resume = met?.resume.flatMap { ctx.utility!.clean(ctx, clone(.map($0))).asMap }
    return err
  }
}
