// ProjectName SDK binary feature plugin: indirect - a slot whose bytes move by
// a link that an operation answers, files at links of the caller's own, and the
// upload sessions that links open.

import Foundation

extension BinaryPlugin {
  public static let indirect: BinaryPlugin = {
    var plugin = BinaryPlugin(name: "indirect")
    plugin.indirect = Indirect()
    return plugin
  }()

  private final class Indirect: BinaryIndirect {
    func source(_ ctx: Context, _ url: Any?, _ opts: VMap?) throws -> BinaryFar {
      return try BinaryLink(ctx, url, opts)
    }

    func read(_ feature: BinaryFeature, _ call: BinaryCall, _ opts: VMap?, _ ctrl: VMap?, _ transfer: VMap) throws {
      try LinkCall(feature, call, transfer).run(opts, ctrl)
    }

    func write(_ feature: BinaryFeature, _ call: BinaryCall, _ source: Any, _ opts: VMap?, _ ctrl: VMap?,
      _ transfer: VMap) throws
    {
      try LinkCall(feature, call, transfer).write(source, opts, ctrl)
    }

    func show(_ feature: BinaryFeature, _ call: BinaryCall, _ opts: VMap?, _ ctrl: VMap?, _ transfer: VMap) throws {
      try LinkCall(feature, call, transfer, true).run(opts, ctrl)
    }

    func abort(_ ctx: Context, _ token: VMap?, _ ctrl: VMap?) throws {
      try LinkSession.abandon(ctx, token, ctrl)
    }
  }
}

// One call by a link: the operation that hands the link out, and within its
// run the leg, the request at the link's URL, or the requests of the upload
// session that it opens. The transfer holds its closures, so each holds it weakly.
final class LinkCall {
  typealias Link = LinkRequest.Link
  typealias Form = LinkRequest.Form
  typealias SessionRun = BinaryFeature.SessionRun

  // This near its end, a link that has been used, or that a record held, is
  // asked for again.
  private static let margin: Int64 = 60000

  // Another link would be answered the same: too large, a wrong range, too often.
  private static let standing = [413, 416, 429]

  private static let gone = [401, 403, 410]

  // The methods that move a file, by its direction.
  private static let methods = ["read": ["GET"], "write": ["PUT", "POST", "PATCH"]]

  private static let formFile = "file"

  // A URL, or a path from the root of its server: any other text is relative to
  // the path of the answer that it stands in.
  private static let rooted = try! NSRegularExpression(
    pattern: "^\\s*(?:[a-z][a-z0-9+.-]*:)?[/\\\\]", options: .caseInsensitive)

  private static let octetMedia = "application/octet-stream"

  private static let hex = [64: "sha-256", 128: "sha-512"]
  private static let base64 = [43: "sha-256", 86: "sha-512"]
  private static let digestField = try! NSRegularExpression(
    pattern: "^sha-(?:256|512)=:([A-Za-z0-9+/]+={0,2}):\\z", options: .caseInsensitive)

  private let feature: BinaryFeature
  private let call: BinaryCall
  private let transfer: VMap
  private let peek: Bool
  private var link: Link? = nil
  // Whether the link is one the entity's record held before the call.
  private var held = false
  private var links: Int64 = 0
  private var legs: Int64 = 0
  // The operation's run, whose control holds a failure that is not thrown.
  private var ran: Context? = nil
  private var source: BinarySourceBase? = nil
  // What a write was given for an upload session: its options, and the token of
  // one that it takes up again.
  private var opts: VMap? = nil
  private var token: VMap? = nil

  init(_ feature: BinaryFeature, _ call: BinaryCall, _ transfer: VMap, _ peek: Bool = false) {
    self.feature = feature
    self.call = call
    self.transfer = transfer
    self.peek = peek
  }

  private var config: Value { call.ctx.config.map { .map($0) } ?? .noval }

  func run(_ opts: VMap?, _ ctrl: VMap?) throws {
    if let far = call.far as? BinaryLink {
      try alone(far, ctrl)
    } else {
      try operate(opts, ctrl)
    }
  }

  func write(_ given: Any, _ opts: VMap?, _ ctrl: VMap?) throws {
    self.opts = opts
    source = try sourceOf(given, ctrl?.entries["signal"]?.asNative as? () -> Bool)
    // A stream that no request came to read is let go all the same.
    defer { source?.release() }
    if let size = source?.size {
      transfer.entries["total"] = .int(size)
    }
    try sessions()
    try run(opts, ctrl)
  }

