// ProjectName SDK binary feature: upload sessions - send() is a loop that reads
// the offset and appends from it in chunks, whichever way the session is
// reached. An entity's own operations reach one, each request one run of the
// pipeline; the dialect's plugin says what goes on the wire.

import Foundation

// How the loop reaches a session.
protocol BinarySessionWay {
  typealias Run = BinaryFeature.SessionRun

  var ctx: Context { get }

  // The call that the loop runs for, as its messages name it.
  var call: String { get }

  // Whether the dialect says when an upload is complete.
  var signals: Bool { get }

  // Each append but the last is a multiple of this, and none is over `most`.
  var grain: Int64 { get }
  var most: Int64 { get }

  // False where the dialect has no empty append.
  var empty: Bool { get }

  // The size of each append but the last, or nil where the way has no say in it.
  func cut(_ size: Int64, _ chunk: Int64) throws -> Int64?

  func offset() throws -> Run.Read

  func append(_ cursor: Run.Cursor, _ offset: Int64, _ length: Int64, _ last: Bool) throws -> Run.Said

  // Told of each offset that the loop goes on from.
  func keep(_ state: Run.State)
}

extension BinarySessionWay {
  var grain: Int64 { 1 }
  var most: Int64 { Int64.max }
  var empty: Bool { true }

  func cut(_ size: Int64, _ chunk: Int64) throws -> Int64? { nil }

  func keep(_ state: Run.State) {}
}

extension BinaryFeature {
  // The driver of an entity's session, built per call and kept nowhere.
  final class SessionRun {
    private static let chunkDefault: Int64 = 8388608
    static let attemptsDefault: Int64 = 5
    static let tokenKind = "session"

    // The dialect of an upload whose session is an entity of numbered parts.
    static let partsDialect = "parts"

    // What the path of a value holds before a name, where the value is a header's.
    static let header = "header:"

    // The least a server may hold an append to while more than that is left.
    private static let appendFloor: Int64 = 1024

    private static let plugins = ["tus": "session-tus", "ietf": "session-rufh", "graph": "session-graph",
      "google": "session-google"]

    // What the SDK knows of one session, kept for as long as its entity instance
    // lives: where the create said it is, and how far it has gone.
    final class State {
      var location: String? = nil
      var origin: String? = nil
      var size: Int64? = nil
      var resumed = false
      var refused: Int? = nil

      // Of an upload in parts: its record's key, the arguments that found the
      // record, and what of the body that opened it another operation requires as well.
      var of: String? = nil
      var given: VMap? = nil
      var sent: VMap? = nil

      // The size of each part but the last.
      var part: Int64? = nil

      // Of an upload in parts that is complete, and what send() resolved to where
      // that is another entity: its own would hold itself.
      var complete = false
      var answer: ProjectNameEntityBase? = nil

      private let lock = NSLock()
      private var held: (offset: Int64?, sha256: String?, parts: [Value]?) = (nil, nil, nil)

      // An offset, the digest of the bytes before it, and what the completion lists
      // of each part there, which belong together.
      var told: (offset: Int64?, sha256: String?, parts: [Value]?) {
        get {
          lock.lock()
          defer { lock.unlock() }
          return held
        }
        set {
          lock.lock()
          defer { lock.unlock() }
          held = newValue
        }
      }
    }

    // Where a session says it is. An offset is `own` where the SDK counted it,
    // which says nothing of a lost answer.
    struct Read {
      let offset: Int64
      var size: Int64? = nil
      var limit: Int64? = nil
      var complete: Bool? = nil
      var own = false
    }

    // What an append's answer says of the session: its offset, as a dialect reads
    // it; its refusal as `err`, and as `after` the time that the refusal asks to wait.
    struct Said {
      let offset: HeaderInteger
      var complete: Bool? = nil
      var err: Error? = nil
      var after: String? = nil
    }

    private let feature: BinaryFeature
    private let entity: ProjectNameEntityBase
    private let ctx: Context
    private let def: VMap

    init(_ feature: BinaryFeature, _ entity: ProjectNameEntityBase) {
      self.feature = feature
      self.entity = entity
      ctx = entity.entctx
      def = entity.binarySession ?? VMap()
    }

    private var dialect: String { gp(def, "dialect").asString ?? "" }

    // The plugin that speaks a dialect, nil for one that this SDK does not know.
    static func plugin(_ dialect: Value) -> String? {
      return dialect.asString.flatMap { plugins[$0] }
    }

    static func state(_ entity: ProjectNameEntityBase) -> State {
      if let held = entity.binaryHeld.session as? State {
        return held
      }
      let made = State()
      entity.binaryHeld.session = made
      return made
    }

