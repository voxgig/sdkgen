// ProjectName SDK binary feature: an upload session at a link's URL. A token is
// the record of one that a slot can take up again: its URL is a capability, so
// the whole of it is a secret.

import Foundation

enum LinkSession {
  typealias Link = LinkRequest.Link
  typealias SessionRun = BinaryFeature.SessionRun

  private static let octetMedia = "application/octet-stream"

  // The most that is read of the JSON in a far end's answer.
  private static let answerMax = 65536

  // What a session that is no more answers a request to end it. A 499 is the
  // answer of one that has just been cancelled.
  private static let over = [404, 410, 499]

  private static func invalid(_ ctx: Context, _ why: String) -> ProjectNameError {
    return ctx.makeError("binary_resume_invalid", "The resume token does not fit this upload: " + why + ".")
  }

  // How the upload session that an entity is ends, by the operation that its API
  // has for it.
  private static func ending(_ ctx: Context, _ token: VMap?) -> String {
    let session = gpath(ctx.config.map { .map($0) } ?? .noval, "entity", gp(token, "entity").asString ?? "", "session")
    if SessionRun.partsDialect != gp(session, "dialect").asString {
      return "call its remove() to end it"
    }
    let op = LinkCall.text(gpath(session, "abort", "op"))
    if op.isEmpty {
      return "its API has no operation that gives it up"
    }
    let action = LinkCall.text(gpath(session, "abort", "action"))
    return "call its " + op + "(" + (action.isEmpty ? "" : "VMap([(\"$action\", .string(\"" + action + "\"))])") +
      ") to give it up"
  }

  // A slot's own session token; `rather` is what to do with an entity's.
  private static func slotToken(_ ctx: Context, _ token: VMap?, _ rather: String) throws -> VMap {
    guard let token = token, SessionRun.tokenKind == gp(token, "binary$").asString else {
      throw invalid(ctx, "it is not an upload session's")
    }
    if nil == gp(token, "slot").asString {
      throw invalid(ctx, "it is of an entity that is itself a session: " + rather)
    }
    return token
  }

  private static func tokenUrl(_ ctx: Context, _ token: VMap) throws -> String {
    guard let url = gp(token, "url").asString.flatMap({ readUrl(nil, $0) }),
      "http" == url.scheme || "https" == url.scheme
    else {
      throw invalid(ctx, "its URL is not one of http or https")
    }
    if !url.user.isEmpty {
      throw invalid(ctx, "its URL holds a user name or a password")
    }
    return url.text
  }

  // A token the caller kept, checked against the call that would use it.
  static func resumed(_ ctx: Context, _ given: Value, _ call: BinaryCall, _ dialects: [Value]) throws -> VMap {
    let token = try slotToken(ctx, given.asMap, "give it to that entity's resume()")
    if call.name != gp(token, "entity").asString || call.slot != gp(token, "slot").asString {
      throw invalid(ctx, "it is for another entity or slot")
    }
    if !dialects.contains(gp(token, "dialect")) {
      throw invalid(ctx, dialects.isEmpty ? "what it is given to is not written in an upload session"
        : "it is for another kind of upload session")
    }
    if !sameMatch(ctx, gp(token, "match"), .map(call.match)) {
      throw invalid(ctx, "it is for another record")
    }
    guard let offset = SessionRun.whole(gp(token, "offset")), let size = SessionRun.whole(gp(token, "size")),
      offset <= size
    else {
      throw invalid(ctx, "it holds no whole offset within a whole size")
    }
    let digest = gp(token, "sha256")
    if !isNil(digest) && !(digest.asString.map { SessionRun.sha256Form($0) } ?? false) {
      throw invalid(ctx, "it holds a digest that is no SHA-256")
    }
    let url = try tokenUrl(ctx, token)
    if let far = call.far, url != far.url {
      throw invalid(ctx, "it is of a session at another link")
    }
    if let end = LinkRequest.endOf(gp(token, "expires")), end.at <= LinkRequest.now {
      (ctx.client?.binaryTransfers as? BinaryFeature)?.dropSession(url)
      throw ctx.makeError("binary_session_expired", "The upload session ended at " + end.text + ": open a new one.")
    }
    let out = VMap(token.entries)
    out.entries["url"] = .string(url)
    return out
  }

