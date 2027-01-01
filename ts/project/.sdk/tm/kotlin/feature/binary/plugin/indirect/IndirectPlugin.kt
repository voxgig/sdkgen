@file:Suppress("UNCHECKED_CAST")

package KOTLINPACKAGE.feature.binary.plugin.indirect

import java.io.InputStream
import java.net.URI
import java.security.SecureRandom
import java.util.Base64
import java.util.HexFormat
import java.util.concurrent.Future

import KOTLINPACKAGE.core.BinaryDelegate
import KOTLINPACKAGE.core.BinaryFar
import KOTLINPACKAGE.core.BinarySource
import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.EncodeFn
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.feature.binary.BinarySessions
import KOTLINPACKAGE.feature.binary.HEADER
import KOTLINPACKAGE.feature.binary.SessionState
import KOTLINPACKAGE.utility.BodyPlan
import KOTLINPACKAGE.utility.Filed
import KOTLINPACKAGE.utility.Media
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.Sources
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.dropHeaders
import KOTLINPACKAGE.utility.nameMap
import KOTLINPACKAGE.utility.planBody
import KOTLINPACKAGE.utility.release
import KOTLINPACKAGE.utility.resolveLocation
import KOTLINPACKAGE.utility.struct.Struct
import KOTLINPACKAGE.utility.wireText

// This near its end, a link that has been used, or that a record held, is
// asked for again.
private const val MARGIN = 60000L

// Another link would be answered the same: too large, a wrong range, too often.
private val STANDING = listOf(413, 416, 429)

private val GONE = listOf(401, 403, 410)

// The methods that move a file, by its direction.
private val METHODS = mapOf("read" to listOf("GET"), "write" to listOf("PUT", "POST", "PATCH"))

private const val FORM_FILE = "file"

// A URL, or a path from the root of its server: any other text is relative to
// the path of the answer that it stands in.
private val ROOTED = Regex("^\\s*(?:[a-z][a-z0-9+.-]*:)?[/\\\\]", RegexOption.IGNORE_CASE)

private val HEX = mapOf(64 to "sha-256", 128 to "sha-512")
private val BASE64 = mapOf(43 to "sha-256", 86 to "sha-512")
private val HEX_TEXT = Regex("[0-9A-Fa-f]+")
private val BASE64_TEXT = Regex("[A-Za-z0-9+/]+")
private val DIGEST_FIELD = Regex("sha-(?:256|512)=:([A-Za-z0-9+/]+={0,2}):", RegexOption.IGNORE_CASE)

private val RANDOM = SecureRandom()

/** Files at links: those an operation hands out, and those a caller holds. */
class IndirectPlugin : BinaryFeature.Indirect {

  override val name: String = "indirect"

  override fun source(ctx: Context, url: Any?, opts: Map<String, Any?>?): BinaryFar =
    BinaryLink(ctx, url, opts ?: mapOf())

  override fun read(feature: BinaryFeature, call: BinaryDelegate.Call, opts: Map<String, Any?>?,
    ctrl: Map<String, Any?>?, transfer: MutableMap<String, Any?>) =
    LinkCall(feature, call, transfer, false).run(opts, ctrl)

  override fun write(feature: BinaryFeature, call: BinaryDelegate.Call, source: Any?,
    opts: Map<String, Any?>?, ctrl: Map<String, Any?>?, transfer: MutableMap<String, Any?>) =
    LinkCall(feature, call, transfer, false).write(source, opts, ctrl)

  override fun show(feature: BinaryFeature, call: BinaryDelegate.Call, opts: Map<String, Any?>?,
    ctrl: Map<String, Any?>?, transfer: MutableMap<String, Any?>) =
    LinkCall(feature, call, transfer, true).run(opts, ctrl)

  override fun abort(ctx: Context, token: Any?, ctrl: Map<String, Any?>?) = abandon(ctx, token, ctrl)
}

val binaryIndirect: BinaryFeature.Indirect = IndirectPlugin()

// The first of these that is some text.
private fun text(vararg given: Any?): String =
  given.firstNotNullOfOrNull { value -> value?.let { wireText(it) }?.ifEmpty { null } } ?: ""