    // An upload in parts counts for itself, and its plugin says of which record.
    private func stateOf(_ what: String) throws -> State {
      let state = SessionRun.state(entity)
      if SessionRun.partsDialect != dialect {
        return state
      }
      let counted = try parts(what).counted(entity, state)
      entity.binaryHeld.session = counted
      return counted
    }

    private func inactive(_ what: String, _ name: String?) -> ProjectNameError {
      return ctx.makeError("binary_feature_inactive", what + " needs the binary feature's " +
        (name ?? "session") + " plugin, which this SDK does not have active.")
    }

    private func parts(_ what: String) throws -> BinaryParts {
      guard let plugin = feature.partsPlugin else {
        throw inactive(what, "session-parts")
      }
      return plugin
    }

    // The value at a path of an answer: in its record, or among its headers.
    static func valueAt(_ path: Value, _ record: Value, _ headers: Value) -> Value {
      guard let text = path.asString, !text.isEmpty else {
        return .noval
      }
      if text.hasPrefix(header) {
        let value = Response.headerValue(headers, String(text.dropFirst(header.count)))
        return value.isEmpty ? .noval : .string(value)
      }
      return text.split(separator: ".", omittingEmptySubsequences: false).reduce(record) { gp($0, String($1)) }
    }

    static func keyHeader(_ ctx: Context) -> String {
      let named = featureOption(ctx, "idempotency", "header").asString ?? ""
      return named.isEmpty ? "Idempotency-Key" : named
    }

    // What the caller's control says to a call that the SDK makes for another one:
    // all but what is that one's own, such as its idempotency key.
    static func innerCtrl(_ ctx: Context, _ ctrl: VMap?) -> VMap {
      let passed = VMap(ctrl?.entries ?? [:])
      for own in ["accept", "explain", "progress", "transfer", "heard"] {
        _ = passed.entries.removeValue(forKey: own)
      }
      if let named = passed.entries["headers"]?.asMap {
        let headers = VMap(named.entries)
        dropHeaders(headers, [keyHeader(ctx)])
        passed.entries["headers"] = .map(headers)
      }
      return passed
    }

    // An instance with an entity's record and match, which a call changes in its place.
    static func copyOf(_ entity: ProjectNameEntityBase) -> ProjectNameEntityBase {
      let copy = entity.make() as! ProjectNameEntityBase
      copy.data = clone(entity.data)
      copy.match = clone(.map(entity.match)).asMap ?? VMap()
      return copy
    }

    // Whether an error is a refusal of the SDK's own, which no second try mends.
    static func refusal(_ err: Error) -> Bool {
      let code = (err as? ProjectNameError)?.code ?? ""
      return ["binary_", "cost_", "fetch_", "hmac_", "spec_", "url_"].contains { code.hasPrefix($0) }
    }

    static func whole(_ value: Value?) -> Int64? {
      let n = numericOption(value ?? .noval, -1, 0)
      return 0 <= n ? n : nil
    }

    private static func scalar(_ value: Value) -> Bool {
      return !value.isNode
    }

    // The URL is on an origin the entity's operations go to: the client's base,
    // or a server that one of them declares.
    private static func ownOrigin(_ ctx: Context, _ entity: String, _ url: WireUrl) -> Bool {
      let ops = gpath(ctx.config.map { .map($0) } ?? .noval, "entity", entity, "op").asMap?.entries ?? [:]
      let servers = ops.values.flatMap { gp($0, "points").asList?.items ?? [] }
        .flatMap { gp($0, "servers").asList?.items ?? [] }
      let origins = servers.map { Value.string(serverUrl(ctx, $0).url) }
      return apiOrigin(ctx, url.text, .map(vm(("origins", .list(origins)))))
    }

    // The API's own origin, or a host the hosts option names.
    private static func reachable(_ ctx: Context, _ own: Bool, _ url: WireUrl) -> Bool {
      return own || hostListed(ctx, url)
    }

    private static func coded(_ ctx: Context, _ code: String, _ message: String, _ status: Int) -> ProjectNameError {
      let err = ctx.makeError(code, message)
      err.status = status
      return err
    }

    // `sent` says that the file's last bytes went to the session before.
    private static func gone(_ ctx: Context, _ status: Int, _ sent: Bool) -> ProjectNameError {
      return coded(ctx, "binary_session_expired", "The upload session is gone (HTTP \(status)): it expired " +
        "or was abandoned; open a new one." + (!sent ? "" : " The last bytes of the file had been sent " +
        "to it, so the file may have arrived."), status)
    }

    static func unfit(_ ctx: Context) -> ProjectNameError {
      return conflict(ctx, "answered no offset that can be read, or an offset or a length that does not " +
        "fit a safe integer")
    }

