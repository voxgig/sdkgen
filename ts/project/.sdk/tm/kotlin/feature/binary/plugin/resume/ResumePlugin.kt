package KOTLINPACKAGE.feature.binary.plugin.resume

import java.io.IOException
import java.io.InputStream
import java.net.URI
import java.util.Collections
import java.util.IdentityHashMap

import KOTLINPACKAGE.core.BinaryDelegate
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.resolveLocation

private const val ATTEMPTS = 5L

private const val CHUNK = 65536

// Failures another attempt cannot mend.
private val FINAL = listOf("binary_truncated", "binary_too_large", "binary_digest_mismatch",
  "binary_type_unexpected", "binary_changed", "binary_range_ignored", "binary_resume_invalid",
  "binary_path_refused", "binary_exists", "request_aborted", "request_status",
  "binary_link_refused", "binary_link_missing", "binary_link_expired", "binary_link_failed")

private val STRONG = Regex("^\"[^\"]*\"$")

private val SHA256 = Regex("^[A-Za-z0-9+/]{43}=$")

// Only a strong validator names one version of a file.
private fun strong(etag: Any?): Boolean = etag is String && STRONG.matches(etag.trim())

private fun header(res: Response?, name: String): String = Response.headerValue(res?.headers, name)

// A partial answer that continues a partial file: the same strong
// validator, from the offset, to the end of the file. The file's length, or
// null where it does not continue; one not yet known is the answer's.
private fun continues(res: Response?, offset: Long, total: Long?, etag: String): Long? {
  val range = Transfer.contentRange(header(res, "content-range"))
  if (res == null || 206 != res.status || !strong(etag) || header(res, "etag").trim() != etag ||
    range == null || range[0] != offset) {
    return null
  }
  val end = total ?: if (0 <= range[2]) range[2] else range[1] + 1
  return if ((total == null || range[2] == total) && range[1] == end - 1) end else null
}

private fun copy(v: Any?): Any? = when (v) {
  is Map<*, *> -> v.entries.associateTo(linkedMapOf<String, Any?>()) { it.key.toString() to copy(it.value) }
  is List<*> -> v.map { copy(it) }
  else -> v
}

private fun whole(n: Any?): Boolean = when (n) {
  is Int, is Long, is Short -> true
  is Double, is Float -> {
    val d = n.toDouble()
    Math.floor(d) == d && Math.abs(d) <= 9007199254740991.0
  }
  else -> false
}

private fun invalid(ctx: Context, why: String): SdkError =
  ctx.makeError("binary_resume_invalid", "The resume token does not fit this download: $why.")

// A link signed anew names its file by another query. The token an error
// carries holds the masked text of its URL.
private fun sameLink(ctx: Context, held: Any?, url: String?): Boolean {
  if (held == null || url == null) return held == null && url == null
  if (held == url || held == ctx.utility!!.clean(ctx, url)) return true
  return try {
    val a = resolveLocation(null, held.toString())
    val b = resolveLocation(null, url)
    Transfer.origin(a) == Transfer.origin(b) && a.rawPath == b.rawPath
  } catch (err: IllegalArgumentException) {
    false
  }
}

private fun code(err: Any?): String? = (err as? SdkError)?.code

/**
 * The binary feature's resume plugin: a save() that survives a broken body,
 * asked again from the verified offset with If-Range, appended where the
 * answer is the same version, restarted from zero where it is not, and never
 * a file that joins one version to another. Runs in the receive step, so the
 * operation is still one. Everything it needs of the feature arrives in the
 * call's ResumeEnv.
 */
@Suppress("UNCHECKED_CAST")
class ResumePlugin : BinaryFeature.Resumes {

  override val name: String = "resume"

  // A token the caller kept, checked against the call that would use it.
  override fun check(ctx: Context, token: Any?, call: BinaryDelegate.Call): Map<String, Any?> {
    if (token !is Map<*, *> || "resume" != token["binary$"]) {
      throw invalid(ctx, "it is not a resume token")
    }
    if (call.name != token["entity"] || call.slot != token["slot"]) {
      throw invalid(ctx, "it is for another entity or slot")
    }
    val match = token["match"] as? Map<*, *> ?: mapOf<String, Any?>()
    if (!Transfer.sameMatch(ctx, match, call.match)) {
      throw invalid(ctx, "it is for another record")
    }
    if (!sameLink(ctx, token["url"], call.far?.url)) {
      throw invalid(ctx, "it is for a file at another link")
    }
    if (!strong(token["etag"])) {
      throw invalid(ctx, "it holds no strong validator")
    }
    val offset = token["offset"]
    val size = token["size"]
    if (!whole(offset) || !whole(size) || (offset as Number).toLong() < 1 ||
      (size as Number).toLong() <= offset.toLong()) {
      throw invalid(ctx, "its offset is not within its size")
    }
    val sha = token["sha256"]
    if (sha !is String || !SHA256.matches(sha)) {
      throw invalid(ctx, "it does not bind its partial file's content")
    }
    return linkedMapOf("binary$" to "resume", "entity" to token["entity"], "match" to copy(match),
      "slot" to token["slot"], "part" to token["part"].toString(), "offset" to offset.toLong(),
      "size" to size.toLong(), "etag" to token["etag"], "sha256" to sha)
  }

