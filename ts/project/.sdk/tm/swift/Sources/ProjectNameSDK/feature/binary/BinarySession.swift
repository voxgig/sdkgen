// ProjectName SDK binary feature: upload sessions - send() is a loop over the
// entity's own operations, reading the offset and appending from it in
// chunks, each one run of the pipeline; the dialect's plugin says what goes
// on the wire. The driver is built per call and kept nowhere: what a session
// knows lives on its entity.

import Foundation

extension BinaryFeature {
  final class SessionRun {
    private static let plugin: [String: String] = ["tus": "session-tus", "ietf": "session-rufh"]
    private static let chunkDefault: Int64 = 8388608
    private static let attemptsDefault: Int64 = 5
    private static let progressInterval = 0.1
    private static let tokenKind = "session"
    // The least a server may hold an append to while more than that is left.
    private static let appendFloor: Int64 = 1024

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

    private var dialectName: String { gp(def, "dialect").asString ?? "" }
    private var appendOp: String { gp(def, "append").asString ?? "update" }
    private var offsetOp: String { gp(def, "offset").asString ?? "load" }

    // What the server stated on an offset read.
    private struct Read {
      let offset: Int64
      let size: Int64?
      let limit: Int64?
      let complete: Bool?
    }

    static func whole(_ value: Value?) -> Int64? {
      let n = numericOption(value ?? .noval, -1, 0)
      return 0 <= n ? n : nil
    }

    // scheme://host:port, the port spelled out.
    static func origin(_ url: String) -> String? {
      guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(),
        let host = parts.host, !host.isEmpty
      else {
        return nil
      }
      return "\(scheme)://\(host.lowercased()):\(parts.port ?? (scheme == "https" ? 443 : 80))"
    }

    // The URL is on an origin the entity's operations go to: the client's base,
    // or a server that one of them declares.
    static func ownOrigin(_ ctx: Context, _ entity: String, _ url: String) -> Bool {
      let ops = gpath(ctx.config.map { .map($0) } ?? .noval, "entity", entity, "op").asMap?.entries ?? [:]
      let servers = ops.values.flatMap { gp($0, "points").asList?.items ?? [] }
        .flatMap { gp($0, "servers").asList?.items ?? [] }
      let origins = VList(servers.map { .string(serverUrl(ctx, $0).url) })
      return apiOrigin(ctx, url, .map(vm(("origins", .list(origins)))))
    }

    // The API's own origin, or a host the hosts option names.
    static func reachable(_ ctx: Context, _ own: Bool, _ url: String) -> Bool {
      if own {
        return true
      }
      guard let parts = URLComponents(string: url), let host = parts.host?.lowercased() else {
        return false
      }
      let hosts = transferHosts(ctx)
      return hosts.contains(host) || (parts.port.map { hosts.contains(host + ":" + String($0)) } ?? false)
    }

    // A create's answer: the session's origin, and its Location resolved.
    static func located(
      _ ctx: Context, _ entity: ProjectNameEntityBase, _ url: String, _ location: String
    ) {
      let state = entity.binarySessionState
      if let at = origin(url) {
        state.entries["origin"] = .string(at)
      }
      if !location.isEmpty, let resolved = resolveLocation(url, location) {
        state.entries["location"] = .string(resolved)
        // The session keeps this URL, so its mask outlives the call that met it.
        if origin(resolved) != origin(url) {
          capability(ctx, vm(("url", .string(resolved))))
        }
      }
    }

    private func conflict(_ why: String) -> ProjectNameError {
      let err = ctx.makeError("binary_session_conflict", "The session " + why + ".")
      err.status = 409
      return err
    }

    private func unfit() -> ProjectNameError {
      return conflict("answered an offset or a length that does not fit a safe integer")
    }

    private func gone(_ status: Int) -> ProjectNameError {
      let err = ctx.makeError("binary_session_expired", "The upload session is gone (HTTP \(status)): " +
        "it expired or was abandoned; open a new one.")
      err.status = status
      return err
    }