  // What a write was handed, checked before a link to it is asked for. Nil
  // where the call is given up on as its stream is read: its run then says so.
  private func sourceOf(_ given: Any, _ signal: (() -> Bool)?) throws -> BinarySourceBase? {
    let ctx = call.ctx
    if !isNil(gp(opts, "digest")) {
      throw ctx.makeError("binary_link_refused", "The digest option sends a header, and a file sent to a " +
        "link goes with none but those that the link states.")
    }
    var read = given as? Value ?? (given as? String).map { .string($0) } ?? .nat(given)
    if isStream(read) {
      do {
        read = try rawContent(ctx, read, signal)
      } catch where signal?() == true {
        return nil
      }
    }
    guard let source = asSource(read) else {
      throw ctx.makeError("binary_source_refused", "put() takes Data, [UInt8], a String, a stream or a " +
        "source built by BinarySource.")
    }
    if source.spent {
      throw ctx.makeError("binary_source_spent", "A stream source is read once, and this one has been: " +
        "build a new one to send it again.")
    }
    return source
  }

  // What the upload sessions that this call may open ask of it, checked before
  // any request: a file that none of its links takes is refused at once.
  private func sessions() throws {
    let resume = gp(opts, "resume")
    if !isNil(resume) {
      token = try LinkSession.resumed(call.ctx, resume, call, stated().map { gp($0, "session") }.filter { !isNil($0) })
    }
    var refusal: Error? = nil
    for fact in stated() {
      do {
        if !isNil(gp(fact, "session")) {
          _ = try dialect(fact)
        }
        return
      } catch {
        refusal = refusal ?? error
      }
    }
    if let refusal = refusal {
      throw refusal
    }
  }

  // The links of every point that this call may go to.
  private func stated() -> [Value] {
    if let far = call.far as? BinaryLink {
      return facts(mapv(("links", .list([far.fact("write")]))))
    }
    let action = LinkCall.text(gp(call.select, "$action"))
    return LinkCall.listOf(gpath(config, "entity", call.name, "op", call.op, "points"))
      .filter { action == LinkCall.text(gpath($0, "select", "$action")) }.flatMap { facts($0) }
  }

  private func dialect(_ fact: Value) throws -> BinaryLinkDialect {
    return try LinkSession.dialect(feature, call, fact, source, size)
  }

  private var size: Int64? {
    return SessionRun.whole(gp(opts, "size")) ?? source?.size ?? SessionRun.whole(gp(token, "size"))
  }

  // The run of the link's own operation, which the leg is a part of.
  private func operate(_ opts: VMap?, _ ctrl: VMap?) throws {
    let args = gp(opts, "args")
    if !isNil(args) && nil == args.asMap {
      throw call.ctx.makeError("request_args_invalid", "The args option is a map: the fields that the " +
        "operation which answers the link takes.")
    }
    let linking: (VMap) -> Bool = { [weak self] point in self.map { !$0.facts(.map(point)).isEmpty } ?? false }
    let before: (Context) -> Void = { [weak self] ctx in self?.before(ctx) }
    let answered: (Context) throws -> Void = { [weak self] ctx in try self?.answered(ctx) }
    transfer.entries["via"] = .string("link")
    transfer.entries["filed"] = .nat(call.filed!)
    transfer.entries["held"] = .bool(nil != token || !asks)
    transfer.entries["linking"] = .nat(linking)
    transfer.entries["before"] = .nat(before)
    transfer.entries["answered"] = .nat(answered)
    transfer.entries["again"] = .nat(again)
    let passed = VMap(ctrl?.entries ?? [:])
    passed.entries["transfer"] = .map(transfer)
    let asked = VMap(args.asMap?.entries ?? [:])
    for (name, value) in call.select.entries {
      asked.entries[name] = value
    }
    _ = try call.run(asked, passed)
    if writes && !peek, let ran = ran, nil == ran.ctrl.err, try complete(ctrl) {
      ended()
    }
  }

  private var again: (Context, [String: String]) throws -> Response {
    return { [weak self] ctx, headers in
      guard let self = self else {
        throw abortError(ctx)
      }
      return try self.fetch(ctx, self.asking(headers))
    }
  }

  // A session that has done all it was opened for leaves no token.
  private func ended() {
    if let link = link, !isNil(gp(link.fact, "session")) {
      feature.dropSession(link.url.text)
    }
  }