    static func conflict(_ ctx: Context, _ why: String) -> ProjectNameError {
      return coded(ctx, "binary_session_conflict", "The session " + why + ".", 409)
    }

    static func spent(_ ctx: Context) -> ProjectNameError {
      return ctx.makeError("binary_source_spent", "A stream source is read once: an append that " +
        "failed after its bytes left cannot be sent again. Send a source that can be read again " +
        "(bytes or a file) to resume.")
    }

    static func capability(_ ctx: Context, _ token: VMap) {
      guard let add = ctx.utility?.cleanAdd else {
        return
      }
      if let url = token.entries["url"]?.asString {
        capabilityForms(ctx, url).forEach { add(ctx, .string($0)) }
      }
      for value in token.entries["match"]?.asMap?.entries.values.map({ $0 }) ?? [] where nil != value.asString {
        add(ctx, value)
      }
    }

    private static func registerKey(_ ctx: Context, _ key: Value) {
      capability(ctx, vm(("match", .map(vm(("key", key))))))
    }

    func token() throws -> VMap {
      let state = try stateOf("token()")
      let token = vm(
        ("binary$", .string(SessionRun.tokenKind)), ("entity", .string(entity.getName())),
        ("dialect", .string(dialect)))
      if SessionRun.partsDialect == dialect {
        let (kept, key) = try parts("token()").token(entity, state)
        SessionRun.registerKey(ctx, key)
        for (name, value) in kept.entries {
          token.entries[name] = value
        }
        return token
      }
      let record = entity.data(nil).asMap ?? VMap()
      let match = VMap()
      if let id = record.entries["id"], !isNil(id) {
        match.entries["id"] = id
      }
      // resume() takes no list and no map in a token's match.
      for (key, value) in entity.match.entries where SessionRun.scalar(value) {
        match.entries[key] = value
      }
      let told = state.told
      token.entries["match"] = .map(match)
      token.entries["offset"] = .int(told.offset ?? 0)
      if let size = state.size ?? SessionRun.whole(record.entries["size"]) {
        token.entries["size"] = .int(size)
      }
      if let location = state.location {
        token.entries["url"] = .string(location)
      }
      if let digest = told.sha256, nil != told.offset {
        token.entries["sha256"] = .string(digest)
      }
      if let refused = state.refused {
        token.entries["refused"] = .int(Int64(refused))
      }
      SessionRun.capability(ctx, token)
      return token
    }

    // A SHA-256 value in padded base64.
    static func sha256Form(_ text: String) -> Bool {
      let bytes = Array(text.utf8)
      guard 44 == bytes.count, bytes[43] == 0x3d else {
        return false
      }
      return bytes[0..<43].allSatisfy { b in
        (0x41...0x5a).contains(b) || (0x61...0x7a).contains(b) || (0x30...0x39).contains(b) || b == 0x2b || b == 0x2f
      }
    }

    func resume(_ token: VMap) throws -> ProjectNameEntityBase {
      let invalid = { (why: String) in
        self.ctx.makeError("binary_resume_invalid", "The resume token " + why + ".")
      }
      if token.entries["binary$"]?.asString != SessionRun.tokenKind {
        throw invalid("is not an upload session's")
      }
      if token.entries["slot"] != nil {
        throw invalid("is a binary slot's: give it to the slot's put() as its resume option")
      }
      if token.entries["entity"]?.asString != entity.getName() || token.entries["dialect"]?.asString != dialect {
        throw invalid("is for another entity or dialect")
      }
      guard let match = token.entries["match"]?.asMap, match.entries.values.allSatisfy(SessionRun.scalar) else {
        throw invalid("names no record")
      }
      let sizeGiven = !isNil(token.entries["size"] ?? .noval)
      guard let offset = SessionRun.whole(token.entries["offset"]),
        !sizeGiven || SessionRun.whole(token.entries["size"]) != nil
      else {
        throw invalid("holds no whole offset and size")
      }
      let size = sizeGiven ? SessionRun.whole(token.entries["size"]) : nil
      if let size = size, size < offset {
        throw invalid("holds an offset past its size")
      }
      var digest: String? = nil
      if let given = token.entries["sha256"], !isNil(given) {
        guard let text = given.asString, SessionRun.sha256Form(text) else {
          throw invalid("holds a digest that is not a SHA-256 value")
        }
        digest = text
      }
      if let refused = token.entries["refused"], !isNil(refused) {
        throw invalid("is of an upload that was refused: open a new one")
      }
      if SessionRun.partsDialect == dialect {
        let found = try parts("resume()").resume(entity, token, invalid)
        SessionRun.registerKey(ctx, found.key)
        found.next.binaryHeld.session = found.state
        return found.next
      }
      var url: WireUrl? = nil
      if let given = token.entries["url"], !isNil(given) {
        guard let read = readUrl(nil, given.asString), !read.origin.isEmpty else {
          throw invalid("holds a session URL that is not http or https")
        }
        if !read.user.isEmpty {
          throw invalid("holds a session URL with credentials in it")
        }
        if !SessionRun.reachable(ctx, SessionRun.ownOrigin(ctx, entity.getName(), read), read) {
          throw invalid("holds a session URL on an origin this client does not reach")
        }
        url = read
      }
      SessionRun.capability(ctx, token)

      let next = entity.make() as! ProjectNameEntityBase
      _ = next.matchv(clone(.map(match)))
      _ = next.data(clone(.map(match)))
      let state = SessionRun.state(next)
      state.told = (offset, digest, nil)
      state.size = size
      state.location = url?.text
      state.origin = url?.origin
      state.resumed = true
      return next
    }