    static func spent(_ ctx: Context) -> ProjectNameError {
      return ctx.makeError("binary_source_spent", "A stream source is read once: an append that " +
        "failed after its bytes left cannot be sent again. Send a source that can be read again " +
        "(bytes or a file) to resume.")
    }

    // IETF: a last append whose answer states the whole size and says nothing
    // of completion completes the upload, as one stating Upload-Complete: ?1 does.
    private static func completes(_ signals: Bool, _ confirms: Bool?) -> Bool {
      return !signals || confirms != false
    }

    private func asSource(_ source: Any) -> BinarySourceBase? {
      if let given = source as? BinarySourceBase {
        return given
      }
      if let data = source as? Data {
        return BinarySource.bytes(data)
      }
      if let bytes = source as? [UInt8] {
        return BinarySource.bytes(bytes)
      }
      if let text = source as? String {
        return BinarySource.bytes(text)
      }
      return nil
    }

    func token() -> VMap {
      let state = entity.binarySessionState
      let record = entity.data(nil).asMap ?? VMap()
      let match = VMap()
      if let id = record.entries["id"], !isNil(id) {
        match.entries["id"] = id
      }
      // resume() takes no list and no map in a token's match.
      for (key, value) in entity.match.entries where value.asMap == nil && value.asList == nil {
        match.entries[key] = value
      }
      let token = vm(
        ("binary$", .string(SessionRun.tokenKind)), ("entity", .string(entity.getName())),
        ("dialect", .string(dialectName)), ("match", .map(match)),
        ("offset", .int(SessionRun.whole(state.entries["offset"]) ?? 0)))
      if let size = SessionRun.whole(state.entries["size"]) ?? SessionRun.whole(record.entries["size"]) {
        token.entries["size"] = .int(size)
      }
      if let location = state.entries["location"]?.asString {
        token.entries["url"] = .string(location)
      }
      if let digest = state.entries["sha256"]?.asString, SessionRun.whole(state.entries["offset"]) != nil {
        token.entries["sha256"] = .string(digest)
      }
      if let refused = state.entries["refused"] {
        token.entries["refused"] = refused
      }
      SessionRun.capability(ctx, token)
      return token
    }

    // A SHA-256 value in padded base64.
    private static func sha256Form(_ text: String) -> Bool {
      let bytes = Array(text.utf8)
      guard 44 == bytes.count, bytes[43] == 0x3d else {
        return false
      }
      return bytes[0..<43].allSatisfy { b in
        (0x41...0x5a).contains(b) || (0x61...0x7a).contains(b) || (0x30...0x39).contains(b) || b == 0x2b || b == 0x2f
      }
    }

    func resume(_ token: VMap) throws -> ProjectNameEntityBase {
      func invalid(_ why: String) -> ProjectNameError {
        return ctx.makeError("binary_resume_invalid", "The resume token " + why + ".")
      }
      if token.entries["binary$"]?.asString != SessionRun.tokenKind {
        throw invalid("is not an upload session's")
      }
      if token.entries["entity"]?.asString != entity.getName() || token.entries["dialect"]?.asString != dialectName {
        throw invalid("is for another entity or dialect")
      }
      guard let match = token.entries["match"]?.asMap,
        !match.entries.values.contains(where: { $0.asMap != nil || $0.asList != nil })
      else {
        throw invalid("names no record")
      }
      let sizeGiven = token.entries["size"].map { !isNil($0) } ?? false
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
      var url: String? = nil
      if let given = token.entries["url"], !isNil(given) {
        guard let text = given.asString, let parts = URLComponents(string: text),
          let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
          let host = parts.host, !host.isEmpty
        else {
          throw invalid("holds a session URL that is not http or https")
        }
        if parts.user != nil || parts.password != nil {
          throw invalid("holds a session URL with credentials in it")
        }
        if !SessionRun.reachable(ctx, SessionRun.ownOrigin(ctx, entity.getName(), text), text) {
          throw invalid("holds a session URL on an origin this client does not reach")
        }
        url = text
      }
      SessionRun.capability(ctx, token)

      guard let next = entity.make() as? ProjectNameEntityBase else {
        throw invalid("names an entity this SDK cannot make")
      }
      _ = next.matchv(clone(.map(match)))
      _ = next.data(clone(.map(match)))
      let state = next.binarySessionState
      state.entries["offset"] = .int(offset)
      if let size = size {
        state.entries["size"] = .int(size)
      }
      if let digest = digest {
        state.entries["sha256"] = .string(digest)
      }
      if let url = url {
        state.entries["location"] = .string(url)
        state.entries["origin"] = SessionRun.origin(url).map { .string($0) }
      }
      state.entries["resumed"] = .bool(true)
      return next
    }