  // The operation that tells the API its bytes have arrived, as any other call
  // of it: false where that fails without a throw. The entity takes the answer
  // only where that is its own record.
  private func complete(_ ctrl: VMap?) throws -> Bool {
    guard let link = link, let complete = gp(link.fact, "complete").asMap else {
      return true
    }
    let ctx = call.ctx
    let entity = call.entity!
    let told = SessionRun.copyOf(entity)
    let passed = SessionRun.innerCtrl(ctx, ctrl)
    let throwing = passed.entries["throw"] != .bool(false)
    passed.entries["throw"] = .bool(true)
    do {
      try SessionRun.operate(told, LinkCall.text(gp(complete, "op")), LinkCall.endArgs(link), passed)
    } catch where !throwing {
      return false
    }

    let field = gpath(config, "entity", entity.getName(), "id", "field").asString ?? ""
    let id = LinkCall.text(gp(entity.data, field), gp(entity.match, field))
    if !id.isEmpty && id == LinkCall.text(gp(told.data, field)) {
      entity.data = told.data
      entity.match = told.match
    }
    return true
  }

  // A link the caller gave: no operation, so no hooks, and held by the
  // client's allow options as direct() is.
  private func alone(_ far: BinaryLink, _ ctrl: VMap?) throws {
    let root = call.ctx.client!.getRootCtx()
    try LinkRequest.directAllowed(root)
    transfer.entries["again"] = .nat(again)
    try LinkRequest.hookless(root, ctrl, transfer) { ctx in
      if conditional {
        throw ctx.makeError("binary_link_refused", "ifMatch and ifNoneMatch go with the request for a link, " +
          "and none is asked for here.")
      }
      take(try far.link(ctx, call.direction, nil != token))
      try move(ctx)
      ended()
    }
  }

  private var writes: Bool { "write" == call.direction }

  private var plain: Bool { isNil(gp(call.select, "$action")) }

  private var conditional: Bool { !isNil(gp(transfer, "ifMatch")) || !isNil(gp(transfer, "ifNoneMatch")) }

  // Whether asking again changes nothing at the API: an action hands out
  // links, and a plain load reads. A part's operation is asked for each part.
  private var asks: Bool { call.parts || !plain || "load" == call.op }

  // Another link and its leg stay within the attempts a transfer has.
  private var renewable: Bool {
    return asks && max(links, legs) < numericOption(feature.option("attempts"), SessionRun.attemptsDefault, 1)
  }

  // The URL of the operation's own request, which a link in its answer may be
  // relative to.
  private static func askedAt(_ ctx: Context) throws -> String {
    let result = ctx.result
    ctx.result = Result(nil)
    defer { ctx.result = result }
    do {
      return try ctx.utility!.makeUrl(ctx)
    } catch {
      throw ctx.makeError("binary_link_refused", "The file transfer does not use its link: it is relative to " +
        "the URL of an answer, and the entity does not hold what that URL is made of.")
    }
  }

  // Before the operation's request: the entity's record may hold the link, and
  // a token does. Then nothing is asked, and the answer the steps after it read
  // is empty. A refusal is that request's answer, as any of a hook is.
  private func before(_ ctx: Context) {
    ran = ctx
    if (nil == token && (call.parts || !plain)) || nil != (ctx.out["request"] ?? nil) {
      return
    }
    do {
      guard let found = try heldBy(ctx) else {
        return
      }
      take(found)
      held = true
      let response = Response(vm(("status", .int(200)), ("body", .null)))
      ctx.result = Result(nil)
      ctx.response = response
      ctx.out["request"] = response
    } catch {
      ctx.out["request"] = error
    }
  }

  // The link that a token or the entity's record holds, or nil where one is to
  // be asked for.
  private func heldBy(_ ctx: Context) throws -> Link? {
    let asks = nil == token && self.asks
    if conditional {
      if asks {
        return nil
      }
      throw ctx.makeError("binary_link_refused", "ifMatch and ifNoneMatch go with the request for a link, and " +
        "this link is one the entity holds already.")
    }
    let record = (ctx.entity as? ProjectNameEntityBase ?? call.entity!).data
    func read(_ from: String) throws -> Link? {
      if let token = token {
        return LinkSession.tokenLink(token, facts(pointOf(ctx))[0], readUrl(nil, from))
      }
      return try readLink(ctx, record, .noval, from)
    }
    let found = try read(ctx.spec!.base)
    // Which answer a record came from is not known: a list's has another URL.
    if asks && (nil == found || found!.relative || !LinkCall.fresh(found!, record)) {
      return nil
    }
    guard let link = found else {
      throw missing(ctx)
    }
    return link.relative ? try read(LinkCall.askedAt(ctx)) : link
  }