    func send(_ source: Any, _ opts: VMap?, _ ctrl: VMap?) throws -> ProjectNameEntityBase {
      let parts = SessionRun.partsDialect == dialect ? try self.parts("send()") : nil
      let name = SessionRun.plugin(.string(dialect))
      let spoken = name.flatMap { feature.dialectPlugin($0) }
      if nil == parts && nil == spoken {
        throw inactive("send()", name)
      }
      if let refused = feature.refusesWrite(ctx) {
        throw refused
      }

      let state = try stateOf("send()")
      try SessionRun.origins(ctx, state)

      guard let src = asSource(source) else {
        throw ctx.makeError("binary_source_refused", "send() takes Data, [UInt8], a String or a " +
          "source built by BinarySource.")
      }
      if state.complete {
        src.release()
        return state.answer ?? entity
      }
      let transfer = feature.newTransfer("", "write", nil, ctrl)
      let way: BinarySessionWay
      if let parts = parts {
        way = try parts.way(BinarySending(feature: feature, entity: entity, state: state, source: src,
          transfer: transfer, ctrl: ctrl))
      } else {
        way = EntityWay(feature: feature, entity: entity, def: def, dialect: spoken!, ctrl: ctrl)
      }
      try feature.drive(way, state, src, transfer, opts, ctrl)
      (transfer.entries["tick"]?.asNative as? (Bool) -> Void)?(true)
      return state.answer ?? entity
    }

    // A session URL is a capability and no request follows it. One on another
    // origin refuses the session unless the hosts option names its host.
    private static func origins(_ ctx: Context, _ state: State) throws {
      guard let url = readUrl(nil, state.location) else {
        return
      }
      if !reachable(ctx, url.origin == state.origin, url) {
        throw ctx.makeError("binary_redirect_refused", "The upload session is on another origin, " +
          "which no append reaches unless the binary feature's hosts option names it.")
      }
    }

    @discardableResult
    static func operate(_ entity: ProjectNameEntityBase, _ op: String, _ args: VMap, _ ctrl: VMap) throws -> Value {
      switch op {
      case "load": return try entity.load(args, ctrl)
      case "list": return try entity.list(args, ctrl)
      case "create": return try entity.create(args, ctrl)
      case "update": return try entity.update(args, ctrl)
      case "patch": return try entity.patch(args, ctrl)
      case "remove": return try entity.remove(args, ctrl)
      default: throw unsupportedOp(op, entity.getName())
      }
    }