// Null where the link states no field, and names none for the file.
private fun formOf(stated: Any?, named: Any?): Form? {
  val file = if (named == null || "" == named) FORM_FILE else named.toString()
  val fields = nameMap(stated).orEmpty().filter { (name, value) -> value != null && file != name }
  return if (named == null && fields.isEmpty()) null else Form(fields, file)
}

// A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field.
// Anything else counts as none.
private fun digestOf(stated: Any?): Pair<String, String?>? {
  val text = (stated as? String)?.trim() ?: return null
  val field = DIGEST_FIELD.matchEntire(text)
  val hexed = HEX[text.length]
  if (field == null && hexed != null && HEX_TEXT.matches(text)) {
    return hexed to Base64.getEncoder().encodeToString(HexFormat.of().parseHex(text))
  }
  val bare = (field?.groupValues?.get(1) ?: text).trimEnd('=')
  val algorithm = BASE64[bare.length]
  if (algorithm == null || !BASE64_TEXT.matches(bare) ||
    (field != null && !text.startsWith(algorithm, ignoreCase = true))) return null
  return algorithm to bare + "=".repeat((4 - bare.length % 4) % 4)
}

private fun urlOf(ctx: Context, given: Any?, base: URI?): URI = try {
  resolveLocation(base, given.toString())
} catch (err: IllegalArgumentException) {
  throw ctx.makeError("binary_link_refused",
    "The file transfer does not use its link: it is not a URL.")
}

// What is known of a file at a link that the caller gave.
internal fun farFact(dir: String, media: Any?, session: Any?): Map<String, Any?> {
  val fact = linkedMapOf<String, Any?>("url" to "", "slot" to "", "dir" to dir)
  media?.let { fact["media"] = it }
  session?.let { fact["session"] = it }
  return fact
}

// Whether a link the entity's record held can still be used: it states no end,
// or a time that is not near. A lifetime counts from an answer long past, and an
// end in a header went with that answer.
private fun fresh(link: Link, record: Any?): Boolean {
  val expires = link.fact["expires"]
  return link.ends?.let { !it.lasting && !due(link) }
    ?: (!expires.toString().startsWith(HEADER) && BinarySessions.valueAt(expires, record, null) == null)
}

private fun due(link: Link): Boolean = true == link.ends?.before(MARGIN)

private fun shown(link: Link): Map<String, Any?> {
  val session = link.fact["session"]
  val info = linkedMapOf<String, Any?>("url" to link.url.toString(),
    (if (session == null) "method" to link.method else "session" to session),
    "headers" to LinkedHashMap(link.headers))
  link.form?.let {
    info["fields"] = LinkedHashMap(it.fields)
    info["file"] = it.file
  }
  link.ends?.let { info["expires"] = it.text }
  if ("write" == link.fact["dir"] && link.fact["complete"] != null) info["complete"] = endArgs(link)
  return info
}

// What the operation that ends a write takes beside the arguments of the match.
private fun endArgs(link: Link): MutableMap<String, Any?> {
  val args = linkedMapOf<String, Any?>()
  Struct.getprop(link.fact["complete"], "action", null)?.let { args["\$action"] = it }
  args.putAll(link.completes)
  return args
}

// A server that honours the first request's key would answer it again, with
// the link that has just been refused.
private fun rekey(ctx: Context) {
  val name = BinarySessions.keyHeader(ctx)
  val spec = ctx.spec!!
  val sent = spec.headers.keys.find { it.equals(name, ignoreCase = true) } ?: return
  spec.headers = LinkedHashMap(spec.headers)
  dropHeaders(spec.headers, listOf(name))
  ctx.client!!.features.filter { "idempotency" == it.name }.forEach { it.preRequest(ctx) }
  if (Response.headerValue(spec.headers, name).isEmpty()) {
    spec.headers[sent] = HexFormat.of().formatHex(ByteArray(12).also { RANDOM.nextBytes(it) })
  }
}