  private func answered(_ ctx: Context) throws {
    var kept = false
    defer {
      if !kept, let result = ctx.result {
        result.body = .noval
        result.text = nil
        result.resdata = .noval
        result.resmatch = nil
        ctx.out["result"] = result
      }
    }
    if !held {
      take(try given(ctx))
    }
    if peek {
      transfer.entries["stated"] = .map(LinkCall.shown(link!))
      return
    }
    try move(ctx)
    // The answer to a plain load is the entity's record, and that to a
    // part's operation the part's.
    kept = !held && (call.parts || (plain && "load" == ctx.op?.name))
  }

  private func move(_ ctx: Context) throws {
    defer { transfer.entries["leg"] = .bool(false) }
    if !isNil(gp(link!.fact, "session")) {
      try session(ctx)
      return
    }
    let response = try fetch(ctx, asking())
    if writes {
      response.cancel?()
      BinaryFeature.stored(transfer, response.status, response.headers)
      return
    }
    // The reader counts the body it reads as an attempt.
    transfer.entries["attempt"] = .int(legs - 1)
    try (gp(transfer, "receive").asNative as? (Context, Response) throws -> Void)?(ctx, response)
  }

  // The file goes to an upload session in appends. All of them are this one
  // transfer, and one that fails for good leaves the slot its token.
  private func session(_ ctx: Context) throws {
    guard let source = source else {
      throw abortError(ctx)
    }
    let state = SessionRun.State()
    if let token = token {
      state.size = SessionRun.whole(gp(token, "size"))
      state.told = (SessionRun.whole(gp(token, "offset")), gp(token, "sha256").asString, nil)
      state.resumed = true
    }
    let link = self.link!
    let way = LinkSession.LinkWay(feature, ctx, call, link, try dialect(link.fact), size, token)
    transfer.entries["link"] = link.fact
    transfer.entries["leg"] = .bool(true)
    do {
      try feature.drive(way, state, source, transfer, opts, ctx.ctrl.signal.map { vm(("signal", .nat($0))) })
    } catch {
      let known = error as? ProjectNameError
      ctx.result?.status = known?.status ?? -1
      if nil != state.refused || "binary_session_expired" == known?.code {
        ended()
      }
      throw error
    }
    BinaryFeature.stored(transfer, way.last?.status ?? -1, way.last?.headers ?? .noval)
    if !isNil(way.answer) {
      gp(transfer, "info").asMap?.entries["answer"] = way.answer
    }
  }

  // What a read's leg asks of the file, a resume's own part and validator over
  // the call's.
  private func asking(_ over: [String: String] = [:]) -> VMap {
    let headers = VMap()
    if !writes {
      for (name, value) in feature.fileHeaders(transfer) {
        headers.entries[name] = .string(value)
      }
      for (name, value) in over {
        headers.entries[name] = .string(value)
      }
    }
    return headers
  }

  // The link in the answer the operation has just had.
  private func given(_ ctx: Context) throws -> Link {
    let result = ctx.result!
    if 300 <= result.status {
      throw ctx.makeError("request_status", "request: \(result.status): \(result.statusText)")
    }
    result.ok = true
    _ = ctx.utility!.transformResponse(ctx)
    result.ok = false
    let record = result.resdata.asList.map { $0.items.first ?? .noval } ?? result.resdata
    let from = ctx.out["answerUrl"] as? String ?? ""
    guard let link = try readLink(ctx, record, .map(result.headers), from.isEmpty ? ctx.spec!.url : from) else {
      throw missing(ctx)
    }
    return link
  }

  private func pointOf(_ ctx: Context) -> Value {
    return ctx.point.map { .map($0) } ?? .noval
  }

  // The links a point states for this slot, in this direction: to the file,
  // then to an upload session that the SDK knows. A token goes by one of its own
  // kind alone.
  private func facts(_ point: Value) -> [Value] {
    let facts = LinkCall.listOf(gp(point, "links"))
      .filter { call.slot == gp($0, "slot").asString && call.direction == gp($0, "dir").asString }
    let sessions = facts.filter { writes && nil != SessionRun.plugin(gp($0, "session")) }
    return token.map { token in sessions.filter { gp(token, "dialect") == gp($0, "session") } }
      ?? facts.filter { isNil(gp($0, "session")) } + sessions
  }

