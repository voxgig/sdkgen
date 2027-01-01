@file:Suppress("UNCHECKED_CAST")

package KOTLINPACKAGE.feature.binary.plugin.indirect

import java.net.URI

import KOTLINPACKAGE.core.BinaryDelegate
import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.feature.binary.BinarySessions
import KOTLINPACKAGE.feature.binary.SessionState
import KOTLINPACKAGE.feature.binary.SourceCursor
import KOTLINPACKAGE.utility.BodyPlan
import KOTLINPACKAGE.utility.Filed
import KOTLINPACKAGE.utility.Json
import KOTLINPACKAGE.utility.Media
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.ResultBody
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.opKeys
import KOTLINPACKAGE.utility.planBody
import KOTLINPACKAGE.utility.release
import KOTLINPACKAGE.utility.struct.Struct

// An upload session at a link's URL. A token is the record of one that a slot
// can take up again: its URL is a capability, so the whole of it is a secret.

internal const val OCTET_MEDIA = "application/octet-stream"

// The most that is read of the JSON in a far end's answer.
private const val ANSWER_MAX = 65536

// What a session that is no more answers a request to end it. A 499 is the
// answer of one that has just been cancelled.
private val ENDED = listOf(404, 410, 499)

internal fun items(value: Any?): List<Any?> = value as? List<Any?> ?: emptyList()

private fun invalid(ctx: Context, why: String): SdkError =
  ctx.makeError("binary_resume_invalid", "The resume token does not fit this upload: $why.")

// How the upload session that an entity is ends, by the operation that its API
// has for it.
private fun ending(ctx: Context, token: Any?): String {
  val entity = Struct.getprop(Struct.getprop(ctx.config, "entity", null),
    Struct.getprop(token, "entity", ""), null)
  val session = Struct.getprop(entity, "session", null)
  if (BinarySessions.PARTS != Struct.getprop(session, "dialect", null)) {
    return "call its remove() to end it"
  }
  val abort = Struct.getprop(session, "abort", null)
    ?: return "its API has no operation that gives it up"
  val action = Struct.getprop(abort, "action", null)
  return "call its " + Struct.getprop(abort, "op", null) + "(" +
    (if (action == null) "" else "mutableMapOf(\"\\\$action\" to \"$action\")") + ") to give it up"
}

// A slot's own session token; `rather` is what to do with an entity's.
private fun slotToken(ctx: Context, given: Any?, rather: String): Map<String, Any?> {
  val token = given as? Map<String, Any?>
  if (token == null || BinarySessions.TOKEN != token["binary\$"]) {
    throw invalid(ctx, "it is not an upload session's")
  }
  if (token["slot"] !is String) {
    throw invalid(ctx, "it is of an entity that is itself a session: $rather")
  }
  return token
}

private fun tokenUrl(ctx: Context, token: Map<String, Any?>): URI {
  val url = (token["url"] as? String)?.let { parsed(it) }
  if (url == null || url.scheme !in listOf("http", "https")) {
    throw invalid(ctx, "its URL is not one of http or https")
  }
  if (url.rawUserInfo != null) throw invalid(ctx, "its URL holds a user name or a password")
  return url
}

// A token the caller kept, checked against the call that would use it.
internal fun resumed(ctx: Context, given: Any?, call: BinaryDelegate.Call, dialects: List<Any?>):
  Map<String, Any?> {
  val token = slotToken(ctx, given, "give it to that entity's resume()")
  if (call.name != token["entity"] || call.slot != token["slot"]) {
    throw invalid(ctx, "it is for another entity or slot")
  }
  if (token["dialect"] !in dialects) {
    throw invalid(ctx, if (dialects.isEmpty()) "what it is given to is not written in an upload " +
      "session" else "it is for another kind of upload session")
  }
  if (!Transfer.sameMatch(ctx, token["match"], call.match)) {
    throw invalid(ctx, "it is for another record")
  }
  val offset = BinarySessions.wholeOf(token["offset"])
  val size = BinarySessions.wholeOf(token["size"])
  if (offset == null || size == null || size < offset) {
    throw invalid(ctx, "it holds no whole offset within a whole size")
  }
  val sha = token["sha256"]
  if (sha != null && !(sha is String && BinarySessions.DIGEST.matches(sha))) {
    throw invalid(ctx, "it holds a digest that is no SHA-256")
  }
  val url = tokenUrl(ctx, token).toString()
  if (call.far != null && url != call.far.url) {
    throw invalid(ctx, "it is of a session at another link")
  }
  val end = endOf(token["expires"])
  if (end != null && end.at <= System.currentTimeMillis()) {
    (ctx.client!!.binaryFeature as BinaryFeature).dropSession(url)
    throw ctx.makeError("binary_session_expired",
      "The upload session ended at " + end.text + ": open a new one.")
  }
  return token + mapOf("url" to url, "offset" to offset, "size" to size)
}

