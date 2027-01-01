package KOTLINPACKAGE.sdktest

// The storage of a file that goes by a link, as the far end of an upload session at each
// URL, in the dialect that its links open.

import java.io.IOException
import java.security.MessageDigest
import java.util.HexFormat

private val RANGE = Regex("bytes (\\d+)-\\d+/(\\d+)")

private val JSON = mapOf("content-type" to "application/json")

internal class SessionFar(val site: LinkSite, val dialect: String) {

  /** An upload session: where it is, what each append gave it, and whether it is over. */
  class Held {
    val took = mutableListOf<Long>()
    val hash: MessageDigest = LinkFar.sha256()

    @Volatile var at = 0L
    @Volatile var done = false
    @Volatile var gone = false

    fun sum(): String = "$at " + HexFormat.of().formatHex((this.hash.clone() as MessageDigest).digest())
  }

  // How long a session says that its file is, where it does.
  var length: Int? = null

  private val sessions = linkedMapOf<String, Held>()

  // Of the nth append since the plan, the bytes that are kept, and what answers it instead.
  private val keeps = mutableMapOf<Int, Long>()
  private val breaks = mutableMapOf<Int, Answer>()
  private var appends = 0

  init {
    this.site.store = ::takes
  }

  // The usual answers from here on. What the sessions have stays.
  @Synchronized
  fun plan(): SessionFar {
    this.site.plan()
    this.appends = 0
    this.keeps.clear()
    this.breaks.clear()
    return this
  }

  @Synchronized
  fun afresh(): SessionFar {
    this.sessions.clear()
    return plan()
  }

  @Synchronized
  fun keeps(nth: Int, bytes: Long): SessionFar {
    this.keeps[nth] = bytes
    return this
  }

  @Synchronized
  fun breaks(nth: Int, answer: Answer): SessionFar {
    this.breaks[nth] = answer
    return this
  }

  // The session that the nth link opens.
  @Synchronized
  fun session(n: Int): Held = this.sessions["/files/take?sig=" + CorpusCase.signature(n)]!!

  fun takes(req: LinkFar.Req) {
    val one = synchronized(this) { this.sessions.getOrPut(req.url) { Held() } }
    if (one.gone || "DELETE" == req.method) {
      val status = if (one.gone) 404 else 204
      one.gone = true
      return req.reply(status, mapOf(), ByteArray(0))
    }
    val part = RANGE.matchEntire(req.headers["content-range"] ?: "")
    if (part == null && "PATCH" != req.method) return holds(req, one, 200)
    val first = (part?.groupValues?.get(1) ?: req.headers["upload-offset"]!!).toLong()
    val (left, own) = synchronized(this) {
      val nth = ++this.appends
      (this.keeps[nth] ?: Long.MAX_VALUE) to this.breaks[nth]
    }
    if (first != one.at) return req.reply(409, mapOf(), ByteArray(0))
    append(req, one, left)
    one.took.add(one.at - first)
    one.done = if (part != null) one.at == part.groupValues[2].toLong()
      else "?1" == req.headers["upload-complete"] && req.headers["content-length"]!!.toLong() == one.at - first
    if (own == null) holds(req, one, 202) else own(req)
  }

  private fun append(req: LinkFar.Req, one: Held, left: Long) {
    var rest = left
    try {
      var piece = req.next()
      while (piece != null) {
        val kept = minOf(rest, piece.size.toLong()).toInt()
        rest -= kept
        one.hash.update(piece, 0, kept)
        one.at += kept
        LinkFar.passed(one.at - kept, one.at)
        piece = req.next()
      }
    } catch (gone: IOException) {
      // What came of it is kept.
    }
  }

  private fun holds(req: LinkFar.Req, one: Held, status: Int) {
    val none = ByteArray(0)
    val answers = this.dialect in listOf("google", "graph")
    when {
      one.done && answers -> req.reply(201, JSON, "{\"id\":\"far-1\",\"name\":\"take.bin\"}".toByteArray())
      "graph" == this.dialect ->
        req.reply(status, JSON, "{\"nextExpectedRanges\":[\"${one.at}-\"]}".toByteArray())
      answers -> req.reply(308, if (0L == one.at) mapOf() else mapOf("range" to "bytes=0-" + (one.at - 1)), none)
      else -> req.reply(204, mapOf("upload-offset" to one.at, "tus-resumable" to "1.0.0") +
        (if ("ietf" == this.dialect) mapOf("upload-complete" to if (one.done) "?1" else "?0") else mapOf()) +
        (this.length?.let { mapOf("upload-length" to it) } ?: mapOf()), none)
    }
  }
}