  // The first of them that the record holds.
  private func readLink(_ ctx: Context, _ record: Value, _ headers: Value, _ from: String) throws -> Link? {
    func stated(_ path: Value) -> Value {
      return SessionRun.valueAt(path, record, headers)
    }
    func each(_ paths: Value) -> VMap {
      let found = VMap()
      for (name, path) in paths.asMap?.entries ?? [:] where !isNil(stated(path)) {
        found.entries[name] = stated(path)
      }
      return found
    }
    for fact in facts(pointOf(ctx)) {
      let url = stated(gp(fact, "url"))
      if isNil(url) || .string("") == url {
        continue
      }
      let send = gp(fact, "send")
      let at = readUrl(nil, from)
      let link = Link(try LinkCall.urlOf(ctx, url, at), at, fact)
      link.relative = !LinkCall.matches(LinkCall.rooted, wireText(url))
      link.form = writes && isNil(gp(fact, "session"))
        ? LinkCall.formOf(stated(gp(fact, "fields")), gp(send, "file").asString) : nil
      link.method = LinkCall.text(stated(gp(fact, "method")), gp(send, "method"),
        .string(!writes ? "GET" : nil == link.form ? "PUT" : "POST")).uppercased()
      link.headers = LinkRequest.headerTexts(gp(send, "headers"))
      let given = gp(fact, "headers")
      for (name, value) in LinkRequest.headerTexts(nil == given.asString ? .map(each(given)) : stated(given)).entries {
        link.headers.entries[name] = value
      }
      link.completes = each(gpath(fact, "complete", "fields"))
      link.digest = LinkCall.digestOf(stated(gp(fact, "digest")))
      link.ends = LinkRequest.endOf(stated(gp(fact, "expires")))
      return link
    }
    return nil
  }

  private func missing(_ ctx: Context) -> ProjectNameError {
    let action = LinkCall.text(gp(call.select, "$action"))
    let places = facts(pointOf(ctx)).map { LinkCall.text(gp($0, "url")) }.joined(separator: " or ")
    return ctx.makeError("binary_link_missing", "The binary slot \"" + call.slot + "\" of entity \"" + call.name +
      "\" is " + (writes ? "written" : "read") + " by a link, and " +
      (asks ? "the answer to " : "the record that the entity has from ") + call.op +
      (action.isEmpty ? "" : " (" + action + ")") + " holds none at " +
      (places.isEmpty ? "the place the model names" : places) + ".")
  }

  private func take(_ link: Link) {
    links += 1
    self.link = link
    transfer.entries["media"] = .string(LinkCall.text(gp(link.fact, "media"), .string("*/*")))
    transfer.entries["digest"] = link.digest.map { .nat($0) } ?? .noval
  }

  // Asks the link's operation again, for a link under a key of its own.
  private func renew(_ ctx: Context) throws {
    let utility = ctx.utility!
    let result = ctx.result!
    transfer.entries["leg"] = .bool(false)
    _ = transfer.entries.removeValue(forKey: "link")
    LinkCall.rekey(ctx)
    ctx.out.removeValue(forKey: "request")
    ctx.out["request"] = try utility.makeRequest(ctx)
    // The step that waits on this one holds the call's result.
    result.take(ctx.result!)
    ctx.result = result
    _ = utility.resultBasic(ctx)
    _ = utility.resultHeaders(ctx)
    _ = utility.resultBody(ctx)
    _ = utility.graphqlErrors(ctx)
    if let err = result.err {
      throw err
    }
    held = false
    take(try given(ctx))
  }

  // The answer that carries the file, or takes it, by a new link where one used
  // before is about to end or the far end refuses the one in hand: once each.
  private func fetch(_ ctx: Context, _ headers: VMap) throws -> Response {
    if link!.used && LinkCall.due(link!) && renewable {
      try renew(ctx)
    }
    var renewed = false
    while true {
      let response = try leg(ctx, headers)
      let status = response.status
      if 200 == status || 206 == status || (writes && 200..<300 ~= status) {
        return response
      }
      if !renewed && 400..<500 ~= status && !LinkCall.standing.contains(status) && renewable &&
        (!writes || source!.replayable)
      {
        response.cancel?()
        try renew(ctx)
        renewed = true
        continue
      }
      throw LinkCall.gone.contains(status)
        ? LinkRequest.failed(ctx, response, "The link to the file is no longer accepted", "binary_link_expired")
        : LinkRequest.failed(ctx, response, "The file could not be " + (writes ? "written" : "read") + " by its link")
    }
  }

