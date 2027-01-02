// ProjectName SDK binary feature plugin: resume - a save() that survives a
// broken body, asked again from the verified offset, and the token that lets
// another client continue a kept partial. No state file of its own: the
// partial and the caller's token are the whole state.

import Foundation

extension BinaryPlugin {
  public static let resume: BinaryPlugin = {
    var plugin = BinaryPlugin(name: "resume")
    plugin.check = { ctx, token, call in
      try ResumeRun.check(ctx, token, call)
    }
    plugin.receive = { env, ctx, response, transfer, expect, out in
      try ResumeRun(env, ctx, response, transfer, expect, out).run()
    }
    return plugin
  }()

  // The loop of one save(): appended where the answer is the same version,
  // restarted from zero where it is not, and never a file that joins one
  // version to another. It runs in the receive step, so the operation is
  // still one.
  final class ResumeRun {
    private static let attemptsDefault: Int64 = 5

    // Failures another attempt cannot mend.
    private static let finals: Set<String> = ["binary_truncated", "binary_too_large", "binary_digest_mismatch",
      "binary_type_unexpected", "binary_changed", "binary_range_ignored", "binary_resume_invalid",
      "binary_path_refused", "binary_exists", "request_aborted", "request_status", "binary_link_refused",
      "binary_link_missing", "binary_link_expired", "binary_link_failed"]

    private let env: ResumeEnv
    private let ctx: Context
    private let transfer: VMap
    private let out: PartSink
    private var expect: Expect
    // An answer the loop leaves behind is let go as it is replaced.
    private var res: Response {
      didSet {
        if oldValue !== res {
          oldValue.cancel?()
        }
        ResumeRun.once(res)
      }
    }
    private var etag: String
    private var total: Int64?
    private var digest: (algorithm: String, value: String)?
    private var offset: Int64 = 0
    // A continuation's own digest: of its part, never of the file.
    private var part: (algorithm: String, value: String, hash: BinaryPlugin.Hasher?)? = nil
    private var hash: BinaryPlugin.Hasher? = nil
    private var shorts: [ObjectIdentifier] = []

    init(_ env: ResumeEnv, _ ctx: Context, _ response: Response, _ transfer: VMap, _ expect: Expect,
      _ out: PartSink)
    {
      self.env = env
      self.ctx = ctx
      self.transfer = transfer
      self.out = out
      self.expect = expect
      res = response
      etag = ResumeRun.etagOf(response)
      total = expect.length
      digest = ResumeRun.digestOf(expect)
      ResumeRun.once(response)
    }

    // A response's release runs once, whoever asks for it first.
    private static func once(_ response: Response) {
      guard let release = response.cancel else {
        return
      }
      let lock = NSLock()
      var done = false
      response.cancel = {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first {
          release()
        }
      }
    }

    // Only a strong validator names one version of a file.
    static func strong(_ etag: String?) -> Bool {
      guard let text = etag?.trimmingCharacters(in: .whitespaces) else {
        return false
      }
      let bytes = Array(text.utf8)
      return 2 <= bytes.count && bytes[0] == 0x22 && bytes[bytes.count - 1] == 0x22 &&
        !bytes[1..<(bytes.count - 1)].contains(0x22)
    }

    static func etagOf(_ response: Response) -> String {
      return Response.headerValue(response.headers, "etag").trimmingCharacters(in: .whitespaces)
    }

    static func digestOf(_ expect: Expect) -> (algorithm: String, value: String)? {
      guard let algorithm = expect.algorithm, let value = expect.value else {
        return nil
      }
      return (algorithm: algorithm, value: value)
    }

    // A partial answer that continues a partial file: the same strong
    // validator, from the offset, to the end of the file. The file's length,
    // or nil where it does not continue; one not yet known is the answer's.
    static func continues(_ res: Response, _ offset: Int64, _ total: Int64?, _ etag: String) -> Int64? {
      guard 206 == res.status, strong(etag), etagOf(res) == etag,
        let range = contentRange(Response.headerValue(res.headers, "content-range")), range.first == offset
      else {
        return nil
      }
      let end = total ?? range.total ?? range.last + 1
      return (total == nil || range.total == total) && range.last == end - 1 ? end : nil
    }