    func send(_ source: Any, _ opts: VMap?, _ ctrl: VMap?) throws {
      let name = SessionRun.plugin[dialectName]
      guard let dialect = name.flatMap({ feature.dialectPlugin($0) }) else {
        throw ctx.makeError("binary_feature_inactive", "send() needs the binary feature's " +
          (name ?? "session") + " plugin, which this SDK does not have active.")
      }
      if let refused = feature.refusesWrite(ctx) {
        throw refused
      }

      let state = entity.binarySessionState
      try origins(state)

      guard let src = asSource(source) else {
        throw ctx.makeError("binary_source_refused", "send() takes Data, [UInt8], a String or a " +
          "source built by BinarySource.")
      }
      let cursor = Cursor(src)
      defer { cursor.release() }
      try run(dialect, state, cursor, opts, ctrl)
    }

    // A session URL is a capability and no request follows it. One on another
    // origin refuses the session unless the hosts option names its host.
    private func origins(_ state: VMap) throws {
      guard let location = state.entries["location"]?.asString else {
        return
      }
      let at = SessionRun.origin(location)
      let own = nil != at && at == state.entries["origin"]?.asString
      if !SessionRun.reachable(ctx, own, location) {
        throw ctx.makeError("binary_redirect_refused", "The upload session is on another origin, " +
          "which no append reaches unless the binary feature's hosts option names it.")
      }
    }

    private static func capability(_ ctx: Context, _ token: VMap) {
      guard let add = ctx.utility?.cleanAdd else {
        return
      }
      if let url = token.entries["url"]?.asString {
        capabilityForms(ctx, url).forEach { add(ctx, .string($0)) }
      }
      for value in token.entries["match"]?.asMap?.entries.values.map({ $0 }) ?? [] {
        if let text = value.asString {
          add(ctx, .string(text))
        }
      }
    }