  private func leg(_ ctx: Context, _ headers: VMap) throws -> Response {
    let link = self.link!
    let moving = LinkCall.methods[call.direction]!
    try LinkRequest.admit(ctx, link, link.method, moving.contains(link.method) ? nil : "it is for a " + link.method +
      ", and a file is " + (writes ? "written" : "read") + " with " + moving.joined(separator: " or "))

    link.used = true
    legs += 1
    transfer.entries["link"] = link.fact
    transfer.entries["leg"] = .bool(true)
    ctx.result?.status = -1

    let all = VMap(link.headers.entries)
    for (name, value) in headers.entries {
      all.entries[name] = value
    }
    let sent = vm(("method", .string(link.method)), ("transfer", .map(record(link))), ("headers", .map(all)))
    if let signal = ctx.ctrl.signal {
      sent.entries["signal"] = .nat(signal)
    }
    var plan: BodyPlan? = nil
    defer { plan?.release() }
    if writes {
      plan = try load(ctx, link, sent)
    } else {
      transfer.entries["attempt"] = .int(legs)
    }
    let response: Response
    do {
      response = try LinkRequest.answered(ctx, feature.ready(ctx, transfer, link.method) {
        try LinkRequest.ask(ctx, link, sent)
      })
    } catch {
      // A source that failed as it was read says why; the transport names itself.
      if let failure = plan?.failure, !ctx.ctrl.cancelled {
        throw failure
      }
      throw error
    }
    if writes && nil == plan {
      transfer.entries["count"] = gp(transfer, "total")
    }
    LinkRequest.noted(ctx, link, response)
    return response
  }

  // A request's own: what a late answer to it reads is not what the call has
  // come to by then.
  private func record(_ link: Link) -> VMap {
    return vm(("slot", .string(call.slot)), ("direction", .string(call.direction)), ("via", .string("link")),
      ("filed", .nat(call.filed!)), ("leg", .bool(true)), ("link", link.fact))
  }

  // Puts the file into a write's request, as it is or in the link's form.
  // A source read as it is sent goes by a plan, any other from memory.
  private func load(_ ctx: Context, _ link: Link, _ sent: VMap) throws -> BodyPlan? {
    let source = self.source!
    let headers = gp(sent, "headers").asMap!
    let media = self.media(link.fact)
    let type: String
    let body: Value
    if let form = link.form {
      (type, body) = try LinkCall.encodeForm(ctx, form, source, media)
    } else {
      type = LinkCall.text(gp(headers, "content-type"), .string(source.type ?? ""), .string(media ?? ""),
        .string(LinkCall.octetMedia))
      if let bytes = source as? BinarySource {
        body = .nat(bytes.data)
      } else {
        body = .nat(BodyPlan([source], type))
      }
    }
    headers.entries["content-type"] = .string(type)
    _ = headers.entries.removeValue(forKey: "content-length")
    if let plan = body.asNative as? BodyPlan {
      planBody(ctx, plan, sent, transfer)
      return plan
    }
    transfer.entries["attempt"] = .int((gp(transfer, "attempt").asInt ?? 0) + 1)
    transfer.entries["count"] = .int(0)
    sent.entries["body"] = body
    return nil
  }

  // The type the model declares for the slot, where it is one and no pattern:
  // that of the operation that writes it directly, else the link's.
  private func media(_ fact: Value) -> String? {
    let direct = LinkCall.listOf(gpath(config, "entity", call.name, "op", call.filed!.op, "points")).first {
      "raw" == gpath($0, "body", "kind").asString && call.slot == LinkCall.text(gpath($0, "select", "$action"))
    }
    return [gpath(direct ?? .noval, "body", "media"), gp(fact, "media")].compactMap { $0.asString }
      .first { !$0.isEmpty && !$0.contains("*") }
  }

  private static func listOf(_ value: Value) -> [Value] {
    return value.asList?.items ?? []
  }