    static func invalid(_ ctx: Context, _ why: String) -> ProjectNameError {
      return ctx.makeError("binary_resume_invalid", "The resume token does not fit this download: " + why + ".")
    }

    // A whole number within 2^53 - 1.
    private static func whole(_ value: Value?) -> Int64? {
      switch value ?? .noval {
      case .int(let n) where 0 <= n && n <= safeIntegerMax:
        return n
      case .double(let d) where d.isFinite && d == d.rounded() && 0 <= d && d <= Double(safeIntegerMax):
        return Int64(d)
      default:
        return nil
      }
    }

    // A SHA-256 value in base64: 43 characters and one `=`.
    private static func sha256Form(_ text: String?) -> Bool {
      guard let bytes = text.map({ Array($0.utf8) }), 44 == bytes.count, bytes[43] == 0x3d else {
        return false
      }
      return bytes[0..<43].allSatisfy { b in
        (0x41...0x5a).contains(b) || (0x61...0x7a).contains(b) || (0x30...0x39).contains(b) || b == 0x2b || b == 0x2f
      }
    }

    // A link signed anew names its file by another query. The token an error
    // carries holds the masked text of its URL.
    private static func sameLink(_ ctx: Context, _ held: Value, _ url: String?) -> Bool {
      guard let url = url, !isNil(held) else {
        return nil == url && isNil(held)
      }
      if held.asString == url || held == cleanUtil(ctx, .string(url)) {
        return true
      }
      guard let a = readUrl(nil, held.asString), let b = readUrl(nil, url) else {
        return false
      }
      return a.origin == b.origin && a.path == b.path
    }

    // A token the caller kept, checked against the call that would use it.
    static func check(_ ctx: Context, _ given: Value, _ call: BinaryCall) throws -> VMap {
      guard let token = given.asMap, token.entries["binary$"]?.asString == "resume" else {
        throw invalid(ctx, "it is not a resume token")
      }
      if token.entries["entity"]?.asString != call.name || token.entries["slot"]?.asString != call.slot {
        throw invalid(ctx, "it is for another entity or slot")
      }
      if !sameMatch(ctx, token.entries["match"] ?? .noval, .map(call.match)) {
        throw invalid(ctx, "it is for another record")
      }
      if !sameLink(ctx, token.entries["url"] ?? .noval, call.far?.url) {
        throw invalid(ctx, "it is for a file at another link")
      }
      let etag = token.entries["etag"]?.asString
      if !strong(etag) {
        throw invalid(ctx, "it holds no strong validator")
      }
      guard let offset = whole(token.entries["offset"]), let size = whole(token.entries["size"]),
        1 <= offset, offset < size
      else {
        throw invalid(ctx, "its offset is not within its size")
      }
      let sha256 = token.entries["sha256"]?.asString
      if !sha256Form(sha256) {
        throw invalid(ctx, "it does not bind its partial file's content")
      }
      return vm(
        ("binary$", .string("resume")), ("entity", .string(call.name)),
        ("match", clone(token.entries["match"] ?? .map(VMap()))), ("slot", .string(call.slot)),
        ("part", .string(token.entries["part"]?.asString ?? "")), ("offset", .int(offset)),
        ("size", .int(size)), ("etag", .string(etag ?? "")), ("sha256", .string(sha256 ?? "")))
    }

    private var options: VMap { env.options }

    private func code(_ err: Error) -> String {
      return (err as? ProjectNameError)?.code ?? ""
    }

    private func tick() {
      (transfer.entries["tick"]?.asNative as? ((Bool) -> Void))?(false)
    }