  // The link that a token stands for, with the headers that the model states:
  // what an answer stated is no part of a token.
  static func tokenLink(_ token: VMap, _ fact: Value, _ from: WireUrl?) -> Link {
    let link = Link(readUrl(nil, gp(token, "url").asString)!, from, fact)
    link.headers = LinkRequest.headerTexts(gpath(fact, "send", "headers"))
    link.completes = VMap(gp(token, "completes").asMap?.entries ?? [:])
    return link
  }

  // What an upload session's dialect puts on the wire at a URL, by its plugin.
  // It is asked for before any request, so that a file which it cannot take opens
  // no session. The source is nil where the call was given up on.
  static func dialect(_ feature: BinaryFeature, _ call: BinaryCall, _ fact: Value, _ source: BinarySourceBase?,
    _ size: Int64?) throws -> BinaryLinkDialect
  {
    let name = SessionRun.plugin(gp(fact, "session"))!
    let dialect = try feature.plugin(call, name, "This upload session").linkDialect!
    if nil == source {
      return dialect
    }
    if nil == size && dialect.sized {
      throw call.ctx.makeError("binary_source_refused", "put() needs the size of what it sends to this upload " +
        "session: give a source that knows it, or the size option.")
    }
    if 0 == size && !dialect.empty {
      throw call.ctx.makeError("binary_source_refused", "This upload session takes no empty file.")
    }
    return dialect
  }

  // One request at a session's URL, with a transfer record of its own: the call's
  // is the whole upload's, and `retry` reads here which request is an append.
  private static func request(_ ctx: Context, _ link: Link, _ asked: BinaryAsked, _ source: BinarySourceBase? = nil,
    _ size: Int64? = nil) throws -> Response
  {
    try LinkRequest.admit(ctx, link, asked.method)
    let transfer = vm(
      ("slot", .string(gp(ctx.transfer, "slot").asString ?? "")),
      ("direction", .string("write")),
      ("via", .string("link")),
      ("link", link.fact),
      ("leg", .bool(true)),
      ("append", .bool(nil != source)),
      ("count", .int(0)),
      ("attempt", .int(0)))
    if let size = size {
      transfer.entries["size"] = .int(size)
    }
    let headers = VMap(link.headers.entries)
    if nil != source && nil == headers.entries["content-type"] {
      headers.entries["content-type"] = .string(octetMedia)
    }
    _ = headers.entries.removeValue(forKey: "content-length")
    for (name, value) in asked.headers.sorted(by: { $0.key < $1.key }) {
      headers.entries[name] = .string(value)
    }
    let given = vm(("method", .string(asked.method)), ("transfer", .map(transfer)), ("headers", .map(headers)))
    if let signal = ctx.ctrl.signal {
      given.entries["signal"] = .nat(signal)
    }

    let plan = source.map { BodyPlan([$0], wireText(gp(headers, "content-type"))) }
    defer { plan?.release() }
    if let plan = plan {
      planBody(ctx, plan, given, transfer)
    }
    let response: Response
    do {
      response = try LinkRequest.answered(ctx, LinkRequest.ask(ctx, link, given))
    } catch {
      if let failure = plan?.failure, !ctx.ctrl.cancelled {
        throw failure
      }
      throw error
    }
    LinkRequest.noted(ctx, link, response)
    return response
  }

  // The JSON of an answer as data, or none where it holds none, or more than is
  // read of one.
  private static func jsonOf(_ ctx: Context, _ response: Response) -> Value {
    let type = Response.headerValue(response.headers, "content-type")
    return !type.isEmpty && !isJsonMedia(.string(type)) ? .noval
      : (try? readJson(boundedText(response, answerMax))) ?? .noval
  }

  // What an answer says of the session, with its refusal as `err`.
  private struct Reply {
    let told: BinaryTold
    var err: Error? = nil
    var after: String? = nil
  }

  // A session reached at the URL that an answer hands out. The dialect's plugin
  // says what each request is and reads what it is answered.
  final class LinkWay: BinarySessionWay {
    let ctx: Context
    private let feature: BinaryFeature
    private let of: BinaryCall
    private let link: Link
    private let dialect: BinaryLinkDialect
    private let match: Value
    private var size: Int64?
    // Whether this call opened the session, and has not asked it a thing yet.
    private var opened: Bool
    private var ends: LinkRequest.End?
    private var registered = false