    private func run(_ dialect: BinaryPlugin.Dialect, _ state: VMap, _ cursor: Cursor, _ opts: VMap?,
      _ ctrl: VMap?) throws
    {
      if let refused = SessionRun.whole(state.entries["refused"]) {
        throw conflict("ended with HTTP \(refused) and takes no more bytes: open a new one")
      }
      let options = feature.option("session")
      let attempts = numericOption(gp(options, "attempts"), SessionRun.attemptsDefault, 1)
      var chunk = numericOption(gp(opts, "chunk"),
        numericOption(gp(options, "chunk"), SessionRun.chunkDefault, 1), 1)
      let signals = dialect.completeOf != nil

      let progress = ctrl?.entries["progress"]?.asNative as? ((VMap) -> Void)
      var last = 0.0
      var attempt: Int64 = 1
      func report(_ offset: Int64, _ size: Int64, _ final: Bool = false) {
        guard let progress = progress else {
          return
        }
        let now = Date().timeIntervalSince1970
        if final || SessionRun.progressInterval <= now - last {
          last = now
          progress(vm(
            ("slot", .string("")), ("direction", .string("write")), ("count", .int(offset)),
            ("total", .int(size)), ("attempt", .int(attempt)), ("restarted", .bool(1 < attempt))))
        }
      }

      let first = try offsetRead(dialect, ctrl)
      let known = [SessionRun.whole(gp(opts, "size")), cursor.source.size,
        SessionRun.whole(state.entries["size"]), first.size].compactMap { $0 }
      guard let size = known.first else {
        throw ctx.makeError("binary_source_refused", "send() needs the size of what it sends: give " +
          "a source that knows it, or the size option.")
      }
      if known.contains(where: { $0 != size }) {
        throw state.entries["resumed"] == .bool(true) ?
          ctx.makeError("binary_resume_invalid", "The source is not the file the session holds: " +
            "their sizes differ.") :
          ctx.makeError("binary_source_refused", "The source's size, the size option and the " +
            "session's size do not agree.")
      }
      if size < first.offset {
        throw conflict("answered an offset past the size of the upload")
      }
      if let limit = first.limit {
        if limit < SessionRun.appendFloor && limit < size - first.offset {
          throw conflict("limits an append to \(limit) bytes, below the least this SDK sends " +
            "(\(SessionRun.appendFloor))")
        }
        chunk = Swift.min(chunk, limit)
      }
      state.entries["size"] = .int(size)

      try verify(state, cursor, first.offset)
      try cursor.checkEmpty(ctx, ctrl?.entries["signal"]?.asNative as? () -> Bool)

      var offset = first.offset
      var acked = offset
      var sent = offset
      var failures: Int64 = 0
      var rewinds: Int64 = 0
      var complete = false

      // An offset the server states: within what was sent and the size; one
      // behind what it acknowledged is a rewind, which no later success forgives.
      func stated(_ told: Int64) throws -> Int64 {
        if told < 0 || size < told || Swift.max(sent, acked) < told {
          throw conflict("answered an offset past the bytes sent or the size of the upload")
        }
        if told < acked {
          rewinds += 1
          if attempts <= rewinds {
            throw conflict("moved its offset back behind bytes it had acknowledged, more often " +
              "than the attempts option allows")
          }
        }
        acked = Swift.max(acked, told)
        return told
      }
      // The server's word completes an upload at its last byte, and refuses one before it.
      func judge(_ said: Bool?) throws {
        if said == true && offset < size {
          throw conflict("marked the upload complete before its last byte")
        }
        complete = offset == size && (!signals || said == true)
      }
      func settle(_ at: Int64) throws {
        offset = at
        state.entries["offset"] = .int(at)
        if let prefix = cursor.prefix, try prefix.settle(ctx, cursor, at) {
          state.entries["sha256"] = .string(prefix.digest())
        } else {
          _ = state.entries.removeValue(forKey: "sha256")
          cursor.prefix = nil
        }
      }
      func reread() throws {
        let read = try offsetRead(dialect, ctrl)
        try settle(try stated(read.offset))
        try judge(read.complete)
      }
      try judge(first.complete)

      sending: while !complete {
        let length = Swift.min(chunk, size - offset)
        let end = offset + length
        let final = end == size
        sent = Swift.max(sent, end)
        let transfer = feature.sessionTransfer(dialect.dialect, "append",
          dialect.appendHeaders(offset, length, final))
        do {
          try append(transfer, cursor, offset, length, ctrl)
        } catch {
          let err = error as? ProjectNameError
          if err?.code == "request_aborted" || SessionRun.cancelled(ctrl) {
            throw error
          }
          let status = err?.status ?? -1
          // The upload is whole, and what it was for refused it: no append changes that.
          if 400 <= status && dialect.completeOf?(answerOf(transfer)) == true {
            state.entries["refused"] = .int(Int64(status))
            throw error
          }
          if 404 == status || 410 == status {
            throw gone(status)
          }
          if !cursor.replayable {
            cursor.failed = true
            if err?.code == "binary_source_spent" {
              throw error
            }
            throw SessionRun.spent(ctx)
          }
          failures += 1
          attempt += 1
          if attempts <= failures {
            throw error
          }
          try reread()
          continue
        }

        let answer = answerOf(transfer)
        let confirms = dialect.completeOf?(answer)
        var moved = size
        switch dialect.offsetOf(answer) {
        case .unfit:
          throw unfit()
        case .value(let n):
          moved = n
        case .undeclared:
          // An answer that says only whether the upload is complete took the whole append.
          if !final && confirms != nil {
            moved = end
            break
          }
          if !(signals && final) {
            throw conflict("answered an append without the offset it reached")
          }
          if confirms != true {
            try reread()
            if !complete {
              throw conflict("did not confirm the upload complete")
            }
            break sending
          }
        }
        let was = offset
        try settle(try stated(moved))
        if confirms == true {
          try judge(confirms)
        }
        if final && offset == size {
          if SessionRun.completes(signals, confirms) {
            complete = true
          } else {
            try reread()
            if !complete {
              throw conflict("did not confirm the upload complete")
            }
          }
        } else if offset <= was {
          failures += 1
          attempt += 1
          if attempts <= failures {
            throw conflict("took no bytes of an append, more often than the attempts option allows")
          }
          continue
        } else {
          failures = 0
        }
        report(offset, size)
      }

      report(offset, size, true)
    }