// The link that a token stands for, with the headers that the model states:
// what an answer stated is no part of a token.
internal fun tokenLink(token: Map<String, Any?>, fact: Map<String, Any?>, from: URI?): Link =
  Link(parsed(token["url"])!!, from, fact).also {
    it.headers = headerTexts(Struct.getprop(fact["send"], "headers", null))
    it.completes = LinkedHashMap(token["completes"] as? Map<String, Any?> ?: mapOf())
  }

// What an upload session's dialect puts on the wire at a URL, by its plugin.
// It is asked for before any request, so that a file which it cannot take opens
// no session. The source is null where the call was given up on.
internal fun dialect(feature: BinaryFeature, call: BinaryDelegate.Call, fact: Map<String, Any?>,
  source: BinarySourceBase?, size: Long?): BinaryFeature.LinkDialect {
  val dialect = feature.plugin(call, BinarySessions.plugin(fact["session"])!!,
    "This upload session") as BinaryFeature.LinkDialect
  val why = when {
    source == null -> null
    size == null && dialect.sized -> "put() needs the size of what it sends to this upload " +
      "session: give a source that knows it, or the size option."
    0L == size && !dialect.empty -> "This upload session takes no empty file."
    else -> null
  }
  if (why != null) throw call.entctx.makeError("binary_source_refused", why)
  return dialect
}

// One request at a session's URL, with a transfer record of its own: the call's
// is the whole upload's, and `retry` reads here which request is an append.
private fun request(ctx: Context, link: Link, asked: BinaryFeature.Asked, source: BinarySourceBase?,
  size: Long?): Response {
  admit(ctx, link, asked.method, null)
  val transfer = linkedMapOf<String, Any?>("slot" to (ctx.transfer?.get("slot") ?: ""),
    "direction" to "write", "via" to "link", "link" to link.fact, "leg" to true,
    "append" to (source != null), "size" to size, "count" to 0L, "attempt" to 0)

  val headers = linkedMapOf<String, Any?>()
  if (source != null) headers["content-type"] = OCTET_MEDIA
  headers.putAll(link.headers)
  headers.remove("content-length")
  headers.putAll(asked.headers)
  val given = linkedMapOf<String, Any?>("method" to asked.method, "signal" to ctx.ctrl.signal,
    "transfer" to transfer, "headers" to headers)

  val plan = source?.let { BodyPlan(listOf(it), headers["content-type"].toString()) }
  val response = try {
    plan?.let { planBody(ctx, it, given, transfer) }
    answered(ctx, ask(ctx, link, given))
  } catch (err: Exception) {
    throw plan?.failure?.takeIf { !ctx.ctrl.cancelled } ?: err
  } finally {
    plan?.release()
  }
  noted(ctx, link, response)
  return response
}

// The JSON of an answer as data, or null where it holds none, or more than is
// read of one.
private fun jsonOf(response: Response): Any? {
  val type = Response.headerValue(response.headers, "content-type")
  return if (type.isNotEmpty() && !Media.isJsonMedia(type)) null
  else Json.parseOrNull(Media.jsonText(ResultBody.boundedText(response, ANSWER_MAX)))
}

// What an answer says of the session, with its refusal as `err`.
private class Reply(val told: BinaryFeature.Told, val err: RuntimeException?, val after: String?)

/**
 * A session reached at the URL that an answer hands out. The dialect's plugin
 * says what each request is and reads what it is answered.
 */