// The form that a link takes its file in, by the encoder that the SDK's own
// multipart bodies have.
private fun encodeForm(ctx: Context, form: Form, source: BinarySourceBase, media: String?):
  Map<String, Any?> {
  val encode = ctx.utility!!.codec["multipart"] as? EncodeFn
    ?: throw ctx.makeError("body_codec_missing", "This SDK was generated without a multipart encoder.")
  val fields = form.fields.keys.map { mapOf<String, Any?>("name" to it) } +
    mapOf("name" to form.file, "binary" to true, "media" to media)
  val formed = ctx.clone()
  formed.point = linkedMapOf("body" to mapOf("kind" to "multipart", "fields" to fields))
  return encode(formed, form.fields, mapOf(form.file to source))
}

/**
 * One call by a link: the operation that hands the link out, and within its
 * run the leg, the request at the link's URL, or the requests of the upload
 * session that it opens.
 */
private class LinkCall(private val feature: BinaryFeature, private val call: BinaryDelegate.Call,
  private val transfer: MutableMap<String, Any?>, private val peek: Boolean) {

  private var link: Link? = null

  // Whether the link is one the entity's record held before the call.
  private var held = false
  private var links = 0
  private var legs = 0

  // The operation's run, whose control holds a failure that is not thrown.
  private var ran: Context? = null
  private var source: BinarySourceBase? = null

  // What a write was given for an upload session: its options, and the token of
  // one that it takes up again.
  private var opts: Map<String, Any?> = mapOf()
  private var token: Map<String, Any?>? = null

  private val writes = "write" == call.direction

  private val plain = call.select["\$action"] == null

  fun run(opts: Map<String, Any?>?, ctrl: Map<String, Any?>?) =
    if (this.call.far != null) alone(ctrl) else operate(opts, ctrl)

  fun write(given: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?) {
    this.opts = opts ?: mapOf()
    this.source = sourceOf(given, ctrl?.get("signal") as? Future<*>)
    this.transfer["total"] = this.source?.size?.takeIf { 0 <= it }
    try {
      sessions()
      run(opts, ctrl)
    } finally {
      // A stream that no request came to read is let go all the same.
      this.source?.release()
    }
  }

  // What a write was handed, checked before a link to it is asked for. Null
  // where the call is given up on as its stream is read: its run then says so.
  private fun sourceOf(given: Any?, signal: Future<*>?): BinarySourceBase? {
    val ctx = this.call.entctx
    if (this.opts["digest"] != null) {
      throw ctx.makeError("binary_link_refused", "The digest option sends a header, and a file " +
        "sent to a link goes with none but those that the link states.")
    }
    val read = try {
      if (Sources.isStream(given)) Media.rawBody(ctx, given, signal) else given
    } catch (err: RuntimeException) {
      if (true == signal?.isDone) return null
      throw err
    }
    val source = Sources.asSource(read) ?: throw ctx.makeError("binary_source_refused",
      "put() takes bytes, a String, a stream or a source built by client.binary.")
    if (source.spent) {
      throw ctx.makeError("binary_source_spent", "A stream source is read once, and this one " +
        "has been: build a new one to send it again.")
    }
    return source
  }

  // What the upload sessions that this call may open ask of it, checked before
  // any request: a file that none of its links takes is refused at once.
  private fun sessions() {
    this.opts["resume"]?.let { given ->
      this.token = resumed(this.call.entctx, given, this.call, stated().mapNotNull { it["session"] })
    }
    var refusal: RuntimeException? = null
    for (fact in stated()) {
      try {
        if (fact["session"] != null) dialect(fact)
        return
      } catch (err: RuntimeException) {
        refusal = refusal ?: err
      }
    }
    refusal?.let { throw it }
  }

  // The links of every point that this call may go to.
  private fun stated(): List<Map<String, Any?>> {
    val far = this.call.far as? BinaryLink
    if (far != null) return facts(mapOf("links" to listOf(far.fact("write"))))
    val points = Struct.getpath(this.call.entctx.config,
      listOf("entity", this.call.name, "op", this.call.op, "points"))
    val action = text(this.call.select["\$action"])
    return items(points)
      .filter { action == text(Struct.getprop(Struct.getprop(it, "select", null), "\$action", null)) }
      .flatMap { facts(it) }
  }

  private fun dialect(fact: Map<String, Any?>): BinaryFeature.LinkDialect =
    dialect(this.feature, this.call, fact, this.source, size())

  private fun size(): Long? = BinarySessions.wholeOf(this.opts["size"])
    ?: this.transfer["total"] as? Long ?: this.token?.get("size") as? Long

  // The run of the link's own operation, which the leg is a part of.
  private fun operate(opts: Map<String, Any?>?, ctrl: Map<String, Any?>?) {
    val args = opts?.get("args")
    if (args != null && args !is Map<*, *>) {
      throw this.call.entctx.makeError("request_args_invalid", "The args option is a Map: the " +
        "fields that the operation which answers the link takes.")
    }
    val transfer = this.transfer
    transfer["via"] = "link"
    transfer["filed"] = this.call.filed
    transfer["held"] = this.token != null || !asks()
    transfer["linking"] = { point: Map<String, Any?> -> facts(point).isNotEmpty() }
    transfer["before"] = { ctx: Context -> before(ctx) }
    transfer["answered"] = { ctx: Context -> answered(ctx) }
    transfer["again"] = again()
    val passed = LinkedHashMap<String, Any?>(ctrl ?: mapOf())
    passed["transfer"] = transfer
    this.call.run((args as? Map<String, Any?> ?: mapOf()) + this.call.select, passed)
    val ran = this.ran
    if (this.writes && !this.peek && ran != null && ran.ctrl.err == null && complete(ctrl)) ended()
  }

  private fun again() = { ctx: Context, headers: Map<String, Any?> -> fetch(ctx, asking(headers)) }

  // A session that has done all it was opened for leaves no token.
  private fun ended() {
    this.link?.takeIf { it.fact["session"] != null }?.let { this.feature.dropSession(it.url.toString()) }
  }

  // The operation that tells the API its bytes have arrived, as any other call
  // of it: false where that fails without a throw. The entity takes the answer
  // only where that is its own record.
  private fun complete(ctrl: Map<String, Any?>?): Boolean {
    val link = this.link ?: return true
    val complete = link.fact["complete"] ?: return true
    val entity = this.call.entity!!
    val ctx = this.call.entctx
    val told = BinarySessions.copyOf(entity)
    val passed = BinarySessions.innerCtrl(ctx, ctrl)
    val throwing = false != passed.put("throw", true)
    try {
      BinaryDelegate.run(told, Struct.getprop(complete, "op", null).toString(), endArgs(link), passed)
    } catch (err: RuntimeException) {
      if (throwing) throw err
      return false
    }

    val field = Struct.getpath(ctx.config, listOf("entity", entity.name, "id", "field"))
    val id = { held: Any? -> text(Struct.getprop(held, field, null)) }
    val own = text(id(entity.heldData()), id(entity.heldMatch()))
    if (own.isNotEmpty() && own == id(told.heldData())) {
      entity.hold(told.heldData(), told.heldMatch())
    }
    return true
  }

  // A link the caller gave: no operation, so no hooks, and held by the
  // client's allow options as direct() is.
  private fun alone(ctrl: Map<String, Any?>?) {
    val far = this.call.far as BinaryLink
    val root = far.ctx.client!!.getRootCtx()
    directAllowed(root)
    this.transfer["owner"] = far
    this.transfer["again"] = again()
    hookless(root, ctrl, this.transfer) { ctx ->
      if (this.transfer["ifMatch"] != null || this.transfer["ifNoneMatch"] != null) {
        throw ctx.makeError("binary_link_refused", "ifMatch and ifNoneMatch go with the request " +
          "for a link, and none is asked for here.")
      }
      take(far.link(ctx, this.call.direction, this.token != null))
      move(ctx)
      ended()
    }
  }

  // Whether asking again changes nothing at the API: an action hands out
  // links, and a plain load reads. A part's operation is asked for each part.
  private fun asks(): Boolean = this.call.parts || !this.plain || "load" == this.call.op

  // Another link and its leg stay within the attempts a transfer has.
  private fun renewable(): Boolean = asks() && maxOf(this.links, this.legs) <
    BinarySessions.option(this.feature.options()["attempts"], BinarySessions.ATTEMPTS)

  // The URL of the operation's own request, which a link in its answer may be
  // relative to.
  private fun askedAt(ctx: Context): String {
    val result = ctx.result
    ctx.result = Result(null)
    try {
      return ctx.utility!!.makeUrl(ctx)
    } catch (err: RuntimeException) {
      throw ctx.makeError("binary_link_refused", "The file transfer does not use its link: it is " +
        "relative to the URL of an answer, and the entity does not hold what that URL is made of.")
    } finally {
      ctx.result = result
    }
  }

  // Before the operation's request: the entity's record may hold the link, and
  // a token does. Then nothing is asked, and the answer the steps after it read
  // is empty.
  private fun before(ctx: Context) {
    this.ran = ctx
    val token = this.token
    if ((token == null && (this.call.parts || !this.plain)) || ctx.out["request"] != null) return
    val asks = token == null && asks()
    if (this.transfer["ifMatch"] != null || this.transfer["ifNoneMatch"] != null) {
      if (!asks) {
        throw ctx.makeError("binary_link_refused", "ifMatch and ifNoneMatch go with the request " +
          "for a link, and this link is one the entity holds already.")
      }
      return
    }
    val record = ctx.entity!!.heldData()
    val read = { from: String? ->
      if (token == null) read(ctx, record, null, from)
      else tokenLink(token, facts(ctx.point)[0], parsed(from))
    }
    val link = read(ctx.spec!!.base)
    // Which answer a record came from is not known: a list's has another URL.
    if (asks && (link == null || link.relative || !fresh(link, record))) return
    if (link == null) throw missing(ctx)
    take(if (link.relative) read(askedAt(ctx)) else link)
    this.held = true
    ctx.result = Result(null)
    val response = Response(linkedMapOf("status" to 200))
    ctx.response = response
    ctx.out["request"] = response
  }

  private fun answered(ctx: Context) {
    var kept = false
    try {
      if (!this.held) take(given(ctx))
      if (this.peek) {
        this.transfer["stated"] = shown(this.link!!)
        return
      }
      move(ctx)
      // The answer to a plain load is the entity's record, and that to a
      // part's operation the part's.
      kept = !this.held && (this.call.parts || (this.plain && "load" == ctx.op.name))
    } finally {
      if (!kept) {
        val result = ctx.result!!
        result.body = null
        result.text = null
        result.resdata = null
        result.resmatch = null
        ctx.out["result"] = result
      }
    }
  }

  private fun move(ctx: Context) {
    try {
      if (this.link!!.fact["session"] != null) return session(ctx)
      val response = fetch(ctx, asking(mapOf()))
      if (this.writes) {
        release(response)
        this.feature.stored(this.transfer, response.status, response.headers)
        return
      }
      // The reader counts the body it reads as an attempt.
      this.transfer["attempt"] = this.legs - 1
      (this.transfer["receive"] as (Context, Response?) -> Unit)(ctx, response)
    } finally {
      this.transfer["leg"] = false
    }
  }

  // The file goes to an upload session in appends. All of them are this one
  // transfer, and one that fails for good leaves the slot its token.
  private fun session(ctx: Context) {
    val link = this.link!!
    val source = this.source ?: throw aborted(ctx)
    val state = SessionState()
    this.token?.let {
      state.size = it["size"] as Long
      state.offset = it["offset"] as Long
      state.sha256 = it["sha256"] as String?
      state.resumed = true
    }
    val way = LinkWay(this.feature, ctx, this.call, link, dialect(link.fact), size(), this.token)
    this.transfer["link"] = link.fact
    this.transfer["leg"] = true
    try {
      this.feature.sessions.drive(way, state, source, this.transfer, this.opts,
        mapOf("signal" to ctx.ctrl.signal))
    } catch (err: Exception) {
      val known = err as? SdkError
      ctx.result!!.status = known?.status ?: -1
      if (state.refused != null || "binary_session_expired" == known?.code) ended()
      throw err
    }
    this.feature.stored(this.transfer, way.last?.status, way.last?.headers)
    way.answer?.let { (this.transfer["info"] as MutableMap<String, Any?>)["answer"] = it }
  }

  // What a read's leg asks of the file, a resume's own part and validator over
  // the call's.
  private fun asking(over: Map<String, Any?>): Map<String, Any?> =
    if (this.writes) mapOf() else this.feature.fileHeaders(this.transfer) + over

  // The link in the answer the operation has just had.
  private fun given(ctx: Context): Link {
    val result = ctx.result!!
    if (300 <= result.status) {
      throw ctx.makeError("request_status", "request: " + result.status + ": " + result.statusText)
    }
    result.ok = true
    ctx.utility!!.transformResponse(ctx)
    result.ok = false
    val data = result.resdata
    val record = if (data is List<*>) data.firstOrNull() else data
    return read(ctx, record, result.headers, text(ctx.out["answerUrl"], ctx.spec!!.url))
      ?: throw missing(ctx)
  }

  // The links a point states for this slot, in this direction: to the file,
  // then to an upload session that the SDK knows. A token goes by one of its own
  // kind alone.
  private fun facts(point: Any?): List<Map<String, Any?>> {
    val files = mutableListOf<Map<String, Any?>>()
    val sessions = mutableListOf<Map<String, Any?>>()
    for (given in items(Struct.getprop(point, "links", null))) {
      val fact = given as? Map<String, Any?> ?: continue
      val session = fact["session"]
      if (this.call.slot != fact["slot"] || this.call.direction != fact["dir"]) continue
      if (session == null) files.add(fact)
      else if (this.writes && BinarySessions.plugin(session) != null &&
        (this.token == null || session == this.token!!["dialect"])) sessions.add(fact)
    }
    return if (this.token == null) files + sessions else sessions
  }

  // The first of them that the record holds.
  private fun read(ctx: Context, record: Any?, headers: Any?, from: String?): Link? {
    val stated = { path: Any? -> BinarySessions.valueAt(path, record, headers) }
    val each = { paths: Any? ->
      (paths as? Map<String, Any?>).orEmpty().mapValues { stated(it.value) }.filterValues { it != null }
    }
    for (fact in facts(ctx.point)) {
      val url = stated(fact["url"])
      if (url == null || "" == url) continue
      val send = fact["send"] as? Map<String, Any?> ?: mapOf()
      val at = parsed(from)
      return Link(urlOf(ctx, url, at), at, fact).also { link ->
        link.relative = !ROOTED.containsMatchIn(url.toString())
        link.form = if (!this.writes || fact["session"] != null) null
        else formOf(stated(fact["fields"]), send["file"])
        link.method = text(stated(fact["method"]), send["method"],
          if (!this.writes) "GET" else if (link.form == null) "PUT" else "POST").uppercase()
        link.headers = headerTexts(send["headers"])
        link.headers.putAll(headerTexts(
          if (fact["headers"] is String) stated(fact["headers"]) else each(fact["headers"])))
        link.completes = each(Struct.getprop(fact["complete"], "fields", null))
        link.digest = digestOf(stated(fact["digest"]))
        link.ends = endOf(stated(fact["expires"]))
      }
    }
    return null
  }

  private fun missing(ctx: Context): SdkError {
    val action = this.call.select["\$action"]
    val places = facts(ctx.point).joinToString(" or ") { text(it["url"]) }
    return ctx.makeError("binary_link_missing", "The binary slot \"" + this.call.slot +
      "\" of entity \"" + this.call.name + "\" is " + (if (this.writes) "written" else "read") +
      " by a link, and " + (if (asks()) "the answer to " else "the record that the entity has from ") +
      this.call.op + (if (action == null) "" else " ($action)") + " holds none at " +
      text(places, "the place the model names") + ".")
  }

  private fun take(link: Link?) {
    this.links++
    this.link = link
    this.transfer["media"] = text(link!!.fact["media"], "*/*")
    this.transfer["digest"] = link.digest
  }

  // Asks the link's operation again, for a link under a key of its own.
  private fun renew(ctx: Context) {
    val utility = ctx.utility!!
    val result = ctx.result!!
    this.transfer["leg"] = false
    this.transfer.remove("link")
    rekey(ctx)
    ctx.out.remove("request")
    ctx.out["request"] = utility.makeRequest(ctx)
    // The step that waits on this one holds the call's result.
    result.take(ctx.result!!)
    ctx.result = result
    utility.resultBasic(ctx)
    utility.resultHeaders(ctx)
    utility.resultBody(ctx)
    utility.graphqlErrors(ctx)
    result.err?.let { throw it }
    this.held = false
    take(given(ctx))
  }

  // The answer that carries the file, or takes it, by a new link where one used
  // before is about to end or the far end refuses the one in hand: once each.
  private fun fetch(ctx: Context, headers: Map<String, Any?>): Response {
    if (this.link!!.used && due(this.link!!) && renewable()) renew(ctx)
    var renewed = false
    while (true) {
      val response = leg(ctx, headers)
      val status = response.status
      if (200 == status || 206 == status || (this.writes && status in 200..299)) return response
      if (!renewed && status in 400..499 && status !in STANDING && renewable() &&
        (!this.writes || this.source!!.replayable)) {
        release(response)
        renew(ctx)
        renewed = true
        continue
      }
      throw if (status in GONE)
        failed(ctx, response, "The link to the file is no longer accepted", "binary_link_expired")
      else failed(ctx, response, "The file could not be " + (if (this.writes) "written" else "read") +
        " by its link", "binary_link_failed")
    }
  }

  private fun leg(ctx: Context, headers: Map<String, Any?>): Response {
    val link = this.link!!
    val moving = METHODS.getValue(this.call.direction)
    admit(ctx, link, link.method, if (link.method in moving) null else "it is for a " +
      link.method + ", and a file is " + (if (this.writes) "written" else "read") + " with " +
      moving.joinToString(" or "))

    link.used = true
    this.legs++
    this.transfer["link"] = link.fact
    this.transfer["leg"] = true
    ctx.result!!.status = -1

    val sent = linkedMapOf<String, Any?>("method" to link.method, "signal" to ctx.ctrl.signal,
      "transfer" to record(link), "headers" to LinkedHashMap(link.headers + headers))
    var plan: BodyPlan? = null
    val response = try {
      if (this.writes) plan = load(ctx, link, sent) else this.transfer["attempt"] = this.legs
      answered(ctx, this.feature.ready(ctx, this.transfer, link.method) { ask(ctx, link, sent) })
    } catch (err: Exception) {
      // A source that failed as it was read says why; the transport names itself.
      throw plan?.failure?.takeIf { !ctx.ctrl.cancelled } ?: err
    } finally {
      plan?.release()
    }
    if (this.writes && plan == null) this.transfer["count"] = this.transfer["total"]
    noted(ctx, link, response)
    return response
  }

  // A request's own: what a late answer to it reads is not what the call has
  // come to by then.
  private fun record(link: Link): MutableMap<String, Any?> =
    linkedMapOf("slot" to this.call.slot, "direction" to this.call.direction, "via" to "link",
      "filed" to this.call.filed, "leg" to true, "link" to link.fact)

  // Puts the file into a write's request, as it is or in the link's form.
  // A source read as it is sent goes by a plan, any other from memory.
  private fun load(ctx: Context, link: Link, sent: MutableMap<String, Any?>): BodyPlan? {
    val headers = sent["headers"] as MutableMap<String, Any?>
    val source = this.source ?: throw aborted(ctx)
    val media = media(ctx, link.fact)
    val form = link.form
    val body: Any?
    if (form == null) {
      val type = text(headers["content-type"], source.type, media, OCTET_MEDIA)
      headers["content-type"] = type
      body = if (source is BinarySource) source.data else BodyPlan(listOf(source), type)
    } else {
      val encoded = encodeForm(ctx, form, source, media)
      headers["content-type"] = encoded["type"]
      body = encoded["body"]
    }
    headers.remove("content-length")
    if (body is BodyPlan) {
      planBody(ctx, body, sent, this.transfer)
      return body
    }
    this.transfer["attempt"] = (this.transfer["attempt"] as Number).toInt() + 1
    this.transfer["count"] = 0L
    sent["body"] = body
    return null
  }

  // The type the model declares for the slot, where it is one and no pattern:
  // that of the operation that writes it directly, else the link's.
  private fun media(ctx: Context, fact: Map<String, Any?>): String? {
    val points = Struct.getpath(ctx.config,
      listOf("entity", this.call.name, "op", this.call.filed!!.op, "points"))
    val direct = items(points).find {
      "raw" == Struct.getprop(Struct.getprop(it, "body", null), "kind", null) &&
        this.call.slot == text(Struct.getprop(Struct.getprop(it, "select", null), "\$action", null))
    }
    return listOf(Struct.getprop(Struct.getprop(direct, "body", null), "media", null), fact["media"])
      .filterIsInstance<String>().find { it.isNotEmpty() && "*" !in it }
  }
}