    // The answer by which the upload is complete, and the JSON that it held.
    private(set) var last: Response? = nil
    private(set) var answer: Value = .noval

    init(_ feature: BinaryFeature, _ ctx: Context, _ call: BinaryCall, _ link: Link, _ dialect: BinaryLinkDialect,
      _ size: Int64?, _ token: VMap?)
    {
      self.feature = feature
      self.ctx = ctx
      self.of = call
      self.link = link
      self.dialect = dialect
      self.size = size
      match = token.map { gp($0, "match") } ?? .map(call.match)
      opened = nil == token
      ends = token.map { LinkRequest.endOf(gp($0, "expires")) } ?? link.ends
    }

    var call: String { "put()" }
    var signals: Bool { dialect.signals }
    var grain: Int64 { dialect.grain }
    var most: Int64 { dialect.most }
    var empty: Bool { dialect.empty }

    func offset() throws -> SessionRun.Read {
      let reply = try asked("offset", dialect.offset(size))
      if let err = reply.err {
        throw err
      }
      let told = reply.told
      guard let offset = told.offset.value, told.size != .unfit else {
        throw SessionRun.unfit(ctx)
      }
      if opened && 0 < offset {
        try begun(offset, told.size.value ?? size, told.complete)
      }
      opened = false
      size = size ?? told.size.value
      return SessionRun.Read(offset: offset, size: told.size.value, limit: told.limit, complete: told.complete)
    }

    // A session that the API hands out with bytes in it. Nothing shows whose they
    // are, so this file follows them only where the caller resumes it.
    private func begun(_ offset: Int64, _ size: Int64?, _ complete: Bool?) throws {
      if true == complete || (size.map { $0 <= offset } ?? false) {
        throw SessionRun.conflict(ctx, "held a whole file before this call sent any of its own: ask the API for " +
          "another session")
      }
      // No token goes without a size, and neither does the upload.
      if let size = size {
        let state = SessionRun.State()
        state.size = size
        state.told.offset = offset
        keep(state, true)
        throw SessionRun.conflict(ctx, "held \(offset) bytes before this call sent any: give token() as the " +
          "resume option to go on from there, or end it with BinarySource.abort() and ask the API for another")
      }
    }

    func append(_ cursor: SessionRun.Cursor, _ offset: Int64, _ length: Int64, _ last: Bool) throws
      -> SessionRun.Said
    {
      let reply = try asked("append", dialect.append(offset, length, size, last),
        SessionRun.SliceSource(cursor, offset, length))
      let told = reply.told
      // An answer that does not say how far it got is as good as lost.
      if nil == reply.err && .unfit == told.offset {
        return SessionRun.Said(offset: told.offset, complete: nil, err: SessionRun.unfit(ctx), after: nil)
      }
      return SessionRun.Said(offset: told.offset, complete: told.complete, err: reply.err, after: reply.after)
    }

    func keep(_ state: SessionRun.State) {
      keep(state, false)
    }

    // The slot's token from now on. It outlives the call, so its URL is masked
    // for as long as the client lives.
    private func keep(_ state: SessionRun.State, _ begun: Bool) {
      if !registered {
        registered = true
        for form in capabilityForms(ctx, link.url.text) {
          ctx.utility?.cleanAdd(ctx, .string(form))
        }
      }
      let token = vm(
        ("binary$", .string(SessionRun.tokenKind)),
        ("entity", .string(of.name)),
        ("slot", .string(of.slot)),
        ("dialect", gp(link.fact, "session")),
        ("match", match),
        ("url", .string(link.url.text)),
        ("size", .int(state.size!)),
        ("offset", .int(state.told.offset!)))
      if let digest = state.told.sha256 {
        token.entries["sha256"] = .string(digest)
      }
      if let ends = ends {
        token.entries["expires"] = .string(ends.text)
      }
      if !link.completes.entries.isEmpty {
        token.entries["completes"] = .map(link.completes)
      }
      feature.keepSession(of.held, of.slot, token, begun)
    }