internal class LinkWay(private val feature: BinaryFeature, override val ctx: Context,
  private val of: BinaryDelegate.Call, private val link: Link,
  private val dialect: BinaryFeature.LinkDialect, private var size: Long?,
  token: Map<String, Any?>?) : BinarySessions.Way {

  private val match: Any? = if (token == null) this.of.match else token["match"]

  // Whether this call opened the session, and has not asked it a thing yet.
  private var opened = token == null
  private var ends: End? = if (token == null) this.link.ends else endOf(token["expires"])
  private var registered = false

  // The answer by which the upload is complete, and the JSON that it held.
  var last: Response? = null
  var answer: Any? = null

  override val call: String get() = "put()"

  override val signals: Boolean get() = this.dialect.signals

  override val grain: Long get() = this.dialect.grain

  override val most: Long get() = this.dialect.most

  override val empty: Boolean get() = this.dialect.empty

  override fun offset(): BinarySessions.Read {
    val reply = ask("offset", this.dialect.offset(this.size), null)
    reply.err?.let { throw it }
    val told = reply.told
    if (told.offset < 0 || Transfer.UNFIT == told.size) throw BinarySessions.unfit(this.ctx)
    val size = told.size.takeIf { 0 <= it }
    if (this.opened && 0 < told.offset) begun(told.offset, size ?: this.size, told.complete)
    this.opened = false
    this.size = this.size ?: size
    return BinarySessions.Read(told.offset, size, told.limit.takeIf { 0 <= it }, told.complete, false)
  }

  // A session that the API hands out with bytes in it. Nothing shows whose they
  // are, so this file follows them only where the caller resumes it.
  private fun begun(offset: Long, size: Long?, complete: Boolean?) {
    if (true == complete || (size != null && size <= offset)) {
      throw BinarySessions.conflict(this.ctx, "held a whole file before this call sent any of its " +
        "own: ask the API for another session")
    }
    // No token goes without a size, and neither does the upload.
    if (size != null) {
      keep(SessionState().also {
        it.size = size
        it.offset = offset
      }, true)
      throw BinarySessions.conflict(this.ctx, "held $offset bytes before this call sent any: give " +
        "token() as the resume option to go on from there, or end it with client.binary.abort() " +
        "and ask the API for another")
    }
  }

  override fun append(cursor: SourceCursor, offset: Long, length: Long, last: Boolean):
    BinarySessions.Said {
    val reply = ask("append", this.dialect.append(offset, length, this.size, last),
      cursor.slice(offset, length))
    // An answer that does not say how far it got is as good as lost.
    return if (reply.err == null && Transfer.UNFIT == reply.told.offset)
      BinarySessions.Said(-1, null, BinarySessions.unfit(this.ctx), null)
    else BinarySessions.Said(reply.told.offset, reply.told.complete, reply.err, reply.after)
  }

  override fun keep(state: SessionState) = keep(state, false)

  // The slot's token from now on. It outlives the call, so its URL is masked
  // for as long as the client lives.
  private fun keep(state: SessionState, begun: Boolean) {
    if (!this.registered) {
      this.registered = true
      Transfer.capabilityForms(this.ctx, this.link.url).forEach { this.ctx.utility!!.cleanAdd(this.ctx, it) }
    }
    val token = linkedMapOf<String, Any?>("binary\$" to BinarySessions.TOKEN, "entity" to this.of.name,
      "slot" to this.of.slot, "dialect" to this.link.fact["session"], "match" to this.match,
      "url" to this.link.url.toString(), "size" to state.size, "offset" to state.offset)
    state.sha256?.let { token["sha256"] = it }
    this.ends?.let { token["expires"] = it.text }
    if (this.link.completes.isNotEmpty()) token["completes"] = this.link.completes
    this.feature.keepSession(this.of.owner, this.of.slot, token, begun)
  }

  // A refusal of the SDK's own ends the upload.
  private fun ask(phase: String, asked: BinaryFeature.Asked, source: BinarySourceBase?): Reply {
    val response = try {
      request(this.ctx, this.link, asked, source, this.size)
    } catch (err: RuntimeException) {
      if (BinarySessions.refusal(err)) throw err
      return Reply(BinaryFeature.Told(), err, null)
    }

    val status = response.status
    val headers = BinarySessions.lowered(response.headers)
    val taken = status in 200..299 || this.dialect.partial(status)
    val record = if (taken && this.dialect.bodied) jsonOf(response) else null
    val told = this.dialect.told(BinaryFeature.Answer(phase, status, headers, record, this.size))
    if (!taken) {
      return Reply(told, failed(this.ctx, response, "The file could not be written in its " +
        "upload session", "binary_link_failed"), headers["retry-after"])
    }
    if (told.complete ?: (told.offset == this.size)) {
      this.last = response
      this.answer = if (this.dialect.bodied) record else jsonOf(response)
    }
    release(response)
    this.ends = endOf(told.expires) ?: this.ends
    return Reply(told, null, null)
  }
}