  private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
    return nil != pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
  }

  // The first of these that is some text.
  static func text(_ given: Value...) -> String {
    return given.filter { !isNil($0) }.map { wireText($0) }.first { !$0.isEmpty } ?? ""
  }

  // Nil where the link states no field, and names none for the file.
  private static func formOf(_ stated: Value, _ named: String?) -> Form? {
    let file = named.flatMap { $0.isEmpty ? nil : $0 } ?? formFile
    let fields = VMap()
    for (name, value) in stated.asMap?.entries ?? [:] where !isNil(value) && file != name {
      fields.entries[name] = value
    }
    return nil == named && fields.entries.isEmpty ? nil : Form(fields: fields, file: file)
  }

  // The form that a link takes its file in, by the encoder that the SDK's own
  // multipart bodies have.
  private static func encodeForm(_ ctx: Context, _ form: Form, _ source: BinarySourceBase, _ media: String?) throws
    -> (media: String, body: Value)
  {
    guard let encode = ctx.utility?.codec["multipart"] as? Utility.BodyEncoder else {
      throw ctx.makeError("body_codec_missing", "This SDK was generated without a multipart encoder.")
    }
    var fields = form.fields.entries.keys.map { mapv(("name", .string($0))) }
    fields.append(mapv(("name", .string(form.file)), ("binary", .bool(true)), ("media", media.map { .string($0) } ?? .noval)))
    let formed = Context(copying: ctx)
    formed.point = vm(("body", mapv(("kind", .string("multipart")), ("fields", .list(fields)))))
    return try encode(formed, .map(form.fields), vm((form.file, .nat(source))))
  }

  // A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field.
  // Anything else counts as none.
  static func digestOf(_ stated: Value) -> BinaryPlugin.Offered? {
    let text = (stated.asString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if let algorithm = hex[text.utf8.count], let bytes = bytesOf(hex: text) {
      return (algorithm, bytes.base64EncodedString(), false)
    }
    let field = digestField.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
      .flatMap { Range($0.range(at: 1), in: text) }.map { String(text[$0]) }
    var bare = field ?? text
    while bare.hasSuffix("=") {
      bare.removeLast()
    }
    guard let algorithm = base64[bare.utf8.count], nil == field || text.lowercased().hasPrefix(algorithm),
      bare.utf8.allSatisfy({ base64Letter($0) })
    else {
      return nil
    }
    return (algorithm, bare + String(repeating: "=", count: (4 - bare.utf8.count % 4) % 4), false)
  }

  private static func base64Letter(_ b: UInt8) -> Bool {
    return (0x41...0x5a).contains(b) || (0x61...0x7a).contains(b) || (0x30...0x39).contains(b) || 0x2b == b || 0x2f == b
  }

  // Nil where a letter of the text is no hexadecimal digit.
  private static func bytesOf(hex text: String) -> Data? {
    let digits = text.utf8.compactMap { b -> UInt8? in
      switch b {
      case 0x30...0x39: return b - 0x30
      case 0x41...0x46: return b - 0x41 + 10
      case 0x61...0x66: return b - 0x61 + 10
      default: return nil
      }
    }
    return digits.count != text.utf8.count ? nil
      : Data(stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] })
  }

  static func urlOf(_ ctx: Context, _ given: Value, _ base: WireUrl?) throws -> WireUrl {
    guard let url = readUrl(base, (given.asNative as? URL)?.absoluteString ?? wireText(given)) else {
      throw ctx.makeError("binary_link_refused", "The file transfer does not use its link: it is not a URL.")
    }
    return url
  }

  // Whether a link the entity's record held can still be used: it states no end,
  // or a time that is not near. A lifetime counts from an answer long past, and an
  // end in a header went with that answer.
  private static func fresh(_ link: Link, _ record: Value) -> Bool {
    let expires = gp(link.fact, "expires")
    return link.ends.map { !$0.lasting && !due(link) } ??
      (!text(expires).hasPrefix(SessionRun.header) && isNil(SessionRun.valueAt(expires, record, .noval)))
  }

  private static func due(_ link: Link) -> Bool {
    return link.ends?.before(margin) == true
  }

  private static func shown(_ link: Link) -> VMap {
    let info = vm(("url", .string(link.url.text)))
    let session = gp(link.fact, "session")
    if isNil(session) {
      info.entries["method"] = .string(link.method)
    } else {
      info.entries["session"] = session
    }
    info.entries["headers"] = .map(VMap(link.headers.entries))
    if let form = link.form {
      info.entries["fields"] = .map(VMap(form.fields.entries))
      info.entries["file"] = .string(form.file)
    }
    if let ends = link.ends {
      info.entries["expires"] = .string(ends.text)
    }
    if "write" == gp(link.fact, "dir").asString && !isNil(gp(link.fact, "complete")) {
      info.entries["complete"] = .map(endArgs(link))
    }
    return info
  }

  // What the operation that ends a write takes beside the arguments of the match.
  private static func endArgs(_ link: Link) -> VMap {
    let args = VMap()
    let action = gpath(link.fact, "complete", "action")
    if !isNil(action) {
      args.entries["$action"] = action
    }
    for (name, value) in link.completes.entries {
      args.entries[name] = value
    }
    return args
  }

  // A server that honours the first request's key would answer it again, with
  // the link that has just been refused.
  private static func rekey(_ ctx: Context) {
    let name = SessionRun.keyHeader(ctx)
    guard let spec = ctx.spec,
      let sent = spec.headers.entries.keys.first(where: { name.lowercased() == $0.lowercased() })
    else {
      return
    }
    spec.headers = VMap(spec.headers.entries)
    dropHeaders(spec.headers, [name])
    ctx.client?.features.first { "idempotency" == $0.getName() }?.preRequest(ctx)
    if Response.headerValue(.map(spec.headers), name.lowercased()).isEmpty {
      let key = (0..<12).map { _ in UInt8.random(in: 0...255) }
      spec.headers.entries[sent] = .string(key.map { String($0 >> 4, radix: 16) + String($0 & 15, radix: 16) }.joined())
    }
  }
}