    static func cancelled(_ ctrl: VMap?) -> Bool {
      return (ctrl?.entries["signal"]?.asNative as? () -> Bool)?() == true
    }

    // A source that can be read from its start must begin with the bytes the
    // session already holds, as far as a digest of them was kept.
    private func verify(_ state: VMap, _ cursor: Cursor, _ offset: Int64) throws {
      let prefix = Prefix()
      cursor.prefix = prefix
      if let held = state.entries["sha256"]?.asString, let heldAt = SessionRun.whole(state.entries["offset"]),
        cursor.replayable
      {
        if try !prefix.settle(ctx, cursor, heldAt) || held != prefix.digest() {
          throw ctx.makeError("binary_resume_invalid", "The source is not the file the session " +
            "holds: its first \(heldAt) bytes differ.")
        }
      }
      state.entries["offset"] = .int(offset)
      if try prefix.settle(ctx, cursor, offset) {
        state.entries["sha256"] = .string(prefix.digest())
      } else {
        _ = state.entries.removeValue(forKey: "sha256")
        cursor.prefix = nil
      }
    }

    // The caller's control, with this run's transfer and no progress of its own.
    private func control(_ ctrl: VMap?, _ transfer: VMap) -> VMap {
      let out = VMap(ctrl?.entries ?? [:])
      _ = out.entries.removeValue(forKey: "progress")
      out.entries["transfer"] = .map(transfer)
      return out
    }

    private func operate(_ op: String, _ data: VMap, _ ctrl: VMap) throws {
      switch op {
      case "load":
        _ = try entity.load(data, ctrl)
      case "list":
        _ = try entity.list(data, ctrl)
      case "create":
        _ = try entity.create(data, ctrl)
      case "update":
        _ = try entity.update(data, ctrl)
      case "patch":
        _ = try entity.patch(data, ctrl)
      case "remove":
        _ = try entity.remove(data, ctrl)
      default:
        throw unsupportedOp(op, entity.getName())
      }
    }

    private func answerOf(_ transfer: VMap) -> VMap {
      return gpath(transfer, "session", "answer").asMap ?? VMap()
    }

    private func offsetRead(_ dialect: BinaryPlugin.Dialect, _ ctrl: VMap?) throws -> Read {
      let transfer = feature.sessionTransfer(dialect.dialect, "offset", dialect.offsetHeaders())
      do {
        try operate(offsetOp, VMap(), control(ctrl, transfer))
      } catch let err as ProjectNameError where 404 == err.status || 410 == err.status {
        throw gone(err.status)
      }
      let answer = answerOf(transfer)
      let record = entity.data(nil).asMap ?? VMap()
      var told: Int64? = nil
      var said: Int64? = nil
      switch dialect.offsetOf(answer) {
      case .unfit:
        throw unfit()
      case .value(let n):
        told = n
      case .undeclared:
        break
      }
      switch dialect.sizeOf(answer) {
      case .unfit:
        throw unfit()
      case .value(let n):
        said = n
      case .undeclared:
        break
      }
      return Read(
        offset: told ?? SessionRun.whole(record.entries["offset"]) ?? 0,
        size: said ?? SessionRun.whole(record.entries["size"]),
        limit: dialect.limitOf?(answer),
        complete: dialect.completeOf?(answer))
    }

    private func append(_ transfer: VMap, _ cursor: Cursor, _ offset: Int64, _ length: Int64,
      _ ctrl: VMap?) throws
    {
      let body = SliceSource(cursor, offset, length)
      transfer.entries["total"] = .int(length)
      try operate(appendOp, vm((rawBodyKey, .nat(body))), control(ctrl, transfer))
    }