// The link that a token's session was handed out by, and the operation and the
// point that state it.
private class Handed(val by: Filed?, val fact: Map<String, Any?>, val point: Map<String, Any?>?)

// A session has no operation of its own to end it: one that hands it out says
// whether it may be.
private fun handedBy(ctx: Context, token: Map<String, Any?>): Handed {
  val entity = token["entity"].toString()
  val ways = mutableListOf<Handed>()
  val ops = Struct.getpath(ctx.config, listOf("entity", entity, "op")) as? Map<String, Any?>
  for ((op, def) in ops.orEmpty()) {
    for (point in items(Struct.getprop(def, "points", null))) {
      val action = Struct.getprop(Struct.getprop(point, "select", null), "\$action", null) as? String
      for (given in items(Struct.getprop(point, "links", null))) {
        val fact = given as Map<String, Any?>
        if ("write" == fact["dir"] && token["slot"] == fact["slot"] && fact["session"] != null &&
          fact["session"] == token["dialect"]) {
          ways.add(Handed(Filed(op, action?.ifEmpty { null }), fact, point as Map<String, Any?>))
        }
      }
    }
  }
  if (ways.isEmpty()) {
    if ("link" != entity || "" != token["slot"] || BinarySessions.plugin(token["dialect"]) == null) {
      throw invalid(ctx, "it is of no slot that this SDK writes in an upload session")
    }
    directAllowed(ctx)
    return Handed(null, farFact("write", null, token["dialect"]), null)
  }
  val allowed = Option.option(ctx, Option.DERIVED.allowop)
  return ways.find { way -> opKeys(entity, way.by!!).any { Option.allows(allowed, it) } } ?: run {
    val by = ways[0].by!!
    throw ctx.makeError("point_op_allow", "Operation \"" + by.op +
      (if (by.action == null) "" else ":" + by.action) + "\" not allowed by SDK option " +
      Option.path("allow.op") + " value: \"" +
      Option.listText(Option.option(ctx, Option.OPTION["allow.op"])) + "\"")
  }
}

// Ends an upload session at its URL, by a request of no operation.
internal fun abandon(root: Context, given: Any?, ctrl: Map<String, Any?>?) {
  val feature = root.client!!.binaryFeature as BinaryFeature
  val transfer = linkedMapOf<String, Any?>("slot" to "", "direction" to "write", "count" to 0L)
  hookless(root, ctrl, transfer) { ctx ->
    if (false == feature.options()["write"]) throw feature.denied(ctx, "write")
    val asked = slotToken(ctx, given, ending(ctx, given))
    val handed = handedBy(ctx, asked)
    ctx.point = handed.point?.let { LinkedHashMap(it) }
    val token = asked + ("url" to tokenUrl(ctx, asked).toString())
    val link = tokenLink(token, handed.fact, parsed(Option.option(ctx, Option.OPTION["base"])))
    val call = BinaryDelegate.Call(null, null, ctx, "", "direct", mapOf(), "write")
    val dialect = dialect(feature, call, link.fact, null, null)
    val response = request(ctx, link, dialect.abandon(), null, null)
    val status = response.status
    if (status !in 200..299 && status !in ENDED) {
      throw failed(ctx, response, "The upload session could not be ended", "binary_link_failed")
    }
    release(response)
    feature.dropSession(link.url.toString())
  }
}