    // The offset it holds, the furthest it sent, the furthest the server
    // acknowledged, and the failures and rewinds counted. The transfer is the whole
    // upload's: what it has moved is what was acknowledged.
    static func loop(_ feature: BinaryFeature, _ way: BinarySessionWay, _ state: State, _ cursor: Cursor,
      _ transfer: VMap, _ opts: VMap?, _ ctrl: VMap?) throws
    {
      let ctx = way.ctx
      if let refused = state.refused {
        throw conflict(ctx, "ended with HTTP \(refused) and takes no more bytes: open a new one")
      }
      let options = feature.option("session")
      let attempts = numericOption(gp(options, "attempts"), attemptsDefault, 1)
      var chunk = numericOption(gp(opts, "chunk"), numericOption(gp(options, "chunk"), chunkDefault, 1), 1)
      let signals = way.signals
      let signal = ctrl?.entries["signal"]?.asNative as? () -> Bool
      // Whether the session may hold the file's last bytes: they were sent to it.
      var tail = 1 <= (state.size ?? 0) && state.size == state.told.offset

      func offsetRead() throws -> Read {
        do {
          return try way.offset()
        } catch let err as ProjectNameError where 404 == err.status || 410 == err.status {
          throw gone(ctx, err.status, tail)
        }
      }

      let first = try offsetRead()
      let known = [whole(gp(opts, "size")), cursor.source.size, state.size, first.size].compactMap { $0 }
      guard let size = known.first else {
        throw ctx.makeError("binary_source_refused", way.call + " needs the size of what it sends: give " +
          "a source that knows it, or the size option.")
      }
      if known.contains(where: { $0 != size }) {
        throw state.resumed ?
          ctx.makeError("binary_resume_invalid", "The source is not the file the session holds: " +
            "their sizes differ.") :
          ctx.makeError("binary_source_refused", "The source's size, the size option and the " +
            "session's size do not agree.")
      }
      if size < first.offset {
        throw conflict(ctx, "answered an offset past the size of the upload")
      }
      if let limit = first.limit {
        if limit < appendFloor && limit < size - first.offset {
          throw conflict(ctx, "limits an append to \(limit) bytes, below the least this SDK sends " +
            "(\(appendFloor))")
        }
        chunk = Swift.min(chunk, limit)
      }
      chunk = Swift.min(chunk, way.most)
      chunk = try way.cut(size, chunk) ?? Swift.max(way.grain, chunk - chunk % way.grain)
      state.size = size

      try verify(ctx, state, cursor, first.offset)
      try cursor.checkEmpty(ctx, signal)
      way.keep(state)

      var offset = first.offset
      var acked = offset
      var sent = offset
      var attempt: Int64 = 1
      var failures: Int64 = 0
      var rewinds: Int64 = 0
      var complete = false

      // An offset the server states: within what was sent and the size; one
      // behind what it acknowledged is a rewind, which no later success forgives.
      func stated(_ told: Int64) throws -> Int64 {
        if size < told || Swift.max(sent, acked) < told {
          throw conflict(ctx, "answered an offset past the bytes sent or the size of the upload")
        }
        if told < acked {
          rewinds += 1
          if attempts <= rewinds {
            throw conflict(ctx, "moved its offset back behind bytes it had acknowledged, more often " +
              "than the attempts option allows")
          }
        }
        acked = Swift.max(acked, told)
        return told
      }
      // The server's word completes an upload at its last byte, and refuses one before it.
      func judge(_ said: Bool?) throws {
        if said == true && offset < size {
          throw conflict(ctx, "marked the upload complete before its last byte")
        }
        complete = offset == size && (!signals || said == true)
      }
      func settle(_ at: Int64) throws {
        let digest = try cursor.settled(ctx, at)
        offset = at
        state.told = (at, digest, state.told.parts)
        way.keep(state)
      }
      func reread() throws {
        let read = try offsetRead()
        try settle(stated(read.offset))
        try judge(read.complete)
        tail = offset == size || (read.own && tail)
      }
      func confirmed() throws {
        try reread()
        if !complete {
          throw conflict(ctx, "did not confirm the upload complete")
        }
      }
      // The time that a refusal names passes before the session is asked again, by
      // a request that fails at once where the call was given up on.
      func pause(_ status: Int, _ after: String?) {
        let ms = 429 == status || 503 == status
          ? retryAfterMs(after ?? "", Int64(Date().timeIntervalSince1970 * 1000)) : -1
        if 0 <= ms {
          try? feature.pause(ctx, ms, signal)
        }
      }
      // After a refused append: the error it ends with, or the offset is read
      // again and what is left goes on from there. Returns the server's refusal,
      // nil for a failure of another kind.
      func refused(_ err: Error, _ said: Said, _ before: Bool) throws -> Error? {
        let own = err as? ProjectNameError
        if own?.code == "request_aborted" || signal?() == true {
          throw err
        }
        let status = own?.status ?? -1
        // The upload is whole, and what it was for refused it: no append changes that.
        if 400 <= status && said.complete == true {
          state.refused = status
          throw err
        }
        if 404 == status || 410 == status {
          throw gone(ctx, status, before)
        }
        if !cursor.again(offset) {
          cursor.failed = true
          throw own?.code == "binary_source_spent" ? err : spent(ctx)
        }
        failures += 1
        attempt += 1
        if attempts <= failures {
          throw err
        }
        pause(status, said.after)
        try reread()
        return 400 <= status ? err : nil
      }
      func counted() {
        transfer.entries["count"] = .int(offset)
        transfer.entries["total"] = .int(size)
        transfer.entries["attempt"] = .int(attempt)
      }
      try judge(first.complete)

      var refusal: Error? = nil
      while !complete {
        let length = Swift.min(chunk, size - offset)
        if 0 == length && !way.empty {
          throw refusal ?? conflict(ctx, "holds the whole file and has not completed it")
        }
        let end = offset + length
        let final = end == size
        let before = tail
        tail = tail || final
        sent = Swift.max(sent, end)
        let said = try way.append(cursor, offset, length, final)
        if let err = said.err {
          refusal = try refused(err, said, before)
          continue
        }

        let confirms = said.complete
        let moved: Int64
        switch said.offset {
        case .unfit:
          throw unfit(ctx)
        case .value(let n):
          moved = n
        case .undeclared:
          // An answer that says only whether the upload is complete took the whole append.
          if !final && nil != confirms {
            moved = end
          } else if !(signals && final) {
            throw conflict(ctx, "answered an append without the offset it reached")
          } else {
            moved = size
            if confirms != true {
              try confirmed()
            }
          }
        }
        if complete {
          break
        }
        let was = offset
        try settle(stated(moved))
        if confirms == true {
          try judge(confirms)
        }
        if final && offset == size {
          if !signals || confirms != false {
            complete = true
          } else {
            try confirmed()
          }
        } else if offset <= was {
          failures += 1
          attempt += 1
          if attempts <= failures {
            throw conflict(ctx, "took no bytes of an append, more often than the attempts option allows")
          }
          continue
        } else {
          failures = 0
        }
        counted()
        (transfer.entries["tick"]?.asNative as? (Bool) -> Void)?(false)
      }
      counted()
    }