    // A final failure: the partial kept, and its token recorded, only when it
    // can be resumed; else removed.
    private func failed(_ failure: Error) -> Error {
      let err = bodyFailure(ctx, failure, offset, total)
      res.cancel?()
      let wanted = transfer.entries["keepPartial"] == .bool(true)
      let inside = total.map { offset < $0 } ?? false
      // A partial is kept only while it holds exactly the bytes its token binds.
      let keep = wanted && 0 < offset && offset == out.size() && ResumeRun.strong(etag) && inside &&
        code(err) != "binary_digest_mismatch"
      if keep, let size = total {
        out.keep()
        let token = vm(
          ("binary$", .string("resume")), ("entity", .string(env.entity)), ("match", clone(.map(env.match))),
          ("slot", transfer.entries["slot"] ?? .string("")), ("part", .string(out.part)),
          ("offset", .int(offset)), ("size", .int(size)), ("etag", .string(etag)),
          ("sha256", .string(out.sha256())))
        if let url = env.url {
          token.entries["url"] = .string(url)
          capabilityForms(ctx, url).forEach { ctx.utility?.cleanAdd(ctx, .string($0)) }
        }
        env.keepToken(token)
        (err as? ProjectNameError)?.resume = clone(.map(token)).asMap
      } else {
        out.abort()
        env.dropToken(out.part)
      }
      return err
    }

    // The Content-Digest a continuation offers, checked over its own bytes.
    private func partOf(_ answer: Response) throws {
      let offered = !contentCoding(answer.headers).isEmpty || !env.digests ? nil :
        env.offeredDigest(Response.headerValue(answer.headers, "content-digest"))
      if let bad = offered, bad.invalid {
        throw failed(ctx.makeError("binary_digest_mismatch", "The server's " + bad.algorithm +
          " digest is not a base64 value."))
      }
      part = offered.map { (algorithm: $0.algorithm, value: $0.value, hash: env.hasher($0.algorithm)) }
    }

    // A whole answer (a 200) replaces whatever the partial held.
    private func restartWith(_ answer: Response, _ ex: Expect) throws {
      try out.truncate()
      offset = 0
      total = ex.length
      digest = ResumeRun.digestOf(ex)
      etag = ResumeRun.etagOf(answer)
    }

    // One answer's body appended to the partial: nil when it is whole. The
    // answer is let go however its body ends, before the rest is asked for.
    private func drain() -> Error? {
      let answer = res
      defer { answer.cancel?() }
      let next = env.bodyChunks(ctx, answer)
      do {
        while let chunk = try next() {
          let after = offset + Int64(chunk.count)
          if let total = total, total < after {
            throw ctx.makeError("binary_truncated", "The server sent more than the \(total) bytes it declared.")
          }
          if let cap = expect.cap, cap < after {
            throw ctx.makeError("binary_too_large", "response: body is longer than \(expect.capName) (\(cap) bytes)")
          }
          hash?.update(chunk)
          part?.hash?.update(chunk)
          try out.write(chunk)
          offset = after
          transfer.entries["count"] = .int(offset)
          tick()
        }
      } catch {
        return error
      }
      if let total = total, offset != total {
        let short = ctx.makeError("binary_truncated", "The server sent \(offset) of the \(total) bytes it declared.")
        shorts.append(ObjectIdentifier(short))
        return short
      }
      return nil
    }

    private func resumable(_ err: Error?) -> Bool {
      guard let err = err else {
        return false
      }
      let short = (err as? ProjectNameError).map { shorts.contains(ObjectIdentifier($0)) } ?? false
      return (short || !ResumeRun.finals.contains(code(err))) && ctx.ctrl.signal?() != true
    }

    private var attempted: Int64 { transfer.entries["attempt"]?.asInt ?? 0 }