    // A running SHA-256 of a source's bytes from its start: `base` holds the
    // bytes the server has acknowledged, `run` those read in order beyond them.
    final class Prefix {
      private var base = BinarySource.Sha256()
      private var run = BinarySource.Sha256()
      private(set) var at: Int64 = 0
      private var runAt: Int64 = 0

      func feed(_ from: Int64, _ chunk: Data) {
        let end = from + Int64(chunk.count)
        if from <= runAt && runAt < end {
          run.update(Data(chunk.dropFirst(Int(runAt - from))))
          runAt = end
        }
      }

      // The digest moves to a stated offset; false when the bytes up to it
      // cannot be read again.
      func settle(_ ctx: Context, _ cursor: Cursor, _ offset: Int64) throws -> Bool {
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
        return base.copy().finish()
      }
    }

    // The bytes of a source from an offset, one attempt each. A source that
    // can be read again opens there afresh; a stream is read once, by every
    // slice in turn, and is spent the moment a slice it fed fails.
    final class Cursor {
      let source: BinarySourceBase
      var prefix: Prefix? = nil
      var failed = false
      private var reader: (() throws -> Data?)? = nil
      private var pending: Data? = nil
      private var at: Int64 = 0

      init(_ source: BinarySourceBase) {
        self.source = source
      }

      var replayable: Bool { source.replayable }

      func read(_ ctx: Context, _ start: Int64, _ length: Int64) throws -> () throws -> Data? {
        var left = length
        let short = {
          ctx.makeError("binary_source_refused", "The source ended \(left) bytes before the size " +
            "the session was given.")
        }
        if left <= 0 {
          return { nil }
        }
        if replayable {
          let next = try source.openAt(ctx, start)
          return { [weak self] in
            if left <= 0 {
              return nil
            }
            guard let chunk = try next() else {
              throw short()
            }
            let part = Int64(chunk.count) > left ? Data(chunk.prefix(Int(left))) : chunk
            self?.prefix?.feed(start + length - left, part)
            left -= Int64(part.count)
            return part
          }
        }
        if reader == nil {
          reader = try source.openAt(ctx, start)
          at = start
        }
        if failed || start != at {
          throw SessionRun.spent(ctx)
        }
        return { [weak self] in
          guard let self = self, 0 < left else {
            return nil
          }
          var chunk = self.pending
          self.pending = nil
          if chunk == nil {
            guard let next = self.reader else {
              throw SessionRun.spent(ctx)
            }
            chunk = try next()
          }
          guard var part = chunk else {
            throw short()
          }
          if Int64(part.count) > left {
            self.pending = Data(part.dropFirst(Int(left)))
            part = Data(part.prefix(Int(left)))
          }
          left -= Int64(part.count)
          self.prefix?.feed(self.at, part)
          self.at += Int64(part.count)
          return part
        }
      }

      // No append reads a source that declares no bytes: what it gives is seen here.
      func checkEmpty(_ ctx: Context, _ cancelled: (() -> Bool)?) throws {
        if source.size != 0 {
          return
        }
        let plan = BodyPlan([source], nil)
        defer { plan.release() }
        try plan.checkEmpty(ctx, plan.reader(ctx), cancelled)
      }

      // The caller's source is let go: a stream closed, a file's descriptors.
      func release() {
        reader = nil
        pending = nil
        failed = true
        source.release()
      }
    }

    // One append's share of a source.
    final class SliceSource: BinarySourceBase {
      private let cursor: Cursor
      private let start: Int64
      private let length: Int64

      init(_ cursor: Cursor, _ start: Int64, _ length: Int64) {
        self.cursor = cursor
        self.start = start
        self.length = length
        super.init(kind: "bytes", name: nil, type: cursor.source.type)
      }

      override var size: Int64? { length }

      override var replayable: Bool { cursor.replayable }

      override var spent: Bool { !cursor.replayable && cursor.failed }

      override func chunks(_ ctx: Context) throws -> () throws -> Data? {
        return try cursor.read(ctx, start, length)
      }
    }
  }
}