    // A source that can be read from its start must begin with the bytes the
    // session already holds, as far as a digest of them was kept.
    private static func verify(_ ctx: Context, _ state: State, _ cursor: Cursor, _ offset: Int64) throws {
      let prefix = Prefix()
      cursor.prefix = prefix
      let told = state.told
      if let held = told.sha256, let heldAt = told.offset, cursor.replayable {
        if try !prefix.settle(ctx, cursor, heldAt) || held != prefix.digest() {
          throw ctx.makeError("binary_resume_invalid", "The source is not the file the session " +
            "holds: its first \(heldAt) bytes differ.")
        }
      }
      state.told = (offset, try cursor.settled(ctx, offset), told.parts)
    }

    // A session reached by its entity's own operations, each request one run of
    // the pipeline; the dialect's plugin says what goes on the wire.
    private struct EntityWay: BinarySessionWay {
      let feature: BinaryFeature
      let entity: ProjectNameEntityBase
      let def: VMap
      let dialect: BinaryPlugin.Dialect
      let ctrl: VMap?

      var ctx: Context { entity.entctx }
      var call: String { "send()" }
      var signals: Bool { nil != dialect.completeOf }

      func offset() throws -> Read {
        let transfer = self.transfer("offset", dialect.offsetHeaders())
        try SessionRun.operate(entity, gp(def, "offset").asString ?? "load", VMap(), passed(transfer))
        let answer = answerOf(transfer)
        let record = entity.data(nil).asMap ?? VMap()
        let told = dialect.offsetOf(answer)
        let stated = dialect.sizeOf(answer)
        if told == .unfit || stated == .unfit {
          throw SessionRun.unfit(ctx)
        }
        return Read(
          offset: told.value ?? SessionRun.whole(record.entries["offset"]) ?? 0,
          size: stated.value ?? SessionRun.whole(record.entries["size"]),
          limit: dialect.limitOf?(answer),
          complete: dialect.completeOf?(answer))
      }

      func append(_ cursor: Cursor, _ offset: Int64, _ length: Int64, _ last: Bool) throws -> Said {
        let transfer = self.transfer("append", dialect.appendHeaders(offset, length, last))
        transfer.entries["total"] = .int(length)
        var failed: Error? = nil
        do {
          try SessionRun.operate(entity, gp(def, "append").asString ?? "update",
            vm((rawBodyKey, .nat(SliceSource(cursor, offset, length)))), passed(transfer))
        } catch {
          failed = error
        }
        let answer = answerOf(transfer)
        return Said(offset: dialect.offsetOf(answer), complete: dialect.completeOf?(answer), err: failed,
          after: answer.entries["retry-after"]?.asString)
      }

      // The caller's control for one run of an operation, less its progress,
      // which only send() reports to.
      private func passed(_ transfer: VMap) -> VMap {
        let out = VMap(ctrl?.entries ?? [:])
        _ = out.entries.removeValue(forKey: "progress")
        out.entries["transfer"] = .map(transfer)
        return out
      }

      private func transfer(_ phase: String, _ headers: [String: String]) -> VMap {
        let transfer = feature.newTransfer("", "write", nil, nil)
        let sent = VMap()
        for (name, value) in headers {
          sent.entries[name] = .string(value)
        }
        transfer.entries["session"] = .map(vm(("dialect", .string(dialect.dialect)), ("phase", .string(phase)),
          ("headers", .map(sent))))
        return transfer
      }