    // A refusal of the SDK's own ends the upload.
    private func asked(_ phase: String, _ asked: BinaryAsked, _ source: BinarySourceBase? = nil) throws -> Reply {
      let response: Response
      do {
        response = try LinkSession.request(ctx, link, asked, source, size)
      } catch where !SessionRun.refusal(error) {
        return Reply(told: BinaryTold(), err: error)
      }

      let status = response.status
      let headers = BinaryFeature.headerMap(response.headers.asMap)
      let taken = 200..<300 ~= status || dialect.partial(status)
      let record = taken && dialect.bodied ? LinkSession.jsonOf(ctx, response) : .noval
      let told = dialect.told(BinaryAnswer(phase: phase, status: status, headers: headers, record: record, size: size))
      if !taken {
        return Reply(told: told,
          err: LinkRequest.failed(ctx, response, "The file could not be written in its upload session"),
          after: Response.headerValue(.map(headers), "retry-after"))
      }
      if told.complete ?? (nil != size && size == told.offset.value) {
        last = response
        answer = dialect.bodied ? record : LinkSession.jsonOf(ctx, response)
      }
      response.cancel?()
      ends = LinkRequest.endOf(told.expires) ?? ends
      return Reply(told: told)
    }
  }

  // The link that a token's session was handed out by, and the point that states
  // it. A session has no operation of its own to end it: one that hands it out
  // says whether it may be.
  private static func handedBy(_ ctx: Context, _ token: VMap) throws -> (fact: Value, point: VMap?) {
    let entity = gp(token, "entity").asString ?? ""
    let dialect = gp(token, "dialect")
    var ways: [(by: Filed, fact: Value, point: VMap?)] = []
    for (op, def) in gpath(ctx.config.map { .map($0) } ?? .noval, "entity", entity, "op").asMap?.entries ?? [:] {
      for point in gp(def, "points").asList?.items ?? [] {
        for fact in gp(point, "links").asList?.items ?? []
        where "write" == gp(fact, "dir").asString && gp(token, "slot") == gp(fact, "slot") &&
          !isNil(dialect) && dialect == gp(fact, "session")
        {
          ways.append((Filed(op, gpath(point, "select", "$action").asString), fact, point.asMap))
        }
      }
    }
    guard let first = ways.first else {
      if "link" != entity || .string("") != gp(token, "slot") || nil == SessionRun.plugin(dialect) {
        throw invalid(ctx, "it is of no slot that this SDK writes in an upload session")
      }
      try LinkRequest.directAllowed(ctx)
      return (BinaryLink.factOf("write", .noval, dialect), nil)
    }
    let allowed = option(ctx, DERIVED.allowop)
    if let way = ways.first(where: { way in opKeys(entity, way.by).contains { allows(allowed, $0) } }) {
      return (way.fact, way.point)
    }
    throw ctx.makeError("point_op_allow", "Operation \"" + first.by.op + (first.by.action.map { ":" + $0 } ?? "") +
      "\" not allowed by SDK option " + optionPath("allow.op") + " value: \"" +
      listText(option(ctx, OPTION["allow.op"])) + "\"")
  }

  // Ends an upload session at its URL, by a request of no operation.
  static func abandon(_ root: Context, _ given: VMap?, _ ctrl: VMap?) throws {
    let feature = root.client!.binaryTransfers as! BinaryFeature
    let transfer = vm(("slot", .string("")), ("direction", .string("write")), ("count", .int(0)))
    try LinkRequest.hookless(root, ctrl, transfer) { ctx in
      if let refused = feature.refusesWrite(ctx) {
        throw refused
      }
      let token = VMap(try slotToken(ctx, given, ending(ctx, given)).entries)
      let (fact, point) = try handedBy(ctx, token)
      ctx.point = point
      token.entries["url"] = .string(try tokenUrl(ctx, token))
      let link = tokenLink(token, fact, LinkRequest.baseOf(ctx))
      let call = BinaryCall(entity: nil, ctx: ctx, slot: "", direction: "write", select: VMap(), run: { _, _ in .noval })
      let response = try request(ctx, link, dialect(feature, call, fact, nil, nil).abandon())
      if !(200..<300 ~= response.status) && !over.contains(response.status) {
        throw LinkRequest.failed(ctx, response, "The upload session could not be ended")
      }
      response.cancel?()
      feature.dropSession(link.url.text)
    }
  }
}