    // The rest of the file asked again, from what is verified so far: by its link
    // where it has one, else through the transport seam, where retry, timeout,
    // netsim and the test mock all apply.
    private func again() -> (Response?, Error?) {
      let range = "bytes=\(offset)-" + (total.map { String($0 - 1) } ?? "")
      if let linked = transfer.entries["again"]?.asNative as? (Context, [String: String]) throws -> Response {
        do {
          return (try linked(ctx, ["range": range, "if-range": etag]), nil)
        } catch {
          return (nil, error)
        }
      }
      guard let utility = ctx.utility else {
        return (nil, nil)
      }
      let def: VMap
      do {
        def = try utility.makeFetchDef(ctx)
      } catch {
        return (nil, error)
      }
      let headers = VMap()
      for (name, value) in gp(def, "headers").asMap?.entries ?? [:] {
        let lower = name.lowercased()
        if lower != "range" && lower != "if-range" {
          headers.entries[name] = value
        }
      }
      headers.entries["range"] = .string(range)
      headers.entries["if-range"] = .string(etag)
      def.entries["headers"] = .map(headers)
      let ask: () throws -> Value = { [ctx] in try utility.fetcher(ctx, gp(def, "url").asString ?? "", def) }
      do {
        let ready = transfer.entries["ready"]?.asNative
          as? (Context, String, @escaping () throws -> Value) throws -> Value
        let fetched = try ready?(ctx, gp(def, "method").asString ?? "", ask) ?? ask()
        guard let answer = fetched.asMap else {
          return (nil, nil)
        }
        let response = Response(answer)
        if let err = response.err {
          return (nil, err)
        }
        return (response, nil)
      } catch {
        return (nil, error)
      }
    }