      private func answerOf(_ transfer: VMap) -> VMap {
        return gpath(transfer, "session", "answer").asMap ?? VMap()
      }
    }

    // A running SHA-256 of a source's bytes from its start: `base` holds the
    // bytes the server has acknowledged, `run` those read in order beyond them.
    final class Prefix {
      private let lock = NSLock()
      private var base = BinarySource.Sha256()
      private var run = BinarySource.Sha256()
      private var at: Int64 = 0
      private var runAt: Int64 = 0

      func feed(_ from: Int64, _ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        let end = from + Int64(chunk.count)
        if from <= runAt && runAt < end {
          run.update(Data(chunk.dropFirst(Int(runAt - from))))
          runAt = end
        }
      }

      // The digest moves to a stated offset; false when the bytes up to it
      // cannot be read again.
      func settle(_ ctx: Context, _ cursor: Cursor, _ offset: Int64) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if offset != runAt {
          if !cursor.replayable {
            return false
          }
          let from = offset < at ? 0 : at
          run = 0 == from ? BinarySource.Sha256() : base.copy()
          runAt = from
          let next = try cursor.source.openAt(ctx, from)
          while runAt < offset, let chunk = try next() {
            let part = Data(chunk.prefix(Int(offset - runAt)))
            run.update(part)
            runAt += Int64(part.count)
          }
          if offset != runAt {
            return false
          }
        }
        base = run.copy()
        at = offset
        return true
      }

      func digest() -> String {
        lock.lock()
        defer { lock.unlock() }
        return base.copy().finish()
      }
    }

    // The bytes of a source from an offset, one attempt each. A source that
    // can be read again opens there afresh; a stream is read once, by every
    // slice in turn, and is spent the moment a slice it fed fails. The transport
    // reads a body on a thread of its own, so the place is held under a lock, and
    // never while the caller's source is read: that can stall, and the call end.
    final class Cursor {
      let source: BinarySourceBase

      // Each takes every byte once and in order, however often it is read.
      var taps: [(Data) -> Void] = []
      var prefix: Prefix? = nil
      private let lock = NSLock()
      private var over = false
      private var reader: (() throws -> Data?)? = nil
      private var pending: Data? = nil
      private var at: Int64 = 0
      private var tapped: Int64 = 0
      private var held: (at: Int64, bytes: Data)? = nil

      init(_ source: BinarySourceBase) {
        self.source = source
      }

      var replayable: Bool { source.replayable }

      var failed: Bool {
        get {
          lock.lock()
          defer { lock.unlock() }
          return over
        }
        set {
          lock.lock()
          defer { lock.unlock() }
          over = newValue
        }
      }

      // The bytes of one append, which are kept until those of another are asked for.
      func hold(_ ctx: Context, _ start: Int64, _ length: Int64) throws -> Data {
        if let kept = held, start == kept.at, length == Int64(kept.bytes.count) {
          return kept.bytes
        }
        held = nil
        var bytes = Data(capacity: Int(length))
        let next = try read(ctx, start, length, true)
        while let chunk = try next() {
          bytes.append(chunk)
        }
        held = (start, bytes)
        return bytes
      }

      // Whether an append from this offset can be made again.
      func again(_ at: Int64) -> Bool {
        return replayable || (held.map { at == $0.at || at == $0.at + Int64($0.bytes.count) } ?? false)
      }

      // The digest of the bytes before an offset, for as long as one can be kept.
      func settled(_ ctx: Context, _ at: Int64) throws -> String? {
        // Held bytes may be sent again, so they count once they are acknowledged.
        if let kept = held, kept.at <= at, at <= kept.at + Int64(kept.bytes.count) {
          prefix?.feed(kept.at, kept.bytes.prefix(Int(at - kept.at)))
        }
        if let prefix = prefix, try !prefix.settle(ctx, self, at) {
          self.prefix = nil
        }
        return prefix?.digest()
      }

      private func feed(_ from: Int64, _ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        let end = from + Int64(chunk.count)
        if from <= tapped && tapped < end {
          let fresh = Data(chunk.dropFirst(Int(tapped - from)))
          taps.forEach { $0(fresh) }
          tapped = end
        }
      }

      func read(_ ctx: Context, _ start: Int64, _ length: Int64, _ held: Bool = false) throws -> () throws -> Data? {
        var left = length
        if left <= 0 {
          return { nil }
        }
        let again = replayable
        let next = again ? try source.openAt(ctx, start) : nil
        if !again {
          try opened(ctx, start)
        }
        return { [weak self] in
          guard let self = self, 0 < left else {
            return nil
          }
          let from = start + length - left
          let got = try next == nil ? self.taken(ctx, from, left) : next!()
          guard var part = got else {
            throw ctx.makeError("binary_source_refused", "The source ended \(left) bytes before the size " +
              "the session was given.")
          }
          if left < Int64(part.count) {
            part = Data(part.prefix(Int(left)))
          }
          if !held || again {
            self.prefix?.feed(from, part)
          }
          self.feed(from, part)
          left -= Int64(part.count)
          return part
        }
      }