// A file at a URL the caller holds, with a slot handle's methods. There is no
// operation to ask for another link, so its first refusal fails.
final class BinaryLink: BinaryFar {
  private let wire: WireUrl
  private let opts: VMap
  // A number of seconds counts from here, not from each call.
  private let ends: LinkRequest.End?

  init(_ root: Context, _ url: Any?, _ opts: VMap?) throws {
    let ctx = root.utility!.makeContext(["opname": "direct"], root)
    let given = url as? Value ?? (url as? String).map { .string($0) } ?? url.map { .nat($0) } ?? .noval
    wire = try LinkCall.urlOf(ctx, isNil(given) ? .string("") : given, isNil(given) ? nil : LinkRequest.baseOf(ctx))
    self.opts = VMap(opts?.entries ?? [:])
    let session = gp(opts, "session")
    if !isNil(session) && nil == BinaryFeature.SessionRun.plugin(session) {
      throw ctx.makeError("binary_link_refused", "The session option of BinarySource.link() names no upload " +
        "session that this SDK knows.")
    }
    ends = LinkRequest.endOf(gp(opts, "expires")).map { LinkRequest.End(at: $0.at, lasting: false) }
    super.init(ctx, wire.text)
    registerCapability(ctx, wire.text)
  }

  private var session: Value { gp(opts, "session") }

  // What is known of a file at a link that no answer stated.
  static func factOf(_ dir: String, _ media: Value, _ session: Value) -> Value {
    return mapv(("url", .string("")), ("slot", .string("")), ("dir", .string(dir)), ("media", media),
      ("session", session))
  }

  func fact(_ dir: String) -> Value {
    return BinaryLink.factOf(dir, gp(opts, "type"), session)
  }

  // The link as a call uses it, one past the end its caller stated refused: an
  // upload that is taken up again goes by the end in its token. The method
  // given is that of a write.
  func link(_ ctx: Context, _ dir: String, _ resumes: Bool) throws -> LinkRequest.Link {
    if !isNil(session) && "read" == dir {
      throw ctx.makeError("binary_link_refused", "The file transfer does not use its link: it opens an upload " +
        "session, which is written and never read.")
    }
    if !resumes, let ends = ends, ends.at <= LinkRequest.now {
      throw ctx.makeError("binary_link_expired", "The link to the file ended at " + ends.text + ".")
    }
    let link = LinkRequest.Link(wire, LinkRequest.baseOf(ctx), fact(dir))
    link.method = "read" == dir ? "GET" : LinkCall.text(gp(opts, "method"), .string("PUT")).uppercased()
    link.headers = LinkRequest.headerTexts(gp(opts, "headers"))
    link.digest = LinkCall.digestOf(gp(opts, "digest"))
    link.ends = isNil(session) ? nil : ends
    return link
  }
}