    func run() throws {
      let from = transfer.entries["resumeFrom"]?.asMap
      // A range the caller asked for is one answer, never resumed.
      let attempts = transfer.entries["range"]?.asMap != nil && from == nil ? 1 :
        numericOption(gp(options, "attempts"), ResumeRun.attemptsDefault, 1)
      let restart = gp(options, "restart") != .bool(false)

      // A token's partial takes only its continuation, or a whole file where a
      // restart is allowed; anything else leaves it as it was.
      if let from = from {
        let fromOffset = from.entries["offset"]?.asInt ?? 0
        let fromSize = from.entries["size"]?.asInt
        let fromEtag = from.entries["etag"]?.asString ?? ""
        if ResumeRun.continues(res, fromOffset, fromSize, fromEtag) != nil {
          offset = fromOffset
          total = fromSize
          let repr = expect.coded ? nil : transfer.entries["digest"]?.asNative as? Offered ??
            env.offeredDigest(Response.headerValue(res.headers, "repr-digest"))
          if let bad = repr, bad.invalid {
            throw failed(ctx.makeError("binary_digest_mismatch", "The server's " + bad.algorithm +
              " digest is not a base64 value."))
          }
          digest = nil
          if env.digests, let offered = repr {
            digest = (algorithm: offered.algorithm, value: offered.value)
          }
          // Only a digest of the whole file can stand for it.
          if digest == nil && gp(options, "requireDigest") == .bool(true) {
            res.cancel?()
            out.keep()
            throw ctx.makeError("binary_digest_required", "The server offered no digest of the whole " +
              "file with the rest of it, and this SDK requires one (option " +
              featurePath("binary", "requireDigest") + ").")
          }
          try partOf(res)
          transfer.entries["restarted"] = .bool(false)
        } else if 206 == res.status || !restart {
          res.cancel?()
          out.keep()
          if 206 == res.status {
            throw ResumeRun.invalid(ctx, "the server answered a range other than the rest of the file")
          }
          if etag != fromEtag {
            throw ctx.makeError("binary_changed", "The file changed since the partial was kept.")
          }
          throw ResumeRun.invalid(ctx, "the server answered the whole file where the rest was asked for")
        } else {
          do {
            try restartWith(res, expect)
          } catch {
            throw failed(error)
          }
          transfer.entries["restarted"] = .bool(true)
        }
      }

      hash = digest.flatMap { env.hasher($0.algorithm) }
      if let hash = hash, 0 < offset {
        let partial = out.bytes()
        do {
          while let chunk = try partial() {
            hash.update(chunk)
          }
        } catch {
          throw failed(error)
        }
      }
      transfer.entries["total"] = total.map { Value.int($0) } ?? .noval
      transfer.entries["count"] = .int(offset)

      var attempt = attempted + 1
      transfer.entries["attempt"] = .int(attempt)
      var failure = drain()
      while let broken = failure {
        if !resumable(broken) || 0 == offset || !ResumeRun.strong(etag) || attempts <= attempt {
          throw failed(broken)
        }

        asking: while true {
          transfer.entries["attempt"] = .int(attempt + 1)
          let (answer, err) = again()
          attempt = attempted
          guard let next = answer else {
            if attempts <= attempt || (err != nil && !resumable(err)) {
              throw failed(err ?? broken)
            }
            continue asking
          }

          if 206 == next.status {
            res = next
            guard let end = ResumeRun.continues(next, offset, total, etag) else {
              throw failed(ctx.makeError("binary_truncated", "The server answered a resume with a range " +
                "other than the rest of the file."))
            }
            total = end
            transfer.entries["total"] = .int(end)
            do {
              _ = try answeredFile(ctx, next.headers, gp(options, "identity") != .bool(false),
                transfer.entries["media"]?.asString)
            } catch {
              throw failed(error)
            }
            try partOf(next)
            transfer.entries["restarted"] = .bool(false)
            break asking
          }

          if 200 == next.status {
            let answered = ResumeRun.etagOf(next)
            if !restart && answered != etag {
              res = next
              throw failed(ctx.makeError("binary_changed", "The file changed during the download, and " +
                "this SDK does not restart one (option restart: false)."))
            }
            let asked = transfer.entries["range"]
            _ = transfer.entries.removeValue(forKey: "range")
            let ex: Expect
            do {
              ex = try env.expect(ctx, next, transfer)
            } catch {
              if let asked = asked {
                transfer.entries["range"] = asked
              }
              res = next
              throw failed(error)
            }
            if let asked = asked {
              transfer.entries["range"] = asked
            }
            res = next
            part = nil
            do {
              try restartWith(next, ex)
            } catch {
              // Raised as it is, past failed(): the answer in hand and the
              // partial are still let go.
              res.cancel?()
              out.abort()
              env.dropToken(out.part)
              throw error
            }
            expect = ex
            hash = digest.flatMap { env.hasher($0.algorithm) }
            transfer.entries["total"] = total.map { Value.int($0) } ?? .noval
            transfer.entries["count"] = .int(0)
            transfer.entries["restarted"] = .bool(true)
            break asking
          }

          res = next
          throw failed(ctx.makeError("binary_truncated", "The download broke at \(offset)" +
            (total.map { " of \($0)" } ?? "") + " bytes, and a resume was answered with status \(next.status)."))
        }
        failure = drain()
      }

      if let sent = part, let partHash = sent.hash, partHash.digest() != sent.value {
        throw failed(ctx.makeError("binary_digest_mismatch", "The rest of the file does not match its " +
          sent.algorithm + " digest."))
      }

      let info = transfer.entries["info"]?.asMap ?? VMap()
      if let hash = hash, let digest = digest {
        if hash.digest() != digest.value {
          throw failed(ctx.makeError("binary_digest_mismatch", "The file does not match its " +
            digest.algorithm + " digest."))
        }
        info.entries["digest"] = .map(vm(("algorithm", .string(digest.algorithm)), ("verified", .bool(true))))
      } else if let digest = digest {
        info.entries["digest"] = .map(vm(("algorithm", .string(digest.algorithm)), ("verified", .bool(false))))
      }
      transfer.entries["info"] = .map(info)

      do {
        try out.commit()
      } catch {
        out.abort()
        throw error
      }
      env.dropToken(out.part)
    }
  }
}