  override fun receive(env: BinaryFeature.ResumeEnv, ctx: Context, response: Response,
    transfer: MutableMap<String, Any?>, expect: BinaryFeature.Expect, out: BinaryFeature.PartSink) {
    Run(env, ctx, response, transfer, expect, out).receive()
  }

  // One save()'s receive step, its state carried across attempts.
  private class Run(
    private val env: BinaryFeature.ResumeEnv,
    private val ctx: Context,
    response: Response,
    private val transfer: MutableMap<String, Any?>,
    private var expect: BinaryFeature.Expect,
    private val out: BinaryFeature.PartSink,
  ) {
    private val released: MutableSet<Response> = Collections.newSetFromMap(IdentityHashMap())

    // An answer the loop leaves behind is let go as it is replaced.
    private var res: Response = response
      set(next) {
        if (field !== next) release(field)
        field = next
      }

    private val opts: Map<String, Any?> = env.options
    private val from: Map<String, Any?>? = transfer["resumeFrom"] as? Map<String, Any?>
    private val restart = false != opts["restart"]
    // A range the caller asked for is one answer, never resumed.
    private val attempts: Long = if (transfer["range"] != null && from == null) 1L
    else Transfer.numericOption(opts["attempts"], ATTEMPTS).let { if (it < 1) ATTEMPTS else it }
    private val shorts: MutableSet<Any> = Collections.newSetFromMap(IdentityHashMap())

    private var etag: String = header(res, "etag").trim()
    private var total: Long? = expect.length
    private var digest: Pair<String, String?>? = expect.digest
    private var offset = 0L
    private var hash: BinaryFeature.Hasher? = null
    // A continuation's own digest: of its part, never of the file.
    private var partDigest: Pair<String, String?>? = null
    private var partHash: BinaryFeature.Hasher? = null

    private fun hasher(of: Pair<String, String?>?): BinaryFeature.Hasher? =
      of?.let { env.hasher(it.first) }

    private fun cancelled(): Boolean = ctx.ctrl.cancelled

    private fun tick() {
      (transfer["tick"] as? (Boolean) -> Unit)?.invoke(false)
    }

    // A response's release runs once, whoever asks for it first.
    private fun release(answer: Response) {
      if (released.add(answer)) env.cancelBody(answer)
    }

    // A final failure: the partial kept with its token where the caller asked
    // and a resume could continue it, else removed.
    private fun fail(failure: Any?): Nothing {
      val err = Transfer.bodyFailure(ctx, failure as? Throwable ?: IOException("failed"), offset,
        total)
      release(res)
      // A partial is kept only while it holds exactly the bytes its token binds.
      val keep = true == transfer["keepPartial"] && 0 < offset && offset == out.size() &&
        strong(etag) && total != null && offset < total!! && "binary_digest_mismatch" != code(err)
      if (keep) {
        out.keep()
        val token = linkedMapOf<String, Any?>("binary$" to "resume", "entity" to env.entity,
          "match" to copy(env.match), "slot" to transfer["slot"], "part" to out.part,
          "offset" to offset, "size" to total, "etag" to etag, "sha256" to out.sha256())
        env.url?.let { url ->
          token["url"] = url
          Transfer.capabilityForms(ctx, URI.create(url)).forEach { ctx.utility!!.cleanAdd(ctx, it) }
        }
        env.keepToken(token)
        (err as? SdkError)?.resume = copy(token)
      } else {
        out.abort()
        env.dropToken(out.part)
      }
      throw err
    }

    private fun notBase64(algorithm: String): SdkError =
      ctx.makeError("binary_digest_mismatch", "The server's $algorithm digest is not a base64 value.")

    // The Content-Digest a continuation offers, checked over its own bytes.
    private fun partOf(answer: Response) {
      val offered = if (Transfer.contentCoding(answer.headers).isNotEmpty() || !env.digests) null
      else env.offeredDigest(header(answer, "content-digest"))
      if (offered != null && offered.second == null) fail(notBase64(offered.first))
      partDigest = offered
      partHash = hasher(offered)
    }

    // A whole answer (a 200) replaces whatever the partial held.
    private fun whole(answer: Response, ex: BinaryFeature.Expect) {
      out.truncate()
      offset = 0
      total = ex.length
      digest = ex.digest
      etag = header(answer, "etag").trim()
    }

    // A token's partial takes only its continuation, or a whole file where a
    // restart is allowed; anything else leaves it as it was.
    private fun fromToken(from: Map<String, Any?>) {
      val fo = (from["offset"] as Number).toLong()
      val fs = (from["size"] as Number).toLong()
      val fe = from["etag"].toString()
      if (continues(res, fo, fs, fe) != null) {
        offset = fo
        total = fs
        digest = if (expect.coded) null else transfer["digest"] as? Pair<String, String?>
          ?: env.offeredDigest(header(res, "repr-digest"))
        digest?.let { if (it.second == null) fail(notBase64(it.first)) }
        if (!env.digests) digest = null
        // Only a digest of the whole file can stand for it.
        if (digest == null && true == opts["requireDigest"]) {
          release(res)
          out.keep()
          throw ctx.makeError("binary_digest_required", "The server offered no digest of the " +
            "whole file with the rest of it, and this SDK requires one (option " +
            Option.featurePath("binary", "requireDigest") + ").")
        }
        partOf(res)
        transfer["restarted"] = false
      } else if (206 == res.status || !restart) {
        release(res)
        out.keep()
        throw if (206 == res.status) invalid(ctx, "the server answered a range other than the " +
          "rest of the file") else if (etag != fe)
          ctx.makeError("binary_changed", "The file changed since the partial was kept.")
        else invalid(ctx, "the server answered the whole file where the rest was asked for")
      } else {
        try {
          whole(res, expect)
        } catch (e: RuntimeException) {
          fail(e)
        }
        transfer["restarted"] = true
      }
    }

    // One answer's body appended to the partial: null when it is whole. The
    // answer is let go however its body ends, before the rest is asked for.
    private fun drain(): Any? {
      val answer = res
      val body = env.bodyOf(answer)
      val buf = ByteArray(CHUNK)
      try {
        var n = body.read(buf)
        while (0 <= n) {
          if (0 < n) {
            val known = total
            if (known != null && known < offset + n) {
              throw ctx.makeError("binary_truncated", "The server sent more than the $known " +
                "bytes it declared.")
            }
            val cap = expect.cap
            if (cap != null && cap < offset + n) {
              throw ctx.makeError("binary_too_large", "response: body is longer than " +
                expect.capName + " (" + cap + " bytes)")
            }
            hash?.update(buf, 0, n)
            partHash?.update(buf, 0, n)
            out.write(buf, 0, n)
            offset += n
            transfer["count"] = offset
            tick()
            if (cancelled()) throw ctx.makeError("request_aborted", "The request was cancelled.")
          }
          n = body.read(buf)
        }
      } catch (e: IOException) {
        return e
      } catch (e: RuntimeException) {
        return e
      } finally {
        release(answer)
      }
      val known = total
      if (known != null && offset != known) {
        val cut = ctx.makeError("binary_truncated", "The server sent $offset of the $known bytes " +
          "it declared.")
        shorts.add(cut)
        return cut
      }
      return null
    }

    private fun resumable(err: Any?): Boolean = err != null &&
      (shorts.contains(err) || code(err) == null || !FINAL.contains(code(err))) && !cancelled()

    // The rest of the file asked again, from what is verified so far: by its
    // link where it has one, else through the transport seam, where retry,
    // timeout, netsim and the test mock all apply.
    private fun again(): Any? {
      val range = "bytes=$offset-" + (total?.let { (it - 1).toString() } ?: "")
      (transfer["again"] as? (Context, Map<String, Any?>) -> Response)?.let { linked ->
        return try {
          linked(ctx, mapOf("range" to range, "if-range" to etag))
        } catch (e: RuntimeException) {
          e
        }
      }
      val utility = ctx.utility ?: return null
      val def = try {
        utility.makeFetchDef(ctx)
      } catch (e: RuntimeException) {
        return e
      }
      val headers = linkedMapOf<String, Any?>()
      (def["headers"] as? Map<*, *>)?.forEach { (k, v) ->
        val name = k.toString()
        if (!"range".equals(name, ignoreCase = true) && !"if-range".equals(name, ignoreCase = true)) {
          headers[name] = v
        }
      }
      headers["range"] = range
      headers["if-range"] = etag
      def["headers"] = headers
      return try {
        val url = def["url"]
        when (val got = (transfer["ready"] as Transfer.Ready).ask(ctx, def["method"].toString()) {
          utility.fetcher(ctx, if (url is String) url else "", def)
        }) {
          is Map<*, *> -> Response(got as Map<String, Any?>).let { it.err ?: it }
          is RuntimeException -> got
          else -> null
        }
      } catch (e: RuntimeException) {
        e
      }
    }

    fun receive() {
      from?.let { fromToken(it) }

      hash = hasher(digest)
      val h = hash
      if (h != null && 0 < offset) {
        try {
          out.read().use { kept ->
            val buf = ByteArray(CHUNK)
            var n = kept.read(buf)
            while (0 <= n) {
              h.update(buf, 0, n)
              n = kept.read(buf)
            }
          }
        } catch (e: IOException) {
          fail(e)
        }
      }
      transfer["total"] = total
      transfer["count"] = offset

      var attempt = (transfer["attempt"] as Number).toInt() + 1
      transfer["attempt"] = attempt
      var failure = drain()
      while (failure != null) {
        if (!resumable(failure) || 0L == offset || !strong(etag) || attempts <= attempt) {
          fail(failure)
        }

        while (true) {
          transfer["attempt"] = attempt + 1
          val got = again()
          attempt = (transfer["attempt"] as Number).toInt()
          if (got !is Response) {
            if (attempts <= attempt || (got != null && !resumable(got))) fail(got ?: failure)
            continue
          }
          val next: Response = got

          if (206 == next.status) {
            res = next
            val end = continues(next, offset, total, etag)
              ?: fail(ctx.makeError("binary_truncated", "The server answered a resume with a " +
                "range other than the rest of the file."))
            total = end
            transfer["total"] = total
            try {
              Transfer.answeredFile(ctx, next.headers, false != opts["identity"],
                transfer["media"] as? String)
            } catch (e: RuntimeException) {
              fail(e)
            }
            partOf(next)
            transfer["restarted"] = false
            break
          }

          if (200 == next.status) {
            val answered = header(next, "etag").trim()
            if (!restart && answered != etag) {
              res = next
              fail(ctx.makeError("binary_changed", "The file changed during the download, and " +
                "this SDK does not restart one (option restart: false)."))
            }
            val asked = transfer.remove("range")
            val ex = try {
              env.expect(ctx, next, transfer)
            } catch (e: RuntimeException) {
              res = next
              fail(e)
            } finally {
              if (asked != null) transfer["range"] = asked
            }
            res = next
            partDigest = null
            partHash = null
            try {
              whole(next, ex)
            } catch (e: RuntimeException) {
              // Raised as it is, past fail(): the answer in hand and the partial
              // are still let go.
              release(res)
              out.abort()
              env.dropToken(out.part)
              throw e
            }
            expect = ex
            hash = hasher(digest)
            transfer["total"] = total
            transfer["count"] = 0L
            transfer["restarted"] = true
            break
          }

          res = next
          fail(ctx.makeError("binary_truncated", "The download broke at $offset" +
            (total?.let { " of $it" } ?: "") + " bytes, and a resume was answered with status " +
            next.status + "."))
        }
        failure = drain()
      }

      val pd = partDigest
      val ph = partHash
      if (pd != null && ph != null && ph.digest() != pd.second) {
        fail(ctx.makeError("binary_digest_mismatch", "The rest of the file does not match its " +
          pd.first + " digest."))
      }

      val info = transfer["info"] as? MutableMap<String, Any?> ?: linkedMapOf()
      transfer["info"] = info
      val wd = digest
      val wh = hash
      if (wh != null && wd != null) {
        if (wh.digest() != wd.second) {
          fail(ctx.makeError("binary_digest_mismatch", "The file does not match its " + wd.first +
            " digest."))
        }
        info["digest"] = linkedMapOf<String, Any?>("algorithm" to wd.first, "verified" to true)
      } else if (wd != null) {
        info["digest"] = linkedMapOf<String, Any?>("algorithm" to wd.first, "verified" to false)
      }

      try {
        out.commit()
      } catch (e: RuntimeException) {
        out.abort()
        throw e
      }
      env.dropToken(out.part)
    }
  }
}

val binaryResume: BinaryFeature.Resumes = ResumePlugin()