/**
 * A file at a URL the caller holds, with a slot handle's methods. There is no
 * operation to ask for another link, so its first refusal fails.
 */
internal class BinaryLink(root: Context, url: Any?, private val opts: Map<String, Any?>) :
  BinaryDelegate.Far {

  val ctx: Context = root.utility!!.makeContext(linkedMapOf("opname" to "direct"), root)
  private val at: URI = urlOf(this.ctx, url, base(this.ctx))

  // A number of seconds counts from here, not from each call.
  private val ends: End? = endOf(opts["expires"])?.let { End(it.at, false) }

  init {
    val session = opts["session"]
    if (session != null && BinarySessions.plugin(session) == null) {
      throw this.ctx.makeError("binary_link_refused", "The session option of " +
        "client.binary.link() names no upload session that this SDK knows.")
    }
    Transfer.registerCapability(this.ctx, this.at)
  }

  override val url: String get() = this.at.toString()

  private fun base(ctx: Context): URI? = parsed(Option.option(ctx, Option.OPTION["base"]))

  override fun bytes(opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): ByteArray =
    feature().bytes(call("read"), opts, ctrl)

  override fun put(source: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): BinaryFar {
    feature().put(call("write"), source, opts, ctrl)
    return this
  }

  override fun stream(opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): InputStream =
    feature().stream(call("read"), opts, ctrl)

  override fun pipe(sink: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): BinaryFar {
    feature().pipe(call("read"), sink, opts, ctrl)
    return this
  }

  override fun save(path: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): BinaryFar {
    feature().save(call("read"), path, opts, ctrl)
    return this
  }

  override fun saveInto(dir: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): BinaryFar {
    feature().saveInto(call("read"), dir, opts, ctrl)
    return this
  }

  override fun info(): Map<String, Any?>? = feature().info(this, "")

  override fun token(): Map<String, Any?>? = feature().token(this, "")

  fun fact(dir: String): Map<String, Any?> = farFact(dir, this.opts["type"], this.opts["session"])

  // The link as a call uses it, one past the end its caller stated refused: an
  // upload that is taken up again goes by the end in its token. The method
  // given is that of a write.
  fun link(ctx: Context, dir: String, resumes: Boolean): Link {
    val session = this.opts["session"]
    if (session != null && "read" == dir) {
      throw ctx.makeError("binary_link_refused", "The file transfer does not use its link: it " +
        "opens an upload session, which is written and never read.")
    }
    if (!resumes && this.ends != null && this.ends.at <= System.currentTimeMillis()) {
      throw ctx.makeError("binary_link_expired", "The link to the file ended at " + this.ends.text + ".")
    }
    return Link(this.at, base(ctx), fact(dir)).also {
      it.method = if ("read" == dir) "GET" else text(this.opts["method"], "PUT").uppercase()
      it.headers = headerTexts(this.opts["headers"])
      it.digest = digestOf(this.opts["digest"])
      it.ends = if (session == null) null else this.ends
    }
  }

  // Never the URL, which is a secret.
  override fun toString(): String = mapOf("binary\$" to "link").toString()

  private fun feature(): BinaryDelegate = this.ctx.client!!.binaryFeature!!

  private fun call(direction: String): BinaryDelegate.Call =
    BinaryDelegate.Call(null, this, this.ctx, "", "direct", mapOf(), direction, Filed("", null))
}
