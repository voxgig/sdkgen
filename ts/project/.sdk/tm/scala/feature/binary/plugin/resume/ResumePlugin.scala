package SCALAPACKAGE.feature.binary

import java.io.InputStream
import java.net.URI
import java.util.{ArrayList, Collections, IdentityHashMap, LinkedHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.feature.{BinaryExpect, BinaryHasher, BinaryPartSink, BinaryResumeEnv, BinaryResumePlugin}
import SCALAPACKAGE.utility.{Fetcher, OptionUtility, Transfer}

// The binary feature's resume plugin: a save() that survives a broken body,
// asked again from the verified offset with If-Range, appended where the
// answer is the same version, restarted from zero where it is not, and never
// a file that joins one version to another. Runs in the receive step, so the
// operation is still one. Everything it needs of the feature arrives in the
// call's BinaryResumeEnv.
object ResumePlugin extends BinaryResumePlugin {

  val name: String = "resume"

  private val Attempts = 5L

  private val Chunk = 65536

  // Failures another attempt cannot mend.
  private val Final = Set("binary_truncated", "binary_too_large", "binary_digest_mismatch",
    "binary_type_unexpected", "binary_changed", "binary_range_ignored", "binary_resume_invalid",
    "binary_path_refused", "binary_exists", "request_aborted", "request_status",
    "binary_link_refused", "binary_link_missing", "binary_link_expired", "binary_link_failed")

  private val Strong = "^\"[^\"]*\"$".r

  private val Sha256 = "^[A-Za-z0-9+/]{43}=$".r

  // Only a strong validator names one version of a file.
  def strong(etag: Object): Boolean = etag match {
    case s: String => Strong.matches(s.trim)
    case _ => false
  }

  private def header(res: Response, name: String): String =
    Response.headerValue(if (res == null) null else res.headers, name)

  // A partial answer that continues a partial file: the same strong
  // validator, from the offset, to the end of the file. The file's length, or
  // -1 where it does not continue; one not yet known (-1) is the answer's.
  def continues(res: Response, offset: Long, total: Long, etag: String): Long = {
    val range = Transfer.contentRange(header(res, "content-range"))
    if (res == null || 206 != res.status || !strong(etag) || header(res, "etag").trim != etag ||
        range == null || range._1 != offset) return -1L
    val end = if (0 <= total) total else if (0 <= range._3) range._3 else range._2 + 1
    if ((total < 0 || range._3 == total) && range._2 == end - 1) end else -1L
  }

  private def copy(v: Object): Object = v match {
    case m: JMap[_, _] =>
      val out = new LinkedHashMap[String, Object]()
      m.forEach((k, x) => out.put(String.valueOf(k), copy(x.asInstanceOf[Object])))
      out
    case l: JList[_] =>
      val out = new ArrayList[Object]()
      l.forEach(x => out.add(copy(x.asInstanceOf[Object])))
      out
    case other => other
  }

  private def whole(n: Object): Boolean = n match {
    case _: java.lang.Integer | _: java.lang.Long | _: java.lang.Short => true
    case d: java.lang.Number if d.isInstanceOf[java.lang.Double] || d.isInstanceOf[java.lang.Float] =>
      val x = d.doubleValue
      Math.floor(x) == x && Math.abs(x) <= 9007199254740991d
    case _ => false
  }

  private def invalid(ctx: Context, why: String): SdkError =
    ctx.makeError("binary_resume_invalid", "The resume token does not fit this download: " + why + ".")

  // A link signed anew names its file by another query. The token an error
  // carries holds the masked text of its URL.
  private def sameLink(ctx: Context, held: Object, url: String): Boolean =
    if (held == null || url == null) held == null && url == null
    else held == url || held == ctx.utility.clean(ctx, url) || (try {
      val a = Fetcher.resolveLocation(null, String.valueOf(held))
      val b = Fetcher.resolveLocation(null, url)
      Transfer.origin(a) == Transfer.origin(b) && a.getRawPath == b.getRawPath
    }
    catch { case _: IllegalArgumentException => false })

  private def code(err: Object): String = err match {
    case e: SdkError => e.code
    case _ => null
  }

  // A token the caller kept, checked against the call that would use it.
  def check(ctx: Context, token0: Object, call: BinaryCall): JMap[String, Object] = {
    val token = Helpers.toMapAny(token0)
    if (token == null || "resume" != token.get("binary$")) throw invalid(ctx, "it is not a resume token")
    if (call.name != token.get("entity") || call.slot != token.get("slot")) {
      throw invalid(ctx, "it is for another entity or slot")
    }
    val matched: Object = token.get("match") match {
      case m: JMap[_, _] => m
      case _ => new LinkedHashMap[String, Object]()
    }
    if (!Transfer.sameMatch(ctx, matched, call.matchData)) throw invalid(ctx, "it is for another record")
    if (!sameLink(ctx, token.get("url"), if (call.far == null) null else call.far.url)) {
      throw invalid(ctx, "it is for a file at another link")
    }
    if (!strong(token.get("etag"))) throw invalid(ctx, "it holds no strong validator")
    val offset = token.get("offset")
    val size = token.get("size")
    if (!whole(offset) || !whole(size) || offset.asInstanceOf[java.lang.Number].longValue < 1 ||
        size.asInstanceOf[java.lang.Number].longValue <= offset.asInstanceOf[java.lang.Number].longValue) {
      throw invalid(ctx, "its offset is not within its size")
    }
    token.get("sha256") match {
      case s: String if Sha256.matches(s) =>
      case _ => throw invalid(ctx, "it does not bind its partial file's content")
    }
    val out = new LinkedHashMap[String, Object]()
    out.put("binary$", "resume")
    out.put("entity", token.get("entity"))
    out.put("match", copy(matched))
    out.put("slot", token.get("slot"))
    out.put("part", String.valueOf(token.get("part")))
    out.put("offset", java.lang.Long.valueOf(offset.asInstanceOf[java.lang.Number].longValue))
    out.put("size", java.lang.Long.valueOf(size.asInstanceOf[java.lang.Number].longValue))
    out.put("etag", token.get("etag"))
    out.put("sha256", token.get("sha256"))
    out
  }

  def receive(env: BinaryResumeEnv, ctx: Context, response: Response, transfer: JMap[String, Object],
      expect: BinaryExpect, out: BinaryPartSink): Unit =
    new Run(env, ctx, response, transfer, expect, out).receive()

  // One save()'s receive step, its state carried across attempts.
  private final class Run(env: BinaryResumeEnv, ctx: Context, response: Response,
      transfer: JMap[String, Object], expect0: BinaryExpect, out: BinaryPartSink) {

    private val opts: JMap[String, Object] = if (env.options == null) new LinkedHashMap[String, Object]() else env.options
    private val from: JMap[String, Object] = Helpers.toMapAny(transfer.get("resumeFrom"))
    // A range the caller asked for is one answer, never resumed.
    private val attempts: Long =
      if (transfer.get("range") != null && from == null) 1L
      else Transfer.numericOption(opts.get("attempts"), Attempts, 1L)
    private val restart = java.lang.Boolean.FALSE != opts.get("restart")
    private val shorts = Collections.newSetFromMap(new IdentityHashMap[Object, java.lang.Boolean]())
    private val released = Collections.newSetFromMap(new IdentityHashMap[Response, java.lang.Boolean]())

    // An answer the loop leaves behind is let go as it is replaced.
    private var held: Response = response
    private def res: Response = held
    private def res_=(next: Response): Unit = {
      if (held ne next) release(held)
      held = next
    }
    private var expect: BinaryExpect = expect0
    private var etag: String = header(response, "etag").trim
    private var total: Long = expect0.length
    private var digest: (String, String) =
      if (expect0.algorithm == null) null else (expect0.algorithm, expect0.value)
    private var offset = 0L
    private var hash: BinaryHasher = null
    // A continuation's own digest: of its part, never of the file.
    private var partDigest: (String, String) = null
    private var partHash: BinaryHasher = null

    private def hasher(of: (String, String)): BinaryHasher = if (of == null) null else env.hasher(of._1)

    private def cancelled: Boolean = ctx.ctrl != null && ctx.ctrl.cancelled

    private def tick(): Unit = transfer.get("tick") match {
      case f: Function1[_, _] => f.asInstanceOf[Boolean => Unit](false)
      case _ =>
    }

    private def put(key: String, v: Long): Unit = transfer.put(key, java.lang.Long.valueOf(v))

    // A response's release runs once, whoever asks for it first.
    private def release(answer: Response): Unit = if (answer != null && released.add(answer)) env.cancelBody(answer)

    // A final failure: the partial kept with its token where the caller asked
    // and a resume could continue it, else removed.
    private def fail(failure: Object): Nothing = {
      val err = Transfer.bodyFailure(ctx, failure match { case t: Throwable => t; case _ => null }, offset, total)
      release(res)
      // A partial is kept only while it holds exactly the bytes its token binds.
      val keep = java.lang.Boolean.TRUE == transfer.get("keepPartial") && 0 < offset && offset == out.size &&
        strong(etag) && 0 <= total && offset < total && "binary_digest_mismatch" != code(err)
      if (keep) {
        out.keep()
        val token = new LinkedHashMap[String, Object]()
        token.put("binary$", "resume")
        token.put("entity", env.entity)
        token.put("match", copy(env.matchData))
        token.put("slot", transfer.get("slot"))
        token.put("part", out.part)
        token.put("offset", java.lang.Long.valueOf(offset))
        token.put("size", java.lang.Long.valueOf(total))
        token.put("etag", etag)
        token.put("sha256", out.sha256())
        if (env.url != null) {
          token.put("url", env.url)
          Transfer.capabilityForms(ctx, URI.create(env.url)).foreach(ctx.utility.cleanAdd(ctx, _))
        }
        env.keepToken(token)
        err match {
          case e: SdkError => e.resume = copy(token)
          case _ =>
        }
      }
      else {
        out.abort()
        env.dropToken(out.part)
      }
      throw err
    }

    private def notBase64(algorithm: String): SdkError =
      ctx.makeError("binary_digest_mismatch", "The server's " + algorithm + " digest is not a base64 value.")

    // The Content-Digest a continuation offers, checked over its own bytes.
    private def partOf(answer: Response): Unit = {
      val offered = if (Transfer.contentCoding(answer.headers).nonEmpty || !env.digests) null
        else env.offeredDigest(header(answer, "content-digest"))
      if (offered != null && offered._2 == null) fail(notBase64(offered._1))
      partDigest = offered
      partHash = hasher(offered)
    }

    // A whole answer (a 200) replaces whatever the partial held.
    private def whole(answer: Response, ex: BinaryExpect): Unit = {
      out.truncate()
      offset = 0L
      total = ex.length
      digest = if (ex.algorithm == null) null else (ex.algorithm, ex.value)
      etag = header(answer, "etag").trim
    }

    // A token's partial takes only its continuation, or a whole file where a
    // restart is allowed; anything else leaves it as it was.
    private def fromToken(): Unit = {
      val fo = from.get("offset").asInstanceOf[java.lang.Number].longValue
      val fs = from.get("size").asInstanceOf[java.lang.Number].longValue
      val fe = String.valueOf(from.get("etag"))
      if (0 <= continues(res, fo, fs, fe)) {
        offset = fo
        total = fs
        digest = if (expect.coded) null else transfer.get("digest") match {
          case stated: (_, _) => stated.asInstanceOf[(String, String)]
          case _ => env.offeredDigest(header(res, "repr-digest"))
        }
        if (digest != null && digest._2 == null) fail(notBase64(digest._1))
        if (!env.digests) digest = null
        // Only a digest of the whole file can stand for it.
        if (digest == null && java.lang.Boolean.TRUE == opts.get("requireDigest")) {
          release(res)
          out.keep()
          throw ctx.makeError("binary_digest_required", "The server offered no digest of the whole " +
            "file with the rest of it, and this SDK requires one (option " +
            OptionUtility.featurePath("binary", "requireDigest") + ").")
        }
        partOf(res)
        transfer.put("restarted", java.lang.Boolean.FALSE)
      }
      else if (206 == res.status || !restart) {
        release(res)
        out.keep()
        throw (if (206 == res.status) invalid(ctx, "the server answered a range other than the rest of the file")
          else if (etag != fe) ctx.makeError("binary_changed", "The file changed since the partial was kept.")
          else invalid(ctx, "the server answered the whole file where the rest was asked for"))
      }
      else {
        try whole(res, expect)
        catch { case err: RuntimeException => fail(err) }
        transfer.put("restarted", java.lang.Boolean.TRUE)
      }
    }

    // One answer's body appended to the partial: null when it is whole. The
    // answer is let go however its body ends, before the rest is asked for;
    // an aborted read closes the body through the same release.
    private def drain(): Object = {
      val answer = res
      val body = new java.io.FilterInputStream(env.bodyOf(answer)) {
        override def close(): Unit = release(answer)
      }
      val buf = new Array[Byte](Chunk)
      try {
        var n = env.readSome(ctx, body, buf)
        while (0 <= n) {
          if (0 < n) {
            if (0 <= total && total < offset + n) {
              throw ctx.makeError("binary_truncated", "The server sent more than the " + total +
                " bytes it declared.")
            }
            if (0 <= expect.cap && expect.cap < offset + n) {
              throw ctx.makeError("binary_too_large", "response: body is longer than " +
                expect.capName + " (" + expect.cap + " bytes)")
            }
            val chunk = java.util.Arrays.copyOf(buf, n)
            if (hash != null) hash.update(chunk)
            if (partHash != null) partHash.update(chunk)
            out.write(chunk)
            offset += n
            put("count", offset)
            tick()
            if (cancelled) throw Control.abortedError(ctx)
          }
          n = env.readSome(ctx, body, buf)
        }
      }
      catch { case err: Throwable => return err }
      finally release(answer)
      if (0 <= total && offset != total) {
        val short = ctx.makeError("binary_truncated", "The server sent " + offset + " of the " + total +
          " bytes it declared.")
        shorts.add(short)
        return short
      }
      null
    }

    private def resumable(err: Object): Boolean =
      err != null && (shorts.contains(err) || code(err) == null || !Final.contains(code(err))) && !cancelled

    // The rest of the file asked again, from what is verified so far: by its
    // link where it has one, else through the transport seam, where retry,
    // timeout, netsim and the test mock all apply.
    private def again(): Object = {
      val range = "bytes=" + offset + "-" + (if (total < 0) "" else String.valueOf(total - 1))
      transfer.get("again") match {
        case linked: Function2[_, _, _] =>
          val asked = new LinkedHashMap[String, Object]()
          asked.put("range", range)
          asked.put("if-range", etag)
          return (try linked.asInstanceOf[(Context, JMap[String, Object]) => Response](ctx, asked)
            catch { case err: RuntimeException => err })
        case _ =>
      }
      val fetchdef =
        try ctx.utility.makeFetchDef(ctx)
        catch { case err: RuntimeException => return err }
      val headers = new LinkedHashMap[String, Object]()
      Helpers.toMapAny(fetchdef.get("headers")) match {
        case null =>
        case hm => hm.forEach((k, v) => {
          val name = String.valueOf(k).toLowerCase(java.util.Locale.ROOT)
          if ("range" != name && "if-range" != name) headers.put(String.valueOf(k), v)
        })
      }
      headers.put("range", range)
      headers.put("if-range", etag)
      fetchdef.put("headers", headers)
      val ready = transfer.get("ready").asInstanceOf[Transfer.Ready]
      try ready.ask(ctx, String.valueOf(fetchdef.get("method")), () =>
          ctx.utility.fetcher(ctx, String.valueOf(fetchdef.get("url")), fetchdef)) match {
        case m: JMap[_, _] =>
          val next = new Response(m.asInstanceOf[JMap[String, Object]])
          if (next.err != null) next.err else next
        case e: RuntimeException => e
        case _ => null
      }
      catch { case err: RuntimeException => err }
    }

    def receive(): Unit = {
      if (from != null) fromToken()

      hash = hasher(digest)
      if (hash != null && 0 < offset) {
        val kept: InputStream = out.read()
        try {
          val buf = new Array[Byte](Chunk)
          var n = kept.read(buf)
          while (0 <= n) {
            if (0 < n) hash.update(java.util.Arrays.copyOf(buf, n))
            n = kept.read(buf)
          }
        }
        catch { case err: java.io.IOException => fail(err) }
        finally kept.close()
      }
      if (0 <= total) put("total", total)
      put("count", offset)

      def counted: Int = transfer.get("attempt").asInstanceOf[java.lang.Number].intValue
      var attempt = counted + 1
      transfer.put("attempt", java.lang.Integer.valueOf(attempt))
      var failure = drain()
      while (failure != null) {
        if (!resumable(failure) || 0 == offset || !strong(etag) || attempts <= attempt) fail(failure)

        var asking = true
        while (asking) {
          transfer.put("attempt", java.lang.Integer.valueOf(attempt + 1))
          val got = again()
          attempt = counted
          got match {
            case next: Response if 206 == next.status =>
              res = next
              val end = continues(next, offset, total, etag)
              if (end < 0) {
                fail(ctx.makeError("binary_truncated", "The server answered a resume with a range " +
                  "other than the rest of the file."))
              }
              total = end
              put("total", total)
              try Transfer.answeredFile(ctx, next.headers, java.lang.Boolean.FALSE != opts.get("identity"),
                transfer.get("media") match { case s: String => s; case _ => null })
              catch { case err: RuntimeException => fail(err) }
              partOf(next)
              transfer.put("restarted", java.lang.Boolean.FALSE)
              asking = false

            case next: Response if 200 == next.status =>
              val answered = header(next, "etag").trim
              if (!restart && answered != etag) {
                res = next
                fail(ctx.makeError("binary_changed", "The file changed during the download, and " +
                  "this SDK does not restart one (option restart: false)."))
              }
              val asked = transfer.remove("range")
              val ex =
                try env.expect(ctx, next, transfer)
                catch { case err: RuntimeException => res = next; fail(err) }
                finally if (asked != null) transfer.put("range", asked)
              res = next
              partDigest = null
              partHash = null
              try whole(next, ex)
              catch {
                case err: RuntimeException =>
                  // Raised as it is, past fail(): the answer in hand and the partial
                  // are still let go.
                  release(res)
                  out.abort()
                  env.dropToken(out.part)
                  throw err
              }
              expect = ex
              hash = hasher(digest)
              if (0 <= total) put("total", total)
              put("count", 0L)
              transfer.put("restarted", java.lang.Boolean.TRUE)
              asking = false

            case next: Response =>
              res = next
              fail(ctx.makeError("binary_truncated", "The download broke at " + offset +
                (if (total < 0) "" else " of " + total) + " bytes, and a resume was answered with status " +
                next.status + "."))

            case _ =>
              if (attempts <= attempt || (got != null && !resumable(got))) fail(if (got != null) got else failure)
          }
        }
        failure = drain()
      }

      if (partHash != null && partHash.digest() != partDigest._2) {
        fail(ctx.makeError("binary_digest_mismatch", "The rest of the file does not match its " +
          partDigest._1 + " digest."))
      }

      val info = Helpers.toMapAny(transfer.get("info")) match {
        case null => new LinkedHashMap[String, Object]()
        case m => m
      }
      transfer.put("info", info)
      if (hash != null) {
        if (hash.digest() != digest._2) {
          fail(ctx.makeError("binary_digest_mismatch", "The file does not match its " + digest._1 + " digest."))
        }
        val d = new LinkedHashMap[String, Object]()
        d.put("algorithm", digest._1)
        d.put("verified", java.lang.Boolean.TRUE)
        info.put("digest", d)
      }
      else if (digest != null) {
        val d = new LinkedHashMap[String, Object]()
        d.put("algorithm", digest._1)
        d.put("verified", java.lang.Boolean.FALSE)
        info.put("digest", d)
      }

      try out.commit()
      catch { case err: Throwable => out.abort(); throw err }
      env.dropToken(out.part)
    }
  }
}