      private func opened(_ ctx: Context, _ start: Int64) throws {
        lock.lock()
        let first = nil == reader && !over
        lock.unlock()
        if first {
          let made = try source.openAt(ctx, start)
          lock.lock()
          reader = made
          at = start
          lock.unlock()
        }
        lock.lock()
        defer { lock.unlock() }
        if over || start != at {
          throw SessionRun.spent(ctx)
        }
      }

      // The next bytes of a stream, which go to one slice alone.
      private func taken(_ ctx: Context, _ from: Int64, _ most: Int64) throws -> Data? {
        lock.lock()
        let kept = pending
        let next = reader
        let gone = over || from != at || nil == next
        pending = nil
        lock.unlock()
        if gone {
          throw SessionRun.spent(ctx)
        }
        let chunk = try kept ?? next!()
        lock.lock()
        defer { lock.unlock() }
        if over || from != at {
          throw SessionRun.spent(ctx)
        }
        if let chunk = chunk, most < Int64(chunk.count) {
          pending = Data(chunk.dropFirst(Int(most)))
        }
        at += Swift.min(most, Int64(chunk?.count ?? 0))
        return chunk
      }

      // No append reads a source that declares no bytes: what it gives is seen here.
      func checkEmpty(_ ctx: Context, _ cancelled: (() -> Bool)?) throws {
        if source.size != 0 {
          return
        }
        let plan = BodyPlan([source], nil)
        defer { plan.release() }
        try readOut(ctx, plan.reader(ctx), cancelled, 0)
      }

      // The caller's source is let go: a stream closed, a file's descriptors.
      func release() {
        lock.lock()
        over = true
        reader = nil
        pending = nil
        lock.unlock()
        source.release()
      }
    }

    // One append's share of a source. It releases nothing of its own, so a
    // request that ends never lets the caller's stream go between appends.
    final class SliceSource: BinarySourceBase {
      private let cursor: Cursor
      private let start: Int64
      private let length: Int64

      init(_ cursor: Cursor, _ start: Int64, _ length: Int64) {
        self.cursor = cursor
        self.start = start
        self.length = length
        super.init(kind: "bytes", name: cursor.source.name, type: cursor.source.type)
      }

      override var size: Int64? { length }

      override var replayable: Bool { cursor.replayable }

      override var spent: Bool { !cursor.replayable && cursor.failed }

      override func chunks(_ ctx: Context) throws -> () throws -> Data? {
        return try cursor.read(ctx, start, length)
      }
    }
  }

  // Sends a source to a session, however it is reached, and lets the source go.
  func drive(_ way: BinarySessionWay, _ state: SessionRun.State, _ source: BinarySourceBase, _ transfer: VMap,
    _ opts: VMap?, _ ctrl: VMap?) throws
  {
    let cursor = SessionRun.Cursor(source)
    defer { cursor.release() }
    try SessionRun.loop(self, way, state, cursor, transfer, opts, ctrl)
  }

  // A call that is one of a loop's says what it was answered, and a create of a
  // session entity where the session is.
  func sessionDone(_ ctx: Context) {
    if let heard = ctx.ctrl.heard {
      heard.sent = nil != ctx.out["fetchdef"]
      heard.status = ctx.result?.status ?? -1
      heard.record = ctx.result?.resdata ?? .noval
      heard.headers = ctx.response?.headers ?? .noval
    }
    guard let entity = ctx.entity as? ProjectNameEntityBase, let def = entity.binarySession,
      let result = ctx.result, result.ok
    else {
      return
    }
    if SessionRun.partsDialect == gp(def, "dialect").asString {
      if let parts = partsPlugin {
        entity.binaryHeld.session = parts.found(ctx, SessionRun.state(entity))
      }
      return
    }
    guard ctx.op?.name == "create", let from = readUrl(nil, ctx.spec?.url) else {
      return
    }
    let state = SessionRun.state(entity)
    state.origin = from.origin
    let location = Response.headerValue(.map(result.headers), "location")
    if !location.isEmpty, let to = readUrl(from, location) {
      state.location = to.text
      // The session keeps this URL, so its mask outlives the call that met it.
      if to.origin != from.origin {
        SessionRun.capability(ctx, vm(("url", .string(to.text))))
      }
    }
  }
}
